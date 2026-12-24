// FamilyGuard 云同步服务器 v6 (Node.js, 零依赖)
// v6: 围栏升级为"一家庭多围栏" - 每个围栏带 id, 支持圆形/矩形, 进出判定按家庭成员逐人记录基线
// v4: 服务器端逆地理兜底 - 设备上报的地址若为纯坐标, 自动调 BigDataCloud 免费接口翻译成中文文字地址
// 接口:
//   GET  /health          健康检查
//   POST /status          上传设备状态 (附带: 历史记录/围栏判定/运动异常判定)
//   GET  /statuses?code=  拉取家庭快照: 成员列表 + 告警 + 离线设备
//   POST /family/create   创建家庭组, 返回 6 位邀请码
//   POST /family/join     用邀请码加入家庭组
//   POST /family/leave    退出家庭组
//   GET  /family/info     查询设备所属家庭码
//   POST /sos             SOS 紧急求助 -> 推送到全家告警队列
//   POST /fence           设置/清除地理围栏 (以某点为圆心判定进出)
//   POST /privacy         隐私模式开关 (开启后位置不再记录/展示)
//   GET  /history         历史轨迹点 (?code=&deviceId=&date=YYYY-MM-DD, 默认今天)
//   GET  /report          每日日报 (?code=&deviceId=&date=): 距离/活动时长/常去地点
// 鉴权: 请求头 X-Auth-Token
// 存储: 同目录 statuses.json

const http = require('http');
const https = require('https');
const fs = require('fs');
const path = require('path');
const crypto = require('crypto');

const PORT = process.env.PORT || 8080;
const TOKEN = process.env.FG_TOKEN || 'change-me-token';
const DATA_FILE = path.join(__dirname, 'statuses.json');

const HISTORY_CAP = 600;              // 每设备保留轨迹点上限
const ALERTS_CAP = 30;                // 每家庭告警队列上限
const FAMILY_CAP = 20;                // 每家庭成员上限
const OFFLINE_MS = 10 * 60 * 1000;    // 超过 10 分钟无上报 -> 离线
const STILL_ALERT_MS = 60 * 60 * 1000;// 静止超过 1 小时 -> 提醒

// ---------- 存储层 ----------
let db = {
  devices: {},      // deviceId -> 最新状态
  families: {},     // 邀请码 -> [deviceId]
  memberNames: {},  // deviceId -> 昵称
  history: {},      // deviceId -> [{lat,lng,address,motion,ts}]
  privacy: {},      // deviceId -> true(隐私模式)
  steps: {},        // deviceId -> {date,steps} 硬件计步器当日步数
  fences: {},       // fenceId -> {id,code,ownerId,name,type,lat,lng,lat2,lng2,radius,insideMap}
  motion: {},       // deviceId -> {state,since}
  alerts: {},       // 邀请码 -> [{id,type,fromId,from,msg,ts}]
  cityOf: {},       // deviceId -> 上次所在市(市级行程动态检测)
  weather: {},      // deviceId -> {city,temp,wtext,daySent} 最近天气
  briefings: {},    // 家庭码 -> [{date,text,ts}] 每日简报存档
  briefingDone: {}, // "code:日期" -> true 简报已生成
  newPlaceSent: {}, // "code:deviceId:地点" -> true 新地点洞察已发
  weeklyDone: {},   // "week:日期" -> true 周报已生成
  routine: {},      // deviceId -> [日样本]
  aiAnalysis: {},   // 家庭码 -> [{date,text,ts}] AI 日程分析存档
  aiDone: {},       // "ai:code:日期" -> true
  routineWarn: {},  // "code:deviceId:类型:日期" -> true 偏离提醒已发
  context: {},      // 家庭码 -> {deviceId: {current, history}} 主动情境记录
  contextPrivacy: {},  // 家庭码 -> {deviceId: {mode: true(对家人隐藏)}}
  stories: {},      // 家庭码 -> {deviceId: {date,text,source,ts}} 每日活动解读
  meds: {},         // 家庭码 -> [{id,deviceId,name,times,notified}] 服药提醒
  kb: {},           // 家庭码 -> [{id,deviceId,title,content,ts}] 家庭知识库
  tasks: {},        // 家庭码 -> [{id,title,assignee,due,done,createdBy,ts}] 任务清单
  items: {},        // 家庭码 -> [{id,name,expireDate,deviceId,nickname}] 物品保质期
  water: {},        // 家庭码 -> {deviceId: {enabled,intervalMin,lastTs}} 饮水提醒
  dayPlans: {},     // 家庭码 -> [{date,text,ts}] AI 每日计划
  iot: {},          // 家庭码 -> [{id,name,type,on}] 模拟智能设备
  iotRules: {},     // 家庭码 -> {onArrive: iotId, onLeave: iotId}
  battery: {},      // 家庭码 -> {deviceId: {level,charging,ts}} 电量
  etaTrack: {},     // 家庭码 -> {deviceId: {etaTs}} 到家预估跟踪
  parcels: {},      // 家庭码 -> [{id,pickupCode,trackingNo,company,station,status,source,deviceId,nickname,ts,pickedAt}] 快递
  warnSent: {},      // 家庭码 -> {alertId: true} 已推送的天气预警
  poiType: {},      // 地址前缀 -> {type,ts} 高德POI类型缓存
  messages: {},     // 家庭码 -> [{id,deviceId,nickname,text,ts}] 家庭频道留言
  bills: {},        // 家庭码 -> [{id,deviceId,nickname,category,amount,note,ts}] 家庭账本
  alertSeq: 0
};
try {
  if (fs.existsSync(DATA_FILE)) {
    db = Object.assign(db, JSON.parse(fs.readFileSync(DATA_FILE, 'utf-8')));
  }
} catch (e) {
  console.error('读取数据文件失败, 使用空库:', e.message);
}

// 兼容迁移: 旧版"一设备一围栏"(key=deviceId, 无 id 字段) -> 新版"一家庭多围栏"(key=fenceId)
(function migrateFences() {
  const devCode = {};
  for (const c of Object.keys(db.families || {})) {
    if (Array.isArray(db.families[c])) {
      for (const d of db.families[c]) {
        devCode[d] = c;
      }
    }
  }
  let migrated = false;
  for (const k of Object.keys(db.fences)) {
    const f = db.fences[k];
    if (f && typeof f === 'object' && f.id) {
      continue; // 已是新格式
    }
    if (!f || typeof f !== 'object') {
      delete db.fences[k];
      migrated = true;
      continue;
    }
    const isRect = f.type === 'rect' && typeof f.lat2 === 'number' && typeof f.lng2 === 'number';
    const id = newFenceId();
    const insideMap = {};
    if (f.inside !== undefined && f.inside !== null) {
      insideMap[k] = f.inside;
    }
    db.fences[id] = {
      id: id,
      code: devCode[k] || '',
      ownerId: k,
      name: f.name || '家',
      type: isRect ? 'rect' : 'circle',
      lat: f.lat, lng: f.lng,
      lat2: isRect ? f.lat2 : undefined,
      lng2: isRect ? f.lng2 : undefined,
      radius: isRect ? 0 : (f.radius || 500),
      insideMap: insideMap
    };
    delete db.fences[k];
    migrated = true;
  }
  if (migrated) {
    persist();
    console.log('围栏数据已迁移为一家庭多围栏格式');
  }
})();

function persist() {
  const tmp = DATA_FILE + '.tmp';
  fs.writeFile(tmp, JSON.stringify(db), (err) => {
    if (err) {
      console.error('落盘失败:', err.message);
      return;
    }
    fs.rename(tmp, DATA_FILE, () => {});
  });
}

// ---------- 工具 ----------
function familyCodeOf(deviceId) {
  for (const c of Object.keys(db.families)) {
    if (Array.isArray(db.families[c]) && db.families[c].includes(deviceId)) {
      return c;
    }
  }
  return null;
}

function newFenceId() {
  return 'f' + (++db.alertSeq).toString(36) + Math.random().toString(36).slice(2, 6);
}

// 下发给客户端的围栏字段
function publicFence(f) {
  return {
    id: f.id, name: f.name, type: f.type, ownerId: f.ownerId,
    lat: f.lat, lng: f.lng, lat2: f.lat2, lng2: f.lng2, radius: f.radius
  };
}

function validStatus(s) {
  return s
    && typeof s.deviceId === 'string' && s.deviceId.length > 0 && s.deviceId.length <= 64
    && typeof s.nickname === 'string' && s.nickname.length <= 64
    && typeof s.latitude === 'number' && s.latitude >= -90 && s.latitude <= 90
    && typeof s.longitude === 'number' && s.longitude >= -180 && s.longitude <= 180
    && typeof s.address === 'string' && s.address.length <= 256
    && typeof s.motion === 'string'
    && typeof s.timestamp === 'number';
}

function sanitize(s) {
  return {
    deviceId: s.deviceId,
    nickname: s.nickname,
    latitude: s.latitude,
    longitude: s.longitude,
    address: s.address,
    motion: s.motion,
    timestamp: s.timestamp,
    steps: typeof s.steps === 'number' && s.steps >= 0 && s.steps < 200000 ? Math.round(s.steps) : 0
  };
}

function validIdentity(b) {
  return typeof b.deviceId === 'string' && b.deviceId.length > 0 && b.deviceId.length <= 64
    && typeof b.nickname === 'string' && b.nickname.length > 0 && b.nickname.length <= 32;
}

function validFamilyCode(code) {
  return typeof code === 'string' && /^[A-Z2-9]{6}$/.test(code);
}

const CODE_CHARS = 'ABCDEFGHJKMNPQRSTUVWXYZ23456789';
function genFamilyCode() {
  let c;
  do {
    c = '';
    for (let i = 0; i < 6; i++) {
      c += CODE_CHARS[crypto.randomInt(CODE_CHARS.length)];
    }
  } while (db.families[c] !== undefined);
  return c;
}

function familyOf(deviceId) {
  for (const code of Object.keys(db.families)) {
    if (Array.isArray(db.families[code]) && db.families[code].includes(deviceId)) {
      return code;
    }
  }
  return null;
}

// 两点球面距离(米)
function haversine(lat1, lng1, lat2, lng2) {
  const R = 6371000;
  const rad = Math.PI / 180;
  const dLat = (lat2 - lat1) * rad;
  const dLng = (lng2 - lng1) * rad;
  const a = Math.sin(dLat / 2) ** 2
    + Math.cos(lat1 * rad) * Math.cos(lat2 * rad) * Math.sin(dLng / 2) ** 2;
  return 2 * R * Math.asin(Math.sqrt(a));
}

// 服务器按东八区归日期 (YYYY-MM-DD)
function dateStr(ts) {
  return new Date(ts + 8 * 3600 * 1000).toISOString().slice(0, 10);
}

// 追加告警到家庭队列
function pushAlert(code, type, fromId, from, msg) {
  if (!code) {
    return;
  }
  if (!Array.isArray(db.alerts[code])) {
    db.alerts[code] = [];
  }
  db.alerts[code].unshift({
    id: ++db.alertSeq,
    type: type,
    fromId: fromId,
    from: from,
    msg: msg,
    ts: Date.now()
  });
  if (db.alerts[code].length > ALERTS_CAP) {
    db.alerts[code].length = ALERTS_CAP;
  }
}

// 以成员身份往家庭频道发一条自动动态
function pushChannelMessage(code, deviceId, nickname, text) {
  if (!code || !Array.isArray(db.families[code])) {
    return;
  }
  if (!Array.isArray(db.messages[code])) {
    db.messages[code] = [];
  }
  db.messages[code].push({
    id: 'm' + Date.now().toString(36) + Math.floor(Math.random() * 1e4).toString(36),
    deviceId: deviceId,
    nickname: nickname,
    text: text,
    ts: Date.now()
  });
  if (db.messages[code].length > 500) {
    db.messages[code] = db.messages[code].slice(-500);
  }
}

// 从地址提取地级市: 兼容 "河北省 沧州市 黃驊市 附近"(空格) 与
// "河北省沧州市黄骅市万锦星城B区5号楼"(连续) 两种格式; 纯坐标返回 ''
function extractCity(address) {
  if (typeof address !== 'string' || address.length === 0 || COORD_RE.test(address.trim())) {
    return '';
  }
  const segs = address.split(/\s+/).filter((x) => /市$/.test(x) && x.length <= 8);
  if (segs.length > 0) {
    return segs[0];
  }
  // 兜底: 取地址中最后一个"xx市/县/区" (高德格式 "河北省沧州市黄骅市骅西街道..." -> 黄骅市)
  const all = address.match(/[\u4e00-\u9fa5]{2,4}(?:市|县|区)/g);
  if (all && all.length > 0) {
    return all[all.length - 1];
  }
  return '';
}

function json(res, code, obj) {
  const body = JSON.stringify(obj);
  res.writeHead(code, {
    'Content-Type': 'application/json; charset=utf-8',
    'Content-Length': Buffer.byteLength(body)
  });
  res.end(body);
}

function readBody(req, cb) {
  const chunks = [];
  let size = 0;
  req.on('data', (c) => {
    size += c.length;
    if (size > 16 * 1024) {
      req.destroy();
      return;
    }
    chunks.push(c);
  });
  req.on('end', () => {
    let parsed;
    try {
      parsed = JSON.parse(Buffer.concat(chunks).toString('utf-8'));
    } catch (e) {
      return cb(null);
    }
    // 业务处理异常不能当成 JSON 解析失败再回调一次 cb, 否则会误报 400 并重复执行副作用
    try {
      cb(parsed);
    } catch (e) {
      console.error('[handler error]', e && e.stack || e);
      const res = req._res;
      if (res && !res.headersSent) {
        json(res, 500, { code: 500, msg: 'internal error' });
      }
    }
  });
}

// ---------- 状态上报的三个派生检查 ----------
function onStatusArrive(clean) {
  // 硬件计步: 每日覆盖(真机才有, 模拟器为 0 不覆盖)
  if (typeof clean.steps === 'number' && clean.steps > 0) {
    db.steps[clean.deviceId] = { date: bjDateStr(), steps: clean.steps };
  }
  const now = Date.now();
  const deviceId = clean.deviceId;
  const isPrivate = db.privacy[deviceId] === true;
  const code = familyOf(deviceId);

  db.memberNames[deviceId] = clean.nickname;

  // 1) 历史轨迹 (隐私模式不记录)
  if (!isPrivate) {
    if (!Array.isArray(db.history[deviceId])) {
      db.history[deviceId] = [];
    }
    db.history[deviceId].unshift({
      lat: clean.latitude,
      lng: clean.longitude,
      address: clean.address,
      motion: clean.motion,
      ts: clean.timestamp
    });
    if (db.history[deviceId].length > HISTORY_CAP) {
      db.history[deviceId].length = HISTORY_CAP;
    }
  }

  // 2) 地理围栏判定 (隐私模式跳过; 家庭共享多围栏, 每人每围栏独立记录进出基线)
  if (!isPrivate) {
    for (const fid of Object.keys(db.fences)) {
      const fence = db.fences[fid];
      if (!fence || fence.code !== code) {
        continue;
      }
      let inside = false;
      if (fence.type === 'rect' && typeof fence.lat2 === 'number' && typeof fence.lng2 === 'number') {
        const latMin = Math.min(fence.lat, fence.lat2);
        const latMax = Math.max(fence.lat, fence.lat2);
        const lngMin = Math.min(fence.lng, fence.lng2);
        const lngMax = Math.max(fence.lng, fence.lng2);
        inside = clean.latitude >= latMin && clean.latitude <= latMax
          && clean.longitude >= lngMin && clean.longitude <= lngMax;
      } else {
        const dist = haversine(clean.latitude, clean.longitude, fence.lat, fence.lng);
        inside = dist <= (fence.radius || 500);
      }
      if (fence.insideMap[deviceId] === undefined) {
        fence.insideMap[deviceId] = inside; // 首次只记录基线, 不告警
      } else if (inside !== fence.insideMap[deviceId]) {
        fence.insideMap[deviceId] = inside;
        const msg = inside
          ? `${clean.nickname} 回到了${fence.name}`
          : `${clean.nickname} 离开了${fence.name}`;
        pushAlert(code, inside ? 'fence_in' : 'fence_out', deviceId, clean.nickname, msg);
        // 同步以成员身份发一条家庭频道动态
        pushChannelMessage(code, deviceId, clean.nickname,
          inside ? `🏠 我到达了${fence.name}` : `🚶 我离开了${fence.name}`);
      }
    }
  }

  // 3) 运动异常判定 (隐私模式跳过)
  if (!isPrivate) {
    const prev = db.motion[deviceId];
    if (prev && prev.state !== clean.motion) {
      const duration = now - prev.since;
      // 长时间静止提醒
      if (prev.state === '静止' && duration > STILL_ALERT_MS) {
        const hours = Math.round(duration / 3600000 * 10) / 10;
        pushAlert(code, 'still_long', deviceId, clean.nickname,
          `${clean.nickname} 已静止约 ${hours} 小时未动, 请留意`);
      }
      // 深夜(23点~6点)剧烈运动提醒
      const hour = new Date(now + 8 * 3600 * 1000).getUTCHours();
      if ((hour >= 23 || hour < 6) && clean.motion === '跑步') {
        pushAlert(code, 'night_run', deviceId, clean.nickname,
          `深夜时段检测到 ${clean.nickname} 正在跑步`);
      }
    }
    if (!prev || prev.state !== clean.motion) {
      db.motion[deviceId] = { state: clean.motion, since: now };
    }
  }

  // 4) 市级行程动态 -> 家庭频道自动播报 (首次只记录基线不发)
  if (!isPrivate && code) {
    const city = extractCity(clean.address);
    if (city.length > 0) {
      const prevCity = db.cityOf[deviceId];
      if (prevCity && prevCity !== city) {
        pushChannelMessage(code, deviceId, clean.nickname,
          `📍 我已离开${prevCity}, 到达${city}`);
      }
      if (prevCity !== city) {
        db.cityOf[deviceId] = city;
      }
    }
  }
}

// ---------- 服务器端逆地理兜底 ----------
// 模拟器/部分设备上系统逆地理编码会失败, App 只能上报纯坐标。
// 这里检测到纯坐标地址时, 用 BigDataCloud 免费接口(无需密钥)翻译成中文地址并缓存。
const COORD_RE = /^-?\d+(\.\d+)?,\s*-?\d+(\.\d+)?$/;
const geoCache = new Map(); // "lat,lng" (保留2位小数) -> 中文地址
const GEO_CACHE_CAP = 500;

function serverGeocode(lat, lng, cb) {
  const key = lat.toFixed(2) + ',' + lng.toFixed(2);
  if (geoCache.has(key)) {
    return cb(geoCache.get(key));
  }
  // 高德逆地理优先(精确), 失败降级 BigDataCloud
  amapRegeo(lat, lng, (amapAddr) => {
    if (amapAddr && amapAddr.length > 0) {
      if (geoCache.size < GEO_CACHE_CAP) {
        geoCache.set(key, amapAddr);
      }
      // 顺便查 POI 类型 (供行为检测)
      const poiKey = amapAddr.slice(-10);
      if (!db.poiType[poiKey]) {
        amapPoiType(lat, lng, (ptype) => {
          if (ptype.length > 0) {
            db.poiType[poiKey] = { type: ptype, ts: Date.now() };
            persist();
          }
        });
      }
      cb(amapAddr);
      return;
    }
    const url = 'https://api.bigdatacloud.net/data/reverse-geocode-client'
      + `?latitude=${lat}&longitude=${lng}&localityLanguage=zh`;
    const req = https.get(url, { timeout: 6000 }, (r) => {
      let buf = '';
      r.on('data', (c) => { buf += c; });
      r.on('end', () => {
        let addr = '';
        try {
          const j = JSON.parse(buf);
          const parts = [];
          if (j.principalSubdivision && j.principalSubdivision !== j.city) {
            parts.push(j.principalSubdivision);
          }
          if (j.city && j.city !== j.locality) {
            parts.push(j.city);
          }
          if (j.locality) {
            parts.push(j.locality);
          }
          addr = parts.join(' ').trim();
          if (addr) {
            addr += ' 附近';
          }
        } catch (e) {
          addr = '';
        }
        if (addr && geoCache.size < GEO_CACHE_CAP) {
          geoCache.set(key, addr);
        }
        cb(addr);
      });
    });
    req.on('timeout', () => req.destroy());
    req.on('error', () => cb(''));
  });
}

// ---------- HTTP 服务 ----------
const server = http.createServer((req, res) => {
  req._res = res;
  const rawUrl = req.url || '/';
  const urlPath = rawUrl.split('?')[0];
  const query = new URLSearchParams(rawUrl.split('?')[1] || '');

  if (req.method === 'GET' && urlPath === '/health') {
    return json(res, 200, { code: 0, msg: 'ok', time: Date.now() });
  }

  if (req.headers['x-auth-token'] !== TOKEN) {
    return json(res, 401, { code: 401, msg: 'invalid token' });
  }

  // 上传状态
  if (req.method === 'POST' && urlPath === '/status') {
    return readBody(req, (s) => {
      if (!s || !validStatus(s)) {
        return json(res, 400, { code: 400, msg: 'invalid status fields' });
      }
      const clean = sanitize(s);
      clean.receivedAt = Date.now();
      // 逆地理兜底: 地址为空或纯坐标 -> 服务器翻译成文字地址
      if (clean.address.length === 0 || COORD_RE.test(clean.address.trim())) {
        return serverGeocode(clean.latitude, clean.longitude, (addr) => {
          if (addr) {
            clean.address = addr;
          }
          db.devices[clean.deviceId] = clean;
          onStatusArrive(clean);
          routineRealtimeCheck(familyOf(clean.deviceId), clean.deviceId, clean.nickname);
          routeDeviationCheck(familyOf(clean.deviceId), clean.deviceId, clean.nickname, routineModelOf(clean.deviceId));
          etaTimeoutCheck(familyOf(clean.deviceId), clean.deviceId, clean.nickname);
          parcelAutoPickup(familyOf(clean.deviceId), clean.deviceId, clean.address);
          persist();
          json(res, 200, { code: 0, msg: 'upserted' });
        });
      }
      db.devices[clean.deviceId] = clean;
      onStatusArrive(clean);
      routineRealtimeCheck(familyOf(clean.deviceId), clean.deviceId, clean.nickname);
      routeDeviationCheck(familyOf(clean.deviceId), clean.deviceId, clean.nickname, routineModelOf(clean.deviceId));
      etaTimeoutCheck(familyOf(clean.deviceId), clean.deviceId, clean.nickname);
      parcelAutoPickup(familyOf(clean.deviceId), clean.deviceId, clean.address);
      persist();
      json(res, 200, { code: 0, msg: 'upserted' });
    });
  }

  // 家庭快照: 成员 + 告警 + 离线
  if (req.method === 'GET' && urlPath === '/statuses') {
    const code = (query.get('code') || '').toUpperCase();
    if (!validFamilyCode(code) || !Array.isArray(db.families[code])) {
      return json(res, 400, { code: 400, msg: '需要有效的家庭码' });
    }
    const ids = db.families[code];
    const now = Date.now();
    const list = [];
    const offline = [];
    for (const id of ids) {
      const d = db.devices[id];
      if (db.privacy[id] === true) {
        // 隐私模式: 只保留存在感, 不暴露位置
        list.push({
          deviceId: id,
          nickname: db.memberNames[id] || id,
          latitude: 0,
          longitude: 0,
          address: '已开启隐私保护',
          motion: '隐私模式',
          timestamp: d ? d.timestamp : 0
        });
        continue;
      }
      if (d) {
        list.push(d);
        const silent = now - (d.receivedAt || 0);
        if (silent > OFFLINE_MS) {
          offline.push({
            deviceId: id,
            nickname: db.memberNames[id] || id,
            minutes: Math.round(silent / 60000)
          });
        }
      } else {
        offline.push({ deviceId: id, nickname: db.memberNames[id] || id, minutes: -1 });
      }
    }
    list.sort((a, b) => (b.timestamp || 0) - (a.timestamp || 0));
    return json(res, 200, {
      code: 0,
      data: list,
      alerts: db.alerts[code] || [],
      offline: offline
    });
  }

  // SOS 紧急求助
  if (req.method === 'POST' && urlPath === '/sos') {
    return readBody(req, (b) => {
      if (!b || typeof b.deviceId !== 'string' || b.deviceId.length === 0) {
        return json(res, 400, { code: 400, msg: 'invalid deviceId' });
      }
      const code = familyOf(b.deviceId);
      if (!code) {
        return json(res, 400, { code: 400, msg: '尚未加入家庭, 无法发送求助' });
      }
      const name = db.memberNames[b.deviceId] || '成员';
      const loc = db.devices[b.deviceId];
      const locText = loc && loc.address ? ` 位置: ${loc.address}` : '';
      pushAlert(code, 'sos', b.deviceId, name, `SOS! ${name} 发起了紧急求助!${locText}`);
      persist();
      console.log(`SOS: ${name}(${b.deviceId})`);
      json(res, 200, { code: 0, msg: 'sos sent' });
    });
  }

  // 围栏 v2: 一家庭多围栏
  // POST /fence/add {deviceId, name, lat,lng, radius 或 lat2,lng2} -> 新增围栏(带 id)
  if (req.method === 'POST' && urlPath === '/fence/add') {
    return readBody(req, (b) => {
      if (!b || typeof b.deviceId !== 'string' || b.deviceId.length === 0) {
        return json(res, 400, { code: 400, msg: 'invalid deviceId' });
      }
      const fcode = familyCodeOf(b.deviceId);
      if (fcode === null) {
        return json(res, 400, { code: 400, msg: 'device not in a family' });
      }
      if (typeof b.lat !== 'number' || typeof b.lng !== 'number') {
        return json(res, 400, { code: 400, msg: 'invalid fence params' });
      }
      const owned = Object.values(db.fences).filter(f => f.code === fcode);
      if (owned.length >= 10) {
        return json(res, 400, { code: 400, msg: '每个家庭最多 10 个围栏' });
      }
      const isRect = typeof b.lat2 === 'number' && typeof b.lng2 === 'number';
      const fence = {
        id: newFenceId(),
        code: fcode,
        ownerId: b.deviceId,
        name: typeof b.name === 'string' && b.name.trim().length > 0 ? b.name.trim().slice(0, 16) : '围栏',
        type: isRect ? 'rect' : 'circle',
        lat: b.lat, lng: b.lng,
        lat2: isRect ? b.lat2 : undefined,
        lng2: isRect ? b.lng2 : undefined,
        radius: isRect ? 0 : Math.max(50, Math.min(10000, Math.round(b.radius || 500))),
        insideMap: {}
      };
      db.fences[fence.id] = fence;
      persist();
      json(res, 200, { code: 0, msg: 'fence added', data: publicFence(fence) });
    });
  }

  // POST /fence/del {deviceId, fenceId} -> 删除同家庭的一个围栏
  if (req.method === 'POST' && urlPath === '/fence/del') {
    return readBody(req, (b) => {
      if (!b || typeof b.deviceId !== 'string' || typeof b.fenceId !== 'string') {
        return json(res, 400, { code: 400, msg: 'invalid params' });
      }
      const fence = db.fences[b.fenceId];
      if (!fence) {
        return json(res, 404, { code: 404, msg: 'fence not found' });
      }
      const fcode = familyCodeOf(b.deviceId);
      if (fcode === null || fence.code !== fcode) {
        return json(res, 403, { code: 403, msg: 'not allowed' });
      }
      delete db.fences[b.fenceId];
      persist();
      json(res, 200, { code: 0, msg: 'fence deleted' });
    });
  }

  // GET /fences?code= -> 家庭全部围栏
  if (req.method === 'GET' && urlPath === '/fences') {
    const code = (query.get('code') || '').toUpperCase();
    if (!validFamilyCode(code) || !Array.isArray(db.families[code])) {
      return json(res, 400, { code: 400, msg: 'invalid code' });
    }
    const list = Object.values(db.fences)
      .filter(f => f.code === code)
      .map(publicFence);
    json(res, 200, { code: 0, data: list });
    return;
  }

  // 隐私模式
  if (req.method === 'POST' && urlPath === '/privacy') {
    return readBody(req, (b) => {
      if (!b || typeof b.deviceId !== 'string' || typeof b.enabled !== 'boolean') {
        return json(res, 400, { code: 400, msg: 'invalid privacy params' });
      }
      db.privacy[b.deviceId] = b.enabled;
      persist();
      json(res, 200, { code: 0, msg: b.enabled ? 'privacy on' : 'privacy off' });
    });
  }

  // 历史轨迹
  if (req.method === 'GET' && urlPath === '/history') {
    const code = (query.get('code') || '').toUpperCase();
    const deviceId = query.get('deviceId') || '';
    if (!validFamilyCode(code) || !Array.isArray(db.families[code])
      || !db.families[code].includes(deviceId)) {
      return json(res, 400, { code: 400, msg: '参数无效或设备不在该家庭' });
    }
    const date = query.get('date') || dateStr(Date.now());
    const all = Array.isArray(db.history[deviceId]) ? db.history[deviceId] : [];
    const points = all.filter((p) => dateStr(p.ts) === date).slice(0, 300);
    return json(res, 200, { code: 0, data: points });
  }

  // 每日日报
  if (req.method === 'GET' && urlPath === '/report') {
    const code = (query.get('code') || '').toUpperCase();
    const deviceId = query.get('deviceId') || '';
    if (!validFamilyCode(code) || !Array.isArray(db.families[code])
      || !db.families[code].includes(deviceId)) {
      return json(res, 400, { code: 400, msg: '参数无效或设备不在该家庭' });
    }
    const date = query.get('date') || dateStr(Date.now());
    const all = Array.isArray(db.history[deviceId]) ? db.history[deviceId] : [];
    const points = all.filter((p) => dateStr(p.ts) === date).sort((a, b) => a.ts - b.ts);

    let distanceM = 0;
    let walkSec = 0;
    let runSec = 0;
    let stillSec = 0;
    const places = {};
    for (let i = 0; i < points.length; i++) {
      const p = points[i];
      if (p.address && p.address.length > 0) {
        places[p.address] = (places[p.address] || 0) + 1;
      }
      if (i > 0) {
        const gap = Math.min(p.ts - points[i - 1].ts, 600000) / 1000; // 相邻间隔封顶10分钟
        const seg = haversine(points[i - 1].lat, points[i - 1].lng, p.lat, p.lng);
        if (seg < 2000) { // 跳点(虚拟位置切换)不计距离
          distanceM += seg;
        }
        if (p.motion === '步行') {
          walkSec += gap;
        } else if (p.motion === '跑步') {
          runSec += gap;
        } else if (p.motion === '静止') {
          stillSec += gap;
        }
      }
    }
    const topPlaces = Object.keys(places)
      .sort((a, b) => places[b] - places[a])
      .slice(0, 5)
      .map((addr) => ({ address: addr, count: places[addr] }));
    return json(res, 200, {
      code: 0,
      data: {
        deviceId: deviceId,
        nickname: db.memberNames[deviceId] || deviceId,
        date: date,
        points: points.length,
        distanceM: Math.round(distanceM),
        walkSec: Math.round(walkSec),
        runSec: Math.round(runSec),
        stillSec: Math.round(stillSec),
        places: topPlaces,
        startTs: points.length > 0 ? points[0].ts : 0,
        endTs: points.length > 0 ? points[points.length - 1].ts : 0
      }
    });
  }

  // 家庭组: create / join / leave / info
  if (req.method === 'POST' && urlPath === '/family/create') {
    return readBody(req, (b) => {
      if (!b || !validIdentity(b)) {
        return json(res, 400, { code: 400, msg: 'invalid identity fields' });
      }
      const existing = familyOf(b.deviceId);
      if (existing) {
        return json(res, 200, { code: 0, data: { code: existing } });
      }
      const newCode = genFamilyCode();
      db.families[newCode] = [b.deviceId];
      db.memberNames[b.deviceId] = b.nickname;
      persist();
      console.log(`家庭组创建: ${newCode} <- ${b.deviceId}(${b.nickname})`);
      json(res, 200, { code: 0, data: { code: newCode } });
    });
  }

  if (req.method === 'POST' && urlPath === '/family/join') {
    return readBody(req, (b) => {
      if (!b || !validIdentity(b) || !validFamilyCode(b.code)) {
        return json(res, 400, { code: 400, msg: 'invalid identity fields' });
      }
      const target = b.code;
      if (!Array.isArray(db.families[target])) {
        return json(res, 404, { code: 404, msg: '邀请码不存在, 请核对后重试' });
      }
      if (db.families[target].length >= FAMILY_CAP) {
        return json(res, 400, { code: 400, msg: '该家庭组成员已达上限(20)' });
      }
      const old = familyOf(b.deviceId);
      if (old && old !== target) {
        db.families[old] = db.families[old].filter((id) => id !== b.deviceId);
        if (db.families[old].length === 0) {
          delete db.families[old];
        }
      }
      if (!db.families[target].includes(b.deviceId)) {
        db.families[target].push(b.deviceId);
      }
      db.memberNames[b.deviceId] = b.nickname;
      persist();
      console.log(`设备加入: ${b.deviceId}(${b.nickname}) -> ${target}`);
      json(res, 200, { code: 0, data: { code: target } });
    });
  }

  if (req.method === 'POST' && urlPath === '/family/leave') {
    return readBody(req, (b) => {
      if (!b || typeof b.deviceId !== 'string') {
        return json(res, 400, { code: 400, msg: 'invalid deviceId' });
      }
      const old = familyOf(b.deviceId);
      if (old) {
        db.families[old] = db.families[old].filter((id) => id !== b.deviceId);
        if (db.families[old].length === 0) {
          delete db.families[old];
        }
        persist();
      }
      json(res, 200, { code: 0, msg: 'leaved' });
    });
  }

  // ---------- 家庭频道 ----------
  // GET /messages?code= -> 家庭留言(时间升序, 最多返回200条)
  if (req.method === 'GET' && urlPath === '/messages') {
    const code = query.get('code') || '';
    if (!validFamilyCode(code)) {
      return json(res, 400, { code: 400, msg: 'invalid code' });
    }
    const list = db.messages[code] || [];
    return json(res, 200, { code: 0, data: list.slice(-200) });
  }

  // POST /messages {code,deviceId,nickname,text}
  if (req.method === 'POST' && urlPath === '/messages') {
    return readBody(req, (b) => {
      if (!b || !validFamilyCode(b.code) || !validIdentity(b)
        || typeof b.text !== 'string' || b.text.trim().length === 0) {
        return json(res, 400, { code: 400, msg: 'invalid message fields' });
      }
      if (!Array.isArray(db.families[b.code]) || !db.families[b.code].includes(b.deviceId)) {
        return json(res, 403, { code: 403, msg: 'not in family' });
      }
      const text = b.text.trim().slice(0, 500);
      if (!Array.isArray(db.messages[b.code])) {
        db.messages[b.code] = [];
      }
      const msg = {
        id: 'm' + Date.now().toString(36) + Math.floor(Math.random() * 1e4).toString(36),
        deviceId: b.deviceId,
        nickname: b.nickname,
        text: text,
        ts: Date.now()
      };
      db.messages[b.code].push(msg);
      if (db.messages[b.code].length > 500) {
        db.messages[b.code] = db.messages[b.code].slice(-500);
      }
      persist();
      console.log(`频道消息: ${b.code} ${b.nickname}: ${text.slice(0, 30)}`);
      botReply(b.code, text);
      autoTaskFromMessage(b.code, b.deviceId, b.nickname, text);
      json(res, 200, { code: 0, data: msg });
    });
  }

  // ---------- 家庭账本 ----------
  // GET /bills?code= -> 账目列表(时间降序)
  if (req.method === 'GET' && urlPath === '/bills') {
    const code = query.get('code') || '';
    if (!validFamilyCode(code)) {
      return json(res, 400, { code: 400, msg: 'invalid code' });
    }
    const list = (db.bills[code] || []).slice().reverse();
    return json(res, 200, { code: 0, data: list });
  }

  // POST /bills {code,deviceId,nickname,category,amount,note}
  if (req.method === 'POST' && urlPath === '/bills') {
    return readBody(req, (b) => {
      if (!b || !validFamilyCode(b.code) || !validIdentity(b)
        || typeof b.category !== 'string'
        || typeof b.amount !== 'number' || !(b.amount >= 0) || b.amount > 100000000) {
        return json(res, 400, { code: 400, msg: 'invalid bill fields' });
      }
      if (!Array.isArray(db.families[b.code]) || !db.families[b.code].includes(b.deviceId)) {
        return json(res, 403, { code: 403, msg: 'not in family' });
      }
      if (!Array.isArray(db.bills[b.code])) {
        db.bills[b.code] = [];
      }
      const bill = {
        id: 'b' + Date.now().toString(36) + Math.floor(Math.random() * 1e4).toString(36),
        deviceId: b.deviceId,
        nickname: b.nickname,
        category: b.category.slice(0, 20),
        amount: Math.round(b.amount * 100) / 100,
        note: typeof b.note === 'string' ? b.note.trim().slice(0, 100) : '',
        ts: Date.now()
      };
      db.bills[b.code].push(bill);
      if (db.bills[b.code].length > 2000) {
        db.bills[b.code] = db.bills[b.code].slice(-2000);
      }
      persist();
      console.log(`账本新增: ${b.code} ${b.nickname} ${bill.category} ${bill.amount}元`);
      json(res, 200, { code: 0, data: bill });
    });
  }

  // POST /bills/del {deviceId, billId}
  if (req.method === 'POST' && urlPath === '/bills/del') {
    return readBody(req, (b) => {
      if (!b || typeof b.deviceId !== 'string' || typeof b.billId !== 'string') {
        return json(res, 400, { code: 400, msg: 'invalid fields' });
      }
      let removed = false;
      for (const code of Object.keys(db.bills)) {
        const before = db.bills[code].length;
        db.bills[code] = db.bills[code].filter((x) => !(x.id === b.billId && x.deviceId === b.deviceId));
        if (db.bills[code].length !== before) {
          removed = true;
        }
      }
      if (removed) {
        persist();
      }
      json(res, 200, { code: 0, msg: removed ? 'deleted' : 'not found' });
    });
  }

  if (req.method === 'GET' && urlPath === '/family/info') {
    const deviceId = query.get('deviceId') || '';
    return json(res, 200, { code: 0, data: { code: familyOf(deviceId) } });
  }

  // GET /weather?deviceId= -> 该成员最近一次自动天气
  if (req.method === 'GET' && urlPath === '/weather') {
    const deviceId = query.get('deviceId') || '';
    const w = db.weather[deviceId];
    if (!w) {
      return json(res, 200, { code: 0, data: null });
    }
    return json(res, 200, { code: 0, data: w });
  }

  // GET /briefings?code= -> 每日简报存档(新->旧, 最多14份)
  if (req.method === 'GET' && urlPath === '/briefings') {
    const code = query.get('code') || '';
    if (!validFamilyCode(code)) {
      return json(res, 400, { code: 400, msg: 'invalid code' });
    }
    const list = (db.briefings[code] || []).slice(-14).reverse();
    return json(res, 200, { code: 0, data: list });
  }

// ---------- 习惯引擎与AI分析端点 ----------
// GET /routine?code= -> 全成员作息模型+今日样本+偏离
if (req.method === 'GET' && urlPath === '/routine') {
  const code = query.get('code') || '';
  if (!validFamilyCode(code)) {
    return json(res, 400, { code: 400, msg: 'invalid code' });
  }
  const members = [];
  for (const id of (db.families[code] || [])) {
    const model = routineModelOf(id);
    const today = todaySampleOf(id);
    const devs = (model.ready && today) ? checkDeviations(code, id, model, today) : [];
    members.push({
      deviceId: id,
      nickname: db.memberNames[id] || '家人',
      model: model,
      today: today,
      deviations: devs
    });
  }
  return json(res, 200, { code: 0, data: members });
}

// GET /aianalysis?code= -> AI 分析存档(新->旧, 7条)
if (req.method === 'GET' && urlPath === '/aianalysis') {
  const code = query.get('code') || '';
  if (!validFamilyCode(code)) {
    return json(res, 400, { code: 400, msg: 'invalid code' });
  }
  const list = (db.aiAnalysis[code] || []).slice(-7).reverse();
  return json(res, 200, { code: 0, data: list });
}

// POST /routine/demo {deviceId} -> 灌14天演示样本(昨天活动量骤降)
if (req.method === 'POST' && urlPath === '/routine/demo') {
  return readBody(req, (b) => {
    if (!b || typeof b.deviceId !== 'string') {
      return json(res, 400, { code: 400, msg: 'invalid deviceId' });
    }
    if (!Array.isArray(db.routine[b.deviceId])) {
      db.routine[b.deviceId] = [];
    }
    const demoPlaces = ['河北省 沧州市 黄骅市 沧州交通学院', '河北省 沧州市 黄骅市 万锦星城', '河北省 沧州市 黄骅市 信源超市'];
    let added = 0;
    for (let i = 14; i >= 1; i--) {
      const d = new Date(Date.now() + 8 * 3600 * 1000 - i * 24 * 3600 * 1000);
      const dateStr = d.getUTCFullYear() + '-' + (d.getUTCMonth() + 1) + '-' + d.getUTCDate();
      if (db.routine[b.deviceId].some((x) => x.date === dateStr)) {
        continue;
      }
      const dist = i === 1 ? 600 : 2200 + Math.floor(Math.random() * 2600);
      const firstH = 7 + Math.floor(Math.random() * 2);
      const lastH = 20 + Math.floor(Math.random() * 3);
      const actMin = i === 1 ? 15 : 60 + Math.floor(Math.random() * 100);
      const h24 = new Array(24).fill(0);
      for (let k = firstH; k <= lastH; k++) {
        h24[k] = 1 + Math.floor(Math.random() * 5);
      }
      db.routine[b.deviceId].push({
        date: dateStr,
        dist: dist,
        activeMin: actMin,
        firstActive: firstH,
        lastActive: lastH,
        points: 40 + Math.floor(Math.random() * 60),
        places: [demoPlaces[Math.floor(Math.random() * demoPlaces.length)], '河北省 沧州市 黄骅市 万锦星城'],
        hourly: h24
      });
      added += 1;
    }
    persist();
    return json(res, 200, { code: 0, msg: 'demo samples added: ' + added });
  });
}

  // GET /story?code=&deviceId= -> 当日活动解读(停留段+推测做的事)
  if (req.method === 'GET' && urlPath === '/story') {
    const code = query.get('code') || '';
    const deviceId = query.get('deviceId') || '';
    if (!validFamilyCode(code) || deviceId.length === 0) {
      return json(res, 400, { code: 400, msg: 'invalid params' });
    }
    if (!Array.isArray(db.families[code]) || !db.families[code].includes(deviceId)) {
      return json(res, 403, { code: 403, msg: 'not in family' });
    }
    const item = storyGet(code, deviceId);
    return json(res, 200, { code: 0, data: item });
  }

  // GET /context?code=&viewer= -> 全家情境视图(按请求者隐私过滤)
  if (req.method === 'GET' && urlPath === '/context') {
    const code = query.get('code') || '';
    const viewer = query.get('viewer') || '';
    if (!validFamilyCode(code) || viewer.length === 0) {
      return json(res, 400, { code: 400, msg: 'invalid params' });
    }
    if (!Array.isArray(db.families[code]) || !db.families[code].includes(viewer)) {
      return json(res, 403, { code: 403, msg: 'not in family' });
    }
    return json(res, 200, { code: 0, data: contextView(code, viewer) });
  }

  // POST /context/set {code,deviceId,mode} -> 开启情境(自动结束上一个)
  if (req.method === 'POST' && urlPath === '/context/set') {
    return readBody(req, (b) => {
      if (!b || !validFamilyCode(b.code) || !validIdentity(b)
        || typeof b.mode !== 'string' || CONTEXT_MODES.indexOf(b.mode) < 0) {
        return json(res, 400, { code: 400, msg: 'invalid fields' });
      }
      if (!Array.isArray(db.families[b.code]) || !db.families[b.code].includes(b.deviceId)) {
        return json(res, 403, { code: 403, msg: 'not in family' });
      }
      const ctx = ctxOf(b.code, b.deviceId);
      const now = Date.now();
      if (ctx.current && ctx.current.mode === b.mode) {
        return json(res, 200, { code: 0, data: ctx.current });
      }
      ctxCloseCurrent(ctx, now);
      ctx.current = { mode: b.mode, startTs: now };
      persist();
      console.log(`情境开启: ${b.code} ${b.nickname} ${b.mode}`);
      return json(res, 200, { code: 0, data: ctx.current });
    });
  }

  // POST /context/clear {code,deviceId} -> 结束当前情境
  if (req.method === 'POST' && urlPath === '/context/clear') {
    return readBody(req, (b) => {
      if (!b || !validFamilyCode(b.code) || !validIdentity(b)) {
        return json(res, 400, { code: 400, msg: 'invalid fields' });
      }
      if (!Array.isArray(db.families[b.code]) || !db.families[b.code].includes(b.deviceId)) {
        return json(res, 403, { code: 403, msg: 'not in family' });
      }
      const ctx = ctxOf(b.code, b.deviceId);
      ctxCloseCurrent(ctx, Date.now());
      persist();
      return json(res, 200, { code: 0, msg: 'cleared' });
    });
  }

  // POST /context/privacy {code,deviceId,mode,hidden} -> 维度隐私开关
  if (req.method === 'POST' && urlPath === '/context/privacy') {
    return readBody(req, (b) => {
      if (!b || !validFamilyCode(b.code) || !validIdentity(b)
        || typeof b.mode !== 'string' || typeof b.hidden !== 'boolean'
        || CONTEXT_MODES.indexOf(b.mode) < 0) {
        return json(res, 400, { code: 400, msg: 'invalid fields' });
      }
      if (!Array.isArray(db.families[b.code]) || !db.families[b.code].includes(b.deviceId)) {
        return json(res, 403, { code: 403, msg: 'not in family' });
      }
      if (!db.contextPrivacy[b.code]) {
        db.contextPrivacy[b.code] = {};
      }
      if (!db.contextPrivacy[b.code][b.deviceId]) {
        db.contextPrivacy[b.code][b.deviceId] = {};
      }
      db.contextPrivacy[b.code][b.deviceId][b.mode] = b.hidden;
      persist();
      return json(res, 200, { code: 0, msg: 'privacy updated' });
    });
  }

  // GET /trends?code= -> 全成员近4周趋势
  if (req.method === 'GET' && urlPath === '/trends') {
    const code = query.get('code') || '';
    if (!validFamilyCode(code)) {
      return json(res, 400, { code: 400, msg: 'invalid code' });
    }
    const members = [];
    for (const id of (db.families[code] || [])) {
      members.push({
        deviceId: id,
        nickname: db.memberNames[id] || '家人',
        weeks: weeklyTrendsOf(id)
      });
    }
    return json(res, 200, { code: 0, data: members });
  }

  // GET /safety?code= -> 家庭安全看板
  if (req.method === 'GET' && urlPath === '/safety') {
    const code = query.get('code') || '';
    if (!validFamilyCode(code)) {
      return json(res, 400, { code: 400, msg: 'invalid code' });
    }
    const members = [];
    for (const id of (db.families[code] || [])) {
      members.push(safetyViewOf(code, id));
    }
    return json(res, 200, { code: 0, data: members });
  }

  // ---------- 服药 ----------
  if (req.method === 'GET' && urlPath === '/meds') {
    const code = query.get('code') || '';
    if (!validFamilyCode(code)) {
      return json(res, 400, { code: 400, msg: 'invalid code' });
    }
    return json(res, 200, { code: 0, data: db.meds[code] || [] });
  }

  if (req.method === 'POST' && urlPath === '/meds/add') {
    return readBody(req, (b) => {
      if (!b || !validFamilyCode(b.code) || !validIdentity(b)
        || typeof b.name !== 'string' || b.name.trim().length === 0
        || !Array.isArray(b.times) || b.times.length === 0) {
        return json(res, 400, { code: 400, msg: 'invalid fields' });
      }
      if (!Array.isArray(db.meds[b.code])) {
        db.meds[b.code] = [];
      }
      db.meds[b.code].push({
        id: 'md' + Date.now().toString(36),
        deviceId: b.deviceId,
        nickname: b.nickname,
        name: b.name.trim().slice(0, 40),
        times: b.times.filter((x) => /^\d{1,2}:\d{2}$/.test(String(x))).slice(0, 6),
        notified: {}
      });
      persist();
      return json(res, 200, { code: 0, msg: 'med added' });
    });
  }

  if (req.method === 'POST' && urlPath === '/meds/del') {
    return readBody(req, (b) => {
      if (!b || typeof b.id !== 'string') {
        return json(res, 400, { code: 400, msg: 'invalid id' });
      }
      for (const code of Object.keys(db.meds)) {
        db.meds[code] = (db.meds[code] || []).filter((x) => x.id !== b.id);
      }
      persist();
      return json(res, 200, { code: 0, msg: 'deleted' });
    });
  }

  // ---------- 知识库 ----------
  if (req.method === 'GET' && urlPath === '/kb') {
    const code = query.get('code') || '';
    if (!validFamilyCode(code)) {
      return json(res, 400, { code: 400, msg: 'invalid code' });
    }
    const list = (db.kb[code] || []).slice().reverse();
    return json(res, 200, { code: 0, data: list });
  }

  if (req.method === 'POST' && urlPath === '/kb/add') {
    return readBody(req, (b) => {
      if (!b || !validFamilyCode(b.code) || !validIdentity(b)
        || typeof b.title !== 'string' || b.title.trim().length === 0
        || typeof b.content !== 'string' || b.content.trim().length === 0) {
        return json(res, 400, { code: 400, msg: 'invalid fields' });
      }
      if (!Array.isArray(db.kb[b.code])) {
        db.kb[b.code] = [];
      }
      db.kb[b.code].push({
        id: 'kb' + Date.now().toString(36),
        deviceId: b.deviceId,
        nickname: b.nickname,
        title: b.title.trim().slice(0, 40),
        content: b.content.trim().slice(0, 300),
        ts: Date.now()
      });
      if (db.kb[b.code].length > 100) {
        db.kb[b.code] = db.kb[b.code].slice(-100);
      }
      persist();
      expandKbTags(db.kb[b.code][db.kb[b.code].length - 1]);
      return json(res, 200, { code: 0, msg: 'kb added' });
    });
  }

  if (req.method === 'POST' && urlPath === '/kb/del') {
    return readBody(req, (b) => {
      if (!b || typeof b.id !== 'string') {
        return json(res, 400, { code: 400, msg: 'invalid id' });
      }
      for (const code of Object.keys(db.kb)) {
        db.kb[code] = (db.kb[code] || []).filter((x) => x.id !== b.id);
      }
      persist();
      return json(res, 200, { code: 0, msg: 'deleted' });
    });
  }

  // ---------- 任务清单 ----------
  if (req.method === 'GET' && urlPath === '/tasks') {
    const code = query.get('code') || '';
    if (!validFamilyCode(code)) {
      return json(res, 400, { code: 400, msg: 'invalid code' });
    }
    const list = (db.tasks[code] || []).slice().reverse();
    return json(res, 200, { code: 0, data: list });
  }

  if (req.method === 'POST' && urlPath === '/tasks/add') {
    return readBody(req, (b) => {
      if (!b || !validFamilyCode(b.code) || !validIdentity(b)
        || typeof b.title !== 'string' || b.title.trim().length === 0
        || typeof b.assignee !== 'string' || !validFamilyCode(b.code)) {
        return json(res, 400, { code: 400, msg: 'invalid fields' });
      }
      if (!Array.isArray(db.families[b.code]) || !db.families[b.code].includes(b.assignee)) {
        return json(res, 400, { code: 400, msg: 'assignee not in family' });
      }
      if (!Array.isArray(db.tasks[b.code])) {
        db.tasks[b.code] = [];
      }
      db.tasks[b.code].push({
        id: 'tk' + Date.now().toString(36),
        title: b.title.trim().slice(0, 60),
        assignee: b.assignee,
        due: typeof b.due === 'string' ? b.due.slice(0, 30) : '',
        done: false,
        createdBy: b.deviceId,
        ts: Date.now()
      });
      if (db.tasks[b.code].length > 200) {
        db.tasks[b.code] = db.tasks[b.code].slice(-200);
      }
      persist();
      return json(res, 200, { code: 0, msg: 'task added' });
    });
  }

  if (req.method === 'POST' && urlPath === '/tasks/done') {
    return readBody(req, (b) => {
      if (!b || typeof b.id !== 'string') {
        return json(res, 400, { code: 400, msg: 'invalid id' });
      }
      for (const code of Object.keys(db.tasks)) {
        for (const t of (db.tasks[code] || [])) {
          if (t.id === b.id) {
            t.done = true;
          }
        }
      }
      persist();
      return json(res, 200, { code: 0, msg: 'done' });
    });
  }

  if (req.method === 'POST' && urlPath === '/tasks/del') {
    return readBody(req, (b) => {
      if (!b || typeof b.id !== 'string') {
        return json(res, 400, { code: 400, msg: 'invalid id' });
      }
      for (const code of Object.keys(db.tasks)) {
        db.tasks[code] = (db.tasks[code] || []).filter((x) => x.id !== b.id);
      }
      persist();
      return json(res, 200, { code: 0, msg: 'deleted' });
    });
  }

  // POST /ai/now {code} -> 强制触发 AI 日程分析 (演示用, 白天也能看真LLM输出)
  if (req.method === 'POST' && urlPath === '/ai/now') {
    return readBody(req, (b) => {
      if (!b || !validFamilyCode(b.code)) {
        return json(res, 400, { code: 400, msg: 'invalid code' });
      }
      const forceKey = 'ai:' + b.code + ':' + bjDateStr();
      delete db.aiDone[forceKey];
      dailyAiAnalysis(true);
      return json(res, 200, { code: 0, msg: 'AI analysis triggered (async, look at channel)' });
    });
  }

  // ---------- 物品保质期 ----------
  if (req.method === 'GET' && urlPath === '/items') {
    const code = query.get('code') || '';
    if (!validFamilyCode(code)) {
      return json(res, 400, { code: 400, msg: 'invalid code' });
    }
    return json(res, 200, { code: 0, data: db.items[code] || [] });
  }

  if (req.method === 'POST' && urlPath === '/items/add') {
    return readBody(req, (b) => {
      if (!b || !validFamilyCode(b.code) || !validIdentity(b)
        || typeof b.name !== 'string' || b.name.trim().length === 0
        || typeof b.expireDate !== 'string' || !/^\d{4}-\d{1,2}-\d{1,2}$/.test(b.expireDate.trim())) {
        return json(res, 400, { code: 400, msg: 'invalid fields (expireDate YYYY-M-D)' });
      }
      if (!Array.isArray(db.items[b.code])) {
        db.items[b.code] = [];
      }
      db.items[b.code].push({
        id: 'it' + Date.now().toString(36),
        name: b.name.trim().slice(0, 40),
        expireDate: b.expireDate.trim(),
        barcode: typeof b.barcode === 'string' ? b.barcode.trim().slice(0, 32) : '',
        deviceId: b.deviceId,
        nickname: b.nickname
      });
      if (db.items[b.code].length > 100) {
        db.items[b.code] = db.items[b.code].slice(-100);
      }
      persist();
      return json(res, 200, { code: 0, msg: 'item added' });
    });
  }

  if (req.method === 'POST' && urlPath === '/items/del') {
    return readBody(req, (b) => {
      if (!b || typeof b.id !== 'string') {
        return json(res, 400, { code: 400, msg: 'invalid id' });
      }
      for (const code of Object.keys(db.items)) {
        db.items[code] = (db.items[code] || []).filter((x) => x.id !== b.id);
      }
      persist();
      return json(res, 200, { code: 0, msg: 'deleted' });
    });
  }

  // ---------- 饮水提醒 ----------
  if (req.method === 'POST' && urlPath === '/water/set') {
    return readBody(req, (b) => {
      if (!b || !validFamilyCode(b.code) || !validIdentity(b) || typeof b.enabled !== 'boolean') {
        return json(res, 400, { code: 400, msg: 'invalid fields' });
      }
      if (!db.water[b.code]) {
        db.water[b.code] = {};
      }
      db.water[b.code][b.deviceId] = {
        enabled: b.enabled,
        intervalMin: typeof b.intervalMin === 'number' ? b.intervalMin : 60,
        lastTs: Date.now()
      };
      persist();
      return json(res, 200, { code: 0, msg: 'water reminder set' });
    });
  }

  // ---------- AI 每日计划 ----------
  if (req.method === 'GET' && urlPath === '/plan') {
    const code = query.get('code') || '';
    if (!validFamilyCode(code)) {
      return json(res, 400, { code: 400, msg: 'invalid code' });
    }
    const list = (db.dayPlans[code] || []).slice(-5).reverse();
    return json(res, 200, { code: 0, data: list });
  }

  if (req.method === 'POST' && urlPath === '/plan/now') {
    return readBody(req, (b) => {
      if (!b || !validFamilyCode(b.code)) {
        return json(res, 400, { code: 400, msg: 'invalid code' });
      }
      const forceKey = 'plan:' + b.code + ':' + bjDateStr();
      delete db.aiDone[forceKey];
      dailyPlan(true);
      return json(res, 200, { code: 0, msg: 'plan triggered (async)' });
    });
  }

  // ---------- 智能家居 (模拟) ----------
  if (req.method === 'GET' && urlPath === '/iot') {
    const code = query.get('code') || '';
    if (!validFamilyCode(code)) {
      return json(res, 400, { code: 400, msg: 'invalid code' });
    }
    if (!Array.isArray(db.iot[code])) {
      db.iot[code] = [
        { id: 'iot-lamp', name: '客厅灯', type: 'lamp', on: false },
        { id: 'iot-ac', name: '空调', type: 'ac', on: false },
        { id: 'iot-plug', name: '智能插座', type: 'plug', on: false }
      ];
      persist();
    }
    return json(res, 200, { code: 0, data: { devices: db.iot[code], rules: db.iotRules[code] || {} } });
  }

  if (req.method === 'POST' && urlPath === '/iot/toggle') {
    return readBody(req, (b) => {
      if (!b || !validFamilyCode(b.code) || typeof b.id !== 'string' || typeof b.on !== 'boolean') {
        return json(res, 400, { code: 400, msg: 'invalid fields' });
      }
      for (const d of (db.iot[b.code] || [])) {
        if (d.id === b.id) {
          d.on = b.on;
        }
      }
      persist();
      return json(res, 200, { code: 0, msg: 'toggled' });
    });
  }

  if (req.method === 'POST' && urlPath === '/iot/rule') {
    return readBody(req, (b) => {
      if (!b || !validFamilyCode(b.code) || typeof b.kind !== 'string' || (b.kind !== 'onArrive' && b.kind !== 'onLeave')) {
        return json(res, 400, { code: 400, msg: 'invalid fields' });
      }
      if (!db.iotRules[b.code]) {
        db.iotRules[b.code] = {};
      }
      db.iotRules[b.code][b.kind] = typeof b.iotId === 'string' ? b.iotId : null;
      persist();
      return json(res, 200, { code: 0, msg: 'rule set' });
    });
  }

  // POST /battery {code,deviceId,nickname,level,charging} -> 电量上报+守护
  if (req.method === 'POST' && urlPath === '/battery') {
    return readBody(req, (b) => {
      if (!b || !validFamilyCode(b.code) || !validIdentity(b)
        || typeof b.level !== 'number' || b.level < 0 || b.level > 100) {
        return json(res, 400, { code: 400, msg: 'invalid fields' });
      }
      if (!Array.isArray(db.families[b.code]) || !db.families[b.code].includes(b.deviceId)) {
        return json(res, 403, { code: 403, msg: 'not in family' });
      }
      batteryReport(b.code, b.deviceId, b.nickname, Math.round(b.level), b.charging === true);
      return json(res, 200, { code: 0, msg: 'battery reported' });
    });
  }

  // ---------- 智能快递 ----------
  // POST /parcels/parse {text} -> 解析快递通知文本 (纯正则, 不耗 AI)
  if (req.method === 'POST' && urlPath === '/parcels/parse') {
    return readBody(req, (b) => {
      if (!b || typeof b.text !== 'string' || b.text.trim().length === 0) {
        return json(res, 400, { code: 400, msg: 'text required' });
      }
      const parsed = parseParcelText(b.text.slice(0, 1000));
      return json(res, 200, { code: 0, data: parsed });
    });
  }

  if (req.method === 'GET' && urlPath === '/parcels') {
    const code = query.get('code') || '';
    if (!validFamilyCode(code)) {
      return json(res, 400, { code: 400, msg: 'invalid code' });
    }
    const list = (db.parcels[code] || []).slice().reverse();
    return json(res, 200, { code: 0, data: list });
  }

  // POST /parcels/add -> 添加快递并自动创建取件任务
  if (req.method === 'POST' && urlPath === '/parcels/add') {
    return readBody(req, (b) => {
      if (!b || !validFamilyCode(b.code) || !validIdentity(b)
        || typeof b.pickupCode !== 'string' || b.pickupCode.trim().length === 0) {
        return json(res, 400, { code: 400, msg: 'pickupCode required' });
      }
      if (!Array.isArray(db.parcels[b.code])) {
        db.parcels[b.code] = [];
      }
      const parcel = {
        id: 'pc' + Date.now().toString(36),
        pickupCode: b.pickupCode.trim().slice(0, 20),
        trackingNo: typeof b.trackingNo === 'string' ? b.trackingNo.trim().slice(0, 30) : '',
        company: typeof b.company === 'string' ? b.company.trim().slice(0, 10) : '',
        station: typeof b.station === 'string' ? b.station.trim().slice(0, 40) : '',
        status: '待取件',
        source: typeof b.source === 'string' ? b.source.slice(0, 10) : '手动',
        deviceId: b.deviceId,
        nickname: b.nickname,
        ts: Date.now(),
        pickedAt: 0,
        taskId: ''
      };
      // 自动创建取件任务 (指派给添加者)
      if (!Array.isArray(db.tasks[b.code])) {
        db.tasks[b.code] = [];
      }
      const task = {
        id: 'tk' + Date.now().toString(36) + 'p',
        title: '取快递 ' + parcel.pickupCode + (parcel.station.length > 0 ? ' @' + parcel.station : ''),
        assignee: b.deviceId,
        due: '',
        done: false,
        createdBy: b.deviceId,
        ts: Date.now()
      };
      db.tasks[b.code].push(task);
      parcel.taskId = task.id;
      db.parcels[b.code].push(parcel);
      if (db.parcels[b.code].length > 100) {
        db.parcels[b.code] = db.parcels[b.code].slice(-100);
      }
      persist();
      // 有单号则立即查一次轨迹补全驿站/取件码/状态
      if (parcel.trackingNo.length >= 6) {
        const com = parcel.com ? parcel.company : guessCom(parcel.trackingNo);
        queryKd100(com || guessCom(parcel.trackingNo), parcel.trackingNo, (data) => {
          if (data && applyTrackToParcel(b.code, parcel, data)) {
            persist();
          }
        });
      }
      console.log('快递已录入: ' + parcel.pickupCode + ' (' + parcel.source + ')');
      return json(res, 200, { code: 0, data: parcel });
    });
  }

  // POST /parcels/pick {code, id} -> 标记已取件 + 完成对应任务
  if (req.method === 'POST' && urlPath === '/parcels/pick') {
    return readBody(req, (b) => {
      if (!b || typeof b.id !== 'string') {
        return json(res, 400, { code: 400, msg: 'invalid id' });
      }
      let picked = null;
      for (const code of Object.keys(db.parcels)) {
        for (const p of (db.parcels[code] || [])) {
          if (p.id === b.id) {
            p.status = '已取件';
            p.pickedAt = Date.now();
            picked = p;
            // 完成任务
            for (const t of (db.tasks[code] || [])) {
              if (t.id === p.taskId) {
                t.done = true;
              }
            }
            if (validFamilyCode(code)) {
              pushChannelMessage(code, BOT_ID, BOT_NAME,
                '✅ ' + (p.nickname || '家人') + ' 已取快递 (取件码 ' + p.pickupCode + ')');
            }
          }
        }
      }
      persist();
      return json(res, 200, { code: 0, data: picked });
    });
  }

  if (req.method === 'POST' && urlPath === '/parcels/del') {
    return readBody(req, (b) => {
      if (!b || typeof b.id !== 'string') {
        return json(res, 400, { code: 400, msg: 'invalid id' });
      }
      for (const code of Object.keys(db.parcels)) {
        db.parcels[code] = (db.parcels[code] || []).filter((x) => x.id !== b.id);
      }
      persist();
      return json(res, 200, { code: 0, msg: 'deleted' });
    });
  }

  // POST /items/parse {text} -> 解析小票/标签文本 (名称+到期日)
  if (req.method === 'POST' && urlPath === '/items/parse') {
    return readBody(req, (b) => {
      if (!b || typeof b.text !== 'string' || b.text.trim().length === 0) {
        return json(res, 400, { code: 400, msg: 'text required' });
      }
      const parsed = parseItemText(b.text.slice(0, 1000));
      return json(res, 200, { code: 0, data: parsed });
    });
  }

  // POST /parcels/query {code, id} -> 手动刷新物流轨迹
  if (req.method === 'POST' && urlPath === '/parcels/query') {
    return readBody(req, (b) => {
      if (!b || typeof b.id !== 'string') {
        return json(res, 400, { code: 400, msg: 'invalid id' });
      }
      let target = null;
      for (const c of Object.keys(db.parcels)) {
        for (const p of (db.parcels[c] || [])) {
          if (p.id === b.id) {
            target = p;
            break;
          }
        }
      }
      if (!target || !target.trackingNo || target.trackingNo.length < 6) {
        return json(res, 400, { code: 400, msg: 'no tracking number' });
      }
      const com = target.com || guessCom(target.trackingNo);
      queryKd100(com, target.trackingNo, (data) => {
        if (data && applyTrackToParcel(b.code || '', target, data)) {
          persist();
        }
        return json(res, 200, { code: 0, data: target });
      });
    });
  }

  // POST /weather/now -> 强制刷新天气播报 (演示用)
  if (req.method === 'POST' && urlPath === '/weather/now') {
    return readBody(req, (b) => {
      if (!b || !validFamilyCode(b.code)) {
        return json(res, 400, { code: 400, msg: 'invalid code' });
      }
      // 清当日 weather 记录以强制重发
      for (const id of Object.keys(db.devices)) {
        if (db.weather[id]) {
          db.weather[id].daySent = '';
        }
      }
      refreshWeatherAll();
      return json(res, 200, { code: 0, msg: 'weather refresh triggered' });
    });
  }

  // POST /meds/parse {text} -> 解析药盒文字 (药品名+剂量)
  if (req.method === 'POST' && urlPath === '/meds/parse') {
    return readBody(req, (b) => {
      if (!b || typeof b.text !== 'string' || b.text.trim().length === 0) {
        return json(res, 400, { code: 400, msg: 'text required' });
      }
      const parsed = parseMedText(b.text.slice(0, 800));
      return json(res, 200, { code: 0, data: parsed });
    });
  }

  json(res, 404, { code: 404, msg: 'not found' });
});

// ---------- 天气守护 + 每日简报 (全自动, 无需人工输入) ----------
const WMO_TEXT = {
  0: '晴', 1: '多云', 2: '多云', 3: '阴',
  45: '有雾', 48: '雾凇',
  51: '毛毛雨', 53: '毛毛雨', 55: '毛毛雨',
  61: '小雨', 63: '中雨', 65: '大雨', 66: '冻雨', 67: '冻雨',
  71: '小雪', 73: '中雪', 75: '大雪', 77: '雪粒',
  80: '阵雨', 81: '阵雨', 82: '强阵雨',
  85: '阵雪', 86: '阵雪',
  95: '雷阵雨', 96: '雷阵雨伴冰雹', 99: '雷阵雨伴冰雹'
};

function wmoText(code) {
  return WMO_TEXT[code] !== undefined ? WMO_TEXT[code] : '天气未知';
}

// 恶劣天气类别(空串=正常)
function wmoBad(code, windKmh) {
  if ((code >= 51 && code <= 67) || (code >= 71 && code <= 77)
    || (code >= 80 && code <= 86) || code >= 95) {
    return '雨雪天气';
  }
  if (code === 45 || code === 48) {
    return '有雾';
  }
  if (windKmh >= 30) {
    return '大风';
  }
  return '';
}

// 北京时间
function bjNow() {
  return new Date(Date.now() + 8 * 3600 * 1000);
}

function bjDateStr(d) {
  const x = d || bjNow();
  return `${x.getUTCFullYear()}-${x.getUTCMonth() + 1}-${x.getUTCDate()}`;
}

// 对所有在网成员刷新天气; 每日首条播报, 恶劣天气变化加发提醒
function refreshWeatherAll() {
  for (const id of Object.keys(db.devices)) {
    const dev = db.devices[id];
    const code = familyOf(id);
    if (!code || db.privacy[id] === true) {
      continue;
    }
    const lat = dev.latitude;
    const lng = dev.longitude;
    if (typeof lat !== 'number' || typeof lng !== 'number'
      || (lat === 0 && lng === 0)) {
      continue;
    }
    // 城市名: 优先用服务器 geocode 缓存的"省 市 区"格式提取, 失败再从上报地址提
    serverGeocode(lat, lng, (stdAddr) => {
    const cityName = extractCity(stdAddr.length > 0 ? stdAddr : dev.address) || '所在城市';
    // 高德天气 + 和风 AQI + 分钟级降水
    amapWeather(cityName, (w) => {
      if (!w) {
        return;
      }
      qweatherAir(lat, lng, (air) => {
        qweatherRain(lat, lng, (rain) => {
          const text = w.text;
          const bad = amapBad(text, w.windpower);
          const city = cityName;
          const today = bjDateStr();
          const prev = db.weather[id] || {};
          const airText = air ? (`，空气质量${air.category} AQI${air.aqi}`) : '';
          const rainSum = rain ? rain.summary : '';
          const rainHit = rainSum.length > 0 && /雨|雪/.test(rainSum) && !/无降水/.test(rainSum);
          let send = null;
          if (prev.daySent !== today) {
            send = `🌤 ${city}今日${text} ${w.temp}°C`
              + (bad.length > 0 ? `, ${bad}, 出行注意` : '')
              + ` (湿度${w.humidity}% ${w.wind}${airText})`
              + (rainHit ? `｜⏰ ${rainSum}` : '');
          } else if (bad.length > 0 && prev.wtext !== text) {
            send = `⚠️ 天气变化提醒: ${city}转为${text}(${bad}), ${dev.nickname || '家人'}出行注意安全`;
          }
          // 降水变化提醒 (同一 summary 只推一次)
          if (rainHit && prev.rainSummary !== rainSum) {
            const rainSend = `⏰ 降水提醒: ${rainSum}，${db.memberNames[id] || '家人'}出行记得带伞`;
            pushChannelMessage(code, BOT_ID, BOT_NAME, rainSend);
          }
          db.weather[id] = {
            city: city, temp: w.temp, wtext: text, daySent: today,
            rainSummary: rainSum, aqi: air ? air.aqi : ''
          };
          if (send) {
            pushChannelMessage(code, id, dev.nickname || '家人', send);
          }
          persist();
        });
      });
    });
    });
  }
}

// ---------- 守护小助手: 家庭 AI 助理 ----------
const BOT_ID = 'fg-family-bot';
const BOT_NAME = '守护小助手';

// 频道消息 -> 解析指令并延迟回复 (不匹配则沉默, 避免刷屏)
function botReply(code, rawText) {
  setTimeout(() => {
    const reply = buildBotReply(code, rawText);
    if (reply) {
      pushChannelMessage(code, BOT_ID, BOT_NAME, reply);
      persist();
      console.log(`小助手回复 ${code}: ${reply.slice(0, 40)}`);
    }
  }, 900);
}

function memberByName(code, queryName) {
  for (const id of (db.families[code] || [])) {
    const name = db.memberNames[id] || '';
    if (name.length > 0 && (name === queryName || name.includes(queryName))) {
      return id;
    }
  }
  return null;
}

// 今日移动距离统计
function todayMoveOf(deviceId) {
  const today = bjDateStr();
  let dist = 0;
  let prev = null;
  const pts = (db.history[deviceId] || [])
    .filter((p) => bjDateStr(new Date(p.ts + 8 * 3600 * 1000)) === today)
    .sort((a, b) => a.ts - b.ts);
  for (const p of pts) {
    if (prev && p.ts - prev.ts > 0 && p.ts - prev.ts < 10 * 60 * 1000) {
      dist += haversine(prev.lat, prev.lng, p.lat, p.lng);
    }
    prev = p;
  }
  return { dist: Math.round(dist), count: pts.length };
}

function buildBotReply(code, rawText) {
  const t = rawText.trim();
  // 1) 成员位置: "X在哪" / "X位置" / "X呢"
  const mLoc = t.match(/([\u4e00-\u9fa5a-zA-Z0-9]{1,8})(?:在哪|位置|在哪里|呢\s*[?？!！]*$)/);
  if (mLoc && mLoc[1] !== '我' && mLoc[1] !== '天气') {
    const id = memberByName(code, mLoc[1]);
    if (id) {
      const d = db.devices[id];
      if (!d) {
        return `暂时没有 ${mLoc[1]} 的位置数据, 等 ta 开启监控后我就能看到啦`;
      }
      const agoMin = Math.max(0, Math.round((Date.now() - (d.receivedAt || d.timestamp)) / 60000));
      const place = d.address.length > 0 ? d.address : `${d.latitude.toFixed(3)}, ${d.longitude.toFixed(3)}`;
      return `📍 ${db.memberNames[id]} 当前在 ${place} (${agoMin < 1 ? '刚刚' : agoMin + ' 分钟前'}上报)`;
    }
  }
  // 1.5) 知识库查询
  if (db.kb[code] && db.kb[code].length > 0) {
    const hits = kbSearch(code, t);
    if (hits.length > 0) {
      const lines = [];
      for (const h of hits) {
        lines.push('📖 ' + h.title + ': ' + h.content.slice(0, 60));
      }
      return lines.join('\n');
    }
  }
  if (/知识库/.test(t) && db.kb[code] && db.kb[code].length > 0) {
    const lines = [];
    for (const h of (db.kb[code] || []).slice(0, 5)) {
      lines.push('· ' + h.title);
    }
    return '📖 家庭知识库现有 ' + db.kb[code].length + ' 条:\n' + lines.join('\n') + '\n直接问我条目标题即可查询~';
  }
  // 2) 天气
  if (/天气|气温|温度|下雨|下雪|冷不冷|热不热/.test(t)) {
    const parts = [];
    for (const id of (db.families[code] || [])) {
      const w = db.weather[id];
      if (w) {
        parts.push(`${db.memberNames[id] || '家人'}所在地 ${w.city}: ${w.wtext} ${w.temp}°C`);
      }
    }
    if (parts.length === 0) {
      return '🌤 天气数据还在采集中, 稍后再问我吧~';
    }
    return '🌤 ' + parts.join('\n');
  }
  // 3) 今日活动量
  if (/走了|距离|步数|活动量|运动|公里/.test(t)) {
    const parts = [];
    for (const id of (db.families[code] || [])) {
      const st = todayMoveOf(id);
      if (st.count > 0) {
        parts.push(`${db.memberNames[id] || '家人'} 今日移动 ${(st.dist / 1000).toFixed(1)} 公里 (${st.count} 个轨迹点)`);
      }
    }
    if (parts.length === 0) {
      return '🏃 今天还没有轨迹数据, 开启监控后我帮你统计~';
    }
    return '🏃 ' + parts.join('\n');
  }
  // 4) 最近简报
  if (/简报|总结|汇总/.test(t)) {
    const list = db.briefings[code] || [];
    if (list.length === 0) {
      return '📋 还没有生成过简报, 每天 8:00 我会自动汇总昨天的家庭动态~';
    }
    return list[list.length - 1].text;
  }
  // 5) 帮助/问候
  if (/帮助|功能|指令|你能做什么|你是谁|hi|hello|你好|在吗|在不在/i.test(t)) {
    return '🤖 我是守护小助手, 试试对我说:\n· 「爸爸在哪」 查家人位置\n· 「天气」 查家人所在地天气\n· 「今天走了多少」 查活动量\n· 「简报」 查最近安全简报\n平时我也会自动播报行程/围栏/天气/简报哦';
  }
  if (/谢谢|辛苦|thanks|thank/i.test(t)) {
    return '不客气, 守护家人是我的职责~ 💪';
  }
  return null;
}

// 每日智能洞察: 新地点自动发现 (今日首次出现的地址)
function dailyInsights() {
  const today = bjDateStr();
  for (const code of Object.keys(db.families)) {
    for (const id of db.families[code]) {
      const seen = new Set();
      for (const p of (db.history[id] || [])) {
        const d = bjDateStr(new Date(p.ts + 8 * 3600 * 1000));
        if (d !== today && p.address && !COORD_RE.test(p.address)) {
          seen.add(p.address);
        }
      }
      for (const p of (db.history[id] || [])) {
        const d = bjDateStr(new Date(p.ts + 8 * 3600 * 1000));
        if (d === today && p.address && !COORD_RE.test(p.address) && !seen.has(p.address)) {
          const key = code + ':' + id + ':' + p.address;
          if (!db.newPlaceSent[key]) {
            db.newPlaceSent[key] = true;
            pushChannelMessage(code, BOT_ID, BOT_NAME,
              `🧭 智能洞察: 发现 ${db.memberNames[id] || '家人'} 的新地点 — ${p.address}`);
          }
        }
      }
    }
  }
  persist();
}

// 周一 8 点后: 过去 7 天家庭周报
function weeklyReport() {
  const now = bjNow();
  if (now.getUTCDay() !== 1 || now.getUTCHours() < 8) {
    return;
  }
  const key = 'week:' + bjDateStr();
  if (db.weeklyDone[key]) {
    return;
  }
  const since = Date.now() - 7 * 24 * 3600 * 1000;
  for (const code of Object.keys(db.families)) {
    const lines = [];
    for (const id of db.families[code]) {
      let dist = 0;
      let activeMs = 0;
      let prev = null;
      const pts = (db.history[id] || []).filter((p) => p.ts >= since).sort((a, b) => a.ts - b.ts);
      const days = new Set();
      for (const p of pts) {
        days.add(bjDateStr(new Date(p.ts + 8 * 3600 * 1000)));
        if (prev && p.ts - prev.ts > 0 && p.ts - prev.ts < 10 * 60 * 1000) {
          dist += haversine(prev.lat, prev.lng, p.lat, p.lng);
          if (p.motion !== '静止') {
            activeMs += Math.min(p.ts - prev.ts, 10 * 60 * 1000);
          }
        }
        prev = p;
      }
      if (pts.length === 0) {
        continue;
      }
      // 久坐段 (连续静止 >= 60 分钟) + 夜间静止 (睡眠估算)
      let sitRuns = 0;
      let stillStart = 0;
      let stillLast = 0;
      let nightStillMs = 0;
      for (const p of pts) {
        const h = new Date(p.ts + 8 * 3600 * 1000).getUTCHours();
        if (p.motion === '静止') {
          if (stillStart === 0) {
            stillStart = p.ts;
          }
          stillLast = p.ts;
          if (h >= 23 || h < 6) {
            nightStillMs += 5 * 60 * 1000;
          }
        } else {
          if (stillStart > 0 && stillLast - stillStart >= 60 * 60 * 1000) {
            sitRuns += 1;
          }
          stillStart = 0;
          stillLast = 0;
        }
      }
      if (stillStart > 0 && stillLast - stillStart >= 60 * 60 * 1000) {
        sitRuns += 1;
      }
      lines.push(`${db.memberNames[id] || '家人'}: 移动 ${(dist / 1000).toFixed(1)} 公里 · 活跃 ${(activeMs / 3600000).toFixed(1)} 小时 · 久坐 ${sitRuns} 次 · 夜间静止 ${(nightStillMs / 3600000).toFixed(1)} 小时 · 有记录 ${days.size} 天`);
    }
    if (lines.length > 0) {
      const tasks = db.tasks[code] || [];
      const doneN = tasks.filter((t) => t.done).length;
      if (tasks.length > 0) {
        lines.push(`家庭事务: 任务完成 ${doneN}/${tasks.length}`);
      }
      pushChannelMessage(code, BOT_ID, BOT_NAME,
        '💚 家庭健康周报 (近 7 天)\n' + lines.join('\n'));
    }
  }
  db.weeklyDone[key] = true;
  console.log('家庭周报已生成');
  persist();
}

function generateBriefingsFor(yesterdayStr) {
  for (const code of Object.keys(db.families)) {
    const key = `${code}:${yesterdayStr}`;
    if (db.briefingDone[key]) {
      continue;
    }
    const lines = [];
    for (const id of db.families[code]) {
      const pts = (db.history[id] || []).filter((p) => {
        return bjDateStr(new Date(p.ts + 8 * 3600 * 1000)) === yesterdayStr;
      });
      if (pts.length === 0) {
        continue;
      }
      const asc = pts.slice().sort((a, b) => a.ts - b.ts);
      let dist = 0;
      let activeMs = 0;
      for (let i = 1; i < asc.length; i++) {
        const gap = asc[i].ts - asc[i - 1].ts;
        if (gap > 0 && gap < 10 * 60 * 1000) {
          dist += haversine(asc[i - 1].lat, asc[i - 1].lng, asc[i].lat, asc[i].lng);
          if (asc[i].motion !== '静止') {
            activeMs += Math.min(gap, 10 * 60 * 1000);
          }
        }
      }
      const places = {};
      for (const p of asc) {
        if (p.address && !COORD_RE.test(p.address)) {
          places[p.address] = (places[p.address] || 0) + 1;
        }
      }
      const top = Object.keys(places).sort((a, b) => places[b] - places[a]).slice(0, 2);
      const nickname = db.memberNames[id] || id.slice(0, 8);
      let line = `${nickname}: 移动 ${(dist / 1000).toFixed(1)} 公里`
        + ` · 活跃 ${(activeMs / 3600000).toFixed(1)} 小时`;
      if (top.length > 0) {
        line += ` · 常去 ${top.join('、')}`;
      }
      lines.push(line);
    }
    if (lines.length === 0) {
      continue; // 昨日无数据不生成
    }
    const text = `📋 家庭安全简报 (${yesterdayStr})\n` + lines.join('\n');
    if (!Array.isArray(db.briefings[code])) {
      db.briefings[code] = [];
    }
    db.briefings[code].push({ date: yesterdayStr, text: text, ts: Date.now() });
    if (db.briefings[code].length > 60) {
      db.briefings[code] = db.briefings[code].slice(-60);
    }
    // 发到家庭频道(取第一条作为消息正文, 完整版存档)
    if (Array.isArray(db.families[code]) && db.families[code].length > 0) {
      pushChannelMessage(code, db.families[code][0], '守护助手', text);
    }
    db.briefingDone[key] = true;
    console.log(`每日简报已生成: ${key}`);
  }
}

// 北京时间 8 点后首次检查 -> 生成昨日简报
function checkBriefing() {
  const now = bjNow();
  if (now.getUTCHours() < 8) {
    return;
  }
  const yesterday = bjDateStr(new Date(Date.now() + 8 * 3600 * 1000 - 24 * 3600 * 1000));
  generateBriefingsFor(yesterday);
  dailyInsights();
  weeklyReport();
  generateRoutineSamples(yesterday);
  dailyAiAnalysis();
  itemsDailyCheck();
  parcelsDailyCheck();
  dailyPlan(false);
  // LLM 终版活动解读: 为每个成员生成并推送频道
  if (bjNow().getUTCHours() >= 21) {
    const todayStr2 = bjDateStr();
    for (const code2 of Object.keys(db.families)) {
      for (const id2 of db.families[code2]) {
        llmStory(id2, todayStr2, (out) => {
          if (!db.stories[code2]) {
            db.stories[code2] = {};
          }
          db.stories[code2][id2] = { date: todayStr2, text: out, source: 'llm', ts: Date.now() };
          pushChannelMessage(code2, BOT_ID, BOT_NAME, '🧠 今日活动解读 (' + (db.memberNames[id2] || '家人') + ')\n' + out);
          persist();
        });
      }
    }
  }
}

// 定时任务 + 启动立即执行一次
setInterval(refreshWeatherAll, 30 * 60 * 1000);
setInterval(checkBriefing, 60 * 60 * 1000);
setInterval(checkMeds, 30 * 1000);
setInterval(checkTaskDue, 30 * 1000);
setInterval(waterCheck, 30 * 60 * 1000);
setInterval(parcelTrackRefresh, 30 * 60 * 1000);
setInterval(fenceSuggestCheck, 30 * 60 * 1000);
setInterval(checkWeatherWarnings, 60 * 60 * 1000);
setTimeout(checkWeatherWarnings, 30 * 1000);
setTimeout(() => {
  refreshWeatherAll();
  checkBriefing();
}, 5 * 1000);

// ---------- 习惯学习引擎 ----------
// 昨日 -> 日样本
function daySampleOf(deviceId, dateStr) {
  const pts = (db.history[deviceId] || [])
    .filter((p) => bjDateStr(new Date(p.ts + 8 * 3600 * 1000)) === dateStr)
    .sort((a, b) => a.ts - b.ts);
  if (pts.length === 0) {
    return null;
  }
  let dist = 0;
  let activeMs = 0;
  let prev = null;
  const hourly = new Array(24).fill(0);
  const places = {};
  for (const p of pts) {
    const h = new Date(p.ts + 8 * 3600 * 1000).getUTCHours();
    hourly[h] += 1;
    if (p.address && !COORD_RE.test(p.address)) {
      places[p.address] = (places[p.address] || 0) + 1;
    }
    if (prev && p.ts - prev.ts > 0 && p.ts - prev.ts < 10 * 60 * 1000) {
      dist += haversine(prev.lat, prev.lng, p.lat, p.lng);
      if (p.motion !== '静止') {
        activeMs += Math.min(p.ts - prev.ts, 10 * 60 * 1000);
      }
    }
    prev = p;
  }
  let firstH = -1;
  let lastH = -1;
  for (let i = 0; i < 24; i++) {
    if (hourly[i] > 0) {
      if (firstH < 0) {
        firstH = i;
      }
      lastH = i;
    }
  }
  return {
    date: dateStr,
    dist: Math.round(dist),
    activeMin: Math.round(activeMs / 60000),
    firstActive: firstH,
    lastActive: lastH,
    points: pts.length,
    places: Object.entries(places).sort((a, b) => b[1] - a[1]).slice(0, 3).map((x) => x[0]),
    hourly: hourly
  };
}

function generateRoutineSamples(dateStr) {
  for (const code of Object.keys(db.families)) {
    for (const id of db.families[code]) {
      if (!Array.isArray(db.routine[id])) {
        db.routine[id] = [];
      }
      if (db.routine[id].some((x) => x.date === dateStr)) {
        continue;
      }
      const smp = daySampleOf(id, dateStr);
      if (smp) {
        db.routine[id].push(smp);
        if (db.routine[id].length > 30) {
          db.routine[id] = db.routine[id].slice(-30);
        }
      }
    }
  }
  persist();
}

// 作息模型: 近14天日样本聚合
function routineModelOf(deviceId) {
  const samples = (db.routine[deviceId] || []).slice(-14);
  if (samples.length < 5) {
    return { ready: false, days: samples.length };
  }
  const dists = samples.map((x) => x.dist).filter((x) => x > 0);
  const mean = dists.length > 0 ? dists.reduce((a, b) => a + b, 0) / dists.length : 0;
  const nightCount = {};
  for (const p of (db.history[deviceId] || [])) {
    const h = new Date(p.ts + 8 * 3600 * 1000).getUTCHours();
    if ((h >= 23 || h < 6) && p.address && !COORD_RE.test(p.address)) {
      nightCount[p.address] = (nightCount[p.address] || 0) + 1;
    }
  }
  let home = '';
  const nightTop = Object.entries(nightCount).sort((a, b) => b[1] - a[1]);
  if (nightTop.length > 0) {
    home = nightTop[0][0];
  }
  const placeCount = {};
  for (const smp of samples) {
    for (const pl of smp.places) {
      placeCount[pl] = (placeCount[pl] || 0) + 1;
    }
  }
  const topPlaces = Object.entries(placeCount).sort((a, b) => b[1] - a[1]).slice(0, 3).map((x) => x[0]);
  const actHours = [];
  for (let i = 0; i < 24; i++) {
    let sum = 0;
    for (const smp of samples) {
      sum += smp.hourly ? smp.hourly[i] : 0;
    }
    actHours.push(sum);
  }
  return {
    ready: true,
    days: samples.length,
    distMean: Math.round(mean),
    distLow: Math.round(mean * 0.4),
    home: home,
    homeCoord: homeCoordOf(deviceId),
    topPlaces: topPlaces,
    activeHours: actHours
  };
}

// 今日样本(实时聚合)
function todaySampleOf(deviceId) {
  return daySampleOf(deviceId, bjDateStr());
}

// 偏离检测
function checkDeviations(code, deviceId, model, today) {
  const out = [];
  if (!model.ready || !today) {
    return out;
  }
  const todayStr = bjDateStr();
  const nowH = bjNow().getUTCHours();
  // 1) 活动量骤降
  if (nowH >= 18 && today.dist < model.distLow && today.points >= 3) {
    const wkey = code + ':' + deviceId + ':dist:' + todayStr;
    if (!db.routineWarn[wkey]) {
      db.routineWarn[wkey] = true;
      out.push('活动量骤降: 今日仅 ' + today.dist + ' 米 (基线 ' + model.distMean + ' 米), 可能身体不适');
    }
  }
  // 2) 最高频地点今日未到
  if (nowH >= 14 && model.topPlaces.length > 0) {
    const primary = model.topPlaces.find((pl) => pl.length >= 2);
    if (primary) {
      const visitedToday = (today.places || []).some((pl) => pl.includes(primary.slice(0, 4)) || primary.includes(pl.slice(0, 4)));
      if (!visitedToday) {
        const wkey = code + ':' + deviceId + ':place:' + todayStr;
        if (!db.routineWarn[wkey]) {
          db.routineWarn[wkey] = true;
          out.push('至今未到常去地点「' + primary.slice(0, 12) + '」');
        }
      }
    }
  }
  // 3) 夜间未归家
  if (nowH >= 23) {
    const dev = db.devices[deviceId];
    if (dev && model.home.length > 0) {
      const addr = dev.address || '';
      if (!COORD_RE.test(addr) && !addr.includes(model.home.slice(0, 4))) {
        const wkey = code + ':' + deviceId + ':home:' + todayStr;
        if (!db.routineWarn[wkey]) {
          db.routineWarn[wkey] = true;
          out.push('深夜仍未回家 (家: ' + model.home.slice(0, 12) + ')');
        }
      }
    }
  }
  return out;
}

// 实时偏离提醒: /status 上报时调用
function routineRealtimeCheck(code, deviceId, nickname) {
  const model = routineModelOf(deviceId);
  if (!model.ready) {
    return;
  }
  const today = todaySampleOf(deviceId);
  const devs = checkDeviations(code, deviceId, model, today);
  for (const d of devs) {
    pushChannelMessage(code, BOT_ID, BOT_NAME, '🧠 作息异常: ' + (db.memberNames[deviceId] || '家人') + ' ' + d);
  }
  if (devs.length > 0) {
    persist();
  }
}

// ---------- AI 日程分析 ----------
const AI_KEY = process.env.AI_KEY || '';
const AI_URL = process.env.AI_URL || 'https://open.bigmodel.cn/api/paas/v4/chat/completions';
const AI_MODEL = process.env.AI_MODEL || 'glm-4-flash';

function llmChat(prompt, cb) {
  if (!AI_KEY) {
    return cb(null);
  }
  const body = JSON.stringify({
    model: AI_MODEL,
    messages: [
      { role: 'system', content: '你是家庭守护App的AI分析师。基于作息模型与今日活动数据, 输出120字以内中文日程异常分析: 一句话总评 + 异常点(无异常则说明作息正常) + 一条建议。语气温和。' },
      { role: 'user', content: prompt }
    ]
  });
  const u = new URL(AI_URL);
  const req = https.request({
    hostname: u.hostname,
    path: u.pathname + u.search,
    method: 'POST',
    headers: { 'Content-Type': 'application/json', 'Authorization': 'Bearer ' + AI_KEY },
    timeout: 20000
  }, (r) => {
    let buf = '';
    r.on('data', (c) => { buf += c; });
    r.on('end', () => {
      try {
        const j = JSON.parse(buf);
        const out = j.choices && j.choices[0] && j.choices[0].message ? j.choices[0].message.content : null;
        cb(out);
      } catch (e) {
        cb(null);
      }
    });
  });
  req.on('error', () => cb(null));
  req.on('timeout', () => req.destroy());
  req.write(body);
  req.end();
}

// 无key降级: 规则模板分析
function fallbackAnalysis(nickname, model, today, devs) {
  if (!today) {
    return nickname + ' 今日暂无活动数据。';
  }
  const head = nickname + ' 今日移动 ' + today.dist + ' 米, 活跃 ' + today.activeMin + ' 分钟';
  let body;
  if (!model.ready) {
    body = '模型学习中(已积累 ' + model.days + ' 天), 暂不做异常判定。';
  } else if (devs.length > 0) {
    body = '发现异常: ' + devs.join('; ') + '。';
  } else {
    body = '与近 ' + model.days + ' 天基线一致, 作息正常。';
  }
  const tips = devs.length > 0 ? '建议今晚与 ta 聊聊确认情况。' : '保持规律作息, 继续观察。';
  return head + '. ' + body + ' ' + tips;
}

// 每日 21 点后: AI 分析今日日程
function dailyAiAnalysis(force) {
  const now = bjNow();
  if (now.getUTCHours() < 21 && !force) {
    return;
  }
  const todayStr = bjDateStr();
  for (const code of Object.keys(db.families)) {
    const key = 'ai:' + code + ':' + todayStr;
    if (db.aiDone[key]) {
      continue;
    }
    const members = [];
    let anyData = false;
    for (const id of db.families[code]) {
      const model = routineModelOf(id);
      const today = todaySampleOf(id);
      const devs = checkDeviations(code, id, model, today);
      const nickname = db.memberNames[id] || '家人';
      members.push({ nickname: nickname, model: model, today: today, deviations: devs });
      if (today) {
        anyData = true;
      }
      for (const d of devs) {
        pushChannelMessage(code, id, nickname, '🧠 作息异常: ' + d);
      }
    }
    if (!anyData) {
      continue;
    }
      const membersFull = members.map((m) => ({
        nickname: m.nickname,
        model: m.model,
        today: m.today,
        deviations: m.deviations,
        trends: weeklyTrendsOf(m.model && m.model.ready ? (db.families[code] || []).find((x) => db.memberNames[x] === m.nickname) || '' : '')
      }));
      const stepsAll = members.map((m) => {
        const id2 = (db.families[code] || []).find((x) => (db.memberNames[x] || '') === m.nickname);
        return { nickname: m.nickname, steps: id2 ? stepsTodayOf(id2) : 0 };
      });
      const prompt = '家庭作息模型/今日数据/近四周趋势/今日估算步数(JSON, trends.weeks 为第1-4周从旧到新): '
        + JSON.stringify(membersFull) + ' 步数: ' + JSON.stringify(stepsAll)
        + '。请输出 120 字以内的中文分析: 先一句总评, 再指出发现的异常(如活动量骤降/深夜未归/久坐/未到常去地), 最后给一条具体建议。'
        + '另用半句话分别概括每位成员本周的作息特点(格式 "成员名: 特点")。语气温和简洁, 不要客套话。';
    db.aiDone[key] = true;
    llmChat(prompt, (out) => {
      let text;
      if (out) {
        text = out;
      } else {
        const parts = [];
        for (const m of members) {
          parts.push(fallbackAnalysis(m.nickname, m.model, m.today, m.deviations));
        }
        text = parts.join('\n');
      }
      if (!Array.isArray(db.aiAnalysis[code])) {
        db.aiAnalysis[code] = [];
      }
      const header = '🧠 AI 日程分析 (' + todayStr + ')';
      db.aiAnalysis[code].push({ date: todayStr, text: header + '\n' + text, ts: Date.now() });
      if (db.aiAnalysis[code].length > 30) {
        db.aiAnalysis[code] = db.aiAnalysis[code].slice(-30);
      }
      pushChannelMessage(code, BOT_ID, BOT_NAME, header + '\n' + text);
      persist();
      console.log('AI 日程分析已生成: ' + code + ' (llm=' + (out ? 'yes' : 'fallback') + ')');
    });
  }
}

// ---------- 停留段提取 + AI 活动解读 ----------
// 从当日轨迹切停留段, 推断"在某个地方做了什么"

// 停留段提取: 同地址连续点合并, 过滤路过
function extractStays(deviceId, dateStr) {
  const pts = (db.history[deviceId] || [])
    .filter((p) => bjDateStr(new Date(p.ts + 8 * 3600 * 1000)) === dateStr)
    .sort((a, b) => a.ts - b.ts);
  const stays = [];
  let cur = null;
  for (const p of pts) {
    const isCoord = COORD_RE.test(p.address || '');
    const place = isCoord ? '移动中' : p.address;
    if (cur === null) {
      cur = { place: place, enter: p.ts, leave: p.ts };
      continue;
    }
    const gapMin = (p.ts - cur.leave) / 60000;
    const samePlace = place === cur.place && place !== '移动中';
    if (samePlace && gapMin < 20) {
      cur.leave = p.ts;
    } else {
      const min = Math.round((cur.leave - cur.enter) / 60000);
      if (cur.place !== '移动中' && min >= 5) {
        stays.push({ place: cur.place, enter: cur.enter, leave: cur.leave, min: min });
      }
      cur = { place: place, enter: p.ts, leave: p.ts };
    }
  }
  if (cur !== null) {
    const min = Math.round((cur.leave - cur.enter) / 60000);
    if (cur.place !== '移动中' && min >= 5) {
      stays.push({ place: cur.place, enter: cur.enter, leave: cur.leave, min: min });
    }
  }
  return stays;
}

// 地点关键词 -> 活动推断
function guessActivity(place, min, hour) {
  // POI 类型优先 (高德), 比关键词更准
  const poiType = poiTypeOf(place);
  if (poiType.length > 0) {
    const byType = activityFromPoiType(poiType, min, hour);
    if (byType.length > 0) {
      return byType;
    }
  }
  if (/学校|大学|学院|中学|小学|教学楼/.test(place)) {
    return min >= 120 ? '在上课/自习' : '短暂到校';
  }
  if (/超市|市场|商店|便利店/.test(place)) {
    if (hour >= 17) {
      return '像是在买晚饭/日用品';
    }
    return '在购物';
  }
  if (/餐厅|饭店|小吃|美食|火锅|面馆/.test(place)) {
    return '在外就餐';
  }
  if (/医院|诊所|药店|卫生/.test(place)) {
    return '在就医/买药';
  }
  if (/公园|广场|体育场|球馆|健身/.test(place)) {
    return '在锻炼/休闲';
  }
  if (/站|机场/.test(place)) {
    return '在乘车/候车';
  }
  return '停留了 ' + min + ' 分钟';
}

function hhmm(ts) {
  const d = new Date(ts + 8 * 3600 * 1000);
  return d.getUTCHours().toString().padStart(2, '0') + ':' + d.getUTCMinutes().toString().padStart(2, '0');
}

// 模板版活动解读 (即时可用)
function quickStory(deviceId, dateStr) {
  const stays = extractStays(deviceId, dateStr);
  if (stays.length === 0) {
    return '今天还没有可解读的停留记录, 开启监控后我帮你记录一天的活动。';
  }
  const nickname = db.memberNames[deviceId] || '家人';
  const lines = [];
  for (const st of stays) {
    const hour = new Date(st.enter + 8 * 3600 * 1000).getUTCHours();
    lines.push(`· ${hhmm(st.enter)}-${hhmm(st.leave)} 在 ${st.place.slice(-14)}: ${guessActivity(st.place, st.min, hour)} (${st.min} 分钟)`);
  }
  return `${nickname} 今日活动解读:\n` + lines.join('\n');
}

// LLM 版活动解读 (每晚定时生成终版)
function llmStory(deviceId, dateStr, cb) {
  const stays = extractStays(deviceId, dateStr);
  if (stays.length === 0) {
    return cb(null);
  }
  const brief = stays.map((st) => ({
    place: st.place.slice(-16),
    arrive: hhmm(st.enter),
    leave: hhmm(st.leave),
    minutes: st.min
  }));
  const prompt = '某人一天的停留记录(JSON, place=地点, arrive/leave=到达离开时间, minutes=停留分钟): '
    + JSON.stringify(brief)
    + '。写一段 150 字以内中文"今日活动解读", 逐段推测他在每个地方做了什么(结合地点类型与时段), 语气温和自然, 不要逐字复述时间。';
  llmChat(prompt, (out) => {
    cb(out || quickStory(deviceId, dateStr));
  });
}

function storyGet(code, deviceId) {
  if (!db.stories[code]) {
    db.stories[code] = {};
  }
  const today = bjDateStr();
  const slot = db.stories[code][deviceId];
  if (slot && slot.date === today) {
    // LLM 终版当日不重算; 模板版缓存 5 分钟过期, 数据更新后自动重算
    if (slot.source === 'llm' || Math.abs(Date.now() - slot.ts) < 5 * 60 * 1000) {
      return slot;
    }
  }
  // 当日无缓存: 即时生成模板版并缓存 (LLM 终版由定时任务稍后覆盖)
  const item = {
    date: today,
    text: quickStory(deviceId, today),
    source: 'quick',
    ts: Date.now(),
    stays: extractStays(deviceId, today).map((st) => ({
      place: st.place.slice(-14),
      enter: hhmm(st.enter),
      leave: hhmm(st.leave),
      min: st.min,
      act: guessActivity(st.place, st.min, new Date(st.enter + 8 * 3600 * 1000).getUTCHours())
    }))
  };
  db.stories[code][deviceId] = item;
  persist();
  return item;
}

// ---------- 室内情境感知 (被动感知 + 主动确认) ----------
// 六情境: 家人主动点选确认; 服务器记录开始/结束与当日累计时长
// 隐私: 每人可按维度对家人隐藏 (默认全部可见)

const CONTEXT_MODES = ['study', 'sleep', 'entertain', 'rest', 'exercise', 'chores'];
const CONTEXT_NAMES = {
  study: '学习中',
  sleep: '睡眠中',
  entertain: '娱乐中',
  rest: '休息中',
  exercise: '运动中',
  chores: '做家务'
};

function ctxOf(code, deviceId) {
  if (!db.context[code]) {
    db.context[code] = {};
  }
  if (!db.context[code][deviceId]) {
    db.context[code][deviceId] = { current: null, history: [] };
  }
  const ctx = db.context[code][deviceId];
  if (!Array.isArray(ctx.history)) {
    ctx.history = [];
  }
  return ctx;
}

// 结束当前情境并记入历史
function ctxCloseCurrent(ctx, now) {
  if (ctx.current) {
    const min = Math.max(0, Math.round((now - ctx.current.startTs) / 60000));
    ctx.history.push({ mode: ctx.current.mode, startTs: ctx.current.startTs, endTs: now, min: min });
    if (ctx.history.length > 60) {
      ctx.history = ctx.history.slice(-60);
    }
    ctx.current = null;
  }
}

// 推测睡眠分钟: 今日夜间(22-7点)连续静止的点
function sleepEstimateOf(deviceId) {
  const today = bjDateStr();
  let min = 0;
  let prev = null;
  const pts = (db.history[deviceId] || [])
    .filter((p) => bjDateStr(new Date(p.ts + 8 * 3600 * 1000)) === today)
    .sort((a, b) => a.ts - b.ts);
  for (const p of pts) {
    const h = new Date(p.ts + 8 * 3600 * 1000).getUTCHours();
    const night = (h >= 22 || h < 7);
    if (prev && night && p.motion === '静止' && prev.motion === '静止'
      && p.ts - prev.ts > 0 && p.ts - prev.ts < 15 * 60 * 1000) {
      min += Math.min((p.ts - prev.ts) / 60000, 15);
    }
    prev = p;
  }
  return Math.round(min);
}

// 情境视图: viewer 看自己全量; 看家人时按对方隐私设置过滤
function contextView(code, viewer) {
  const out = [];
  const today = bjDateStr();
  for (const id of (db.families[code] || [])) {
    const nickname = db.memberNames[id] || '家人';
    const ctx = ctxOf(code, id);
    const todayMin = {};
    for (const m of CONTEXT_MODES) {
      todayMin[m] = 0;
    }
    for (const h of ctx.history) {
      if (bjDateStr(new Date(h.startTs + 8 * 3600 * 1000)) === today) {
        todayMin[h.mode] += h.min;
      }
    }
    if (ctx.current) {
      todayMin[ctx.current.mode] += Math.max(0, Math.round((Date.now() - ctx.current.startTs) / 60000));
    }
    todayMin.sleepEstimate = sleepEstimateOf(id);
    if (!db.contextPrivacy[code]) {
      db.contextPrivacy[code] = {};
    }
    const priv = db.contextPrivacy[code][id] || {};
    const isSelf = (id === viewer);
    let current = null;
    if (ctx.current) {
      if (!isSelf && priv[ctx.current.mode]) {
        current = { mode: 'hidden', name: '已隐藏', startTs: 0 };
      } else {
        current = {
          mode: ctx.current.mode,
          name: CONTEXT_NAMES[ctx.current.mode],
          startTs: ctx.current.startTs
        };
      }
    }
    const todayMinPub = {};
    for (const m of CONTEXT_MODES) {
      todayMinPub[m] = (!isSelf && priv[m]) ? -1 : todayMin[m];
    }
    if (!isSelf && priv.sleep) {
      todayMinPub.sleepEstimate = -1;
    }
    out.push({
      deviceId: id,
      nickname: nickname,
      current: current,
      todayMin: todayMinPub,
      privacy: priv,
      isSelf: isSelf
    });
  }
  return out;
}

// 每日任务: 当天有情境记录的成员, 汇总一条到频道 (按隐私过滤)
function contextDailyDigest() {
  const now = bjNow();
  if (now.getUTCHours() < 21) {
    return;
  }
  const today = bjDateStr();
  for (const code of Object.keys(db.families)) {
    if (!Array.isArray(db.families[code]) || db.families[code].length === 0) {
      continue;
    }
    const views = contextView(code, BOT_ID);
    const lines = [];
    for (const v of views) {
      const parts = [];
      for (const m of CONTEXT_MODES) {
        if (v.todayMin[m] > 0) {
          parts.push(CONTEXT_NAMES[m] + ' ' + v.todayMin[m] + ' 分钟');
        }
      }
      if (v.todayMin.sleepEstimate > 0) {
        parts.push('推测睡眠 ' + v.todayMin.sleepEstimate + ' 分钟');
      }
      if (parts.length > 0) {
        lines.push(v.nickname + ': ' + parts.join(' · '));
      }
    }
    if (lines.length === 0) {
      continue;
    }
    const key = 'ctxdigest:' + code + ':' + today;
    if (db.aiDone[key]) {
      continue;
    }
    db.aiDone[key] = true;
    pushChannelMessage(code, BOT_ID, BOT_NAME,
      '📖 今日情境时长 (' + today + ')\n' + lines.join('\n'));
    persist();
    console.log('情境时长日报已推送: ' + code);
  }
}

// ---------- 趋势对比 + 安全看板 + 到家预估 ----------
// 全部基于已有的日样本(routine)与位置数据, 无需新数据源

function dateToTs(dateStr) {
  const parts = dateStr.split('-').map(Number);
  return new Date(parts[0], parts[1] - 1, parts[2]).getTime();
}

// 近4周趋势: 每7天一个窗口聚合
function weeklyTrendsOf(deviceId) {
  const samples = (db.routine[deviceId] || []).slice(-30);
  const now = Date.now();
  const weeks = [];
  for (let w = 3; w >= 0; w--) {
    const endTs = now - w * 7 * 24 * 3600 * 1000;
    const startTs = endTs - 7 * 24 * 3600 * 1000;
    const inWeek = samples.filter((x) => {
      const ts = dateToTs(x.date);
      return ts > startTs && ts <= endTs;
    });
    const dists = inWeek.map((x) => x.dist);
    const acts = inWeek.map((x) => x.activeMin);
    const sum = (arr) => arr.reduce((a, b) => a + b, 0);
    weeks.push({
      label: '第' + (4 - w) + '周',
      days: inWeek.length,
      distAvg: dists.length > 0 ? Math.round(sum(dists) / dists.length) : 0,
      activeMinAvg: acts.length > 0 ? Math.round(sum(acts) / acts.length) : 0
    });
  }
  return weeks;
}

// 模型增强: 家坐标(夜间点坐标均值)
function homeCoordOf(deviceId) {
  let latSum = 0;
  let lngSum = 0;
  let n = 0;
  for (const p of (db.history[deviceId] || [])) {
    const h = new Date(p.ts + 8 * 3600 * 1000).getUTCHours();
    if ((h >= 23 || h < 6) && p.address && !COORD_RE.test(p.address)) {
      latSum += p.lat;
      lngSum += p.lng;
      n += 1;
    }
  }
  if (n < 3) {
    return null;
  }
  return { lat: latSum / n, lng: lngSum / n };
}

// 近1小时平均速度 (米/分钟)
function recentSpeedOf(deviceId) {
  const since = Date.now() - 60 * 60 * 1000;
  const pts = (db.history[deviceId] || [])
    .filter((p) => p.ts >= since)
    .sort((a, b) => a.ts - b.ts);
  let dist = 0;
  let activeMs = 0;
  let prev = null;
  for (const p of pts) {
    if (prev && p.ts - prev.ts > 0 && p.ts - prev.ts < 10 * 60 * 1000) {
      dist += haversine(prev.lat, prev.lng, p.lat, p.lng);
      if (p.motion !== '静止') {
        activeMs += p.ts - prev.ts;
      }
    }
    prev = p;
  }
  if (activeMs < 3 * 60 * 1000 || dist < 200) {
    return null; // 移动太少, 不估ETA
  }
  return dist / (activeMs / 60000);
}

// 到家预估分钟: 距家距离/速度
function etaHomeOf(deviceId, homeCoord) {
  if (!homeCoord) {
    return null;
  }
  const dev = db.devices[deviceId];
  if (!dev) {
    return null;
  }
  const distHome = haversine(dev.latitude, dev.longitude, homeCoord.lat, homeCoord.lng);
  if (distHome < 300) {
    return 0; // 已在家附近
  }
  // 高德真实路径时长优先 (5 分钟内缓存)
  const hit = amapEtaCache[deviceId];
  if (hit && Date.now() - hit.ts < 10 * 60 * 1000) {
    return Math.max(1, Math.round(hit.min * 1.05));
  }
  // 异步刷新 (下次查询可用), 本次返回直线估算
  refreshEtaFor(deviceId, homeCoord);
  const speed = recentSpeedOf(deviceId);
  if (speed === null) {
    return null;
  }
  return Math.max(3, Math.round(distHome / speed));
}

// 安全看板: 每成员聚合状态
function safetyViewOf(code, deviceId) {
  const dev = db.devices[deviceId];
  const signals = [];
  const nickname = db.memberNames[deviceId] || '家人';
  // 1) 离线: 超10分钟未上报
  let offline = true;
  if (dev && dev.receivedAt) {
    offline = (Date.now() - dev.receivedAt) > 10 * 60 * 1000;
  }
  if (offline) {
    signals.push('超过 10 分钟无位置上报');
  }
  // 2) 今日偏离 (routineWarn)
  const todayStr = bjDateStr();
  for (const key of Object.keys(db.routineWarn)) {
    if (key.startsWith(code + ':' + deviceId + ':') && key.endsWith(':' + todayStr)) {
      // 从键反推类型
      const parts = key.split(':');
      const type = parts[2];
      if (type === 'dist') {
        signals.push('今日活动量骤降');
      } else if (type === 'place') {
        signals.push('未到常去地点');
      } else if (type === 'home') {
        signals.push('深夜未归家');
      }
    }
  }
  // 3) 久坐: 最近1小时几乎全静止
  const since = Date.now() - 60 * 60 * 1000;
  const pts = (db.history[deviceId] || []).filter((p) => p.ts >= since);
  if (pts.length >= 6) {
    let stillCnt = 0;
    for (const p of pts) {
      if (p.motion === '静止') {
        stillCnt += 1;
      }
    }
    if (stillCnt / pts.length > 0.9) {
      signals.push('最近 1 小时持续静止(久坐)');
    }
  }
  // 4) 深夜未归
  const nowH = bjNow().getUTCHours();
  const model = routineModelOf(deviceId);
  if (nowH >= 23 && model.ready && model.home.length > 0) {
    if (dev && !COORD_RE.test(dev.address || '') && !(dev.address || '').includes(model.home.slice(0, 4))) {
      signals.push('深夜仍未回家');
    }
  }
  // ETA
  let etaMin = null;
  if (!offline) {
    etaMin = etaHomeOf(deviceId, model.homeCoord || homeCoordOf(deviceId));
  }
  const status = signals.length > 0 ? 'warn' : (offline ? 'offline' : 'normal');
  return {
    deviceId: deviceId,
    nickname: nickname,
    status: status,
    signals: signals,
    etaMin: etaMin,
    lastSeen: dev ? (dev.receivedAt || 0) : 0,
    address: dev ? (dev.address || '') : ''
  };
}

// ---------- v14: 步数 / 偏离路线 / 服药 / 知识库 / 任务清单 ----------
// 1) 步数估算: 步行分钟×100 + 跑步分钟×170 (经验步频; 真机可换 pedometer 传感器)
function motionMinutesOf(deviceId, dateStr) {
  const pts = (db.history[deviceId] || [])
    .filter((p) => bjDateStr(new Date(p.ts + 8 * 3600 * 1000)) === dateStr)
    .sort((a, b) => a.ts - b.ts);
  let walkMin = 0;
  let runMin = 0;
  let prev = null;
  for (const p of pts) {
    if (prev && p.ts - prev.ts > 0 && p.ts - prev.ts < 10 * 60 * 1000) {
      const gap = (p.ts - prev.ts) / 60000;
      if (p.motion === '步行') {
        walkMin += gap;
      } else if (p.motion === '跑步') {
        runMin += gap;
      }
    }
    prev = p;
  }
  return { walkMin: Math.round(walkMin), runMin: Math.round(runMin) };
}

function stepsTodayOf(deviceId) {
  // 优先硬件计步器(真机), 否则按时长×步频估算
  const e = (db.steps || {})[deviceId];
  if (e && e.date === bjDateStr() && e.steps > 0) {
    return e.steps;
  }
  const m = motionMinutesOf(deviceId, bjDateStr());
  return Math.round(m.walkMin * 100 + m.runMin * 170);
}

// 2) 偏离路线: 移动中且距"家↔最高频地点"线段均超阈值
function distToSegment(px, py, ax, ay, bx, by) {
  const abx = bx - ax;
  const aby = by - ay;
  const apx = px - ax;
  const apy = py - ay;
  const ab2 = abx * abx + aby * aby;
  if (ab2 === 0) {
    return haversine(px, py, ax, ay);
  }
  let t = (apx * abx + apy * aby) / ab2;
  t = Math.max(0, Math.min(1, t));
  return haversine(px, py, ax + t * abx, ay + t * aby);
}

function routeDeviationCheck(code, deviceId, nickname, model) {
  if (!model.ready || !model.homeCoord || model.topPlaces.length === 0) {
    return;
  }
  const dev = db.devices[deviceId];
  if (!dev) {
    return;
  }
  const speed = recentSpeedOf(deviceId);
  if (speed === null || speed < 50) {
    return; // 未在移动
  }
  // 线段终点: 最高频地点的坐标 (该地点最近一次出现的位置)
  const primary = model.topPlaces[0];
  let dest = null;
  for (const p of (db.history[deviceId] || [])) {
    if (p.address && p.address.includes(primary.slice(0, 6))) {
      dest = { lat: p.lat, lng: p.lng };
    }
  }
  if (!dest) {
    return;
  }
  const home = model.homeCoord;
  const d1 = distToSegment(dev.latitude, dev.longitude, home.lat, home.lng, dest.lat, dest.lng);
  const wkey = code + ':' + deviceId + ':route:' + bjDateStr();
  if (d1 > 2500 && !db.routineWarn[wkey]) {
    db.routineWarn[wkey] = true;
    pushChannelMessage(code, BOT_ID, BOT_NAME,
      '🧭 路线提醒: ' + nickname + ' 当前位置偏离了「家 ↔ 常去地点」的常见路线约 ' + Math.round(d1 / 1000 * 10) / 10 + ' 公里');
    persist();
  }
}

// ---------- v14 part2: 服药 / 知识库 / 任务清单 ----------
// 服药提醒
function checkMeds() {
  const now = bjNow();
  const hhmmNow = String(now.getUTCHours()).padStart(2, '0') + ':' + String(now.getUTCMinutes()).padStart(2, '0');
  const today = bjDateStr();
  for (const code of Object.keys(db.meds || {})) {
    for (const med of (db.meds[code] || [])) {
      if (med.times.indexOf(hhmmNow) < 0) {
        continue;
      }
      if (!med.notified) {
        med.notified = {};
      }
      if (med.notified[hhmmNow] === today) {
        continue;
      }
      med.notified[hhmmNow] = today;
      const owner = db.memberNames[med.deviceId] || '家人';
      pushChannelMessage(code, BOT_ID, BOT_NAME,
        '💊 服药提醒: ' + owner + ' 该服用「' + med.name + '」了 (' + hhmmNow + ')');
      persist();
    }
  }
}

// 知识库检索: 返回命中的条目文本
function kbSearch(code, query) {
  const items = db.kb[code] || [];
  const q = query.trim().toLowerCase();
  if (q.length === 0) {
    return [];
  }
  // 分词: 去掉疑问词/语气词后按双字滑窗, 提升口语命中率
  const tokens = new Set();
  const cleaned = q.replace(/[?？。!！,，、\s]|的了呢啊吗|请问|我家|是啥|是多少|怎么|在哪/g, '');
  for (let i = 0; i + 2 <= cleaned.length; i++) {
    tokens.add(cleaned.slice(i, i + 2));
  }
  const scored = [];
  for (const item of items) {
    const title = (item.title || '').toLowerCase();
    const content = (item.content || '').toLowerCase();
    const tags = (Array.isArray(item.tags) ? item.tags.join(' ') : '').toLowerCase();
    let score = 0;
    if (title.includes(q) || content.includes(q)) {
      score += 5;
    }
    if (title.length >= 2 && q.includes(title.slice(0, 4))) {
      score += 3;
    }
    for (const tk of tokens) {
      if (title.includes(tk)) {
        score += 2;
      }
      if (tags.includes(tk)) {
        score += 3;   // AI 生成的口语说法(如"无线网/上网"匹配"WiFi")
      } else if (content.includes(tk)) {
        score += 1;
      }
    }
    if (score >= 2) {
      scored.push({ item: item, score: score });
    }
  }
  scored.sort((a, b) => b.score - a.score);
  const hits = [];
  for (const e of scored.slice(0, 3)) {
    hits.push(e.item);
  }
  return hits;
}

// AI 生成口语说法标签(存入时异步, 用于语义级检索)
function expandKbTags(entry) {
  if (!AI_KEY || !entry) {
    return;
  }
  const prompt = '为一条家庭知识库记录生成 4-8 个同义词或中国常用口语问法(逗号分隔, 只输出词, 不要解释)。'
    + '记录: 标题=' + entry.title + '; 内容=' + entry.content;
  llmChat(prompt, (out) => {
    if (!out || out.length === 0) {
      return;
    }
    const tags = out.replace(/[\n\r]/g, ',').split(/[,，、;；]/).map((x) => x.trim())
      .filter((x) => x.length >= 2 && x.length <= 12).slice(0, 8);
    if (tags.length === 0) {
      return;
    }
    for (const code of Object.keys(db.kb)) {
      for (const it of (db.kb[code] || [])) {
        if (it.id === entry.id) {
          it.tags = tags;
        }
      }
    }
    persist();
    console.log('KB tags:', entry.title, '=>', tags.join('/'));
  });
}

// 每日 9 点: 今日待办汇总 + 到期未完成提醒
function dailyTaskDigest() {
  const now = bjNow();
  if (now.getUTCHours() < 9) {
    return;
  }
  const today = bjDateStr();
  for (const code of Object.keys(db.tasks || {})) {
    const key = 'taskdigest:' + code + ':' + today;
    if (db.aiDone[key]) {
      continue;
    }
    const pending = (db.tasks[code] || []).filter((t) => !t.done);
    if (pending.length === 0) {
      continue;
    }
    db.aiDone[key] = true;
    const lines = [];
    for (const t of pending.slice(0, 10)) {
      const assignee = db.memberNames[t.assignee] || t.assignee.slice(0, 8);
      const due = t.due.length > 0 ? ' (截止 ' + t.due + ')' : '';
      lines.push('· ' + t.title + ' → ' + assignee + due);
    }
    pushChannelMessage(code, BOT_ID, BOT_NAME,
      '🗓️ 今日家庭待办 (' + pending.length + ' 项)\n' + lines.join('\n'));
    persist();
  }
}

// 任务到期检查 (每30分钟): due 精确到 HH:MM 的当日任务
function checkTaskDue() {
  const now = bjNow();
  const hhmmNow = String(now.getUTCHours()).padStart(2, '0') + ':' + String(now.getUTCMinutes()).padStart(2, '0');
  const today = bjDateStr();
  for (const code of Object.keys(db.tasks || {})) {
    for (const t of (db.tasks[code] || [])) {
      if (t.done || t.due.indexOf(' ') < 0) {
        continue;
      }
      const parts = t.due.split(' ');
      if (parts[0] !== today || parts[1] !== hhmmNow) {
        continue;
      }
      const tkey = 'taskdue:' + t.id;
      if (db.routineWarn[tkey]) {
        continue;
      }
      db.routineWarn[tkey] = true;
      const assignee = db.memberNames[t.assignee] || '家人';
      pushChannelMessage(code, BOT_ID, BOT_NAME,
        '⏰ 任务到期: 「' + t.title + '」指派给 ' + assignee + ', 请及时完成');
      persist();
    }
  }
}

// ---------- v15: 物品保质期 / 饮水提醒 / AI 每日计划 / 智能家居(模拟) ----------

// 1) 物品保质期
function itemsDailyCheck() {
  const today = bjDateStr();
  for (const code of Object.keys(db.items || {})) {
    const key = 'items:' + code + ':' + today;
    if (db.aiDone[key]) {
      continue;
    }
    const lines = [];
    for (const it of (db.items[code] || [])) {
      const expireTs = dateToTs(it.expireDate);
      const days = Math.round((expireTs - Date.now()) / (24 * 3600 * 1000));
      if (days < 0) {
        lines.push('❌ ' + it.name + ' 已过期 ' + Math.abs(days) + ' 天');
      } else if (days <= 7) {
        lines.push('⚠️ ' + it.name + ' 还有 ' + days + ' 天到期');
      }
    }
    if (lines.length === 0) {
      continue;
    }
    db.aiDone[key] = true;
    pushChannelMessage(code, BOT_ID, BOT_NAME, '📦 家庭物品提醒\n' + lines.join('\n'));
    persist();
  }
}

// 2) 饮水提醒 (每30分钟检查)
function waterCheck() {
  const now = Date.now();
  const nowH = bjNow().getUTCHours();
  // 仅白天时段提醒 (8:00-22:00), 夜间不打扰
  if (nowH < 8 || nowH >= 22) {
    return;
  }
  const today = bjDateStr();
  for (const code of Object.keys(db.water || {})) {
    for (const id of Object.keys(db.water[code])) {
      const w = db.water[code][id];
      if (!w.enabled) {
        continue;
      }
      // 每日上限 8 次 (按日重置)
      if (w.countDate !== today) {
        w.countDate = today;
        w.count = 0;
      }
      if (w.count >= 8) {
        continue;
      }
      const interval = (w.intervalMin || 90) * 60 * 1000;
      if (now - (w.lastTs || 0) >= interval) {
        w.lastTs = now;
        w.count = (w.count || 0) + 1;
        const nickname = db.memberNames[id] || '家人';
        pushChannelMessage(code, BOT_ID, BOT_NAME,
          '💧 喝水提醒: ' + nickname + ', 记得补充水分 (今日第 ' + w.count + ' 次)');
        persist();
      }
    }
  }
}

// 3) AI 每日计划
function dailyPlan(force) {
  const now = bjNow();
  if (now.getUTCHours() < 8 && !force) {
    return;
  }
  const today = bjDateStr();
  for (const code of Object.keys(db.families)) {
    const key = 'plan:' + code + ':' + today;
    if (db.aiDone[key] && !force) {
      continue;
    }
    db.aiDone[key] = true;
    const tasks = (db.tasks[code] || []).filter((t) => !t.done).map((t) => t.title + '(→' + (db.memberNames[t.assignee] || '') + ')');
    const contextToday = contextView(code, BOT_ID);
    const ctxLines = [];
    for (const v of contextToday) {
      const parts = [];
      for (const m of CONTEXT_MODES) {
        if (v.todayMin[m] > 0) {
          parts.push(CONTEXT_NAMES[m] + ' ' + v.todayMin[m] + ' 分钟');
        }
      }
      if (parts.length > 0) {
        ctxLines.push(v.nickname + ': ' + parts.join('、'));
      }
    }
    const prompt = '今天是 ' + today + '。家庭未完成任务: ' + JSON.stringify(tasks)
      + '; 家人近期情境记录: ' + JSON.stringify(ctxLines)
      + '。请生成一份 120 字以内的中文"今日家庭计划", 包含任务安排建议和生活提示, 分条列出, 语气温和。';
    llmChat(prompt, (out) => {
      const text = out || ('📋 今日家庭计划:\n· 完成待办任务 ' + tasks.length + ' 项\n· 保持规律作息与适量运动\n· 关注家人位置与天气变化');
      if (!Array.isArray(db.dayPlans[code])) {
        db.dayPlans[code] = [];
      }
      db.dayPlans[code].push({ date: today, text: text, ts: Date.now() });
      if (db.dayPlans[code].length > 15) {
        db.dayPlans[code] = db.dayPlans[code].slice(-15);
      }
      pushChannelMessage(code, BOT_ID, BOT_NAME, '🗓️ AI 今日家庭计划 (' + today + ')\n' + text);
      persist();
    });
  }
}

// 4) 智能家居 (模拟设备): 围栏进出自动化
function iotAutomation(code, inside) {
  const rules = db.iotRules[code];
  if (!rules) {
    return;
  }
  const targetId = inside ? rules.onArrive : rules.onLeave;
  if (!targetId) {
    return;
  }
  for (const d of (db.iot[code] || [])) {
    if (d.id === targetId) {
      const wasOn = d.on;
      d.on = true;
      if (!wasOn) {
        pushChannelMessage(code, BOT_ID, BOT_NAME,
          '🏠 家庭自动化: ' + (inside ? '检测到家人回家, 已自动打开' : '全家外出, 已自动打开') + '「' + d.name + '」');
        persist();
      }
    }
  }
}

// ---------- v16: 电量守护 / 事件智能关联 / ETA 超时检测 ----------

// 电量上报: 存储 + 低电量提醒(按日去重) + 触发失联场景判定
function batteryReport(code, deviceId, nickname, level, charging) {
  if (!db.battery[code]) {
    db.battery[code] = {};
  }
  db.battery[code][deviceId] = { level: level, charging: charging, ts: Date.now() };
  if (level <= 20 && !charging) {
    const wkey = code + ':' + deviceId + ':battery:' + bjDateStr();
    if (!db.routineWarn[wkey]) {
      db.routineWarn[wkey] = true;
      pushChannelMessage(code, BOT_ID, BOT_NAME,
        '🔋 电量守护: ' + nickname + ' 手机电量仅 ' + level + '% 且未充电, 可能很快联系不上');
    }
  }
  scenarioEngine(code, deviceId, nickname);
  persist();
}

// 事件智能关联: 失联风险场景 (低电量 + 离家在外 + 长时间才回家)
function scenarioEngine(code, deviceId, nickname) {
  const bat = (db.battery[code] || {})[deviceId];
  if (!bat || bat.level > 25 || bat.charging) {
    return;
  }
  const model = routineModelOf(deviceId);
  if (!model.ready) {
    return;
  }
  const dev = db.devices[deviceId];
  if (!dev) {
    return;
  }
  const homeCoord = model.homeCoord || homeCoordOf(deviceId);
  if (!homeCoord) {
    return;
  }
  const atHome = haversine(dev.latitude, dev.longitude, homeCoord.lat, homeCoord.lng) < 300;
  if (atHome) {
    return; // 在家低电量风险低
  }
  const eta = etaHomeOf(deviceId, homeCoord);
  const etaLong = (eta === null) || (eta > 30);
  if (!etaLong) {
    return; // 很快到家, 风险低
  }
  const wkey = code + ':' + deviceId + ':scenario:' + bjDateStr();
  if (!db.routineWarn[wkey]) {
    db.routineWarn[wkey] = true;
    const etaText = (eta === null) ? '较长时间' : eta + ' 分钟';
    pushChannelMessage(code, BOT_ID, BOT_NAME,
      '⚠️ 事件关联提醒: ' + nickname + ' 当前同时满足「离家在外 · 电量 ' + bat.level + '% · 预计 ' + etaText + ' 后到家」— 存在失联风险, 建议联系确认');
    persist();
    console.log('场景关联触发: ' + code + ' ' + nickname);
  }
}

// ETA 超时检测: 上报时检查是否已超预计到家时间
function etaTimeoutCheck(code, deviceId, nickname) {
  if (!db.etaTrack[code] || !db.etaTrack[code][deviceId]) {
    return;
  }
  const track = db.etaTrack[code][deviceId];
  const model = routineModelOf(deviceId);
  if (!model.ready) {
    return;
  }
  const homeCoord = model.homeCoord || homeCoordOf(deviceId);
  const dev = db.devices[deviceId];
  if (!homeCoord || !dev) {
    return;
  }
  const distHome = haversine(dev.latitude, dev.longitude, homeCoord.lat, homeCoord.lng);
  if (distHome < 300) {
    // 已到家: 清除跟踪
    delete db.etaTrack[code][deviceId];
    persist();
    return;
  }
  const now = Date.now();
  if (now > track.etaTs + 15 * 60 * 1000) {
    const wkey = code + ':' + deviceId + ':etaout:' + bjDateStr();
    if (!db.routineWarn[wkey]) {
      db.routineWarn[wkey] = true;
      pushChannelMessage(code, BOT_ID, BOT_NAME,
        '⏰ 到家确认: ' + nickname + ' 预计 ' + hhmm(track.etaTs) + ' 到家, 已超时仍未到家, 请确认平安');
      persist();
    }
  }
}

// ---------- v17: 智能快递管家 ----------
// 结构化信息(取件码/单号/驿站)走正则规则, 不用 AI; 识别不了的文本才留待人工确认

// 解析快递通知文本 -> 结构化字段
// 驿站名提取: 找最后一个"驿站/快递柜/代收点", 向前取 2-12 字并遇停用词截断
function extractStationName(t) {
  const kws = ['驿站', '快递柜', '代收点'];
  for (const k of kws) {
    const idx = t.lastIndexOf(k);
    if (idx <= 0) {
      continue;
    }
    let start = idx;
    let n = 0;
    while (start > 0 && n < 12) {
      const ch = t[start - 1];
      if (!/[\u4e00-\u9fa5A-Za-z0-9]/.test(ch)) {
        break;
      }
      if ('到的在取请在至就也已您我他她'.indexOf(ch) >= 0) {
        break;
      }
      start -= 1;
      n += 1;
    }
    const name = t.slice(start, idx + k.length);
    if (name.length >= 3) {
      return name;
    }
  }
  return '';
}

function parseParcelText(text) {
  const t = String(text || '');
  const result = { pickupCode: '', trackingNo: '', company: '', station: '', confidence: 0 };
  // 1) 取件码: 常见形态 "取件码582731" "取件码 1234" "凭取件码1234567"
  const codeMatch = t.match(/(?:取件码|取件凭码|凭取件码|取件号)[：: ]*([0-9A-Za-z][0-9A-Za-z\-]{2,14}[0-9A-Za-z])/);
  if (codeMatch) {
    result.pickupCode = codeMatch[1];
    result.confidence += 2;
  } else {
    // 兜底: 独立的 4-8 位数字 (排除长串单号)
    const looseMatch = t.match(/(?<![0-9A-Za-z])(\d{4,8})(?![0-9A-Za-z])/);
    if (looseMatch) {
      result.pickupCode = looseMatch[1];
      result.confidence += 1;
    }
  }
  // 2) 快递单号: 常见 10-24 位字母数字混合 (YT/JD/7730 等开头)
  const noMatch = t.match(/(?:单号|运单号|快递单号)[：: ]*([A-Za-z0-9]{8,24})/);
  if (noMatch) {
    result.trackingNo = noMatch[1];
  } else {
    const loose = t.match(/(?<![0-9A-Za-z])([A-Z]{2}\d{10,18}|\d{12,18})(?![0-9A-Za-z])/);
    if (loose) {
      result.trackingNo = loose[1];
    }
  }
  if (result.trackingNo) {
    result.confidence += 1;
  }
  // 3) 快递公司
  const companies = ['顺丰', '中通', '圆通', '韵达', '申通', '极兔', '京东', '邮政', 'EMS', '德邦', '菜鸟'];
  for (const c of companies) {
    if (t.indexOf(c) >= 0) {
      result.company = c;
      break;
    }
  }
  // 4) 驿站/取件点: "XX驿站" "XX快递柜" "XX代收点" "菜鸟驿站"
  const stationText = extractStationName(t);
  if (stationText.length > 0) {
    result.station = stationText;
    result.confidence += 1;
  }
  // 5) 地点补充: "黄骅市某某驿站" 之类, 取"到达...请"之间的地点
  if (!result.station) {
    const addr = t.match(/(?:到达|送至|存放于|已到)([\u4e00-\u9fa5A-Za-z0-9]{4,24})(?:[，,。]|请)/);
    if (addr) {
      result.station = addr[1];
    }
  }
  return result;
}

// 每日检查: 待取件超 24 小时提醒
function parcelsDailyCheck() {
  const today = bjDateStr();
  for (const code of Object.keys(db.parcels || {})) {
    const key = 'parcelover:' + code + ':' + today;
    if (db.aiDone[key]) {
      continue;
    }
    const lines = [];
    for (const p of (db.parcels[code] || [])) {
      if (p.status !== '待取件') {
        continue;
      }
      const hours = (Date.now() - p.ts) / 3600000;
      if (hours >= 24) {
        lines.push('· 取件码 ' + p.pickupCode + (p.station.length > 0 ? ' @ ' + p.station : '') + ' 已存放 ' + Math.round(hours) + ' 小时');
      }
    }
    if (lines.length === 0) {
      continue;
    }
    db.aiDone[key] = true;
    pushChannelMessage(code, BOT_ID, BOT_NAME,
      '📦 快递超时提醒\n' + lines.join('\n') + '\n记得及时取件~');
    persist();
  }
}

// ---------- v18: 物品 OCR 解析 / 聊天提取待办 / 快递自动取件 ----------

// 1) 物品文本解析: 名称 + 到期日
function parseItemText(text) {
  const t = String(text || '');
  const result = { name: '', expireDate: '', confidence: 0 };
  const now = new Date();
  const y = now.getFullYear();
  // 直接到期日: "2026年12月20日到期" "保质期至 2026-12-20" "2026/12/20 前食用"
  const direct = t.match(/(\d{4})[年\-\/.](\d{1,2})[月\-\/.](\d{1,2})[日号]?(?=[^0-9]*?(?:到期|前|之前|至|为止))/);
  if (direct) {
    result.expireDate = direct[1] + '-' + Number(direct[2]) + '-' + Number(direct[3]);
    result.confidence += 2;
  }
  // 生产日期 + 保质期(月/天)
  if (result.expireDate.length === 0) {
    const prod = t.match(/(?:生产日期|生产|制造日期|包装日期)[：: ]*(\d{4})[年\-\/.](\d{1,2})[月\-\/.](\d{1,2})/);
    const months = t.match(/(?:保质期|保质|有效期限?)[：: ]*(\d{1,2})\s*(?:个月|月)/);
    const days = t.match(/(?:保质期|保质|有效期限?)[：: ]*(\d{1,3})\s*(?:天|日)/);
    if (prod) {
      const base = new Date(Number(prod[1]), Number(prod[2]) - 1, Number(prod[3]));
      if (months) {
        base.setMonth(base.getMonth() + Number(months[1]));
        result.confidence += 2;
      } else if (days) {
        base.setDate(base.getDate() + Number(days[1]));
        result.confidence += 2;
      }
      if (months || days) {
        result.expireDate = base.getFullYear() + '-' + (base.getMonth() + 1) + '-' + base.getDate();
      }
    }
  }
  // 兜底: 只有一个日期, 且日期在未来 → 视为到期日
  if (result.expireDate.length === 0) {
    const any = t.match(/(\d{4})[年\-\/.](\d{1,2})[月\-\/.](\d{1,2})/);
    if (any) {
      const d = new Date(Number(any[1]), Number(any[2]) - 1, Number(any[3]));
      if (d.getTime() > Date.now()) {
        result.expireDate = any[1] + '-' + Number(any[2]) + '-' + Number(any[3]);
        result.confidence += 1;
      }
    }
  }
  // 名称: "品名: xxx" 优先, 否则取第一行有意义文本
  const nameMatch = t.match(/(?:品名|商品名称|产品名称|名称)[：: ]*([\u4e00-\u9fa5A-Za-z0-9]{2,20})/);
  if (nameMatch) {
    result.name = nameMatch[1];
    result.confidence += 1;
  } else {
    const lines = t.split(/[\n,，。;；]/).map((x) => x.trim()).filter((x) => x.length >= 2);
    for (const line of lines) {
      if (!/\d{4}/.test(line) && !/保质期|生产日期|净含量|配料|执行标准/.test(line)) {
        result.name = line.slice(0, 20);
        break;
      }
      // 一行混排(如 "纯牛奶 生产日期:2026/11/20 保质期:30天"): 剥离日期与标签后取品名
      if (result.name.length === 0) {
        const cleaned = line
          .replace(/(?:生产日期|制造日期|包装日期|保质期|有效期限?|净含量|配料|执行标准)[：: ]*[^\s,，。;；]*/g, '')
          .replace(/\d{4}[年\-\/.]\d{1,2}[月\-\/.]\d{1,2}[日号]?/g, '')
          .replace(/[A-Za-z0-9\-\/.]+/g, ' ')
          .trim();
        if (cleaned.length >= 2) {
          result.name = cleaned.slice(0, 20);
        }
      }
    }
  }
  return result;
}

// 2) 聊天文本 -> 待办任务 (规则粗筛, 不烧 AI)
function extractTaskFromText(text) {
  const t = String(text || '').trim();
  if (t.length < 4 || t.length > 60) {
    return null;
  }
  // 排除问句/感叹/纯表情
  if (/[?？]$|吗$|呢$|怎么|为什么|是不是|有没有/.test(t)) {
    return null;
  }
  // 时间词
  const timeHit = /(明天|后天|今晚|今天|周末|下周|周一|周二|周三|周四|周五|周六|周日|记得|别忘了|别忘|回头|抽空)/.test(t);
  // 动作动词
  const verbHit = /(买|取|交|送|约|洗|打扫|收拾|修|带|还|缴|充值|报名|预订|订|拿|换|寄|退)/.test(t);
  if (!timeHit || !verbHit) {
    return null;
  }
  // 提取任务文本: 去掉开头的招呼语
  let title = t.replace(/^(大家|家人们|我说一下|对了)[，, ]*/, '').trim();
  if (title.length > 40) {
    title = title.slice(0, 40);
  }
  return title;
}

// 事件提取: 时间+事件词 -> 带截止日期的事件任务
function extractEvent(text) {
  const t = String(text || '').trim();
  if (t.length < 3 || t.length > 60 || /[?？]$/.test(t)) {
    return null;
  }
  const eventHit = /(开会|会议|面试|体检|复查|聚会|聚餐|考试|出发|航班|车次|上课|讲座|培训|约见|见面|活动|报名)/.test(t);
  if (!eventHit) {
    return null;
  }
  let due = '';
  const nowD = new Date();
  const weekMap = { '一': 1, '二': 2, '三': 3, '四': 4, '五': 5, '六': 6, '日': 0, '天': 0 };
  const wm = t.match(/(下)?周([一二三四五六日天])/);
  if (wm) {
    const target = weekMap[wm[2]];
    let diff = (target - nowD.getDay() + 7) % 7;
    if (wm[1] === '下') {
      diff += 7;
    }
    if (diff === 0) {
      diff = 7;
    }
    due = bjDateStr(new Date(nowD.getTime() + diff * 86400000)) + ' 09:00';
  } else if (t.indexOf('后天') >= 0) {
    due = bjDateStr(new Date(nowD.getTime() + 2 * 86400000)) + ' 09:00';
  } else if (t.indexOf('明天') >= 0) {
    due = bjDateStr(new Date(nowD.getTime() + 86400000)) + ' 09:00';
  } else if (t.indexOf('今天') >= 0 || t.indexOf('今晚') >= 0) {
    due = bjDateStr() + ' 20:00';
  }
  // 时间点: "下午3点" "15:00" "上午9点半"
  if (due.length > 0) {
    const tm = t.match(/(\d{1,2})[:：点]/);
    if (tm) {
      let h = parseInt(tm[1], 10);
      if ((t.indexOf('下午') >= 0 || t.indexOf('晚上') >= 0) && h < 12) {
        h += 12;
      }
      due = due.slice(0, 10) + ' ' + String(h).padStart(2, '0') + ':00';
    }
  }
  return { title: '📅 ' + t.slice(0, 38), due: due };
}

// 3) 快递自动取件: 到达驿站地址且停留够久
function parcelAutoPickup(code, deviceId, address) {
  if (!address || COORD_RE.test(address)) {
    return;
  }
  const parcels = db.parcels[code] || [];
  for (const p of parcels) {
    if (p.status !== '待取件' || !p.station || p.station.length < 4) {
      continue;
    }
    const key = p.station.slice(0, 4);
    if (address.indexOf(key) < 0) {
      continue;
    }
    // 停留判定: 最近轨迹中同地址跨度 >= 3 分钟
    const now = Date.now();
    const pts = (db.history[deviceId] || [])
      .filter((x) => x.ts > now - 30 * 60 * 1000 && x.address && x.address.indexOf(key) >= 0)
      .sort((a, b) => a.ts - b.ts);
    if (pts.length < 2 || (pts[pts.length - 1].ts - pts[0].ts) < 3 * 60 * 1000) {
      continue;
    }
    p.status = '已取件';
    p.pickedAt = now;
    for (const t of (db.tasks[code] || [])) {
      if (t.id === p.taskId) {
        t.done = true;
      }
    }
    pushChannelMessage(code, BOT_ID, BOT_NAME,
      '📦 检测到你已到达「' + p.station + '」, 快递 ' + p.pickupCode + ' 已自动标记取件 (如未取件请手动修改)');
    persist();
    console.log('快递自动取件: ' + p.pickupCode + ' @' + p.station);
  }
}


// 聊天消息 -> 自动待办 (家人消息触发, 小助手/回执不触发)
function autoTaskFromMessage(code, deviceId, nickname, text) {
  if (deviceId === BOT_ID) {
    return;
  }
  // 事件优先 (带日期/时间的日程)
  const event = extractEvent(text);
  let title = '';
  let due = '';
  if (event) {
    title = event.title;
    due = event.due;
  } else {
    const taskTitle = extractTaskFromText(text);
    if (!taskTitle) {
      return;
    }
    title = taskTitle;
  }
  // 去重: 相同标题 24h 内不重复建
  for (const t of (db.tasks[code] || [])) {
    if (t.title === title && Date.now() - t.ts < 24 * 3600 * 1000) {
      return;
    }
  }
  if (!Array.isArray(db.tasks[code])) {
    db.tasks[code] = [];
  }
  db.tasks[code].push({
    id: 'tk' + Date.now().toString(36) + 'm',
    title: title,
    assignee: deviceId,
    due: due,
    done: false,
    createdBy: 'auto',
    ts: Date.now()
  });
  persist();
  const prefix = event ? '📅 已从消息中自动记录日程' : '📋 已从消息中自动记入待办';
  pushChannelMessage(code, BOT_ID, BOT_NAME, prefix + ': 「' + title + '」'
    + (due.length > 0 ? ' (' + due + ')' : '') + ' · ' + (db.memberNames[deviceId] || nickname));
  console.log('自动建任务: ' + title);
}

// ---------- v19: 快递100 物流轨迹接入 ----------
const KUAIDI100_KEY = process.env.KD100_KEY || '';
const KD100_CUSTOMER = process.env.KD100_CUSTOMER || '';

// 单号前缀 -> 快递公司编码
function guessCom(num) {
  const n = String(num || '').toUpperCase();
  if (n.startsWith('YT')) {
    return 'yuantong';
  }
  if (n.startsWith('SF')) {
    return 'shunfeng';
  }
  if (n.startsWith('JD')) {
    return 'jd';
  }
  if (n.startsWith('ZT')) {
    return 'zhongtong';
  }
  if (n.startsWith('YD')) {
    return 'yunda';
  }
  if (n.startsWith('STO') || n.startsWith('778')) {
    return 'shentong';
  }
  if (n.startsWith('JT')) {
    return 'jtexpress';
  }
  if (n.startsWith('EMS') || n.startsWith('1')) {
    return 'ems';
  }
  return 'yuantong';
}

// 调用快递100 实时查询
function queryKd100(com, num, callback) {
  const crypto = require('crypto');
  const https = require('https');
  const param = JSON.stringify({ com: com, num: num });
  const sign = crypto.createHash('md5').update(param + KUAIDI100_KEY + KD100_CUSTOMER).digest('hex').toUpperCase();
  const body = 'customer=' + KD100_CUSTOMER + '&sign=' + sign + '&param=' + encodeURIComponent(param);
  const req = https.request({
    hostname: 'poll.kuaidi100.com',
    path: '/poll/query.do',
    method: 'POST',
    headers: { 'Content-Type': 'application/x-www-form-urlencoded', 'Content-Length': Buffer.byteLength(body) },
    timeout: 15000
  }, (r) => {
    let buf = '';
    r.on('data', (c) => buf += c);
    r.on('end', () => {
      try {
        callback(JSON.parse(buf));
      } catch (e) {
        callback(null);
      }
    });
  });
  req.on('error', () => callback(null));
  req.write(body);
  req.end();
}

// 从轨迹文本提取信息并更新快递记录
function applyTrackToParcel(code, p, data) {
  if (!data || !Array.isArray(data.data) || data.data.length === 0) {
    return false;
  }
  const latest = data.data[0];
  const ctx = String(latest.context || '');
  let changed = false;
  // 最新轨迹文本
  if (p.lastTrack !== ctx) {
    p.lastTrack = ctx.slice(0, 120);
    p.lastTrackTime = latest.time || '';
    p.trackedAt = Date.now();
    changed = true;
  }
  // 提取取件码
  const codeMatch = ctx.match(/(?:取件码|提货码|取货码|取件凭码)[：: ]*([0-9A-Za-z]{3,10})/);
  if (codeMatch && p.pickupCode !== codeMatch[1]) {
    p.pickupCode = codeMatch[1];
    changed = true;
    pushChannelMessage(code, BOT_ID, BOT_NAME,
      '📦 快递 ' + (p.trackingNo || '') + ' 到达驿站, 自动获取取件码: ' + codeMatch[1]);
  }
  // 提取驿站名
  const stationMatch = ctx.match(/([\u4e00-\u9fa5A-Za-z0-9]{2,20}(?:驿站|快递柜|代收点|服务中心|菜鸟))/);
  if (stationMatch && (!p.station || p.station.length === 0)) {
    p.station = stationMatch[1].slice(0, 40);
    changed = true;
  }
  // 状态判定
  const state = String(data.state || '');
  if (state === '3' || /已签收|已领取|已取件|已投递/.test(ctx)) {
    if (p.status !== '已取件') {
      p.status = '已取件';
      p.pickedAt = Date.now();
      for (const t of (db.tasks[code] || [])) {
        if (t.id === p.taskId) {
          t.done = true;
        }
      }
      changed = true;
      pushChannelMessage(code, BOT_ID, BOT_NAME, '📦 快递已签收: ' + (p.trackingNo || p.pickupCode));
    }
  } else if (/驿站|快递柜|代收点|待取件|请取件/.test(ctx)) {
    if (p.status === '待取件' && !p.station) {
      p.status = '待取件';
      changed = true;
    } else if (p.status !== '待取件') {
      p.status = '待取件';
      changed = true;
      pushChannelMessage(code, BOT_ID, BOT_NAME,
        '📦 快递已到达' + (p.station ? '「' + p.station + '」' : '驿站') + ', 记得取件' + (p.pickupCode ? ' (取件码 ' + p.pickupCode + ')' : ''));
    }
  }
  return changed;
}

// 定时刷新: 白天 8-22 点, 每 4 小时查一次在途/待取快递
function parcelTrackRefresh() {
  const nowH = bjNow().getUTCHours();
  if (nowH < 8 || nowH >= 22) {
    return;
  }
  let calls = 0;
  for (const code of Object.keys(db.parcels || {})) {
    for (const p of (db.parcels[code] || [])) {
      if (p.status === '已取件' || !p.trackingNo || p.trackingNo.length < 6) {
        continue;
      }
      if (p.trackedAt && Date.now() - p.trackedAt < 4 * 3600 * 1000) {
        continue;
      }
      if (calls >= 5) {
        break; // 单轮最多 5 次调用, 省额度
      }
      calls += 1;
      const com = p.com || guessCom(p.trackingNo);
      queryKd100(com, p.trackingNo, (data) => {
        if (data && applyTrackToParcel(code, p, data)) {
          persist();
        }
      });
    }
  }
}

// ---------- v20: 高德地图 API 接入 (逆地理/天气/ETA) ----------
const AMAP_KEY = process.env.AMAP_KEY || '';

// 高德逆地理: 精确到街道门牌
function amapRegeo(lat, lng, cb) {
  const url = 'https://restapi.amap.com/v3/geocode/regeo?key=' + AMAP_KEY
    + '&location=' + lng + ',' + lat + '&extensions=base&radius=300';
  const req = https.get(url, { timeout: 6000 }, (r) => {
    let buf = '';
    r.on('data', (c) => { buf += c; });
    r.on('end', () => {
      let addr = '';
      try {
        const j = JSON.parse(buf);
        if (j.status === '1' && j.regeocode) {
          const fa = String(j.regeocode.formatted_address || '').replace(/^中华人民共和国/, '').trim();
          if (fa.length > 0) {
            addr = fa.slice(0, 60) + ' 附近';
          }
        }
      } catch (e) {
        addr = '';
      }
      cb(addr);
    });
  });
  req.on('timeout', () => req.destroy());
  req.on('error', () => cb(''));
}

// 高德天气恶劣判定
function amapBad(text, windpower) {
  const pw = parseInt(String(windpower || '').replace(/[^0-9]/g, ''), 10) || 0;
  if (/暴雨|大雨|雷阵雨|暴雪|大雪|冰雹/.test(String(text))) {
    return '恶劣天气';
  }
  if (pw >= 6) {
    return '大风';
  }
  return '';
}

// 高德天气查询: 返回 {temp, text, wind, humidity} 
function amapWeather(city, cb) {
  const url = 'https://restapi.amap.com/v3/weather/weatherInfo?key=' + AMAP_KEY
    + '&city=' + encodeURIComponent(city) + '&extensions=base';
  const req = https.get(url, { timeout: 8000 }, (r) => {
    let buf = '';
    r.on('data', (c) => { buf += c; });
    r.on('end', () => {
      try {
        const j = JSON.parse(buf);
        if (j.status === '1' && j.lives && j.lives.length > 0) {
          const w = j.lives[0];
          cb({
            temp: parseInt(w.temperature, 10) || 0,
            text: String(w.weather || '晴'),
            wind: `${w.winddirection || ''}风${w.windpower || ''}`,
            humidity: w.humidity || '',
            windpower: w.windpower || ''
          });
          return;
        }
      } catch (e) {
      }
      cb(null);
    });
  });
  req.on('timeout', () => req.destroy());
  req.on('error', () => cb(null));
}

// 高德路径规划 ETA 缓存 (5 分钟内复用)
const amapEtaCache = {};
function refreshEtaFor(deviceId, homeCoord) {
  const dev = db.devices[deviceId];
  if (!dev || !homeCoord) {
    return;
  }
  const hit = amapEtaCache[deviceId];
  if (hit && Date.now() - hit.ts < 5 * 60 * 1000) {
    return;
  }
  const url = 'https://restapi.amap.com/v3/direction/driving?key=' + AMAP_KEY
    + '&origin=' + dev.longitude + ',' + dev.latitude
    + '&destination=' + homeCoord.lng + ',' + homeCoord.lat;
  const req = https.get(url, { timeout: 6000 }, (r) => {
    let buf = '';
    r.on('data', (c) => { buf += c; });
    r.on('end', () => {
      try {
        const j = JSON.parse(buf);
        if (j.status === '1' && j.route && j.route.paths && j.route.paths[0]) {
          const dur = parseInt(j.route.paths[0].duration, 10) || 0;
          amapEtaCache[deviceId] = { min: Math.max(1, Math.round(dur / 60)), ts: Date.now() };
        }
      } catch (e) {
      }
    });
  });
  req.on('timeout', () => req.destroy());
  req.on('error', () => {
  });
}

// ---------- v21: 和风天气灾害预警 ----------
const QW_KEY = process.env.QW_KEY || '';
const QW_HOST = process.env.QW_HOST || '';

// 查询坐标附近的气象预警
function qweatherAlert(lat, lng, cb) {
  const https = require('https');
  const zlib = require('zlib');
  const url = 'https://' + QW_HOST + '/weatheralert/v1/current/' + lat.toFixed(4) + '/' + lng.toFixed(4);
  const req = https.get(url, {
    headers: { 'Accept-Encoding': 'identity', 'X-QW-Api-Key': QW_KEY },
    timeout: 8000
  }, (r) => {
    let chunks = [];
    r.on('data', (c) => chunks.push(c));
    r.on('end', () => {
      let buf = Buffer.concat(chunks);
      try {
        buf = zlib.gunzipSync(buf);
      } catch (e) {
      }
      try {
        const j = JSON.parse(buf.toString('utf8'));
        cb(Array.isArray(j.alerts) ? j.alerts : []);
      } catch (e) {
        cb([]);
      }
    });
  });
  req.on('timeout', () => req.destroy());
  req.on('error', () => cb([]));
}

// 预警颜色 -> 中文
function alertColorName(code) {
  const map = { blue: '蓝色', yellow: '黄色', orange: '橙色', red: '红色' };
  return map[String(code || '')] || '';
}

// 每小时检查: 每家庭取一个有效成员坐标查预警, 新预警推送
function checkWeatherWarnings() {
  for (const code of Object.keys(db.families)) {
    const members = db.families[code] || [];
    let dev = null;
    for (const id of members) {
      if (db.privacy[id] !== true && db.devices[id] && db.devices[id].latitude) {
        dev = db.devices[id];
        break;
      }
    }
    if (!dev) {
      continue;
    }
    qweatherAlert(dev.latitude, dev.longitude, (alerts) => {
      for (const a of alerts) {
        if (!a || !a.id) {
          continue;
        }
        if (!db.warnSent[code]) {
          db.warnSent[code] = {};
        }
        if (db.warnSent[code][a.id]) {
          continue;
        }
        db.warnSent[code][a.id] = true;
        const color = alertColorName(a.color && a.color.code);
        const headline = a.headline || ((a.eventType && a.eventType.name) || '气象预警');
        const desc = String(a.description || '').slice(0, 110);
        pushChannelMessage(code, BOT_ID, BOT_NAME,
          '⚠️ 气象预警 (' + (color || '蓝色') + ')\n' + headline + '\n' + desc);
        persist();
        console.log('气象预警推送: ' + headline);
      }
    });
  }
}

// ---------- v22: AQI / 分钟级降水 / POI 类型识别 ----------

// 和风空气质量 (新版接口 /airquality/v1/current/{lat}/{lng})
function qweatherAir(lat, lng, cb) {
  const https = require('https');
  const zlib = require('zlib');
  const url = 'https://' + QW_HOST + '/airquality/v1/current/' + lat.toFixed(4) + '/' + lng.toFixed(4);
  const req = https.get(url, {
    headers: { 'Accept-Encoding': 'identity', 'X-QW-Api-Key': QW_KEY },
    timeout: 8000
  }, (r) => {
    let chunks = [];
    r.on('data', (c) => chunks.push(c));
    r.on('end', () => {
      let buf = Buffer.concat(chunks);
      try {
        buf = zlib.gunzipSync(buf);
      } catch (e) {
      }
      try {
        const j = JSON.parse(buf.toString('utf8'));
        if (Array.isArray(j.indexes) && j.indexes.length > 0) {
          const idx = j.indexes[0];
          cb({ aqi: idx.aqi, category: idx.category, primary: idx.primaryPollutant || '' });
          return;
        }
      } catch (e) {
      }
      cb(null);
    });
  });
  req.on('timeout', () => req.destroy());
  req.on('error', () => cb(null));
}

// 和风分钟级降水 (5分钟粒度, 未来2小时)
function qweatherRain(lat, lng, cb) {
  const https = require('https');
  const zlib = require('zlib');
  const url = 'https://' + QW_HOST + '/v7/minutely/5m?location=' + lng.toFixed(4) + ',' + lat.toFixed(4) + '&key=' + QW_KEY;
  const req = https.get(url, { headers: { 'Accept-Encoding': 'identity' }, timeout: 8000 }, (r) => {
    let chunks = [];
    r.on('data', (c) => chunks.push(c));
    r.on('end', () => {
      let buf = Buffer.concat(chunks);
      try {
        buf = zlib.gunzipSync(buf);
      } catch (e) {
      }
      try {
        const j = JSON.parse(buf.toString('utf8'));
        if (j.code === '200') {
          cb({ summary: String(j.summary || '') });
          return;
        }
      } catch (e) {
      }
      cb(null);
    });
  });
  req.on('timeout', () => req.destroy());
  req.on('error', () => cb(null));
}

// 高德 POI 类型: 坐标 -> 地点类型 (如 购物服务;超市)
function amapPoiType(lat, lng, cb) {
  const url = 'https://restapi.amap.com/v3/geocode/regeo?key=' + AMAP_KEY
    + '&location=' + lng + ',' + lat + '&extensions=all&radius=200';
  const req = https.get(url, { timeout: 6000 }, (r) => {
    let buf = '';
    r.on('data', (c) => { buf += c; });
    r.on('end', () => {
      try {
        const j = JSON.parse(buf);
        if (j.status === '1' && j.regeocode && Array.isArray(j.regeocode.pois) && j.regeocode.pois.length > 0) {
          const poi = j.regeocode.pois[0];
          cb(String(poi.type || ''));
          return;
        }
      } catch (e) {
      }
      cb('');
    });
  });
  req.on('timeout', () => req.destroy());
  req.on('error', () => cb(''));
}

// POI 类型缓存: 地址前缀 -> {type, ts}
function poiTypeOf(place) {
  if (!place || !db.poiType) {
    return '';
  }
  const key = String(place).slice(-10);
  for (const k of Object.keys(db.poiType)) {
    if (key.indexOf(k) >= 0 || k.indexOf(key.slice(0, 6)) >= 0) {
      const c = db.poiType[k];
      if (Date.now() - c.ts < 7 * 24 * 3600 * 1000) {
        return c.type;
      }
    }
  }
  return '';
}

// 根据 POI 类型推断行为
function activityFromPoiType(poiType, min, hour) {
  const t = String(poiType);
  if (/购物/.test(t)) {
    return hour >= 17 ? '像是在买晚饭/日用品' : '在购物';
  }
  if (/医疗|药店|医院/.test(t)) {
    return '在就医/买药';
  }
  if (/学校|教育|科教文化/.test(t)) {
    return min >= 120 ? '在上课/自习' : '短暂到校';
  }
  if (/餐饮/.test(t)) {
    return '在外就餐';
  }
  if (/体育|运动|休闲/.test(t)) {
    return '在锻炼/休闲';
  }
  if (/交通设施|道路附属/.test(t)) {
    return '在乘车/候车';
  }
  if (/公司|商务|写字楼/.test(t)) {
    return '在工作/办事';
  }
  if (/住宅|小区/.test(t)) {
    return '在家/回住所';
  }
  return '';
}

// ---------- v23: 服药OCR解析 + 围栏智能建议 ----------

// 药品文本解析: 药品名 + 剂量
function parseMedText(text) {
  const t = String(text || '');
  const result = { name: '', dosage: '', confidence: 0 };
  // 1) "药品名称: xxx" 关键词
  const kw = t.match(/(?:药品名称|药名|品名)[：: ]*([\u4e00-\u9fa5A-Za-z0-9]{2,24})/);
  if (kw) {
    result.name = kw[1];
    result.confidence += 2;
  }
  // 2) 剂型后缀: XX片/胶囊/颗粒/口服液/丸/糖浆/软膏/滴眼液/喷雾
  if (result.name.length === 0) {
    const dose = t.match(/([\u4e00-\u9fa5A-Za-z0-9]{2,18}(?:片|胶囊|颗粒|口服液|丸|糖浆|软膏|滴眼液|喷雾|散|膏|贴))/);
    if (dose) {
      result.name = dose[1];
      result.confidence += 2;
    }
  }
  // 3) 剂量: "0.5g" "每次1片" "一日3次"
  const spec = t.match(/(\d+(?:\.\d+)?\s*(?:mg|g|ml|毫克|克|毫升))/);
  if (spec) {
    result.dosage = spec[1];
    result.confidence += 1;
  }
  const freq = t.match(/(每次\s*\d+\s*(?:片|粒|袋|支|ml|毫升)|一日\s*\d+\s*次|每日\s*\d+\s*次)/);
  if (freq) {
    result.dosage = (result.dosage + ' ' + freq[1]).trim();
    result.confidence += 1;
  }
  return result;
}

// 围栏智能建议: 常去地点未设围栏 → 每日推一次建议
function fenceSuggestCheck() {
  const today = bjDateStr();
  for (const code of Object.keys(db.families)) {
    for (const id of (db.families[code] || [])) {
      if (db.privacy[id] === true) {
        continue;
      }
      const key = 'fencesug:' + code + ':' + id + ':' + today;
      if (db.aiDone[key]) {
        continue;
      }
      const model = routineModelOf(id);
      if (!model.ready || !model.topPlaces || model.topPlaces.length === 0) {
        continue;
      }
      const top = model.topPlaces[0];
      const fences = (db.fences[code] || {}).list || [];
      let covered = false;
      for (const f of fences) {
        if (top.indexOf(f.name) >= 0 || f.name.indexOf(top.slice(-6)) >= 0) {
          covered = true;
          break;
        }
      }
      if (covered) {
        continue;
      }
      db.aiDone[key] = true;
      pushChannelMessage(code, BOT_ID, BOT_NAME,
        '💡 围栏建议: ' + (db.memberNames[id] || '家人') + ' 近两周常去「' + top.slice(-14) + '」，还没有设围栏——在家人动态页点「在此加围栏」即可开启进出提醒');
      persist();
    }
  }
}

// 启动时补齐历史条目口语标签(每轮最多 5 条)
function backfillKbTags() {
  let count = 0;
  for (const code of Object.keys(db.kb)) {
    for (const it of (db.kb[code] || [])) {
      if (count >= 5) {
        return;
      }
      if (!Array.isArray(it.tags) || it.tags.length === 0) {
        expandKbTags(it);
        count += 1;
      }
    }
  }
}

server.listen(PORT, '0.0.0.0', () => {
  console.log(`FamilyGuard server v7 listening on 0.0.0.0:${PORT}`);
  setTimeout(backfillKbTags, 8000);
});

// FamilyGuard 演示剧情脚本
// 用法: node demo.js setup   -> 布置场景(围栏+基线状态+回拨妈妈静止时间)
//       node demo.js play    -> 触发剧情(爸爸离家/妈妈活动/SOS)
//       node demo.js status  -> 查看当前家庭快照
const http = require('http');
const fs = require('fs');
const path = require('path');

const HOST = '127.0.0.1';
const PORT = 8080;
const TOKEN = process.env.FG_TOKEN || 'fg-demo-2026';
const DB_FILE = path.join(__dirname, 'statuses.json');

const CODE = 'Z4FR2R';
const DAD = 'fg-d4apzqst-mx6zhp3z';
const MOM = 'fg-demo-mom-01';

function post(pathname, body) {
  return new Promise((resolve, reject) => {
    const data = JSON.stringify(body);
    const req = http.request({
      hostname: HOST, port: PORT, path: pathname, method: 'POST',
      headers: { 'X-Auth-Token': TOKEN, 'Content-Type': 'application/json', 'Content-Length': Buffer.byteLength(data) }
    }, (res) => {
      let buf = '';
      res.on('data', (c) => { buf += c; });
      res.on('end', () => resolve(buf));
    });
    req.on('error', reject);
    req.end(data);
  });
}

function get(pathname) {
  return new Promise((resolve, reject) => {
    http.get({ hostname: HOST, port: PORT, path: pathname, headers: { 'X-Auth-Token': TOKEN } }, (res) => {
      let buf = '';
      res.on('data', (c) => { buf += c; });
      res.on('end', () => resolve(buf));
    }).on('error', reject);
  });
}

function statusOf(deviceId, nickname, lat, lng, address, motion) {
  return { deviceId, nickname, latitude: lat, longitude: lng, address, motion, timestamp: Date.now() };
}

async function setup() {
  console.log('[1] 给演示机设围栏: 万锦星城 半径500米');
  console.log(await post('/fence/add', { deviceId: DAD, lat: 38.3720, lng: 117.3310, radius: 500, name: '万锦星城的家' }));

  console.log('[2] 演示机 在家 (围栏基线)');
  console.log(await post('/status', statusOf(DAD, '我', 38.3720, 117.3310, '河北省沧州市黄骅市万锦星城B区5号楼附近', '静止')));

  console.log('[3] 妈妈 在学院路, 状态静止 (基线)');
  console.log(await post('/status', statusOf(MOM, '妈妈', 38.3680, 117.3200, '河北省沧州市黄骅市学院路附近', '静止')));

  // 回拨妈妈的"静止起点"到 90 分钟前 (真实场景需等1小时, 演示直接改)
  const db = JSON.parse(fs.readFileSync(DB_FILE, 'utf-8'));
  db.motion[MOM] = { state: '静止', since: Date.now() - 90 * 60 * 1000 };
  fs.writeFileSync(DB_FILE, JSON.stringify(db));
  console.log('[4] 妈妈的静止起点已回拨到 90 分钟前');
  console.log('>>> 请重启服务: sudo systemctl restart familyguard, 然后执行 node demo.js play');
}

async function play() {
  console.log('[剧情1] 演示机 离开围栏(万锦星城 -> 学院路, 约1.8km) => 触发"离开家"告警');
  console.log(await post('/status', statusOf(DAD, '我', 38.3820, 117.3500, '河北省沧州市黄骅市学院路附近', '步行')));

  console.log('[剧情2] 妈妈 静止90分钟后开始活动 => 触发"长时间静止"提醒');
  console.log(await post('/status', statusOf(MOM, '妈妈', 38.3685, 117.3205, '河北省沧州市黄骅市学院路附近', '步行')));

  console.log('[剧情3] 妈妈 发起 SOS 紧急求助 => 触发 SOS 告警(附位置)');
  console.log(await post('/sos', { deviceId: MOM }));

  console.log('--- 当前家庭快照 ---');
  console.log(await get('/statuses?code=' + CODE));
}

async function showStatus() {
  console.log(await get('/statuses?code=' + CODE));
}

const mode = process.argv[2] || 'status';
if (mode === 'setup') { setup().catch((e) => { console.error(e); process.exit(1); }); }
else if (mode === 'play') { play().catch((e) => { console.error(e); process.exit(1); }); }
else { showStatus().catch((e) => { console.error(e); process.exit(1); }); }

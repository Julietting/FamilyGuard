// 云同步服务: 自建 HTTP 后端 (腾讯云轻量服务器 + server/server.js v3)
// 接口: 状态同步 / 家庭组 / SOS / 围栏 / 隐私 / 历史 / 日报
// 鉴权头 X-Auth-Token

import { http } from '@kit.NetworkKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { BusinessError } from '@kit.BasicServicesKit';
import {
  DeviceStatusData, AlertItem, OfflineInfo, FamilySnapshot,
  HistoryPoint, PlaceCount, ReportData, ChannelMessage, BillItem,
  RoutineModel, TodaySample, RoutineMember, AiAnalysisItem, StoryInfo, ContextInfo, TrendWeek, SafetyMember, TrendsMember, MedItem, KBItem, TaskItem, ItemInfo, IotDevice, DayPlan, StaySeg, ParcelItem
} from '../model/CloudModels';
import { FenceInfo } from './StatusStore';

const TAG = 0x0001;
const SERVER_URL = 'http://122.152.250.205:8080';
const AUTH_TOKEN = 'fg-demo-2026';          // 与服务器 FG_TOKEN 保持一致(部署时改成你的令牌)

function errorMsg(code: number): string {
  switch (code) {
    case 7: return '无法连接服务器(检查服务器是否运行/防火墙8080端口)';
    case 8: return '请求超时';
    case 401: return '鉴权失败(token不匹配)';
    case 400: return '服务端拒绝(参数格式错误)';
    case 404: return '邀请码不存在';
    default: return `错误码 ${code}`;
  }
}

interface WireStatus {
  deviceId?: string;
  nickname?: string;
  latitude?: number;
  longitude?: number;
  address?: string;
  motion?: string;
  timestamp?: number;
  steps?: number;
}

interface WireAlert {
  id?: number;
  type?: string;
  fromId?: string;
  from?: string;
  msg?: string;
  ts?: number;
}

interface WireOffline {
  deviceId?: string;
  nickname?: string;
  minutes?: number;
}

interface SnapshotResponse {
  code?: number;
  msg?: string;
  data?: WireStatus[];
  alerts?: WireAlert[];
  offline?: WireOffline[];
}

interface WireHistoryPoint {
  lat?: number;
  lng?: number;
  address?: string;
  motion?: string;
  ts?: number;
}

interface HistoryResponse {
  code?: number;
  msg?: string;
  data?: WireHistoryPoint[];
}

interface WirePlace {
  address?: string;
  count?: number;
}

interface WireReport {
  deviceId?: string;
  nickname?: string;
  date?: string;
  points?: number;
  distanceM?: number;
  walkSec?: number;
  runSec?: number;
  stillSec?: number;
  places?: WirePlace[];
  startTs?: number;
  endTs?: number;
}

interface ReportResponse {
  code?: number;
  msg?: string;
  data?: WireReport;
}

interface WireFamilyResult {
  code?: string;
}

interface FamilyResponse {
  code?: number;
  msg?: string;
  data?: WireFamilyResult;
}

interface SimpleResponse {
  code?: number;
  msg?: string;
}

interface IdentityBody {
  deviceId: string;
  nickname: string;
  code?: string;
}

interface LeaveBody {
  deviceId: string;
}

interface SosBody {
  deviceId: string;
}

interface FenceBody {
  deviceId: string;
  name?: string;
  lat?: number;
  lng?: number;
  lat2?: number;
  lng2?: number;
  radius?: number;
  fenceId?: string;
}

interface WireFence {
  id?: string;
  name?: string;
  type?: string;
  lat?: number;
  lng?: number;
  lat2?: number;
  lng2?: number;
  radius?: number;
  ownerId?: string;
}

interface FenceListResponse {
  code?: number;
  msg?: string;
  data?: WireFence[];
}

interface FenceAddResponse {
  code?: number;
  msg?: string;
  data?: WireFence;
}

interface PrivacyBody {
  deviceId: string;
  enabled: boolean;
}

interface WireMessage {
  id?: string;
  deviceId?: string;
  nickname?: string;
  text?: string;
  ts?: number;
}

interface MessageListResponse {
  code?: number;
  msg?: string;
  data?: WireMessage[];
}

interface MessageResponse {
  code?: number;
  msg?: string;
  data?: WireMessage;
}

interface MessageBody {
  code: string;
  deviceId: string;
  nickname: string;
  text: string;
}

interface WireBill {
  id?: string;
  deviceId?: string;
  nickname?: string;
  category?: string;
  amount?: number;
  note?: string;
  ts?: number;
}

interface BillListResponse {
  code?: number;
  msg?: string;
  data?: WireBill[];
}

interface BillResponse {
  code?: number;
  msg?: string;
  data?: WireBill;
}

interface BillBody {
  code: string;
  deviceId: string;
  nickname: string;
  category: string;
  amount: number;
  note: string;
}

interface BillDelBody {
  deviceId: string;
  billId: string;
}

interface WireModel {
  ready?: boolean;
  days?: number;
  distMean?: number;
  distLow?: number;
  home?: string;
  topPlaces?: string[];
  activeHours?: number[];
}

interface WireToday {
  date?: string;
  dist?: number;
  activeMin?: number;
  firstActive?: number;
  lastActive?: number;
  points?: number;
  places?: string[];
}

interface WireRoutineMember {
  deviceId?: string;
  nickname?: string;
  model?: WireModel;
  today?: WireToday | null;
  deviations?: string[];
}

interface RoutineResponse {
  code?: number;
  msg?: string;
  data?: WireRoutineMember[];
}

interface WireAnalysis {
  date?: string;
  text?: string;
  ts?: number;
}

interface AnalysisListResponse {
  code?: number;
  msg?: string;
  data?: WireAnalysis[];
}

interface WireStaySeg {
  place?: string;
  enter?: string;
  leave?: string;
  min?: number;
  act?: string;
}

interface WireStory {
  date?: string;
  text?: string;
  source?: string;
  ts?: number;
  stays?: WireStaySeg[];
}

interface StoryResponse {
  code?: number;
  msg?: string;
  data?: WireStory;
}

interface WireMed {
  id?: string;
  deviceId?: string;
  nickname?: string;
  name?: string;
  times?: string[];
}

interface MedListResponse {
  code?: number;
  msg?: string;
  data?: WireMed[];
}

interface WireKB {
  id?: string;
  deviceId?: string;
  nickname?: string;
  title?: string;
  content?: string;
  ts?: number;
}

interface KBListResponse {
  code?: number;
  msg?: string;
  data?: WireKB[];
}

interface WireTask {
  id?: string;
  title?: string;
  assignee?: string;
  due?: string;
  done?: boolean;
  createdBy?: string;
  ts?: number;
}

interface TaskListResponse {
  code?: number;
  msg?: string;
  data?: WireTask[];
}

interface SimpleItemBody {
  code: string;
  deviceId: string;
  nickname: string;
  name?: string;
  times?: string[];
  title?: string;
  content?: string;
  assignee?: string;
  due?: string;
  id?: string;
}

interface WireItem {
  id?: string;
  name?: string;
  expireDate?: string;
  barcode?: string;
  deviceId?: string;
  nickname?: string;
}

interface ItemListResponse {
  code?: number;
  msg?: string;
  data?: WireItem[];
}

interface WireIotDevice {
  id?: string;
  name?: string;
  type?: string;
  on?: boolean;
}

interface IotRulesWire {
  onArrive?: string;
  onLeave?: string;
}

interface IotDataWire {
  devices?: WireIotDevice[];
  rules?: IotRulesWire;
}

interface IotResponse {
  code?: number;
  msg?: string;
  data?: IotDataWire;
}

interface WireDayPlan {
  date?: string;
  text?: string;
  ts?: number;
}

interface PlanListResponse {
  code?: number;
  msg?: string;
  data?: WireDayPlan[];
}

interface WireParcel {
  id?: string;
  pickupCode?: string;
  trackingNo?: string;
  company?: string;
  station?: string;
  status?: string;
  source?: string;
  nickname?: string;
  ts?: number;
  pickedAt?: number;
  lastTrack?: string;
  lastTrackTime?: string;
}

interface ParcelListResponse {
  code?: number;
  msg?: string;
  data?: WireParcel[];
}

interface ParcelParseResponse {
  code?: number;
  msg?: string;
  data?: WireParcel;
}

interface WireMedParse {
  name?: string;
  dosage?: string;
  confidence?: number;
}

interface MedParseResponse {
  code?: number;
  msg?: string;
  data?: WireMedParse;
}

interface WireItemParse {
  name?: string;
  expireDate?: string;
  confidence?: number;
}

interface ItemParseResponse {
  code?: number;
  msg?: string;
  data?: WireItemParse;
}

interface ParcelBody {
  code: string;
  deviceId: string;
  nickname: string;
  id?: string;
  text?: string;
  pickupCode?: string;
  trackingNo?: string;
  company?: string;
  station?: string;
  source?: string;
}

interface WireCurrentCtx {
  mode?: string;
  name?: string;
  startTs?: number;
}

interface WireTodayMin {
  study?: number;
  sleep?: number;
  entertain?: number;
  rest?: number;
  exercise?: number;
  chores?: number;
  sleepEstimate?: number;
}

interface WirePrivacy {
  study?: boolean;
  sleep?: boolean;
  entertain?: boolean;
  rest?: boolean;
  exercise?: boolean;
  chores?: boolean;
  sleepEstimate?: boolean;
}

interface WireContextMember {
  deviceId?: string;
  nickname?: string;
  current?: WireCurrentCtx | null;
  todayMin?: WireTodayMin;
  privacy?: WirePrivacy;
  isSelf?: boolean;
}

interface ContextListResponse {
  code?: number;
  msg?: string;
  data?: WireContextMember[];
}

interface ContextSetBody {
  code: string;
  deviceId: string;
  nickname: string;
  mode?: string;
  hidden?: boolean;
}

interface WireTrendWeek {
  label?: string;
  days?: number;
  distAvg?: number;
  activeMinAvg?: number;
}

interface WireTrendsMember {
  deviceId?: string;
  nickname?: string;
  weeks?: WireTrendWeek[];
}

interface TrendsResponse {
  code?: number;
  msg?: string;
  data?: WireTrendsMember[];
}

interface WireSafety {
  deviceId?: string;
  nickname?: string;
  status?: string;
  signals?: string[];
  etaMin?: number | null;
  lastSeen?: number;
  address?: string;
}

interface SafetyResponse {
  code?: number;
  msg?: string;
  data?: WireSafety[];
}

function toModel(w: WireModel): RoutineModel {
  const m = new RoutineModel();
  m.ready = w.ready ?? false;
  m.days = w.days ?? 0;
  m.distMean = w.distMean ?? 0;
  m.distLow = w.distLow ?? 0;
  m.home = w.home ?? '';
  m.topPlaces = w.topPlaces ?? [];
  m.activeHours = w.activeHours ?? [];
  return m;
}

function toToday(w: WireToday): TodaySample {
  const t = new TodaySample();
  t.date = w.date ?? '';
  t.dist = w.dist ?? 0;
  t.activeMin = w.activeMin ?? 0;
  t.firstActive = w.firstActive ?? -1;
  t.lastActive = w.lastActive ?? -1;
  t.points = w.points ?? 0;
  t.places = w.places ?? [];
  return t;
}

// Wire -> 模型
function toMessage(w: WireMessage): ChannelMessage {
  const m = new ChannelMessage();
  m.id = w.id ?? '';
  m.deviceId = w.deviceId ?? '';
  m.nickname = w.nickname ?? '';
  m.text = w.text ?? '';
  m.ts = w.ts ?? 0;
  return m;
}

function toBill(w: WireBill): BillItem {
  const b = new BillItem();
  b.id = w.id ?? '';
  b.deviceId = w.deviceId ?? '';
  b.nickname = w.nickname ?? '';
  b.category = w.category ?? '';
  b.amount = w.amount ?? 0;
  b.note = w.note ?? '';
  b.ts = w.ts ?? 0;
  return b;
}

const COMMON_HEADERS: Record<string, string> = {
  'Content-Type': 'application/json',
  'X-Auth-Token': AUTH_TOKEN
};

export class CloudSync {
  // ---------- 通用请求 ----------

  // 通用 POST: 返回解析后的响应对象, 失败返回 null
  private static async post(pathStr: string, bodyObj: object,
    onError?: (msg: string) => void): Promise<SimpleResponse | null> {
    const req = http.createHttp();
    try {
      const resp = await req.request(`${SERVER_URL}${pathStr}`, {
        method: http.RequestMethod.POST,
        header: COMMON_HEADERS,
        extraData: JSON.stringify(bodyObj),
        connectTimeout: 8000,
        readTimeout: 8000
      });
      if (resp.responseCode !== 200) {
        let detail = errorMsg(resp.responseCode);
        try {
          const parsed = JSON.parse(resp.result as string) as SimpleResponse;
          if (parsed.msg && parsed.msg.length > 0) {
            detail = parsed.msg;
          }
        } catch (e) {
          // 保留默认错误信息
        }
        onError?.(detail);
        return null;
      }
      return JSON.parse(resp.result as string) as SimpleResponse;
    } catch (err) {
      const e = err as BusinessError;
      onError?.(`网络异常: ${errorMsg(e.code)}`);
      hilog.error(TAG, 'CloudSync', 'post %{public}s 异常 code=%{public}d', pathStr, e.code);
      return null;
    } finally {
      req.destroy();
    }
  }

  // 通用 GET(JSON): 失败返回 null
  private static async getJson(pathStr: string,
    onError?: (msg: string) => void): Promise<SimpleResponse | null> {
    const req = http.createHttp();
    try {
      const resp = await req.request(`${SERVER_URL}${pathStr}`, {
        method: http.RequestMethod.GET,
        header: COMMON_HEADERS,
        connectTimeout: 8000,
        readTimeout: 8000
      });
      if (resp.responseCode !== 200) {
        onError?.(`请求失败: ${errorMsg(resp.responseCode)}`);
        return null;
      }
      return JSON.parse(resp.result as string) as SimpleResponse;
    } catch (err) {
      const e = err as BusinessError;
      onError?.(`网络异常: ${errorMsg(e.code)}`);
      return null;
    } finally {
      req.destroy();
    }
  }

  // ---------- 家庭快照 ----------

  // 拉取家庭快照(成员+告警+离线); 失败返回空快照
  static async fetchSnapshot(familyCode: string, onError?: (msg: string) => void): Promise<FamilySnapshot> {
    const result = new FamilySnapshot();
    if (familyCode.length === 0) {
      return result;
    }
    const resp = await CloudSync.getJson(`/statuses?code=${encodeURIComponent(familyCode)}`, onError);
    if (resp === null) {
      return result;
    }
    const parsed = resp as SnapshotResponse;
    for (const w of (parsed.data ?? [])) {
      const d = new DeviceStatusData();
      d.deviceId = w.deviceId ?? '';
      d.nickname = w.nickname ?? '';
      d.latitude = w.latitude ?? 0;
      d.longitude = w.longitude ?? 0;
      d.address = w.address ?? '';
      d.motion = w.motion ?? '未知';
      d.timestamp = w.timestamp ?? 0;
      result.members.push(d);
    }
    for (const a of (parsed.alerts ?? [])) {
      const item = new AlertItem();
      item.id = a.id ?? 0;
      item.type = a.type ?? '';
      item.fromId = a.fromId ?? '';
      item.from = a.from ?? '';
      item.msg = a.msg ?? '';
      item.ts = a.ts ?? 0;
      result.alerts.push(item);
    }
    for (const o of (parsed.offline ?? [])) {
      const item = new OfflineInfo();
      item.deviceId = o.deviceId ?? '';
      item.nickname = o.nickname ?? '';
      item.minutes = o.minutes ?? -1;
      result.offline.push(item);
    }
    hilog.info(TAG, 'CloudSync', 'snapshot: %{public}d 成员 %{public}d 告警 %{public}d 离线',
      result.members.length, result.alerts.length, result.offline.length);
    return result;
  }

  // ---------- SOS ----------

  // 发送紧急求助; 成功返回 true
  static async sendSos(deviceId: string, onError?: (msg: string) => void): Promise<boolean> {
    const body: SosBody = { deviceId: deviceId };
    const resp = await CloudSync.post('/sos', body, onError);
    return resp !== null;
  }

  // ---------- 地理围栏 (v2: 一家庭多围栏) ----------

  private static toFence(w: WireFence): FenceInfo {
    const f: FenceInfo = {
      id: w.id ?? '',
      name: w.name ?? '围栏',
      type: w.type === 'rect' ? 'rect' : 'circle',
      lat: w.lat ?? 0,
      lng: w.lng ?? 0,
      radius: w.radius ?? 0,
      lat2: w.lat2,
      lng2: w.lng2,
      ownerId: w.ownerId ?? ''
    };
    return f;
  }

  // 拉取家庭全部围栏; 失败返回 null (便于调用方区分"空"与"请求失败")
  static async fetchFences(familyCode: string, onError?: (msg: string) => void): Promise<FenceInfo[] | null> {
    if (familyCode.length === 0) {
      return [];
    }
    const resp = await CloudSync.getJson(`/fences?code=${encodeURIComponent(familyCode)}`, onError);
    if (resp === null) {
      return null;
    }
    const parsed = resp as FenceListResponse;
    const list: FenceInfo[] = [];
    for (const w of (parsed.data ?? [])) {
      list.push(CloudSync.toFence(w));
    }
    return list;
  }

  // 新增矩形围栏(对角两点), 成功返回含 id 的围栏
  static async addFenceRect(deviceId: string, lat1: number, lng1: number,
    lat2: number, lng2: number, name: string,
    onError?: (msg: string) => void): Promise<FenceInfo | null> {
    const body: FenceBody = {
      deviceId: deviceId, name: name,
      lat: lat1, lng: lng1, lat2: lat2, lng2: lng2
    };
    const resp = await CloudSync.post('/fence/add', body, onError);
    if (resp === null) {
      return null;
    }
    const w = (resp as FenceAddResponse).data;
    if (!w || !w.id) {
      return null;
    }
    return CloudSync.toFence(w);
  }

  // 新增圆形围栏(圆心+半径), 成功返回含 id 的围栏
  static async addFenceCircle(deviceId: string, lat: number, lng: number, radius: number,
    name: string, onError?: (msg: string) => void): Promise<FenceInfo | null> {
    const body: FenceBody = {
      deviceId: deviceId, name: name, lat: lat, lng: lng, radius: radius
    };
    const resp = await CloudSync.post('/fence/add', body, onError);
    if (resp === null) {
      return null;
    }
    const w = (resp as FenceAddResponse).data;
    if (!w || !w.id) {
      return null;
    }
    return CloudSync.toFence(w);
  }

  // 删除指定围栏
  static async deleteFence(deviceId: string, fenceId: string,
    onError?: (msg: string) => void): Promise<boolean> {
    const body: FenceBody = { deviceId: deviceId, fenceId: fenceId };
    const resp = await CloudSync.post('/fence/del', body, onError);
    return resp !== null;
  }

  // ---------- 隐私模式 ----------

  static async setPrivacy(deviceId: string, enabled: boolean,
    onError?: (msg: string) => void): Promise<boolean> {
    const body: PrivacyBody = { deviceId: deviceId, enabled: enabled };
    const resp = await CloudSync.post('/privacy', body, onError);
    return resp !== null;
  }

  // ---------- 历史与日报 ----------

  // 拉取某设备某天的历史轨迹(时间倒序)
  static async fetchHistory(familyCode: string, deviceId: string, date: string,
    onError?: (msg: string) => void): Promise<HistoryPoint[]> {
    const list: HistoryPoint[] = [];
    const resp = await CloudSync.getJson(
      `/history?code=${encodeURIComponent(familyCode)}&deviceId=${encodeURIComponent(deviceId)}&date=${date}`,
      onError);
    if (resp === null) {
      return list;
    }
    const parsed = resp as HistoryResponse;
    for (const w of (parsed.data ?? [])) {
      const p = new HistoryPoint();
      p.lat = w.lat ?? 0;
      p.lng = w.lng ?? 0;
      p.address = w.address ?? '';
      p.motion = w.motion ?? '';
      p.ts = w.ts ?? 0;
      list.push(p);
    }
    return list;
  }

  // 拉取某设备某天的日报
  static async fetchReport(familyCode: string, deviceId: string, date: string,
    onError?: (msg: string) => void): Promise<ReportData | null> {
    const resp = await CloudSync.getJson(
      `/report?code=${encodeURIComponent(familyCode)}&deviceId=${encodeURIComponent(deviceId)}&date=${date}`,
      onError);
    if (resp === null) {
      return null;
    }
    const parsed = resp as ReportResponse;
    const w = parsed.data;
    if (!w) {
      return null;
    }
    const r = new ReportData();
    r.deviceId = w.deviceId ?? deviceId;
    r.nickname = w.nickname ?? '';
    r.date = w.date ?? date;
    r.points = w.points ?? 0;
    r.distanceM = w.distanceM ?? 0;
    r.walkSec = w.walkSec ?? 0;
    r.runSec = w.runSec ?? 0;
    r.stillSec = w.stillSec ?? 0;
    r.startTs = w.startTs ?? 0;
    r.endTs = w.endTs ?? 0;
    for (const p of (w.places ?? [])) {
      const pc = new PlaceCount();
      pc.address = p.address ?? '';
      pc.count = p.count ?? 0;
      r.places.push(pc);
    }
    return r;
  }

  // ---------- 家庭组管理 ----------

  // 创建家庭组, 返回邀请码; 失败返回 ''
  static async createFamily(deviceId: string, nickname: string,
    onError?: (msg: string) => void): Promise<string> {
    const body: IdentityBody = { deviceId: deviceId, nickname: nickname };
    const resp = await CloudSync.post('/family/create', body, onError);
    if (resp === null) {
      return '';
    }
    const family = resp as FamilyResponse;
    const code = family.data?.code ?? '';
    hilog.info(TAG, 'CloudSync', 'createFamily 成功: %{public}s', code);
    return code;
  }

  // 用邀请码加入家庭组, 返回确认的邀请码; 失败返回 ''
  static async joinFamily(deviceId: string, nickname: string, joinCode: string,
    onError?: (msg: string) => void): Promise<string> {
    const upper = joinCode.trim().toUpperCase();
    const body: IdentityBody = { deviceId: deviceId, nickname: nickname, code: upper };
    const resp = await CloudSync.post('/family/join', body, onError);
    if (resp === null) {
      return '';
    }
    const family = resp as FamilyResponse;
    const code = family.data?.code ?? '';
    hilog.info(TAG, 'CloudSync', 'joinFamily 成功: %{public}s', code);
    return code;
  }

  // 退出家庭组; 成功返回 true
  static async leaveFamily(deviceId: string, onError?: (msg: string) => void): Promise<boolean> {
    const body: LeaveBody = { deviceId: deviceId };
    const resp = await CloudSync.post('/family/leave', body, onError);
    return resp !== null;
  }

  // 查询设备所属家庭码(App 重装后恢复绑定用); 未绑定/失败返回 ''
  static async fetchFamilyCode(deviceId: string): Promise<string> {
    const resp = await CloudSync.getJson(`/family/info?deviceId=${encodeURIComponent(deviceId)}`);
    if (resp === null) {
      return '';
    }
    const parsed = resp as FamilyResponse;
    return parsed.data?.code ?? '';
  }

  // ---------- 状态发布 ----------

  // 发布本机状态到服务器
  static async publish(status: DeviceStatusData, onError?: (msg: string) => void): Promise<void> {
    const req = http.createHttp();
    try {
      const resp = await req.request(`${SERVER_URL}/status`, {
        method: http.RequestMethod.POST,
        header: COMMON_HEADERS,
        extraData: JSON.stringify(status),
        connectTimeout: 8000,
        readTimeout: 8000
      });
      const code = resp.responseCode;
      if (code === 200) {
        hilog.info(TAG, 'CloudSync', 'upsert 成功');
      } else {
        const msg = `云端写入失败: ${errorMsg(code)}`;
        hilog.error(TAG, 'CloudSync', '%{public}s http=%{public}d', msg, code);
        onError?.(msg);
      }
    } catch (err) {
      const e = err as BusinessError;
      const msg = `云端写入失败: ${errorMsg(e.code)}`;
      hilog.error(TAG, 'CloudSync', 'publish 异常 code=%{public}d msg=%{public}s', e.code, e.message);
      onError?.(msg);
    } finally {
      req.destroy();
    }
  }

  // ---------- 家庭频道 ----------

  // 拉取家庭留言(时间升序); 失败返回空数组
  static async fetchMessages(familyCode: string, onError?: (msg: string) => void): Promise<ChannelMessage[]> {
    const result: ChannelMessage[] = [];
    if (familyCode.length === 0) {
      return result;
    }
    const resp = await CloudSync.getJson(`/messages?code=${encodeURIComponent(familyCode)}`, onError);
    if (resp === null) {
      return result;
    }
    const parsed = resp as MessageListResponse;
    for (const w of (parsed.data ?? [])) {
      result.push(toMessage(w));
    }
    return result;
  }

  // 发送家庭留言; 成功返回消息对象, 失败返回 null
  static async sendMessage(familyCode: string, deviceId: string, nickname: string,
    text: string, onError?: (msg: string) => void): Promise<ChannelMessage | null> {
    const body: MessageBody = {
      code: familyCode,
      deviceId: deviceId,
      nickname: nickname,
      text: text
    };
    const resp = await CloudSync.post('/messages', body, onError);
    if (resp === null) {
      return null;
    }
    const parsed = resp as MessageResponse;
    if (parsed.data === undefined) {
      return null;
    }
    return toMessage(parsed.data);
  }

  // ---------- 家庭账本 ----------

  // 拉取家庭账目(时间降序); 失败返回空数组
  static async fetchBills(familyCode: string, onError?: (msg: string) => void): Promise<BillItem[]> {
    const result: BillItem[] = [];
    if (familyCode.length === 0) {
      return result;
    }
    const resp = await CloudSync.getJson(`/bills?code=${encodeURIComponent(familyCode)}`, onError);
    if (resp === null) {
      return result;
    }
    const parsed = resp as BillListResponse;
    for (const w of (parsed.data ?? [])) {
      result.push(toBill(w));
    }
    return result;
  }

  // 记一笔账; 成功返回账目对象, 失败返回 null
  static async addBill(familyCode: string, deviceId: string, nickname: string,
    category: string, amount: number, note: string,
    onError?: (msg: string) => void): Promise<BillItem | null> {
    const body: BillBody = {
      code: familyCode,
      deviceId: deviceId,
      nickname: nickname,
      category: category,
      amount: amount,
      note: note
    };
    const resp = await CloudSync.post('/bills', body, onError);
    if (resp === null) {
      return null;
    }
    const parsed = resp as BillResponse;
    if (parsed.data === undefined) {
      return null;
    }
    return toBill(parsed.data);
  }

  // 删除账目(仅记录人可删); 成功返回 true
  static async deleteBill(deviceId: string, billId: string,
    onError?: (msg: string) => void): Promise<boolean> {
    const body: BillDelBody = { deviceId: deviceId, billId: billId };
    const resp = await CloudSync.post('/bills/del', body, onError);
    return resp !== null;
  }

  // ---------- 作息引擎 ----------

  // 拉取全成员作息模型+今日样本+偏离
  static async fetchRoutine(familyCode: string, onError?: (msg: string) => void): Promise<RoutineMember[]> {
    const result: RoutineMember[] = [];
    if (familyCode.length === 0) {
      return result;
    }
    const resp = await CloudSync.getJson(`/routine?code=${encodeURIComponent(familyCode)}`, onError);
    if (resp === null) {
      return result;
    }
    const parsed = resp as RoutineResponse;
    for (const w of (parsed.data ?? [])) {
      const m = new RoutineMember();
      m.deviceId = w.deviceId ?? '';
      m.nickname = w.nickname ?? '';
      if (w.model) {
        m.model = toModel(w.model);
      }
      if (w.today) {
        m.today = toToday(w.today);
      }
      m.deviations = w.deviations ?? [];
      result.push(m);
    }
    return result;
  }

  // ---------- 协同: 服药/知识库/任务 ----------

  static async fetchMeds(familyCode: string): Promise<MedItem[]> {
    const result: MedItem[] = [];
    const resp = await CloudSync.getJson(`/meds?code=${encodeURIComponent(familyCode)}`);
    if (resp === null) {
      return result;
    }
    const parsed = resp as MedListResponse;
    for (const w of (parsed.data ?? [])) {
      const m = new MedItem();
      m.id = w.id ?? '';
      m.deviceId = w.deviceId ?? '';
      m.nickname = w.nickname ?? '';
      m.name = w.name ?? '';
      m.times = w.times ?? [];
      result.push(m);
    }
    return result;
  }

  static async addMed(familyCode: string, deviceId: string, nickname: string,
    name: string, times: string[], onError?: (msg: string) => void): Promise<boolean> {
    const body: SimpleItemBody = { code: familyCode, deviceId: deviceId, nickname: nickname, name: name, times: times };
    const resp = await CloudSync.post('/meds/add', body, onError);
    return resp !== null;
  }

  static async delMed(id: string, onError?: (msg: string) => void): Promise<boolean> {
    const body: SimpleItemBody = { code: '', deviceId: '', nickname: '', id: id };
    const resp = await CloudSync.post('/meds/del', body, onError);
    return resp !== null;
  }

  static async fetchKB(familyCode: string): Promise<KBItem[]> {
    const result: KBItem[] = [];
    const resp = await CloudSync.getJson(`/kb?code=${encodeURIComponent(familyCode)}`);
    if (resp === null) {
      return result;
    }
    const parsed = resp as KBListResponse;
    for (const w of (parsed.data ?? [])) {
      const k = new KBItem();
      k.id = w.id ?? '';
      k.deviceId = w.deviceId ?? '';
      k.nickname = w.nickname ?? '';
      k.title = w.title ?? '';
      k.content = w.content ?? '';
      k.ts = w.ts ?? 0;
      result.push(k);
    }
    return result;
  }

  static async addKB(familyCode: string, deviceId: string, nickname: string,
    title: string, content: string, onError?: (msg: string) => void): Promise<boolean> {
    const body: SimpleItemBody = { code: familyCode, deviceId: deviceId, nickname: nickname, title: title, content: content };
    const resp = await CloudSync.post('/kb/add', body, onError);
    return resp !== null;
  }

  static async delKB(id: string, onError?: (msg: string) => void): Promise<boolean> {
    const body: SimpleItemBody = { code: '', deviceId: '', nickname: '', id: id };
    const resp = await CloudSync.post('/kb/del', body, onError);
    return resp !== null;
  }

  static async fetchTasks(familyCode: string): Promise<TaskItem[]> {
    const result: TaskItem[] = [];
    const resp = await CloudSync.getJson(`/tasks?code=${encodeURIComponent(familyCode)}`);
    if (resp === null) {
      return result;
    }
    const parsed = resp as TaskListResponse;
    for (const w of (parsed.data ?? [])) {
      const t = new TaskItem();
      t.id = w.id ?? '';
      t.title = w.title ?? '';
      t.assignee = w.assignee ?? '';
      t.due = w.due ?? '';
      t.done = w.done ?? false;
      t.createdBy = w.createdBy ?? '';
      t.ts = w.ts ?? 0;
      result.push(t);
    }
    return result;
  }

  static async addTask(familyCode: string, deviceId: string, nickname: string,
    title: string, assignee: string, due: string, onError?: (msg: string) => void): Promise<boolean> {
    const body: SimpleItemBody = {
      code: familyCode, deviceId: deviceId, nickname: nickname,
      title: title, assignee: assignee, due: due
    };
    const resp = await CloudSync.post('/tasks/add', body, onError);
    return resp !== null;
  }

  static async doneTask(id: string, onError?: (msg: string) => void): Promise<boolean> {
    const body: SimpleItemBody = { code: '', deviceId: '', nickname: '', id: id };
    const resp = await CloudSync.post('/tasks/done', body, onError);
    return resp !== null;
  }

  static async delTask(id: string, onError?: (msg: string) => void): Promise<boolean> {
    const body: SimpleItemBody = { code: '', deviceId: '', nickname: '', id: id };
    const resp = await CloudSync.post('/tasks/del', body, onError);
    return resp !== null;
  }

  // ---------- v15: 物品/饮水/IoT/计划 ----------

  static async fetchItems(familyCode: string): Promise<ItemInfo[]> {
    const result: ItemInfo[] = [];
    const resp = await CloudSync.getJson(`/items?code=${encodeURIComponent(familyCode)}`);
    if (resp === null) {
      return result;
    }
    const parsed = resp as ItemListResponse;
    for (const w of (parsed.data ?? [])) {
      const it = new ItemInfo();
      it.id = w.id ?? '';
      it.name = w.name ?? '';
      it.expireDate = w.expireDate ?? '';
      it.barcode = w.barcode ?? '';
      it.deviceId = w.deviceId ?? '';
      it.nickname = w.nickname ?? '';
      result.push(it);
    }
    return result;
  }

  static async addItem(familyCode: string, deviceId: string, nickname: string,
    name: string, expireDate: string, barcode: string, onError?: (msg: string) => void): Promise<boolean> {
    const body: SimpleItemBody = { code: familyCode, deviceId: deviceId, nickname: nickname, name: name, due: expireDate };
    const extra = barcode.length > 0 ? `,"barcode":${JSON.stringify(barcode)}` : '';
    const req = http.createHttp();
    const data = JSON.stringify(body).slice(0, -1) + extra + '}';
    const resp = await req.request(`${SERVER_URL}/items/add`, {
      method: http.RequestMethod.POST,
      header: COMMON_HEADERS,
      extraData: data,
      connectTimeout: 8000,
      readTimeout: 8000
    }).catch(() => null);
    req.destroy();
    if (resp === null) {
      onError?.('网络异常');
      return false;
    }
    if (resp.responseCode !== 200) {
      onError?.('服务器错误 ' + resp.responseCode);
      return false;
    }
    return true;
  }

  static async delItem(id: string, onError?: (msg: string) => void): Promise<boolean> {
    const body: SimpleItemBody = { code: '', deviceId: '', nickname: '', id: id };
    const resp = await CloudSync.post('/items/del', body, onError);
    return resp !== null;
  }

  static async setWaterReminder(familyCode: string, deviceId: string, nickname: string,
    enabled: boolean, onError?: (msg: string) => void): Promise<boolean> {
    const body: SimpleItemBody = { code: familyCode, deviceId: deviceId, nickname: nickname };
    const extra = `,"enabled":${enabled},"intervalMin":60}`;
    const req = http.createHttp();
    try {
      const resp = await req.request(`http://122.152.250.205:8080/water/set`, {
        method: http.RequestMethod.POST,
        header: COMMON_HEADERS,
        extraData: JSON.stringify(body).slice(0, -1) + extra,
        connectTimeout: 8000,
        readTimeout: 8000
      });
      return resp.responseCode === 200;
    } catch (err) {
      return false;
    } finally {
      req.destroy();
    }
  }

  static async fetchIot(familyCode: string): Promise<IotDevice[]> {
    const result: IotDevice[] = [];
    const resp = await CloudSync.getJson(`/iot?code=${encodeURIComponent(familyCode)}`);
    if (resp === null) {
      return result;
    }
    const parsed = resp as IotResponse;
    for (const w of (parsed.data?.devices ?? [])) {
      const d = new IotDevice();
      d.id = w.id ?? '';
      d.name = w.name ?? '';
      d.type = w.type ?? '';
      d.on = w.on ?? false;
      result.push(d);
    }
    return result;
  }

  static async toggleIot(familyCode: string, iotId: string, on: boolean,
    onError?: (msg: string) => void): Promise<boolean> {
    const body: SimpleItemBody = { code: familyCode, deviceId: '', nickname: '', id: iotId };
    const req = http.createHttp();
    try {
      const resp = await req.request(`http://122.152.250.205:8080/iot/toggle`, {
        method: http.RequestMethod.POST,
        header: COMMON_HEADERS,
        extraData: JSON.stringify(body).slice(0, -1) + `,"on":${on}}`,
        connectTimeout: 8000,
        readTimeout: 8000
      });
      return resp.responseCode === 200;
    } catch (err) {
      onError?.('网络异常');
      return false;
    } finally {
      req.destroy();
    }
  }

  static async setIotRule(familyCode: string, kind: string, iotId: string,
    onError?: (msg: string) => void): Promise<boolean> {
    const body: SimpleItemBody = { code: familyCode, deviceId: '', nickname: '', id: iotId };
    const req = http.createHttp();
    try {
      const resp = await req.request(`http://122.152.250.205:8080/iot/rule`, {
        method: http.RequestMethod.POST,
        header: COMMON_HEADERS,
        extraData: JSON.stringify(body).slice(0, -1) + `,"kind":"${kind}"}`,
        connectTimeout: 8000,
        readTimeout: 8000
      });
      return resp.responseCode === 200;
    } catch (err) {
      onError?.('网络异常');
      return false;
    } finally {
      req.destroy();
    }
  }

  static async fetchPlan(familyCode: string): Promise<DayPlan[]> {
    const result: DayPlan[] = [];
    const resp = await CloudSync.getJson(`/plan?code=${encodeURIComponent(familyCode)}`);
    if (resp === null) {
      return result;
    }
    const parsed = resp as PlanListResponse;
    for (const w of (parsed.data ?? [])) {
      const d = new DayPlan();
      d.date = w.date ?? '';
      d.text = w.text ?? '';
      d.ts = w.ts ?? 0;
      result.push(d);
    }
    return result;
  }

  static triggerPlan(familyCode: string): void {
    const req = http.createHttp();
    req.request(`http://122.152.250.205:8080/plan/now`, {
      method: http.RequestMethod.POST,
      header: COMMON_HEADERS,
      extraData: JSON.stringify({ code: familyCode }),
      connectTimeout: 8000,
      readTimeout: 8000
    }).then(() => {
      req.destroy();
    }).catch(() => {
      req.destroy();
    });
  }

  // 电量上报 (fire-and-forget)
  static reportBattery(code: string, deviceId: string, nickname: string,
    level: number, charging: boolean): void {
    const body: SimpleItemBody = { code: code, deviceId: deviceId, nickname: nickname };
    const req = http.createHttp();
    const extra = JSON.stringify(body).slice(0, -1) + `,"level":${level},"charging":${charging}}`;
    req.request(`${SERVER_URL}/battery`, {
      method: http.RequestMethod.POST,
      header: COMMON_HEADERS,
      extraData: extra,
      connectTimeout: 8000,
      readTimeout: 8000
    }).then(() => {
      req.destroy();
    }).catch(() => {
      req.destroy();
    });
  }

  // ---------- 智能快递 ----------

  static async fetchParcels(familyCode: string): Promise<ParcelItem[]> {
    const result: ParcelItem[] = [];
    const resp = await CloudSync.getJson(`/parcels?code=${encodeURIComponent(familyCode)}`);
    if (resp === null) {
      return result;
    }
    const parsed = resp as ParcelListResponse;
    for (const w of (parsed.data ?? [])) {
      const p = new ParcelItem();
      p.id = w.id ?? '';
      p.pickupCode = w.pickupCode ?? '';
      p.trackingNo = w.trackingNo ?? '';
      p.company = w.company ?? '';
      p.station = w.station ?? '';
      p.status = w.status ?? '';
      p.source = w.source ?? '';
      p.nickname = w.nickname ?? '';
      p.ts = w.ts ?? 0;
      p.pickedAt = w.pickedAt ?? 0;
      p.lastTrack = w.lastTrack ?? '';
      p.lastTrackTime = w.lastTrackTime ?? '';
      result.push(p);
    }
    return result;
  }

  // 解析快递文本 (服务器正则)
  static async parseParcel(text: string): Promise<ParcelItem | null> {
    const body: ParcelBody = { code: '', deviceId: '', nickname: '', text: text };
    const resp = await CloudSync.post('/parcels/parse', body);
    if (resp === null) {
      return null;
    }
    const parsed = resp as ParcelParseResponse;
    const w = parsed.data;
    if (!w) {
      return null;
    }
    const p = new ParcelItem();
    p.pickupCode = w.pickupCode ?? '';
    p.trackingNo = w.trackingNo ?? '';
    p.company = w.company ?? '';
    p.station = w.station ?? '';
    return p;
  }

  // 解析药盒文本 (药品名+剂量)
  static async parseMed(text: string): Promise<MedItem | null> {
    const body: SimpleItemBody = { code: '', deviceId: '', nickname: '', content: text };
    const resp = await CloudSync.post('/meds/parse', body);
    if (resp === null) {
      return null;
    }
    const parsed = resp as MedParseResponse;
    const w = parsed.data;
    if (!w) {
      return null;
    }
    const m = new MedItem();
    m.name = w.name ?? '';
    return m;
  }

  static async addParcel(familyCode: string, deviceId: string, nickname: string,
    pickupCode: string, trackingNo: string, company: string, station: string, source: string,
    onError?: (msg: string) => void): Promise<boolean> {
    const body: ParcelBody = {
      code: familyCode, deviceId: deviceId, nickname: nickname,
      pickupCode: pickupCode, trackingNo: trackingNo, company: company, station: station, source: source
    };
    const resp = await CloudSync.post('/parcels/add', body, onError);
    return resp !== null;
  }

  static async pickParcel(id: string, onError?: (msg: string) => void): Promise<boolean> {
    const body: ParcelBody = { code: '', deviceId: '', nickname: '', id: id };
    const resp = await CloudSync.post('/parcels/pick', body, onError);
    return resp !== null;
  }

  static async queryParcel(familyCode: string, id: string,
    onError?: (msg: string) => void): Promise<boolean> {
    const body: ParcelBody = { code: familyCode, deviceId: '', nickname: '', id: id };
    const resp = await CloudSync.post('/parcels/query', body, onError);
    return resp !== null;
  }

  static async delParcel(id: string, onError?: (msg: string) => void): Promise<boolean> {
    const body: ParcelBody = { code: '', deviceId: '', nickname: '', id: id };
    const resp = await CloudSync.post('/parcels/del', body, onError);
    return resp !== null;
  }

  // 解析物品小票/标签文本 (名称+到期日)
  static async parseItem(text: string): Promise<ItemInfo | null> {
    const body: SimpleItemBody = { code: '', deviceId: '', nickname: '', content: text };
    const resp = await CloudSync.post('/items/parse', body);
    if (resp === null) {
      return null;
    }
    const parsed = resp as ItemParseResponse;
    const w = parsed.data;
    if (!w) {
      return null;
    }
    const it = new ItemInfo();
    it.name = w.name ?? '';
    it.expireDate = w.expireDate ?? '';
    return it;
  }

  // 拉取成员今日活动解读(停留段检测); 无缓存时服务器即时生成
  static async fetchStory(familyCode: string, deviceId: string): Promise<StoryInfo | null> {
    const resp = await CloudSync.getJson(`/story?code=${encodeURIComponent(familyCode)}&deviceId=${encodeURIComponent(deviceId)}`);
    if (resp === null) {
      return null;
    }
    const parsed = resp as StoryResponse;
    const w = parsed.data;
    if (!w) {
      return null;
    }
    const r = new StoryInfo();
    r.date = w.date ?? '';
    r.text = w.text ?? '';
    r.source = w.source ?? '';
    r.ts = w.ts ?? 0;
    r.stays = [];
    for (const st of (w.stays ?? [])) {
      const seg = new StaySeg();
      seg.place = st.place ?? '';
      seg.enter = st.enter ?? '';
      seg.leave = st.leave ?? '';
      seg.min = st.min ?? 0;
      seg.act = st.act ?? '';
      r.stays.push(seg);
    }
    return r;
  }

  // ---------- 室内情境 ----------

  private static parseContext(w: WireContextMember): ContextInfo {
    const c = new ContextInfo();
    c.deviceId = w.deviceId ?? '';
    c.nickname = w.nickname ?? '';
    c.currentMode = w.current ? (w.current.mode ?? '') : '';
    c.currentName = w.current ? (w.current.name ?? '') : '';
    c.currentStart = w.current ? (w.current.startTs ?? 0) : 0;
    c.minStudy = w.todayMin?.study ?? 0;
    c.minSleep = w.todayMin?.sleep ?? 0;
    c.minEntertain = w.todayMin?.entertain ?? 0;
    c.minRest = w.todayMin?.rest ?? 0;
    c.minExercise = w.todayMin?.exercise ?? 0;
    c.minChores = w.todayMin?.chores ?? 0;
    c.minSleepEstimate = w.todayMin?.sleepEstimate ?? 0;
    c.hideStudy = w.privacy?.study ?? false;
    c.hideSleep = w.privacy?.sleep ?? false;
    c.hideEntertain = w.privacy?.entertain ?? false;
    c.hideRest = w.privacy?.rest ?? false;
    c.hideExercise = w.privacy?.exercise ?? false;
    c.hideChores = w.privacy?.chores ?? false;
    c.hideSleepEstimate = w.privacy?.sleepEstimate ?? false;
    c.isSelf = w.isSelf ?? false;
    return c;
  }

  // 全家情境视图 (viewer 视角)
  static async fetchContext(familyCode: string, viewer: string,
    onError?: (msg: string) => void): Promise<ContextInfo[]> {
    const result: ContextInfo[] = [];
    if (familyCode.length === 0 || viewer.length === 0) {
      return result;
    }
    const resp = await CloudSync.getJson(
      `/context?code=${encodeURIComponent(familyCode)}&viewer=${encodeURIComponent(viewer)}`, onError);
    if (resp === null) {
      return result;
    }
    const parsed = resp as ContextListResponse;
    for (const w of (parsed.data ?? [])) {
      result.push(CloudSync.parseContext(w));
    }
    return result;
  }

  // 开启情境
  static async setContext(familyCode: string, deviceId: string, nickname: string,
    mode: string, onError?: (msg: string) => void): Promise<boolean> {
    const body: ContextSetBody = { code: familyCode, deviceId: deviceId, nickname: nickname, mode: mode };
    const resp = await CloudSync.post('/context/set', body, onError);
    return resp !== null;
  }

  // 结束当前情境
  static async clearContext(familyCode: string, deviceId: string, nickname: string,
    onError?: (msg: string) => void): Promise<boolean> {
    const body: ContextSetBody = { code: familyCode, deviceId: deviceId, nickname: nickname };
    const resp = await CloudSync.post('/context/clear', body, onError);
    return resp !== null;
  }

  // 维度隐私开关
  static async setContextPrivacy(familyCode: string, deviceId: string, nickname: string,
    mode: string, hidden: boolean, onError?: (msg: string) => void): Promise<boolean> {
    const body: ContextSetBody = {
      code: familyCode, deviceId: deviceId, nickname: nickname, mode: mode, hidden: hidden
    };
    const resp = await CloudSync.post('/context/privacy', body, onError);
    return resp !== null;
  }

  // 拉取成员近4周趋势
  static async fetchTrends(familyCode: string, onError?: (msg: string) => void): Promise<TrendsMember[]> {
    const result: TrendsMember[] = [];
    if (familyCode.length === 0) {
      return result;
    }
    const resp = await CloudSync.getJson(`/trends?code=${encodeURIComponent(familyCode)}`, onError);
    if (resp === null) {
      return result;
    }
    const parsed = resp as TrendsResponse;
    for (const w of (parsed.data ?? [])) {
      const t = new TrendsMember();
      t.deviceId = w.deviceId ?? '';
      t.nickname = w.nickname ?? '';
      t.weeks = [];
      for (const wk of (w.weeks ?? [])) {
        const tw = new TrendWeek();
        tw.label = wk.label ?? '';
        tw.days = wk.days ?? 0;
        tw.distAvg = wk.distAvg ?? 0;
        tw.activeMinAvg = wk.activeMinAvg ?? 0;
        t.weeks.push(tw);
      }
      result.push(t);
    }
    return result;
  }

  // 拉取家庭安全看板
  static async fetchSafety(familyCode: string, onError?: (msg: string) => void): Promise<SafetyMember[]> {
    const result: SafetyMember[] = [];
    if (familyCode.length === 0) {
      return result;
    }
    const resp = await CloudSync.getJson(`/safety?code=${encodeURIComponent(familyCode)}`, onError);
    if (resp === null) {
      return result;
    }
    const parsed = resp as SafetyResponse;
    for (const w of (parsed.data ?? [])) {
      const m = new SafetyMember();
      m.deviceId = w.deviceId ?? '';
      m.nickname = w.nickname ?? '';
      m.status = w.status ?? 'offline';
      m.signals = w.signals ?? [];
      m.etaMin = w.etaMin === null || w.etaMin === undefined ? -1 : w.etaMin;
      m.lastSeen = w.lastSeen ?? 0;
      m.address = w.address ?? '';
      result.push(m);
    }
    return result;
  }

  // 拉取 AI 日程分析存档(新->旧)
  static async fetchAiAnalysis(familyCode: string, onError?: (msg: string) => void): Promise<AiAnalysisItem[]> {
    const result: AiAnalysisItem[] = [];
    if (familyCode.length === 0) {
      return result;
    }
    const resp = await CloudSync.getJson(`/aianalysis?code=${encodeURIComponent(familyCode)}`, onError);
    if (resp === null) {
      return result;
    }
    const parsed = resp as AnalysisListResponse;
    for (const w of (parsed.data ?? [])) {
      const a = new AiAnalysisItem();
      a.date = w.date ?? '';
      a.text = w.text ?? '';
      a.ts = w.ts ?? 0;
      result.push(a);
    }
    return result;
  }
}

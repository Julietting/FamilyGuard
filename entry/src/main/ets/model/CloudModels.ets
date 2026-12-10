// 云同步数据模型
// 与服务端 server.js v3 的字段一一对应

export class DeviceStatusData {
  public deviceId: string = '';   // 设备唯一标识
  public nickname: string = '';   // 昵称
  public latitude: number = 0;    // 纬度
  public longitude: number = 0;   // 经度
  public address: string = '';    // 地址
  public motion: string = '';     // 运动状态 ('静止'|'步行'|'跑步'|'未知'|'隐私模式')
  public timestamp: number = 0;   // 毫秒时间戳
  public steps: number = 0;       // 今日步数(硬件计步器, 0 表示不可用)
}

// 告警条目 (服务端告警队列: sos/围栏/运动异常等)
export class AlertItem {
  public id: number = 0;         // 全局递增 id, 客户端据此去重
  public type: string = '';      // sos | fence_in | fence_out | still_long | night_run
  public fromId: string = '';    // 触发者设备 id (客户端过滤自己的)
  public from: string = '';      // 触发者昵称
  public msg: string = '';       // 告警文案
  public ts: number = 0;         // 毫秒时间戳
}

// 离线设备信息 (minutes=-1 表示从未上报)
export class OfflineInfo {
  public deviceId: string = '';
  public nickname: string = '';
  public minutes: number = 0;
}

// 一次家庭快照拉取的结果
export class FamilySnapshot {
  public members: DeviceStatusData[] = [];
  public alerts: AlertItem[] = [];
  public offline: OfflineInfo[] = [];
}

// 历史轨迹点
export class HistoryPoint {
  public lat: number = 0;
  public lng: number = 0;
  public address: string = '';
  public motion: string = '';
  public ts: number = 0;
}

// 常去地点
export class PlaceCount {
  public address: string = '';
  public count: number = 0;
}

// 每日日报
export class ReportData {
  public deviceId: string = '';
  public nickname: string = '';
  public date: string = '';
  public points: number = 0;        // 轨迹点数
  public distanceM: number = 0;     // 当日移动距离(米)
  public walkSec: number = 0;       // 步行时长(秒)
  public runSec: number = 0;        // 跑步时长(秒)
  public stillSec: number = 0;      // 静止时长(秒)
  public places: PlaceCount[] = []; // 常去地点 Top5
  public startTs: number = 0;
  public endTs: number = 0;
}

// 家庭频道留言
export class ChannelMessage {
  public id: string = '';
  public deviceId: string = '';
  public nickname: string = '';
  public text: string = '';
  public ts: number = 0;
}

// 家庭账本账目
export class BillItem {
  public id: string = '';
  public deviceId: string = '';
  public nickname: string = '';
  public category: string = '';   // 餐饮/交通/日用/娱乐/其他
  public amount: number = 0;      // 元
  public note: string = '';
  public ts: number = 0;
}

// 作息模型 (服务器统计学习)
export class RoutineModel {
  public ready: boolean = false;
  public days: number = 0;
  public distMean: number = 0;
  public distLow: number = 0;
  public home: string = '';
  public topPlaces: string[] = [];
  public activeHours: number[] = [];
}

// 今日日样本
export class TodaySample {
  public date: string = '';
  public dist: number = 0;
  public activeMin: number = 0;
  public firstActive: number = -1;
  public lastActive: number = -1;
  public points: number = 0;
  public places: string[] = [];
}

// 成员作息 + 偏离
export class RoutineMember {
  public deviceId: string = '';
  public nickname: string = '';
  public model: RoutineModel = new RoutineModel();
  public today: TodaySample | null = null;
  public deviations: string[] = [];
}

// AI 日程分析
export class AiAnalysisItem {
  public date: string = '';
  public text: string = '';
  public ts: number = 0;
}

// 每日活动解读 (停留段检测结果)
export class StoryInfo {
  public date: string = '';
  public text: string = '';
  public source: string = '';   // quick=规则检测 | llm=AI 润色
  public ts: number = 0;
  public stays: StaySeg[] = [];
}

// 室内情境 (主动确认 + 被动推测, 家人视角按隐私过滤)
export class ContextInfo {
  public deviceId: string = '';
  public nickname: string = '';
  public currentMode: string = '';    // 空=未在情境中; hidden=对家人隐藏
  public currentName: string = '';
  public currentStart: number = 0;
  public minStudy: number = 0;
  public minSleep: number = 0;
  public minEntertain: number = 0;
  public minRest: number = 0;
  public minExercise: number = 0;
  public minChores: number = 0;
  public minSleepEstimate: number = 0; // 推测睡眠分钟(夜间静止), -1=已隐藏
  public hideStudy: boolean = false;
  public hideSleep: boolean = false;
  public hideEntertain: boolean = false;
  public hideRest: boolean = false;
  public hideExercise: boolean = false;
  public hideChores: boolean = false;
  public hideSleepEstimate: boolean = false;
  public isSelf: boolean = false;
}

// 成员趋势
export class TrendsMember {
  public deviceId: string = '';
  public nickname: string = '';
  public weeks: TrendWeek[] = [];
}

// 周趋势
export class TrendWeek {
  public label: string = '';
  public days: number = 0;
  public distAvg: number = 0;
  public activeMinAvg: number = 0;
}

// 安全看板成员
export class SafetyMember {
  public deviceId: string = '';
  public nickname: string = '';
  public status: string = '';      // normal | warn | offline
  public signals: string[] = [];
  public etaMin: number = -1;      // -1=无法预估, 0=已在家附近
  public lastSeen: number = 0;
  public address: string = '';
}

// 服药提醒
export class MedItem {
  public id: string = '';
  public deviceId: string = '';
  public nickname: string = '';
  public name: string = '';
  public times: string[] = [];
}

// 家庭知识库条目
export class KBItem {
  public id: string = '';
  public deviceId: string = '';
  public nickname: string = '';
  public title: string = '';
  public content: string = '';
  public ts: number = 0;
}

// 家庭任务
export class TaskItem {
  public id: string = '';
  public title: string = '';
  public assignee: string = '';
  public due: string = '';
  public done: boolean = false;
  public createdBy: string = '';
  public ts: number = 0;
}

// 家庭物品 (保质期)
export class ItemInfo {
  public id: string = '';
  public name: string = '';
  public expireDate: string = '';
  public barcode: string = '';
  public deviceId: string = '';
  public nickname: string = '';
}

// 模拟智能设备
export class IotDevice {
  public id: string = '';
  public name: string = '';
  public type: string = '';
  public on: boolean = false;
}

// AI 每日计划
export class DayPlan {
  public date: string = '';
  public text: string = '';
  public ts: number = 0;
}

// 停留段时间轴段
export class StaySeg {
  public place: string = '';
  public enter: string = '';
  public leave: string = '';
  public min: number = 0;
  public act: string = '';
}

// 快递
export class ParcelItem {
  public id: string = '';
  public pickupCode: string = '';
  public trackingNo: string = '';
  public company: string = '';
  public station: string = '';
  public status: string = '';
  public source: string = '';
  public nickname: string = '';
  public ts: number = 0;
  public pickedAt: number = 0;
  public lastTrack: string = '';
  public lastTrackTime: string = '';
}

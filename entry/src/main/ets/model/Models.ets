// 数据模型定义

export type MotionState = '静止' | '步行' | '跑步' | '未知';

export interface DeviceStatus {
  deviceId: string;
  nickname: string;
  latitude: number;
  longitude: number;
  address: string;
  motion: MotionState;
  timestamp: number;
}

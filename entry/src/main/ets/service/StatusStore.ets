// 本地状态存储: 用 Preferences 保存"我的"最新状态 + 设备身份 + 家庭绑定信息
// deviceId 首次启动自动生成并持久化, 是设备在服务端的唯一标识

import { preferences } from '@kit.ArkData';
import { common } from '@kit.AbilityKit';
import { DeviceStatus } from '../model/Models';

const PREF_NAME = 'family_guard_store';
const KEY_SELF_STATUS = 'self_status';
const KEY_DEVICE_ID = 'device_id';
const KEY_NICKNAME = 'nickname';
const KEY_FAMILY_CODE = 'family_code';
const KEY_FENCE = 'fence_info';
const KEY_PRIVACY = 'privacy_flag';
const KEY_MONITORING = 'monitoring';
const KEY_LAST_ALERT_ID = 'last_alert_id';

// 围栏信息(服务器为权威, 本地仅缓存用于离线展示), 判定逻辑在服务器
// 圆形围栏: type='circle', radius>0, 圆心 (lat,lng); 矩形围栏: type='rect', radius=0, 对角两点 (lat,lng)-(lat2,lng2)
export interface FenceInfo {
  id: string;      // 服务器生成的围栏唯一 id
  name: string;
  type: string;    // 'circle' | 'rect'
  lat: number;
  lng: number;
  radius: number;  // 圆形: 半径(米); 矩形: 0
  lat2?: number;
  lng2?: number;
  ownerId: string; // 创建者 deviceId
}

export class StatusStore {
  private pref: preferences.Preferences | null = null;

  async init(context: common.Context): Promise<void> {
    this.pref = await preferences.getPreferences(context, PREF_NAME);
  }

  // ---------- 设备身份 ----------

  // deviceId: 首次调用生成并持久化, 之后不变
  async getDeviceId(): Promise<string> {
    if (!this.pref) {
      return 'unknown-device';
    }
    try {
      const stored = await this.pref.get(KEY_DEVICE_ID, '');
      if (typeof stored === 'string' && stored.length > 0) {
        return stored;
      }
      // 生成: 随机段 + 时间段, 双重去重
      const id = 'fg-' + Math.random().toString(36).slice(2, 10) + '-' + Date.now().toString(36);
      await this.pref.put(KEY_DEVICE_ID, id);
      await this.pref.flush();
      return id;
    } catch (err) {
      return 'unknown-device';
    }
  }

  async getNickname(): Promise<string> {
    if (!this.pref) {
      return '我';
    }
    try {
      const stored = await this.pref.get(KEY_NICKNAME, '');
      return typeof stored === 'string' && stored.length > 0 ? stored : '我';
    } catch (err) {
      return '我';
    }
  }

  async setNickname(name: string): Promise<void> {
    if (!this.pref) {
      return;
    }
    try {
      await this.pref.put(KEY_NICKNAME, name);
      await this.pref.flush();
    } catch (err) {
      // 存储失败不影响运行
    }
  }

  // ---------- 家庭绑定 ----------

  // 返回 '' 表示未绑定
  async getFamilyCode(): Promise<string> {
    if (!this.pref) {
      return '';
    }
    try {
      const stored = await this.pref.get(KEY_FAMILY_CODE, '');
      return typeof stored === 'string' ? stored : '';
    } catch (err) {
      return '';
    }
  }

  async setFamilyCode(code: string): Promise<void> {
    if (!this.pref) {
      return;
    }
    try {
      await this.pref.put(KEY_FAMILY_CODE, code);
      await this.pref.flush();
    } catch (err) {
      // 存储失败不影响运行
    }
  }

  async clearFamilyCode(): Promise<void> {
    await this.setFamilyCode('');
  }

  // ---------- 围栏(多围栏缓存) / 隐私 / 告警游标 ----------

  async getFences(): Promise<FenceInfo[]> {
    if (!this.pref) {
      return [];
    }
    try {
      const raw = await this.pref.get(KEY_FENCE, '');
      if (typeof raw === 'string' && raw.length > 0) {
        const parsed = JSON.parse(raw) as FenceInfo[];
        return Array.isArray(parsed) ? parsed : [];
      }
      return [];
    } catch (err) {
      return [];
    }
  }

  async setFences(list: FenceInfo[]): Promise<void> {
    if (!this.pref) {
      return;
    }
    try {
      await this.pref.put(KEY_FENCE, JSON.stringify(list));
      await this.pref.flush();
    } catch (err) {
      // 存储失败不影响运行
    }
  }

  async getPrivacy(): Promise<boolean> {
    if (!this.pref) {
      return false;
    }
    try {
      const v = await this.pref.get(KEY_PRIVACY, false);
      return v === true;
    } catch (err) {
      return false;
    }
  }

  async setPrivacy(on: boolean): Promise<void> {
    if (!this.pref) {
      return;
    }
    try {
      await this.pref.put(KEY_PRIVACY, on);
      await this.pref.flush();
    } catch (err) {
      // 存储失败不影响运行
    }
  }

  // 已处理到的最大告警 id, 用于去重
  async getMonitoring(): Promise<boolean> {
    if (!this.pref) {
      return false;
    }
    try {
      const stored = await this.pref.get(KEY_MONITORING, '');
      return stored === 'true';
    } catch (err) {
      return false;
    }
  }

  async setMonitoring(on: boolean): Promise<void> {
    if (!this.pref) {
      return;
    }
    try {
      await this.pref.put(KEY_MONITORING, on ? 'true' : 'false');
      await this.pref.flush();
    } catch (err) {
    }
  }

  async getLastAlertId(): Promise<number> {
    if (!this.pref) {
      return 0;
    }
    try {
      const v = await this.pref.get(KEY_LAST_ALERT_ID, 0);
      return typeof v === 'number' ? v : 0;
    } catch (err) {
      return 0;
    }
  }

  async setLastAlertId(id: number): Promise<void> {
    if (!this.pref) {
      return;
    }
    try {
      await this.pref.put(KEY_LAST_ALERT_ID, id);
      await this.pref.flush();
    } catch (err) {
      // 存储失败不影响运行
    }
  }

  // ---------- 我的状态缓存 ----------

  async save(status: DeviceStatus): Promise<void> {
    if (!this.pref) {
      return;
    }
    try {
      await this.pref.put(KEY_SELF_STATUS, JSON.stringify(status));
      await this.pref.flush();
    } catch (err) {
      // 存储失败不影响运行
    }
  }

  async load(): Promise<DeviceStatus | null> {
    if (!this.pref) {
      return null;
    }
    try {
      const raw = await this.pref.get(KEY_SELF_STATUS, '');
      if (typeof raw === 'string' && raw.length > 0) {
        return JSON.parse(raw) as DeviceStatus;
      }
      return null;
    } catch (err) {
      return null;
    }
  }
}

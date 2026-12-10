// 运动状态检测: 走 / 跑 / 静止
// 原理: 加速度传感器, 3 秒滑动窗口内加速度模值(相对重力)的标准差
//   - 标准差 < 0.35 m/s²   -> 静止
//   - 0.35 ~ 2.4 m/s²      -> 步行 (1-2Hz 周期性摆动)
//   - > 2.4 m/s²           -> 跑步 (2-5Hz, 峰值幅度 > 2g)
// 阈值可根据真机实测微调

import { sensor } from '@kit.SensorServiceKit';
import { MotionState } from '../model/Models';

const WINDOW_SIZE = 30;      // 100ms 采样间隔 x 30 = 3 秒窗口
const MIN_SAMPLES = 15;      // 至少 1.5 秒数据才判定
const STILL_THRESHOLD = 0.35;
const RUN_THRESHOLD = 2.4;

export class MotionDetector {
  private window: number[] = [];
  private currentState: MotionState = '未知';
  private listener: ((data: sensor.AccelerometerResponse) => void) | null = null;

  start(onState: (state: MotionState) => void, onError?: (msg: string) => void): void {
    this.window = [];
    this.currentState = '未知';
    this.listener = (data: sensor.AccelerometerResponse) => {
      const mag = Math.sqrt(data.x * data.x + data.y * data.y + data.z * data.z);
      this.window.push(mag);
      if (this.window.length > WINDOW_SIZE) {
        this.window.shift();
      }
      if (this.window.length >= MIN_SAMPLES) {
        const state = this.classify();
        if (state !== this.currentState) {
          this.currentState = state;
          onState(state);
        }
      }
    };
    try {
      sensor.on(sensor.SensorId.ACCELEROMETER, this.listener, { interval: 100000000 });
    } catch (err) {
      onError?.('加速度传感器不可用(模拟器可能不支持)');
      this.listener = null;
    }
  }

  stop(): void {
    if (this.listener) {
      try {
        sensor.off(sensor.SensorId.ACCELEROMETER, this.listener);
      } catch (err) {
        // 忽略
      }
      this.listener = null;
    }
  }

  getState(): MotionState {
    return this.currentState;
  }

  private classify(): MotionState {
    const n = this.window.length;
    let sum = 0;
    for (const v of this.window) {
      sum += v;
    }
    const mean = sum / n;
    let sqSum = 0;
    for (const v of this.window) {
      const d = v - mean;
      sqSum += d * d;
    }
    const stdDev = Math.sqrt(sqSum / n);
    if (stdDev < STILL_THRESHOLD) {
      return '静止';
    }
    if (stdDev < RUN_THRESHOLD) {
      return '步行';
    }
    return '跑步';
  }
}

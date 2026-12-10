// 轻提示工具: 操作结果统一用系统 Toast 反馈
import { promptAction } from '@kit.ArkUI';
import { BusinessError } from '@kit.BasicServicesKit';

export function toast(message: string): void {
  try {
    promptAction.showToast({ message: message, duration: 2200 });
  } catch (err) {
    const e = err as BusinessError;
    console.error('toast failed: ' + e.message);
  }
}

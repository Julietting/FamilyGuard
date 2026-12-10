// 通知工具: 申请通知权限 + 发布本地通知
// 用于把 SOS / 围栏 / 运动异常 / 离线告警送到系统通知栏

import { notificationManager } from '@kit.NotificationKit';
import { common } from '@kit.AbilityKit';
import { BusinessError } from '@kit.BasicServicesKit';

let notificationEnabled = false;

// 首次调用会弹系统授权框, 之后静默
export async function ensureNotificationEnabled(context: common.UIAbilityContext): Promise<boolean> {
  if (notificationEnabled) {
    return true;
  }
  try {
    await notificationManager.requestEnableNotification(context);
    notificationEnabled = true;
  } catch (err) {
    const e = err as BusinessError;
    // 用户拒绝或已授权过: 授权过的场景直接尝试发布即可
    notificationEnabled = e.code === 1600004 ? true : false;
  }
  return notificationEnabled;
}

// 发布一条普通文本通知; id 不同则新增, 相同则覆盖
export async function publishNotification(id: number, title: string, text: string): Promise<void> {
  if (!notificationEnabled) {
    return;
  }
  try {
    const request: notificationManager.NotificationRequest = {
      id: id,
      content: {
        notificationContentType: notificationManager.ContentType.NOTIFICATION_CONTENT_BASIC_TEXT,
        normal: {
          title: title,
          text: text
        } as notificationManager.NotificationBasicContent
      } as notificationManager.NotificationContent
    };
    await notificationManager.publish(request);
  } catch (err) {
    // 通知失败不影响主流程
  }
}

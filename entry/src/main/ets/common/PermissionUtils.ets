// 运行时权限申请工具
// 规则: module.json5 声明 + 运行时 requestPermissionsFromUser 动态申请, 二者缺一不可

import { abilityAccessCtrl, common, Permissions } from '@kit.AbilityKit';

export async function requestLocationPermission(context: common.UIAbilityContext): Promise<boolean> {
  const atManager = abilityAccessCtrl.createAtManager();
  const perms: Array<Permissions> = [
    'ohos.permission.APPROXIMATELY_LOCATION',
    'ohos.permission.LOCATION'
  ];
  try {
    const result = await atManager.requestPermissionsFromUser(context, perms);
    return result.authResults.length > 0 && result.authResults[0] === 0;
  } catch (err) {
    return false;
  }
}

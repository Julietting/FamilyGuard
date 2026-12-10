// 入口 Ability

import { AbilityConstant, UIAbility, Want } from '@kit.AbilityKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { window } from '@kit.ArkUI';

export default class EntryAbility extends UIAbility {
  onCreate(want: Want, launchParam: AbilityConstant.LaunchParam): void {
    hilog.info(0x0000, 'EntryAbility', 'onCreate');
  }

  onDestroy(): void {
    hilog.info(0x0000, 'EntryAbility', 'onDestroy');
  }

  onWindowStageCreate(windowStage: window.WindowStage): void {
    windowStage.loadContent('pages/Index', (err) => {
      if (err.code) {
        hilog.error(0x0000, 'EntryAbility', 'loadContent failed: %{public}s', JSON.stringify(err));
        return;
      }
      hilog.info(0x0000, 'EntryAbility', 'loadContent success');
    });
  }

  onWindowStageDestroy(): void {
  }

  onForeground(): void {
    // 通知页面: 地图渲染上下文在退后台后可能重建, 页面据此重挂 marker/围栏并移镜
    AppStorage.setOrCreate<number>('fgAppForeground', Date.now());
  }

  onBackground(): void {
  }
}

// 主页面: 我的状态 + 家人动态 两个 Tab
// 功能: 定位监控 / 走跑静止检测 / 状态发布(本地+云预留)

import { common } from '@kit.AbilityKit';
import display from '@ohos.display';
import { toast } from '../common/Toast';
import { batteryInfo } from '@kit.BasicServicesKit';
import { DeviceStatus, MotionState } from '../model/Models';
import { SafetyMember, AiAnalysisItem, TaskItem, ItemInfo } from '../model/CloudModels';
import { Theme } from '../model/Theme';
import { requestLocationPermission } from '../common/PermissionUtils';
import { LocationService } from '../service/LocationService';
import { MotionDetector } from '../service/MotionDetector';
import { StatusStore, FenceInfo } from '../service/StatusStore';
import { CloudSync } from '../service/CloudSync';
import { DeviceStatusData } from '../model/CloudModels';
import { FamilyView } from './FamilyPage';
import { ChannelView } from './ChannelPage';
import { RoutineView } from './RoutinePage';
import { CoopView } from './CoopPage';

@Entry
@Component
struct Index {
  @State latitude: number = 0;
  @State longitude: number = 0;
  @State address: string = '等待定位数据…';
  @State motion: MotionState = '未知';
  @State currentTab: number = 0;
  @State aiExpanded: boolean = false;
  @State refreshing: boolean = false;
  @State coopMode: string = 'all';   // 协同页模式: all=事务 items=物品管理
  @State monitoring: boolean = false;
  @State logs: string[] = [];
  @State privacyOn: boolean = false;
  @State fenceText: string = '未设置';
  @State sendingSos: boolean = false;
  @State batteryLevel: number = -1;
  @State batteryCharging: boolean = false;
  private batteryTimer: number = -1;
  @State safetyList: SafetyMember[] = [];
  @State aiLatest: AiAnalysisItem | null = null;
  @State taskCount: number = 0;
  @State expiringCount: number = 0;
  @State homeCode: string = '';
  @State homeMemberCount: number = 0;
  private tabsController: TabsController = new TabsController();
  private homeTimer: number = -1;

  private context: common.UIAbilityContext | null = null;
  private locationService: LocationService = new LocationService();
  private motionDetector: MotionDetector = new MotionDetector();
  private store: StatusStore = new StatusStore();
  private myDeviceId: string = 'unknown-device';
  private myNickname: string = '我';

  aboutToAppear(): void {
    this.context = getContext(this) as common.UIAbilityContext;
    this.store.init(this.context).then(() => {
      return this.store.getDeviceId();
    }).then((id: string) => {
      this.myDeviceId = id;
      return this.store.getNickname();
    }).then((name: string) => {
      this.myNickname = name;
      return this.store.getPrivacy();
    }).then((on: boolean) => {
      this.privacyOn = on;
      return this.store.getFences();
    }).then((fences: FenceInfo[]) => {
      this.fenceText = this.describeFences(fences);
      // store 就绪后再拉取, 避免首屏空白
      this.reportBattery();
      this.refreshHome();
      // 恢复上次的监控状态: 若此前开启则自动重启监控
      return this.store.getMonitoring();
    }).then((wasMonitoring: boolean) => {
      if (wasMonitoring && !this.monitoring) {
        this.log('检测到上次监控未关闭, 自动恢复');
        this.startMonitoring();
      }
    });
    this.log('应用就绪');
    this.batteryTimer = setInterval(() => {
      this.reportBattery();
    }, 60000);
    this.homeTimer = setInterval(() => {
      this.refreshHome();
    }, 15000);
  }

  private async refreshHome(): Promise<void> {
    if (this.privacyOn) {
      return;
    }
    this.store.getFamilyCode().then(async (code: string) => {
      this.homeCode = code;
      if (code.length === 0) {
        return;
      }
      this.safetyList = await CloudSync.fetchSafety(code);
      this.homeMemberCount = this.safetyList.length;
      const analyses = await CloudSync.fetchAiAnalysis(code);
      this.aiLatest = analyses.length > 0 ? analyses[0] : null;
      const tasks = await CloudSync.fetchTasks(code);
      let pending = 0;
      for (const t of tasks) {
        if (!t.done) {
          pending += 1;
        }
      }
      this.taskCount = pending;
      const items = await CloudSync.fetchItems(code);
      let expiring = 0;
      for (const it of items) {
        const parts = it.expireDate.split('-').map((x: string) => Number(x));
        if (parts.length === 3) {
          const days = Math.round((new Date(parts[0], parts[1] - 1, parts[2]).getTime() - Date.now()) / 86400000);
          if (days >= 0 && days <= 7) {
            expiring += 1;
          }
        }
      }
      this.expiringCount = expiring;
    });
  }

  private warnCount(): number {
    let n = 0;
    for (const m of this.safetyList) {
      if (m.status !== 'normal') {
        n += 1;
      }
    }
    return n;
  }

  private normalCount(): number {
    let n = 0;
    for (const m of this.safetyList) {
      if (m.status === 'normal') {
        n += 1;
      }
    }
    return n;
  }

  private lastSeenText(): string {
    let latest = 0;
    for (const m of this.safetyList) {
      if (m.lastSeen > latest) {
        latest = m.lastSeen;
      }
    }
    if (latest === 0) {
      return '暂无';
    }
    const d = new Date(latest);
    return d.getHours().toString().padStart(2, '0') + ':' + d.getMinutes().toString().padStart(2, '0');
  }

  private reportBattery(): void {
    this.batteryLevel = batteryInfo.batterySOC;
    this.batteryCharging = batteryInfo.chargingStatus === batteryInfo.BatteryChargeState.ENABLE
      || batteryInfo.chargingStatus === batteryInfo.BatteryChargeState.FULL;
    if (this.privacyOn) {
      return; // 隐私模式下不上报
    }
    this.store.getFamilyCode().then((code: string) => {
      if (code.length === 0) {
        return;
      }
      CloudSync.reportBattery(code, this.myDeviceId, this.myNickname,
        this.batteryLevel, this.batteryCharging);
    });
  }

  aboutToDisappear(): void {
    if (this.batteryTimer !== -1) {
      clearInterval(this.batteryTimer);
      this.batteryTimer = -1;
    }
    if (this.homeTimer !== -1) {
      clearInterval(this.homeTimer);
      this.homeTimer = -1;
    }
  }

  private log(msg: string): void {
    const time = new Date().toLocaleTimeString();
    this.logs.unshift(`[${time}] ${msg}`);
    if (this.logs.length > 60) {
      this.logs.pop();
    }
  }

  private async startMonitoring(): Promise<void> {
    if (!this.context) {
      return;
    }
    // 定位
    const locOk = await requestLocationPermission(this.context);
    if (locOk) {
      await this.locationService.start(
        (lat: number, lng: number) => {
          this.latitude = lat;
          this.longitude = lng;
          // 坐标先立刻显示, 文字地址由逆地理编码异步补充
          this.address = `${lat.toFixed(5)}, ${lng.toFixed(5)}`;
          this.log(`定位更新: ${lat.toFixed(5)}, ${lng.toFixed(5)}`);
          this.updateAddress(lat, lng);
          this.publish();
        },
        (msg: string) => {
          this.log(msg);
        }
      );
      this.log('定位监控已启动');
    } else {
      this.log('定位权限被拒绝, 位置功能不可用');
    }

    // 运动状态检测(加速度传感器无需权限)
    this.motionDetector.start(
      (state: MotionState) => {
        this.motion = state;
        this.publish();
      },
      (msg: string) => {
        this.log(msg);
      }
    );
    this.log('运动状态检测已启动');

    this.monitoring = true;
    this.store.setMonitoring(true);
    this.publish();
  }

  private stopMonitoring(): void {
    this.locationService.stop();
    this.motionDetector.stop();
    this.monitoring = false;
    this.store.setMonitoring(false);
    this.log('监控已停止');
    this.publish();
  }

  // SOS: 二次确认后向全家发起紧急求助
  private sendSos(): void {
    if (this.sendingSos) {
      return;
    }
    AlertDialog.show({
      message: '确定向全家发起紧急求助吗?\n将附带当前位置通知所有家庭成员。',
      title: 'SOS 紧急求助',
      autoCancel: true,
      alignment: DialogAlignment.Center,
      primaryButton: {
        value: '取消',
        action: () => {
        }
      },
      secondaryButton: {
        value: '发出求助',
        fontColor: '#C0392B',
        action: () => {
          this.doSendSos();
        }
      }
    });
  }

  private async doSendSos(): Promise<void> {
    this.sendingSos = true;
    const ok = await CloudSync.sendSos(this.myDeviceId, (msg: string) => {
      this.log(`SOS 发送失败: ${msg}`);
    });
    this.sendingSos = false;
    if (ok) {
      this.log('SOS 已发送, 全家将收到紧急提醒');
      toast('🆘 求助已发送给全家');
    }
  }

  // 隐私模式: 开启后服务器不再记录/分发本机位置
  private async togglePrivacy(on: boolean): Promise<void> {
    const ok = await CloudSync.setPrivacy(this.myDeviceId, on, (msg: string) => {
      this.log(`隐私模式切换失败: ${msg}`);
    });
    if (ok) {
      this.privacyOn = on;
      await this.store.setPrivacy(on);
      this.log(on ? '隐私模式已开启: 家人将看不到你的位置' : '隐私模式已关闭');
    } else {
      // 回滚开关显示
      this.privacyOn = !on;
    }
  }

  // 围栏列表 -> 摘要文字
  private describeFences(fences: FenceInfo[]): string {
    if (fences.length === 0) {
      return '未设置 (在"家庭"页地图中新建, 或点右侧按钮)';
    }
    return `已设置 ${fences.length} 个围栏: ${fences.map((f: FenceInfo) => f.name).join('、')}`;
  }

  // 把当前位置新增一个"家"圆形围栏(半径 500 米, 不影响已有围栏)
  private async setFenceHere(): Promise<void> {
    if (this.latitude === 0 && this.longitude === 0) {
      this.log('请先开启监控获取定位, 再设置围栏');
      return;
    }
    const f = await CloudSync.addFenceCircle(this.myDeviceId, this.latitude, this.longitude, 500, '家',
      (msg: string) => {
        this.log(`围栏设置失败: ${msg}`);
      });
    if (f !== null) {
      const list = await this.store.getFences();
      const next = list.filter((old: FenceInfo) => old.id !== f.id).concat([f]);
      await this.store.setFences(next);
      this.fenceText = this.describeFences(next);
      this.log(`已添加围栏"家"(半径500米), 当前共 ${next.length} 个围栏`);
    }
  }

  // 清除本家庭全部围栏
  private async removeFence(): Promise<void> {
    const list = await this.store.getFences();
    if (list.length === 0) {
      this.log('当前没有围栏');
      return;
    }
    let failCount = 0;
    for (const f of list) {
      const ok = await CloudSync.deleteFence(this.myDeviceId, f.id, (msg: string) => {
        this.log(`围栏删除失败: ${msg}`);
      });
      if (!ok) {
        failCount += 1;
      }
    }
    await this.store.setFences([]);
    this.fenceText = this.describeFences([]);
    if (failCount === 0) {
      this.log(`已清除全部 ${list.length} 个围栏`);
    } else {
      this.log(`清除完成, ${failCount} 个删除失败(可稍后重试)`);
    }
  }

  private async updateAddress(lat: number, lng: number): Promise<void> {
    const addr = await this.locationService.reverseGeocode(lat, lng, (msg: string) => {
      this.log(msg);
    });
    if (addr.length > 0) {
      this.address = addr;
    }
    // 失败时保持坐标显示, 不回写覆盖
  }

  private publish(): void {
    // 本地存储
    const localStatus: DeviceStatus = {
      deviceId: this.myDeviceId,
      nickname: this.myNickname,
      latitude: this.latitude,
      longitude: this.longitude,
      address: this.address,
      motion: this.motion,
      timestamp: Date.now()
    };
    this.store.save(localStatus);

    // 云端上传(失败写日志)
    const cloudStatus = new DeviceStatusData();
    cloudStatus.deviceId = localStatus.deviceId;
    cloudStatus.nickname = localStatus.nickname;
    cloudStatus.latitude = localStatus.latitude;
    cloudStatus.longitude = localStatus.longitude;
    cloudStatus.address = localStatus.address;
    cloudStatus.motion = localStatus.motion;
    cloudStatus.timestamp = localStatus.timestamp;
    cloudStatus.steps = this.motionDetector.getSteps();
    CloudSync.publish(cloudStatus, (msg: string) => {
      this.log(msg);
    });
  }

  private motionEmoji(motion: string): string {
    if (motion === '跑步') {
      return '🏃';
    }
    if (motion === '步行') {
      return '🚶';
    }
    if (motion === '隐私模式') {
      return '🛡️';
    }
    return '🛋️';
  }

  // 无参数 @Builder: 内部直接读取 this 的 @State, 状态变化时才会响应式刷新
  // (带参数的 @Builder 按值传参不具备响应性, 会导致卡片不更新)
  // ===== 家庭总览区 =====
  @Builder
  overviewSection() {
    // 安全状态卡
    Column({ space: 8 }) {
      Row({ space: 8 }) {
        Text('🛡️ 家庭安全状态')
          .fontSize(17)
          .fontWeight(FontWeight.Bold)
          .fontColor(Theme.TEXT)
          .layoutWeight(1)
        Text('更新 ' + this.lastSeenText())
          .fontSize(12)
          .fontColor(Theme.TEXT2)
      }
      .width('100%')

      Text(this.warnCount() === 0 && this.safetyList.length > 0 ? '家庭状态正常' :
        (this.safetyList.length === 0 ? '等待成员数据…' : this.warnCount() + ' 位成员需要关注'))
        .fontSize(20)
        .fontWeight(FontWeight.Bold)
        .fontColor(this.warnCount() === 0 && this.safetyList.length > 0 ? Theme.SAFE : Theme.WARN)

      Text(`在线 ${this.safetyList.length} 人 · 正常 ${this.normalCount()} 人 · 预警 ${this.warnCount()} 项`)
        .fontSize(12)
        .fontColor(Theme.TEXT2)
        .width('100%')
    }
    .width('100%')
    .padding(14)
    .borderRadius(16)
    .backgroundColor('#FFFFFF')
    .shadow({ radius: 10, color: 'rgba(37,42,49,0.06)', offsetX: 0, offsetY: 2 })

    // 成员快捷卡
    Column({ space: 6 }) {
      ForEach(this.safetyList, (m: SafetyMember) => {
        Row({ space: 10 }) {
          Circle({ width: 36, height: 36 })
            .fill(m.status === 'warn' ? Theme.WARN : Theme.BRAND)
          Column({ space: 2 }) {
            Text(m.nickname)
              .fontSize(14)
              .fontWeight(FontWeight.Medium)
              .fontColor(Theme.TEXT)
            Text(m.signals.length > 0 ? m.signals[0] :
              (m.status === 'offline' ? '离线中' : '一切正常'))
              .fontSize(11)
              .fontColor(m.signals.length > 0 ? Theme.DANGER : Theme.TEXT2)
              .maxLines(1)
          }
          .alignItems(HorizontalAlign.Start)
          .layoutWeight(1)
          Text(m.address.slice(-12))
            .fontSize(10)
            .fontColor(Theme.TEXT2)
            .maxLines(1)
        }
        .width('100%')
        .padding({ top: 5, bottom: 5 })
      }, (m: SafetyMember) => `${m.deviceId}-${m.status}-${m.signals.length}`)
    }
    .width('100%')
    .padding({ left: 14, right: 14, top: 10, bottom: 10 })
    .borderRadius(16)
    .backgroundColor('#FFFFFF')
    .shadow({ radius: 10, color: 'rgba(37,42,49,0.06)', offsetX: 0, offsetY: 2 })

    // AI 洞察摘要
    Column({ space: 6 }) {
      Row({ space: 8 }) {
        Column({ space: 1 }) {
          Text('🧠 AI 家庭洞察')
            .fontSize(17)
            .fontWeight(FontWeight.Bold)
            .fontColor(Theme.TEXT)
          Text('摘要 · 完整分析见作息页')
            .fontSize(9)
            .fontColor(Theme.TEXT2)
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)
        Text('查看全部 >')
          .fontSize(12)
          .fontColor(Theme.BRAND)
          .onClick(() => {
            this.tabsController.changeIndex(3);
          })
      }
      .width('100%')
      Text(this.aiLatest !== null
        ? (this.aiExpanded ? this.aiLatest.text : this.aiLatest.text.slice(0, 80) + '…')
        : '今晚 21:00 自动生成首份 AI 分析, 也可在作息页随时触发')
        .fontSize(13)
        .fontColor(Theme.TEXT)
        .width('100%')
        .maxLines(this.aiExpanded ? 20 : 3)
      if (this.aiLatest !== null && this.aiLatest.text.length > 80) {
        Text(this.aiExpanded ? '收起 ▲' : '展开全文 ▼')
          .fontSize(11)
          .fontColor(Theme.BRAND)
          .width('100%')
          .textAlign(TextAlign.End)
          .onClick(() => {
            this.aiExpanded = !this.aiExpanded;
          })
      }
    }
    .width('100%')
    .padding(14)
    .borderRadius(16)
    .backgroundColor('#FFFFFF')
    .shadow({ radius: 10, color: 'rgba(107,91,217,0.10)', offsetX: 0, offsetY: 2 })

    // 今日家庭事务
    Row({ space: 10 }) {
      Column({ space: 3 }) {
        Text(String(this.taskCount))
          .fontSize(26)
          .fontWeight(FontWeight.Bold)
          .fontColor(Theme.BRAND)
        Text('今日待办任务')
          .fontSize(12)
          .fontColor(Theme.TEXT2)
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Center)

      Divider().vertical(true).strokeWidth(0.5).height(36).color('#E7EBF0')

      Column({ space: 3 }) {
        Text(String(this.expiringCount))
          .fontSize(26)
          .fontWeight(FontWeight.Bold)
          .fontColor(Theme.WARN)
        Text('即将到期物品')
          .fontSize(12)
          .fontColor(Theme.TEXT2)
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Center)
    }
    .width('100%')
    .padding(14)
    .borderRadius(16)
    .backgroundColor('#FFFFFF')
    .shadow({ radius: 10, color: 'rgba(37,42,49,0.06)', offsetX: 0, offsetY: 2 })

    // 快捷入口
    Row({ space: 8 }) {
      this.quickEntry('🗺️', '实时地图', 1)
      this.quickEntry('🗓️', '家庭协同', 4, 'all')
      this.quickEntry('🧠', 'AI 日报', 3)
      this.quickEntry('📦', '物品管理', 4, 'items')
    }
    .width('100%')
  }

  @Builder
  quickEntry(emoji: string, label: string, tabIndex: number, mode: string = 'all') {
    Column({ space: 4 }) {
      Text(emoji)
        .fontSize(22)
      Text(label)
        .fontSize(11)
        .fontColor(Theme.TEXT)
    }
    .layoutWeight(1)
    .padding({ top: 10, bottom: 10 })
    .borderRadius(14)
    .backgroundColor('#FFFFFF')
    .shadow({ radius: 8, color: 'rgba(37,42,49,0.05)', offsetX: 0, offsetY: 2 })
    .onClick(() => {
      this.coopMode = mode;
      this.tabsController.changeIndex(tabIndex);
      this.currentTab = tabIndex;
    })
  }

  @Builder
  statusCard() {
    // 监控状态指示灯
    Row({ space: 6 }) {
      Circle({ width: 8, height: 8 })
        .fill(this.monitoring ? '#1D9E75' : '#B9BFc8')
      Text(this.monitoring ? '实时监控中' : '监控未开启')
        .fontSize(12)
        .fontColor(this.monitoring ? '#1D9E75' : Theme.TEXT2)
      Blank()
      Text(this.motionEmoji(this.motion) + ' ' + this.motion)
        .fontSize(13)
        .fontWeight(FontWeight.Medium)
        .fontColor(this.motion === '跑步' ? '#D85A30' :
        (this.motion === '步行' ? '#1D9E75' : '#5F5E5A'))
    }
    .width('100%')
    .padding({ bottom: 8 })

    if (this.batteryLevel >= 0) {
      Row({ space: 8 }) {
        Text(this.batteryCharging ? '🔌' : '🔋')
          .fontSize(14)
        Text('电量')
          .fontSize(14)
          .fontColor(Theme.TEXT2)
        Blank()
        Text(this.batteryLevel + '%' + (this.batteryCharging ? ' 充电中' : ''))
          .fontSize(13)
          .fontWeight(FontWeight.Medium)
          .fontColor(this.batteryLevel <= 20 && !this.batteryCharging ? '#D85A30' : '#5F5E5A')
      }
      .width('100%')
      .padding({ bottom: 8 })
    }

    Row({ space: 8 }) {
      Text('📍')
        .fontSize(14)
      Text('位置')
        .fontSize(14)
        .fontColor(Theme.TEXT2)
      Blank()
      Text(this.address)
        .fontSize(14)
        .fontWeight(FontWeight.Medium)
        .fontColor(Theme.TEXT)
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
    }
    .width('100%')
    .padding({ top: 6, bottom: 6 })
    .border({ width: { top: 0.5 }, color: '#EFF1F4' })
  }

  build() {
    Stack({ alignContent: Alignment.TopStart }) {
    Column() {
        // 渐变蓝头部: 标题居中, 子页左侧圆形返回按钮
        Row({ space: 8 }) {
          if (this.currentTab > 0) {
            Button() {
              Image($r('sys.media.ohos_ic_public_arrow_left'))
                .width(20)
                .height(20)
                .fillColor('#FFFFFF')
                .objectFit(ImageFit.Contain)
            }
            .width(32)
            .height(32)
            .backgroundColor('rgba(255,255,255,0.20)')
            .borderRadius(16)
            .onClick(() => {
              this.tabsController.changeIndex(0);
              this.currentTab = 0;
            })
          } else {
            Blank()
              .width(32)
          }

          Column({ space: 1 }) {
            Text('🏠 家庭守护')
              .fontSize(19)
              .fontWeight(FontWeight.Bold)
              .fontColor('#FFFFFF')
            Text('一家人的位置 · 状态 · 守护')
              .fontSize(10)
              .fontColor('rgba(255,255,255,0.85)')
          }
          .alignItems(HorizontalAlign.Center)
          .layoutWeight(1)

          Blank()
            .width(32)
        }
        .width('100%')
        .padding({ left: 12, right: 12, top: 10, bottom: 10 })
        .linearGradient({
          direction: GradientDirection.Bottom,
          colors: [[0x2878E8, 0.0], [0x4D96F0, 1.0]]
        })

        Tabs({ barPosition: BarPosition.Start, controller: this.tabsController }) {
        TabContent() {
          Refresh({ refreshing: $$this.refreshing }) {
          Scroll() {
          Column() {
            // ===== 家庭总览 =====
            this.overviewSection()

            // 我的状态卡
            Column() {
              Text('我的实时状态')
                .fontSize(16)
                .fontWeight(FontWeight.Medium)
                .padding({ bottom: 10 })
              this.statusCard()
            }
            .padding(16)
            .borderRadius(14)
            .backgroundColor('#FFFFFF')
            .shadow({ radius: 12, color: 'rgba(45,52,54,0.08)', offsetX: 0, offsetY: 2 })
            .width('100%')

            Row({ space: 12 }) {
              Button(this.monitoring ? '停止监控' : '开始监控')
                .layoutWeight(1)
                .height(44)
                .fontSize(15)
                .fontColor('#FFFFFF')
                .backgroundColor(this.monitoring ? Theme.TEXT2 : '#1D9E75')
                .onClick(() => {
                  if (this.monitoring) {
                    this.stopMonitoring();
                  } else {
                    this.startMonitoring();
                  }
                })
            }
            .width('100%')
            .margin({ top: 12 })



            // 安全设置卡: 隐私模式 + 地理围栏
            Column() {
              Text('安全设置')
                .fontSize(14)
                .fontWeight(FontWeight.Medium)
                .fontColor(Theme.TEXT)
                .width('100%')
                .padding({ bottom: 6 })

              Row() {
                Text('🛡️ 隐私模式')
                  .fontSize(14)
                  .fontColor(Theme.TEXT)
                  .layoutWeight(1)
                Text('开启后家人看不到你的位置')
                  .fontSize(11)
                  .fontColor(Theme.TEXT2)
                  .margin({ right: 8 })
                Toggle({ type: ToggleType.Switch, isOn: this.privacyOn })
                  .selectedColor(Theme.TEXT2)
                  .onChange((on: boolean) => {
                    this.togglePrivacy(on);
                  })
              }
              .width('100%')
              .padding({ top: 6, bottom: 6 })

              Row()
                .width('100%')
                .height(0.5)
                .backgroundColor('#EFF1F4')

              Row() {
                Column() {
                  Text('📍 地理围栏')
                    .fontSize(14)
                    .fontColor(Theme.TEXT)
                  Text(this.fenceText)
                    .fontSize(11)
                    .fontColor(Theme.TEXT2)
                    .margin({ top: 2 })
                }
                .layoutWeight(1)
                .alignItems(HorizontalAlign.Start)
                Button('在此加围栏')
                  .height(30)
                  .fontSize(12)
                  .padding({ left: 10, right: 10 })
                  .backgroundColor('#185FA5')
                  .onClick(() => {
                    this.setFenceHere();
                  })
                Button('清空')
                  .height(30)
                  .fontSize(12)
                  .padding({ left: 10, right: 10 })
                  .margin({ left: 6 })
                  .backgroundColor('#B9BFC8')
                  .onClick(() => {
                    this.removeFence();
                  })
              }
              .width('100%')
              .padding({ top: 6, bottom: 2 })
            }
            .padding(16)
            .borderRadius(14)
            .backgroundColor('#FFFFFF')
            .shadow({ radius: 12, color: 'rgba(45,52,54,0.08)', offsetX: 0, offsetY: 2 })
            .width('100%')
            .margin({ top: 12 })


          }
          .padding(16)
          .width('100%')
          }
          }
          .onRefreshing(() => {
            this.refreshHome().finally(() => {
              this.refreshing = false;
            });
          })
        }
        .tabBar('🏠 首页')

        TabContent() {
          FamilyView({
            onBack: () => {
              this.tabsController.changeIndex(0);
              this.currentTab = 0;
            }
          })
        }
        .tabBar('👪 家人动态')

        TabContent() {
          ChannelView({
            onBack: () => {
              this.tabsController.changeIndex(0);
              this.currentTab = 0;
            }
          })
        }
        .tabBar('💬 家庭频道')

        TabContent() {
          RoutineView({
            onBack: () => {
              this.tabsController.changeIndex(0);
              this.currentTab = 0;
            }
          })
        }
        .tabBar('🧠 作息')

        TabContent() {
          CoopView({
            mode: this.coopMode,
            onBack: () => {
              this.tabsController.changeIndex(0);
              this.currentTab = 0;
            }
          })
        }
        .tabBar('🗓️ 协同')


      }
      .layoutWeight(1)
      .barWidth('100%')
      .barHeight(0)
      .scrollable(false)
      .animationDuration(180)
      .onChange((index: number) => {
        this.currentTab = index;
      })
    }
    .width('100%')
    .height('100%')
    .backgroundColor('#F5F7FA')

    // 常驻悬浮 SOS (不随滚动)
    Row() {
      Blank()
      Button() {
        Column({ space: 0 }) {
          Text(this.sendingSos ? '…' : 'SOS')
            .fontSize(15)
            .fontWeight(FontWeight.Bold)
            .fontColor('#FFFFFF')
          Text('紧急求助')
            .fontSize(8)
            .fontColor('rgba(255,255,255,0.95)')
        }
        .alignItems(HorizontalAlign.Center)
      }
      .width(62)
      .height(62)
      .backgroundColor('#C0392B')
      .borderRadius(31)
      .shadow({ radius: 14, color: 'rgba(192,57,43,0.40)', offsetX: 0, offsetY: 4 })
      .onClick(() => {
        this.sendSos();
      })
    }
    .width('100%')
    .height('100%')
    .justifyContent(FlexAlign.End)
    .alignItems(VerticalAlign.Bottom)
    .padding({ right: 20, bottom: 26 })
    .hitTestBehavior(HitTestMode.Transparent)
    }
    .width('100%')
    .height('100%')
  }
}

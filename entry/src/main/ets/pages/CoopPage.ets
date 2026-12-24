// 家庭协同 / 物品管理双模式: 协同任务 + 服药 + 知识库 + 快递管家 + 物品保质期
// 三个卡片一页; 数据全部云端共享; 任务到期/服药到点由服务器自动推送频道

import { common } from '@kit.AbilityKit';
import { photoAccessHelper } from '@kit.MediaLibraryKit';
import { image } from '@kit.ImageKit';
import { textRecognition } from '@kit.CoreVisionKit';
import { detectBarcode } from '@kit.ScanKit';
import { DeviceStatusData, MedItem, KBItem, TaskItem, ItemInfo, IotDevice, DayPlan, ParcelItem } from '../model/CloudModels';
import { Theme } from '../model/Theme';
import { toast } from '../common/Toast';
import { CloudSync } from '../service/CloudSync';
import { StatusStore } from '../service/StatusStore';

const POLL_INTERVAL_MS = 10000;

@Component
export struct CoopView {
  onBack: () => void = () => {};
  @Prop mode: string = 'all';   // 'all'=家庭协同(事务)  'items'=物品管理
  @State familyCode: string = '';
  @State myDeviceId: string = '';
  @State myNickname: string = '我';
  @State members: DeviceStatusData[] = [];
  @State tasks: TaskItem[] = [];
  @State meds: MedItem[] = [];
  @State kbItems: KBItem[] = [];
  @State taskTitle: string = '';
  @State assigneeIdx: number = 0;
  @State taskDue: string = '';
  @State medName: string = '';
  @State medTimes: string = '';
  @State kbTitle: string = '';
  @State kbContent: string = '';
  @State items: ItemInfo[] = [];
  @State iotDevices: IotDevice[] = [];
  @State plans: DayPlan[] = [];
  @State itemName: string = '';
  @State itemExpire: string = '';
  @State arriveIdx: number = 0;
  @State leaveIdx: number = 0;
  @State waterOn: boolean = false;
  @State parcels: ParcelItem[] = [];
  @State parsePickup: string = '';
  @State parseStation: string = '';
  @State parseCompany: string = '';
  @State showParseForm: boolean = false;
  @State parseTracking: string = '';
  @State parseBarcode: string = '';
  @State cloudStatus: string = '全家共享';
  private store: StatusStore = new StatusStore();
  private pollTimer: number = -1;

  aboutToAppear(): void {
    this.initIdentity();
  }

  aboutToDisappear(): void {
    if (this.pollTimer !== -1) {
      clearInterval(this.pollTimer);
      this.pollTimer = -1;
    }
  }

  private async initIdentity(): Promise<void> {
    const context = getContext(this) as common.UIAbilityContext;
    await this.store.init(context);
    this.myDeviceId = await this.store.getDeviceId();
    this.myNickname = await this.store.getNickname();
    let code = await this.store.getFamilyCode();
    if (code.length === 0) {
      code = await CloudSync.fetchFamilyCode(this.myDeviceId);
      if (code.length > 0) {
        await this.store.setFamilyCode(code);
      }
    }
    this.familyCode = code;
    await this.refreshAll();
    if (this.pollTimer === -1) {
      this.pollTimer = setInterval(() => {
        this.refreshAll();
      }, POLL_INTERVAL_MS);
    }
  }

  private async refreshAll(): Promise<void> {
    this.tasks = await CloudSync.fetchTasks(this.familyCode);
    this.meds = await CloudSync.fetchMeds(this.familyCode);
    this.kbItems = await CloudSync.fetchKB(this.familyCode);
    this.items = await CloudSync.fetchItems(this.familyCode);
    this.iotDevices = await CloudSync.fetchIot(this.familyCode);
    this.plans = await CloudSync.fetchPlan(this.familyCode);
    this.parcels = await CloudSync.fetchParcels(this.familyCode);
    const snap = await CloudSync.fetchSnapshot(this.familyCode);
    this.members = snap.members;
    this.cloudStatus = `全家共享 · ${this.familyCode}`;
  }

  private memberName(deviceId: string): string {
    for (const m of this.members) {
      if (m.deviceId === deviceId) {
        return m.nickname;
      }
    }
    return deviceId.slice(0, 8);
  }

  private cycleAssignee(): void {
    if (this.members.length === 0) {
      return;
    }
    this.assigneeIdx = (this.assigneeIdx + 1) % this.members.length;
  }

  private assigneeDeviceId(): string {
    if (this.members.length === 0) {
      return this.myDeviceId;
    }
    return this.members[this.assigneeIdx % this.members.length].deviceId;
  }

  private assigneeLabel(): string {
    if (this.members.length === 0) {
      return '我';
    }
    return this.members[this.assigneeIdx % this.members.length].nickname;
  }

  private pendingTasks(): TaskItem[] {
    // 快递类任务由"智能快递"卡承载, 任务列表不重复显示
    return this.tasks.filter((t: TaskItem) => !t.done
      && !t.title.startsWith('取快递'));
  }

  private doneTasks(): TaskItem[] {
    return this.tasks.filter((t: TaskItem) => t.done
      && !t.title.startsWith('取快递'));
  }

  private async addTask(): Promise<void> {
    const title = this.taskTitle.trim();
    if (title.length === 0 || this.familyCode.length === 0) {
      this.cloudStatus = '请输入任务内容';
      return;
    }
    const ok = await CloudSync.addTask(this.familyCode, this.myDeviceId, this.myNickname,
      title, this.assigneeDeviceId(), this.taskDue.trim(), (msg: string) => {
        this.cloudStatus = `添加失败: ${msg}`;
      });
    if (ok) {
      this.taskTitle = '';
      this.taskDue = '';
      this.cloudStatus = '任务已添加并通知到家人';
      toast('✓ 任务已添加');
      await this.refreshAll();
    }
  }

  private async completeTask(id: string): Promise<void> {
    await CloudSync.doneTask(id, (msg: string) => {
      this.cloudStatus = msg;
    });
    await this.refreshAll();
  }

  private async removeTask(id: string): Promise<void> {
    await CloudSync.delTask(id, (msg: string) => {
      this.cloudStatus = msg;
    });
    await this.refreshAll();
  }

  private async addMed(): Promise<void> {
    const name = this.medName.trim();
    const times = this.medTimes.trim().split(/[,,]/).map((x: string) => x.trim()).filter((x: string) => x.length > 0);
    if (name.length === 0 || times.length === 0) {
      this.cloudStatus = '请输入药名和服药时间(如 08:00,20:00)';
      return;
    }
    const ok = await CloudSync.addMed(this.familyCode, this.myDeviceId, this.myNickname,
      name, times, (msg: string) => {
        this.cloudStatus = `添加失败: ${msg}`;
      });
    if (ok) {
      this.medName = '';
      this.medTimes = '';
      this.cloudStatus = '服药提醒已设置';
      toast('✓ 服药提醒已设置');
      await this.refreshAll();
    }
  }

  private async removeMed(id: string): Promise<void> {
    await CloudSync.delMed(id, (msg: string) => {
      this.cloudStatus = msg;
    });
    await this.refreshAll();
  }

  private async addKB(): Promise<void> {
    const title = this.kbTitle.trim();
    const content = this.kbContent.trim();
    if (title.length === 0 || content.length === 0) {
      this.cloudStatus = '标题和内容都要填写';
      return;
    }
    const ok = await CloudSync.addKB(this.familyCode, this.myDeviceId, this.myNickname,
      title, content, (msg: string) => {
        this.cloudStatus = `添加失败: ${msg}`;
      });
    if (ok) {
      this.kbTitle = '';
      this.kbContent = '';
      this.cloudStatus = '已存入家庭知识库, 小助手也能查到';
      toast('✓ 已存入知识库');
      await this.refreshAll();
    }
  }

  private daysToExpire(expireDate: string): number {
    const parts = expireDate.split('-').map(Number);
    if (parts.length !== 3) {
      return 0;
    }
    const expire = new Date(parts[0], parts[1] - 1, parts[2]).getTime();
    return Math.round((expire - Date.now()) / (24 * 3600 * 1000));
  }

  private iotLabel(idx: number): string {
    if (this.iotDevices.length === 0) {
      return '无';
    }
    return this.iotDevices[idx % this.iotDevices.length].name;
  }

  private async onIotToggle(id: string, on: boolean): Promise<void> {
    await CloudSync.toggleIot(this.familyCode, id, on, (msg: string) => {
      this.cloudStatus = msg;
    });
    await this.refreshAll();
  }

  private async setArriveRule(): Promise<void> {
    if (this.iotDevices.length === 0) {
      return;
    }
    const idx = this.arriveIdx % this.iotDevices.length;
    await CloudSync.setIotRule(this.familyCode, 'onArrive', this.iotDevices[idx].id, (msg: string) => {
      this.cloudStatus = msg;
    });
    this.cloudStatus = '回家自动化: 到家自动打开「' + this.iotDevices[idx].name + '」';
  }

  private async setLeaveRule(): Promise<void> {
    if (this.iotDevices.length === 0) {
      return;
    }
    const idx = this.leaveIdx % this.iotDevices.length;
    await CloudSync.setIotRule(this.familyCode, 'onLeave', this.iotDevices[idx].id, (msg: string) => {
      this.cloudStatus = msg;
    });
    this.cloudStatus = '外出自动化: 全家外出自动打开「' + this.iotDevices[idx].name + '」';
  }

  private async onWaterToggle(on: boolean): Promise<void> {
    this.waterOn = on;
    await CloudSync.setWaterReminder(this.familyCode, this.myDeviceId, this.myNickname, on, (msg: string) => {
      this.cloudStatus = msg;
    });
    this.cloudStatus = on ? '喝水提醒已开启(每60分钟)' : '喝水提醒已关闭';
  }

  private async genPlan(): Promise<void> {
    CloudSync.triggerPlan(this.familyCode);
    this.cloudStatus = 'AI 正在生成今日计划… 10 秒后点刷新查看';
    setTimeout(() => {
      this.refreshAll();
    }, 12000);
  }

  // OCR 扫描: 选图 -> 识别文字 -> 填入知识库表单
  private async scanToKB(): Promise<void> {
    try {
      const picker = new photoAccessHelper.PhotoViewPicker();
      const result = await picker.select({
        MIMEType: photoAccessHelper.PhotoViewMIMETypes.IMAGE_TYPE,
        maxSelectNumber: 1
      });
      if (result.photoUris.length === 0) {
        return;
      }
      this.cloudStatus = '正在识别图片文字…';
      const src = image.createImageSource(result.photoUris[0]);
      const pixelMap = await src.createPixelMap();
      const visionInfo: textRecognition.VisionInfo = { pixelMap: pixelMap };
      const data = await textRecognition.recognizeText(visionInfo);
      const text = (data.value || '').trim();
      if (text.length === 0) {
        this.cloudStatus = '未识别到文字, 换张清晰的图试试';
        return;
      }
      this.kbTitle = '扫描 ' + new Date().getMonth() + '/' + new Date().getDate();
      this.kbContent = text.slice(0, 280);
      this.cloudStatus = 'OCR 识别完成(' + text.length + ' 字), 确认后点存入';
    } catch (err) {
      this.cloudStatus = '扫描失败: ' + (err as Error).message.slice(0, 40);
    }
  }

  private pendingParcels(): ParcelItem[] {
    return this.parcels.filter((p: ParcelItem) => p.status === '待取件');
  }

  private pickedParcels(): ParcelItem[] {
    return this.parcels.filter((p: ParcelItem) => p.status !== '待取件');
  }

  // 扫描快递: OCR -> 服务器正则解析 -> 填确认表单
  private async scanParcel(): Promise<void> {
    try {
      const picker = new photoAccessHelper.PhotoViewPicker();
      const result = await picker.select({
        MIMEType: photoAccessHelper.PhotoViewMIMETypes.IMAGE_TYPE,
        maxSelectNumber: 1
      });
      if (result.photoUris.length === 0) {
        return;
      }
      this.cloudStatus = '正在识别快递信息…';
      const src = image.createImageSource(result.photoUris[0]);
      const pixelMap = await src.createPixelMap();
      const visionInfo: textRecognition.VisionInfo = { pixelMap: pixelMap };
      const data = await textRecognition.recognizeText(visionInfo);
      const text = (data.value || '').trim();
      if (text.length === 0) {
        this.cloudStatus = '未识别到文字, 换张清晰的截图试试';
        return;
      }
      const parsed = await CloudSync.parseParcel(text);
      if (parsed === null) {
        this.cloudStatus = '解析失败, 请重试';
        return;
      }
      this.parsePickup = parsed.pickupCode;
      this.parseStation = parsed.station;
      this.parseCompany = parsed.company;
      this.parseTracking = parsed.trackingNo;
      this.showParseForm = true;
      this.cloudStatus = parsed.pickupCode.length > 0 ?
        `识别到取件码 ${parsed.pickupCode}, 确认后录入` : '未识别到取件码, 请手动补充';
    } catch (err) {
      this.cloudStatus = '扫描失败: ' + (err as Error).message.slice(0, 40);
    }
  }

  // 粘贴整条取件短信: 自动解析并回填
  private async parsePastedText(text: string): Promise<void> {
    const parsed = await CloudSync.parseParcel(text.slice(0, 400));
    if (parsed === null) {
      return;
    }
    if (parsed.pickupCode.length > 0) {
      this.parsePickup = parsed.pickupCode;
    }
    if (parsed.station.length > 0) {
      this.parseStation = parsed.station;
    }
    if (parsed.company.length > 0) {
      this.parseCompany = parsed.company;
    }
    if (parsed.trackingNo.length > 0) {
      this.parseTracking = parsed.trackingNo;
    }
    this.cloudStatus = '已从粘贴内容自动识别, 请核对后确认录入';
    toast('已识别取件码与驿站');
  }

  private async confirmParcel(): Promise<void> {
    if (this.parsePickup.trim().length === 0) {
      this.cloudStatus = '取件码不能为空';
      return;
    }
    const ok = await CloudSync.addParcel(this.familyCode, this.myDeviceId, this.myNickname,
      this.parsePickup.trim(), this.parseTracking.trim(), this.parseCompany.trim(), this.parseStation.trim(), '截图识别',
      (msg: string) => {
        this.cloudStatus = msg;
      });
    if (ok) {
      this.showParseForm = false;
      this.parsePickup = '';
      this.parseStation = '';
      this.parseCompany = '';
      this.parseTracking = '';
      this.cloudStatus = '快递已录入, 已自动创建取件任务';
      toast('✓ 快递已录入, 已创建取件任务');
      await this.refreshAll();
    }
  }

  private async pickParcel(id: string): Promise<void> {
    await CloudSync.pickParcel(id, (msg: string) => {
      this.cloudStatus = msg;
    });
    await this.refreshAll();
  }

  private async removeParcel(id: string): Promise<void> {
    await CloudSync.delParcel(id, (msg: string) => {
      this.cloudStatus = msg;
    });
    await this.refreshAll();
  }

  // 扫条形码 + OCR 一体化: 一次选图, 条码号 + 品名 + 保质期
  private async scanBarcodeItem(): Promise<void> {
    try {
      const picker = new photoAccessHelper.PhotoViewPicker();
      const result = await picker.select({
        MIMEType: photoAccessHelper.PhotoViewMIMETypes.IMAGE_TYPE,
        maxSelectNumber: 1
      });
      if (result.photoUris.length === 0) {
        return;
      }
      this.cloudStatus = '正在识别条形码与包装信息…';
      const src = image.createImageSource(result.photoUris[0]);
      const pixelMap = await src.createPixelMap();
      // 1) 条形码识别 (图片 uri 直接解码, 默认全类型)
      let barcodeText = '';
      try {
        const barcodes = await detectBarcode.decode({ uri: result.photoUris[0] });
        if (barcodes && barcodes.length > 0) {
          barcodeText = barcodes[0].originalValue || '';
        }
      } catch (e) {
        barcodeText = '';
      }
      this.parseBarcode = barcodeText;
      // 2) OCR 包装文字
      const visionInfo: textRecognition.VisionInfo = { pixelMap: pixelMap };
      const data = await textRecognition.recognizeText(visionInfo);
      const text = (data.value || '').trim();
      if (text.length === 0 && barcodeText.length === 0) {
        this.cloudStatus = '未识别到信息, 换张清晰的图试试';
        return;
      }
      // 3) 解析品名+保质期
      if (text.length > 0) {
        const parsed = await CloudSync.parseItem(text);
        if (parsed !== null) {
          this.itemName = parsed.name;
          this.itemExpire = parsed.expireDate;
        }
      }
      const bcHint = barcodeText.length > 0 ? ('条码 ' + barcodeText + '，') : '';
      const expHint = this.itemExpire.length > 0 ? ('到期 ' + this.itemExpire + '，') : '未识别到期日，请补填，';
      this.cloudStatus = bcHint + expHint + '确认后点添加';
    } catch (err) {
      this.cloudStatus = '识别失败: ' + (err as Error).message.slice(0, 40);
    }
  }

  // 拍药盒: OCR -> 解析药品名 -> 填表单
  private async scanMed(): Promise<void> {
    try {
      const picker = new photoAccessHelper.PhotoViewPicker();
      const result = await picker.select({
        MIMEType: photoAccessHelper.PhotoViewMIMETypes.IMAGE_TYPE,
        maxSelectNumber: 1
      });
      if (result.photoUris.length === 0) {
        return;
      }
      this.cloudStatus = '正在识别药盒…';
      const src = image.createImageSource(result.photoUris[0]);
      const pixelMap = await src.createPixelMap();
      const visionInfo: textRecognition.VisionInfo = { pixelMap: pixelMap };
      const data = await textRecognition.recognizeText(visionInfo);
      const text = (data.value || '').trim();
      if (text.length === 0) {
        this.cloudStatus = '未识别到文字, 换张清晰的图试试';
        return;
      }
      const parsed = await CloudSync.parseMed(text);
      if (parsed !== null && parsed.name.length > 0) {
        this.medName = parsed.name;
        this.cloudStatus = '识别到药品「' + parsed.name + '」, 确认后点添加';
      } else {
        this.cloudStatus = '未识别到药名, 请手动输入';
      }
    } catch (err) {
      this.cloudStatus = '识别失败: ' + (err as Error).message.slice(0, 40);
    }
  }

  // 扫描物品小票/标签: OCR -> 解析 -> 填充表单
  private async scanItem(): Promise<void> {
    try {
      const picker = new photoAccessHelper.PhotoViewPicker();
      const result = await picker.select({
        MIMEType: photoAccessHelper.PhotoViewMIMETypes.IMAGE_TYPE,
        maxSelectNumber: 1
      });
      if (result.photoUris.length === 0) {
        return;
      }
      this.cloudStatus = '正在识别物品信息…';
      const src = image.createImageSource(result.photoUris[0]);
      const pixelMap = await src.createPixelMap();
      const visionInfo: textRecognition.VisionInfo = { pixelMap: pixelMap };
      const data = await textRecognition.recognizeText(visionInfo);
      const text = (data.value || '').trim();
      if (text.length === 0) {
        this.cloudStatus = '未识别到文字, 换张清晰的图试试';
        return;
      }
      const parsed = await CloudSync.parseItem(text);
      if (parsed === null) {
        this.cloudStatus = '解析失败, 请重试';
        return;
      }
      this.itemName = parsed.name;
      this.itemExpire = parsed.expireDate;
      this.cloudStatus = parsed.expireDate.length > 0 ?
        '识别到到期日 ' + parsed.expireDate + ', 确认后点添加' : '未识别到到期日, 请手动补充';
    } catch (err) {
      this.cloudStatus = '扫描失败: ' + (err as Error).message.slice(0, 40);
    }
  }

  private async removeKB(id: string): Promise<void> {
    await CloudSync.delKB(id, (msg: string) => {
      this.cloudStatus = msg;
    });
    await this.refreshAll();
  }

  build() {
    Column() {
      // 渐变头部
      Row({ space: 10 }) {
        Text(this.mode === 'items' ? '📦' : '🗓️')
          .fontSize(22)
        Column({ space: 2 }) {
          Text(this.mode === 'items' ? '物品管理' : '家庭协同')
            .fontSize(18)
            .fontWeight(FontWeight.Bold)
            .fontColor('#FFFFFF')
            .letterSpacing(2)
          Text(this.cloudStatus)
            .fontSize(11)
            .fontColor('rgba(255,255,255,0.85)')
            .maxLines(1)
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)
        Button('刷新')
          .height(28)
          .fontSize(12)
          .padding({ left: 10, right: 10 })
          .backgroundColor('rgba(255,255,255,0.25)')
          .fontColor('#FFFFFF')
          .onClick(() => {
            this.refreshAll();
          })
      }
      .width('100%')
      .padding({ left: 16, right: 16, top: 12, bottom: 14 })
      .linearGradient({
        angle: 135,
        colors: [['#2878E8', 0.0], ['#4D96F0', 1.0]]
      })

      List({ space: 10 }) {
        if (this.mode !== 'items') {
        // 任务清单
        ListItem() {
          Column({ space: 8 }) {
            Row({ space: 8 }) {
              Text('🤝 家庭协同任务')
                .fontSize(14)
                .fontWeight(FontWeight.Bold)
                .fontColor(Theme.TEXT)
                .layoutWeight(1)
              Text(`${this.pendingTasks().length} 项待办`)
                .fontSize(10)
                .fontColor('#B85450')
            }
            .width('100%')

            // 进度条
            Column({ space: 4 }) {
              Row() {
                Text(`完成 ${this.tasks.filter((t: TaskItem) => t.done).length}/${this.tasks.length}`)
                  .fontSize(11)
                  .fontColor(Theme.TEXT2)
                Blank()
                Text(this.tasks.length > 0 ?
                  `${Math.round(this.tasks.filter((t: TaskItem) => t.done).length / this.tasks.length * 100)}%` : '0%')
                  .fontSize(11)
                  .fontColor(Theme.BRAND)
              }
              .width('100%')
              Row()
                .width('100%')
                .height(6)
                .borderRadius(3)
                .backgroundColor(Theme.SURFACE)
            }
            .width('100%')

            if (this.pendingTasks().length === 0 && this.doneTasks().length === 0) {
              Text('📋 暂无任务 — 在下方输入框创建第一个, 或在频道说"明天记得交电费"让它自动生成')
                .fontSize(12)
                .fontColor(Theme.TEXT2)
                .width('100%')
            }

            if (this.pendingTasks().length > 0) {
              Text('📋 今日待办 (' + this.pendingTasks().length + ')')
                .fontSize(12)
                .fontWeight(FontWeight.Medium)
                .fontColor(Theme.BRAND)
                .width('100%')
              ForEach(this.pendingTasks(), (t: TaskItem) => {
                Row({ space: 6 }) {
                  Text(t.title)
                    .fontSize(12)
                    .fontColor(Theme.TEXT)
                    .layoutWeight(1)
                    .maxLines(1)
                    .textOverflow({ overflow: TextOverflow.Ellipsis })
                  Text(this.memberName(t.assignee))
                    .fontSize(9)
                    .fontColor(Theme.TEXT2)
                  if (t.due.length > 0) {
                    Text(t.due.length > 10 ? t.due.substring(5) : t.due)
                      .fontSize(9)
                      .fontColor(Theme.WARN)
                      .maxLines(1)
                  }
                  Button('完成')
                    .height(22)
                    .fontSize(10)
                    .padding({ left: 8, right: 8 })
                    .backgroundColor('#E1F5EE')
                    .fontColor(Theme.SAFE)
                    .onClick(() => {
                      this.completeTask(t.id);
                    })
                }
                .width('100%')
                .padding({ left: 8, right: 6, top: 4, bottom: 4 })
                .borderRadius(8)
                .backgroundColor(Theme.SURFACE)
              }, (t: TaskItem) => `${t.id}-${t.done}`)
            }

            if (this.doneTasks().length > 0) {
              Text('✅ 已完成 (' + this.doneTasks().length + ')')
                .fontSize(12)
                .fontWeight(FontWeight.Medium)
                .fontColor(Theme.SAFE)
                .width('100%')
                .margin({ top: 6 })
              ForEach(this.doneTasks(), (t: TaskItem) => {
                Row({ space: 8 }) {
                  Text('✓')
                    .fontSize(13)
                    .fontColor(Theme.SAFE)
                  Text(t.title)
                    .fontSize(12)
                    .fontColor(Theme.TEXT2)
                    .decoration({ type: TextDecorationType.LineThrough })
                    .layoutWeight(1)
                    .maxLines(1)
                    .textOverflow({ overflow: TextOverflow.Ellipsis })
                  Button('删')
                    .height(26)
                    .fontSize(11)
                    .padding({ left: 8, right: 8 })
                    .backgroundColor('#FCEBEB')
                    .fontColor(Theme.DANGER)
                    .onClick(() => {
                      this.removeTask(t.id);
                    })
                }
                .width('100%')
                .padding({ top: 5, bottom: 5 })
              }, (t: TaskItem) => `${t.id}-${t.done}`)
            }
          }
          .width('100%')
          .padding(14)
          .borderRadius(14)
          .backgroundColor('#FFFFFF')
          .shadow({ radius: 10, color: 'rgba(45,52,54,0.07)', offsetX: 0, offsetY: 2 })
        }

        // 添加任务
        ListItem() {
          Column({ space: 8 }) {
            Row({ space: 8 }) {
              Button(`指派给: ${this.assigneeLabel()}`)
                .height(34)
                .fontSize(12)
                .padding({ left: 10, right: 10 })
                .backgroundColor('#E6F1FB')
                .fontColor('#185FA5')
                .onClick(() => {
                  this.cycleAssignee();
                })
              TextInput({ text: this.taskDue, placeholder: '截止 HH:MM(选填)' })
                .layoutWeight(1)
                .height(34)
                .fontSize(12)
                .onChange((value: string) => {
                  this.taskDue = value;
                })
            }
            .width('100%')

            Row({ space: 8 }) {
              TextInput({ text: this.taskTitle, placeholder: '任务内容, 如: 取快递' })
                .layoutWeight(1)
                .height(38)
                .fontSize(13)
                .onChange((value: string) => {
                  this.taskTitle = value;
                })
              Button('添加')
                .height(38)
                .fontSize(13)
                .padding({ left: 14, right: 14 })
                .backgroundColor('#185FA5')
                .onClick(() => {
                  this.addTask();
                })
            }
            .width('100%')
          }
          .width('100%')
          .padding(12)
          .borderRadius(14)
          .backgroundColor('#FFFFFF')
          .shadow({ radius: 10, color: 'rgba(45,52,54,0.07)', offsetX: 0, offsetY: 2 })
        }

        // 服药提醒
        ListItem() {
          Column({ space: 8 }) {
            Row({ space: 8 }) {
              Text('💊 服药提醒')
                .fontSize(14)
                .fontWeight(FontWeight.Bold)
                .fontColor(Theme.TEXT)
                .layoutWeight(1)
              Button('📷 拍药盒')
                .height(28)
                .fontSize(11)
                .padding({ left: 10, right: 10 })
                .backgroundColor(Theme.BRAND)
                .fontColor('#FFFFFF')
                .onClick(() => {
                  this.scanMed();
                })
            }
            .width('100%')
            ForEach(this.meds, (m: MedItem) => {
              Row({ space: 8 }) {
                Column({ space: 2 }) {
                  Text(m.name)
                    .fontSize(13)
                    .fontColor(Theme.TEXT)
                  Text(`${this.memberName(m.deviceId)} · ${m.times.join(' / ')}`)
                    .fontSize(10)
                    .fontColor(Theme.TEXT2)
                }
                .alignItems(HorizontalAlign.Start)
                .layoutWeight(1)
                Button('删')
                  .height(26)
                  .fontSize(11)
                  .padding({ left: 8, right: 8 })
                  .backgroundColor('#FCEBEB')
                  .fontColor('#A32D2D')
                  .onClick(() => {
                    this.removeMed(m.id);
                  })
              }
              .width('100%')
              .padding(8)
              .borderRadius(10)
              .backgroundColor('rgba(0,0,0,0.02)')
            }, (m: MedItem) => m.id)
            Row({ space: 8 }) {
              TextInput({ text: this.medName, placeholder: '药名' })
                .width(100)
                .height(38)
                .fontSize(13)
                .onChange((value: string) => {
                  this.medName = value;
                })
              TextInput({ text: this.medTimes, placeholder: '08:00,20:00' })
                .layoutWeight(1)
                .height(38)
                .fontSize(13)
                .onChange((value: string) => {
                  this.medTimes = value;
                })
              Button('设置')
                .height(38)
                .fontSize(13)
                .padding({ left: 14, right: 14 })
                .backgroundColor('#D85A30')
                .onClick(() => {
                  this.addMed();
                })
            }
            .width('100%')
          }
          .width('100%')
          .padding(14)
          .borderRadius(14)
          .backgroundColor('#FFFFFF')
          .shadow({ radius: 10, color: 'rgba(45,52,54,0.07)', offsetX: 0, offsetY: 2 })
        }

        // 智能快递
        ListItem() {
          Column({ space: 8 }) {
            Row({ space: 8 }) {
              Text('📦 智能快递')
                .fontSize(14)
                .fontWeight(FontWeight.Bold)
                .fontColor('#252A31')
                .layoutWeight(1)
              Text(`${this.pendingParcels().length} 待取件`)
                .fontSize(10)
                .fontColor(Theme.BRAND)
            }
            .width('100%')

            Button('📷 扫描识别快递 (截图/面单)')
              .width('100%')
              .height(38)
              .fontSize(13)
              .backgroundColor(Theme.BRAND)
              .fontColor('#FFFFFF')
              .onClick(() => {
                this.scanParcel();
              })

            // 识别结果确认表单
            if (this.showParseForm) {
              Column({ space: 6 }) {
                Text('识别结果 (可修改)')
                  .fontSize(11)
                  .fontColor(Theme.TEXT2)
                  .width('100%')
                Row({ space: 6 }) {
                  TextInput({ text: this.parsePickup, placeholder: '取件码' })
                    .layoutWeight(1)
                    .height(36)
                    .fontSize(13)
                    .onChange((v: string) => {
                      this.parsePickup = v;
                    })
                  TextInput({ text: this.parseStation, placeholder: '驿站/地点' })
                    .layoutWeight(1)
                    .height(36)
                    .fontSize(13)
                    .onChange((v: string) => {
                      this.parseStation = v;
                    })
                }
                .width('100%')
                Row({ space: 6 }) {
                  TextInput({ text: this.parseTracking, placeholder: '单号, 或粘贴整条取件短信自动识别' })
                    .layoutWeight(1)
                    .height(36)
                    .fontSize(12)
                    .onChange((v: string) => {
                      this.parseTracking = v;
                      // 粘贴长文本(整条短信) -> 自动拆单号/取件码/驿站
                      if (v.length > 18 && /取件码|驿站|快递|取件/.test(v)) {
                        this.parsePastedText(v);
                      }
                    })
                }
                .width('100%')
                Row({ space: 6 }) {
                  TextInput({ text: this.parseCompany, placeholder: '快递公司' })
                    .layoutWeight(1)
                    .height(36)
                    .fontSize(13)
                    .onChange((v: string) => {
                      this.parseCompany = v;
                    })
                  Button('确认录入')
                    .height(36)
                    .fontSize(13)
                    .padding({ left: 14, right: 14 })
                    .backgroundColor(Theme.SAFE)
                    .fontColor('#FFFFFF')
                    .onClick(() => {
                      this.confirmParcel();
                    })
                }
                .width('100%')
              }
              .width('100%')
              .padding(10)
              .borderRadius(12)
              .backgroundColor('#F2F8FF')
            }

            // 待取件 (空态引导)
            if (this.pendingParcels().length === 0) {
              Column({ space: 4 }) {
                Text('📭 暂无待取快递')
                  .fontSize(12)
                  .fontColor(Theme.TEXT2)
                Text('点右上「📷 扫描识别快递」, 拍一张取件通知即可自动录入')
                  .fontSize(10)
                  .fontColor(Theme.TEXT2)
                  .textAlign(TextAlign.Center)
              }
              .width('100%')
              .padding({ top: 8, bottom: 4 })
            }
            ForEach(this.pendingParcels(), (p: ParcelItem) => {
              Column({ space: 6 }) {
                Row({ space: 8 }) {
                  Column({ space: 2 }) {
                    Text(p.pickupCode)
                      .fontSize(24)
                      .fontWeight(FontWeight.Bold)
                      .fontColor('#252A31')
                    Text((p.station.length > 0 ? p.station : '未知驿站') +
                      (p.company.length > 0 ? ' · ' + p.company : ''))
                      .fontSize(11)
                      .fontColor(Theme.TEXT2)
                      .maxLines(1)
                  }
                  .alignItems(HorizontalAlign.Start)
                  .layoutWeight(1)
                  Text('待取件')
                    .fontSize(10)
                    .fontColor(Theme.WARN)
                    .padding({ left: 8, right: 8, top: 2, bottom: 2 })
                    .borderRadius(8)
                    .backgroundColor('#FFF6E8')
                }
                .width('100%')
                if (p.lastTrack.length > 0) {
                  Text('🚚 ' + p.lastTrack)
                    .fontSize(10)
                    .fontColor(Theme.TEXT2)
                    .maxLines(2)
                    .textOverflow({ overflow: TextOverflow.Ellipsis })
                    .width('100%')
                }
                Row({ space: 8 }) {
                  Text('来源: ' + p.source)
                    .fontSize(10)
                    .fontColor(Theme.TEXT2)
                    .layoutWeight(1)
                  Button('刷新物流')
                    .height(28)
                    .fontSize(11)
                    .padding({ left: 8, right: 8 })
                    .backgroundColor('#E6F1FB')
                    .fontColor(Theme.BRAND)
                    .onClick(() => {
                      CloudSync.queryParcel(this.familyCode, p.id, (msg: string) => {
                        this.cloudStatus = msg;
                      }).then(() => {
                        this.refreshAll();
                      });
                    })
                  Button('已取件')
                    .height(28)
                    .fontSize(11)
                    .padding({ left: 10, right: 10 })
                    .backgroundColor('#E1F5EE')
                    .fontColor(Theme.SAFE)
                    .onClick(() => {
                      this.pickParcel(p.id);
                    })
                  Button('删')
                    .height(28)
                    .fontSize(11)
                    .padding({ left: 8, right: 8 })
                    .backgroundColor('#FCEBEB')
                    .fontColor(Theme.DANGER)
                    .onClick(() => {
                      this.removeParcel(p.id);
                    })
                }
                .width('100%')
              }
              .width('100%')
              .padding(10)
              .borderRadius(12)
              .border({ width: 0.5, color: Theme.DIVIDER })
            }, (p: ParcelItem) => `${p.id}-${p.status}`)

            // 已取件
            if (this.pickedParcels().length > 0) {
              Text('✅ 已取件 (' + this.pickedParcels().length + ')')
                .fontSize(11)
                .fontColor(Theme.SAFE)
                .width('100%')
              ForEach(this.pickedParcels(), (p: ParcelItem) => {
                Row({ space: 8 }) {
                  Text('✓')
                    .fontSize(12)
                    .fontColor(Theme.SAFE)
                  Text(p.pickupCode + (p.station.length > 0 ? ' @' + p.station : ''))
                    .fontSize(11)
                    .fontColor(Theme.TEXT2)
                    .layoutWeight(1)
                    .maxLines(1)
                }
                .width('100%')
              }, (p: ParcelItem) => `${p.id}-picked`)
            }
          }
          .width('100%')
          .padding(14)
          .borderRadius(14)
          .backgroundColor('#FFFFFF')
          .shadow({ radius: 10, color: 'rgba(45,52,54,0.07)', offsetX: 0, offsetY: 2 })
        }

        }
        if (this.mode === 'items') {
        // 物品保质期
        ListItem() {
          Column({ space: 8 }) {
            Row({ space: 8 }) {
              Text('📦 物品保质期')
                .fontSize(14)
                .fontWeight(FontWeight.Bold)
                .fontColor(Theme.TEXT)
                .layoutWeight(1)
              Button('📷 扫条形码')
                .height(28)
                .fontSize(11)
                .padding({ left: 10, right: 10 })
                .backgroundColor(Theme.BRAND)
                .fontColor('#FFFFFF')
                .onClick(() => {
                  this.scanBarcodeItem();
                })
              Button('扫描小票')
                .height(28)
                .fontSize(11)
                .padding({ left: 10, right: 10 })
                .backgroundColor('#E6F1FB')
                .fontColor(Theme.BRAND)
                .onClick(() => {
                  this.scanItem();
                })
            }
            .width('100%')
            ForEach(this.items, (it: ItemInfo) => {
              Row({ space: 8 }) {
                Column({ space: 2 }) {
                  Text(it.name)
                    .fontSize(13)
                    .fontColor(Theme.TEXT)
                  Text('到期: ' + it.expireDate + (it.barcode.length > 0 ? ' · 条码 ' + it.barcode : ''))
                    .fontSize(10)
                    .fontColor(Theme.TEXT2)
                }
                .alignItems(HorizontalAlign.Start)
                .layoutWeight(1)
                Text(this.daysToExpire(it.expireDate) < 0 ? '已过期' : `${this.daysToExpire(it.expireDate)}天`)
                  .fontSize(11)
                  .fontColor(this.daysToExpire(it.expireDate) <= 7 ? '#D85A30' : Theme.TEXT2)
                  .padding({ left: 8, right: 8, top: 3, bottom: 3 })
                  .borderRadius(10)
                  .backgroundColor(this.daysToExpire(it.expireDate) <= 7 ? '#FAECE7' : '#EDEFF3')
                Button('删')
                  .height(26)
                  .fontSize(11)
                  .padding({ left: 8, right: 8 })
                  .backgroundColor('#FCEBEB')
                  .fontColor('#A32D2D')
                  .onClick(() => {
                    this.removeKB(it.id);
                  })
              }
              .width('100%')
              .padding(8)
              .borderRadius(10)
              .backgroundColor('rgba(0,0,0,0.02)')
            }, (it: ItemInfo) => `${it.id}-${it.expireDate}`)
            Row({ space: 8 }) {
              TextInput({ text: this.itemName, placeholder: '物品名' })
                .layoutWeight(1)
                .height(38)
                .fontSize(13)
                .onChange((value: string) => {
                  this.itemName = value;
                })
              TextInput({ text: this.itemExpire, placeholder: '到期 2026-12-20' })
                .layoutWeight(1)
                .height(38)
                .fontSize(13)
                .onChange((value: string) => {
                  this.itemExpire = value;
                })
              Button('添加')
                .height(38)
                .fontSize(13)
                .padding({ left: 14, right: 14 })
                .backgroundColor('#B85450')
                .onClick(() => {
                  if (this.itemName.trim().length === 0 || this.itemExpire.trim().length === 0) {
                    this.cloudStatus = '名称和到期日都要填';
                    return;
                  }
                  CloudSync.addItem(this.familyCode, this.myDeviceId, this.myNickname,
                    this.itemName.trim(), this.itemExpire.trim(), this.parseBarcode, (msg: string) => {
                      this.cloudStatus = msg;
                    }).then(() => {
                    this.itemName = '';
                    this.itemExpire = '';
                    return this.refreshAll();
                  });
                })
            }
            .width('100%')
          }
          .width('100%')
          .padding(14)
          .borderRadius(14)
          .backgroundColor('#FFFFFF')
          .shadow({ radius: 10, color: 'rgba(45,52,54,0.07)', offsetX: 0, offsetY: 2 })
        }

        // 智能家居 (模拟)
        ListItem() {
          Column({ space: 8 }) {
            Row({ space: 8 }) {
              Text('🏠 智能家居 (模拟设备)')
                .fontSize(14)
                .fontWeight(FontWeight.Bold)
                .fontColor(Theme.TEXT)
                .layoutWeight(1)
            }
            .width('100%')

            ForEach(this.iotDevices, (d: IotDevice) => {
              Row({ space: 8 }) {
                Text(d.name)
                  .fontSize(13)
                  .fontColor(Theme.TEXT)
                  .layoutWeight(1)
                Text(d.on ? '开' : '关')
                  .fontSize(11)
                  .fontColor(d.on ? '#B85450' : Theme.TEXT2)
                Toggle({ type: ToggleType.Switch, isOn: d.on })
                  .selectedColor('#B85450')
                  .onChange((on: boolean) => {
                    this.onIotToggle(d.id, on);
                  })
              }
              .width('100%')
              .padding({ top: 4, bottom: 4 })
            }, (d: IotDevice) => `${d.id}-${d.on}`)

            Divider().strokeWidth(0.5).color('#E7EBF0')

            Text('⚡ 自动化 (围栏联动)')
              .fontSize(12)
              .fontWeight(FontWeight.Medium)
              .fontColor(Theme.TEXT)
            Row({ space: 8 }) {
              Text('到家自动打开:')
                .fontSize(12)
                .fontColor(Theme.TEXT)
              Button(this.iotLabel(this.arriveIdx))
                .height(30)
                .fontSize(12)
                .padding({ left: 10, right: 10 })
                .backgroundColor('#E6F1FB')
                .fontColor('#185FA5')
                .onClick(() => {
                  this.arriveIdx += 1;
                })
              Button('设定')
                .height(30)
                .fontSize(12)
                .padding({ left: 10, right: 10 })
                .backgroundColor('#185FA5')
                .fontColor('#FFFFFF')
                .onClick(() => {
                  this.setArriveRule();
                })
            }
            .width('100%')
            Row({ space: 8 }) {
              Text('全家外出打开:')
                .fontSize(12)
                .fontColor(Theme.TEXT)
              Button(this.iotLabel(this.leaveIdx))
                .height(30)
                .fontSize(12)
                .padding({ left: 10, right: 10 })
                .backgroundColor('#E6F1FB')
                .fontColor('#185FA5')
                .onClick(() => {
                  this.leaveIdx += 1;
                })
              Button('设定')
                .height(30)
                .fontSize(12)
                .padding({ left: 10, right: 10 })
                .backgroundColor('#185FA5')
                .fontColor('#FFFFFF')
                .onClick(() => {
                  this.setLeaveRule();
                })
            }
            .width('100%')
          }
          .width('100%')
          .padding(14)
          .borderRadius(14)
          .backgroundColor('#FFFFFF')
          .shadow({ radius: 10, color: 'rgba(45,52,54,0.07)', offsetX: 0, offsetY: 2 })
        }

        }
        if (this.mode !== 'items') {
        // 喝水提醒 + AI 每日计划
        ListItem() {
          Column({ space: 8 }) {
            Row({ space: 8 }) {
              Text('💧 喝水提醒 (每 60 分钟)')
                .fontSize(14)
                .fontWeight(FontWeight.Bold)
                .fontColor(Theme.TEXT)
                .layoutWeight(1)
              Toggle({ type: ToggleType.Switch, isOn: this.waterOn })
                .selectedColor('#1D9E75')
                .onChange((on: boolean) => {
                  this.onWaterToggle(on);
                })
            }
            .width('100%')

            Column({ space: 6 }) {
              Row({ space: 8 }) {
                Text('🗓️ AI 今日家庭计划 · 事务建议')
                  .fontSize(14)
                  .fontWeight(FontWeight.Bold)
                  .fontColor(Theme.TEXT)
                  .layoutWeight(1)
                Button('立即生成')
                  .height(28)
                  .fontSize(11)
                  .padding({ left: 10, right: 10 })
                  .backgroundColor('#6B5BD9')
                  .fontColor('#FFFFFF')
                  .onClick(() => {
                    this.genPlan();
                  })
              }
              .width('100%')

              if (this.plans.length > 0) {
                Text(this.plans[0].text)
                  .fontSize(12)
                  .fontColor(Theme.TEXT)
                  .width('100%')
              } else {
                Text('点击"立即生成", AI 将根据待办任务与家人情境生成今日计划')
                  .fontSize(11)
                  .fontColor(Theme.TEXT2)
              }
            }
            .width('100%')
            .padding(10)
            .borderRadius(10)
            .backgroundColor('rgba(107,91,217,0.05)')
          }
          .width('100%')
          .padding(14)
          .borderRadius(14)
          .backgroundColor('#FFFFFF')
          .shadow({ radius: 10, color: 'rgba(45,52,54,0.07)', offsetX: 0, offsetY: 2 })
        }

        }
        if (this.mode === 'items') {
        // 家庭知识库
        ListItem() {
          Column({ space: 8 }) {
            Text('📖 家庭知识库 (频道问小助手即可查询)')
              .fontSize(14)
              .fontWeight(FontWeight.Bold)
              .fontColor(Theme.TEXT)
              .width('100%')
            ForEach(this.kbItems, (k: KBItem) => {
              Row({ space: 8 }) {
                Column({ space: 2 }) {
                  Text(k.title)
                    .fontSize(13)
                    .fontWeight(FontWeight.Medium)
                    .fontColor(Theme.TEXT)
                  Text(k.content)
                    .fontSize(11)
                    .fontColor(Theme.TEXT2)
                    .maxLines(1)
                    .textOverflow({ overflow: TextOverflow.Ellipsis })
                }
                .alignItems(HorizontalAlign.Start)
                .layoutWeight(1)
                Button('删')
                  .height(26)
                  .fontSize(11)
                  .padding({ left: 8, right: 8 })
                  .backgroundColor('#FCEBEB')
                  .fontColor('#A32D2D')
                  .onClick(() => {
                    this.removeKB(k.id);
                  })
              }
              .width('100%')
              .padding(8)
              .borderRadius(10)
              .backgroundColor('rgba(0,0,0,0.02)')
            }, (k: KBItem) => k.id)
            Row({ space: 8 }) {
              TextInput({ text: this.kbTitle, placeholder: '标题, 如: WiFi密码' })
                .layoutWeight(1)
                .height(38)
                .fontSize(13)
                .onChange((value: string) => {
                  this.kbTitle = value;
                })
              Button('存入')
                .height(38)
                .fontSize(13)
                .padding({ left: 14, right: 14 })
                .backgroundColor('#0F6E56')
                .onClick(() => {
                  this.addKB();
                })
            }
            .width('100%')
            Row({ space: 8 }) {
              Button('📷 扫描录入(OCR)')
                .height(38)
                .fontSize(13)
                .padding({ left: 12, right: 12 })
                .backgroundColor('#6B5BD9')
                .fontColor('#FFFFFF')
                .onClick(() => {
                  this.scanToKB();
                })
              TextInput({ text: this.kbContent, placeholder: '内容, 如: 密码 88886666' })
                .layoutWeight(1)
                .height(38)
                .fontSize(13)
                .onChange((value: string) => {
                  this.kbContent = value;
                })
            }
            .width('100%')
          }
          .width('100%')
          .padding(14)
          .borderRadius(14)
          .backgroundColor('#FFFFFF')
          .shadow({ radius: 10, color: 'rgba(45,52,54,0.07)', offsetX: 0, offsetY: 2 })
        }
        }
      }
      .layoutWeight(1)
      .width('100%')
      .padding({ left: 12, right: 12, top: 10 })
    }
    .width('100%')
    .height('100%')
    .backgroundColor('#F5F7FA')
  }
}

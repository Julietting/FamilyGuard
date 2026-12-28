// 日报轨迹视图: 每个家庭成员的当日活动统计 + 轨迹时间轴回放
// 数据来源: 服务器 /report (距离/活动时长/常去地点) 与 /history (轨迹点)

import { common } from '@kit.AbilityKit';
import { DeviceStatusData, ReportData, HistoryPoint, PlaceCount, StoryInfo, StaySeg } from '../model/CloudModels';
import { Theme } from '../model/Theme';
import { CloudSync } from '../service/CloudSync';
import { StatusStore } from '../service/StatusStore';

@Component
export struct ReportView {
  // 嵌入模式: 由家人动态页传入目标成员, 直接显示其日报(点返回时回调 onBack)
  @Prop targetDeviceId: string = '';
  @Prop targetNickname: string = '';
  onBack: (() => void) | null = null;
  @State members: DeviceStatusData[] = [];
  @State selectedDeviceId: string = '';
  @State selectedNickname: string = '';
  @State report: ReportData | null = null;
  @State history: HistoryPoint[] = [];
  @State story: StoryInfo | null = null;
  @State loading: boolean = false;
  @State statusMsg: string = '';
  @State todayDate: string = '';
  private store: StatusStore = new StatusStore();
  private myDeviceId: string = '';
  private familyCode: string = '';

  aboutToAppear(): void {
    this.init();
  }

  private async init(): Promise<void> {
    const context = getContext(this) as common.UIAbilityContext;
    await this.store.init(context);
    this.myDeviceId = await this.store.getDeviceId();
    this.familyCode = await this.store.getFamilyCode();
    const now = new Date();
    this.todayDate = `${now.getFullYear()}-${(now.getMonth() + 1).toString().padStart(2, '0')}-${now.getDate().toString().padStart(2, '0')}`;
    if (this.familyCode.length > 0) {
      if (this.targetDeviceId.length > 0) {
        // 嵌入模式: 直接显示指定成员的日报
        this.selectedDeviceId = this.targetDeviceId;
        this.selectedNickname = this.targetNickname;
        this.loadReport();
      } else {
        this.loadMembers();
      }
    } else {
      this.statusMsg = '请先在"家人动态"页加入家庭';
    }
  }

  private loadMembers(): void {
    if (this.loading || this.familyCode.length === 0) {
      return;
    }
    this.loading = true;
    CloudSync.fetchSnapshot(this.familyCode).then((snap) => {
      this.members = snap.members;
      this.statusMsg = snap.members.length > 0 ? '' : '暂无成员数据';
    }).finally(() => {
      this.loading = false;
    });
  }

  private selectMember(member: DeviceStatusData): void {
    this.selectedDeviceId = member.deviceId;
    this.selectedNickname = member.nickname;
    this.loadReport();
  }

  private backToList(): void {
    this.report = null;
    this.history = [];
    if (this.targetDeviceId.length > 0) {
      // 嵌入模式: 通知父页面关闭覆盖层
      this.selectedDeviceId = '';
      if (this.onBack !== null) {
        this.onBack();
      }
      return;
    }
    this.selectedDeviceId = '';
    this.loadMembers();
  }

  private async loadReport(): Promise<void> {
    if (this.familyCode.length === 0 || this.selectedDeviceId.length === 0) {
      return;
    }
    this.loading = true;
    this.report = null;
    this.history = [];
    this.story = null;
    try {
      this.report = await CloudSync.fetchReport(
        this.familyCode, this.selectedDeviceId, this.todayDate, (msg: string) => {
          this.statusMsg = msg;
        });
      this.history = await CloudSync.fetchHistory(
        this.familyCode, this.selectedDeviceId, this.todayDate, (msg: string) => {
          this.statusMsg = msg;
        });
      this.story = await CloudSync.fetchStory(this.familyCode, this.selectedDeviceId);
    } finally {
      this.loading = false;
    }
  }

  private fmtDuration(sec: number): string {
    if (sec <= 0) {
      return '0 分钟';
    }
    const h = Math.floor(sec / 3600);
    const m = Math.round((sec % 3600) / 60);
    if (h > 0) {
      return `${h}小时${m}分钟`;
    }
    return `${m}分钟`;
  }

  private fmtDistance(m: number): string {
    if (m < 1000) {
      return `${m} 米`;
    }
    return `${(m / 1000).toFixed(1)} 公里`;
  }

  private fmtTime(ts: number): string {
    if (ts <= 0) {
      return '--';
    }
    const d = new Date(ts);
    return `${d.getHours().toString().padStart(2, '0')}:${d.getMinutes().toString().padStart(2, '0')}`;
  }

  private motionColor(motion: string): string {
    if (motion === '跑步') {
      return '#D85A30';
    }
    if (motion === '步行') {
      return '#1D9E75';
    }
    return '#5F5E5A';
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

  @Builder
  memberRow(member: DeviceStatusData) {
    Row({ space: 12 }) {
      Column() {
        Text(member.nickname.length > 0 ? member.nickname.substring(0, 1) : '?')
          .fontSize(16)
          .fontWeight(FontWeight.Bold)
          .fontColor('#FFFFFF')
      }
      .width(40)
      .height(40)
      .borderRadius(20)
      .backgroundColor(this.motionColor(member.motion))
      .justifyContent(FlexAlign.Center)

      Column() {
        Text(member.nickname)
          .fontSize(15)
          .fontWeight(FontWeight.Medium)
          .fontColor(Theme.TEXT)
        Text(this.motionEmoji(member.motion) + ' ' + member.motion)
          .fontSize(12)
          .fontColor(this.motionColor(member.motion))
          .margin({ top: 3 })
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start)

      Text(member.motion === '隐私模式' ? '隐私保护中' : '查看日报')
        .fontSize(13)
        .fontColor(member.motion === '隐私模式' ? Theme.TEXT2 : '#185FA5')
      Text('›')
        .fontSize(16)
        .fontWeight(FontWeight.Bold)
        .fontColor(member.motion === '隐私模式' ? Theme.TEXT2 : '#185FA5')
    }
    .width('100%')
    .padding(14)
    .borderRadius(14)
    .backgroundColor('#FFFFFF')
    .shadow({ radius: 10, color: 'rgba(45,52,54,0.07)', offsetX: 0, offsetY: 2 })
    .onClick(() => {
      if (member.motion !== '隐私模式') {
        this.selectMember(member);
      }
    })
  }

  @Builder
  reportDetail() {
    Column() {
      Row() {
        Button('< 返回')
          .height(30)
          .fontSize(13)
          .backgroundColor('#888888')
          .onClick(() => {
            this.backToList();
          })
        Text(`${this.selectedNickname} · ${this.todayDate}`)
          .fontSize(15)
          .fontWeight(FontWeight.Medium)
          .margin({ left: 10 })
          .layoutWeight(1)
        Button('刷新')
          .height(30)
          .fontSize(13)
          .padding({ left: 12, right: 12 })
          .backgroundColor('#185FA5')
          .onClick(() => {
            this.loadReport();
          })
      }
      .width('100%')
      .padding({ top: 8, bottom: 8 })

      if (this.loading) {
        Text('加载中…')
          .fontSize(13)
          .fontColor('#999999')
          .margin({ top: 40 })
      } else if (this.report !== null && this.report.points > 0) {
        // 日报统计卡
        Column() {
          Text('📊 今日活动统计')
            .fontSize(14)
            .fontWeight(FontWeight.Medium)
            .width('100%')

          Row() {
            this.statCell('移动距离', this.fmtDistance(this.report.distanceM))
            this.statCell('步行时长', this.fmtDuration(this.report.walkSec))
            this.statCell('跑步时长', this.fmtDuration(this.report.runSec))
          }
          .width('100%')
          .margin({ top: 10 })

          Row() {
            this.statCell('静止时长', this.fmtDuration(this.report.stillSec))
            this.statCell('轨迹点数', `${this.report.points} 个`)
            this.statCell('记录时段', `${this.fmtTime(this.report.startTs)}-${this.fmtTime(this.report.endTs)}`)
          }
          .width('100%')
          .margin({ top: 10 })

          if (this.report.places.length > 0) {
            Text('常去地点')
              .fontSize(14)
              .fontWeight(FontWeight.Medium)
              .width('100%')
              .margin({ top: 12 })
            ForEach(this.report.places, (p: PlaceCount, idx: number) => {
              Text(`${idx + 1}. ${p.address} (${p.count} 次)`)
                .fontSize(13)
                .fontColor('#555555')
                .width('100%')
                .margin({ top: 4 })
            }, (p: PlaceCount) => `${p.address}-${p.count}`)
          }
        }
        .padding(16)
        .borderRadius(14)
        .backgroundColor('#FFFFFF')
        .shadow({ radius: 12, color: 'rgba(45,52,54,0.08)', offsetX: 0, offsetY: 2 })
        .width('100%')

        // 今日活动解读卡 (停留段检测)
        if (this.story !== null) {
          Column({ space: 6 }) {
            Row({ space: 8 }) {
              Text('🧠 今日活动解读')
                .fontSize(14)
                .fontWeight(FontWeight.Bold)
                .fontColor(Theme.TEXT)
                .layoutWeight(1)
              Text(this.story.source === 'llm' ? 'AI 分析' : '行为检测')
                .fontSize(10)
                .fontColor('#6B5BD9')
                .padding({ left: 6, right: 6, top: 2, bottom: 2 })
                .borderRadius(8)
                .backgroundColor('rgba(107,91,217,0.10)')
            }
            .width('100%')
            if (this.story.stays.length > 0) {
              Column() {
                ForEach(this.story.stays, (seg: StaySeg, idx: number) => {
                  Row({ space: 10 }) {
                    Text(seg.enter + '-' + seg.leave)
                      .fontSize(11)
                      .fontColor('#858D98')
                      .width(100)
                    Column({ space: 2 }) {
                      Circle({ width: 8, height: 8 })
                        .fill('#1677D2')
                      if (idx < this.story!.stays.length - 1) {
                        Row()
                          .width(2)
                          .height(22)
                          .backgroundColor('#D8E4F0')
                          .margin({ left: 3 })
                      }
                    }
                    .width(14)
                    .alignItems(HorizontalAlign.Center)
                    Column({ space: 2 }) {
                      Row({ space: 6 }) {
                        Text(seg.act)
                          .fontSize(13)
                          .fontWeight(FontWeight.Medium)
                          .fontColor('#252A31')
                        Text('推测')
                          .fontSize(9)
                          .fontColor('#858D98')
                          .padding({ left: 5, right: 5, top: 1, bottom: 1 })
                          .borderRadius(6)
                          .backgroundColor('#EDEFF3')
                      }
                      Text(seg.place + ' · ' + seg.min + ' 分钟')
                        .fontSize(11)
                        .fontColor('#858D98')
                    }
                    .alignItems(HorizontalAlign.Start)
                    .layoutWeight(1)
                  }
                  .width('100%')
                  .padding({ top: 3, bottom: 3 })
                }, (seg: StaySeg) => `${seg.enter}-${seg.leave}`)
              }
              .width('100%')
            } else {
              ForEach(this.story.text.split('\n'), (line: string) => {
                Text(line)
                  .fontSize(12)
                  .fontColor(Theme.TEXT)
                  .width('100%')
              }, (line: string, idx: number) => `${idx}-${line}`)
            }
          }
          .width('100%')
          .padding(14)
          .borderRadius(14)
          .backgroundColor('#FFFFFF')
          .shadow({ radius: 12, color: 'rgba(45,52,54,0.08)', offsetX: 0, offsetY: 2 })
          .width('100%')
          .margin({ top: 14 })
        }

        // 轨迹时间轴
        Text(`📍 今日轨迹 (${this.history.length} 点)`)
          .fontSize(14)
          .fontWeight(FontWeight.Medium)
          .width('100%')
          .margin({ top: 14, bottom: 4 })

        List({ space: 6 }) {
          Repeat<HistoryPoint>(this.history)
            .each((point: RepeatItem<HistoryPoint>) => {
              ListItem() {
                Row() {
                  Text(this.fmtTime(point.item.ts))
                    .fontSize(12)
                    .fontColor('#999999')
                    .width(44)
                  Text(point.item.motion)
                    .fontSize(12)
                    .fontColor(this.motionColor(point.item.motion))
                    .width(40)
                  Text(point.item.address.length > 0 ? point.item.address :
                    `${point.item.lat.toFixed(4)}, ${point.item.lng.toFixed(4)}`)
                    .fontSize(13)
                    .fontColor('#333333')
                    .layoutWeight(1)
                    .maxLines(1)
                    .textOverflow({ overflow: TextOverflow.Ellipsis })
                }
                .width('100%')
                .padding({ top: 6, bottom: 6, left: 8, right: 8 })
                .borderRadius(8)
                .backgroundColor('#FAFBFC')
              }
            })
            .key((p: HistoryPoint) => `${p.ts}-${p.lat}`)
            .virtualScroll()
        }
        .width('100%')
        .layoutWeight(1)
      } else {
        Column() {
          Text('该成员今日暂无轨迹数据')
            .fontSize(14)
            .fontColor('#999999')
          Text('开启监控并上报位置后, 这里会出现活动统计和轨迹')
            .fontSize(12)
            .fontColor('#BBBBBB')
            .margin({ top: 8 })
        }
        .width('100%')
        .margin({ top: 60 })
      }
    }
    .width('100%')
    .height('100%')
  }

  @Builder
  statCell(label: string, value: string) {
    Column() {
      Text(label)
        .fontSize(11)
        .fontColor(Theme.TEXT2)
      Text(value)
        .fontSize(14)
        .fontWeight(FontWeight.Medium)
        .fontColor(Theme.TEXT)
        .margin({ top: 3 })
        .maxLines(1)
    }
    .layoutWeight(1)
    .alignItems(HorizontalAlign.Center)
  }

  @Builder
  memberList() {
    Column() {
      Row() {
        Text('📈 家庭成员日报')
          .fontSize(16)
          .fontWeight(FontWeight.Medium)
          .layoutWeight(1)
        Button('刷新')
          .height(30)
          .fontSize(13)
          .padding({ left: 12, right: 12 })
          .backgroundColor('#185FA5')
          .onClick(() => {
            this.loadMembers();
          })
      }
      .width('100%')
      .padding({ top: 8, bottom: 8 })

      Text(this.statusMsg.length > 0 ? this.statusMsg : `日期: ${this.todayDate}`)
        .fontSize(12)
        .fontColor('#999999')
        .width('100%')
        .margin({ bottom: 6 })

      if (this.members.length === 0 && !this.loading) {
        Text('暂无成员数据')
          .fontSize(14)
          .fontColor('#999999')
          .margin({ top: 60 })
      } else {
        List({ space: 10 }) {
          ForEach(this.members, (member: DeviceStatusData) => {
            ListItem() {
              this.memberRow(member)
            }
          }, (member: DeviceStatusData) => `${member.deviceId}-${member.timestamp}`)
        }
        .width('100%')
        .layoutWeight(1)
      }
    }
    .width('100%')
    .height('100%')
  }

  build() {
    Column() {
      if (this.selectedDeviceId.length > 0) {
        this.reportDetail()
      } else {
        this.memberList()
      }
    }
    .padding({ left: 16, right: 16, bottom: 12 })
    .width('100%')
    .height('100%')
    .backgroundColor('#F2F4F7')
  }
}

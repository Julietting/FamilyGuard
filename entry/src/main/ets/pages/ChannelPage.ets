// 家庭频道: 家人互相留言 / 报平安
// 消息流(自己右对齐蓝色气泡, 家人左对齐白色) + 底部输入框发送
// 数据: CloudSync.fetchMessages/sendMessage, 10 秒轮询 + 发送后立即刷新

import { common } from '@kit.AbilityKit';
import { ChannelMessage } from '../model/CloudModels';
import { CloudSync } from '../service/CloudSync';
import { Theme } from '../model/Theme';
import { StatusStore } from '../service/StatusStore';

const POLL_INTERVAL_MS = 10000;

@Component
export struct ChannelView {
  onBack: () => void = () => {};
  @State familyCode: string = '';
  @State messages: ChannelMessage[] = [];
  @State myDeviceId: string = '';
  @State myNickname: string = '我';
  @State inputText: string = '';
  @State sending: boolean = false;
  @State cloudStatus: string = '尚未加载';
  private store: StatusStore = new StatusStore();
  private pollTimer: number = -1;
  private scroller: Scroller = new Scroller();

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
    if (this.familyCode.length > 0) {
      await this.fetchMessages();
      this.pollTimer = setInterval(() => {
        this.fetchMessages();
      }, POLL_INTERVAL_MS);
    } else {
      this.cloudStatus = '未加入任何家庭';
    }
  }

  private async fetchMessages(): Promise<void> {
    const list = await CloudSync.fetchMessages(this.familyCode, (msg: string) => {
      this.cloudStatus = msg;
    });
    const prevCount = this.messages.length;
    this.messages = list;
    this.cloudStatus = `家庭频道 · ${this.familyCode}`;
    if (list.length !== prevCount) {
      // 新消息到达: 滚到底部
      setTimeout(() => {
        this.scroller.scrollEdge(Edge.Bottom);
      }, 100);
    }
  }

  private async send(): Promise<void> {
    const text = this.inputText.trim();
    if (text.length === 0 || this.sending || this.familyCode.length === 0) {
      return;
    }
    this.sending = true;
    const msg = await CloudSync.sendMessage(this.familyCode, this.myDeviceId,
      this.myNickname, text, (msg: string) => {
        this.cloudStatus = `发送失败: ${msg}`;
      });
    this.sending = false;
    if (msg !== null) {
      this.inputText = '';
      await this.fetchMessages();
    }
  }

  private formatTime(ts: number): string {
    if (ts <= 0) {
      return '';
    }
    const d = new Date(ts);
    const hh = d.getHours().toString().padStart(2, '0');
    const mm = d.getMinutes().toString().padStart(2, '0');
    return `${hh}:${mm}`;
  }

  build() {
    Column() {
      // 渐变头部
      Row({ space: 10 }) {
        Text('💬')
          .fontSize(22)
        Column({ space: 2 }) {
          Text('家庭频道')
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
            this.fetchMessages();
          })
      }
      .width('100%')
      .padding({ left: 16, right: 16, top: 12, bottom: 14 })
      .linearGradient({
        angle: 135,
        colors: [['#2878E8', 0.0], ['#4D96F0', 1.0]]
      })

      if (this.familyCode.length === 0) {
        // 未绑定家庭
        Column() {
          Text('💬')
            .fontSize(40)
          Text('加入家庭后开启频道')
            .fontSize(16)
            .fontWeight(FontWeight.Medium)
            .margin({ top: 10 })
          Text('在"我的状态"页创建/加入家庭, 即可与家人互相留言、随时报平安')
            .fontSize(12)
            .fontColor('#999999')
            .textAlign(TextAlign.Center)
            .margin({ top: 6 })
            .padding({ left: 24, right: 24 })
        }
        .width('100%')
        .layoutWeight(1)
        .justifyContent(FlexAlign.Center)
      } else if (this.messages.length === 0) {
        // 空频道
        Column() {
          Text('🕊️')
            .fontSize(40)
          Text('还没有留言')
            .fontSize(15)
            .fontColor(Theme.TEXT2)
            .margin({ top: 10 })
          Text('发一条"我到学校了"向家人报个平安吧')
            .fontSize(12)
            .fontColor(Theme.TEXT2)
            .margin({ top: 4 })
        }
        .width('100%')
        .layoutWeight(1)
        .justifyContent(FlexAlign.Center)
      } else {
        // 消息流
        List({ scroller: this.scroller, space: 10 }) {
          ForEach(this.messages, (m: ChannelMessage) => {
            ListItem() {
              if (m.deviceId === 'fg-family-bot') {
                this.botCard(m)
              } else {
                Row() {
                  if (m.deviceId === this.myDeviceId) {
                    Blank()
                    this.bubble(m, true)
                  } else {
                    this.bubble(m, false)
                    Blank()
                  }
                }
                .width('100%')
              }
            }
          }, (m: ChannelMessage) => m.id)
        }
        .layoutWeight(1)
        .width('100%')
        .padding({ left: 12, right: 12, top: 8 })
      }

      // 底部输入条 (绑定后才显示)
      if (this.familyCode.length > 0) {
        Row({ space: 8 }) {
          TextInput({ text: this.inputText, placeholder: '给家人捎句话…' })
            .layoutWeight(1)
            .height(42)
            .fontSize(14)
            .backgroundColor('#FFFFFF')
            .borderRadius(21)
            .onChange((value: string) => {
              this.inputText = value;
            })
            .onSubmit(() => {
              this.send();
            })
          Button(this.sending ? '…' : '发送')
            .height(42)
            .fontSize(14)
            .padding({ left: 16, right: 16 })
            .backgroundColor(this.sending ? '#B9BFC8' : '#185FA5')
            .borderRadius(21)
            .enabled(!this.sending)
            .onClick(() => {
              this.send();
            })
        }
        .width('100%')
        .padding({ left: 12, right: 12, top: 8, bottom: 10 })
        .backgroundColor('#F5F7FA')
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor('#F5F7FA')
  }

  // AI 小助手消息: 独立卡片(非普通气泡)
  @Builder
  botCard(m: ChannelMessage) {
    Column({ space: 8 }) {
      Row({ space: 8 }) {
        Column() {
          Text('🤖')
            .fontSize(16)
        }
        .width(32)
        .height(32)
        .borderRadius(10)
        .backgroundColor(this.isAiAnalysis(m.text) ? '#F0EDFF' : '#EAF1FB')
        .justifyContent(FlexAlign.Center)

        Text('守护小助手')
          .fontSize(12)
          .fontWeight(FontWeight.Medium)
          .fontColor(Theme.BRAND)

        if (this.isAiAnalysis(m.text)) {
          Text('AI 分析')
            .fontSize(9)
            .fontColor('#6B5BD9')
            .padding({ left: 6, right: 6, top: 1, bottom: 1 })
            .borderRadius(6)
            .backgroundColor('#F0EDFF')
        }
        Blank()
        Text(this.formatTime(m.ts))
          .fontSize(10)
          .fontColor(Theme.TEXT2)
      }
      .width('100%')

      Text(m.text)
        .fontSize(13)
        .fontColor(Theme.TEXT)
        .lineHeight(20)
        .width('100%')
    }
    .width('100%')
    .padding(12)
    .borderRadius(16)
    .backgroundColor(this.isAiAnalysis(m.text) ? '#FAF9FF' : '#F2F6FD')
    .border({ width: 0.5, color: this.isAiAnalysis(m.text) ? '#E4E0FA' : '#DCE8F8' })
  }

  private isAiAnalysis(text: string): boolean {
    return text.includes('AI 日程分析') || text.includes('AI 今日') || text.includes('AI 家庭洞察');
  }

  // 消息气泡: mine=true 自己(右对齐蓝底白字), false 家人(左对齐白底)
  @Builder
  bubble(m: ChannelMessage, mine: boolean) {
    Column({ space: 3 }) {
      Text(mine ? '我' : m.nickname)
        .fontSize(10)
        .fontColor(mine ? 'rgba(255,255,255,0.8)' : Theme.TEXT2)
      Text(m.text)
        .fontSize(14)
        .fontColor(mine ? '#FFFFFF' : Theme.TEXT)
      Text(this.formatTime(m.ts))
        .fontSize(9)
        .fontColor(mine ? 'rgba(255,255,255,0.6)' : '#C3C9D1')
    }
    .alignItems(mine ? HorizontalAlign.End : HorizontalAlign.Start)
    .constraintSize({ maxWidth: '72%' })
    .padding({ left: 12, right: 12, top: 8, bottom: 8 })
    .borderRadius({
      topLeft: 14,
      topRight: 14,
      bottomLeft: mine ? 14 : 4,
      bottomRight: mine ? 4 : 14
    })
    .backgroundColor(mine ? '#185FA5' : '#FFFFFF')
    .shadow({ radius: 6, color: 'rgba(45,52,54,0.06)', offsetX: 0, offsetY: 1 })
  }
}

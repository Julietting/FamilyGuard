// 作息: 习惯学习引擎展示
// 每成员作息模型卡(家/常去地点/距离基线/24小时活跃热力) + 今日偏离 + AI 日程分析
// 数据: CloudSync.fetchRoutine/fetchAiAnalysis, 10 秒轮询; 分析由服务器每日 21 点自动生成

import { common } from '@kit.AbilityKit';
import { RoutineMember, AiAnalysisItem, ContextInfo, TrendsMember, TrendWeek } from '../model/CloudModels';
import { CloudSync } from '../service/CloudSync';
import { Theme } from '../model/Theme';
import { textToSpeech } from '@kit.CoreSpeechKit';
import { StatusStore } from '../service/StatusStore';

const POLL_INTERVAL_MS = 10000;

@Component
export struct RoutineView {
  onBack: () => void = () => {};
  @State familyCode: string = '';
  private ttsEngine: textToSpeech.TextToSpeechEngine | null = null;
  @State members: RoutineMember[] = [];
  @State myContext: ContextInfo | null = null;
  @State trends: TrendsMember[] = [];
  @State myDeviceId: string = '';
  @State analyses: AiAnalysisItem[] = [];
  @State cloudStatus: string = '自动学习中';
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

  // 语音播报最新 AI 分析
  private async speakAi(): Promise<void> {
    const latest = this.analyses.length > 0 ? this.analyses[0].text : '';
    if (latest.length === 0) {
      return;
    }
    try {
      if (this.ttsEngine === null) {
        const params: textToSpeech.CreateEngineParams = {
          language: 'zh-CN',
          person: 13,
          online: 1
        };
        this.ttsEngine = await textToSpeech.createEngine(params);
      }
      this.ttsEngine.speak(latest.slice(0, 200), { requestId: 'fgtts' + Date.now() });
    } catch (err) {
      this.cloudStatus = '语音播报不可用: ' + (err as Error).message.slice(0, 30);
    }
  }

  private async initIdentity(): Promise<void> {
    const context = getContext(this) as common.UIAbilityContext;
    await this.store.init(context);
    this.myDeviceId = await this.store.getDeviceId();
    let code = await this.store.getFamilyCode();
    if (code.length === 0) {
      const deviceId = this.myDeviceId;
      code = await CloudSync.fetchFamilyCode(deviceId);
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
    this.members = await CloudSync.fetchRoutine(this.familyCode, (msg: string) => {
      this.cloudStatus = msg;
    });
    this.trends = await CloudSync.fetchTrends(this.familyCode);
    const ctxList = await CloudSync.fetchContext(this.familyCode, this.myDeviceId);
    for (const c of ctxList) {
      if (c.isSelf) {
        this.myContext = c;
      }
    }
    this.analyses = await CloudSync.fetchAiAnalysis(this.familyCode);
    this.cloudStatus = `习惯学习中 · ${this.familyCode}`;
  }

  private trendBarHeight(distAvg: number, weeks: TrendWeek[]): number {
    let max = 1;
    for (const w of weeks) {
      if (w.distAvg > max) {
        max = w.distAvg;
      }
    }
    return 10 + Math.round(distAvg / max * 30);
  }

  private trendCompareText(prev: number, cur: number): string {
    const diff = Math.round((cur - prev) / prev * 100);
    if (diff >= 0) {
      return `本周日均比上周多 ${diff}%`;
    }
    return `本周日均比上周少 ${Math.abs(diff)}%`;
  }

  @Builder
  sectionTitle(icon: string, title: string) {
    Row({ space: 6 }) {
      Text(icon)
        .fontSize(14)
      Text(title)
        .fontSize(15)
        .fontWeight(FontWeight.Bold)
        .fontColor(Theme.TEXT)
      Row()
        .width(24)
        .height(3)
        .borderRadius(2)
        .backgroundColor(Theme.BRAND)
    }
    .width('100%')
    .margin({ top: 4 })
  }

  private myTodayDist(): number {
    for (const m of this.members) {
      if (m.deviceId === this.myDeviceId && m.today !== null) {
        return m.today.dist;
      }
    }
    return 0;
  }

  private myTodayActive(): number {
    for (const m of this.members) {
      if (m.deviceId === this.myDeviceId && m.today !== null) {
        return m.today.activeMin;
      }
    }
    return 0;
  }

  private myActiveHours(): number[] {
    for (const m of this.members) {
      if (m.deviceId === this.myDeviceId) {
        return m.model.activeHours;
      }
    }
    return [];
  }

  @Builder
  todayActivityCard() {
    Column({ space: 10 }) {
      Row({ space: 10 }) {
        Column({ space: 3 }) {
          Text((this.myTodayDist() / 1000).toFixed(1))
            .fontSize(26)
            .fontWeight(FontWeight.Bold)
            .fontColor(Theme.BRAND)
          Text('今日移动 (公里)')
            .fontSize(11)
            .fontColor(Theme.TEXT2)
        }
        .layoutWeight(1)
        .alignItems(HorizontalAlign.Center)

        Divider().vertical(true).strokeWidth(0.5).height(36).color(Theme.DIVIDER)

        Column({ space: 3 }) {
          Text(String(this.myTodayActive()))
            .fontSize(26)
            .fontWeight(FontWeight.Bold)
            .fontColor(Theme.SAFE)
          Text('活跃 (分钟)')
            .fontSize(11)
            .fontColor(Theme.TEXT2)
        }
        .layoutWeight(1)
        .alignItems(HorizontalAlign.Center)

        Divider().vertical(true).strokeWidth(0.5).height(36).color(Theme.DIVIDER)

        Column({ space: 3 }) {
          Text(this.myContext !== null ? String(this.myContext.minSleepEstimate) : '0')
            .fontSize(26)
            .fontWeight(FontWeight.Bold)
            .fontColor('#6B5BD9')
          Text('推测睡眠 (分)')
            .fontSize(11)
            .fontColor(Theme.TEXT2)
        }
        .layoutWeight(1)
        .alignItems(HorizontalAlign.Center)
      }
      .width('100%')

      if (this.myActiveHours().length > 0) {
        Column({ space: 3 }) {
          this.heatBar(this.myActiveHours())
          Row() {
            Text('0时')
              .fontSize(9)
              .fontColor(Theme.TEXT2)
            Blank()
            Text('12时')
              .fontSize(9)
              .fontColor(Theme.TEXT2)
            Blank()
            Text('23时')
              .fontSize(9)
              .fontColor(Theme.TEXT2)
          }
          .width('100%')
        }
        .width('100%')
      }
    }
    .width('100%')
    .padding(14)
    .borderRadius(Theme.R_CARD)
    .backgroundColor(Theme.CARD)
    .shadow({ radius: 10, color: 'rgba(37,42,49,0.06)', offsetX: 0, offsetY: 2 })
  }

  // 四周趋势卡
  @Builder
  trendCard() {
    Column({ space: 8 }) {
      Row({ space: 8 }) {
        Text('📈 四周活动趋势')
          .fontSize(14)
          .fontWeight(FontWeight.Bold)
          .fontColor(Theme.TEXT)
          .layoutWeight(1)
        Text('日均值对比')
          .fontSize(10)
          .fontColor('#6B5BD9')
          .padding({ left: 6, right: 6, top: 2, bottom: 2 })
          .borderRadius(8)
          .backgroundColor('rgba(107,91,217,0.10)')
      }
      .width('100%')

      ForEach(this.trends, (t: TrendsMember) => {
        Column({ space: 6 }) {
          Text(t.nickname)
            .fontSize(12)
            .fontWeight(FontWeight.Medium)
            .fontColor(Theme.TEXT)
          Row({ space: 8 }) {
            ForEach(t.weeks, (w: TrendWeek) => {
              Column({ space: 3 }) {
                Text(`${(w.distAvg / 1000).toFixed(1)}km/${w.activeMinAvg}分`)
                  .fontSize(10)
                  .fontColor(Theme.TEXT)
                Column()
                  .width(28)
                  .height(this.trendBarHeight(w.distAvg, t.weeks))
                  .borderRadius(4)
                  .backgroundColor(w.distAvg > 0 ? '#6B5BD9' : '#EDEFF3')
                Text(w.label)
                  .fontSize(10)
                  .fontColor(Theme.TEXT2)
                Text(`${w.days}天`)
                  .fontSize(9)
                  .fontColor(Theme.TEXT2)
              }
              .layoutWeight(1)
            }, (w: TrendWeek) => `${w.label}-${w.distAvg}`)
          }
          .width('100%')
          .alignItems(VerticalAlign.Bottom)

          if (t.weeks.length >= 2 && t.weeks[3].distAvg > 0 && t.weeks[2].distAvg > 0) {
            Text(this.trendCompareText(t.weeks[2].distAvg, t.weeks[3].distAvg))
              .fontSize(11)
              .fontColor(t.weeks[3].distAvg < t.weeks[2].distAvg ? '#D85A30' : '#0F6E56')
          }
        }
        .width('100%')
        .padding(10)
        .borderRadius(10)
        .backgroundColor('rgba(107,91,217,0.05)')
      }, (t: TrendsMember) => `${t.deviceId}-${t.weeks.length}`)
    }
    .width('100%')
    .padding(14)
    .borderRadius(14)
    .backgroundColor('#FFFFFF')
    .shadow({ radius: 10, color: 'rgba(45,52,54,0.07)', offsetX: 0, offsetY: 2 })
  }

  private ctxLabel(mode: string): string {
    if (mode === 'study') {
      return '📖 学习';
    }
    if (mode === 'sleep') {
      return '🌙 睡眠';
    }
    if (mode === 'entertain') {
      return '🎮 娱乐';
    }
    if (mode === 'rest') {
      return '☕ 休息';
    }
    if (mode === 'exercise') {
      return '🏃 运动';
    }
    if (mode === 'chores') {
      return '🧹 家务';
    }
    return mode;
  }

  private async onContextTap(mode: string): Promise<void> {
    if (this.familyCode.length === 0) {
      return;
    }
    if (this.myContext !== null && this.myContext.currentMode === mode) {
      await CloudSync.clearContext(this.familyCode, this.myDeviceId, this.myNickname(), (msg: string) => {
        this.cloudStatus = msg;
      });
    } else {
      await CloudSync.setContext(this.familyCode, this.myDeviceId, this.myNickname(), mode, (msg: string) => {
        this.cloudStatus = msg;
      });
    }
    await this.refreshAll();
  }

  private myNickname(): string {
    return this.myContext !== null ? this.myContext.nickname : '我';
  }

  private async onPrivacyToggle(mode: string, on: boolean): Promise<void> {
    if (this.familyCode.length === 0) {
      return;
    }
    await CloudSync.setContextPrivacy(this.familyCode, this.myDeviceId, this.myNickname(), mode, on,
      (msg: string) => {
        this.cloudStatus = msg;
      });
    await this.refreshAll();
  }

  // 情境卡
  @Builder
  contextCard() {
    Column({ space: 8 }) {
      Row({ space: 8 }) {
        Text('📍 当前情境')
          .fontSize(14)
          .fontWeight(FontWeight.Bold)
          .fontColor(Theme.TEXT)
          .layoutWeight(1)
        if (this.myContext !== null && this.myContext.currentMode.length > 0
          && this.myContext.currentMode !== 'hidden') {
          Text('自 ' + this.hourText2(this.myContext.currentStart) + ' 起')
            .fontSize(10)
            .fontColor(Theme.TEXT2)
        }
      }
      .width('100%')

      Text(this.myContext !== null && this.myContext.currentMode.length > 0
        ? this.myContext.currentName : '未在情境中 (点击下方按钮开启)')
        .fontSize(16)
        .fontWeight(FontWeight.Medium)
        .fontColor(this.myContext !== null && this.myContext.currentMode.length > 0 ? '#6B5BD9' : Theme.TEXT2)
        .width('100%')

      Row({ space: 6 }) {
        ForEach(['study', 'sleep', 'entertain'], (mode: string) => {
          Button(this.ctxLabel(mode))
            .layoutWeight(1)
            .height(36)
            .fontSize(12)
            .backgroundColor(this.myContext !== null && this.myContext.currentMode === mode ? '#6B5BD9' : '#EDEFF3')
            .fontColor(this.myContext !== null && this.myContext.currentMode === mode ? '#FFFFFF' : Theme.TEXT)
            .onClick(() => {
              this.onContextTap(mode);
            })
        }, (mode: string) => `${mode}-${this.myContext !== null ? this.myContext.currentMode : ''}`)
      }
      .width('100%')

      Row({ space: 6 }) {
        ForEach(['rest', 'exercise', 'chores'], (mode: string) => {
          Button(this.ctxLabel(mode))
            .layoutWeight(1)
            .height(36)
            .fontSize(12)
            .backgroundColor(this.myContext !== null && this.myContext.currentMode === mode ? '#6B5BD9' : '#EDEFF3')
            .fontColor(this.myContext !== null && this.myContext.currentMode === mode ? '#FFFFFF' : Theme.TEXT)
            .onClick(() => {
              this.onContextTap(mode);
            })
        }, (mode: string) => `${mode}-${this.myContext !== null ? this.myContext.currentMode : ''}`)
      }
      .width('100%')

      // 隐私设置
      Text('🔒 对家人隐藏 (开启后家人看不到该项时长)')
        .fontSize(10)
        .fontColor(Theme.TEXT2)
        .margin({ top: 4 })
      Row({ space: 4 }) {
        ForEach(['study', 'sleep', 'entertain', 'rest', 'exercise', 'chores', 'sleepEstimate'], (mode: string) => {
          Column({ space: 2 }) {
            Toggle({ type: ToggleType.Checkbox, isOn: this.privacyOn(mode) })
              .selectedColor('#6B5BD9')
              .onChange((on: boolean) => {
                this.onPrivacyToggle(mode, on);
              })
            Text(this.ctxLabel(mode).split(' ')[1])
              .fontSize(9)
              .fontColor(Theme.TEXT2)
          }
          .layoutWeight(1)
        }, (mode: string, idx: number) => `${idx}-${this.privacyOn(mode)}`)
      }
      .width('100%')

      if (this.myContext !== null) {
        Text(`今日: 学习 ${this.myContext.minStudy} 分 · 睡眠 ${this.myContext.minSleep} 分 · 娱乐 ${this.myContext.minEntertain} 分 · 休息 ${this.myContext.minRest} 分 · 运动 ${this.myContext.minExercise} 分 · 家务 ${this.myContext.minChores} 分 · 推测睡眠 ${this.myContext.minSleepEstimate} 分`)
          .fontSize(10)
          .fontColor(Theme.TEXT2)
          .width('100%')
      }
    }
    .width('100%')
    .padding(14)
    .borderRadius(14)
    .backgroundColor('#FFFFFF')
    .shadow({ radius: 10, color: 'rgba(45,52,54,0.07)', offsetX: 0, offsetY: 2 })
  }

  private privacyOn(mode: string): boolean {
    if (this.myContext === null) {
      return false;
    }
    if (mode === 'study') {
      return this.myContext.hideStudy;
    }
    if (mode === 'sleep') {
      return this.myContext.hideSleep;
    }
    if (mode === 'entertain') {
      return this.myContext.hideEntertain;
    }
    if (mode === 'rest') {
      return this.myContext.hideRest;
    }
    if (mode === 'exercise') {
      return this.myContext.hideExercise;
    }
    if (mode === 'chores') {
      return this.myContext.hideChores;
    }
    if (mode === 'sleepEstimate') {
      return this.myContext.hideSleepEstimate;
    }
    return false;
  }

  private hourText2(ts: number): string {
    const d = new Date(ts);
    const hh = d.getHours().toString().padStart(2, '0');
    const mm = d.getMinutes().toString().padStart(2, '0');
    return `${hh}:${mm}`;
  }

  private hourText(h: number): string {
    if (h < 0) {
      return '—';
    }
    return `${h.toString().padStart(2, '0')}:00`;
  }

  // 24 格活跃热力条
  @Builder
  heatBar(hours: number[]) {
    Row({ space: 1 }) {
      ForEach(hours, (v: number) => {
        Column()
          .layoutWeight(1)
          .height(this.heatHeight(v, hours))
          .borderRadius(2)
          .backgroundColor(this.heatColor(v, hours))
      }, (v: number, idx: number) => `${idx}-${v}`)
    }
    .width('100%')
    .height(26)
    .alignItems(VerticalAlign.Bottom)
  }

  private heatHeight(v: number, hours: number[]): number {
    let max = 1;
    for (const x of hours) {
      if (x > max) {
        max = x;
      }
    }
    return 6 + Math.round(v / max * 18);
  }

  private heatColor(v: number, hours: number[]): string {
    if (v <= 0) {
      return '#E7EBF0';
    }
    let max = 1;
    for (const x of hours) {
      if (x > max) {
        max = x;
      }
    }
    const ratio = v / max;
    if (ratio > 0.7) {
      return '#185FA5';
    }
    if (ratio > 0.4) {
      return '#378ADD';
    }
    return '#B5D4F4';
  }

  build() {
    Column() {
      // 渐变头部
      Row({ space: 10 }) {
        Text('🧠')
          .fontSize(22)
        Column({ space: 2 }) {
          Text('作息')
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

      if (this.familyCode.length === 0) {
        Column() {
          Text('🧠')
            .fontSize(40)
          Text('加入家庭后开启作息学习')
            .fontSize(16)
            .fontWeight(FontWeight.Medium)
            .margin({ top: 10 })
        }
        .width('100%')
        .layoutWeight(1)
        .justifyContent(FlexAlign.Center)
      } else {
        List({ space: 10 }) {
          // 一、当前情境
          ListItem() {
            this.sectionTitle('📍', '当前情境')
          }
          ListItem() {
            this.contextCard()
          }

          // 二、今日活动
          ListItem() {
            this.sectionTitle('📊', '今日活动')
          }
          ListItem() {
            this.todayActivityCard()
          }

          // 三、周度统计
          ListItem() {
            this.sectionTitle('📈', '周度统计')
          }
          ListItem() {
            this.trendCard()
          }

          // 四、成员作息模型
          ListItem() {
            this.sectionTitle('👤', '成员作息模型')
          }

          // 每成员模型卡
          ForEach(this.members, (m: RoutineMember) => {
            ListItem() {
              Column({ space: 8 }) {
                Row({ space: 8 }) {
                  Text('👤 ' + m.nickname)
                    .fontSize(14)
                    .fontWeight(FontWeight.Bold)
                    .fontColor(Theme.TEXT)
                    .layoutWeight(1)
                  if (m.model.ready) {
                    Text(`模型已建立 · ${m.model.days} 天`)
                      .fontSize(10)
                      .fontColor('#0F6E56')
                      .backgroundColor('#E1F5EE')
                      .padding({ left: 6, right: 6, top: 2, bottom: 2 })
                      .borderRadius(8)
                  } else {
                    Text(`模型学习中 · ${m.model.days}/5 天`)
                      .fontSize(10)
                      .fontColor('#854F0B')
                      .backgroundColor('#FAEEDA')
                      .padding({ left: 6, right: 6, top: 2, bottom: 2 })
                      .borderRadius(8)
                  }
                }
                .width('100%')

                if (m.model.ready) {
                  // 四格统计
                  Row({ space: 6 }) {
                    Column({ space: 2 }) {
                      Text('推断的家')
                        .fontSize(10)
                        .fontColor(Theme.TEXT2)
                      Text(m.model.home.length > 0 ? m.model.home.slice(-10) : '识别中')
                        .fontSize(12)
                        .fontWeight(FontWeight.Medium)
                        .maxLines(1)
                    }
                    .layoutWeight(1)
                    .alignItems(HorizontalAlign.Start)

                    Column({ space: 2 }) {
                      Text('日移动基线')
                        .fontSize(10)
                        .fontColor(Theme.TEXT2)
                      Text(`${(m.model.distMean / 1000).toFixed(1)} 公里`)
                        .fontSize(12)
                        .fontWeight(FontWeight.Medium)
                    }
                    .layoutWeight(1)
                    .alignItems(HorizontalAlign.Start)

                    Column({ space: 2 }) {
                      Text('常去地点')
                        .fontSize(10)
                        .fontColor(Theme.TEXT2)
                      Text(m.model.topPlaces.length > 0 ? `${m.model.topPlaces.length} 处` : '积累中')
                        .fontSize(12)
                        .fontWeight(FontWeight.Medium)
                    }
                    .layoutWeight(1)
                    .alignItems(HorizontalAlign.Start)

                    Column({ space: 2 }) {
                      Text('活跃时段')
                        .fontSize(10)
                        .fontColor(Theme.TEXT2)
                      Text(m.model.activeHours.length > 0 ? '见图' : '积累中')
                        .fontSize(12)
                        .fontWeight(FontWeight.Medium)
                    }
                    .layoutWeight(1)
                    .alignItems(HorizontalAlign.Start)
                  }
                  .width('100%')

                  // 24小时热力条
                  Column({ space: 3 }) {
                    this.heatBar(m.model.activeHours)
                    Row() {
                      Text('0时')
                        .fontSize(9)
                        .fontColor(Theme.TEXT2)
                      Blank()
                      Text('12时')
                        .fontSize(9)
                        .fontColor(Theme.TEXT2)
                      Blank()
                      Text('23时')
                        .fontSize(9)
                        .fontColor(Theme.TEXT2)
                    }
                    .width('100%')
                  }
                  .width('100%')
                } else {
                  Text('继续日常使用, 数据攒够 5 天自动建立模型并开始偏离检测')
                    .fontSize(11)
                    .fontColor(Theme.TEXT2)
                }

                // 今日偏离
                if (m.deviations.length > 0) {
                  Column({ space: 3 }) {
                    ForEach(m.deviations, (d: string) => {
                      Row({ space: 6 }) {
                        Text('!')
                          .fontSize(12)
                          .fontWeight(FontWeight.Bold)
                          .fontColor('#D85A30')
                        Text(d)
                          .fontSize(11)
                          .fontColor(Theme.TEXT)
                          .layoutWeight(1)
                      }
                      .width('100%')
                    }, (d: string, idx: number) => `${idx}-${d}`)
                  }
                  .width('100%')
                  .padding(8)
                  .borderRadius(8)
                  .backgroundColor('#FAECE7')
                } else if (m.today !== null) {
                  Text('今日无偏离 · 距离 ' + ((m.today.dist / 1000).toFixed(1)) + ' 公里, 活跃 ' + m.today.activeMin + ' 分钟')
                    .fontSize(11)
                    .fontColor(Theme.TEXT2)
                }
              }
              .width('100%')
              .padding(14)
              .borderRadius(14)
              .backgroundColor('#FFFFFF')
              .shadow({ radius: 10, color: 'rgba(45,52,54,0.07)', offsetX: 0, offsetY: 2 })
            }
          }, (m: RoutineMember) => `${m.deviceId}-${m.model.days}-${m.deviations.length}`)

          // 五、AI 智能分析
          ListItem() {
            this.sectionTitle('🧠', 'AI 智能分析')
          }

          // AI 日程分析
          ListItem() {
            Column({ space: 8 }) {
              Row({ space: 8 }) {
                Text('🧠 AI 日程分析')
                  .fontSize(14)
                  .fontWeight(FontWeight.Bold)
                  .fontColor(Theme.TEXT)
                  .layoutWeight(1)
                Text('每日 21:00 自动')
                  .fontSize(10)
                  .fontColor('#6B5BD9')
                  .padding({ left: 6, right: 6, top: 2, bottom: 2 })
                  .borderRadius(8)
                  .backgroundColor('rgba(107,91,217,0.10)')
                Button('🔊 播报')
                  .height(26)
                  .fontSize(11)
                  .padding({ left: 8, right: 8 })
                  .backgroundColor('#F0EDFF')
                  .fontColor('#6B5BD9')
                  .onClick(() => {
                    this.speakAi();
                  })
              }
              .width('100%')

              if (this.analyses.length === 0) {
                Text('今晚 21:00 自动生成第一份 AI 日程分析, 并推送到家庭频道')
                  .fontSize(11)
                  .fontColor(Theme.TEXT2)
              } else {
                ForEach(this.analyses, (a: AiAnalysisItem) => {
                  Column({ space: 4 }) {
                    Text(`📅 ${a.date}`)
                      .fontSize(12)
                      .fontWeight(FontWeight.Medium)
                      .fontColor(Theme.TEXT)
                    Text(a.text)
                      .fontSize(12)
                      .fontColor(Theme.TEXT)
                      .width('100%')
                  }
                  .width('100%')
                  .padding(10)
                  .borderRadius(10)
                  .backgroundColor('rgba(107,91,217,0.05)')
                }, (a: AiAnalysisItem) => `${a.date}-${a.ts}`)
              }
            }
            .width('100%')
            .padding(14)
            .borderRadius(14)
            .backgroundColor('#FFFFFF')
            .shadow({ radius: 10, color: 'rgba(45,52,54,0.07)', offsetX: 0, offsetY: 2 })
          }
        }
        .layoutWeight(1)
        .width('100%')
        .padding({ left: 12, right: 12, top: 10 })
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor('#F5F7FA')
  }
}

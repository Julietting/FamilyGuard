// 家人动态视图: 家庭组绑定 + 家庭快照轮询(成员/告警/离线), 每 10 秒自动刷新
// 未绑定: 显示"创建家庭/加入家庭"面板; 已绑定: 显示家庭码、告警横幅与成员列表
// 收到新告警(SOS/围栏/运动异常)时: 界面横幅 + 系统通知栏推送

import { common } from '@kit.AbilityKit';
import { map, mapCommon, MapComponent } from '@kit.MapKit';
import { AsyncCallback } from '@kit.BasicServicesKit';
import { image } from '@kit.ImageKit';
import { DeviceStatusData, AlertItem, FamilySnapshot } from '../model/CloudModels';
import { Theme } from '../model/Theme';
import { toast } from '../common/Toast';
import display from '@ohos.display';
import { CloudSync } from '../service/CloudSync';
import { StatusStore, FenceInfo } from '../service/StatusStore';
import { SafetyMember } from '../model/CloudModels';
import { ReportView } from './ReportPage';
import { ensureNotificationEnabled, publishNotification } from '../common/Notify';

const REFRESH_INTERVAL_MS = 10000;

@Component
export struct FamilyView {
  onBack: () => void = () => {};
  @State familyCode: string = '';
  @State inputCode: string = '';
  @State myNickname: string = '我';
  @State binding: boolean = false;
  @State bindMsg: string = '';
  @State members: DeviceStatusData[] = [];
  @State loading: boolean = false;
  @State cloudStatus: string = '尚未加载';
  @State alertBanner: AlertItem | null = null;
  @State offlineText: string = '';
  private refreshTimer: number = -1;
  private store: StatusStore = new StatusStore();
  private myDeviceId: string = '';
  private lastAlertId: number = 0;

  // ---------- 地图 (Map Kit) ----------
  @State mapOptions: mapCommon.MapOptions = {
    position: {
      target: { latitude: 39.9, longitude: 116.4 },
      zoom: 10
    }
  };
  private mapController: map.MapComponentController | null = null;
  private markers: map.Marker[] = [];
  private lastCamKey: string = '';

  // ---------- 地图与围栏 (真地图: 小图 <-> 全屏, 围栏为地图覆盖物) ----------
  @StorageProp('fgAppForeground') @Watch('onAppForeground') fgAppForeground: number = 0;
  @State reportTarget: DeviceStatusData | null = null; // 日报轨迹覆盖层: 当前查看的成员
  @State safetyList: SafetyMember[] = [];
  @State mapExpanded: boolean = false;      // false=嵌入小地图, true=全屏真地图
  @State fenceMode: boolean = false;        // 新建围栏模式: 按住拖出矩形
  @State dragActive: boolean = false;       // 正在拖拽
  @State dragX1: number = 0;
  @State dragY1: number = 0;
  @State dragX2: number = 0;
  @State dragY2: number = 0;
  @State fences: FenceInfo[] = [];          // 家庭全部围栏(服务器为准)
  @State selectedFenceId: string = '';      // 点选中的围栏 id ('' 表示未选中)
  @State drawCornerCount: number = 0;       // 已选对角点数 (0/1/2)
  @State namingFence: boolean = false;      // 命名围栏对话框
  @State fenceName: string = '我的围栏';
  // 待保存围栏的经纬度角点 (命名确认后提交)
  private pendLat1: number = 0;
  private pendLng1: number = 0;
  private pendLat2: number = 0;
  private pendLng2: number = 0;
  // 围栏覆盖物(圆形/多边形), 围栏变化时先全部移除再重建
  private fenceOverlays: (map.MapCircle | map.MapPolygon)[] = [];
  private mapEventManager: map.MapEventManager | null = null;
  private mapClickRegistered: boolean = false;
  private mapCallback: AsyncCallback<map.MapComponentController> =
    (err, controller: map.MapComponentController) => {
      if (err) {
        return;
      }
      this.mapController = controller;
      // 注册地图事件(ArkUI onClick 在原生地图组件上收不到, 必须用 Map Kit 事件管理器)
      if (!this.mapClickRegistered) {
        this.mapEventManager = controller.getEventManager();
        this.mapEventManager.on('mapClick', (pos: mapCommon.LatLng) => {
          this.onMapTap(pos);
        });
        this.mapEventManager.on('markerClick', () => {
          if (!this.mapExpanded) {
            this.expandMap(); // 小地图上点成员标记 -> 全屏
          }
        });
        this.mapClickRegistered = true;
      }
      this.updateMarkers();      // 地图就绪后立即补一次标记
      this.updateFenceOverlays(); // 围栏覆盖物
    };

  // App 退后台再回前台: 地图渲染上下文可能重建(镜头复位/覆盖物丢失)
  // 稍等引擎就绪后强制重挂 marker/围栏覆盖物并移镜到成员聚集处
  onAppForeground(): void {
    if (this.familyCode.length === 0) {
      return;
    }
    setTimeout(() => {
      this.updateMarkers(true);
      this.updateFenceOverlays();
    }, 500);
  }

  aboutToAppear(): void {
    this.initIdentity();
  }

  private async initIdentity(): Promise<void> {
    const context = getContext(this) as common.UIAbilityContext;
    await this.store.init(context);
    this.myDeviceId = await this.store.getDeviceId();
    this.myNickname = await this.store.getNickname();
    this.lastAlertId = await this.store.getLastAlertId();
    this.fences = await this.store.getFences();
    await ensureNotificationEnabled(context);
    let code = await this.store.getFamilyCode();
    if (code.length === 0) {
      // 本地没存, 向服务器查询(换机/重装后自动恢复绑定)
      code = await CloudSync.fetchFamilyCode(this.myDeviceId);
      if (code.length > 0) {
        await this.store.setFamilyCode(code);
      }
    }
    this.familyCode = code;
    if (this.familyCode.length > 0) {
      this.cloudStatus = '已绑定家庭';
      this.startPolling();
    } else {
      this.cloudStatus = '未加入任何家庭';
    }
  }

  aboutToDisappear(): void {
    this.stopPolling();
  }

  private startPolling(): void {
    this.stopPolling();
    this.refresh();
    this.refreshTimer = setInterval(() => {
      this.refresh();
    }, REFRESH_INTERVAL_MS);
  }

  private stopPolling(): void {
    if (this.refreshTimer >= 0) {
      clearInterval(this.refreshTimer);
      this.refreshTimer = -1;
    }
  }

  private async createFamily(): Promise<void> {
    if (this.binding) {
      return;
    }
    const name = this.myNickname.trim();
    if (name.length === 0) {
      this.bindMsg = '请先填写昵称';
      return;
    }
    this.binding = true;
    this.bindMsg = '正在创建家庭…';
    await this.store.setNickname(name);
    const code = await CloudSync.createFamily(this.myDeviceId, name, (msg: string) => {
      this.bindMsg = msg;
    });
    this.binding = false;
    if (code.length > 0) {
      await this.store.setFamilyCode(code);
      this.familyCode = code;
      this.bindMsg = '';
      this.startPolling();
    }
  }

  private async joinFamily(): Promise<void> {
    if (this.binding) {
      return;
    }
    const name = this.myNickname.trim();
    const codeInput = this.inputCode.trim().toUpperCase();
    if (name.length === 0) {
      this.bindMsg = '请先填写昵称';
      return;
    }
    if (!/^[A-Z2-9]{6}$/.test(codeInput)) {
      this.bindMsg = '邀请码为 6 位字母数字, 请检查';
      return;
    }
    this.binding = true;
    this.bindMsg = '正在加入家庭…';
    await this.store.setNickname(name);
    const code = await CloudSync.joinFamily(this.myDeviceId, name, codeInput, (msg: string) => {
      this.bindMsg = msg;
    });
    this.binding = false;
    if (code.length > 0) {
      await this.store.setFamilyCode(code);
      this.familyCode = code;
      this.inputCode = '';
      this.bindMsg = '';
      this.startPolling();
    }
  }

  private async leaveFamily(): Promise<void> {
    if (this.binding) {
      return;
    }
    this.binding = true;
    this.stopPolling();
    await CloudSync.leaveFamily(this.myDeviceId);
    await this.store.clearFamilyCode();
    this.familyCode = '';
    this.members = [];
    this.alertBanner = null;
    this.offlineText = '';
    this.cloudStatus = '未加入任何家庭';
    this.binding = false;
  }

  // 轮询: 快照 -> 成员列表 + 告警去重处理 + 离线提示
  private refresh(): void {
    if (this.loading || this.familyCode.length === 0) {
      return;
    }
    this.loading = true;
    CloudSync.fetchSnapshot(this.familyCode, (msg: string) => {
      this.cloudStatus = msg;
    }).then((snap: FamilySnapshot) => {
      this.members = snap.members;
    CloudSync.fetchSafety(this.familyCode).then((list: SafetyMember[]) => {
      this.safetyList = list;
    });
      this.cloudStatus = snap.members.length > 0
        ? `${snap.members.length} 位成员在线 · 实时同步中`
        : '暂无成员上报';
      this.handleOffline(snap);
      this.handleAlerts(snap.alerts);
      this.updateMarkers();
      this.updateFenceOverlays();
    }).finally(() => {
      this.loading = false;
    });
    // 围栏列表随轮询同步(服务器为准)
    CloudSync.fetchFences(this.familyCode).then((list: FenceInfo[] | null) => {
      if (list !== null) {
        this.fences = list;
        this.store.setFences(list);
        if (this.selectedFenceId.length > 0
          && !list.some((f: FenceInfo) => f.id === this.selectedFenceId)) {
          this.selectedFenceId = ''; // 选中的围栏已被删除
        }
        this.updateFenceOverlays();
      }
    });
  }

  private handleOffline(snap: FamilySnapshot): void {
    if (snap.offline.length === 0) {
      this.offlineText = '';
      return;
    }
    const parts: string[] = [];
    for (const o of snap.offline) {
      if (o.deviceId === this.myDeviceId) {
        continue; // 不提醒自己
      }
      parts.push(o.minutes >= 0 ? `${o.nickname}(约${o.minutes}分钟)` : `${o.nickname}(未上报)`);
    }
    this.offlineText = parts.length > 0 ? `离线提醒: ${parts.join('、')}` : '';
  }

  // 新告警: id > lastAlertId 且不是自己触发的 -> 横幅 + 系统通知
  private async handleAlerts(alerts: AlertItem[]): Promise<void> {
    let newest = this.lastAlertId;
    let latestNew: AlertItem | null = null;
    for (const a of alerts) {
      if (a.id > this.lastAlertId) {
        if (latestNew === null || a.id > latestNew.id) {
          latestNew = a;
        }
        if (a.id > newest) {
          newest = a.id;
        }
      }
    }
    if (newest > this.lastAlertId) {
      this.lastAlertId = newest;
      await this.store.setLastAlertId(newest);
    }
    if (latestNew !== null && latestNew.fromId !== this.myDeviceId) {
      this.alertBanner = latestNew;
      const title = latestNew.type === 'sos' ? 'SOS 紧急求助!' : '家庭守护告警';
      await publishNotification(latestNew.id, title, latestNew.msg);
      // SOS 弹强提醒对话框
      if (latestNew.type === 'sos') {
        AlertDialog.show({
          message: latestNew.msg,
          title: 'SOS 紧急求助!',
          autoCancel: true,
          alignment: DialogAlignment.Center,
          primaryButton: {
            value: '知道了',
            action: () => {
            }
          }
        });
      }
    }
  }

  private formatTime(ts: number): string {
    const d = new Date(ts);
    return `${d.getHours().toString().padStart(2, '0')}:${d.getMinutes().toString().padStart(2, '0')}:${d.getSeconds().toString().padStart(2, '0')}`;
  }

  // 地图: 清除旧标记 -> 按成员最新位置重建, 并把镜头移到成员聚集区
  private markerIcons: Map<string, image.PixelMap> = new Map();

  // 生成成员 marker 图标: 纯色圆点+白边 (代码生成 PixelMap, 不依赖地图 SDK 资源
  // 下载, 规避模拟器上地图资源管线失效导致的 marker/文字不显示)
  private async makeMarkerIcon(colorHex: string): Promise<image.PixelMap> {
    const cached: image.PixelMap | undefined = this.markerIcons.get(colorHex);
    if (cached !== undefined) {
      return cached;
    }
    const size = 56;
    const r = parseInt(colorHex.substring(1, 3), 16);
    const g = parseInt(colorHex.substring(3, 5), 16);
    const b = parseInt(colorHex.substring(5, 7), 16);
    const buf = new ArrayBuffer(size * size * 4);
    const px = new Uint8Array(buf);
    const c = size / 2;
    const rad = c - 3;
    for (let y = 0; y < size; y++) {
      for (let x = 0; x < size; x++) {
        const idx = (y * size + x) * 4;
        const dist = Math.sqrt((x - c) * (x - c) + (y - c) * (y - c));
        if (dist <= rad) {
          if (dist > rad - 4) {
            px[idx] = 255;
            px[idx + 1] = 255;
            px[idx + 2] = 255;
          } else {
            px[idx] = r;
            px[idx + 1] = g;
            px[idx + 2] = b;
          }
          px[idx + 3] = 255;
        } else {
          px[idx + 3] = 0;
        }
      }
    }
    const opts: image.InitializationOptions = {
      size: { width: size, height: size },
      srcPixelFormat: image.PixelMapFormat.RGBA_8888,
      pixelFormat: image.PixelMapFormat.RGBA_8888
    };
    const pm: image.PixelMap = await image.createPixelMap(buf, opts);
    this.markerIcons.set(colorHex, pm);
    return pm;
  }

  private async updateMarkers(forceCam: boolean = false): Promise<void> {
    if (this.mapController === null || this.members.length === 0) {
      return;
    }
    for (const m of this.markers) {
      try {
        m.remove();
      } catch (e) {
        // 后台恢复后引擎重建, 旧 marker 可能已失效, 忽略
      }
    }
    this.markers = [];

    let camLat = 0;
    let camLng = 0;
    let camFound = false;
    for (const member of this.members) {
      // 隐私模式/无效坐标不画标记
      if (member.motion === '隐私模式'
        || (member.latitude === 0 && member.longitude === 0)) {
        continue;
      }
      const icon: image.PixelMap = await this.makeMarkerIcon(this.motionColor(member.motion));
      const option: mapCommon.MarkerOptions = {
        position: { latitude: member.latitude, longitude: member.longitude },
        title: member.nickname,
        snippet: `${member.motion} · ${member.address}`,
        icon: icon,
        anchorU: 0.5,
        anchorV: 0.5
      };
      this.mapController.addMarker(option).then((marker: map.Marker) => {
        this.markers.push(marker);
      }).catch(() => {
      });
      // 镜头优先跟随自己, 否则跟第一个成员
      if (!camFound || member.deviceId === this.myDeviceId) {
        camLat = member.latitude;
        camLng = member.longitude;
        camFound = true;
      }
    }

    if (camFound) {
      const key = `${camLat.toFixed(2)},${camLng.toFixed(2)}`;
      if (forceCam || key !== this.lastCamKey) {
        this.lastCamKey = key;
        const target: mapCommon.LatLng = { latitude: camLat, longitude: camLng };
        this.mapController.moveCamera(map.newLatLng(target, 12));
      }
    }
  }

  private motionColor(motion: string): string {
    if (motion === '跑步') {
      return '#D85A30';
    }
    if (motion === '步行') {
      return '#1D9E75';
    }
    if (motion === '隐私模式') {
      return Theme.TEXT2;
    }
    return '#5F5E5A';
  }

  // ---------- 真地图: 全屏切换与围栏覆盖物 ----------

  // 小地图 -> 全屏真地图 (MapComponent 保持挂载, 仅切换高度, 缩放/平移用地图自带手势)
  private expandMap(): void {
    this.mapExpanded = true;
  }

  // 全屏 -> 小地图, 退出围栏模式
  private collapseMap(): void {
    this.mapExpanded = false;
    this.fenceMode = false;
    this.drawCornerCount = 0;
  }

  // 地图点击: 小地图上点一下 -> 全屏; 全屏+画围栏模式 -> 记录对角点
  private onMapTap(pos: mapCommon.LatLng): void {
    if (!this.mapExpanded) {
      this.expandMap();
      return;
    }
    if (this.fenceMode) {
      this.onFenceCorner(pos);
    }
  }

  // 拖拽绘制: 按住拖出矩形, 松手生成围栏
  private onFenceTouch(event: TouchEvent): void {
    if (!this.fenceMode || event.touches.length === 0) {
      return;
    }
    const t = event.touches[0];
    if (event.type === TouchType.Down) {
      this.dragX1 = t.x;
      this.dragY1 = t.y;
      this.dragX2 = t.x;
      this.dragY2 = t.y;
      this.dragActive = true;
    } else if (event.type === TouchType.Move) {
      this.dragX2 = t.x;
      this.dragY2 = t.y;
    } else if (event.type === TouchType.Up || event.type === TouchType.Cancel) {
      this.dragActive = false;
      if (event.type === TouchType.Up) {
        this.finishDragRect();
      }
    }
  }

  // 松手: 屏幕矩形 -> 经纬度矩形 -> 命名对话框
  private finishDragRect(): void {
    const dx = Math.abs(this.dragX2 - this.dragX1);
    const dy = Math.abs(this.dragY2 - this.dragY1);
    if (dx < 24 || dy < 24 || this.mapController === null) {
      return;
    }
    try {
      const density = display.getDefaultDisplaySync().densityPixels;
      const proj = this.mapController.getProjection();
      const p1: mapCommon.LatLng = proj.fromScreenLocation({
        positionX: Math.min(this.dragX1, this.dragX2) * density,
        positionY: Math.min(this.dragY1, this.dragY2) * density
      });
      const p2: mapCommon.LatLng = proj.fromScreenLocation({
        positionX: Math.max(this.dragX1, this.dragX2) * density,
        positionY: Math.max(this.dragY1, this.dragY2) * density
      });
      this.pendLat1 = p1.latitude;
      this.pendLng1 = p1.longitude;
      this.pendLat2 = p2.latitude;
      this.pendLng2 = p2.longitude;
      this.drawCornerCount = 2;
      this.fenceName = '我的围栏';
      this.namingFence = true;
      this.cloudStatus = '矩形已框选, 命名后生效';
    } catch (e) {
      this.cloudStatus = '框选失败, 请重试';
    }
  }

  // 画围栏: 依次点选两个对角点 (拖拽的兼容方式), 第二次点击后弹出命名对话框
  private onFenceCorner(p: mapCommon.LatLng): void {
    if (this.drawCornerCount === 0) {
      this.pendLat1 = p.latitude;
      this.pendLng1 = p.longitude;
      this.drawCornerCount = 1;
      this.cloudStatus = '已选第1个角, 再点击对角点完成矩形';
    } else {
      this.pendLat2 = p.latitude;
      this.pendLng2 = p.longitude;
      this.drawCornerCount = 2;
      this.fenceName = '我的围栏';
      this.namingFence = true;
    }
  }

  // 围栏覆盖物: 圆形->addCircle, 矩形->addPolygon; 围栏变化/点选变化时重建
  private async updateFenceOverlays(): Promise<void> {
    if (this.mapController === null) {
      return;
    }
    const ctrl = this.mapController;
    for (const o of this.fenceOverlays) {
      try {
        o.remove();
      } catch (e) {
        // 引擎重建后旧覆盖物可能已失效, 忽略
      }
    }
    this.fenceOverlays = [];
    for (const f of this.fences) {
      const sel: boolean = f.id === this.selectedFenceId;
      const stroke: number = sel ? 0xFFC0392B : 0xFF185FA5;       // ARGB
      const fill: number = sel ? 0x2EC0392B : 0x1A185FA5;
      try {
        if (f.type === 'rect' && typeof f.lat2 === 'number' && typeof f.lng2 === 'number') {
          const pts: mapCommon.LatLng[] = [
            { latitude: f.lat, longitude: f.lng },
            { latitude: f.lat, longitude: f.lng2 },
            { latitude: f.lat2, longitude: f.lng2 },
            { latitude: f.lat2, longitude: f.lng }
          ];
          const opt: mapCommon.MapPolygonOptions = {
            points: pts,
            fillColor: fill,
            strokeColor: stroke,
            strokeWidth: 3
          };
          const poly: map.MapPolygon = await ctrl.addPolygon(opt);
          this.fenceOverlays.push(poly);
        } else {
          const center: mapCommon.LatLng = { latitude: f.lat, longitude: f.lng };
          const opt: mapCommon.MapCircleOptions = {
            center: center,
            radius: f.radius > 0 ? f.radius : 500,
            fillColor: fill,
            strokeColor: stroke,
            strokeWidth: 3
          };
          const cir: map.MapCircle = await ctrl.addCircle(opt);
          this.fenceOverlays.push(cir);
        }
      } catch (e) {
        // 单个覆盖物失败不影响其余围栏
      }
    }
  }

  // 命名确认: 新增矩形围栏到服务器(不动已有围栏)
  private async saveNamedFence(): Promise<void> {
    this.namingFence = false;
    const name = this.fenceName.trim().length > 0 ? this.fenceName.trim() : '我的围栏';
    const f = await CloudSync.addFenceRect(this.myDeviceId,
      this.pendLat1, this.pendLng1, this.pendLat2, this.pendLng2, name,
      (msg: string) => {
        this.cloudStatus = `围栏设置失败: ${msg}`;
      });
    if (f !== null) {
      this.fences = this.fences.concat([f]);
      await this.store.setFences(this.fences);
      this.updateFenceOverlays();
      this.cloudStatus = `围栏"${f.name}"已生效, 当前共 ${this.fences.length} 个围栏`;
      toast('✓ 围栏已生效');
    }
    this.fenceMode = false;
    this.drawCornerCount = 0;
  }

  // 点选围栏(chip): 再点一次取消选中
  private selectFence(id: string): void {
    this.selectedFenceId = this.selectedFenceId === id ? '' : id;
    this.updateFenceOverlays(); // 重建覆盖物, 选中态红色高亮
  }

  private async deleteSelectedFence(): Promise<void> {
    const id = this.selectedFenceId;
    if (id.length === 0) {
      return;
    }
    const ok = await CloudSync.deleteFence(this.myDeviceId, id, (msg: string) => {
      this.cloudStatus = `围栏删除失败: ${msg}`;
    });
    if (ok) {
      this.fences = this.fences.filter((f: FenceInfo) => f.id !== id);
      await this.store.setFences(this.fences);
      this.selectedFenceId = '';
      this.updateFenceOverlays();
      this.cloudStatus = '围栏已删除';
    }
  }

  // 删除围栏: 二次确认, 防误触
  private confirmDeleteFence(): void {
    let target: FenceInfo | null = null;
    for (const f of this.fences) {
      if (f.id === this.selectedFenceId) {
        target = f;
        break;
      }
    }
    if (target === null) {
      return;
    }
    const name = target.name;
    AlertDialog.show({
      title: '删除围栏',
      message: `确定删除围栏"${name}"吗? 删除后成员进出该区域不再提醒。`,
      autoCancel: true,
      alignment: DialogAlignment.Center,
      primaryButton: {
        value: '取消',
        action: () => {
        }
      },
      secondaryButton: {
        value: '删除',
        fontColor: '#FFFFFF',
        backgroundColor: '#C0392B',
        action: () => {
          this.deleteSelectedFence();
        }
      }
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

  // 告警类型 -> 图标
  private alertIcon(type: string): string {
    if (type === 'sos') {
      return '🆘';
    }
    if (type === 'fence') {
      return '📍';
    }
    if (type === 'still' || type === 'motion') {
      return '⏰';
    }
    if (type === 'offline') {
      return '💤';
    }
    return '🔔';
  }

  // ---------- 已绑定视图 ----------

  @Builder
  safetyCard() {
    Column({ space: 6 }) {
      Row({ space: 8 }) {
        Text('🛡️ 安全状态')
          .fontSize(14)
          .fontWeight(FontWeight.Bold)
          .fontColor(Theme.TEXT)
          .layoutWeight(1)
        Text('实时')
          .fontSize(10)
          .fontColor('#0F6E56')
          .padding({ left: 6, right: 6, top: 2, bottom: 2 })
          .borderRadius(8)
          .backgroundColor('#E1F5EE')
      }
      .width('100%')

      ForEach(this.safetyList, (m: SafetyMember) => {
        Row({ space: 8 }) {
          Column({ space: 2 }) {
            Text(m.nickname)
              .fontSize(13)
              .fontWeight(FontWeight.Medium)
              .fontColor(Theme.TEXT)
            if (m.signals.length > 0) {
              Text(m.signals[0])
                .fontSize(10)
                .fontColor('#D85A30')
                .maxLines(1)
            } else if (m.status === 'offline') {
              Text('离线中')
                .fontSize(10)
                .fontColor(Theme.TEXT2)
            } else {
              Text('一切正常')
                .fontSize(10)
                .fontColor('#0F6E56')
            }
          }
          .layoutWeight(1)
          .alignItems(HorizontalAlign.Start)

          if (m.etaMin === 0) {
            Text('已到家')
              .fontSize(11)
              .fontColor('#0F6E56')
          }

          Text(m.status === 'warn' ? '注意' : m.status === 'offline' ? '离线' : '正常')
            .fontSize(11)
            .fontColor(m.status === 'warn' ? '#D85A30' : m.status === 'offline' ? Theme.TEXT2 : '#0F6E56')
            .padding({ left: 8, right: 8, top: 3, bottom: 3 })
            .borderRadius(10)
            .backgroundColor(m.status === 'warn' ? '#FAECE7' : m.status === 'offline' ? '#EDEFF3' : '#E1F5EE')
        }
        .width('100%')
        .padding({ top: 4, bottom: 4 })
      }, (m: SafetyMember) => `${m.deviceId}-${m.status}-${m.signals.length}`)
    }
    .width('100%')
    .padding(12)
    .borderRadius(14)
    .backgroundColor('#FFFFFF')
    .shadow({ radius: 10, color: 'rgba(45,52,54,0.07)', offsetX: 0, offsetY: 2 })
  }

  @Builder
  memberCard(member: DeviceStatusData) {
    Row({ space: 12 }) {
      // 头像: 昵称首字, 底色随运动状态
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
        Row({ space: 6 }) {
          Text(member.nickname)
            .fontSize(16)
            .fontWeight(FontWeight.Medium)
            .fontColor(Theme.TEXT)
          Text(this.motionEmoji(member.motion) + ' ' + member.motion)
            .fontSize(11)
            .fontColor(this.motionColor(member.motion))
            .padding({ left: 6, right: 6, top: 1, bottom: 1 })
            .borderRadius(8)
            .backgroundColor(member.motion === '隐私模式' ? '#EDEFF3' : 'rgba(29,158,117,0.10)')
          Blank()
          Text(this.formatTime(member.timestamp))
            .fontSize(11)
            .fontColor(Theme.TEXT2)
        }
        .width('100%')

        Text('📍 ' + (member.address.length > 0 ? member.address : `${member.latitude.toFixed(5)}, ${member.longitude.toFixed(5)}`))
          .fontSize(13)
          .fontColor('#55606B')
          .margin({ top: 5 })
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })

        Row() {
          Blank()
          Button('📊 日报轨迹')
            .height(26)
            .fontSize(11)
            .padding({ left: 10, right: 10 })
            .backgroundColor('#EAF1F8')
            .fontColor('#185FA5')
            .onClick(() => {
              this.reportTarget = member;
            })
        }
        .width('100%')
        .margin({ top: 8 })
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start)
    }
    .width('100%')
    .padding(14)
    .borderRadius(14)
    .backgroundColor('#FFFFFF')
    .shadow({ radius: 10, color: 'rgba(45,52,54,0.07)', offsetX: 0, offsetY: 2 })
  }

  @Builder
  boundView() {
    Column() {
      if (!this.mapExpanded) {
        // 新告警横幅
        if (this.alertBanner !== null) {
        Row({ space: 8 }) {
          Text(this.alertIcon(this.alertBanner.type))
            .fontSize(16)
          Text(this.alertBanner.type === 'sos' ? 'SOS' : '告警')
            .fontSize(12)
            .fontWeight(FontWeight.Bold)
            .fontColor('#FFFFFF')
            .backgroundColor(this.alertBanner.type === 'sos' ? '#C0392B' : '#D85A30')
            .borderRadius(4)
            .padding({ left: 6, right: 6, top: 2, bottom: 2 })
          Text(this.alertBanner.msg)
            .fontSize(13)
            .fontColor('#FFFFFF')
            .layoutWeight(1)
            .maxLines(2)
            .margin({ left: 8 })
          Text(this.formatTime(this.alertBanner.ts))
            .fontSize(11)
            .fontColor('#F5D0C8')
        }
        .width('100%')
        .padding(10)
        .borderRadius(8)
        .backgroundColor(this.alertBanner.type === 'sos' ? '#C0392B' : '#D85A30')
        .onClick(() => {
          this.alertBanner = null;
        })
        .margin({ top: 6, bottom: 4 })
      }

      // 离线提示横幅
      if (this.offlineText.length > 0) {
        Text(this.offlineText)
          .fontSize(12)
          .fontColor('#8A6D1A')
          .padding(8)
          .borderRadius(8)
          .backgroundColor('#FBF3D5')
          .width('100%')
          .margin({ top: 4 })
      }

      Row() {
        Text('👪 家庭成员动态')
          .fontSize(16)
          .fontWeight(FontWeight.Medium)
          .layoutWeight(1)
        Button('退出家庭')
          .height(30)
          .fontSize(13)
          .padding({ left: 12, right: 12 })
          .backgroundColor('#C0392B')
          .onClick(() => {
            AlertDialog.show({
              title: '退出家庭',
              message: '退出后将不再接收家人动态与告警, 重新加入需要家庭码。确认退出?',
              autoCancel: true,
              alignment: DialogAlignment.Center,
              primaryButton: {
                value: '取消',
                action: () => {
                }
              },
              secondaryButton: {
                value: '确认退出',
                fontColor: '#C0392B',
                action: () => {
                  this.leaveFamily();
                }
              }
            });
          })
      }
      .width('100%')
      .padding({ top: 8, bottom: 4 })

      // 家庭码展示: 家人输入它即可加入
      Row() {
        Text('家庭码')
          .fontSize(13)
          .fontColor('#666666')
        Text(this.familyCode)
          .fontSize(18)
          .fontWeight(FontWeight.Bold)
          .fontColor('#185FA5')
          .letterSpacing(4)
          .margin({ left: 12 })
        Blank()
        Text(this.cloudStatus)
          .fontSize(11)
          .fontColor('#999999')
          .maxLines(1)
        Button('刷新')
          .height(28)
          .fontSize(12)
          .padding({ left: 10, right: 10 })
          .margin({ left: 8 })
          .backgroundColor('#185FA5')
          .onClick(() => {
            this.refresh();
          })
      }
      .width('100%')
      .padding({ top: 4, bottom: 8 })

      if (this.safetyList.length > 0) {
        this.safetyCard()
      }
      }

      // 家庭地图: 华为 Map Kit 真地图 (点图 -> 全屏; 全屏时占满整个页面)
      MapComponent({ mapOptions: this.mapOptions, mapCallback: this.mapCallback })
        .width('100%')
        .height(this.mapExpanded ? '100%' : 240)
        .borderRadius(this.mapExpanded ? 0 : 12)
        .clip(true)

      if (!this.mapExpanded) {
        if (this.members.length === 0) {
        Column() {
          Text(this.loading ? '正在从云端加载…' : '暂无成员上报')
            .fontSize(14)
            .fontColor('#999999')
          Text('家人安装 App 后输入家庭码即可加入; 本机开启监控后状态自动上报')
            .fontSize(12)
            .fontColor('#BBBBBB')
            .margin({ top: 8 })
            .textAlign(TextAlign.Center)
        }
        .width('100%')
        .margin({ top: 50 })
      } else {
        List({ space: 10 }) {
          ForEach(this.members, (member: DeviceStatusData) => {
            ListItem() {
              this.memberCard(member)
            }
          }, (member: DeviceStatusData) => `${member.deviceId}-${member.timestamp}`)
        }
        .width('100%')
        .layoutWeight(1)
        }
      }
    }
    .width('100%')
    .height('100%')
  }

  // ---------- 未绑定视图 ----------

  @Builder
  bindView() {
    Column() {
      Text('加入一个家庭')
        .fontSize(16)
        .fontWeight(FontWeight.Medium)
        .margin({ top: 40, bottom: 8 })

      Text('创建家庭生成邀请码, 或输入家人分享的邀请码加入。加入后即可实时查看彼此的位置与运动状态。')
        .fontSize(12)
        .fontColor('#999999')
        .textAlign(TextAlign.Center)
        .padding({ left: 8, right: 8 })

      Column() {
        Text('我的昵称')
          .fontSize(13)
          .fontColor('#666666')
          .width('100%')
        TextInput({ text: this.myNickname, placeholder: '如: 爸爸 / 妈妈 / 女儿' })
          .height(44)
          .fontSize(14)
          .margin({ top: 6 })
          .onChange((value: string) => {
            this.myNickname = value;
          })

        Text('邀请码 (加入已有家庭时填写)')
          .fontSize(13)
          .fontColor('#666666')
          .width('100%')
          .margin({ top: 14 })
        TextInput({ text: this.inputCode, placeholder: '6 位邀请码, 创建家庭则留空' })
          .height(44)
          .fontSize(16)
          .letterSpacing(3)
          .maxLength(6)
          .margin({ top: 6 })
          .onChange((value: string) => {
            this.inputCode = value.toUpperCase();
          })

        Row({ space: 12 }) {
          Button(this.binding ? '处理中…' : '创建家庭')
            .layoutWeight(1)
            .height(44)
            .fontSize(15)
            .backgroundColor('#185FA5')
            .enabled(!this.binding)
            .onClick(() => {
              this.createFamily();
            })
          Button(this.binding ? '处理中…' : '加入家庭')
            .layoutWeight(1)
            .height(44)
            .fontSize(15)
            .backgroundColor('#1D9E75')
            .enabled(!this.binding)
            .onClick(() => {
              this.joinFamily();
            })
        }
        .width('100%')
        .margin({ top: 20 })

        if (this.bindMsg.length > 0) {
          Text(this.bindMsg)
            .fontSize(13)
            .fontColor('#D85A30')
            .margin({ top: 14 })
            .textAlign(TextAlign.Center)
            .width('100%')
        }
      }
      .width('100%')
      .padding(16)
      .margin({ top: 20 })
      .borderRadius(12)
      .backgroundColor('#F5F7FA')
    }
    .width('100%')
    .height('100%')
    .padding({ left: 16, right: 16 })
  }

  // ---------- 全屏空白网格地图覆盖层 ----------
  // 命名围栏对话框
  @Builder
  nameDialog() {
    Column({ space: 10 }) {
      Text('命名围栏')
        .fontSize(16)
        .fontWeight(FontWeight.Bold)
        .fontColor(Theme.TEXT)
      TextInput({ text: this.fenceName, placeholder: '如: 家 / 学校 / 小区' })
        .height(44)
        .fontSize(14)
        .onChange((value: string) => {
          this.fenceName = value;
        })
      Text('围栏范围: 拖拽框出的矩形区域')
        .fontSize(11)
        .fontColor(Theme.TEXT2)
      Row({ space: 10 }) {
        Button('取消')
          .layoutWeight(1)
          .height(40)
          .fontSize(14)
          .backgroundColor('#B9BFC8')
          .onClick(() => {
            this.namingFence = false;
            this.fenceMode = false;
            this.drawCornerCount = 0;
          })
        Button('保存围栏')
          .layoutWeight(1)
          .height(40)
          .fontSize(14)
          .backgroundColor('#185FA5')
          .onClick(() => {
            this.saveNamedFence();
          })
      }
    }
    .width('80%')
    .padding(16)
    .borderRadius(16)
    .backgroundColor('#FFFFFF')
    .shadow({ radius: 20, color: 'rgba(0,0,0,0.25)', offsetX: 0, offsetY: 4 })
  }

  @Builder
  mapOverlay() {
    // 全屏真地图上的悬浮控件: 顶栏(新建围栏/删除/关闭) + 提示 + 围栏chips
    Column() {
      Row({ space: 8 }) {
        Text('🗺️ 家庭位置')
          .fontSize(15)
          .fontWeight(FontWeight.Bold)
          .fontColor(Theme.TEXT)
          .layoutWeight(1)
        if (this.selectedFenceId.length > 0) {
          Button('🗑 删除围栏')
            .height(30)
            .fontSize(12)
            .padding({ left: 10, right: 10 })
            .backgroundColor('#C0392B')
            .onClick(() => {
              this.confirmDeleteFence();
            })
        }
        Button(this.fenceMode ? '取消画围栏' : '📐 新建围栏')
          .height(30)
          .fontSize(12)
          .padding({ left: 10, right: 10 })
          .backgroundColor(this.fenceMode ? '#C0392B' : '#185FA5')
          .onClick(() => {
            this.fenceMode = !this.fenceMode;
            this.drawCornerCount = 0;
            if (this.fenceMode) {
              this.selectedFenceId = '';
              this.updateFenceOverlays(); // 取消选中高亮
            }
          })
        Button('✕')
          .height(30)
          .fontSize(13)
          .padding({ left: 12, right: 12 })
          .backgroundColor(Theme.TEXT2)
          .onClick(() => {
            this.collapseMap();
          })
      }
      .width('100%')
      .padding(10)

      if (this.fenceMode) {
        Text('🖐 按住地图拖动, 框出矩形区域后松手')
          .fontSize(12)
          .fontColor('#C0392B')
          .padding(8)
          .borderRadius(8)
          .backgroundColor('rgba(255,255,255,0.95)')
      }

      // 围栏chips: 点选 -> 对应覆盖物红色高亮 + 出现删除按钮; 再点取消选中
      if (this.fences.length > 0) {
        Scroll() {
          Row({ space: 6 }) {
            ForEach(this.fences, (f: FenceInfo) => {
              Text((f.id === this.selectedFenceId ? '🔴 ' : '📐 ') + f.name)
                .fontSize(12)
                .fontColor(f.id === this.selectedFenceId ? '#FFFFFF' : '#185FA5')
                .padding({ left: 10, right: 10, top: 5, bottom: 5 })
                .borderRadius(14)
                .backgroundColor(f.id === this.selectedFenceId ? '#C0392B' : '#EAF1F8')
                .onClick(() => {
                  this.selectFence(f.id);
                })
            }, (f: FenceInfo) => `${f.id}-${f.id === this.selectedFenceId ? 's' : 'n'}`)
          }
        }
        .scrollable(ScrollDirection.Horizontal)
        .width('100%')
        .padding({ left: 10, right: 10 })
      }
    }
    .width('100%')
    .padding({ top: 8 })
  }

  build() {
    Stack({ alignContent: Alignment.Top }) {
      Column({ space: 10 }) {
        if (this.familyCode.length > 0) {
          this.boundView()
        } else {
          this.bindView()
        }
      }
      .padding({ left: 16, right: 16, bottom: 12 })
      .width('100%')
      .height('100%')
      .backgroundColor('#F5F7FA')

      // 围栏拖拽绘制层: 覆盖地图, PanGesture 抢过 Tabs 的滑动
      if (this.mapExpanded && this.fenceMode) {
        Column()
          .width('100%')
          .height('100%')
          .backgroundColor('rgba(0,0,0,0.001)')
          .gesture(
            PanGesture({ fingers: 1, distance: 1 })
              .onActionStart((e: GestureEvent) => {
                if (e.fingerList.length > 0) {
                  this.dragX1 = e.fingerList[0].localX;
                  this.dragY1 = e.fingerList[0].localY;
                  this.dragX2 = this.dragX1;
                  this.dragY2 = this.dragY1;
                  this.dragActive = true;
                }
              })
              .onActionUpdate((e: GestureEvent) => {
                if (e.fingerList.length > 0) {
                  this.dragX2 = e.fingerList[0].localX;
                  this.dragY2 = e.fingerList[0].localY;
                }
              })
              .onActionEnd(() => {
                this.dragActive = false;
                this.finishDragRect();
              })
              .onActionCancel(() => {
                this.dragActive = false;
              })
          )

        if (this.dragActive) {
          Column()
            .position({
              x: Math.min(this.dragX1, this.dragX2),
              y: Math.min(this.dragY1, this.dragY2)
            })
            .width(Math.abs(this.dragX2 - this.dragX1))
            .height(Math.abs(this.dragY2 - this.dragY1))
            .backgroundColor('rgba(24,95,165,0.15)')
            .border({ width: 2, color: '#185FA5', style: BorderStyle.Dashed })
            .hitTestBehavior(HitTestMode.None)
        }
      }

      if (this.mapExpanded) {
        this.mapOverlay()
      }

      if (this.namingFence) {
        // 命名围栏对话框: 全屏半透明底 + 居中
        Column() {
          this.nameDialog()
        }
        .width('100%')
        .height('100%')
        .justifyContent(FlexAlign.Center)
        .alignItems(HorizontalAlign.Center)
        .backgroundColor('rgba(0,0,0,0.35)')
      }

      if (this.reportTarget !== null) {
        // 成员日报轨迹覆盖层: 点成员卡片上的"日报轨迹"打开
        Column() {
          ReportView({
            targetDeviceId: this.reportTarget.deviceId,
            targetNickname: this.reportTarget.nickname,
            onBack: () => {
              this.reportTarget = null;
            }
          })
        }
        .width('100%')
        .height('100%')
        .backgroundColor('#F5F7FA')
      }
    }
    .width('100%')
    .height('100%')
  }
}

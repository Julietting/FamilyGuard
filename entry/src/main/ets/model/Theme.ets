// 家庭守护 2.0 设计系统 (统一设计语言)
// 颜色/圆角/间距/字体 全部走这里, 页面组件不再散落魔法值

export class Theme {
  // 主色板
  public static readonly BRAND: string = '#2878E8';   // 品牌蓝
  public static readonly SAFE: string = '#16A580';    // 安全绿
  public static readonly WARN: string = '#F0A43A';    // 提醒橙
  public static readonly DANGER: string = '#F04444';  // 紧急红
  // 背景与表面
  public static readonly BG: string = '#F5F7FA';      // 页面背景
  public static readonly CARD: string = '#FFFFFF';    // 卡片背景
  public static readonly SURFACE: string = '#EEF2F7'; // 辅助区域
  // 文字
  public static readonly TEXT: string = '#252A31';    // 主文字
  public static readonly TEXT2: string = '#858D98';   // 辅助文字
  public static readonly DIVIDER: string = '#E7EBF0'; // 分割线
  // 圆角
  public static readonly R_CARD: number = 20;
  public static readonly R_BLOCK: number = 14;
  public static readonly R_BTN: number = 14;
  // 头部渐变 (品牌蓝体系, 全页统一)
  public static readonly HEAD_FROM: string = '#2878E8';
  public static readonly HEAD_TO: string = '#4D96F0';
}

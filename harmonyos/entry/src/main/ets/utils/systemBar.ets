// 系统栏（状态栏/导航条）配色统一封装（ADR ⑪ 平台能力封装）
// 消除 Index / EntryAbility 两处重复的 setWindowSystemBarProperties 散写。
// 透明露出页面背景晕染，内容色随主题取反（dark 主题下自动浅色），使系统栏与北极星背景融为一体。
import { window } from '@kit.ArkUI';
import { themeTokens, SYS_BAR_TRANSPARENT } from '../theme';

// 把系统栏配色同步为当前主题：状态栏/导航条透明 + 内容色取 textPrimary（暗色主题自动反白）。
// win 为 null 时安全跳过（窗口尚未就绪），调用方无需判空。
export function applySystemBarProperties(win: window.Window | null, theme: string): void {
  if (!win) {
    return;
  }
  const t = themeTokens(theme);
  win.setWindowSystemBarProperties({
    statusBarColor: SYS_BAR_TRANSPARENT,
    statusBarContentColor: t.textPrimary,
    navigationBarColor: SYS_BAR_TRANSPARENT,
    navigationBarContentColor: t.textPrimary
  }).catch(() => {});
}

// 顶部状态栏与页面内容之间的额外留白(vp)：沉浸全屏下状态栏悬浮在顶部，
// 默认 statusBarH 正好贴着状态栏底缘，略加一点呼吸感，避免内容离状态栏过近。
const STATUS_BAR_TOP_EXTRA: number = 8;

// 顶部状态栏高度(vp)：全屏沉浸下状态栏悬浮在顶部，顶部 pill 需主动避让，否则被时间/电量盖住或贴顶。
export function getStatusBarHeight(win: window.Window): number {
  return px2vp(win.getWindowAvoidArea(window.AvoidAreaType.TYPE_SYSTEM).topRect.height) + STATUS_BAR_TOP_EXTRA;
}

// 底部导航手势条安全区高度(vp)：键盘回调 height 从屏幕最底算、含此区，需单独读取以扣除，使输入区贴键盘顶。
export function getNavSafeHeight(win: window.Window): number {
  return px2vp(win.getWindowAvoidArea(window.AvoidAreaType.TYPE_NAVIGATION_INDICATOR).bottomRect.height);
}

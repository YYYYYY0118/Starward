// 键盘避让封装（ADR ⑪ 平台能力封装）
// 统一处理"全屏沉浸 + 关闭系统自动避让(KeyboardAvoidMode.NONE) + 监听键盘高度手动顶起输入区
// + 平滑 animateTo + 卸载注销"的散装逻辑，消费者把底部输入区用尾随闭包包一层即可，加新输入页零复制。
// 同时读取顶部状态栏高度经 @Link 回传，供页面顶部 pill 避让（全屏沉浸下状态栏悬浮在顶部）。
// ⚠️ 实测：键盘回调 height 从屏幕最底算、含底部导航手势条安全区，须扣除 navSafeHeight + 输入法工具栏高度。
import { window, KeyboardAvoidMode } from '@kit.ArkUI';
import { uiTokens } from '../theme';
import { getStatusBarHeight, getNavSafeHeight } from '../utils/systemBar';

@Component
export struct KeyboardAware {
  @State bottom: number = 12;       // 输入区底部 margin(vp)：键盘弹起时顶到键盘上方，收起为 12
  @Link statusBarH: number;         // 顶部状态栏高度(vp)，回传父组件供顶部 pill 避让
  // 键盘可见状态回传（可选）：父组件据此决定是否隐藏全屏居中的空状态插画，
  // 避免键盘弹起后底部输入区上移到屏幕中部与居中插画视觉重叠被遮挡。
  onKeyboardActiveChange?: (active: boolean) => void;
  // 键盘抬升高度回传（可选，vp）：输入区被顶起的实际高度；父组件据此给消息列表
  // 加等量底部内边距，使焦点输入框滚到键盘上方时不被遮挡。
  onKeyboardHeightChange?: (h: number) => void;
  @BuilderParam content: () => void;

  private win: window.Window | null = null;
  private navSafeHeight: number = 0; // 底部导航手势条安全区高度(vp)

  // 键盘高度变化回调（箭头函数属性，保证 off 时引用一致 + this 绑定）
  private onKeyboard: (height: number) => void = (height: number): void => {
    const raw: number = height > 0 ? px2vp(height) - this.navSafeHeight - uiTokens.keyboardToolbarH : 12;
    const target: number = raw > 12 ? raw : 12;
    // 键盘可见即回传 active（height>0），供父组件隐藏全屏居中空状态插画（立即回传，不等避让动画）
    if (this.onKeyboardActiveChange !== undefined) {
      this.onKeyboardActiveChange(height > 0);
    }
    // 抬升高度回传（vp）：键盘收起传 0，弹起传输入区被顶起的实际高度，供消息区加等量底部内边距
    if (this.onKeyboardHeightChange !== undefined) {
      this.onKeyboardHeightChange(height > 0 ? target : 0);
    }
    // 平滑过渡，避免直接赋值造成的跳动
    this.getUIContext().animateTo({ duration: 250, curve: Curve.EaseOut }, () => {
      this.bottom = target;
    });
  };

  aboutToAppear(): void {
    // 接管键盘避让：关闭系统自动避让（NONE），由本组件监听键盘高度动态把底部输入区顶到键盘上方，
    // 避免系统 OFFSET/RESIZE 把底部 TabBar 固定底栏一起上移后压住输入区
    this.getUIContext().setKeyboardAvoidMode(KeyboardAvoidMode.NONE);
    window.getLastWindow(getContext(this)).then((win: window.Window) => {
      this.win = win;
      // 全屏沉浸下状态栏悬浮在顶部，顶部 pill 需主动避让其高度
      this.statusBarH = getStatusBarHeight(win);
      // 键盘回调高度从屏幕最底算起，含底部导航手势条安全区，须单独读取以扣除
      this.navSafeHeight = getNavSafeHeight(win);
      win.on('keyboardHeightChange', this.onKeyboard);
    }).catch(() => {});
  }

  aboutToDisappear(): void {
    if (this.win) {
      this.win.off('keyboardHeightChange', this.onKeyboard);
      this.win = null;
    }
  }

  build(): void {
    Column() {
      this.content();
    }
    .margin({ bottom: this.bottom })
    .width('100%')
  }
}

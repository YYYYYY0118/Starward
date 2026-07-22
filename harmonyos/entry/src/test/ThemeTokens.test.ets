// Hypium 单元测试：theme.uiTokens（跨主题通用视觉令牌，集中收口"反复微调"的常量）
// 路径：entry/src/test/ThemeTokens.test.ets
// 运行：DevEco → Local Test（host 模式，无需模拟器/真机，可 CI）
// 仅测 uiTokens 常量（纯 number/string，零 ArkUI 依赖，绝对安全）；
// themeTokens(t) 返回对象含 BlurStyle.NONE 等 ArkUI 运行时值，放 Instrument 测试更稳妥，本轮不测。
// ⚠️ Hypium 用例名（describe/it 首参）必须是 [a-zA-Z][a-zA-Z0-9_.]* 的 ASCII 标识符。
import { describe, it, expect, DEFAULT } from '@ohos/hypium';
import { uiTokens } from '../main/ets/theme';

export default function themeTokensTest() {
  describe('uiTokens', () => {
    // 圆角令牌（卡片/胶囊/选项/ Sheet）
    it('radii', DEFAULT, () => {
      expect(uiTokens.cardRadius).assertEqual(16);
      expect(uiTokens.pillRadius).assertEqual(99);
      expect(uiTokens.optionRadius).assertEqual(12);
      expect(uiTokens.sheetRadius).assertEqual(16);
    });

    // 线宽令牌（分隔线/卡片描边/选项框）
    it('border_widths', DEFAULT, () => {
      expect(uiTokens.dividerWidth).assertEqual(0.5);
      expect(uiTokens.cardBorderWidth).assertEqual(1);
      expect(uiTokens.optionBorderWidth).assertEqual(0.5);
    });

    // 强调/警示色（跨主题固定，防漂移）
    it('accents_and_danger', DEFAULT, () => {
      expect(uiTokens.accentGold).assertEqual('#8C6D36');
      expect(uiTokens.dangerColor).assertEqual('#E5524E');
    });

    // 布局 vp 常量（输入区避让/键盘工具栏/ TabBar 抬高）
    it('layout_vp', DEFAULT, () => {
      expect(uiTokens.chatScrollBottomPad).assertEqual(90);
      expect(uiTokens.keyboardToolbarH).assertEqual(20);
      expect(uiTokens.tabBarLift).assertEqual(16);
    });
  });
}

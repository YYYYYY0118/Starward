import { describe, it, expect } from '@ohos/hypium';
import { themeTokens } from '../../../main/ets/theme';

// Instrument 纯函数测试：themeTokens(t) 返回的 ThemeTokens 含 BlurStyle.NONE（ArkUI 全局枚举），
// 仅在设备运行时（Instrument 环境）可安全加载与求值——Local Test 的 host 模式会静默崩溃（10505001 / 00308018）。
// 本测试不拉起任何 Ability、不用 findComponent，直接 import 被测模块调用纯函数断言。
export default function themeTokensTest(): void {
  describe('ThemeTokensRuntime', () => {
    it('warm_is_light_with_expected_tokens', 0, () => {
      const t = themeTokens('warm');
      expect(t.isDark).assertFalse();
      expect(t.textPrimary).assertEqual('#1D1D1F');
      expect(t.cardBg).assertEqual('#FFFFFF');
      expect(t.cardBlurStyle === BlurStyle.NONE).assertTrue();
    });

    it('dark_is_dark_with_expected_tokens', 0, () => {
      const t = themeTokens('dark');
      expect(t.isDark).assertTrue();
      expect(t.textPrimary).assertEqual('#F2F2F7');
      expect(t.cardBlurStyle === BlurStyle.NONE).assertTrue();
    });

    it('paper_is_light', 0, () => {
      const t = themeTokens('paper');
      expect(t.isDark).assertFalse();
      expect(t.pageBg).assertEqual('#FBF8F1');
    });

    it('default_liquid_card_transparent', 0, () => {
      const t = themeTokens('liquid');
      expect(t.cardBg).assertEqual('transparent');
      expect(t.isDark).assertFalse();
    });

    it('all_four_themes_cardBlurStyle_NONE', 0, () => {
      const names: string[] = ['warm', 'dark', 'paper', 'liquid'];
      for (const name of names) {
        expect(themeTokens(name).cardBlurStyle === BlurStyle.NONE).assertTrue();
      }
    });
  });
}

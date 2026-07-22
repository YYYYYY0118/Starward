// 主题材质令牌（v2：液态玻璃 / 暖调玻璃 / 暗黑 / 精致纸本）
// 从 models.ts 拆出：数据模型与视觉主题令牌解耦，二者职责分离、互不依赖。
// 主题驱动背景晕染 + 关键前景色；ArkUI 的 $r 资源是编译期绑定，运行时切换需用状态变量。
// 注意：BlurStyle / ResourceColor 为 ArkUI 全局类型，无需 import（默认导入会触发 10505001 / 00308018 静默崩溃）。

export type ThemeName = 'liquid' | 'warm' | 'dark' | 'paper';

// 系统状态栏 / 导航栏透明色（8 位 hex，带 alpha 通道；全透使页面背景晕染透出）。
// 用于 window.setWindowSystemBarProperties 的 statusBarColor / navigationBarColor。
// ⚠️ ArkUI 的 8 位 hex 按 #AARRGGBB 解析；若写 #RRGGBBAA 会把 alpha 当成颜色，导致透明色变成实心色。
// 需要半透明时建议统一用 rgba(r,g,b,a)，避免踩坑。
export const SYS_BAR_TRANSPARENT: string = '#00000000';

export interface ThemeTokens {
  bgColors: [ResourceColor, number][]; // 背景径向晕染（从中心到边缘）
  cardBg: string;               // 卡片/输入区底色（liquid 下 transparent，仅作兜底；玻璃感由 cardGrad 渐变提供）
  cardBlurStyle: BlurStyle;      // 卡片玻璃材质：liquid/warm/dark/paper 均 NONE（Mate X5 上 app 内系统模糊路径不可用，玻璃改视觉模拟）
  cardGrad: [ResourceColor, number][]; // 卡片玻璃渐变（liquid 折射高光，其余主题纯色等效）
  sheetBg: string;               // 底部详情 Sheet 不透明底色（星图页目标详情 Sheet 不用玻璃，需不透明）
  textPrimary: string;           // 主文字
  textSecondary: string;         // 次文字
  textTertiary: string;
  tabActive: string;           // 选中页签颜色（亮色主题实心黑，暗色主题回退浅色保证可见）         // 弱文字
  bubbleAi: string;             // AI 气泡底色（草稿卡/星图仍用，AI 正文已改平铺不用）
  userBubbleBg: string;         // 用户消息气泡底色（柔和灰，随主题温感变化）
  pageBg: string;                // 兜底底色
  isDark: boolean;
  inputBg: ResourceColor;       // 输入框底色（保留，后续可复用）
  inputBorder: ResourceColor;   // 输入框边框（含透明）
  inputPh: string;              // 占位符颜色
  sendGrad: [ResourceColor, number][]; // 发送按钮渐变（180deg 用 colors）
  sendText: string;             // 发送按钮文字色
  inputAreaBg: ResourceColor;   // 输入区外层实色背景（消息滚到其下方自然遮挡）
  inputAreaGrad: [ResourceColor, number][]; // 输入区玻璃渐变（liquid 折射高光，其余主题纯色等效）
  themeDot: string;             // 主题材质指示圆点颜色（原 ChatPage.themeDot 复制，收回单真相）
  textInk: string;              // 强调型深色文字（亮 #2B2620，暗回退 textPrimary）
  optionBtnBg: string;          // 选项按钮未选中底色（亮 #FFFFFF / 暗 rgba(255,255,255,0.08)）
  statusCardBg: string;         // 顶部状态轮播卡暖黄奶油底（亮 #FAFCE6 / 暗 cardBg）
  statusCardBorder: string;     // 状态卡描边（亮 #E8D49E / 暗透明）
  cardBorder: string;            // 通用卡片描边（重试提示条等）
  ctaGrad: [ResourceColor, number][]; // 空状态主行动按钮（CTA）渐变（对齐 iOS 设计稿，随主题变化）
  ctaText: string;                   // CTA 文字色
  emptyStar: string;                 // 空状态星形插画色（柔和，随主题弱化）
}

// 跨主题通用视觉令牌（不随主题变化，集中收口"反复微调"的视觉常量）
export interface UiTokens {
  cardRadius: number;          // 通用卡片圆角
  pillRadius: number;          // 胶囊 / 圆形按钮圆角
  optionRadius: number;        // 选项卡片（主题类型）圆角
  sheetRadius: number;         // 底部详情 Sheet 圆角
  optionBorderWidth: number;   // 选项框（人设 / 主题）线宽（1.5↔1↔0.5 反复，改此一处即可）
  cardBorderWidth: number;     // 通用卡片描边线宽
  dividerWidth: number;        // 分隔线线宽
  dividerColorLight: string;   // 亮色主题分隔线
  dividerColorDark: string;    // 暗黑主题分隔线
  optionBorderLight: string;   // 选项未选中描边（亮）
  optionBorderDark: string;    // 选项未选中描边（暗）
  selectedBorderLight: string; // 选项选中描边（亮，同背景）
  selectedBorderDark: string;  // 选项选中描边（暗，同背景）
  listSpace: number;           // 列表项纵向间距
  hangarDashLight: string;     // 候航区虚线（亮）
  hangarDashDark: string;      // 候航区虚线（暗）
  accentGold: string;          // 金棕强调色（日检视标签/标题，跨主题固定）
  accentGoldSoft: string;      // 金棕弱化色（分隔点）
  selectedBtnBg: string;       // 选项选中态底色（近黑 #1D1D1F）
  selectedBtnText: string;     // 选项选中态文字色（白）
  userBubbleText: string;      // 用户气泡文字色（白）
  transparent: string;         // 全透明（输入框底色等）
  dangerColor: string;         // 警示/破坏性操作色（删除按钮，跨主题固定红）
  cardBorderLight: string;     // 卡片描边（亮 #E1E5EC）
  cardBorderDark: string;      // 卡片描边（暗 rgba(255,255,255,0.12)）
  cardBorderLightSoft: string; // 卡片淡描边（亮 rgba(0,0,0,0.06)）
  btnBorderLight: string;      // 选项按钮描边（亮 rgba(0,0,0,0.08)）
  btnBorderDark: string;       // 选项按钮描边（暗 rgba(255,255,255,0.18)）
  chatScrollBottomPad: number; // ChatPage 消息 Scroll 底部内边距，避免最后一条消息被输入区盖住（vp）
  keyboardToolbarH: number;   // 输入法工具栏/候选栏高度(vp)；键盘回调 height 含此区，贴字母区需额外扣除
  tabBarLift: number;         // TabBar 整体抬高量(vp)：把 TabBar 内容上抬、避开底部手势热区防误触回桌面（固定值，不依赖系统安全区读数）
}

export const uiTokens: UiTokens = {
  cardRadius: 16,
  pillRadius: 99,
  optionRadius: 12,
  sheetRadius: 16,
  optionBorderWidth: 0.5,      // 当前文件现状（人设 / 主题选项框线）
  cardBorderWidth: 1,
  dividerWidth: 0.5,
  dividerColorLight: '#E5E5EA',
  dividerColorDark: 'rgba(255,255,255,0.10)',
  optionBorderLight: '#C8C8D4',
  optionBorderDark: 'rgba(255,255,255,0.28)',
  selectedBorderLight: '#1C1C1E',
  selectedBorderDark: '#FFFFFF',
  listSpace: 12,
  hangarDashLight: '#EDEDF3',
  hangarDashDark: 'rgba(255,255,255,0.06)',
  accentGold: '#8C6D36',
  accentGoldSoft: '#B8A47D',
  selectedBtnBg: '#1D1D1F',
  selectedBtnText: '#FFFFFF',
  userBubbleText: '#FFFFFF',
  transparent: 'rgba(255,255,255,0)',
  cardBorderLight: '#E1E5EC',
  cardBorderDark: 'rgba(255,255,255,0.12)',
  cardBorderLightSoft: 'rgba(0,0,0,0.06)',
  btnBorderLight: 'rgba(0,0,0,0.08)',
  btnBorderDark: 'rgba(255,255,255,0.18)',
  chatScrollBottomPad: 90,
  keyboardToolbarH: 20,
  tabBarLift: 16,              // TabBar 抬高(vp)：固定 16vp，视觉贴底且留防误触余量（不再读系统安全区）
  dangerColor: '#E5524E'        // 警示红（跨主题固定）
};

export function themeTokens(t: string): ThemeTokens {
  switch (t) {
    case 'warm': // 暖调玻璃：暖橙粉米
      return {
        bgColors: [['#FCEFE3', 0.0], ['#FBE6DE', 0.4], ['#FBF4E6', 0.72], ['#FCF8F2', 1.0]],
        cardBg: '#FFFFFF',
        cardBlurStyle: BlurStyle.NONE,
        cardGrad: [['#FFFFFF', 0.0], ['#FFFFFF', 1.0]],
        sheetBg: '#FFFFFF',
        textPrimary: '#1D1D1F',
        textSecondary: '#6E6E73',
        textTertiary: '#86868B',
        tabActive: '#000000',
        bubbleAi: '#F2F2F7',
        userBubbleBg: '#ECEAE6',
        pageBg: '#FCF8F2',
        isDark: false,
        inputBg: 'rgba(255,253,246,0.55)',
        inputBorder: 'rgba(90,70,40,0.2)',
        inputPh: '#8d7a5e',
          sendGrad: [['#8a5c10', 0.0], ['#8a5c10', 1.0]],
          ctaGrad: [['#4a3d2a', 0.0], ['#332a1c', 1.0]],
          ctaText: '#fbf3e0',
          emptyStar: '#c2b39a',
          sendText: '#fdf6e8',
          inputAreaBg: '#FCF8F2',
          inputAreaGrad: [['#FCF8F2', 0.0], ['#FCF8F2', 1.0]],
          themeDot: '#F7C97E',
          textInk: '#2B2620',
          optionBtnBg: '#FFFFFF',
          statusCardBg: '#FAFCE6',
          statusCardBorder: '#E8D49E',
          cardBorder: 'rgba(0,0,0,0.08)'
        };
    case 'dark': // 暗黑：深蓝灰 + 微光
      return {
        bgColors: [['#2A2A3E', 0.0], ['#1F1F30', 0.45], ['#16161F', 0.8], ['#0F0F16', 1.0]],
        cardBg: '#1C1C28',
        cardBlurStyle: BlurStyle.NONE,
        cardGrad: [['#1C1C28', 0.0], ['#1C1C28', 1.0]],
        sheetBg: '#1C1C28',
        textPrimary: '#F2F2F7',
        textSecondary: '#AEAEB2',
        textTertiary: '#8E8E93',
        tabActive: '#F2F2F7',
        bubbleAi: '#2A2A38',
        userBubbleBg: '#3A3A3C',
        pageBg: '#0F0F16',
        isDark: true,
        inputBg: '#201b12',
        inputBorder: 'rgba(235,200,120,0.28)',
        inputPh: '#8a7c62',
          sendGrad: [['#e9b64d', 0.0], ['#c08a1e', 1.0]],
          ctaGrad: [['#e9b64d', 0.0], ['#c08a1e', 1.0]],
          ctaText: '#241a06',
          emptyStar: '#6b604c',
          sendText: '#241a06',
          inputAreaBg: '#0F0F16',
          inputAreaGrad: [['#0F0F16', 0.0], ['#0F0F16', 1.0]],
          themeDot: '#1D1D1F',
          textInk: '#F2F2F7',
          optionBtnBg: 'rgba(255,255,255,0.08)',
          statusCardBg: '#1C1C28',
          statusCardBorder: 'rgba(0,0,0,0)',
          cardBorder: 'rgba(255,255,255,0.1)'
        };
    case 'paper': // 精致纸本：米白纸感，几乎纯色
      return {
        bgColors: [['#FBF7EF', 0.0], ['#F7F1E6', 0.4], ['#FDFBF6', 0.72], ['#FBF8F1', 1.0]],
        cardBg: '#FFFFFF',
        cardBlurStyle: BlurStyle.NONE,
        cardGrad: [['#FFFFFF', 0.0], ['#FFFFFF', 1.0]],
        sheetBg: '#FFFFFF',
        textPrimary: '#2B2620',
        textSecondary: '#7A7066',
        textTertiary: '#9A9088',
        tabActive: '#000000',
        bubbleAi: '#F4EFE6',
        userBubbleBg: '#ECE7DD',
        pageBg: '#FBF8F1',
        isDark: false,
        inputBg: '#fffdf6',
        inputBorder: 'rgba(90,70,40,0.2)',
        inputPh: '#98876d',
          sendGrad: [['#c8922e', 0.0], ['#a9720f', 1.0]],
          ctaGrad: [['#8a5c10', 0.0], ['#8a5c10', 1.0]],
          ctaText: '#fdf6e8',
          emptyStar: '#b4a488',
          sendText: '#fdf6e8',
          inputAreaBg: '#FBF8F1',
          inputAreaGrad: [['#FBF8F1', 0.0], ['#FBF8F1', 1.0]],
          themeDot: '#F5F0E8',
          textInk: '#2B2620',
          optionBtnBg: '#FFFFFF',
          statusCardBg: '#FAFCE6',
          statusCardBorder: '#E8D49E',
          cardBorder: 'rgba(0,0,0,0.08)'
        };
    default: // liquid 液态玻璃：淡紫蓝绿极光
      return {
        bgColors: [['#00000000', 0.0], ['#00000000', 0.4], ['#00000000', 0.72], ['#00000000', 1.0]],
        cardBg: 'transparent',
        cardBlurStyle: BlurStyle.NONE,
        cardGrad: [['rgba(255,255,255,0.6)', 0.0], ['rgba(255,255,255,0.34)', 0.5], ['rgba(255,255,255,0.18)', 1.0]],
        sheetBg: '#FFFFFF',
        textPrimary: '#1D1D1F',
        textSecondary: '#6E6E73',
        textTertiary: '#86868B',
        tabActive: '#000000',
        bubbleAi: '#F2F2F7',
        userBubbleBg: '#EDEDF2',
        pageBg: '#FAFAFC',
        isDark: false,
        inputBg: 'rgba(255,255,255,0.5)',
        inputBorder: 'rgba(255,255,255,0.6)',
        inputPh: '#8a8a92',
          sendGrad: [['#1d1d1f', 0.0], ['#1d1d1f', 1.0]],
          ctaGrad: [['#1d1d1f', 0.0], ['#1d1d1f', 1.0]],
          ctaText: '#ffffff',
          emptyStar: '#a0a0a8',
          sendText: '#ffffff',
          inputAreaBg: '#FAFAFC',
          inputAreaGrad: [['#FAFAFC', 0.0], ['#FAFAFC', 1.0]],
          themeDot: '#AECBFA',
          textInk: '#2B2620',
          optionBtnBg: '#FFFFFF',
          statusCardBg: '#FAFCE6',
          statusCardBorder: '#E8D49E',
          cardBorder: 'rgba(0,0,0,0.08)'
        };
  }
}

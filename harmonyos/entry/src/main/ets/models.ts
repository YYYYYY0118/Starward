// 数据模型：F0–F10 概念在客户端的投影（当前为本地 mock，后续接 RDB / 后端）
// 路径：entry/src/main/ets/models.ts
// v0.4 / iOS-v2 设计图对齐：看板→星图、停车场→候航区、引入北极星指标/里程碑/星尘/星徽

export type GoalType = 'long' | 'short';
export type Health = 'green' | 'yellow' | 'red';
export type TodayStatus = 'none' | 'done' | 'partial' | 'skipped';

// 里程碑状态（长期目标的进度骨架）
export type MilestoneStatus = 'done' | 'active' | 'paused' | 'todo';

export interface Milestone {
  id: string;
  title: string;
  status: MilestoneStatus; // done 已完成 / active 进行中 / paused 已停滞 / todo 未开始
  note?: string;            // 进度说明，如「预计 9 月」「模拟达成」
}

export interface TodayTask {
  title: string;        // 今日任务名，如「单词」
  question: string;     // 问句，如「背了没有？」
  options: string[];     // 快捷选项，默认 ['完成', '做了一部分', '没做...']
  status: TodayStatus;   // 今日打卡状态
  streakDays: number;    // 连续天数（卡片内显示）
}

export interface Goal {
  id: string;
  title: string;
  type: GoalType;
  progress: number;        // 0-100
  health: Health;           // 亮度即健康（F9）
  nextAction: string;
  streakDays?: number;     // 连续收星天数（连续之光，F9）
  // —— v2 星图扩展 ——
  polaris?: string;        // 北极星指标（长期目标专属，如「雅思总分 7.0 · 模考当前 6.5」）
  milestones?: Milestone[];// 里程碑（长期目标，如 M1/M2/M3）
  currentActions?: string[];// 当前行动清单（长期当前阶段 / 短期冲刺皆可复用）
  dueDays?: number;        // 短期冲刺截止 D-day（如 D-14）
  stardust?: number;       // 已沉淀星尘（F9，行动累计）
  badges?: string[];       // 已获星徽（F9，仅在结构节点颁发）
  archived?: boolean;      // 是否已体面归档
  todayTask?: TodayTask;   // 今日打卡任务（F2 日检视）
  // —— 详情弹窗扩展 ——
  startDate?: string;      // 开始日期，如 2026-06-01
  endDate?: string;        // 目标日期，如 2026-10
  aiAssessment?: string;   // AI 可行性评估结论
}

// 候航区项（v2 将原「停车场」改名为「候航区」：暂存想法，周检视回收）
export interface ParkItem {
  id: string;
  text: string;
  conflict?: string;       // 与哪个目标冲突/无关，如「与雅思冲刺时间冲突」
}

export interface AlertItem {
  id: string;
  title: string;
  detail: string;
  level: Health;           // 预警等级复用健康色
}

// 对话消息：文本 / 拆解草案 / 分支出口 三类
export type ChatKind = 'text' | 'draft' | 'branches';

export interface DraftStep {
  text: string;
  done: boolean;
}

export interface ChatMessage {
  id: string;
  role: 'ai' | 'user';
  kind: ChatKind;
  text?: string;
  draftTitle?: string;
  steps?: DraftStep[];
  branches?: string[];
}

// ---- 本地 mock 数据（对齐 iOS-v2 星图结构）----
export const goals: Goal[] = [
  // 长期目标：北极星指标 + 里程碑 + 当前行动
  {
    id: 'g1',
    title: '雅思 7 分',
    type: 'long',
    progress: 62,
    health: 'green',
    nextAction: '今晚完成 1 篇阅读精练',
    streakDays: 21,
    polaris: '雅思总分 7.0 · 模考当前 6.5',
    milestones: [
      { id: 'm1', title: 'M1 语法与词汇基础', status: 'done' },
      { id: 'm2', title: 'M2 阅读稳定 7', status: 'active', note: '模拟达成' },
      { id: 'm3', title: 'M3 听力口语冲刺', status: 'todo', note: '预计 9 月' }
    ],
    currentActions: ['精读 2 篇 / 周', '真题精练 3 套 / 周', '错题复盘'],
    stardust: 23,
    badges: ['M2 阅读稳定 7 · 达成'],
    startDate: '2026-06-01',
    endDate: '2026-10',
    aiAssessment: '每周投入约 6 小时，按当前节奏预计 10 月中旬达标 · 可行',
    todayTask: {
      title: '单词',
      question: '背了没有？',
      options: ['完成', '做了一部分', '没做...'],
      status: 'none',
      streakDays: 12
    }
  },
  {
    id: 'g2',
    title: '转行数据分析',
    type: 'long',
    progress: 38,
    health: 'yellow',
    nextAction: '明天从 10 分钟开始数据清洗',
    streakDays: 0,
    polaris: '拿到数据分析岗位 Offer',
    milestones: [
      { id: 'm1', title: 'M1 SQL + Python 基础', status: 'done' },
      { id: 'm2', title: 'M2 阅读稳定 7', status: 'paused', note: '已缩小为「完成 1 个项目的数据清洗」' },
      { id: 'm3', title: 'M3 投递与面试', status: 'todo' }
    ],
    currentActions: ['完成 1 个项目的数据清洗'],
    stardust: 11,
    archived: false,
    startDate: '2026-05-15',
    endDate: '2026-12',
    aiAssessment: '近两周投入不足 2 小时/周，按此节奏年底前难以达标。和 AI 一起纠偏？',
    todayTask: {
      title: 'SQL 练习',
      question: '今天做了吗？',
      options: ['完成', '做了一部分', '没做...'],
      status: 'none',
      streakDays: 0
    }
  },
  // 短期冲刺：行动清单 + 截止 D-day（不设里程碑）
  {
    id: 'g3',
    title: '报告冲刺',
    type: 'short',
    progress: 80,
    health: 'green',
    nextAction: '今晚内部评审',
    streakDays: 9,
    dueDays: 14,
    currentActions: ['收集数据来源', '写初稿', '内部评审'],
    stardust: 5,
    badges: ['冲刺按时完成'],
    endDate: '2026-07-28',
    aiAssessment: '每周可投入约 4 小时，14 天内完成 3 项任务 · 时间充裕',
    todayTask: {
      title: '报告初稿',
      question: '推进了吗？',
      options: ['完成', '做了一部分', '没做...'],
      status: 'none',
      streakDays: 9
    }
  },
  {
    id: 'g4',
    title: '英语连续打卡',
    type: 'short',
    progress: 71,
    health: 'green',
    nextAction: '今天背 20 个词',
    streakDays: 5,
    dueDays: 14,
    currentActions: ['背 20 个单词', '复习昨日错词'],
    endDate: '2026-07-28',
    aiAssessment: '每天约 15 分钟，14 天连续打卡可行 · 风险低',
    todayTask: {
      title: '20 个单词',
      question: '背完了吗？',
      options: ['完成', '做了一部分', '没做...'],
      status: 'none',
      streakDays: 5
    }
  },
  {
    id: 'g5',
    title: '两周读完一本书',
    type: 'short',
    progress: 10,
    health: 'yellow',
    nextAction: '今晚读前 3 章',
    dueDays: 14,
    currentActions: ['读完前 3 章', '做读书笔记', '排定剩余章节计划'],
    endDate: '2026-07-28',
    aiAssessment: '前两周进度偏慢，需每天投入约 45 分钟才能按期读完 · 建议加锁',
    todayTask: {
      title: '读书笔记',
      question: '动笔了吗？',
      options: ['完成', '做了一部分', '没做...'],
      status: 'none',
      streakDays: 2
    }
  }
];

// 候航区（原停车场）：暂存想法，周检视回收
export const parkItems: ParkItem[] = [
  { id: 'p1', text: '学一门新语言', conflict: '与雅思冲刺时间冲突' },
  { id: 'p2', text: '整理旧照片', conflict: '与当前目标无关' },
  { id: 'p3', text: '半年学会视频剪辑', conflict: '长期名额已满' },
  { id: 'p4', text: '两周私活', conflict: '与报告冲刺冲突' }
];

export const alerts: AlertItem[] = [
  { id: 'al1', title: '转行数据分析 已停滞 8 天', detail: '近两周投入不足 2 小时/周——按此节奏年底前难以达标。和 AI 一起纠偏？', level: 'yellow' }
];

// 见证人（F10.2 搭子 / 邀请解锁，mock）
export interface Witness {
  id: string;
  name: string;
  relation: string; // 关系/角色，如「学习搭子」
}

export const witnesses: Witness[] = [
  { id: 'w1', name: '小林', relation: '雅思搭子' },
  { id: 'w2', name: '阿May', relation: '健身搭子' }
];

// 收星提醒时刻（F8.1 本地通知，可选时刻，mock 默认 21:00）
export const reminderOptions: string[] = ['21:00', '21:30', '22:00'];

// 星徽册（F9）：汇总所有目标已获星徽（mock）
export const allBadges: string[] = goals.flatMap((g: Goal) => g.badges ?? []);


// ---- 主题材质（v2：液态玻璃 / 暖调玻璃 / 暗黑 / 精致纸本）----
// 主题驱动背景晕染 + 关键前景色；ArkUI 的 $r 资源是编译期绑定，运行时切换需用状态变量。
export type ThemeName = 'liquid' | 'warm' | 'dark' | 'paper';

export interface ThemeTokens {
  bgColors: [ResourceColor, number][]; // 背景径向晕染（从中心到边缘）
  cardBg: string;               // 卡片/输入区底色（liquid 下 transparent，仅作兜底；玻璃感由 cardGrad 渐变提供）
  cardBlurStyle: BlurStyle;      // 卡片玻璃材质：liquid/warm/dark/paper 均 NONE（Mate X5 上 app 内系统模糊路径不可用，玻璃改视觉模拟）
  cardGrad: [ResourceColor, number][]; // 卡片玻璃渐变（liquid 折射高光，其余主题纯色等效）
  sheetBg: string;               // 底部详情 Sheet 不透明底色（星图页目标详情 Sheet 不用玻璃，需不透明）
  textPrimary: string;          // 主文字
  textSecondary: string;        // 次文字
  textTertiary: string;
  tabActive: string;           // 选中页签颜色（亮色主题实心黑，暗色主题回退浅色保证可见）         // 弱文字
  bubbleAi: string;             // AI 气泡底色
  pageBg: string;               // 兜底底色
  isDark: boolean;
  inputBg: ResourceColor;       // 输入框底色（保留，后续可复用）
  inputBorder: ResourceColor;   // 输入框边框（含透明）
  inputPh: string;              // 占位符颜色
  sendGrad: [ResourceColor, number][]; // 发送按钮渐变（180deg 用 colors）
  sendText: string;             // 发送按钮文字色
  inputAreaBg: ResourceColor;   // 输入区外层半透明背景
  inputAreaGrad: [ResourceColor, number][]; // 输入区玻璃渐变（liquid 折射高光，其余主题纯色等效）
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
  hangarDashDark: 'rgba(255,255,255,0.06)'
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
        pageBg: '#FCF8F2',
        isDark: false,
        inputBg: 'rgba(255,253,246,0.55)',
        inputBorder: 'rgba(90,70,40,0.2)',
        inputPh: '#8d7a5e',
        sendGrad: [['#8a5c10', 0.0], ['#8a5c10', 1.0]],
        sendText: '#fdf6e8',
        inputAreaBg: 'rgba(255,253,246,0.55)',
        inputAreaGrad: [['rgba(255,253,246,0.55)', 0.0], ['rgba(255,253,246,0.55)', 1.0]]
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
        pageBg: '#0F0F16',
        isDark: true,
        inputBg: '#201b12',
        inputBorder: 'rgba(235,200,120,0.28)',
        inputPh: '#8a7c62',
        sendGrad: [['#e9b64d', 0.0], ['#c08a1e', 1.0]],
        sendText: '#241a06',
        inputAreaBg: 'rgba(28,28,40,0.6)',
        inputAreaGrad: [['rgba(28,28,40,0.6)', 0.0], ['rgba(28,28,40,0.6)', 1.0]]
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
        pageBg: '#FBF8F1',
        isDark: false,
        inputBg: '#fffdf6',
        inputBorder: 'rgba(90,70,40,0.2)',
        inputPh: '#98876d',
        sendGrad: [['#c8922e', 0.0], ['#a9720f', 1.0]],
        sendText: '#fdf6e8',
        inputAreaBg: 'rgba(255,253,246,0.55)',
        inputAreaGrad: [['rgba(255,253,246,0.55)', 0.0], ['rgba(255,253,246,0.55)', 1.0]]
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
        pageBg: '#FAFAFC',
        isDark: false,
        inputBg: 'rgba(255,255,255,0.5)',
        inputBorder: 'rgba(255,255,255,0.6)',
        inputPh: '#8a8a92',
        sendGrad: [['#1d1d1f', 0.0], ['#1d1d1f', 1.0]],
        sendText: '#ffffff',
        inputAreaBg: 'transparent',
        inputAreaGrad: [['rgba(255,255,255,0.6)', 0.0], ['rgba(255,255,255,0.34)', 0.5], ['rgba(255,255,255,0.18)', 1.0]]
      };
  }
}

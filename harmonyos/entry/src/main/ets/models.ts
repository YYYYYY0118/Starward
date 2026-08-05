// 数据模型：F0–F10 概念在客户端的投影（当前为本地 mock，后续接 RDB / 后端）
// 路径：entry/src/main/ets/models.ts
// v0.4 / iOS-v2 设计图对齐：看板→星图、停车场→候航区、引入北极星指标/里程碑/星尘/星徽
// 注：视觉主题令牌已拆至 theme.ts（ThemeName/ThemeTokens/UiTokens/uiTokens/themeTokens），本文件只承载数据。

export type GoalType = 'long' | 'short';
export type Health = 'green' | 'yellow' | 'red';
export type TodayStatus = 'none' | 'done' | 'partial' | 'skipped';

// 历史打卡聚合（GET /api/goals/checkin-history 响应投影）
// status：当天活跃目标整体打卡状态（done=全部完成 / partial=有打卡但非全部 / none=无记录或未来）
export type CheckinDayStatus = 'done' | 'partial' | 'none';
export interface CheckinDayGoal {
  goalId: number;
  title: string;
  status: TodayStatus; // none | done | partial | skipped（该目标当天打卡状态）
}
export interface CheckinDay {
  date: string; // YYYY-MM-DD
  status: CheckinDayStatus;
  goals: CheckinDayGoal[];
}

// 量化关键结果值（对齐后端 KRValues / camelCase 序列化）
export interface KRValues {
  startValue: number;
  currentValue: number;
  targetValue: number;
  unit?: string;            // 如「分」「kg」「篇」
}

// KR 关键步骤状态（对齐后端 KRMilestone.status；不含 paused，纠偏由 AI 对话处理）
export type KRMilestoneStatus = 'todo' | 'active' | 'done';

// KR 关键步骤（对齐后端 KRMilestoneCreate）
export interface KRMilestone {
  title: string;
  progress?: number;           // 0-100,新增:m 正式并进进度(滑块直接写);status 由它派生
  status?: KRMilestoneStatus;  // 旧字段,逐渐由 progress 派生(done=100/active=50/todo=0)
  note?: string;
  orderIndex?: number;
}

// 关键结果节点（对齐后端 KRItemCreate）：title + 可选 kr 量化 + 关键步骤清单
export interface KRItem {
  title: string;
  kr?: KRValues;
  milestones?: KRMilestone[];
}

// 短期行动清单项（对齐后端 ActionItemCreate）：title + 是否完成
export interface ActionItem {
  title: string;
  done: boolean;
}

export interface TodayTask {
  title: string;        // 今日任务名，如「单词」
  question: string;     // 问句，如「背了没有？」
  options: string[];     // 快捷选项，默认 ['完成', '做了一部分', '没做...']
  status: TodayStatus;   // 今日打卡状态
  streakDays: number;    // 连续天数（卡片内显示）
  weekCheckIns?: boolean[]; // 最近 7 天打卡情况（index 0=6 天前, 6=今天）；缺省时今日页整行回退为全灰占位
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
  krs?: KRItem[];          // 长期目标：KR 树（KR 量化值 + 关键步骤）
  actions?: ActionItem[];  // 短期目标：行动清单（done 标记完成）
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

// 防偏离引擎产出（B 引擎 /api/chat/deviations；规则引擎不调 LLM，已落 Alert 去重）
// type 对齐后端 deviation_type；severity 对齐后端 severity。
export type DeviationType = 'lag' | 'stagnant' | 'starving' | 'silent';
export type DeviationSeverity = 'low' | 'mid' | 'high';
export interface Deviation {
  goalId: string;            // 注意：后端 goal_id 为 int，前端统一收口为 string 以对齐 Goal.id
  type: DeviationType;
  severity: DeviationSeverity;
  message: string;
  expectedProgress?: number;  // 仅 lag 有：时间脊柱"应到"百分比 0-100
  actualProgress?: number;    // 仅 lag 有：实际加权进度 0-100
}

// 周报（F9 /api/chat/weekly-report 取最新 与 /api/chat/weekly-review 生成落库；快照语义：截至本周一的目标状态汇总）
// 字段与后端 WeeklyReportResponse 的 camelCase 完全一致，故可直接断言。
export interface WeeklyReport {
  id: string;                 // 后端经 BaseSchema 序列化为字符串
  weekStart: string;          // 本周一 ISO 日期（YYYY-MM-DD）
  completionRate: number;     // 平均完成率 0-100
  summary: string;            // 本周进展概述
  gaps: string;               // 待补缺口
  nextWeekPlan: string;       // 本周计划
  createdAt: string;          // 生成时间 ISO
}

// 对话消息：文本 / 拆解草案 / 分支出口 / 目标确认卡 / 删除确认卡
export type ChatKind = 'text' | 'draft' | 'branches' | 'goal_draft' | 'goal_delete';

export interface DraftStep {
  text: string;
  done: boolean;
}

// 目标草稿缺失信息的澄清请求（对齐后端 Clarification；驱动可编辑表单标红必填）
export interface Clarification {
  field: string;        // 缺失字段名：polaris|due_days|plan|end_date|milestones
  question: string;     // 向用户提出的具体问题
  reason?: string;      // 为什么需要该信息（可选）
  input_type?: string;  // 渲染控件提示：text|number|date|select|textarea
}

export interface ChatMessage {
  id: string;
  role: 'ai' | 'user';
  kind: ChatKind;
  text?: string;
  draftTitle?: string;
  steps?: DraftStep[];
  branches?: string[];
  // —— goal_draft 确认卡专用（抽取端点返回的 GoalCreate 投影）——
  goalType?: GoalType;     // 'long' | 'short'
  polaris?: string;       // 北极星内核
  dueDays?: number;       // short 目标预计天数
  // —— goal_delete 删除确认卡专用（/api/chat/capabilities 返回的 intents 经本地匹配后投影）——
  deleteGoalId?: string;  // 待删目标 id（前端在 this.goals 中按标题匹配得到）
  deleteTitle?: string;   // 待删目标展示标题
  draft?: GoalDraftCreate;  // 完整抽取草稿（创建时回写，避免 saveGoalDraft 裁剪重建丢 plan/日期）
  clarifications?: Clarification[];  // 该草稿缺失槽位澄清清单（驱动可编辑表单标红必填）
}

// 目标抽取草稿（/api/chat/capabilities 返回的 drafts[].goal，对齐后端 GoalCreate）
export interface GoalDraftCreate {
  title: string;
  type: GoalType;
  polaris?: string;
  dueDays?: number;
  startDate?: string;
  endDate?: string;
  krs?: KRItem[];        // 长期目标：KR 树（KR 量化值 + 关键步骤）
  actions?: ActionItem[]; // 短期目标：行动清单（done 标记完成）
}

// 由抽取草稿构造一个前端 Goal（默认值：新建、绿色健康、进度 0）
export function buildGoalFromDraft(d: GoalDraftCreate): Goal {
  return {
    id: 'g' + Date.now().toString(),
    title: d.title,
    type: d.type,
    progress: 0,
    health: 'green',
    nextAction: '',
    polaris: d.polaris,
    krs: d.krs,
    actions: d.actions,
    dueDays: d.dueDays,
    startDate: d.startDate,
    endDate: d.endDate,
  };
}

// ---- 本地 mock 数据（对齐 iOS-v2 星图结构）----
export const goals: Goal[] = [
  // 长期目标：北极星指标 + KR 树（KR 量化值 + 关键步骤）
  {
    id: 'g1',
    title: '雅思 7 分',
    type: 'long',
    progress: 62,
    health: 'green',
    nextAction: '今晚完成 1 篇阅读精练',
    streakDays: 21,
    polaris: '雅思总分 7.0 · 模考当前 6.5',
    krs: [
      {
        title: '总分 7.0',
        kr: { startValue: 6.5, currentValue: 6.7, targetValue: 7.0, unit: '分' },
        milestones: [
          { title: 'M1 语法与词汇基础', status: 'done' },
          { title: 'M2 阅读稳定 7', status: 'active', note: '模拟达成' },
          { title: 'M3 听力口语冲刺', status: 'todo', note: '预计 9 月' }
        ]
      }
    ],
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
      streakDays: 12,
      weekCheckIns: [true, true, true, true, true, true, true]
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
    krs: [
      {
        title: '完成 1 个数据项目',
        kr: { startValue: 0, currentValue: 0, targetValue: 1, unit: '个' },
        milestones: [
          { title: 'M1 SQL + Python 基础', status: 'done' },
          { title: 'M2 完成 1 个项目的数据清洗', status: 'active', note: '已缩小范围' },
          { title: 'M3 投递与面试', status: 'todo' }
        ]
      }
    ],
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
      streakDays: 0,
      weekCheckIns: [false, false, false, false, false, false, false]
    }
  },
  // 短期冲刺：行动清单 + 截止 D-day（不设 KR/里程碑）
  {
    id: 'g3',
    title: '报告冲刺',
    type: 'short',
    progress: 80,
    health: 'green',
    nextAction: '今晚内部评审',
    streakDays: 9,
    dueDays: 14,
    startDate: '2026-07-14',
    actions: [
      { title: '收集数据来源', done: true },
      { title: '写初稿', done: true },
      { title: '内部评审', done: false }
    ],
    stardust: 5,
    badges: ['冲刺按时完成'],
    endDate: '2026-07-28',
    aiAssessment: '每周可投入约 4 小时，14 天内完成 3 项任务 · 时间充裕',
    todayTask: {
      title: '报告初稿',
      question: '推进了吗？',
      options: ['完成', '做了一部分', '没做...'],
      status: 'none',
      streakDays: 9,
      weekCheckIns: [true, true, true, true, true, true, true]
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
    startDate: '2026-07-14',
    actions: [
      { title: '背 20 个单词', done: true },
      { title: '复习昨日错词', done: false }
    ],
    endDate: '2026-07-28',
    aiAssessment: '每天约 15 分钟，14 天连续打卡可行 · 风险低',
    todayTask: {
      title: '20 个单词',
      question: '背完了吗？',
      options: ['完成', '做了一部分', '没做...'],
      status: 'none',
      streakDays: 5,
      weekCheckIns: [true, true, true, true, true, true, false]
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
    startDate: '2026-07-14',
    actions: [
      { title: '读完前 3 章', done: false },
      { title: '做读书笔记', done: false },
      { title: '排定剩余章节计划', done: false }
    ],
    endDate: '2026-07-28',
    aiAssessment: '前两周进度偏慢，需每天投入约 45 分钟才能按期读完 · 建议加锁',
    todayTask: {
      title: '读书笔记',
      question: '动笔了吗？',
      options: ['完成', '做了一部分', '没做...'],
      status: 'none',
      streakDays: 2,
      weekCheckIns: [false, false, false, false, false, true, true]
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

// 目标纯逻辑：健康色 / 进度文案 / 截止日 等可在单测中独立验证的纯函数。
// 抽离自 BoardPage.ets 与 ChatPage.ets，消除 healthColor 在两页重复定义、
// 与 color.json 资源 / 散落字面量(#D97706) 形成的"三套真相源"。
// 本文件不依赖 @Component / @ohos 系统 API，可在 Hypium 单元测试中直接调用。
// 路径：entry/src/main/ets/utils/goalLogic.ets

import { Goal, Health, KRMilestone, KRMilestoneStatus, KRItem, ActionItem, KRValues } from '../models';

// 健康三色唯一真相源（与 resources/base/element/color.json 的
// health_green / health_yellow / health_red 保持一致；代码用十六进制而非 $r，
// 因 $r 不可用于模块级函数，见 ArkTS 避坑）
export interface HealthColors {
  green: string;
  yellow: string;
  red: string;
}
export const HEALTH_COLORS: HealthColors = {
  green: '#57A64B',
  yellow: '#E6A53C',
  red: '#E0443E'
};

// 轮播状态点特例：停滞(red)用橙琥珀警示色而非正红（设计意图，集中防漂移）
export const HEALTH_RED_ACCENT = '#D97706';

// 健康色：返回十六进制（兜底红，防御未知枚举值）。ArkTS 禁止索引访问，故用 switch + 属性访问
export function healthColor(h: Health): string {
  switch (h) {
    case 'green': return HEALTH_COLORS.green;
    case 'yellow': return HEALTH_COLORS.yellow;
    case 'red': return HEALTH_COLORS.red;
    default: return HEALTH_COLORS.red;
  }
}

// 轮播状态点用色：red 用橙琥珀警示色，其余同健康色
export function capsuleHealthColor(h: Health): string {
  if (h === 'red') {
    return HEALTH_RED_ACCENT;
  }
  return healthColor(h);
}

// 截止 D-day 文案；无截止日返回空串（调用方自行决定是否展示）
export function formatDueDays(dueDays?: number | null): string {
  return dueDays != null ? `D-${dueDays}` : '';
}

// 计划状态轮播文案（精简，避免过长；超长由卡片内跑马灯滚动）
export function goalStatusText(g: Goal): string {
  if (g.health === 'red') {
    return `「${g.title}」已停滞，需要介入 · 和 AI 聊聊`;
  }
  if (g.health === 'yellow') {
    return `「${g.title}」进度偏慢`;
  }
  if (g.type === 'short' && g.streakDays !== undefined && g.streakDays > 0) {
    return `「${g.title}」连续 ${g.streakDays} 天`;
  }
  return `「${g.title}」进度 ${g.progress}%`;
}

// ===== 里程碑状态（详情 Sheet 内使用，集中防漂移） =====

// 关键步骤状态点颜色唯一真相源（对齐后端 KRMilestone.status，不含 paused）
export interface MilestoneColors {
  done: string;
  active: string;
  todo: string;
}
export const MILESTONE_COLORS: MilestoneColors = {
  done: '#57A64B',
  active: '#2F6FE4',
  todo: '#C7C7CC'
};

// 关键步骤状态点颜色：返回十六进制（兜底灰，防御未知枚举值）
export function milestoneColor(s: KRMilestoneStatus): string {
  switch (s) {
    case 'done': return MILESTONE_COLORS.done;
    case 'active': return MILESTONE_COLORS.active;
    default: return MILESTONE_COLORS.todo;
  }
}

// 关键步骤状态文案
export function milestoneLabel(s: KRMilestoneStatus): string {
  switch (s) {
    case 'done': return '已完成';
    case 'active': return '进行中';
    default: return '未开始';
  }
}

// 关键步骤状态由 progress 派生（单一真相）：避免种子/后端遗留的 m.status 与 progress 不一致
// （如 progress=0 却被标 active 蓝点）。progress>=100→done(绿) / 0<progress<100→active(蓝) / =0→todo(灰)
export function deriveMilestoneStatus(m: KRMilestone | undefined): KRMilestoneStatus {
  if (!m) {
    return 'todo';
  }
  const p: number = typeof m.progress === 'number' ? m.progress : 0;
  if (p >= 100) {
    return 'done';
  }
  if (p > 0) {
    return 'active';
  }
  return 'todo';
}

// ===== 语义强调色（详情 Sheet 内类型标签 / AI 评估块共用，集中防漂移） =====
export const ACCENT_WARN = '#E6A53C';              // 类型标签（长期/短期）、警示橙
export const SUCCESS_GREEN = '#57A64B';            // AI 可行性评估绿
export const SUCCESS_BG = 'rgba(87,166,75,0.08)'; // AI 评估块背景

// ===== 统一计划树进度（替代写死 Q12 的 0.6 里程碑 + 0.4 行动硬拆） =====

// 安全解析 'YYYY-MM-DD' → 时间戳毫秒；非法返回 NaN（避开 ArkTS 对 Date.parse 的限制）
const MS_PER_DAY: number = 86400000;

// 0-100 夹值（进度/百分比统一收口）
function clampPct(x: number): number {
  return Math.max(0, Math.min(100, x));
}

function isoToTime(iso?: string): number {
  if (!iso || iso.length < 10) {
    return NaN;
  }
  const parts: string[] = iso.split('-');
  if (parts.length < 3) {
    return NaN;
  }
  const y: number = parseInt(parts[0], 10);
  const mo: number = parseInt(parts[1], 10) - 1;
  const d: number = parseInt(parts[2], 10);
  if (isNaN(y) || isNaN(mo) || isNaN(d)) {
    return NaN;
  }
  return new Date(y, mo, d).getTime();
}

// 单个里程碑进度 0-100：优先取显式 progress，缺省由 status 派生(done=100/active=50/todo=0)
function milestoneProgress(m: KRMilestone | undefined): number {
  if (!m) {
    return 0;
  }
  if (typeof m.progress === 'number') {
    return clampPct(m.progress);
  }
  // ArkTS 禁对象字面量(arkts-no-untyped-obj-literals)，用 switch 派生
  const s: KRMilestoneStatus = m.status ?? 'todo';
  switch (s) {
    case 'done': return 100;
    case 'active': return 50;
    default: return 0;
  }
}

// 单个 KR 进度 0-100：
// - 有 milestones → 取 mean(m.progress)（m 正式并进进度，status 派生 progress）
// - 无 m 有 kr 量化值 → (current-start)/(target-start)
// - 均无 → 0
// 镜像后端 capabilities.deviation._kr_progress。
export function krProgress(kr: KRItem | undefined): number {
  if (!kr) {
    return 0;
  }
  const ms: KRMilestone[] = kr.milestones ?? [];
  if (ms.length > 0) {
    const sum: number = ms.reduce((acc: number, m: KRMilestone): number => acc + milestoneProgress(m), 0);
    return Math.round(sum / ms.length);
  }
  const kv: KRValues | undefined = kr.kr;
  if (!kv || kv.targetValue === kv.startValue) {
    return kv && kv.currentValue >= kv.targetValue ? 100 : 0;
  }
  const p: number = ((kv.currentValue - kv.startValue) / (kv.targetValue - kv.startValue)) * 100;
  return clampPct(p);
}

// 目标统一进度（替代旧权重计划树）：
// 短期 = 已完成行动数 / 行动总数；长期 = 各 KR 进度均值（无权重，纯 kr 推导）；
// 两者都无数据则回退到已存 progress。
export function computePlanProgress(goal: Goal): number {
  if (goal.type === 'short') {
    const actions: ActionItem[] = goal.actions ?? [];
    if (actions.length === 0) {
      return goal.progress;
    }
    const done: number = actions.filter((a: ActionItem): boolean => a.done).length;
    return Math.round((done / actions.length) * 100);
  }
  const krs: KRItem[] = goal.krs ?? [];
  if (krs.length === 0) {
    return goal.progress;
  }
  let acc: number = 0;
  for (const kr of krs) {
    acc += krProgress(kr);
  }
  return Math.round(acc / krs.length);
}

// 时间应有的进度（驱动防偏离）：0-100；缺开始/达成日返回 -1（未知）
// 逐字镜像后端 capabilities.py:_expected_progress：startDate 缺失即视为未知（返 -1）；
// short 目标若缺 endDate，用 startDate + dueDays 推导 end；与后端语义完全对齐。
export function expectedProgress(goal: Goal, todayISO: string): number {
  const s: number = isoToTime(goal.startDate);
  if (isNaN(s)) {
    return -1;
  }
  let e: number = isoToTime(goal.endDate);
  if (isNaN(e) && goal.dueDays) {
    e = s + goal.dueDays * MS_PER_DAY;
  }
  if (isNaN(e)) {
    return -1;
  }
  const totalDays: number = (e - s) / MS_PER_DAY;
  if (totalDays <= 0) {
    return 100;
  }
  const t: number = isoToTime(todayISO);
  if (isNaN(t)) {
    return -1;
  }
  const elapsedDays: number = (t - s) / MS_PER_DAY;
  const p: number = (elapsedDays / totalDays) * 100;
  return clampPct(p);
}

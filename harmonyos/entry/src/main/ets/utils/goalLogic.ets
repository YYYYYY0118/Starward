// 目标纯逻辑：健康色 / 进度文案 / 截止日 等可在单测中独立验证的纯函数。
// 抽离自 BoardPage.ets 与 ChatPage.ets，消除 healthColor 在两页重复定义、
// 与 color.json 资源 / 散落字面量(#D97706) 形成的"三套真相源"。
// 本文件不依赖 @Component / @ohos 系统 API，可在 Hypium 单元测试中直接调用。
// 路径：entry/src/main/ets/utils/goalLogic.ets

import { Goal, Health, MilestoneStatus, PlanItem } from '../models';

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

// 里程碑状态点颜色唯一真相源
export interface MilestoneColors {
  done: string;
  active: string;
  paused: string;
  todo: string;
}
export const MILESTONE_COLORS: MilestoneColors = {
  done: '#57A64B',
  active: '#2F6FE4',
  paused: '#E0443E',
  todo: '#C7C7CC'
};

// 里程碑状态点颜色：返回十六进制（兜底灰，防御未知枚举值）
export function milestoneColor(s: MilestoneStatus): string {
  switch (s) {
    case 'done': return MILESTONE_COLORS.done;
    case 'active': return MILESTONE_COLORS.active;
    case 'paused': return MILESTONE_COLORS.paused;
    case 'todo': return MILESTONE_COLORS.todo;
    default: return MILESTONE_COLORS.todo;
  }
}

// 里程碑状态文案
export function milestoneLabel(s: MilestoneStatus): string {
  switch (s) {
    case 'done': return '已完成';
    case 'active': return '进行中';
    case 'paused': return '已停滞';
    case 'todo': return '未开始';
    default: return '未开始';
  }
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

// 单个计划节点进度 0-100
export function planItemProgress(item: PlanItem): number {
  switch (item.kind) {
    case 'kr': {
      const k = item.kr;
      if (!k || k.targetValue === k.startValue) {
        return k && k.currentValue >= k.targetValue ? 100 : 0;
      }
      const p: number = ((k.currentValue - k.startValue) / (k.targetValue - k.startValue)) * 100;
      return clampPct(p);
    }
    case 'cadence': {
      const c = item.cadence;
      if (!c || c.freqPerWeek <= 0) {
        return 0;
      }
      const p: number = (c.doneThisWeek / c.freqPerWeek) * 100;
      return clampPct(p);
    }
    case 'milestone':
    default:
      return item.done ? 100 : 0;
  }
}

// 目标统一进度 = Σ(权重 × 节点进度) / Σ(权重)；无计划树则回退到已存 progress
export function computePlanProgress(goal: Goal): number {
  const items: PlanItem[] = goal.plan ?? [];
  if (items.length === 0) {
    return goal.progress;
  }
  let wsum: number = 0;
  let acc: number = 0;
  for (const it of items) {
    const w: number = it.weight > 0 ? it.weight : 1;
    wsum += w;
    acc += w * planItemProgress(it);
  }
  return wsum > 0 ? Math.round(acc / wsum) : goal.progress;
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

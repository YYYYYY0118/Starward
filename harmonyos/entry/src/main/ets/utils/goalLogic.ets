// 目标纯逻辑：健康色 / 进度文案 / 截止日 等可在单测中独立验证的纯函数。
// 抽离自 BoardPage.ets 与 ChatPage.ets，消除 healthColor 在两页重复定义、
// 与 color.json 资源 / 散落字面量(#D97706) 形成的"三套真相源"。
// 本文件不依赖 @Component / @ohos 系统 API，可在 Hypium 单元测试中直接调用。
// 路径：entry/src/main/ets/utils/goalLogic.ets

import { Goal, Health, MilestoneStatus } from '../models';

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
export function formatDueDays(dueDays?: number): string {
  return dueDays !== undefined ? `D-${dueDays}` : '';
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

// 星图首页预览目标数量（替代 BoardPage 星空 slice 魔数）
export const PREVIEW_GOAL_COUNT = 2;

// 后端 HTTP 访问层：封装所有 /api 调用 + DTO 契约 + 周报合成（无后端时降级）。
// 与 GoalRepository 实现解耦：本模块不依赖任何 Repository 类型，避免循环依赖；
// 仅供 HttpGoalRepository / MockGoalRepository（周报合成）调用。
import {
  Goal,
  ParkItem,
  AlertItem,
  WeeklyReport,
  Deviation,
  DeviationType,
  DeviationSeverity,
  GoalDraftCreate
} from '../models';
import { get, post, del } from './http';

// 后端 /api/board 响应契约（camelCase，字段与 Goal/ParkItem/AlertItem 完全一致，故可直接断言）
export interface GoalBoardDTO {
  goals: Goal[];
  parkItems: ParkItem[];
  alerts: AlertItem[];
  allBadges: string[];
  reminderOptions: string[];
}

// 方案 Y #131：进度写入响应（含回写的 goal，供前端写回即拿真相，根治「重拉快照覆盖」回退）
export interface ProgressRecordDTO {
  id: number;
  goalId: number;
  krIndex: number | null;
  milestoneIndex: number | null;
  progress: number;
  note: string | null;
  date: string;
  createdAt: string;
  source: string;
}
export interface ProgressWriteResponseDTO {
  record: ProgressRecordDTO;
  goal: Goal;
}

// 历史打卡聚合（GET /api/goals/checkin-history）：按天返回整体状态 + 各目标明细
export interface CheckinDayGoalDTO {
  goalId: number;
  title: string;
  status: string; // none | done | partial | skipped
}
export interface CheckinDayDTO {
  date: string; // YYYY-MM-DD
  status: string; // done | partial | none
  goals: CheckinDayGoalDTO[];
}
export interface CheckinHistoryDTO {
  fromDate: string;
  toDate: string;
  days: CheckinDayDTO[];
  accountStreak: number; // 账户级连续绿日：从今天往回数「当天全部活跃目标都完成」的连续天数（今天未打卡不算中断）
}

// 后端 /api/chat/deviations 响应契约（camelCase，与真实 HTTP 输出及项目其他 DTO 基准一致）
// 注意：goalId 为 int，前端收口为 string 以对齐 Goal.id
export interface DeviationDTO {
  goalId: number;
  deviationType: string;
  severity: string;
  message: string;
  expectedProgress?: number | null;
  actualProgress?: number | null;
}

// 字符串 → DeviationType 字面量联合（ArkTS 严格模式禁用 string 直接断言到字面量，逐字面量收窄）
function normDeviationType(s: string): DeviationType {
  if (s === 'lag') { return 'lag'; }
  if (s === 'stagnant') { return 'stagnant'; }
  if (s === 'starving') { return 'starving'; }
  if (s === 'silent') { return 'silent'; }
  return 'lag';
}

// 字符串 → DeviationSeverity 字面量联合
function normDeviationSeverity(s: string): DeviationSeverity {
  if (s === 'low') { return 'low'; }
  if (s === 'mid') { return 'mid'; }
  if (s === 'high') { return 'high'; }
  return 'mid';
}

// 本周一 ISO 日期（YYYY-MM-DD）：与后端 week_start 计算对齐（周一为一周起点）
export function mondayOfThisWeekIso(): string {
  const d: Date = new Date();
  const day: number = d.getDay(); // 0=周日..6=周六
  const diff: number = (day === 0) ? -6 : 1 - day;
  d.setDate(d.getDate() + diff);
  d.setHours(0, 0, 0, 0);
  const y: number = d.getFullYear();
  const m: number = d.getMonth() + 1;
  const dayNum: number = d.getDate();
  const mm: string = (m < 10 ? '0' : '') + m.toString();
  const dd: string = (dayNum < 10 ? '0' : '') + dayNum.toString();
  return y.toString() + '-' + mm + '-' + dd;
}

// Mock 降级合成周报（无后端时本地生成，语义与后端降级一致：基于真实目标进度均值 + 偏离数，不造数）
export function synthesizeWeeklyReport(goals: ReadonlyArray<Goal>, deviations: ReadonlyArray<Deviation>): WeeklyReport {
  const total: number = goals.length;
  const avg: number = total > 0 ? Math.round(goals.reduce((s: number, g: Goal): number => s + g.progress, 0) / total) : 0;
  const devN: number = deviations.length;
  const monday: string = mondayOfThisWeekIso();
  const summary: string =
    '本周共 ' + total.toString() + ' 项目标，平均完成率约 ' + avg.toString() + '%。' +
    (devN === 0 ? '整体在推进。' : '其中 ' + devN.toString() + ' 项出现偏离，需关注。');
  const gaps: string = devN > 0 ? '本周检测到 ' + devN.toString() + ' 项偏离（滞后/停滞/饥饿）。' : '';
  const plan: string = devN > 0
    ? '回顾偏离目标并拆小步行动；保持节奏继续推进。'
    : '保持当前节奏，继续推进各目标。';
  return {
    id: 'wr_' + Date.now().toString(),
    weekStart: monday,
    completionRate: avg,
    summary: summary,
    gaps: gaps,
    nextWeekPlan: plan,
    createdAt: new Date().toISOString()
  };
}

// HTTP 访问客户端：封装所有后端调用，供 HttpGoalRepository 使用。
// 偏离/周报为增强信息，网络失败内部降级（返回空/ null），调用方只拿结果、不抛非致命错。
export class GoalApiClient {
  async getBoard(): Promise<GoalBoardDTO> {
    return get<GoalBoardDTO>('/api/board');
  }

  async fetchDeviations(): Promise<Deviation[]> {
    try {
      const list: DeviationDTO[] = await get<DeviationDTO[]>('/api/chat/deviations', 15000);
      return list.map((dto: DeviationDTO): Deviation => ({
        goalId: String(dto.goalId),
        type: normDeviationType(dto.deviationType),
        severity: normDeviationSeverity(dto.severity),
        message: dto.message,
        expectedProgress: dto.expectedProgress ?? undefined,
        actualProgress: dto.actualProgress ?? undefined,
      }));
    } catch (_e) {
      // 偏离为增强信息，拉取失败不影响主流程（看板/对话照常）
      return [];
    }
  }

  async postGoal(draft: GoalDraftCreate): Promise<Goal> {
    return post<Goal>('/api/goals', draft);
  }

  async deleteGoal(id: string): Promise<void> {
    await del('/api/goals/' + String(id));
  }

  // 里程碑进度落库（Task#101 回写 Goal.krs；方案 Y #131 返回服务端确认的最新 goal）。
  // source：进度来源标记（manual=详情页 / chat=聊天建议 / checkin=日检视打卡），供后端溯源与防偏离分析。
  async postMilestoneProgress(goalId: string, krIdx: number, mIdx: number, progress: number, source: string = 'manual'): Promise<Goal> {
    const resp = await post<ProgressWriteResponseDTO>('/api/goals/' + String(goalId) + '/progress', {
      krIndex: krIdx,
      milestoneIndex: mIdx,
      progress: progress,
      source: source,
    });
    return resp.goal;
  }

  async postWeeklyReport(): Promise<WeeklyReport> {
    return post<WeeklyReport>('/api/chat/weekly-review');
  }

  async fetchWeeklyReport(): Promise<WeeklyReport | null> {
    try {
      return await get<WeeklyReport>('/api/chat/weekly-report', 15000);
    } catch (_e) {
      return null;
    }
  }

  // 日检视打卡落库（接通已有 POST /api/goals/{id}/checkin）：写 checkins 表（user_id/goal_id/check_date/status）。
  // 返回更新后的 Goal（含 streak_days / today_task），供前端精确回填连续天数与今日状态。
  async postCheckin(goalId: string, status: string): Promise<Goal> {
    return post<Goal>('/api/goals/' + String(goalId) + '/checkin', { status: status });
  }

  // 历史打卡聚合（方案 Y 历史视图）：按月拉取，服务端为真相、跨设备一致。失败降级空数据。
  async getCheckinHistory(fromDate: string, toDate: string): Promise<CheckinHistoryDTO> {
    try {
      return await get<CheckinHistoryDTO>(
        '/api/goals/checkin-history?from=' + fromDate + '&to=' + toDate,
        15000
      );
    } catch (_e) {
      return { fromDate: fromDate, toDate: toDate, days: [], accountStreak: 0 };
    }
  }
}

// 数据抽象层：页面只依赖本仓库接口，不直接耦合 models 的具体常量与可变数组。
// P1.3：新增 HttpGoalRepository 对接真实后端 /api/board，页面零改；
//       goalRepository 单例切到 Http 实现，启动门控由 Index.ets 负责（aboutToAppear 异步 bootstrap）。
// 合并 C2：今日打卡状态迁入仓库 + 本地 preferences 持久化（init/getTodayStatus/setTodayStatus），
//        由抽出的 TodayStatusStore 承载，Mock 与 Http 两种实现共用，避免重复。
import {
  Goal,
  ParkItem,
  AlertItem,
  TodayStatus,
  GoalDraftCreate,
  Deviation,
  WeeklyReport,
  DeviationType,
  DeviationSeverity,
  KRItem,
  buildGoalFromDraft,
  goals,
  parkItems,
  alerts,
  allBadges,
  reminderOptions
} from '../models';
import { get, post, del } from './http';
import { ensureAuthToken } from './auth';
import { preferences } from '@kit.ArkData';
import { common } from '@kit.AbilityKit';

const PREF_NAME: string = 'starward';

// 订阅回调：仓库数据变更时通知监听方（驱动 UI 刷新）
export type RepositoryListener = () => void;

export interface GoalRepository {
  // —— 初始化：注入 AbilityContext，加载已持久化的今日打卡状态（C2）——
  init(context: common.Context): void;
  // —— 启动门控：异步拉取真实数据（Mock 为空操作）——
  bootstrap(): Promise<void>;
  // —— 只读查询（返回不可变视图，禁止调用方修改底层数据）——
  getGoals(): ReadonlyArray<Goal>;
  getGoalById(id: string): Goal | undefined;
  // —— 变更：由对话抽取草稿创建目标（P2.4 链路打通）——
  createGoal(draft: GoalDraftCreate): Promise<void>;
  // —— 变更：删除目标（对话删除意图二次确认后调用）——
  deleteGoal(id: string): Promise<void>;
  // —— 开发/测试辅助：后端已清空后同步置空前内存缓存（无需重拉，下次 bootstrap 亦为空）——
  clearLocal(): void;
  getParkItems(): ReadonlyArray<ParkItem>;
  getAlerts(): ReadonlyArray<AlertItem>;
  // —— 防偏离引擎产出（B 引擎 /api/chat/deviations）：今日页预警卡片 / 星图亮度联动(F6) 共用 ——
  getDeviations(): ReadonlyArray<Deviation>;
  // —— 主动触发后端扫描并刷新偏离（进入今日页 / 星图时调用；失败不影响主流程）——
  fetchDeviations(): Promise<void>;
  // —— 周报（F9）：GET 取最新（本周优先）/ POST 生成落库（同周 upsert），供每周一首开卡片 ——
  getWeeklyReport(): WeeklyReport | null;
  // 主动生成（每周一首开触发；内部按本周是否已生成防重复），失败返回 null
  generateWeeklyReport(): Promise<WeeklyReport | null>;
  // 拉取最新（本周优先），供平时查看，不落库、不标记
  fetchWeeklyReport(): Promise<WeeklyReport | null>;
  getReminderOptions(): ReadonlyArray<string>;
  getAllBadges(): ReadonlyArray<string>;
  // —— 今日打卡状态（源真相在仓库，本地 preferences 持久化）——
  getTodayStatus(goalId: string): TodayStatus;
  setTodayStatus(goalId: string, status: TodayStatus): void;
  // —— 日检视卡片级联进度写入（Task#100 本地版；Task#101 改调 POST /api/goals/{id}/progress）——
  // 叶子 m 进度：可变改 m.progress + notify（UI 经 snapshot 重渲刷新）
  setMilestoneProgress(goalId: string, krIdx: number, mIdx: number, progress: number): void;
  // 短期目标行动勾选：翻转 action.done + notify
  toggleAction(goalId: string, actionIdx: number): void;
  // —— 今日打卡版本号（⑨：驱动快照 todayStatusVersion，替代消费者 tick hack）——
  getTodayVersion(): number;
  // —— 变更订阅（异步后端 / C2 打卡持久化刷新 UI 用）——
  subscribe(listener: RepositoryListener): () => void;
}

// ⑨ 应用级快照 Store：仓库独占写、消费者经 @StorageLink('repoSnapshot') 单向读（I6）。
// 不可变快照：每次 notify 新建实例 + AppStorage.setOrCreate 换引用触发消费者重渲染；
// 派生（long/short/totalStardust/alertCount）只算一次，收口 BoardPage/StarMap 重复计算。
@Observed
export class RepoSnapshot {
  goals: ReadonlyArray<Goal>;
  longCount: number;
  shortCount: number;
  totalStardust: number;
  alertCount: number;
  deviations: ReadonlyArray<Deviation>;
  parkItems: ReadonlyArray<ParkItem>;
  alerts: ReadonlyArray<AlertItem>;
  allBadges: ReadonlyArray<string>;
  reminderOptions: ReadonlyArray<string>;
  todayStatusVersion: number;

  constructor(
    goals: ReadonlyArray<Goal>,
    longCount: number,
    shortCount: number,
    totalStardust: number,
    alertCount: number,
    deviations: ReadonlyArray<Deviation>,
    parkItems: ReadonlyArray<ParkItem>,
    alerts: ReadonlyArray<AlertItem>,
    allBadges: ReadonlyArray<string>,
    reminderOptions: ReadonlyArray<string>,
    todayStatusVersion: number
  ) {
    this.goals = goals;
    this.longCount = longCount;
    this.shortCount = shortCount;
    this.totalStardust = totalStardust;
    this.alertCount = alertCount;
    this.deviations = deviations;
    this.parkItems = parkItems;
    this.alerts = alerts;
    this.allBadges = allBadges;
    this.reminderOptions = reminderOptions;
    this.todayStatusVersion = todayStatusVersion;
  }
}

// 空快照：消费者 @StorageLink 初始默认值（init 已 publishSnapshot，首帧非 undefined，此值仅语法兜底）
export const EMPTY_REPO_SNAPSHOT: RepoSnapshot = new RepoSnapshot([], 0, 0, 0, 0, [], [], [], [], [], 0);

const REPO_SNAPSHOT_KEY: string = 'repoSnapshot';

// 从仓库读源数据 + 算派生，构造不可变快照（派生只算一次）
function buildSnapshot(repo: GoalRepository): RepoSnapshot {
  const goals: ReadonlyArray<Goal> = repo.getGoals();
  const longCount: number = goals.filter((g: Goal): boolean => g.type === 'long').length;
  const shortCount: number = goals.filter((g: Goal): boolean => g.type === 'short').length;
  const totalStardust: number = goals.reduce((sum: number, g: Goal): number => sum + (g.stardust ?? 0), 0);
    return new RepoSnapshot(
    goals, longCount, shortCount, totalStardust, repo.getAlerts().length, repo.getDeviations(),
    repo.getParkItems(), repo.getAlerts(), repo.getAllBadges(), repo.getReminderOptions(),
    repo.getTodayVersion()
  );
}

// 仓库独占写：重赋值 AppStorage 触发 @StorageLink 消费者重渲染（引用替换，非字段变更）
function publishSnapshot(repo: GoalRepository): void {
  AppStorage.setOrCreate(REPO_SNAPSHOT_KEY, buildSnapshot(repo));
}

// 后端 /api/board 响应契约（camelCase，字段与 Goal/ParkItem/AlertItem 完全一致，故可直接断言）
interface GoalBoardDTO {
  goals: Goal[];
  parkItems: ParkItem[];
  alerts: AlertItem[];
  allBadges: string[];
  reminderOptions: string[];
}

// 后端 /api/chat/deviations 响应契约（camelCase，与真实 HTTP 输出及项目其他 DTO 基准一致）
// 注意：goalId 为 int，前端收口为 string 以对齐 Goal.id
interface DeviationDTO {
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
function synthesizeWeeklyReport(goals: ReadonlyArray<Goal>, deviations: ReadonlyArray<Deviation>): WeeklyReport {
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

// 今日打卡状态管理：内存 Map 为源真相，preferences 落盘（与后端无关的前端本地行为）。
// 用单个 key(checkin_state) 存储整个 Map 的 JSON 数组，规避 getAll() 返回 Object 无法遍历 + obj[key] 索引禁用。
interface CheckinRecord {
  goalId: string;
  status: TodayStatus;
}

class TodayStatusStore {
  private _pref: preferences.Preferences | undefined = undefined;
  private _todayStatus: Map<string, TodayStatus> = new Map<string, TodayStatus>();

  init(context: common.Context): void {
    if (this._pref !== undefined) {
      return; // 仅首次生效
    }
    // getPreferences 是异步的（返回 Promise<Preferences>），必须在 .then 内取实例
    preferences.getPreferences(context, PREF_NAME)
      .then((pref: preferences.Preferences) => {
        this._pref = pref;
        const raw: string = pref.getSync('checkin_state', '[]') as string;
        this.restore(raw);
      })
      .catch(() => {
        // 首次无数据或读取失败：忽略，使用内存默认值
      });
  }

  private restore(raw: string): void {
    if (raw.length === 0) {
      return;
    }
    const parsed: CheckinRecord[] = JSON.parse(raw) as CheckinRecord[];
    for (const rec of parsed) {
      this._todayStatus.set(rec.goalId, rec.status);
    }
  }

  get(goalId: string): TodayStatus {
    return this._todayStatus.get(goalId) ?? 'none';
  }

  set(goalId: string, status: TodayStatus): void {
    this._todayStatus.set(goalId, status);
    if (this._pref !== undefined) {
      const arr: CheckinRecord[] = [];
      this._todayStatus.forEach((st: TodayStatus, gid: string) => {
        const rec: CheckinRecord = { goalId: gid, status: st };
        arr.push(rec);
      });
      const payload: string = JSON.stringify(arr);
      this._pref.put('checkin_state', payload)
        .then(() => {
          this._pref?.flush();
        })
        .catch(() => {});
    }
  }
}

class MockGoalRepository implements GoalRepository {
  // 私有持有，外部只能通过查询方法拿到只读视图
  private _goals: Goal[] = goals;
  private _parkItems: ParkItem[] = parkItems;
  private _alerts: AlertItem[] = alerts;
  private _deviations: Deviation[] = [
    { goalId: 'g2', type: 'stagnant', severity: 'mid', message: '「转行数据分析」已 8 天无行动打卡，节奏断了' }
  ];
  private _weeklyReport: WeeklyReport | null = null;
  private _weeklyMarkedWeekStart: string = ''; // 本周是否已生成（内存防重，配合后端同周 upsert）
  getDeviations(): ReadonlyArray<Deviation> {
    return this._deviations;
  }
  async fetchDeviations(): Promise<void> {
    // Mock 模式无后端：保留初始示例偏离，不发起网络请求
  }
  getWeeklyReport(): WeeklyReport | null {
    return this._weeklyReport;
  }
  async generateWeeklyReport(): Promise<WeeklyReport | null> {
    const monday: string = mondayOfThisWeekIso();
    if (this._weeklyMarkedWeekStart === monday) {
      return null; // 本周已生成，防重复
    }
    const wr: WeeklyReport = synthesizeWeeklyReport(this.getGoals(), this.getDeviations());
    this._weeklyReport = wr;
    this._weeklyMarkedWeekStart = monday;
    return wr;
  }
  async fetchWeeklyReport(): Promise<WeeklyReport | null> {
    return this._weeklyReport;
  }
  private _allBadges: string[] = allBadges;
  private _reminderOptions: string[] = reminderOptions;
  private _today: TodayStatusStore = new TodayStatusStore();
  private _listeners: RepositoryListener[] = [];
  private _todayVersion: number = 0; // ⑨：打卡版本号，驱动快照 todayStatusVersion

  init(context: common.Context): void {
    this._today.init(context);
    publishSnapshot(this); // ⑨：首帧快照（种子数据），保三 Tab build 前 AppStorage 已有值
  }

  async bootstrap(): Promise<void> {
    // 静态种子数据，无需拉取
  }

  getGoals(): ReadonlyArray<Goal> {
    return this._goals;
  }

  getGoalById(id: string): Goal | undefined {
    return this._goals.find((g: Goal) => String(g.id) === String(id));
  }

  async createGoal(draft: GoalDraftCreate): Promise<void> {
    const goal: Goal = buildGoalFromDraft(draft);
    // 不可变更新：生成新数组引用，保证 ArkUI ForEach 可靠感知新增（与 refresh/bootstrap 一致）
    this._goals = [...this._goals, goal];
    this.notify();
  }

  async deleteGoal(id: string): Promise<void> {
    this._goals = this._goals.filter((g: Goal): boolean => g.id !== id);
    this.notify();
  }

  clearLocal(): void {
    this._goals = [];
    this.notify();
  }

  getParkItems(): ReadonlyArray<ParkItem> {
    return this._parkItems;
  }

  getAlerts(): ReadonlyArray<AlertItem> {
    return this._alerts;
  }

  getReminderOptions(): ReadonlyArray<string> {
    return this._reminderOptions;
  }

  getAllBadges(): ReadonlyArray<string> {
    return this._allBadges;
  }

  getTodayStatus(goalId: string): TodayStatus {
    return this._today.get(goalId);
  }

  getTodayVersion(): number {
    return this._todayVersion;
  }

  setTodayStatus(goalId: string, status: TodayStatus): void {
    this._today.set(goalId, status);
    this._todayVersion++;
    this.notify();
  }

  setMilestoneProgress(goalId: string, krIdx: number, mIdx: number, progress: number): void {
    // Task#100 本地版：可变改 m.progress + notify（UI 经 publishSnapshot 重建 RepoSnapshot 重渲）。
    // Task#101 将改为调 POST /api/goals/{id}/progress 持久化。
    const g: Goal | undefined = this._goals.find((x: Goal): boolean => String(x.id) === String(goalId));
    if (!g || !g.krs || krIdx < 0 || krIdx >= g.krs.length) {
      return;
    }
    const kr: KRItem = g.krs[krIdx];
    if (!kr.milestones || mIdx < 0 || mIdx >= kr.milestones.length) {
      return;
    }
    const clamped: number = Math.max(0, Math.min(100, Math.round(progress)));
    // 圆点颜色随进度联动（用户选 C）：progress=0→todo(灰) / 0<progress<100→active(蓝) / =100→done(绿)
    const m = kr.milestones[mIdx];
    m.progress = clamped;
    m.status = clamped >= 100 ? 'done' : clamped > 0 ? 'active' : 'todo';
    this.notify();
  }

  toggleAction(goalId: string, actionIdx: number): void {
    // 短期目标行动勾选：翻转 done + notify（computePlanProgress 据此重算目标进度）。
    const g: Goal | undefined = this._goals.find((x: Goal): boolean => String(x.id) === String(goalId));
    if (!g || !g.actions || actionIdx < 0 || actionIdx >= g.actions.length) {
      return;
    }
    g.actions[actionIdx].done = !g.actions[actionIdx].done;
    this.notify();
  }

  subscribe(listener: RepositoryListener): () => void {
    this._listeners.push(listener);
    return () => {
      const idx: number = this._listeners.indexOf(listener);
      if (idx >= 0) {
        this._listeners.splice(idx, 1);
      }
    };
  }

  private notify(): void {
    publishSnapshot(this); // ⑨：先发快照（AppStorage 重赋值触发 @StorageLink 消费者）
    for (const l of this._listeners) {
      l();
    }
  }
}

class HttpGoalRepository implements GoalRepository {
  private _goals: Goal[] = [];
  private _parkItems: ParkItem[] = [];
  private _alerts: AlertItem[] = [];
  private _deviations: Deviation[] = [];
  private _weeklyReport: WeeklyReport | null = null;
  private _weeklyMarkedWeekStart: string = '';
  getDeviations(): ReadonlyArray<Deviation> {
    return this._deviations;
  }
  async fetchDeviations(): Promise<void> {
    try {
      const list: DeviationDTO[] = await get<DeviationDTO[]>('/api/chat/deviations', 15000);
      this._deviations = list.map((d: DeviationDTO): Deviation => ({
        goalId: String(d.goalId),
        type: normDeviationType(d.deviationType),
        severity: normDeviationSeverity(d.severity),
        message: d.message,
        expectedProgress: d.expectedProgress ?? undefined,
        actualProgress: d.actualProgress ?? undefined,
      }));
    } catch (_e) {
      // 偏离为增强信息，拉取失败不影响主流程（看板/对话照常）
      this._deviations = [];
    }
    this.notify();
  }
  getWeeklyReport(): WeeklyReport | null {
    return this._weeklyReport;
  }
  async generateWeeklyReport(): Promise<WeeklyReport | null> {
    const monday: string = mondayOfThisWeekIso();
    if (this._weeklyMarkedWeekStart === monday) {
      return null; // 本周已生成，防重复
    }
    try {
      const wr: WeeklyReport = await post<WeeklyReport>('/api/chat/weekly-review');
      this._weeklyReport = wr;
      this._weeklyMarkedWeekStart = monday;
      return wr;
    } catch (_e) {
      return null;
    }
  }
  async fetchWeeklyReport(): Promise<WeeklyReport | null> {
    try {
      const wr: WeeklyReport | null = await get<WeeklyReport>('/api/chat/weekly-report', 15000);
      if (wr !== null) {
        this._weeklyReport = wr;
        this._weeklyMarkedWeekStart = wr.weekStart;
      }
      return wr;
    } catch (_e) {
      return null;
    }
  }
  private _allBadges: string[] = [];
  // 收星时刻候选是固定产品配置：用种子常量初始化，保证首帧就有选项、不依赖网络/后端；
  // 后端若返回非空的用户自定义列表才覆盖（见 bootstrap）。
  private _reminderOptions: string[] = reminderOptions;
  private _today: TodayStatusStore = new TodayStatusStore();
  private _listeners: RepositoryListener[] = [];
  private _todayVersion: number = 0; // ⑨：打卡版本号，驱动快照 todayStatusVersion

  init(context: common.Context): void {
    this._today.init(context);
    publishSnapshot(this); // ⑨：首帧空快照，保三 Tab build 前 AppStorage 已有值
  }

  async bootstrap(): Promise<void> {
    // 1) 设备号登录换 token（内部持久化到 preferences）
    await ensureAuthToken();
    // 2) 拉取真实看板数据（http 自动带 Bearer token）
    const board: GoalBoardDTO = await get<GoalBoardDTO>('/api/board');
    this._goals = board.goals;
    this._parkItems = board.parkItems;
    this._alerts = board.alerts;
    this._allBadges = board.allBadges;
    // 后端返回非空才覆盖种子，避免新设备/未配置用户把固定候选清空
    if (board.reminderOptions.length > 0) {
      this._reminderOptions = board.reminderOptions;
    }
    // 通知订阅者（C2 打卡持久化刷新 UI 也走此 seam）
    this.notify();
  }

  getGoals(): ReadonlyArray<Goal> {
    return this._goals;
  }

  getGoalById(id: string): Goal | undefined {
    return this._goals.find((g: Goal) => String(g.id) === String(id));
  }

  async createGoal(draft: GoalDraftCreate): Promise<void> {
    // 后端返回完整 Goal（含 id / progress=0 / health=green 等默认值），直接入本地缓存
    const created: Goal = await post<Goal>('/api/goals', draft);
    // 不可变更新：生成新数组引用，保证 ArkUI ForEach 可靠感知新增（与 refresh/bootstrap 一致）
    this._goals = [...this._goals, created];
    this.notify();
  }

  async deleteGoal(id: string): Promise<void> {
    // 后端硬删（DELETE /api/goals/{id}，204 无响应体）；本地同样过滤掉并 notify 驱动各页刷新
    await del('/api/goals/' + String(id));
    this._goals = this._goals.filter((g: Goal): boolean => g.id !== id);
    this.notify();
  }

  clearLocal(): void {
    // 后端已由 /api/dev/clear 清空，前端内存同步置空即可（下次 bootstrap 拉取亦为空）
    this._goals = [];
    this.notify();
  }

  getParkItems(): ReadonlyArray<ParkItem> {
    return this._parkItems;
  }

  getAlerts(): ReadonlyArray<AlertItem> {
    return this._alerts;
  }

  getReminderOptions(): ReadonlyArray<string> {
    return this._reminderOptions;
  }

  getAllBadges(): ReadonlyArray<string> {
    return this._allBadges;
  }

  getTodayStatus(goalId: string): TodayStatus {
    return this._today.get(goalId);
  }

  getTodayVersion(): number {
    return this._todayVersion;
  }

  setTodayStatus(goalId: string, status: TodayStatus): void {
    this._today.set(goalId, status);
    this._todayVersion++;
    this.notify();
  }

  setMilestoneProgress(goalId: string, krIdx: number, mIdx: number, progress: number): void {
    // Task#100 本地版：可变改 m.progress + notify（UI 经 publishSnapshot 重建 RepoSnapshot 重渲）。
    // Task#101 将改为调 POST /api/goals/{id}/progress 持久化。
    const g: Goal | undefined = this._goals.find((x: Goal): boolean => String(x.id) === String(goalId));
    if (!g || !g.krs || krIdx < 0 || krIdx >= g.krs.length) {
      return;
    }
    const kr: KRItem = g.krs[krIdx];
    if (!kr.milestones || mIdx < 0 || mIdx >= kr.milestones.length) {
      return;
    }
    const clamped: number = Math.max(0, Math.min(100, Math.round(progress)));
    // 圆点颜色随进度联动（用户选 C）：progress=0→todo(灰) / 0<progress<100→active(蓝) / =100→done(绿)
    const m = kr.milestones[mIdx];
    m.progress = clamped;
    m.status = clamped >= 100 ? 'done' : clamped > 0 ? 'active' : 'todo';
    this.notify();
  }

  toggleAction(goalId: string, actionIdx: number): void {
    // 短期目标行动勾选：翻转 done + notify（computePlanProgress 据此重算目标进度）。
    const g: Goal | undefined = this._goals.find((x: Goal): boolean => String(x.id) === String(goalId));
    if (!g || !g.actions || actionIdx < 0 || actionIdx >= g.actions.length) {
      return;
    }
    g.actions[actionIdx].done = !g.actions[actionIdx].done;
    this.notify();
  }

  subscribe(listener: RepositoryListener): () => void {
    this._listeners.push(listener);
    return () => {
      const idx: number = this._listeners.indexOf(listener);
      if (idx >= 0) {
        this._listeners.splice(idx, 1);
      }
    };
  }

  private notify(): void {
    publishSnapshot(this); // ⑨：先发快照（AppStorage 重赋值触发 @StorageLink 消费者）
    for (const l of this._listeners) {
      l();
    }
  }
}

// 组合根：默认 HttpGoalRepository（真实后端）；测试可通过 setMockMode(true) 切到 MockGoalRepository 本地种子。
// 设计意图：默认 _useMock=false 走 http，生产无参行为完全不变；仅 Instrument UI 测试经 EntryAbility
// 读 Want.mockData='true' 触发 setMockMode(true)，使无后端的真机也能用确定性种子数据验证周报。
// 页面 import 的仍是 `goalRepository` 单例（Bridge 实现 GoalRepository 接口），调用点零改。
const httpRepo: GoalRepository = new HttpGoalRepository();
const mockRepo: GoalRepository = new MockGoalRepository();
let _useMock: boolean = false;

// 测试注入点：仅当 Instrument UI 测试 Want 带 mockData='true' 时切 Mock（本地种子数据，确定性基准）。
// 生产环境无此参数，_useMock 恒为 false → 始终走 HttpGoalRepository。
export function setMockMode(enabled: boolean): void {
  _useMock = enabled;
}

// 桥接仓库：按 _useMock 转发到 mock/http 实例，对页面透明。
class BridgeGoalRepository implements GoalRepository {
  private active(): GoalRepository {
    return _useMock ? mockRepo : httpRepo;
  }
  init(context: common.Context): void { this.active().init(context); }
  bootstrap(): Promise<void> { return this.active().bootstrap(); }
  getGoals(): ReadonlyArray<Goal> { return this.active().getGoals(); }
  getGoalById(id: string): Goal | undefined { return this.active().getGoalById(id); }
  createGoal(draft: GoalDraftCreate): Promise<void> { return this.active().createGoal(draft); }
  deleteGoal(id: string): Promise<void> { return this.active().deleteGoal(id); }
  clearLocal(): void { this.active().clearLocal(); }
  getParkItems(): ReadonlyArray<ParkItem> { return this.active().getParkItems(); }
  getAlerts(): ReadonlyArray<AlertItem> { return this.active().getAlerts(); }
  getDeviations(): ReadonlyArray<Deviation> { return this.active().getDeviations(); }
  fetchDeviations(): Promise<void> { return this.active().fetchDeviations(); }
  getWeeklyReport(): WeeklyReport | null { return this.active().getWeeklyReport(); }
  generateWeeklyReport(): Promise<WeeklyReport | null> { return this.active().generateWeeklyReport(); }
  fetchWeeklyReport(): Promise<WeeklyReport | null> { return this.active().fetchWeeklyReport(); }
  getReminderOptions(): ReadonlyArray<string> { return this.active().getReminderOptions(); }
  getAllBadges(): ReadonlyArray<string> { return this.active().getAllBadges(); }
  getTodayStatus(goalId: string): TodayStatus { return this.active().getTodayStatus(goalId); }
  setTodayStatus(goalId: string, status: TodayStatus): void { this.active().setTodayStatus(goalId, status); }
  setMilestoneProgress(goalId: string, krIdx: number, mIdx: number, progress: number): void { this.active().setMilestoneProgress(goalId, krIdx, mIdx, progress); }
  toggleAction(goalId: string, actionIdx: number): void { this.active().toggleAction(goalId, actionIdx); }
  getTodayVersion(): number { return this.active().getTodayVersion(); }
  subscribe(listener: RepositoryListener): () => void { return this.active().subscribe(listener); }
}

export const goalRepository: GoalRepository = new BridgeGoalRepository();

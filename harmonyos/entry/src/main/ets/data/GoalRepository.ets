// 数据抽象层：页面只依赖本仓库接口，不直接耦合 models 的具体常量与可变数组。
// P1.3：HttpGoalRepository 对接真实后端 /api/board，页面零改；goalRepository 单例切到 Http 实现，
//       启动门控由 Index.ets 负责（aboutToAppear 异步 bootstrap）。
// 合并 C2：今日打卡状态迁入仓库 + 本地 preferences 持久化（init/getTodayStatus/setTodayStatus），
//        由抽出的 TodayStatusStore 承载（见 todayStatusStore.ets），Mock 与 Http 两种实现共用。
// 重构（Task#101 后续）：HTTP/DTO/周报合成外移到 goalApi.ets，快照类外移到 goalSnapshot.ets，
//       今日打卡外移到 todayStatusStore.ets；本文件仅做编排，对外 API 完全不变（见文件末尾 re-export）。
import { common } from '@kit.AbilityKit';
import {
  Goal,
  ParkItem,
  AlertItem,
  TodayStatus,
  CheckinDayStatus,
  CheckinDayGoal,
  CheckinDay,
  GoalDraftCreate,
  Deviation,
  WeeklyReport,
  KRItem,
  buildGoalFromDraft,
  goals,
  parkItems,
  alerts,
  allBadges,
  reminderOptions
} from '../models';
import { ensureAuthToken } from './auth';
import { TodayStatusStore } from './todayStatusStore';
import { RepoSnapshot, EMPTY_REPO_SNAPSHOT } from './goalSnapshot';
import { GoalApiClient, mondayOfThisWeekIso, synthesizeWeeklyReport } from './goalApi';

// Mock/Http 模式开关：测试经 setMockMode(true) 切 Mock（无后端本地种子）；生产恒 false 走 Http。
// 声明上提至类定义之前，供 MockGoalRepository/HttpGoalRepository 的 setMilestoneProgress 直接引用。
let _useMock: boolean = false;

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
  // —— 历史打卡聚合（方案 Y 历史视图）：服务端为真相，按月拉取供顶部圆点条与日历使用 ——
  // 拉取 [from, to] 区间（YYYY-MM-DD）的每日聚合 + 各目标明细，落本地缓存并通知刷新。
  fetchCheckinHistory(from: string, to: string): Promise<void>;
  // 取某天聚合状态（'done'|'partial'|'none'）；未拉取/无记录返回 undefined
  getCheckinDayStatus(dateStr: string): CheckinDayStatus | undefined;
  // 取某天各目标打卡明细（点开日格看详情）；无记录返回空数组
  getCheckinDayGoals(dateStr: string): CheckinDayGoal[];
  // 账户级连续绿日（后端反推：从今天往回数「当天全部活跃目标都完成」的连续天数，今天未打卡不算中断）
  getAccountStreak(): number;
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
const REPO_SNAPSHOT_KEY: string = 'repoSnapshot';
// 进度变更后防抖刷新 health 的毫秒数：拖动 / 连续勾选合并为一次后台刷新，避免高频请求
const HEALTH_REFRESH_DEBOUNCE_MS: number = 800;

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

class MockGoalRepository implements GoalRepository {
  // HTTP 客户端（仅 Http 模式实际发请求；Mock 模式被 _useMock 短路，永不调用）
  private _api: GoalApiClient = new GoalApiClient();
  // 私有持有，外部只能通过查询方法拿到只读视图
  private _goals: Goal[] = goals;
  private _parkItems: ParkItem[] = parkItems;
  private _alerts: AlertItem[] = alerts;
  private _deviations: Deviation[] = [
    { goalId: 'g2', type: 'stagnant', severity: 'mid', message: '「转行数据分析」已 8 天无行动打卡，节奏断了' }
  ];
  private _weeklyReport: WeeklyReport | null = null;
  private _weeklyMarkedWeekStart: string = ''; // 本周是否已生成（内存防重，配合后端同周 upsert）
  // 历史打卡缓存（dateStr -> CheckinDay）；Mock 无后端，保持空，前端降级为全 'none'
  private _history: Map<string, CheckinDay> = new Map<string, CheckinDay>();
  private _accountStreak: number = 0; // 账户级连续绿日（Mock 无后端，恒 0；真实值由 Http 版从后端回填）
  private _allBadges: string[] = allBadges;
  private _reminderOptions: string[] = reminderOptions;
  private _today: TodayStatusStore = new TodayStatusStore();
  private _listeners: RepositoryListener[] = [];
  private _todayVersion: number = -1; // ⑨：打卡版本号，驱动快照 todayStatusVersion；初值 -1 = 今日状态尚未从 preferences 恢复（未就绪）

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

  init(context: common.Context): void {
    // 同步发首帧快照：保三 Tab build 前 AppStorage 已有值；此刻今日状态未恢复 → todayStatusVersion=-1（未就绪）
    publishSnapshot(this);
    // 今日状态异步从 preferences 恢复；完成后翻正版本号并重新发布快照，
    // 让 ChatPage 的 onSnapshotChange 在「状态就绪」后才跑首次折叠判断（否则会读空 Map 误判为未打卡）
    this._today.init(context, () => {
      this._todayVersion = 0;
      publishSnapshot(this);
    });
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

  // Mock 模式无后端，health 由种子数据决定，进度变更无需刷新（空操作，与 Http 版保持方法对称）
  private scheduleHealthRefresh(): void {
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
    // 方案 Y（A 路线）：接通后端打卡落库（POST /{id}/checkin），服务端为真相、跨设备一致。
    // 仅 Http 模式发请求（Mock 模式 _useMock 短路）；失败不影响即时交互。
    if (!_useMock) {
      this._api.postCheckin(String(goalId), status)
        .then((serverGoal: Goal): void => { this._applyCheckinGoal(goalId, serverGoal); })
        .catch((_e: Object): void => {
          // 落库失败留待下次启动与后端真值对齐
        });
    }
  }

  // 历史打卡聚合：Mock 无后端，缓存恒空（前端降级全 'none'）；Http 实现会真实拉取回填。
  async fetchCheckinHistory(from: string, to: string): Promise<void> {
    if (_useMock) {
      return; // Mock 无后端
    }
    try {
      const dto = await this._api.getCheckinHistory(from, to);
      this._history.clear();
      for (const d of dto.days) {
        this._history.set(d.date, {
          date: d.date,
          status: d.status as CheckinDayStatus,
          goals: d.goals as CheckinDayGoal[]
        });
      }
      this._accountStreak = typeof dto.accountStreak === 'number' ? dto.accountStreak : 0;
      this.notify();
    } catch (_e) {
      // 拉取失败不阻塞主流程
    }
  }

  getCheckinDayStatus(dateStr: string): CheckinDayStatus | undefined {
    return this._history.get(dateStr)?.status;
  }

  getCheckinDayGoals(dateStr: string): CheckinDayGoal[] {
    return this._history.get(dateStr)?.goals ?? [];
  }
  getAccountStreak(): number {
    return this._accountStreak;
  }

  // 打卡落库后回填打卡相关字段（streakDays / todayTask），避免覆盖本地其它状态。
  private _applyCheckinGoal(goalId: string, serverGoal: Goal): void {
    const idx: number = this._goals.findIndex((x: Goal): boolean => String(x.id) === String(goalId));
    if (idx < 0) {
      return;
    }
    const base: Goal = this._goals[idx];
    base.streakDays = typeof serverGoal.streakDays === 'number' ? serverGoal.streakDays : base.streakDays;
    base.todayTask = serverGoal.todayTask ?? base.todayTask;
    this.notify();
  }

  setMilestoneProgress(goalId: string, krIdx: number, mIdx: number, progress: number): void {
    // 本地立即改 m.progress + notify（拖动即时反馈，与 Mock 一致）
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
    // Task#101：HTTP 模式落库（POST /api/goals/{id}/progress 回写 Goal.krs），重拉不再被覆盖。
    // 后台 best-effort：本地已即时更新，网络失败下次 bootstrap 由服务端真值覆盖，不阻塞 UI。
    // 仅 Http 模式发请求（Mock 模式无后端，用 _useMock 短路避免无效网络调用）。
    if (!_useMock) {
      this._api.postMilestoneProgress(String(goalId), krIdx, mIdx, clamped)
        .then((): void => { this.scheduleHealthRefresh(); })
        .catch((_e: Object): void => {
          // 落库失败不影响即时交互；留待下次启动 / 下拉刷新与后端真值对齐
        });
    }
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
  private _api: GoalApiClient = new GoalApiClient();
  private _goals: Goal[] = [];
  private _parkItems: ParkItem[] = [];
  private _alerts: AlertItem[] = [];
  private _deviations: Deviation[] = [];
  private _weeklyReport: WeeklyReport | null = null;
  private _weeklyMarkedWeekStart: string = '';
  private _allBadges: string[] = [];
  // 历史打卡缓存（dateStr -> CheckinDay）：fetchCheckinHistory 拉取后回填，供圆点条/日历读
  private _history: Map<string, CheckinDay> = new Map<string, CheckinDay>();
  // 账户级连续绿日（后端从打卡历史反推，含 grace：今天未打卡不算中断）：top-right「连续 N 天」展示用
  private _accountStreak: number = 0;
  // 收星时刻候选是固定产品配置：用种子常量初始化，保证首帧就有选项、不依赖网络/后端；
  // 后端若返回非空的用户自定义列表才覆盖（见 bootstrap）。
  private _reminderOptions: string[] = reminderOptions;
  private _today: TodayStatusStore = new TodayStatusStore();
  private _listeners: RepositoryListener[] = [];
  private _todayVersion: number = -1; // ⑨：打卡版本号，驱动快照 todayStatusVersion；初值 -1 = 今日状态尚未从 preferences 恢复（未就绪）
  private _healthRefreshTimer: number = 0; // 进度变更后防抖刷新 health 的定时器句柄（0=空闲）

  getDeviations(): ReadonlyArray<Deviation> {
    return this._deviations;
  }
  async fetchDeviations(): Promise<void> {
    // 偏离为增强信息，拉取失败已在 GoalApiClient 内部降级为空，不影响主流程
    this._deviations = await this._api.fetchDeviations();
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
      const wr: WeeklyReport = await this._api.postWeeklyReport();
      this._weeklyReport = wr;
      this._weeklyMarkedWeekStart = monday;
      return wr;
    } catch (_e) {
      return null;
    }
  }
  async fetchWeeklyReport(): Promise<WeeklyReport | null> {
    const wr: WeeklyReport | null = await this._api.fetchWeeklyReport();
    if (wr !== null) {
      this._weeklyReport = wr;
      this._weeklyMarkedWeekStart = wr.weekStart;
    }
    return wr;
  }

  init(context: common.Context): void {
    // 同步发首帧快照：保三 Tab build 前 AppStorage 已有值；此刻今日状态未恢复 → todayStatusVersion=-1（未就绪）
    publishSnapshot(this);
    // 今日状态异步从 preferences 恢复；完成后翻正版本号并重新发布快照，
    // 让 ChatPage 的 onSnapshotChange 在「状态就绪」后才跑首次折叠判断（否则读空 Map 误判为未打卡）
    this._today.init(context, () => {
      this._todayVersion = 0;
      publishSnapshot(this);
    });
  }

  async bootstrap(): Promise<void> {
    // 1) 设备号登录换 token（内部持久化到 preferences）
    await ensureAuthToken();
    // 1.5) 触发防偏离引擎扫描：后端计算多维偏差并回写 Goal.health，
    //      同时拉取偏离列表供今日页预警卡片/星图亮度联动；失败已在 client 降级为空，不阻塞主流程
    await this.fetchDeviations();
    // 2) 拉取真实看板数据（此时 Goal.health 已由上一步刷新）
    await this.refreshBoardFromServer();
  }

  // 从服务端重拉看板并覆盖本地内存（含已回写的 Goal.health），驱动 UI 变色。
  // 与 bootstrap 共用：落库进度变更后调用即可让 health 实时刷新。
  private async refreshBoardFromServer(): Promise<void> {
    const board = await this._api.getBoard();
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

  // 进度变更后防抖刷新 health：拖动 / 连续勾选合并为一次后台刷新，避免高频请求；
  // 松手 800ms 后由后端重算偏差并回写 Goal.health，再重拉看板把新 health 刷进本地内存。
  private scheduleHealthRefresh(): void {
    if (this._healthRefreshTimer !== 0) {
      clearTimeout(this._healthRefreshTimer);
    }
    this._healthRefreshTimer = setTimeout(() => {
      this._healthRefreshTimer = 0;
      this.fetchDeviations()
        .then((): Promise<void> => this.refreshBoardFromServer())
        .catch((_e: Object): void => { /* 刷新失败不影响已落库的进度 */ });
    }, HEALTH_REFRESH_DEBOUNCE_MS);
  }

  getGoals(): ReadonlyArray<Goal> {
    return this._goals;
  }

  getGoalById(id: string): Goal | undefined {
    return this._goals.find((g: Goal) => String(g.id) === String(id));
  }

  async createGoal(draft: GoalDraftCreate): Promise<void> {
    // 后端返回完整 Goal（含 id / progress=0 / health=green 等默认值），直接入本地缓存
    const created: Goal = await this._api.postGoal(draft);
    // 不可变更新：生成新数组引用，保证 ArkUI ForEach 可靠感知新增（与 refresh/bootstrap 一致）
    this._goals = [...this._goals, created];
    this.notify();
  }

  async deleteGoal(id: string): Promise<void> {
    // 后端硬删（DELETE /api/goals/{id}，204 无响应体）；本地同样过滤掉并 notify 驱动各页刷新
    await this._api.deleteGoal(id);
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
    // 方案 Y（A 路线）：接通后端打卡落库（POST /{id}/checkin），服务端为真相、跨设备一致。
    // 仅 Http 模式发请求（Mock 模式 _useMock 短路）；失败不影响即时交互。
    if (!_useMock) {
      this._api.postCheckin(String(goalId), status)
        .then((serverGoal: Goal): void => { this._applyCheckinGoal(goalId, serverGoal); })
        .catch((_e: Object): void => {
          // 落库失败留待下次启动与后端真值对齐
        });
    }
  }

  // 历史打卡聚合：Mock 无后端，缓存恒空（前端降级全 'none'）；Http 实现会真实拉取回填。
  async fetchCheckinHistory(from: string, to: string): Promise<void> {
    if (_useMock) {
      return; // Mock 无后端
    }
    try {
      const dto = await this._api.getCheckinHistory(from, to);
      this._history.clear();
      for (const d of dto.days) {
        this._history.set(d.date, {
          date: d.date,
          status: d.status as CheckinDayStatus,
          goals: d.goals as CheckinDayGoal[]
        });
      }
      this._accountStreak = typeof dto.accountStreak === 'number' ? dto.accountStreak : 0;
      this.notify();
    } catch (_e) {
      // 拉取失败不阻塞主流程
    }
  }

  getCheckinDayStatus(dateStr: string): CheckinDayStatus | undefined {
    return this._history.get(dateStr)?.status;
  }

  getCheckinDayGoals(dateStr: string): CheckinDayGoal[] {
    return this._history.get(dateStr)?.goals ?? [];
  }
  getAccountStreak(): number {
    return this._accountStreak;
  }

  // 打卡落库后回填打卡相关字段（streakDays / todayTask），避免覆盖本地其它状态。
  private _applyCheckinGoal(goalId: string, serverGoal: Goal): void {
    const idx: number = this._goals.findIndex((x: Goal): boolean => String(x.id) === String(goalId));
    if (idx < 0) {
      return;
    }
    const base: Goal = this._goals[idx];
    base.streakDays = typeof serverGoal.streakDays === 'number' ? serverGoal.streakDays : base.streakDays;
    base.todayTask = serverGoal.todayTask ?? base.todayTask;
    this.notify();
  }

  setMilestoneProgress(goalId: string, krIdx: number, mIdx: number, progress: number): void {
    // 本地立即改 m.progress + notify（拖动即时反馈，与 Mock 一致）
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
    // Task#101：HTTP 模式落库（POST /api/goals/{id}/progress 回写 Goal.krs），重拉不再被覆盖。
    // 后台 best-effort：本地已即时更新，网络失败下次 bootstrap 由服务端真值覆盖，不阻塞 UI。
    // 仅 Http 模式发请求（Mock 模式无后端，用 _useMock 短路避免无效网络调用）。
    if (!_useMock) {
      this._api.postMilestoneProgress(String(goalId), krIdx, mIdx, clamped)
        .then((serverGoal: Goal): void => { this._applyServerGoal(goalId, serverGoal); })
        .catch((_e: Object): void => {
          // 落库失败不影响即时交互；留待下次启动 / 下拉刷新与后端真值对齐
        });
    }
  }
  // 方案 Y #131：用服务端确认值精确回填，根治「乐观改本地 + 重拉快照覆盖」回退。
  // 仅覆盖 krs 进度与整体 progress；health/其它字段以本地为准，不覆盖用户在别处的本地状态。
  private _applyServerGoal(goalId: string, serverGoal: Goal): void {
    const idx: number = this._goals.findIndex((x: Goal): boolean => String(x.id) === String(goalId));
    if (idx < 0 || !serverGoal.krs) {
      return;
    }
    const base: Goal = this._goals[idx];
    // ArkTS 禁止对象 spread（arkts-no-spread），逐字段构造新引用以触发 ForEach 重渲
    const merged: Goal = {
      id: base.id,
      title: base.title,
      type: base.type,
      progress: typeof serverGoal.progress === 'number' ? serverGoal.progress : base.progress,
      health: base.health,
      nextAction: base.nextAction,
      streakDays: base.streakDays,
      polaris: base.polaris,
      krs: serverGoal.krs,
      actions: base.actions,
      dueDays: base.dueDays,
      stardust: base.stardust,
      badges: base.badges,
      archived: base.archived,
      todayTask: base.todayTask,
      startDate: base.startDate,
      endDate: base.endDate,
      aiAssessment: base.aiAssessment,
    };
    const next: Goal[] = [...this._goals];
    next[idx] = merged;
    this._goals = next;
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
  fetchCheckinHistory(from: string, to: string): Promise<void> { return this.active().fetchCheckinHistory(from, to); }
  getCheckinDayStatus(dateStr: string): CheckinDayStatus | undefined { return this.active().getCheckinDayStatus(dateStr); }
  getCheckinDayGoals(dateStr: string): CheckinDayGoal[] { return this.active().getCheckinDayGoals(dateStr); }
  getAccountStreak(): number { return this.active().getAccountStreak(); }
  setMilestoneProgress(goalId: string, krIdx: number, mIdx: number, progress: number): void { this.active().setMilestoneProgress(goalId, krIdx, mIdx, progress); }
  toggleAction(goalId: string, actionIdx: number): void { this.active().toggleAction(goalId, actionIdx); }
  getTodayVersion(): number { return this.active().getTodayVersion(); }
  subscribe(listener: RepositoryListener): () => void { return this.active().subscribe(listener); }
}

export const goalRepository: GoalRepository = new BridgeGoalRepository();

// —— 对外 API 兼容：重新导出被外部文件直接 import 的符号（BoardPage / ChatPage / LongGoalDetailSheet /
// StarMap / Index 等 7 处），保证本次拆分不改动任何引用方的 import 语句。
export { RepoSnapshot, EMPTY_REPO_SNAPSHOT };
export { mondayOfThisWeekIso };

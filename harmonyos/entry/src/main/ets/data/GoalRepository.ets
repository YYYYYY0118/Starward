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

const PREF_NAME: string = 'goalkeeper';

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
  getParkItems(): ReadonlyArray<ParkItem>;
  getAlerts(): ReadonlyArray<AlertItem>;
  getReminderOptions(): ReadonlyArray<string>;
  getAllBadges(): ReadonlyArray<string>;
  // —— 今日打卡状态（源真相在仓库，本地 preferences 持久化）——
  getTodayStatus(goalId: string): TodayStatus;
  setTodayStatus(goalId: string, status: TodayStatus): void;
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
    this.parkItems = parkItems;
    this.alerts = alerts;
    this.allBadges = allBadges;
    this.reminderOptions = reminderOptions;
    this.todayStatusVersion = todayStatusVersion;
  }
}

// 空快照：消费者 @StorageLink 初始默认值（init 已 publishSnapshot，首帧非 undefined，此值仅语法兜底）
export const EMPTY_REPO_SNAPSHOT: RepoSnapshot = new RepoSnapshot([], 0, 0, 0, 0, [], [], [], [], 0);

const REPO_SNAPSHOT_KEY: string = 'repoSnapshot';

// 从仓库读源数据 + 算派生，构造不可变快照（派生只算一次）
function buildSnapshot(repo: GoalRepository): RepoSnapshot {
  const goals: ReadonlyArray<Goal> = repo.getGoals();
  const longCount: number = goals.filter((g: Goal): boolean => g.type === 'long').length;
  const shortCount: number = goals.filter((g: Goal): boolean => g.type === 'short').length;
  const totalStardust: number = goals.reduce((sum: number, g: Goal): number => sum + (g.stardust ?? 0), 0);
  return new RepoSnapshot(
    goals, longCount, shortCount, totalStardust, repo.getAlerts().length,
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
    return this._goals.find((g: Goal) => g.id === id);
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
  private _allBadges: string[] = [];
  private _reminderOptions: string[] = [];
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
    this._reminderOptions = board.reminderOptions;
    // 通知订阅者（C2 打卡持久化刷新 UI 也走此 seam）
    this.notify();
  }

  getGoals(): ReadonlyArray<Goal> {
    return this._goals;
  }

  getGoalById(id: string): Goal | undefined {
    return this._goals.find((g: Goal) => g.id === id);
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

// 组合根（P2.4 起切真实后端）：HttpGoalRepository 拉 /api/board + createGoal 落 /api/goals。
// 需后端在跑（设备号登录 + board 接口可达），否则 Index.ets 的 bootstrap 会失败。
// 无后端纯 UI 调试时改回 `new MockGoalRepository()`（DI 注入点不变，页面零改）。
export const goalRepository: GoalRepository = new HttpGoalRepository();

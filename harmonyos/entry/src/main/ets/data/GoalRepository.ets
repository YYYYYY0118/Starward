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
  goals,
  parkItems,
  alerts,
  allBadges,
  reminderOptions
} from '../models';
import { get } from './http';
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
  getParkItems(): ReadonlyArray<ParkItem>;
  getAlerts(): ReadonlyArray<AlertItem>;
  getReminderOptions(): ReadonlyArray<string>;
  getAllBadges(): ReadonlyArray<string>;
  // —— 今日打卡状态（源真相在仓库，本地 preferences 持久化）——
  getTodayStatus(goalId: string): TodayStatus;
  setTodayStatus(goalId: string, status: TodayStatus): void;
  // —— 变更订阅（异步后端 / C2 打卡持久化刷新 UI 用）——
  subscribe(listener: RepositoryListener): () => void;
}

// 后端 /api/board 响应契约（camelCase，字段与 Goal/ParkItem/AlertItem 完全一致，故可直接断言）
interface GoalBoardDTO {
  goals: Goal[];
  parkItems: ParkItem[];
  alerts: AlertItem[];
  allBadges: string[];
  reminderOptions: string[];
}

// 今日打卡状态管理：内存 Map 为源真相，preferences 落盘（与后端无关的前端本地行为）
class TodayStatusStore {
  private _pref: preferences.Preferences | undefined = undefined;
  private _todayStatus: Map<string, TodayStatus> = new Map<string, TodayStatus>();

  init(context: common.Context): void {
    if (this._pref !== undefined) {
      return; // 仅首次生效
    }
    this._pref = preferences.getPreferences(context, PREF_NAME);
    // 加载已持久化的打卡状态（键前缀 checkin_）
    this._pref.getAll().then((all: Array<[string, preferences.ValueType]>) => {
      for (const entry of all) {
        const key: string = entry[0];
        if (key.startsWith('checkin_')) {
          this._todayStatus.set(key.substring(8), entry[1] as TodayStatus);
        }
      }
    }).catch(() => {
      // 首次无数据或读取失败：忽略，使用内存默认值
    });
  }

  get(goalId: string): TodayStatus {
    return this._todayStatus.get(goalId) ?? 'none';
  }

  set(goalId: string, status: TodayStatus): void {
    this._todayStatus.set(goalId, status);
    if (this._pref !== undefined) {
      this._pref.put('checkin_' + goalId, status).then(() => {
        this._pref?.flush();
      });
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

  init(context: common.Context): void {
    this._today.init(context);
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

  setTodayStatus(goalId: string, status: TodayStatus): void {
    this._today.set(goalId, status);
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

  init(context: common.Context): void {
    this._today.init(context);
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

  setTodayStatus(goalId: string, status: TodayStatus): void {
    this._today.set(goalId, status);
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
    for (const l of this._listeners) {
      l();
    }
  }
}

// 组合根：当前接真实后端；要回退 Mock 改这一行即可（DI 注入点不变，页面零改）。
export const goalRepository: GoalRepository = new HttpGoalRepository();

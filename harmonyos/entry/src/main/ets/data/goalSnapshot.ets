// 应用级快照：仓库独占写、消费者经 @StorageLink('repoSnapshot') 单向读（I6）。
// 不可变快照：每次 notify 新建实例 + AppStorage.setOrCreate 换引用触发消费者重渲染；
// 派生（long/short/totalStardust/alertCount）只算一次，收口 BoardPage/StarMap 重复计算。
// 本文件仅依赖领域模型，不依赖 GoalRepository 实现，避免循环依赖。
import { Goal, Deviation, ParkItem, AlertItem } from '../models';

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

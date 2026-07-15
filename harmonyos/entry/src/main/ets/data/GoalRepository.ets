// 数据抽象层：页面只依赖本仓库接口，不直接耦合 models 的具体常量。
// 当前为 mock 实现；后端接入时新增 HttpGoalRepository 并替换下方导出即可，页面零改。
import { Goal, ParkItem, AlertItem, goals, parkItems, alerts, allBadges, reminderOptions } from '../models';

export interface GoalRepository {
  goals: Goal[];
  parkItems: ParkItem[];
  alerts: AlertItem[];
  allBadges: string[];
  reminderOptions: string[];
}

class MockGoalRepository implements GoalRepository {
  goals: Goal[] = goals;
  parkItems: ParkItem[] = parkItems;
  alerts: AlertItem[] = alerts;
  allBadges: string[] = allBadges;
  reminderOptions: string[] = reminderOptions;
}

export const goalRepository: GoalRepository = new MockGoalRepository();

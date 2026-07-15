// Hypium 单元测试：目标纯逻辑（healthColor / capsuleHealthColor / formatDueDays / goalStatusText）
// 路径：entry/src/test/GoalLogic.test.ets
// 运行：DevEco → 运行/调试配置选 ArkTS Unit Test，或 hvigor 测试任务（需模拟器/真机）
import { describe, it, expect } from '@ohos/hypium';
import {
  healthColor,
  capsuleHealthColor,
  formatDueDays,
  goalStatusText,
  HEALTH_COLORS,
  HEALTH_RED_ACCENT
} from '../main/ets/utils/goalLogic';
import { Goal } from '../main/ets/models';

// 构造最小 Goal 用于 goalStatusText 测试（必填字段齐全，可选字段按需覆盖）
function makeGoal(overrides: Partial<Goal>): Goal {
  const base: Goal = {
    id: 't',
    title: '测试目标',
    type: 'long',
    progress: 50,
    health: 'green',
    nextAction: ''
  };
  return { ...base, ...overrides };
}

export default function goalLogicTest() {
  describe('healthColor', () => {
    it('green 返回健康绿', () => {
      expect(healthColor('green')).assertEqual('#57A64B');
    });
    it('yellow 返回警示黄', () => {
      expect(healthColor('yellow')).assertEqual('#E6A53C');
    });
    it('red 返回警示红', () => {
      expect(healthColor('red')).assertEqual('#E0443E');
    });
  });

  describe('capsuleHealthColor', () => {
    it('red 用橙琥珀警示色', () => {
      expect(capsuleHealthColor('red')).assertEqual(HEALTH_RED_ACCENT);
    });
    it('green/yellow 同健康色', () => {
      expect(capsuleHealthColor('green')).assertEqual(HEALTH_COLORS.green);
      expect(capsuleHealthColor('yellow')).assertEqual(HEALTH_COLORS.yellow);
    });
  });

  describe('formatDueDays', () => {
    it('有截止日返回 D-n', () => {
      expect(formatDueDays(14)).assertEqual('D-14');
    });
    it('无截止日返回空串', () => {
      expect(formatDueDays(undefined)).assertEqual('');
    });
  });

  describe('goalStatusText', () => {
    it('red 提示已停滞', () => {
      expect(goalStatusText(makeGoal({ health: 'red', title: '雅思' })))
        .assertEqual('「雅思」已停滞，需要介入 · 和 AI 聊聊');
    });
    it('yellow 提示进度偏慢', () => {
      expect(goalStatusText(makeGoal({ health: 'yellow', title: '转行' })))
        .assertEqual('「转行」进度偏慢');
    });
    it('短期+连续天数 提示连续 N 天', () => {
      expect(goalStatusText(makeGoal({ type: 'short', streakDays: 5, title: '打卡' })))
        .assertEqual('「打卡」连续 5 天');
    });
    it('其余 显示进度百分比', () => {
      expect(goalStatusText(makeGoal({ title: '读书', progress: 30 })))
        .assertEqual('「读书」进度 30%');
    });
  });
}

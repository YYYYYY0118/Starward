// Hypium 单元测试：目标纯逻辑（healthColor / capsuleHealthColor / formatDueDays / goalStatusText）
// 路径：entry/src/test/GoalLogic.test.ets
// 运行：DevEco → 运行/调试配置选 Local Test（host 模式，无需模拟器/真机，可 CI）
// ⚠️ Hypium 用例名（describe/it 首参）必须是 [a-zA-Z][a-zA-Z0-9_.]* 的 ASCII 标识符，
//    中文/空格非法（报 00521002）。中文语义放注释，不要放用例名。
import { describe, it, expect, DEFAULT } from '@ohos/hypium';
import {
  healthColor,
  capsuleHealthColor,
  formatDueDays,
  goalStatusText,
  milestoneColor,
  milestoneLabel,
  HEALTH_COLORS,
  HEALTH_RED_ACCENT
} from '../main/ets/utils/goalLogic';
import { Goal, MilestoneStatus } from '../main/ets/models';

// 构造最小 Goal 用于 goalStatusText 测试（必填字段齐全，可选字段按需覆盖）
// ⚠️ ArkTS 禁止对象 spread（arkts-no-spread），用 ?? 逐字段合并；
//    且必须显式带上 overrides 可能携带的可选字段（如 streakDays），否则原 spread 语义会丢失。
function makeGoal(overrides: Partial<Goal>): Goal {
  return {
    id: overrides.id ?? 't',
    title: overrides.title ?? '测试目标',
    type: overrides.type ?? 'long',
    progress: overrides.progress ?? 50,
    health: overrides.health ?? 'green',
    nextAction: overrides.nextAction ?? '',
    streakDays: overrides.streakDays
  };
}

export default function goalLogicTest() {
  describe('healthColor', () => {
    // 健康绿
    it('healthColor_green_returns_green', DEFAULT, () => {
      expect(healthColor('green')).assertEqual('#57A64B');
    });
    // 警示黄
    it('healthColor_yellow_returns_yellow', DEFAULT, () => {
      expect(healthColor('yellow')).assertEqual('#E6A53C');
    });
    // 警示红
    it('healthColor_red_returns_red', DEFAULT, () => {
      expect(healthColor('red')).assertEqual('#E0443E');
    });
  });

  describe('capsuleHealthColor', () => {
    // 停滞(red)用橙琥珀警示色
    it('capsule_red_uses_amber_accent', DEFAULT, () => {
      expect(capsuleHealthColor('red')).assertEqual(HEALTH_RED_ACCENT);
    });
    // green/yellow 与健康色一致
    it('capsule_green_yellow_same_as_health', DEFAULT, () => {
      expect(capsuleHealthColor('green')).assertEqual(HEALTH_COLORS.green);
      expect(capsuleHealthColor('yellow')).assertEqual(HEALTH_COLORS.yellow);
    });
  });

  describe('formatDueDays', () => {
    // 有截止日返回 D-n
    it('formatDueDays_with_due_returns_Dn', DEFAULT, () => {
      expect(formatDueDays(14)).assertEqual('D-14');
    });
    // 无截止日返回空串
    it('formatDueDays_without_due_returns_empty', DEFAULT, () => {
      expect(formatDueDays(undefined)).assertEqual('');
    });
  });

  describe('goalStatusText', () => {
    // red 提示已停滞
    it('goalStatusText_red_stalled', DEFAULT, () => {
      expect(goalStatusText(makeGoal({ health: 'red', title: '雅思' })))
        .assertEqual('「雅思」已停滞，需要介入 · 和 AI 聊聊');
    });
    // yellow 提示进度偏慢
    it('goalStatusText_yellow_slow', DEFAULT, () => {
      expect(goalStatusText(makeGoal({ health: 'yellow', title: '转行' })))
        .assertEqual('「转行」进度偏慢');
    });
    // 短期 + 连续天数 提示连续 N 天
    it('goalStatusText_short_streak_N_days', DEFAULT, () => {
      expect(goalStatusText(makeGoal({ type: 'short', streakDays: 5, title: '打卡' })))
        .assertEqual('「打卡」连续 5 天');
    });
    // 其余 显示进度百分比
    it('goalStatusText_others_progress_percent', DEFAULT, () => {
      expect(goalStatusText(makeGoal({ title: '读书', progress: 30 })))
        .assertEqual('「读书」进度 30%');
    });
  });

  describe('milestoneColor', () => {
    // 已完成 → 健康绿
    it('milestoneColor_done_returns_green', DEFAULT, () => {
      expect(milestoneColor('done')).assertEqual('#57A64B');
    });
    // 进行中 → 蓝
    it('milestoneColor_active_returns_blue', DEFAULT, () => {
      expect(milestoneColor('active')).assertEqual('#2F6FE4');
    });
    // 已停滞 → 红
    it('milestoneColor_paused_returns_red', DEFAULT, () => {
      expect(milestoneColor('paused')).assertEqual('#E0443E');
    });
    // 未开始 → 灰
    it('milestoneColor_todo_returns_gray', DEFAULT, () => {
      expect(milestoneColor('todo')).assertEqual('#C7C7CC');
    });
  });

  describe('milestoneLabel', () => {
    it('milestoneLabel_done', DEFAULT, () => {
      expect(milestoneLabel('done')).assertEqual('已完成');
    });
    it('milestoneLabel_active', DEFAULT, () => {
      expect(milestoneLabel('active')).assertEqual('进行中');
    });
    it('milestoneLabel_paused', DEFAULT, () => {
      expect(milestoneLabel('paused')).assertEqual('已停滞');
    });
    it('milestoneLabel_todo', DEFAULT, () => {
      expect(milestoneLabel('todo')).assertEqual('未开始');
    });
  });
}

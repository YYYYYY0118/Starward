// Hypium 单元测试：周报弹出判定（纯函数 shouldPopupWeeklyReport）
// 路径：entry/src/test/WeeklyReport.test.ets
// 运行：DevEco → 运行/调试配置选 Local Test（host 模式，无需模拟器/真机，可 CI）
// ⚠️ Hypium 用例名（describe/it 首参）必须是 [a-zA-Z][a-zA-Z0-9_.]* 的 ASCII 标识符，
//    中文/空格非法（报 00521002）。中文语义放注释，不要放用例名。
import { describe, it, expect, DEFAULT } from '@ohos/hypium';
import { shouldPopupWeeklyReport } from '../main/ets/utils/weeklyReportLogic';

// 本周一锚点（与 mondayOfThisWeekIso 输出格式一致：YYYY-MM-DD）
const MONDAY = '2026-07-20';
const LAST_MONDAY = '2026-07-13';

export default function weeklyReportTest() {
  describe('shouldPopupWeeklyReport', () => {
    // 用例一：今天就是周一的首次今日（本周尚未生成周报）+ 有目标 → 弹窗
    it('monday_first_open_with_goals_shows', DEFAULT, () => {
      const r: boolean = shouldPopupWeeklyReport({
        dayOfWeek: 1,
        thisMonday: MONDAY,
        existingWeekStart: null,
        goalCount: 2
      });
      expect(r).assertEqual(true);
    });

    // 用例二：今天不是周一（周三）→ 不弹
    it('not_monday_does_not_show', DEFAULT, () => {
      const r: boolean = shouldPopupWeeklyReport({
        dayOfWeek: 3,
        thisMonday: MONDAY,
        existingWeekStart: null,
        goalCount: 2
      });
      expect(r).assertEqual(false);
    });

    // 周一但本周已生成过周报（首开已弹，再次进入）→ 不重复弹
    it('monday_already_generated_this_week_hides', DEFAULT, () => {
      const r: boolean = shouldPopupWeeklyReport({
        dayOfWeek: 1,
        thisMonday: MONDAY,
        existingWeekStart: MONDAY,
        goalCount: 2
      });
      expect(r).assertEqual(false);
    });

    // 周一但有目标（无目标则无内容可生成）→ 不弹
    it('monday_no_goals_hides', DEFAULT, () => {
      const r: boolean = shouldPopupWeeklyReport({
        dayOfWeek: 1,
        thisMonday: MONDAY,
        existingWeekStart: null,
        goalCount: 0
      });
      expect(r).assertEqual(false);
    });

    // 周日（dayOfWeek=0）→ 不弹
    it('sunday_does_not_show', DEFAULT, () => {
      const r: boolean = shouldPopupWeeklyReport({
        dayOfWeek: 0,
        thisMonday: MONDAY,
        existingWeekStart: null,
        goalCount: 2
      });
      expect(r).assertEqual(false);
    });

    // 周一但已存在"上周"周报（非本周）→ 视为本周首开 → 弹
    it('monday_old_week_report_shows', DEFAULT, () => {
      const r: boolean = shouldPopupWeeklyReport({
        dayOfWeek: 1,
        thisMonday: MONDAY,
        existingWeekStart: LAST_MONDAY,
        goalCount: 1
      });
      expect(r).assertEqual(true);
    });

    // 周二但已存在本周周报（理论上不应发生，但即使如此也不应再弹）
    it('tuesday_with_this_week_report_hides', DEFAULT, () => {
      const r: boolean = shouldPopupWeeklyReport({
        dayOfWeek: 2,
        thisMonday: MONDAY,
        existingWeekStart: MONDAY,
        goalCount: 2
      });
      expect(r).assertEqual(false);
    });

    // TEST ONLY：强制开关忽略日期与已生成判定 → 弹（覆盖"非周一且本周已生成"等回归场景）
    it('force_show_ignores_existing_and_day', DEFAULT, () => {
      const r: boolean = shouldPopupWeeklyReport({
        dayOfWeek: 2,
        thisMonday: MONDAY,
        existingWeekStart: MONDAY,
        goalCount: 0, // 即便无目标，forceShow 也强制弹（仅测试用）
        forceShow: true
      });
      expect(r).assertEqual(true);
    });
  });
}

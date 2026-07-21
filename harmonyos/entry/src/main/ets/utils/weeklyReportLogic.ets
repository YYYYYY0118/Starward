// 周报弹出判定（纯函数，便于单测）。
// 把"要不要弹周报卡片"的判定从 Index.maybeShowWeeklyReport 中剥离出来——
// 原函数把判定与拉取/生成/改 UI 状态混在一起，无法单测；这里只负责决策，副作用留在调用方。
//
// 语义与历史实现一致（迁移不改生产行为）：
//   1) 本周已有周报（existingWeekStart === 本周一）→ 不弹（防重复，与后端同周 upsert 一致）
//   2) 非周一 → 不弹
//   3) 无目标 → 不弹（无内容可生成）
//   其余情况 → 弹
// 测试覆盖：forceShow=true 时上述 1/2 判定被忽略，强制弹出（仅 Instrument UI 测试经钩子注入）。
// 所有输入由调用方传入（dayOfWeek / thisMonday / existingWeekStart / goalCount），
// 函数内部不读 new Date() / goalRepository，保证确定性、可注入、可单测。

export interface WeeklyTriggerInput {
  // 星期几：对应 Date.getDay()，0=周日..6=周六
  dayOfWeek: number;
  // 本周一 ISO 日期（YYYY-MM-DD），调用方算好传入（如 mondayOfThisWeekIso()）
  thisMonday: string;
  // 已拉取到的周报 weekStart；无周报传 null
  existingWeekStart: string | null;
  // 当前目标数量
  goalCount: number;
  // TEST ONLY：Instrument UI 测试经 AppStorage.weeklyForceMonday 注入；
  // true 时忽略"日期 / 本周已生成"判定，强制弹出周报卡片（任意一天回归验证用）。生产环境不传。
  forceShow?: boolean;
}

// 返回 true 表示本次进入应弹出周报卡片
export function shouldPopupWeeklyReport(input: WeeklyTriggerInput): boolean {
  // TEST ONLY：测试强制弹出（覆盖日期与已生成判定），生产环境不传
  if (input.forceShow === true) {
    return true;
  }
  // 1) 本周已生成过（之前首开时已生成并落库）→ 不重复弹
  if (input.existingWeekStart !== null && input.existingWeekStart === input.thisMonday) {
    return false;
  }
  // 2) 仅周一弹出
  if (input.dayOfWeek !== 1) {
    return false;
  }
  // 3) 无目标不弹（无内容可生成）
  if (input.goalCount <= 0) {
    return false;
  }
  return true;
}

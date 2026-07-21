// DevEco 聚合清单（向导自动生成；本项目为手写用例，故手动补齐）。
// 作用：被 .test/testability/pages/Index.ets 以 `import testsuite from '../../../src/test/List.test'` 引用，
// 由 Hypium.hypiumTest(...) 调用 testsuite() → 逐个触发各用例的 describe 注册。
// ⚠️ 维护约定：每新增一个 *.test.ets 用例，必须在此 import 并加入 testsuite() 调用，否则不会被运行。
import goalLogicTest from './GoalLogic.test';
import goalRepositoryTest from './GoalRepository.test';
import weeklyReportTest from './WeeklyReport.test';
import goalModelTest from './GoalModel.test';
import themeTokensTest from './ThemeTokens.test';

export default function testsuite() {
  goalLogicTest();
  goalRepositoryTest();
  weeklyReportTest();
  goalModelTest();
  themeTokensTest();
}

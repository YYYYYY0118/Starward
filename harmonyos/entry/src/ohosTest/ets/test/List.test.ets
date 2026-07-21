import weeklyReportUiTest from './WeeklyReport.ui.test';
import themeTokensTest from './ThemeTokens.ui.test';
import sseParserTest from './SseParser.ui.test';

export default function testsuite() {
  weeklyReportUiTest();
  themeTokensTest();
  sseParserTest();
}
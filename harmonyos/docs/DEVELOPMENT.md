# Starward 前端 — 开发指南（DEVELOPMENT）

> 面向开发者。路径相对 `harmonyos/`。纯 ArkTS 逻辑可用 Node 等价断言验证；UI 须在 DevEco + 模拟器/真机。

## 1. 环境要求

- **DevEco Studio**（最新版）+ **HarmonyOS SDK（API 13）**
- 真机/模拟器：API 13（模拟器不支持 Account Kit 登录，需真机测华为登录）
- 包管理：Ohpm（`oh-package.json5`），测试依赖 `@ohos/hypium 1.0.19`

## 2. 打开与运行

1. DevEco Studio 打开 `harmonyos/`。
2. 配置签名：`build-profile.json5` 的 `signingConfigs`（或 DevEco 自动生成 debug 证书）。⚠️ 签名含本地绝对路径与密码，勿提交。
3. 配置后端：改 `data/http.ts::API_BASE_URL`（模拟器 `10.0.2.2` 访问宿主机；真机改局域网 IP；部署服务器后可固定）。参考 [DEPLOYMENT § 后端地址](./DEPLOYMENT.md#4-后端地址)。
4. 选 `entry` 模块 → 运行到 API 13 模拟器或真机。
5. 首次进入 `OnboardingPage`：华为 / 手机号 / 游客。

## 3. 调试辅助

- **无后端设备测试**：通过 Want 参数 `mockData='true'` 拉起，触发 `setMockMode(true)`（`EntryAbility.applyMockFlag` → `GoalRepository.setMockMode`），走 `MockGoalRepository`。
- **强制周报弹窗**：Want `weeklyForceMonday='true'`（`EntryAbility.applyWeeklyForceFlag` → `Index` @Watch 强制），配合 `mockData='true'` 可在 Instrument 测试断言周报内容。
- **主题/人设实时切换**：`SettingsPage` 改 `AppStorage` 键 `theme`/`persona`，全局 `@StorageLink` 即时响应。

## 4. 测试编写

测试在 `entry/src/test/`（Local 单测，host 模式可 CI）与 `entry/src/ohosTest/`（Instrument UI/设备测试）。

### Local 单测（`entry/src/test/`，`import { describe, it, expect, DEFAULT } from '@ohos/hypium'`）

- `GoalLogic.test.ets`：healthColor/capsuleHealthColor/formatDueDays/goalStatusText/milestoneColor/milestoneLabel
- `GoalModel.test.ets`：`buildGoalFromDraft` 默认值/字段透传/里程碑默认 todo
- `WeeklyReport.test.ets`：`shouldPopupWeeklyReport` 各分支
- `ThemeTokens.test.ets`：仅 `uiTokens` 常量（纯值，零 ArkUI 依赖）
- `GoalRepository.test.ets`：今日打卡 `getTodayStatus/setTodayStatus`（仅内存态）

> ⚠️ **聚合清单**：新增 `*.test.ets` 必须在 `entry/src/test/List.test.ets` 登记（`testsuite()` 调用），否则不运行。

### Instrument 测试（`entry/src/ohosTest/ets/test/`，需设备/API13 模拟器）

- `WeeklyReport.ui.test.ets`：`it(name, 0, async)` 经 Want 拉起主应用 → 断言周报标题与 summary 子串（用 `findComponent(ON.text('本周共', CONTAINS))` 锚定全局唯一无空格子串）。
- `ThemeTokens.ui.test.ets`：`themeTokens(t)` 含 `BlurStyle.NONE`（Local 会崩，故放 Instrument）。
- `SseParser.ui.test.ets`：依赖 `@kit.ArkTS` TextDecoder（仅设备运行时），覆盖分片/跨片 UTF-8/flush。

### Hypium 用法坑

- 用例名首参须 `[a-zA-Z][a-zA-Z0-9_.]*`（中文/空格报 `00521002`）；中文语义放注释。
- `it(name, filter, fn)` 必 3 参：Local 用 `DEFAULT`，Instrument 用 `0`。
- Local host 模式无 ArkUI 运行时：`themeTokens`/`SseParser` 放 Instrument。
- `findComponents`（复数）多/零匹配均返回 `null`；`ON.text` 含空格零匹配 → 用 `findComponent`（单数）+ 唯一无空格子串。
- ArkTS 禁对象 spread（断言逐字段）。

## 5. 代码组织约定

- **数据收口**：页面经 `GoalRepository` 接口消费（`getGoals()` 返回 `ReadonlyArray`），禁直连可变数组；变更走 `createGoal`/`deleteGoal` + `subscribe` 重绘。
- **视觉常量收口 `theme.ts`**：颜色/圆角/间距走 `themeTokens(t)` / `uiTokens`，页面禁硬编码（审查规则 H1/H4/M4）。
- **逻辑纯函数化**：目标计算（`utils/goalLogic.ets`）、周报判定（`utils/weeklyReportLogic.ets`）为纯函数，便于单测。
- **平台能力封装**：系统栏（`utils/systemBar.ets`）、键盘避让（`components/KeyboardAware.ets`）、Canvas 重绘（`components/CanvasChart.ets`）统一封装，消除页面散写。
- **状态单一写入**：`repoSnapshot` 由仓库独占写、消费者单向读。

## 6. 常见坑

- **无鸿蒙 SDK 的 CI**：沙箱不能编译 ArkTS，纯逻辑用 Node 等价断言验证；UI 错误须用户 DevEco 反馈后远程诊断。
- **花括号误报**：含 `${}` 模板的文件用「原始 `{}`/`}` 计数」校验平衡（自写扫描器会因模板跳过逻辑误判）。
- **后端地址漂移**：`API_BASE_URL` 硬编码易随网络 IP 失败；根治待办=启动探测/设置页可填+持久化。
- **Commit 前**：确认 `.test/`、构建产物、`*.db`、签名/`.env` 已被 gitignore（见 CONTRIBUTING § 安全）。

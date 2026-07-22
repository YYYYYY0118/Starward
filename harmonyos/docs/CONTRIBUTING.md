# Starward 前端 — 贡献指南（CONTRIBUTING）

> 面向贡献者。与 `../backend/docs/CONTRIBUTING.md` 提交约定一致。

## 1. 代码风格

- **ArkTS 严格模式**：禁 `any/unknown`、禁对象 spread（`arkts-no-spread`）、禁索引签名、禁内联对象字面量类型 → 用显式 `interface` 承接（参考 `ChatPage.ets` 的 `AsrEngineExtraParams` / `CapabilitiesReq`）。
- **命名**：组件 PascalCase（`struct Xxx` / `@Component struct Xxx`），工具/函数 camelCase，常量 UPPER_SNAKE 或收口 `theme.ts`/`utils/goalLogic.ets`。
- **视觉常量收口**：颜色/圆角/间距走 `theme.ts`（`themeTokens`/`uiTokens`），页面禁硬编码（审查规则 H1/H4/M4）。
- **状态**：全局 `@StorageLink` 键集中于 `pages/Index.ets` 与 `data/GoalRepository.ets` 注释；`repoSnapshot` 仓库独占写、消费者单向读。

## 2. 提交约定

语义化前缀（与后端一致）：`feat:` / `fix:` / `refactor:` / `chore:` / `docs:` / `test:`。
> ⚠️ **不自动提交**：本仓库约定 AI/协助工具改动后**不自动 commit**，须负责人 review 后手动提交。普通贡献者 PR 前本地/DevEco 自测通过。

## 3. 测试要求

- 纯逻辑改动补 Local 单测（`entry/src/test/`）：目标计算 `utils/goalLogic.ets`、模型 `models.ts`、周报判定 `utils/weeklyReportLogic.ets`、主题 `theme.ts` 纯值。
- 依赖 ArkUI 运行时/TextDecoder 的（如 `themeTokens` 含 `BlurStyle`、SseParser）放 Instrument（`entry/src/ohosTest/`）。
- **新增 `*.test.ets` 必须登记**到 `entry/src/test/List.test.ets` 与 `entry/src/ohosTest/ets/test/List.test.ets` 的 `testsuite()`，否则不运行。
- UI 断言用 `findComponent(ON.text('唯一无空格子串', CONTAINS))`，避开 `findComponents` 多匹配返 null 与空格串零匹配坑。

## 4. 新增组件 / 能力流程

- **新页面/组件**：放 `pages/` 或 `components/`，视觉常量走 `theme.ts`；平台能力（系统栏/键盘/Canvas）复用 `utils/systemBar.ets` / `components/KeyboardAware.ets` / `components/CanvasChart.ets`，勿散写。
- **新数据来源**：扩展 `data/GoalRepository.ets::GoalRepository` 接口 + 在 `HttpGoalRepository` 实现 + 必要时 `MockGoalRepository` 同步（保证无后端可测）；经 `RepoSnapshot` 发布。
- **新 ArkTS 坑**：沉淀到 `arkts.md` 的「Development-Phase Guardrails」与团队复盘（开发阶段规避优先于 review 拦截）。

## 5. 安全须知

- **密钥/签名不进仓库**：`build-profile.json5` 签名含本地绝对路径与明文密码，应 `.gitignore` / CI 注入；后端 `.env` 已被忽略。
- **不信任前端身份**：`unionID` 由 Account Kit 响应提供并传后端校验，前端不调华为 userinfo REST（实测 404）。
- **登出完整清场**：`data/auth.ts::logout` 须后端吊销 + 取消华为授权 + 清 token + 复位 `onboarding_seen`/`needOnboarding`，否则永远静默登录换不了号。
- **构建产物/缓存**：`.test/`、`*.db`、构建输出应 gitignore。

## 6. 评审清单（PR 自查）

- [ ] ArkTS 严格模式无新告警（无 `any`/spread/索引签名）
- [ ] 视觉常量走 `theme.ts`，无页面硬编码颜色/圆角
- [ ] 新增/修改逻辑有测试且登记到 List.test.ets
- [ ] 数据经 `GoalRepository` 接口，未直连可变数组
- [ ] 无密钥/签名/绝对路径进代码
- [ ] 文档更新（API.md 调用映射 / ARCHITECTURE 组件表如有变化）

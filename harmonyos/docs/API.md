# Starward 前端 — API 调用参考（API）

> 面向后端与集成方。本文件描述前端 `data/http.ts` / `data/auth.ts` 实际调用的后端端点（后端实现见 `../backend/docs/API.md`）。路径为前端代码符号，相对 `harmonyos/entry/src/main/ets/`。

## 1. 网络封装

- `data/http.ts::request` / `get` / `post` / `put` / `del`：薄封装 `@kit.NetworkKit` `http.createHttp()`。
  - 自动注入 `Authorization: Bearer <token>`（`tokenStore.getToken`）。
  - `connectTimeout`/`readTimeout` 默认 10000ms；AI 流式传大值。
  - `204` 视为成功返回 `{}`（DELETE 无体）。
  - 非 2xx 抛 `ApiError`（携带 `code` = HTTP 状态码）。
  - 401 触发 `setUnauthorizedHandler` 注册的 `onSessionExpired`（见 `data/auth.ts`）。
- `API_BASE_URL`（`data/http.ts` let）：默认 `http://192.168.1.80:8000`；`setApiBaseUrl` / `getApiBaseUrl`。

## 2. 鉴权流程

- **游客**：`data/auth.ts::ensureAuthToken` → `post('/api/auth/device-login')` 用本地 `getDeviceId()` 换 JWT → `tokenStore.setToken`。
- **华为**：`pages/Index.ets::onHuaweiLogin` 走 Account Kit 标准登录拿 `AuthorizationWithHuaweiIDCredential`（含 `unionID`/`authorizationCode`）→ `data/auth.ts::huaweiLogin(code, unionId)` → `post('/api/auth/huawei-login')`。
- **手机号**：`OnboardingPage` → `data/auth.ts::phoneSendCode` / `phoneLogin`。
- **登出**：`data/auth.ts::logout` → `post('/api/auth/logout')`（后端吊销 jti）+ 取消华为授权 + 清本地 token。

## 3. 端点调用映射

| 前端动作 | 方法 + 路径 | 实现符号 |
|---|---|---|
| 设备登录 | POST `/api/auth/device-login` | `data/auth.ts::ensureAuthToken` |
| 华为登录 | POST `/api/auth/huawei-login` | `data/auth.ts::huaweiLogin` |
| 发验证码 | POST `/api/auth/phone-send-code` | `data/auth.ts::phoneSendCode` |
| 手机号登录 | POST `/api/auth/phone-login` | `data/auth.ts::phoneLogin` |
| 登出 | POST `/api/auth/logout` | `data/auth.ts::logout` |
| 拉全量数据 | GET `/api/board` | `data/GoalRepository.ets::HttpGoalRepository.bootstrap` |
| 创建目标 | POST `/api/goals` | `HttpGoalRepository.createGoal` |
| 删除目标 | DELETE `/api/goals/{id}` | `HttpGoalRepository.deleteGoal`（204） |
| 日检视打卡 | POST `/api/goals/{id}/checkin` | 经 `TodayStatusStore` + 后端（见 goals 路由） |
| 防偏离扫描 | GET `/api/chat/deviations` | `HttpGoalRepository.fetchDeviations` |
| 取周报 | GET `/api/chat/weekly-report` | `HttpGoalRepository.fetchWeeklyReport` |
| 生成周报 | POST `/api/chat/weekly-review` | `HttpGoalRepository.generateWeeklyReport` |
| 对话（流式） | POST `/api/chat/stream` | `pages/ChatPage.ets::streamOnce`（requestInStream + SseParser） |
| 能力聚合 | POST `/api/chat/capabilities` | `ChatPage.maybeRunCapabilities` |

> DTO 字段命名：前端 `models.ts` 与后端 `app/schemas/goal.py` 经 camelCase 对齐；`HttpGoalRepository` 内部 `GoalBoardDTO` / `DeviationDTO` + `normDeviationType` / `normDeviationSeverity` 做字面量收窄（规避 ArkTS 断言坑）。

## 4. SSE 流式

- `pages/ChatPage.ets::streamOnce` 直接用 `http.createHttp().requestInStream(url, {...})` + `on('dataReceive')` 拿 `ArrayBuffer` 分片 → 喂给 `utils/SseParser.ets::SseParser.feed(chunk)` → 解析 `SseEvent[]` 逐 token 渲染。
- **不用 `fetch_event_source`**（真机推迟到连接关闭才回调，无流式效果）。
- 流结束调 `SseParser.flush()` 补残留末行。

## 5. 错误约定

- `ApiError.code` = HTTP 状态码；非 2xx 抛异常由调用方 catch。
- 401：触发 `onSessionExpired` → 清 token + `needOnboarding=true` → Index 重弹登录（不再静默游客降级）。
- 网络/超时：由 `request` 抛出，UI 层 `gateView()` 显示失败重试。
- 后端降级（LLM 缺 key 等）：返回占位/空结果，前端正常展示不崩。

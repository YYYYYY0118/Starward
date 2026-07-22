# Starward 后端 — API 参考（API）

> 面向前端与集成方。所有路由以 `/api` 为前缀（见 `app/main.py` 挂载）。引用格式 `path::symbol` 指向路由 handler。
> 端点路径统一写为 `/api/...`；handler 实现见 `app/routes/*`。

## 1. 鉴权

除 `/health`、`/db-check`、`/api/auth/*` 登录类端点外，均需在请求头携带：

```
Authorization: Bearer <access_token>
```

校验由 `app/api/deps.py::get_current_user` 统一处理：解析 JWT（`app/core/security.py::decode_token`，HS256）→ 查 `RevokedToken` 表做主动吊销 → 加载 `User`。失败返回 **401**。token 由登录端点签发，默认有效期 30 天（`ACCESS_TOKEN_EXPIRE_MINUTES`）。

## 2. 端点总览

### 2.1 账号 `/api/auth`（prefix `app/routes/auth.py`）

| Method | Path | 鉴权 | 职责 |
|---|---|---|---|
| POST | `/api/auth/device-login` | 否 | 游客设备号登录：设备号换 JWT（最小 user） |
| POST | `/api/auth/huawei-login` | 否 | 华为授权码换 `union_id` 建/绑账号后发 JWT |
| POST | `/api/auth/phone-send-code` | 否 | 发短信验证码（未配短信商走 dev mock；60s/号限频） |
| POST | `/api/auth/phone-login` | 否 | 手机号 + 验证码登录换 JWT |
| POST | `/api/auth/logout` | 是 | 当前 token 的 jti 写入 `RevokedToken` 使其失效 |
| GET  | `/api/auth/me` | 是 | 返回当前登录用户 |

> 华为登录流程（`app/routes/auth.py::huawei_login`）：前端传 `authorizationCode` + `unionId`（仅作一致性校验）；后端用 `app/core/huawei.py::exchange_huawei_code` 换 `id_token`，解析真实 `union_id`（**以服务端为准，不信任前端值**）；`union_id` 不一致返回 400。未配华为凭证时返回 503。

### 2.2 对话与能力 `/api/chat`（prefix `app/routes/chat.py`）

| Method | Path | 鉴权 | 职责 |
|---|---|---|---|
| POST | `/api/chat` | 是 | 非流式对话：persona（gentle/strict）→ system prompt，调 provider.chat 返回 AI 文本 |
| POST | `/api/chat/stream` | 是 | 流式对话（SSE）：逐 token 封装 OpenAI 兼容 `data: {...}` |
| POST | `/api/chat/capabilities` | 是 | 能力聚合（STREAM_END）：单次往返触发 extract/delete/daily_review/progress_quant，返回 drafts/intents/reviews/progress_suggestions（**不落库**） |
| GET  | `/api/chat/deviations` | 是 | 防偏离扫描：跑 `deviation_detect` 规则引擎，清旧偏离 Alert 后落新 Alert，返回 `DeviationOut[]` |
| POST | `/api/chat/weekly-review` | 是 | 周报生成并**落库** `WeeklyReport`（LLM 或降级合成；同 `week_start` 幂等 upsert） |
| GET  | `/api/chat/weekly-report` | 是 | 取最近周报（本周优先，否则最新）；无则 null |

> `persona` 由 `app/routes/chat.py::_PERSONA_PROMPTS` 提供 gentle/strict 两种人设；能力聚合由 `app/routes/chat.py::run_capabilities` 经 `CapabilityOrchestrator.run(trigger="STREAM_END", ...)` 调度。

### 2.3 目标 `/api/goals`（prefix `app/routes/goals.py`）

| Method | Path | 鉴权 | 职责 |
|---|---|---|---|
| GET    | `/api/goals` | 是 | 当前用户目标列表（不含已归档，预加载 milestones） |
| POST   | `/api/goals` | 是 | 创建目标（含 milestones 嵌套），201 |
| GET    | `/api/goals/{goal_id}` | 是 | 取单个目标（带归属校验，见 `app/routes/goals.py::_get_owned_goal`） |
| PUT    | `/api/goals/{goal_id}` | 是 | 更新目标（`exclude_unset` 部分更新） |
| DELETE | `/api/goals/{goal_id}` | 是 | 删除目标（204 无体） |
| POST   | `/api/goals/{goal_id}/checkin` | 是 | 日检视打卡：更新 `today_task.status`、累计 `streak_days`、写 `Checkin` |

### 2.4 聚合与辅助

| Method | Path | 鉴权 | 职责 |
|---|---|---|---|
| GET  | `/api/alerts` | 是 | 当前用户预警列表（`app/routes/alerts.py::list_alerts`） |
| GET  | `/api/badges` | 是 | 聚合全部目标的 `badges` 字段去重（`app/routes/badges.py::list_badges`） |
| GET  | `/api/board` | 是 | 看板聚合：返回 `{goals, park_items, alerts, all_badges, reminder_options}`（对齐前端 `GoalRepository`） |
| GET  | `/api/park` | 是 | 候航区项列表 |
| POST | `/api/park` | 是 | 新增候航区项 |
| DELETE | `/api/park/{item_id}` | 是 | 删除候航区项 |
| GET  | `/api/reminder-options` | 是 | 读取用户 `reminder_options` |
| PUT  | `/api/reminder-options` | 是 | 更新用户 `reminder_options` |

> ⚠️ `reminder` 路由仅管理「提醒选项」数据，**不含任何向设备下发推送的能力**（华为 Push Kit 未接入）。

### 2.5 开发辅助 `/api/dev`（仅非 production 挂载，`app/routes/dev.py`）

| Method | Path | 鉴权 | 职责 |
|---|---|---|---|
| POST | `/api/dev/seed` | 是 | 为当前用户写入幂等 demo 数据 |
| GET  | `/api/dev/llm-status` | 是 | 诊断当前 provider（name/model/available） |

## 3. 数据模型（关键 DTO）

DTO 定义在 `app/schemas/goal.py`，统一继承 `app/schemas/__init__.py::BaseSchema`（camelCase 别名 + `id` 转 str）。

- `GoalCreate` / `GoalUpdate` / `GoalSchema`：`title`、`type`(long/short)、`progress`、`health`、`milestones`、`todayTask`、`dueDays` 等
- `MilestoneSchema` / `MilestoneCreate`：`title`、`status`(done/active/paused/todo)、`orderIndex`
- `ParkItemSchema` / `ParkItemCreate`：`text`、`conflict`
- `AlertItemSchema`：`title`、`detail`、`level`(green/yellow/red)
- `GoalBoardSchema`：`goals` / `parkItems` / `alerts` / `allBadges` / `reminderOptions`
- `CheckinRequest`：`status`(none/done/partial/skipped)、`note?`
- `ReminderOptionsUpdate`：提醒选项

能力聚合响应 `CapabilityResult`（`app/capabilities.py`）：`drafts`(`GoalCreate[]`) / `intents` / `reviews` / `progressSuggestions` / `weeklyReports`。

## 4. 错误约定

- 业务错误抛出 `ApiError` 风格异常，FastAPI 默认返回 JSON `{ "detail": "..." }`（或 `{ "message": "..." }`）。
- 状态码语义：
  - **400** 参数/一致性校验失败（如华为 `unionId` 与后端不一致）
  - **401** 未携带/无效/已吊销 token
  - **403** 越权访问他人资源（归属校验失败）
  - **404** 资源不存在
  - **409** 唯一约束冲突（账号并发建号时已内部重试，正常不暴露）
  - **503** 依赖不可用（LLM 缺 key、华为未配置、短信未配生产环境）
- 前端统一以 HTTP 状态码判断，`204` 视为成功无体（前端 `del` 封装见对应网络层）。

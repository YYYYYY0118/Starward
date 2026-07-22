# Starward 后端 — 架构（ARCHITECTURE）

> 面向人类与 AI 代理的架构说明。引用格式 `path::symbol` 指向真实代码符号。未特别说明时路径相对 `backend/`。

## 1. 分层结构

代码采用「**按层分层 + 能力集中**」折中结构（非按业务域分包）：

```
app/
├── main.py             # FastAPI 入口：app 实例、lifespan、CORS、/health、/db-check
├── capabilities.py     # 【核心】能力注册表 + CapabilityOrchestrator（集中声明所有 AI 能力）
├── models.py           # 【核心】全部 ORM 模型（单文件集中）
├── api/
│   ├── __init__.py     # 聚合所有路由 → api_router
│   └── deps.py         # 依赖注入：get_current_user（JWT 校验 + 吊销检查）、get_db
├── core/               # 基础设施层
│   ├── config.py       # Settings（pydantic-settings）+ 生产 fail-fast 门禁
│   ├── db.py           # Base、engine、SessionLocal、get_db、init_db
│   ├── security.py     # JWT 签发/校验
│   ├── huawei.py       # 华为 OAuth2 授权码换 union_id
│   ├── sms.py          # 短信验证码（dev mock）
│   └── seed.py         # 开发种子数据
├── routes/             # 各路由模块（每个文件一个 APIRouter，带 prefix）
│   ├── auth.py  chat.py  goals.py  alerts.py  badges.py
│   └── board.py  park.py  reminder.py  dev.py
├── schemas/            # Pydantic DTO 层
│   ├── __init__.py     # BaseSchema（camelCase 别名 + id 转 str）
│   └── goal.py         # 目标相关 DTO
└── services/
    └── llm/            # LLM Provider 抽象与实现
        ├── __init__.py # get_provider() 工厂
        ├── base.py     # LLMProvider(ABC)
        ├── volcengine.py # VolcengineProvider（当前唯一实现）
        ├── tools.py    # 【未启用】规划草稿工具 schema
        └── tracing.py  # LLM 调用 tracer（骨架就绪未埋点）
```

> ⚠️ **双份工具定义**：真正生效的工具 schema 是 `app/capabilities.py` 内联定义的 `create_goal / delete_goal / daily_review / quantify_progress / weekly_review`；`app/services/llm/tools.py` 中的 `DECOMPOSE_GOAL / ALIGN_CHECK / INVITE_WITNESS` 等 **从未被 import**，仅为规划草稿。文档/代码阅读请以 `capabilities.py` 为准。

## 2. 请求生命周期

```
HTTP 请求
  │
  ▼
CORSMiddleware（app/main.py）            # 生产收紧 methods/headers
  │
  ▼
路由 handler（app/routes/*）            # 例如 app/routes/chat.py::run_capabilities
  │
  ├─ 受保护路由 → app/api/deps.py::get_current_user
  │     ├─ 解析 Authorization: Bearer
  │     ├─ app/core/security.py::decode_token（HS256）
  │     └─ 查 RevokedToken 表做主动吊销 → 失败 401
  │
  ├─ 数据库 → app/core/db.py::get_db（async generator）
  │
  └─ 业务
        ├─ 常规 CRUD → SQLAlchemy 模型（app/models.py）
        └─ AI 能力 → app/capabilities.py::CapabilityOrchestrator.run / run_compute
                       └─ app/services/llm/__init__.py::get_provider()
                              └─ VolcengineProvider（缺 key 时 available=False，路由兜底不崩）
```

应用启动：`app/main.py::lifespan` 在启动时调用 `app/core/db.py::init_db()`（即 `Base.metadata.create_all`），建表失败直接暴露以便提前发现。

## 3. 数据模型（ORM）

ORM 为 SQLAlchemy 2.0 异步，映射基类 `Base` 在 `app/core/db.py`；全部模型集中在 `app/models.py`。引擎按 `DATABASE_URL` 后缀自动选驱动（`aiosqlite` / `asyncpg`）。

### 已实现并落库的表

| 模型（`app/models.py`） | 表名 | 核心字段 | 关系 |
|---|---|---|---|
| `User` | `users` | id, device_id(unique), union_id(unique,可空), phone(unique,可空), reminder_options(JSON) | 被 Goal/ParkItem/Alert/Witness/Checkin 外键引用 |
| `RevokedToken` | `revoked_tokens` | jti(unique), exp | 独立（吊销 JWT） |
| `Goal` | `goals` | id, user_id, type(long/short), title, progress(0-100), health(green/yellow/red), today_task(JSON), milestones, streak_days, badges(JSON), archived… | `milestones` 一对多 cascade；被 Checkin 引用 |
| `Milestone` | `milestones` | id, goal_id, title, status(done/active/paused/todo), order_index | 反向 `goal` |
| `ParkItem` | `park_items` | id, user_id, text, conflict | — |
| `Alert` | `alerts` | id, user_id, title, detail, level | 防偏离引擎写入 |
| `Checkin` | `checkins` | id, user_id, goal_id, check_date, status | — |
| `WeeklyReport` | `weekly_reports` | id, user_id, week_start, completion_rate, summary, gaps, next_week_plan | 周报落库 |

### 已建表但未落地的模型（规划中）

| 模型 | 状态 |
|---|---|
| `Witness` | 仅建表，无路由/服务/写入（见证功能未落地） |
| `ChatLog` | 模型存在，全程未写入（对话历史不持久化） |
| `Goal.ai_assessment` | 字段已定义，后端从不写入（预留/占位） |

### 关键关系

- `Goal → Milestone`：一对多，`cascade delete-orphan`。
- `Goal → Checkin`：经 `goal_id` 外键，删除级联。
- `Goal.parent_goal_id`：自引用外键**预留未启用**（无对应路由逻辑）。

## 4. 能力抽象层（核心设计）

所有需要 LLM 结构化输出的能力统一在 `app/capabilities.py` 声明，由 `CapabilityOrchestrator` 调度。

### 关键符号

- `Capability`（dataclass）：单个能力定义，含 `trigger`、`precondition`、`build_system_prompt`、`parse`、`side_effect`、`compute`、`is_llm`、`tool_choice`。
- `CAPABILITIES: Dict[str, Capability]`：全局注册表；`register(cap)` / `get_capability(name)`。
- `CapabilityOrchestrator`：`run(trigger, content, history, ctx)`（筛 trigger + precondition → 合并 tool_schema → 一次 `provider.function_call` → 路由 parse → 调 side_effect → 汇总 `CapabilityResult`）；`run_compute(trigger, ctx)`（仅跑 `compute` 型规则引擎，不调 LLM）。
- `CapabilityResult`：聚合响应 `drafts / intents / reviews / progress_suggestions / weekly_reports`。

### 已注册能力与落库边界（产品核心契约）

| 能力 | trigger | 类型 | 落库 |
|---|---|---|---|
| `extract_goal` | STREAM_END | LLM | **不落库**，产出 `drafts` 交前端确认后调 `POST /api/goals` |
| `delete_goal` | STREAM_END | LLM | **不落库**，产出 `intents` 交前端确认后调 `DELETE /api/goals/{id}` |
| `daily_review` | STREAM_END | LLM | **不落库**（A1 契约），仅进 `CapabilityResult.reviews` |
| `progress_quant` | STREAM_END | LLM | **不落库**（A1 契约），进 `progress_suggestions`，需前端确认再改 `Goal.progress` |
| `weekly_review` | USER_INITIATED | LLM | **落库** `WeeklyReport`（突破 A1；仅 USER_INITIATED 主动触发） |
| `deviation_detect` | SCHEDULED | 规则引擎（不调 LLM） | **落库** `Alert`（先清旧偏离 Alert 再插新，去重） |

> **安全契约（务必遵守）**：`extract/delete/daily_review/progress_quant` 的 LLM 产出只进内存响应、不擅自改世界；改库须经前端二次确认或显式端点。仅 `weekly_review`、`deviation_detect` 被允许直接落库（用户主动 / 数据驱动、可回溯）。

防偏离规则引擎：`app/capabilities.py::_compute_deviation`（异步），按 4 条规则 × 2 目标类型判定 `lag` / `stagnant` / `starving`；`silent`（失联）类型注释声明但暂未实现（缺 `last_active` 数据源）。

## 5. 外部集成

- **LLM（火山方舟）**：`app/services/llm/volcengine.py::VolcengineProvider` 走 OpenAI 兼容 `/chat/completions`；`available = bool(VOLCENGINE_API_KEY)`，缺 key 时路由层 try/except 兜底（聊天返回占位文本、能力聚合返回空 `CapabilityResult`）。`get_provider()` 是唯一切入点，新增厂商只需加 `LLMProvider` 子类并改工厂。
- **华为账号**：`app/core/huawei.py::exchange_huawei_code` 已实现服务端授权码换 `union_id`；`HUAWEI_CLIENT_SECRET` 仅存后端。
- **华为推送（Push Kit）**：**未实现**，全仓库无任何下发逻辑。
- **短信 / 见证中转**：`app/core/sms.py` 仅 dev mock（进程内字典 + 日志打印验证码），真实短信商未实现；见证中转（witness relay）仅存 `Witness` 表与规划工具 schema，**无任何中转/邀请发送代码**。
- **LLM 可观测**：`app/services/llm/tracing.py` 定义 `Span` / `Tracer` / `JsonlTracer` / `LangfuseTracer` / `get_tracer` / `span`，**已定义但未被任何请求路径调用**（骨架就绪未埋点）。

## 6. 未落地与已知限制

| 位置 | 现象 | 状态 |
|---|---|---|
| `app/core/sms.py` | 真实短信商分支仅 `pass`，verify 仅比对内存字典 | 未实现（dev mock 占位） |
| `app/services/llm/tools.py` | `ALIGN_CHECK` / `INVITE_WITNESS` 等全未被 import | 未启用（规划草稿） |
| `app/services/llm/tracing.py` | `span()` / `get_tracer()` 无调用方 | 骨架就绪未埋点 |
| `app/models.py::Witness` / `ChatLog` | 表存在，无写入 | 未落地 |
| `app/core/huawei.py::_union_id_from_id_token` | 仅 base64 解码 payload，**未验签华为 JWKS** | 安全待补强（MVP 简化） |
| `RevokedToken` | 过期 jti 无自动清理任务 | 未实现清理 |
| `app/routes/reminder.py` | 仅管理 `reminder_options` 数据 | 无设备推送（Push Kit 未接入） |
| `docker-compose.yml` | 仅 postgres 服务，无 backend 服务 | 无法一键起后端 |
| 根目录 | 无 Dockerfile / Procfile / `__main__` / run 脚本 | 启动命令未固化（推断 `uvicorn app.main:app`） |
| 数据库迁移 | 无 Alembic，靠 `create_all` | 无版本化迁移（见 DEVELOPMENT § 数据库） |

## 7. 关键模块稳定引用（速查）

- 入口/装配：`app/main.py::app` / `app/main.py::lifespan` / `app/api/__init__.py::api_router` / `app/api/deps.py::get_current_user`
- 配置/DB/安全：`app/core/config.py::Settings` / `app/core/db.py::init_db` / `app/core/security.py::create_access_token` / `app/core/huawei.py::exchange_huawei_code` / `app/core/seed.py::seed_demo_data`
- 能力层：`app/capabilities.py::CapabilityOrchestrator` / `app/capabilities.py::CAPABILITIES` / `app/capabilities.py::_compute_deviation`
- LLM：`app/services/llm/__init__.py::get_provider` / `app/services/llm/base.py::LLMProvider` / `app/services/llm/volcengine.py::VolcengineProvider`
- 路由：`app/routes/auth.py::huawei_login` / `app/routes/chat.py::run_capabilities` / `app/routes/chat.py::generate_weekly_report` / `app/routes/goals.py::checkin_goal`

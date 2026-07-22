# Starward 后端 — 开发指南（DEVELOPMENT）

> 面向开发者的本地环境与迭代说明。引用格式 `path::symbol` 指向真实代码符号。路径相对 `backend/`。

## 1. 环境要求

- Python 3.11+（类型注解与 `async` 语法依赖）
- 包管理：纯 `pip` + `requirements.txt`（无 poetry/pdm）
- 操作系统：macOS / Linux（Windows 未验证）

## 2. 安装依赖

```bash
pip install -r requirements.txt          # 生产依赖（含 uvicorn[standard]、fastapi、sqlalchemy、pydantic-settings…）
pip install -r requirements-dev.txt      # 测试依赖（pytest>=8.0、httpx>=0.27）
```

## 3. 配置

配置集中在 `app/core/config.py::Settings`（pydantic-settings，`env_file=".env"`，大小写不敏感，`extra="ignore"`）。复制 `.env.example` 为 `.env` 后按需填写；**开发可全部留空**（LLM/华为未配置时自动降级，不影响启动）。

### 主要环境变量

| 变量 | 默认 | 用途 |
|---|---|---|
| `ENVIRONMENT` | `development` | `production` 触发门禁 + 移除 dev 路由与 `/db-check` |
| `DATABASE_URL` | `sqlite+aiosqlite:///./starward.db` | 配 `postgresql+asyncpg://...` 自动切 PG |
| `JWT_SECRET` | 32B 开发占位 | HS256 密钥；生产必须强随机覆盖（≥32B） |
| `JWT_ALGORITHM` | `HS256` | JWT 算法 |
| `ACCESS_TOKEN_EXPIRE_MINUTES` | `4320` | token 有效期（30 天） |
| `CORS_ORIGINS` | `http://localhost:8000,...` | 逗号分隔来源 |
| `HUAWEI_CLIENT_ID` / `HUAWEI_CLIENT_SECRET` | `""` | 华为 OAuth 凭证（secret 仅后端） |
| `HUAWEI_REDIRECT_URI` | `https://com.starward.app/auth/callback` | 华为回调 |
| `VOLCENGINE_API_KEY` / `VOLCENGINE_BASE_URL` / `VOLCENGINE_MODEL` | `""` | 火山方舟 key / base / 接入点 ID |
| `SMS_API_KEY` / `SMS_API_SECRET` / `SMS_SIGN_NAME` / `SMS_TEMPLATE_CODE` / `SMS_ENDPOINT` | `""` | 短信商（全空 = dev mock） |

> ⚠️ `.env` 已被 gitignore，密钥不会进仓库。`.env.example` 仅为模板，不含真实值。

## 4. 数据库

**初始化方式**：无 Alembic。应用启动时 `app/main.py::lifespan` 调用 `app/core/db.py::init_db()` → `Base.metadata.create_all` 全量建表（见 `app/core/db.py`）。

**影响与缺口**：schema 变更靠 `create_all` 全量建表，已存在表不会被 `ALTER`（SQLite 下尤需手动处理字段变更）。生产环境建议引入 Alembic 或迁移脚本（当前为 MVP 阶段方案）。

**URL 驱动选择**：`app/core/db.py` 按 `DATABASE_URL` 后缀自动选 `aiosqlite` / `asyncpg`，无额外改写逻辑。

## 5. 运行

仓库内无 Dockerfile / Procfile / `__main__`，约定启动命令：

```bash
uvicorn app.main:app --reload            # 开发（热重载）
uvicorn app.main:app --workers 4         # 生产（多 worker，详见 DEPLOYMENT）
```

启动后可用：
- `GET /health` → `{"status":"ok","version":"0.5.0"}`
- `GET /db-check`（仅非 production）→ 执行 `SELECT 1` 返回 scheme

## 6. 测试

配置见 `pytest.ini`（`testpaths=tests`，`pythonpath=.`）。依赖见 `requirements-dev.txt`。

```bash
pytest                                    # 全部用例
pytest tests/test_capabilities.py         # 单文件
python tests/eval/run_eval.py             # 评测回放（非 pytest 自动收集，需手动跑）
```

### Fixtures（`tests/conftest.py`）

- `db_engine(tmp_path)`：临时 sqlite 异步引擎
- `client(db_engine)`：override `get_db`，注入带种子用户（id=1, device_id=`test-device-001`）的同步 `TestClient`，并替换 lifespan 为 noop（避免连真实库）
- `auth_headers()`：为 id=1 用户签发合法 Bearer token

### 测试文件覆盖

| 文件 | 覆盖点 |
|---|---|
| `tests/test_schemas.py` | GoalCreate 校验 |
| `tests/test_capabilities.py` | 注册表与能力 parse 逻辑 |
| `tests/test_parse_contract.py` | 工具参数解析契约（JSON 字符串 vs dict、错函数名等） |
| `tests/test_auth_account.py` | 设备/手机号/华为登录链路、频率限制、登出吊销 |
| `tests/test_security.py` | JWT roundtrip、production fail-fast 门禁 |
| `tests/test_routes_smoke.py` | board / weekly-review 鉴权与降级 |
| `tests/eval/` | 黄金集回放（`golden_dataset.json` + `run_eval.py` 带 `FakeProvider`） |

> 静态用例约 53 个；**CI 应通过全部**，真实数字请在 `pytest` 实跑后回填。明显未覆盖：Witness、ChatLog、Push、真实短信商、华为 JWKS 验签、并发/性能、PG 适配路径。

## 7. 调试辅助（dev 路由，仅非 production 挂载）

- `POST /api/dev/seed`：为当前用户写入幂等 demo 数据（`app/core/seed.py::seed_demo_data`）
- `GET /api/dev/llm-status`：诊断当前 provider（`name` / `model` / `available`）
- 实代码占位详 `app/services/llm/tracing.py`（tracer 骨架未埋点，日志写到 `logs/traces.jsonl`）

## 8. 代码组织约定

- **分层**：基础设施 `core/`、路由 `routes/`、DTO `schemas/`、LLM 服务 `services/llm/`；业务逻辑尽量下沉到路由 handler 或 `capabilities.py`，避免 `models.py` 承载行为。
- **能力注册范式**：新增 AI 能力在 `app/capabilities.py` 定义 `Capability` 并 `register(cap)`；明确 `trigger` 与是否允许 `side_effect` 落库（遵守 §4 落库边界契约）。
- **DTO**：继承 `app/schemas/__init__.py::BaseSchema`（camelCase 别名 + `id` 转 str），避免前端字段命名漂移。
- **鉴权**：受保护路由统一依赖 `app/api/deps.py::get_current_user`，勿在 handler 内自行解析 token。
- **异步**：ORM 操作为 async，务必 `await`；DB 会话经 `get_db` 依赖获取，勿顶层 import `app.core.db` 引发循环导入（顶层需用时函数内 lazy import）。

## 9. 常见坑

- **生产门禁**：`ENVIRONMENT=production` 时 `app/core/config.py::_enforce_production_config` 会 fail-fast（JWT_SECRET 不得为默认/过短、CORS 不得仍为 localhost/`*`）。本地调试保持 `development`。
- **无 Alembic**：改字段后 SQLite 旧库不自动迁移，必要时删 `starward.db` 重建或手写迁移。
- **LLM 缺 key 不崩**：`VOLCENGINE_API_KEY` 为空时 `VolcengineProvider.available=False`，路由兜底返回占位/空结果，不会 500。
- **短信 mock**：`SMS_*` 全空时 `phone-*` 端点走 dev mock（验证码打印到日志），**生产未配短信商时 `phone-*` 返回 503 fail-fast**（禁止 mock 上生产）。
- **循环导入**：路由模块勿顶层 `import app.core.db`；DB 需用时函数内 lazy import 并手动管理 session。
- **双份工具 schema**：避免误用 `app/services/llm/tools.py`（未启用）；生效工具在 `app/capabilities.py`。

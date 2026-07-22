# Starward 后端 — 部署（DEPLOYMENT）

> 面向运维/部署。路径相对 `backend/`。生产务必通过 `app/core/config.py` 的 fail-fast 门禁。

## 1. 环境要求

- Python 3.11+
- 数据库：开发用 SQLite（默认）；生产建议 PostgreSQL（`postgresql+asyncpg://`）
- 外部依赖（可选但生产通常需要）：火山方舟 API Key、华为 `client_id`/`client_secret`
- 反向代理：Nginx / Caddy（终止 TLS，转发到 uvicorn）

## 2. 环境变量

完整清单见 [DEVELOPMENT § 配置](./DEVELOPMENT.md#3-配置) 与 `app/core/config.py::Settings`。生产**必须**覆盖以下项：

| 变量 | 生产要求 |
|---|---|
| `ENVIRONMENT` | `production`（触发门禁 + 移除 dev 路由与 `/db-check`） |
| `DATABASE_URL` | `postgresql+asyncpg://user:pass@host:5432/db` |
| `JWT_SECRET` | 强随机 ≥32 字节，**且不得为开发默认占位** |
| `CORS_ORIGINS` | 真实前端来源，**不得为 localhost / `*` / `null`** |
| `HUAWEI_CLIENT_ID` / `HUAWEI_CLIENT_SECRET` | 真实华为 AGC 凭证 |
| `VOLCENGINE_API_KEY` / `VOLCENGINE_MODEL` | 真实方舟 key 与接入点 ID |

> `.env` 已被 gitignore；生产密钥通过部署平台环境变量 / secrets 注入，**禁止写入仓库或 `.env.example`**。

## 3. 生产门禁（fail-fast）

`app/core/config.py::_enforce_production_config`（`model_validator(mode="after")`，仅 `ENVIRONMENT=production` 生效）：

1. `JWT_SECRET` 不得是开发默认占位、不得为空、长度 ≥ 32 字节
2. `CORS_ORIGINS` 不得仍是开发默认 localhost；不得含 `*` / `null` / `http://localhost*` / `http://127.0.0.1*`

不满足条件时应用启动即崩溃（fail-fast），避免带弱配置上线。

## 4. 启动

仓库内**无 Dockerfile / Procfile / `__main__`**，约定命令：

```bash
# 多 worker（生产）
uvicorn app.main:app --host 0.0.0.0 --port 8000 --workers 4

# 或 gunicorn + uvicorn worker（如需更细进程管理）
gunicorn app.main:app -k uvicorn.workers.UvicornWorker -w 4 -b 0.0.0.0:8000
```

> ⚠️ `docker-compose.yml` 仅声明 `postgres:16` 容器，**没有 backend 服务定义**，compose 不能一键起后端。如需容器化，需补 Dockerfile 与 compose backend 服务。

## 5. 数据库

- **初始化**：应用启动 `lifespan` 调 `app/core/db.py::init_db()` → `Base.metadata.create_all` 全量建表。生产首次启动会自动建表。
- **迁移缺口**：无 Alembic。后续 schema 变更需手动迁移或引入 Alembic（见 DEVELOPMENT § 数据库）。变更前务必备份。
- **PostgreSQL**：`DATABASE_URL` 配 `postgresql+asyncpg://...` 后引擎自动切换驱动，无需改代码。

## 6. 反向代理与 HTTPS

建议 Nginx/Caddy 终止 TLS 后将 `/api` 转发到 uvicorn。注意：

- SSE 流式端点 `/api/chat/stream` 需代理支持长连接（禁用 buffering，如 Nginx `proxy_buffering off; proxy_read_timeout 3600s;`）。
- CORS：`CORS_ORIGINS` 配前端真实域名；代理层也可再叠一层同源。

## 7. 健康检查与监控

- `GET /health` → `{"status":"ok","version":"0.5.0"}`（始终注册，可做存活探针）
- `GET /db-check`（仅非 production）→ `SELECT 1` 连通性校验
- 应用日志：FastAPI 默认 access log；华为/LLM 调用异常由路由 try/except 兜底，不会 500 但会在日志体现降级。

## 8. 已知部署限制

| 项 | 说明 |
|---|---|
| 无 Dockerfile | 无法容器化一键部署，需补 |
| 无 Alembic | schema 变更无版本化迁移 |
| 无自动清理 | `RevokedToken` 过期 jti 无清理任务（仅注释提及），长期运行需加定时清理 |
| 无推送 | 华为 Push Kit 未接入，`reminder_options` 仅为数据，不实际下发 |
| LLM 可观测未埋点 | `tracing.py` 已定义但请求路径未调用，无 Langfuse/Jsonl trace |
| 短信未配生产 | `SMS_*` 全空时 `phone-*` 端点 503（禁止 mock 上生产） |
| JWKS 未验签 | `id_token` 仅解码 payload 取 `union_id`，MVP 简化，安全待补强 |

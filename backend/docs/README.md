# Starward 后端 — README

> 工程代号 **GoalKeeper**。HarmonyOS 目标守护应用「Starward（北极星）」的服务端，负责账号体系、目标数据、AI 能力编排、周报生成与防偏离计算。
> 本文档是后端文档集入口；配套文档见 [ARCHITECTURE](./ARCHITECTURE.md) · [DEVELOPMENT](./DEVELOPMENT.md) · [API](./API.md) · [DEPLOYMENT](./DEPLOYMENT.md) · [CONTRIBUTING](./CONTRIBUTING.md)。

本套文档面向两类读者：**人类开发者/运维**（理解结构与流程）与 **AI 编码代理**（通过稳定的「文件路径 + 符号名」引用导航代码，不依赖行号）。文中所有 `path::symbol` 形式引用均可在仓库中直接定位。

## 技术栈

- **Python 3.11+**（全程类型注解，`async/await`）
- **FastAPI**（ASGI 框架）
- **SQLAlchemy 2.0 异步 ORM**（`sqlite+aiosqlite` / `postgresql+asyncpg` 按 `DATABASE_URL` 自动切换）
- **Pydantic v2**（DTO 校验，camelCase 别名 + `id` 转字符串）
- **火山方舟**（OpenAI 兼容）LLM Provider 抽象（`app/services/llm/`）
- **华为 Account Kit** OAuth2（服务端授权码换 `union_id`，`app/core/huawei.py`）

## 仓库位置

`backend/`（相对仓库根）。应用主包 `app/`，测试 `tests/`，配置 `app/core/config.py`，ORM 模型 `app/models.py`，能力层 `app/capabilities.py`。

## 最小快速开始

```bash
# 1. 安装依赖（开发环境额外装测试依赖）
pip install -r requirements.txt
pip install -r requirements-dev.txt

# 2. 配置：复制模板按需填写（可全部留空，LLM/华为未配置时自动降级）
cp .env.example .env

# 3. 启动（默认 http://127.0.0.1:8000）
uvicorn app.main:app --reload

# 4. 健康检查
curl http://127.0.0.1:8000/health
# => {"status":"ok","version":"0.5.0"}
```

更完整的环境、配置、测试、调试说明见 [DEVELOPMENT](./DEVELOPMENT.md)；生产启动与门禁见 [DEPLOYMENT](./DEPLOYMENT.md)。

## 当前阶段与范围

**MVP 已可用**：账号三链路（设备/华为/手机号）、目标 CRUD 与打卡、AI 能力编排（`extract_goal` / `delete_goal` / `daily_review` / `progress_quant`）、周报生成与落库、防偏离规则引擎。

**规划中 / 未落地**（详情见 [ARCHITECTURE § 未落地与已知限制](./ARCHITECTURE.md#未落地与已知限制)）：见证通知中转（witness relay）、对话历史持久化、华为 Push Kit 推送、真实短信商、华为 `id_token` JWKS 验签、Alembic 迁移、LLM 可观测埋点。

## 文档导航

| 文档 | 主要受众 | 内容 |
|---|---|---|
| [ARCHITECTURE](./ARCHITECTURE.md) | 架构师 / 维护者 | 分层、请求生命周期、数据模型、能力抽象层、外部集成、未落地项 |
| [DEVELOPMENT](./DEVELOPMENT.md) | 开发者 | 环境、配置、运行、测试、调试、代码组织约定、常见坑 |
| [API](./API.md) | 前端 / 集成方 | 端点表、鉴权、错误约定、数据模型 |
| [DEPLOYMENT](./DEPLOYMENT.md) | 运维 | 环境变量、生产门禁、启动、数据库、反向代理、监控 |
| [CONTRIBUTING](./CONTRIBUTING.md) | 贡献者 | 风格、提交约定、能力添加流程、安全须知 |

> 仓库根 `docs/` 另含产品级 ADR（`GoalKeeper-Phase0-架构设计-ADR.md`），记录早期架构决策，可与本技术文档互为补充。

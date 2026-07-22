# GoalKeeper / Starward — 项目文档总览

> 工程代号 **GoalKeeper**；显示品牌 **Starward（北极星）**——一个 AI 原生的「目标守护」应用，差异化能力是「防偏离引擎」。
> 本文件是仓库级文档入口。子模块技术文档：
> **后端** `backend/docs/`（`README` · `ARCHITECTURE` · `DEVELOPMENT` · `API` · `DEPLOYMENT` · `CONTRIBUTING`）
> **前端** `harmonyos/docs/`（`README` · `ARCHITECTURE` · `DEVELOPMENT` · `API` · `DEPLOYMENT` · `CONTRIBUTING`）

本套文档采用双受众写法：**人类**（理解结构与流程）与 **AI 编码代理**（通过「文件路径 + 符号名」稳定引用导航，不依赖行号）。文中 `path::symbol` 可在对应子仓库直接定位。

## 1. 产品定位

Starward 帮助用户把目标「拆得清、盯得住、偏得早」：AI 在对话中识别并抽取目标草稿 → 用户确认后落地 → 每日检视打卡 → 防偏离引擎定期扫描停滞/落后/饥饿信号并预警 → 周报汇总进展与下周计划。MVP 主打「打开即达」，三 Tab 一体（今日 / 星图 / 我的）。

## 2. 仓库布局

```
GoalKeeper/
├── backend/                 # 后端：Python + FastAPI
│   ├── app/                 # 应用主包（main/core/routes/schemas/services/llm + capabilities.py/models.py）
│   ├── tests/               # pytest（Local API/能力/账号测试 + eval 黄金集回放）
│   ├── docs/                # 后端技术文档（本套 6 份）
│   ├── requirements*.txt    # 依赖
│   └── pytest.ini / docker-compose.yml
├── harmonyos/               # 前端：HarmonyOS NEXT / ArkUI / ArkTS（API 13）
│   ├── entry/src/main/ets/  # 应用代码（pages/components/data/utils + models.ts/theme.ts）
│   ├── entry/src/test/      # Local 单测（Hypium）
│   ├── entry/src/ohosTest/  # Instrument UI/设备测试
│   ├── AppScope/ + build-profile.json5
│   └── docs/                # 前端技术文档（本套 6 份）
└── docs/                    # 仓库根文档
    ├── index.md             # 本文件
    ├── GoalKeeper-Phase0-架构设计-ADR.md   # 产品级架构决策（ADR）
    └── 北极星-iOS-v2.dc.html # 早期 UI 稿（参考，非实现基线）
```

> ⚠️ 需求文档虽曾写 iOS/macOS 优先，但**实现层已定 HarmonyOS 首发**，前端不回退。实现级细节与待澄清收口在 `目标守护-需求书-SRS.md`（与 MVP 需求文档互补）。

## 3. 前后端如何协作

```
HarmonyOS 前端 (harmonyos/entry)
   │  HTTP/SSE（@kit.NetworkKit + SseParser）
   ▼
FastAPI 后端 (backend/app)  ── 华为 OAuth2 / 火山方舟 LLM
   │  SQLAlchemy 2.0 async
   ▼
SQLite（开发）/ PostgreSQL（生产）
```

- **启动门控**：前端 `pages/Index.ets::loadData` → `GoalRepository.bootstrap` → 拉 `/api/board` 全量数据 → 就绪。
- **账号**：前端三种登录（设备/华为/手机号）→ 后端签发 JWT（`app/core/security.py::create_access_token`）；前端 `tokenStore` 持久化，请求头自动带 `Bearer`。
- **AI 能力**：对话流（SSE）末触发 `/api/chat/capabilities`，后端 `CapabilityOrchestrator` 跑 extract/delete/daily_review/progress_quant（**不落库**，交前端确认）；周报 `/api/chat/weekly-review`（落库）、防偏离 `/api/chat/deviations`（落库 Alert）。
- **数据契约**：DTO camelCase 对齐；前端 `models.ts` 与后端 `app/schemas/goal.py` 经 `GoalBoardDTO`/`DeviationDTO` 收窄字面量。

## 4. 文档导航

### 后端 `backend/docs/`
| 文档 | 受众 | 内容 |
|---|---|---|
| [README](./backend/docs/README.md) | 所有人 | 技术栈、快速开始、范围、导航 |
| [ARCHITECTURE](./backend/docs/ARCHITECTURE.md) | 架构/维护 | 分层、请求生命周期、数据模型、能力抽象、外部集成、未落地项 |
| [DEVELOPMENT](./backend/docs/DEVELOPMENT.md) | 开发者 | 环境、配置、运行、测试、调试、约定、坑 |
| [API](./backend/docs/API.md) | 前端/集成 | 端点表、鉴权、错误约定、DTO |
| [DEPLOYMENT](./backend/docs/DEPLOYMENT.md) | 运维 | 环境变量、门禁、启动、数据库、反向代理 |
| [CONTRIBUTING](./backend/docs/CONTRIBUTING.md) | 贡献者 | 风格、提交约定、能力添加流程、安全 |

### 前端 `harmonyos/docs/`
| 文档 | 受众 | 内容 |
|---|---|---|
| [README](./harmonyos/docs/README.md) | 所有人 | 技术栈、快速开始（DevEco）、范围、导航 |
| [ARCHITECTURE](./harmonyos/docs/ARCHITECTURE.md) | 架构/维护 | 目录、入口、数据层、网络、登录、组件、状态、配置、测试、坑 |
| [DEVELOPMENT](./harmonyos/docs/DEVELOPMENT.md) | 开发者 | 环境、运行、调试、测试编写、约定、坑 |
| [API](./harmonyos/docs/API.md) | 后端/集成 | 前端调用的端点、鉴权、SSE、错误约定 |
| [DEPLOYMENT](./harmonyos/docs/DEPLOYMENT.md) | 发布/运维 | 签名、打包、AGC、后端地址、发布清单 |
| [CONTRIBUTING](./harmonyos/docs/CONTRIBUTING.md) | 贡献者 | 风格、提交约定、组件/能力流程、安全 |


## 5. 快速上手入口

- **后端本地跑起来**：见 [backend/docs/DEVELOPMENT.md § 最小快速开始](./backend/docs/README.md#最小快速开始)（`uvicorn app.main:app --reload`）。
- **前端本地跑起来**：需 DevEco Studio + API 13 模拟器/真机，见 [harmonyos/docs/DEVELOPMENT.md § 打开与运行](./harmonyos/docs/DEVELOPMENT.md#2-打开与运行)。
- **想理解整体架构**：先读本文件 §3，再读两侧 `ARCHITECTURE.md`。
- **想加一个 AI 能力**：后端见 [backend/docs/CONTRIBUTING.md § 新增 AI 能力流程](./backend/docs/CONTRIBUTING.md#4-新增-ai-能力流程)，前端见 [harmonyos/docs/CONTRIBUTING.md](./harmonyos/docs/CONTRIBUTING.md)。

## 6. 跨模块一致性约定

- **提交前缀**：`feat:` / `fix:` / `refactor:` / `chore:` / `docs:` / `test:`（前后端统一）。
- **不自动提交**：AI/协助工具改动后不自动 commit，须负责人 review 后手动提交。
- **密钥/签名不入仓库**：后端 `.env`、前端签名配置与 `*.db` 已被 gitignore。
- **稳定引用**：文档引用代码用 `path::symbol`，不贴大段代码、不用行号（便于重构不失效）。

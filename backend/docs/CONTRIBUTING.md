# Starward 后端 — 贡献指南（CONTRIBUTING）

> 面向贡献者。与仓库根 `docs/GoalKeeper-Phase0-架构设计-ADR.md` 的架构决策互补。

## 1. 代码风格

- **Python**：遵循 PEP 8；全程类型注解（函数签名 + 返回值）；`async` 优先（ORM 与 HTTP 均为异步）。
- **导入顺序**：标准库 → 第三方 → 本地 `app.*`；避免循环导入（路由模块勿顶层 `import app.core.db`，需用时函数内 lazy import）。
- **命名**：模块/函数 snake_case，类 PascalCase，常量 UPPER_SNAKE；DTO 与模型分离（`app/schemas/` vs `app/models.py`）。
- **DTO 约定**：所有对外 DTO 继承 `app/schemas/__init__.py::BaseSchema`（camelCase 别名 + `id` 转 str），保持前端字段命名一致。

## 2. 提交约定

本项目采用**语义化提交前缀**（与前端一致）：

```
feat:   新功能
fix:    缺陷修复
refactor: 重构（无行为变化）
chore:  构建/依赖/杂项
docs:   文档
test:   测试
```

> ⚠️ **不自动提交**：本仓库约定 AI/协助工具改动代码后**不自动 commit**，须由负责人 review 后手动提交。普通贡献者也请在 PR 前本地自测通过。

## 3. 测试要求

- 新增/修改端点必须补充 `tests/` 下对应测试（参考 `tests/test_routes_smoke.py` / `tests/test_auth_account.py`）。
- 能力（capability）逻辑改动须补 `tests/test_capabilities.py` 或 `tests/test_parse_contract.py`。
- 提交前确保 `pytest` 全绿；评测回放 `python tests/eval/run_eval.py` 可选但鼓励。
- 测试用 `tests/conftest.py` 的 fixtures（`client` / `auth_headers` / `db_engine`），勿直连真实库。

## 4. 新增 AI 能力流程

1. 在 `app/capabilities.py` 定义 `Capability`（dataclass）并 `register(cap)`。
2. 明确 `trigger`：`STREAM_END`（对话流末）、`USER_INITIATED`（显式端点）、`SCHEDULED`（定时/规则）。
3. **落库边界（强制契约）**：除非是 `USER_INITIATED` 或 `SCHEDULED` 且产品明确允许，否则能力 `side_effect` **不得直接改库**；LLM 产出只进 `CapabilityResult`，交前端二次确认（参考 `extract_goal` / `delete_goal` / `progress_quant` 模式）。
4. 若需落库（如 `weekly_review` / `deviation_detect`），确保幂等（同 `week_start` upsert / 先清旧 Alert 再插新）。
5. 工具 schema 在 `app/capabilities.py` **内联**定义；**不要**把新工具加进 `app/services/llm/tools.py`（该文件未启用，仅为草稿）。

## 5. 安全须知

- **密钥不入仓库**：`.env`、`*.db` 已被 gitignore；`JWT_SECRET` / `HUAWEI_CLIENT_SECRET` / `VOLCENGINE_API_KEY` 等仅经部署平台注入。
- **不信任前端传入身份**：华为登录以 `app/core/huawei.py::exchange_huawei_code` 服务端换得的 `union_id` 为准，前端 `unionId` 仅作一致性校验。
- **令牌吊销**：登出须将 jti 写入 `RevokedToken`（`app/routes/auth.py::logout`）。
- **生产门禁**：提交前确认 `ENVIRONMENT=production` 下 `app/core/config.py` 门禁能通过（强 `JWT_SECRET`、真实 `CORS_ORIGINS`）。

## 6. 评审清单（PR 自查）

- [ ] 类型注解完整，`ruff`/`mypy` 无新增错误
- [ ] 新增端点有测试，且 `pytest` 通过
- [ ] 能力落库遵守 §4 契约（无未授权写库）
- [ ] 无密钥/敏感信息进入代码或 `.env.example`
- [ ] DTO 继承 `BaseSchema`，字段命名与前端对齐
- [ ] 文档更新（API.md 端点表 / ARCHITECTURE 模型图如有变化）

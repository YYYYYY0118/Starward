# GoalKeeper Phase0 架构设计 ADR

- **状态**：草案（2026-07-17，与用户逐点深挖拍板，未提交，待核查）
- **作者**：Molly（AI 成长伙伴）+ 用户
- **关联文档**：`目标守护-需求书-SRS.md`（F12 专章 + Q45–Q47 共识）、`.workbuddy/memory/2026-07-17.md`（逐点取舍记录）
- **范围**：整个项目 Phase0 架构决策集——F12 演进 8 点 + 前端架构 3 点 + P0 契约与双真源 3 子点 + P1 后端工程债 3 子点 + 质量底座 P0（4 子点，P0-b 已结案验证）+ 数据 schema 镜像 1 点 + 需求一致性 1 点 + 功能链架构 2 点（**共 25 个条目 = 23 个待办 A 取向决策 + 地址硬编码随部署服务器自然消解 + P0-b 已结案**，均 A / 过渡取向），含决策、不变式、演进路线、与 SRS 边界。

---

## 1. 背景 Context

**现状束缚**
- 前端硬编码串行调用抽取端点（`extract_goal` / `extract-delete`），本质是"对话结束 → for 循环触发抽取"的反模式。
- 后端是被动 Capability registry：仅 `extract_goal` / `delete_goal` 两能力，模型被动抽取；`_build_messages` 无状态，没有记忆、预算、压缩。
- 断点 A：删除意图让模型返 `goal_title` 文本，前端 `includes` 模糊匹配，同义/简写/倒装必挂。

**终态目标（已共识，见 SRS Q47）**
- GoalKeeper 终态是**常驻目标守护 Agent**：需多轮自主决策 / 记忆 / 反思 / 跨 Agent 协作。
- 认准「LangGraph 作图编排主干 + 专职 sub-agent 节点（Guardian Supervisor / Memory Manager / Reflector / Motivator）」，不采 AutoGen/CrewAI 自由辩论。

**Phase0 要解决的核心矛盾**
- 既要**不推倒**现有轻量 registry，落地"声明式 Orchestrator + 单次并行多工具"；
- 又要为 **Phase2 套 LangGraph 预留零改接口**（cap 零改映射成节点）；
- 同时把**安全**（Agent 持工具权后越权高风险，F12 的 B4/D1/D2 标 P0）和**演进性**（记忆 / 失败隔离 / 路由回归）**前置**，而非事后补。

---

## 2. 决策 Decision（共 25 个条目：23 个待办 A 取向决策 + 地址硬编码随部署服务器自然消解 + P0-b 已结案，均 A / 过渡取向）

> 分十节：2.1–2.3 是 F12 Agent 内核演进 8 点（Phase0 主干，2.1 演进命门 / 2.2 安全前置 P0 / 2.3 可演进性）；2.4 是前端架构清理 3 点；2.5 是 P0 契约与双真源 3 子点（含地址硬编码随部署服务器自然消解）；2.6 是 P1 后端工程债 3 子点；2.7 是质量底座 P0（4 子点，P0-b 已结案验证）；2.8 是数据 schema 镜像 1 点；2.9 是需求一致性 1 点；2.10 是功能链架构 2 点。十者衔接自洽（见 §3 I1–I18：I1–I5 为 F12、I6–I8 为前端+P0 契约、I9–I11 为 P1、I12–I14 为质量、I15 为代码组织改进、I16 为文档基线收敛、I17–I18 为功能链架构）。

### 2.1 演进命门

**① State 归属边界 —— A 过渡**
- MVP 前端持真相（保持 `GoalRepository` 现状）+ 后端加**适配层**把前端推来的 `goals/history` 转成 `AgentState`（接口按后端权威设计：typed、含目标树 / 会话 / 用户模型）。
- 两细节确认：快照随 `stream_end` 事件推后端；`messages` 先仍前端重传（最小改动）。
- Phase2 套 LangGraph 时**去适配层即终态**、cap 零改。
- 衔接：定义 ② 的 State 形状。

**② Capability 节点接口 —— A 推荐取向**
- `State` 用 **Pydantic**（校验 + 序列化，LangGraph 原生吃）。
- `build_messages` 共用 builder + 各 cap 只供 prompt 片段（减重复）。
- `side_effect(result, ctx)` 返回**结构化动作**、由 **Orchestrator 统一执行**（便于接 ④ 二次确认闸门）。
- 扩成后每个 cap **直接 = LangGraph node**（State 进出 = 图 state、trigger/precondition = 条件边、side_effect = 节点内写）。
- 衔接：① 的 AgentState；③ 的路由；④ 的执行层；⑥ 的记忆写。

**③ Stream / 抽取解耦 —— A 推荐取向**
- `stream_end` 事件带「当前这条 AI 回复」（不沿用 prior 排除，Orchestrator 自己决定 context 窗口）。
- Orchestrator **异步 fire-and-forget**（抽取后台静默不阻塞 UI；用户下一句发来上轮未完成可丢弃）。
- 聚合端点 `/api/chat/capabilities` **同时服务** `stream_end` 与 `USER_INITIATED`（用户主动说"总结一下"）。
- 前端只发事件、零调度。
- 衔接：根治断点 A（实体链接见 SRS Q46）；依赖 ② 的并行 fan-out。

### 2.2 安全前置 P0

**④ 副作用闸门 —— A 推荐取向**
- `side_effect` 返回结构化动作 + Orchestrator **统一执行**。
- 破坏性 `require_confirmation=True` → 返前端"待确认"弹卡 + 每动作含 `user_id` 校验归属。
- 衔接：② 的 `side_effect`；③ 的 fire-and-forget 执行层；⑤ 同落执行层。

**⑤ 提示注入防护 —— A 推荐取向**
- **输入净化**：用户内容分隔符包裹 + "不得覆盖指令"。
- **权限白名单**：仅允建 / 删 / 改目标、写记忆；禁 shell / 任意代码 / 跨用户。
- 两者统一落在 **Orchestrator 执行层**（写在 Capability 接口，非事后补）。
- 衔接：④ 同层；② 的 `side_effect` 受白名单约束。

### 2.3 可演进性

**⑥ 记忆早期形态 —— A 推荐取向**
- 现在无记忆系统，Reflector/Motivator"学用户思维抓激励"会空转。
- Phase0 **就加极简 `user_memories` 表**（结构化 JSON：偏好 / 激励点 / 拖延模式），**不等 Phase1**；RAG / 向量留 Q37 Phase1 定。
- 写入仅两来源：① 用户显式提及（"我总是拖延晨跑"）→ 抽字段存；② 抽取结果（`extract_goal` 顺带记目标域）。
- 注入**注册式**：cap 声明 `need_user_model=True` → Orchestrator 触发时把该用户 memory 注入其 `build_messages`。
- 衔接：① AgentState 含 user_model 段；② side_effect 可写记忆（走 ④ 闸门）；③ 触发时读注入。

**⑦ 失败隔离 / 恢复 —— A 推荐取向**
- 每 cap **独立 try/catch**：单点失败不影响其他。
- 失败记 trace（`span.status=error`，不丢上下文）+ **静默降级**（该 cap 的 `side_effect` 不应用），整体响应照常返回。
- 是 **LangGraph 节点级 checkpoint 的轻量版**（Phase2 套引擎时直接映射成节点 error handler + checkpointer，cap 零改）。
- 衔接：③ 单次并行多工具；② 每 cap 自带 side_effect；④ 执行层统一 try。

**⑧ 路由契约测试 —— A 推荐取向**
- 加 **mock-provider 路由契约测试**：在 FC 调用**之前**、用确定性输入断言**双向**——
  - ✓ 期望触发的 cap 确实被选中；
  - ✓ 期望弃权的 cap 确实没触发；
  - ✓ 安全不变量（破坏性 cap 仅在 `user_id` 匹配时进确认闸门，见 ④）。
- 零 Key、CI 秒级，与已建 **P1 golden eval 互补**（P1 管"模型返后 parse 质量"，本层管"FC 之前路由不退化"）。
- 衔接：② 的 `trigger + precondition` 即被测契约；③ 的 fan-out 依赖正确路由。

### 2.4 前端架构清理（3 点，均 A）

**⑨ 应用级快照 Store —— A**（已落地 2026-07-17）
- 仓库内设 `RepoSnapshot(@Observed)` 持源 `goals` + 派生（long/short/today），派生只算一次（收口 BoardPage/StarMap 重复）。
- `GoalRepository` 初始化写 `AppStorage.setOrCreate('repoSnapshot', ...)`，`notify()` 时重赋值触发观测。
- 消费者（ChatPage/BoardPage/StarMap）删 `@State` 镜像 / `subscribe` / `checkInTick` hack，改 `@StorageLink('repoSnapshot')`。
- 关键坑：RepoSnapshot 用 @Observed 承载嵌套字段（类内嵌套对象深度观测才需 @ObjectLink）；**消费者**用 @StorageLink('repoSnapshot') 绑 AppStorage（AppStorage 须重赋值触发）；StarMap 等 Canvas 类仍留单点 `onVisibleAreaChange` 兜底；初始化顺序保首帧非 undefined。
- 衔接：⑩ CanvasChart 数据源 from RepoSnapshot。
- **状态：已落地（2026-07-17）**：`GoalRepository.ets` 加 `@Observed RepoSnapshot`（goals + longCount/shortCount/totalStardust/alertCount + parkItems/alerts/allBadges/reminderOptions + todayStatusVersion）+ `EMPTY_REPO_SNAPSHOT` + `buildSnapshot/publishSnapshot`；Mock/Http 的 `init`（首帧快照）与 `notify`（重赋值触发）调 `publishSnapshot`，`setTodayStatus` 递增 `_todayVersion`；interface 加 `getTodayVersion()`。BoardPage/StarMap/ChatPage 删 `@State` 镜像 / `subscribe` / `checkInTick` / `refreshCounts`，改 `@StorageLink('repoSnapshot')`；StarMap 用 `@Watch('onSnapshotChange')` 触发 Canvas 重绘 + 保留 `onVisibleAreaChange` 兜底；ChatPage `.then` 回调（createGoal/deleteGoal）改读 `goalRepository.getGoals()` 规避 `@StorageLink` 异步 flush 时序。沙箱无 SDK，仅静态校验。

**⑩ CanvasChart 基类 —— A**
- 抽 `CanvasChart` 基类统一 `onReady`/`onAreaChange`/`subscribe`/`onVisibleAreaChange` 四重触发 → `draw(data)`；子类（StarMapChart）只写 `draw(ctx, data)` 纯绘制。
- 数据源 from `RepoSnapshot(@StorageLink)`，未来 ProgressRing/WitnessCard/HealthRadar 只写 `draw()` 复用基类。
- 衔接：⑨ 提供数据源。

**⑪ 平台能力封装 —— A**
- 抽 `GlassCard`（封装渐变+border+主题适配+Previewer 不渲染注释）/ `KeyboardAware`（封装避让监听+px2vp+animateTo，消费者包一层）/ `SystemBar helper`（统一 applySystemBar+avoidArea 读取）。
- 三处散装收口成组件，加新页面零复制。
- **状态：已落地（2026-07-17）**：`AppCard` 即 GlassCard（补 Previewer 不渲染注释）；`utils/systemBar.ets` 抽 `applySystemBarProperties` + `getStatusBarHeight`/`getNavSafeHeight`（Index/EntryAbility 接 `applySystemBarProperties`，ChatPage/BoardPage/SettingsPage 接 `getStatusBarHeight`）；`components/KeyboardAware.ets` 封装键盘避让（`setKeyboardAvoidMode(NONE)` + 监听 `keyboardHeightChange` + `px2vp` + `animateTo` + `off` 卸载），ChatPage 输入区包一层、`statusBarH` 经 `@Link` 回传。沙箱无 SDK，仅静态校验。


### 2.5 P0 契约与双真源（3 子点，均 A）

**⑬ 双真源取向 —— A 离线优先+LWW**
- `goals` 后端权威 + 本地缓存乐观更新（断网本地先写，联网推后端）。
- 打卡/设置前端 `preferences` 真源（后端无副本），云同步 Q29 解锁后上云备份。
- 统一 **LWW by `updated_at` 时间戳**，多端拉取 merge，不引 CRDT。
- 衔接：F12 ① 适配层转 AgentState 时带时间戳。

**地址硬编码 —— 随部署服务器自然消解（撤销 envConfig 整点）**
- 真机调试期 http.ts `API_BASE_URL` 写死 IP 漂移问题；即将部署服务器（固定域名），客户端无需再做 envConfig/设置页，硬编码改为固定服务器地址即可，故 envConfig+AppBootstrap 整点撤销、不在架构待办。

**⑭ 响应契约统一 envelope —— A**
- 前后端统一 `{code,data,message}`；`DELETE` 改返回 `200+{id}` 体（根治 204 无 body 前端特判）。
- 错误统一 `ApiError` envelope；前端 `request()` 集中解析 envelope + 统一抛错。
- 衔接：F12 ④⑤ 执行层错误也走统一 envelope。

### 2.6 P1 后端工程债（3 子点，均 A）

**⑮ 缺 composition root —— A 显式组合根**
- 现状：`db.py` 模块级 `create_async_engine` 单例；`chat.py:221-228` 惰性导入 `get_db`+手动 `__anext__()`/`aclose()` 补循环导入洞；`main.py` 直连 `include_router`，无依赖装配边界；`verify_extract_chain.py:22` 注释印证 `api.__init__` 聚合时的循环导入。
- 建 `app/core/container.py` 集中 wiring（engine→SessionLocal→provider→router 按确定顺序聚合），消除惰性补丁、根因消循环导入、pytest 不必绕初始化顺序。
- 衔接：P1-② LLMClient 与 P1-③ AccountService 皆由组合根创建并注入；F12 ①④⑧ 的地基。

**⑯ LLM 调用层横切缺失 —— A LLMClient 横切层**
- 现状：`services/llm/base.py` 已有 `LLMProvider(ABC)`+`ProviderUnavailableError` 抽象（好底子），但 `volcengine.py` 直连 `httpx.AsyncClient(timeout=_TIMEOUT)`、无重试/降级、tracing.span 仅 chat 手动埋、无预算/限流/成本骨架（F12 Q39/Q43 留实施）。
- 在 provider 之上包 `LLMClient`：retry（指数退避接 ProviderUnavailableError）+ 可配 per-call 超时 + 降级链（主失败→fallback/安全兜底回复，衔接 F12 ④⑤）+ 预算/限流/成本中间件（token 计数+用户级配额，给 Q39/Q43 留骨架）+ 统一 span 包裹（根治 trace 末端差一位）。
- 衔接：由 ⑮ 组合根创建注入；用户级配额依赖 ⑰ 的 user_id。

**⑰ 账号体系未成体系 —— A 账号骨架**
- 现状：`auth.py` 仅 `device_login`（device_id→JWT）+ `/me`；`User` 仅 device_id 标识；无真实账号（手机号/微信 OAuth）、无刷新令牌、记忆隔离 A5 未串、无多端会话。
- 现在做骨架不 over-engineering：AccountService 入口（device_login 留+OAuth 适配位不接）、双令牌（access 短+refresh 长 rotation+`/auth/refresh`）、用户聚合根（`User` 扩可选字段+与 `user_memories` A5 经 user_id 关联）、`sessions` 多端表+登出/吊销；OAuth 具体接驳等 F11 真实需求再填。
- 衔接：⑮ 组合根注入；⑯ 用户级配额依赖此处 user_id；F12 ⑥ 记忆经聚合根串 A5；F11 云同步 Q29 解锁时用户聚合根是双真源 LWW 归属锚点。

### 2.7 质量底座 P0（3 子点拍板 + P0-b 结案）

> **重要纠正**：此前"测试近真空 + CI 不可行"是误判。本轮先真跑 `pytest` 验证——后端 33 passed 全绿、前端 3 用例已放对 `src/test/`、tracing 已就绪，测试不仅存在且质量不差。
> **现状盘点**：后端 `backend/tests/` 已有 6 文件（`test_capabilities`/`test_parse_contract`(13 用例)/`test_routes_smoke`/`test_schemas`/`test_security` + `eval/test_eval`）+ `pytest.ini`（`testpaths=tests`）；前端 `entry/src/test/` 已有 3 文件（`GoalLogic`/`GoalRepository`/`List.test.ets`）且放对 `src/test/`（host/unitTest 模式）；`services/llm/tracing.py` 已有 `span()`+ContextVar+Jsonl/Langfuse 双后端零切换+`redact()` 脱敏。
> **真 P0 缺口**：① 零 CI / ③ 前端 CI 挂载 / ④ 缺请求级 trace，② 后端可运行性已结案（无需动作）。

**P0-a 零 CI —— A 双 job**
- 现状：`.github/workflows/` 完全为空，已存在的 33 后端 + 3 前端测试从不自动跑，无 PR 门禁。
- 加 `.github/workflows/ci.yml`，PR 触发双 job：job1 backend=`ubuntu-latest`+`pip -r requirements-dev`+`pytest -q`（**今天就能跑那 33 测试**，零新设施，必过门禁）；job2 frontend=`runs-on:[self-hosted,harmony]`+`hvigor test`（host 模式），`continue-on-error` 非阻断待自托管 runner 就绪。
- 衔接：job2 即 P0-c 的落地形态。

**P0-b 后端可运行性 —— 已结案（无需动作）**
- 后台真跑 `pytest`：**33 passed, 0 failed**（managed venv 装 `requirements-dev` 后 `python -m pytest -q`）。测试不仅存在且全绿，缺口已不存在。

**P0-c 前端 CI 挂载 —— A 双轨**
- 现状：`src/test/` 已放对（host 模式，注释明言"可 CI"），但无 runner 执行——`hvigor test` 需命令行 SDK + 授权，标准托管 runner 不预装。
- A：与 P0-a job2 衔接——自托管 runner 作权威道（跑真实 `hvigor test`，覆盖 ArkUI，慢搭建）；**现在加 B Node 等价快车道**：把 3 纯逻辑用例（`goalLogic`/`goalRepository`/`list`）的断言 port 成纯 TS/Node，ubuntu runner 分钟级跑、绕过 SDK、立即有前端护栏。两路非互斥，B 先亮、A 后接，B 重复部分待 runner 就绪再并。
- 衔接：P0-a 的 job2 是 A 道的载体；B 快车道今天就能进 CI（无需鸿蒙 SDK）。

**P0-d 缺请求级 trace —— A 中间件 + stream**
- 现状：`main.py` 仅 CORS 中间件，无 request-id；`tracing.py:204-206` 的 `trace_id` 在首个 `span()` 内部才 `ContextVar.set(uuid4())`，故**跨 HTTP 请求不关联**（每顶层 span 各生成新 id）、且 `/api/chat/stream` 没包 `span("chat")`（现只 `extract/delete` 包了）→ 用户主路径无 trace。
- A：加 `RequestIdMiddleware`——每 HTTP 请求入口种 `trace_id`（前端可带 `X-Trace-Id` 头透传），`span()` 复用同 id 跨请求关联；`/api/chat/stream` 补 `span("chat", kind="chat")`。路由零改动（`get_tracer()` 切换契约不变），是 F12 终态可观测（Langfuse trace 串联 / 多步流水线同 id）的地基。
- 注：`redact()` 截当前轮 messages 是好设计非 bug（此前"trace 末端差一位"实为其所致，非 trace 错位）。

### 2.8 数据 schema 镜像（1 点，A）

**⑱ 契约守卫 —— A（不引 codegen，YAGNI）**
- 现状（纠正半对半错）：前端 `Goal` 接口 ↔ 后端 `GoalSchema` 的 **camelCase 命名契约已由 `BaseSchema`（`alias_generator=to_camel` + `populate_by_name` + `validate_by_name` + `from_attributes`）集中自动化**，`id` 序列化器把 `int→str` 兜底——那一层不是真问题。真薄弱点 = 3 处：(a) ORM(`Goal` 14 列) ↔ DTO(`GoalSchema` 14 字段) 双声明 + `routes/goals.py:58-68,96-100` 路由手动 `payload.X→goal.X` 第三处投影 = 加字段改 3-4 处无单一真源；(b) 零契约漂移测试（`test_schemas.py` 只测 DTO 自身校验，不断言 ORM⊇DTO / 路由映射覆盖 / 响应字段不丢）；(c) `id` 序列化器 `@field_serializer("id")` 写死仅特判 id（`schemas/__init__.py:20`），新 int→str id 类字段不会自动转、ArkTS 严格类型下静默崩。
- A：保留三层（**不引 OpenAPI/codegen**，MVP 规模不值构建工具链）；加 `test_schema_contract.py`（纯 Python 内省：断言 ORM 列⊇DTO 字段 / 路由映射覆盖 `GoalCreate` 全字段 / 响应字段不比前端 `Goal` 接口少）；泛化 `id` 序列化器为声明式集合（`STR_INT_FIELDS` 或 `StrInt` 类型）消特判陷阱；`SCHEMA_CONTRACT.md` 一处写清"加字段 = 改 `models.py` + `schemas/goal.py` + `routes/goals.py` 映射 + 必要时 `models.ts`"。零新设施、进现有 pytest + P0-a CI 门禁。

### 2.9 需求一致性（1 点，A）

**⑲ 收敛单一基线 —— A**
- 现状（纠正半对）：SRS `目标守护-需求书-SRS.md:25` 已用 ⚠️ 全局第一提醒明言"实现层已确定鸿蒙首发"，`§3`（227-241 行）已建完整 iOS/macOS→鸿蒙能力映射表（小组件/锁屏/菜单栏/EventKit/HealthKit/通知/双端同步，每条带 🔴 状态 + 关联 Q）——不是静默写错，是"已识别、有机制、未收敛"。真残留 = 4 处：(a) MVP 需求文档（`目标守护-MVP需求文档.md` 8/30/96/104/133-135/221/288 行）仍写"iOS 与 macOS 优先"从未随鸿蒙 pivot 改，是过期矛盾源；(b) 无单一平台真源（MVP 文档(iOS) / SRS §3(鸿蒙映射) / SRS:25 警告 / ADR(鸿蒙 API13) / 工作记忆 各说各的）；(c) iOS 参考件残留无标注（`ios-frame.jsx` / `support.js` / `目标守护-高保真-iOS-v2.dc.html` 是 iOS 时代稿，新人易误认设计基线）；(d) §3 映射多数仍 🔴 未决（Q15/17/21/29/30）——这是"iOS 字样现在还不能删"的根因，属需求完整度非一致性 bug。
- A：SRS 定平台真源（顶部加"当前 = 鸿蒙 API13"声明，升级 :25 的 ⚠️）；MVP 文档降 historical（顶部加基线注 + 校正 iOS 行加删除线旁注"已废弃见 SRS §3"，不重写避免新分歧）；iOS 参考件标"历史设计稿/非实现目标"或移 `docs/reference/ios-era/`；§3 映射按各自 Q 推进到 🟢 不假结。单一真源 = SRS(需求) + ADR(技术)，MVP 文档 = 历史。

---

### 2.10 功能链架构（2 点，均 A）

**⑳ AI 能力抽象统一（Capability Registry 唯一范式） —— A**
- 现状证据：`app/capabilities.py` 已实现 `Capability` 类 + `CAPABILITIES` 注册表 + `extract_goal`/`delete_goal` 两能力（已落地 `/extract-goal`/`/extract-delete` 端点）；`app/services/llm/tools.py` 另独立定义 `DECOMPOSE_GOAL`/`DAILY_REVIEW`/`WEEKLY_REVIEW`/`ALIGN_CHECK`/`INVITE_WITNESS` 五个 JSON Schema 草稿，文件头标注「P0.6 起草，P2 实现 handler」，全项目 Grep 仅 `tools.py` 自身引用、**零编排/端点消费**——纯死代码；且 `DECOMPOSE_GOAL` 与 `extract_goal` 语义重叠（同为「一句话 → 结构化目标」），字段集却分裂（`north_star`+`first_week_actions` vs `polaris`+`milestones`）。
- A 取向：以 `capabilities.Capability` Registry 为唯一 AI 能力范式。P2 落地时：① 将 `tools.py` 中仍有价值的增强（如 `DECOMPOSE_GOAL.first_week_actions`「首周行动」、`ALIGN_CHECK` 的 `deviation_type`/`root_cause`/`suggestion` 可解释结构）吸收进对应 Capability 的 `tool_schema`/`parse`；② 删除 `tools.py` 重复草稿或整体迁移到 capability 定义，消除双抽象并存。
- 理由：双抽象并存会让 P2 编排层不知调哪套，且维护者易误判「防偏离已支持」；Capability Registry 已被 extract/delete 验证可行，应统一收口。
- 影响：仅后端；前端不变（前端只调 `/extract-goal`、`/extract-delete`、`/checkin`）；当前已落地端点不受影响。
- 衔接：㉑ 编排层按本范注册 `align_check`/`daily_review`/`progress_quant`。

**㉑ 功能链编排层与判定结果落库 —— A**
- 现状证据：产品差异化核心流水线 = 目标抽取 → 防偏离 → 进度量化 → 日检视 → 周检视。真实完成度：**✅ 已落地** = `extract_goal`、`delete_goal`、`checkin`（数据侧：状态/连胜/Checkin 记录）；**❌ 未落地** = `align_check`（防偏离）、`progress_quant`（进度量化）、`DAILY_REVIEW`（日检视 AI 总结）、`WEEKLY_REVIEW`（周检视）——均仅有 `tools.py` 草稿，无端点、无编排、无落库字段。`services/llm/` 有 `base`/`volcengine`/`tracing` 但**无 orchestrator**；`Goal` 无承载 align 判定结果的列（仅 `health`/`progress`/`ai_assessment`），`Checkin` 无承载 review 文本的字段。
- A 取向：① 建 `app/services/llm/orchestrator.py` 编排层骨架，统一「每日守护流水线」（何时调抽取/防偏离/日检视、串 history、统一 tool_choice、span 追踪），替换 `routes/chat.py` 散落的孤立端点；② 补模型字段：`Goal` 增 `deviation_type`/`deviation_root`/`last_align_at`（承载 align_check 结果），`Checkin` 增 `review_text`（承载 DAILY_REVIEW 总结），否则补编排也无处存结果；③ 按 ⑳ 范式把 `align_check`/`daily_review`/`progress_quant` 注册为能力并接编排。
- 理由：产品核心卖点是 AI 流水线，但后端目前只有「能力点」无「编排层」，且判定结果无落库位；不先规划会导致 P2 实现重复造轮子、结果丢失。
- 影响：P2 阶段；新增字段需处理已有 sqlite 库迁移；前端后续可消费 `Goal.deviation_*` 做防偏离提示（P2 前端增强，非本轮）。
- 衔接：⑳ 唯一范式；② 的 orchestrator 即 F12 ①② 的具象化雏形；③ 结果落库字段复用 ⑬ LWW 时间戳策略。

---

## 3. 关键设计不变式 Invariants

| 编号 | 不变式 | 来源 |
|------|--------|------|
| I1 | `AgentState` 形状由后端权威定义，前端只推快照 | ① |
| I2 | 每个 Capability 满足节点契约：`trigger` + `precondition` + `build_messages`(片段) + `tool_schema/parse` + `side_effect`(结构化动作) | ② |
| I3 | 所有 `side_effect` 经 Orchestrator 执行层统一落库，带 `user_id` 校验与二次确认闸门；执行层同时承载注入防护 | ④⑤ |
| I4 | 并行 fan-out 中单点失败隔离，不连带丢其他 cap 成果 | ⑦ |
| I5 | 路由行为受契约测试守护，不静默退化 | ⑧ |
| I6 | 前端唯一可观测状态源 = AppStorage('repoSnapshot')，消费者经 @StorageLink 单向读，仓库独占写 | ⑨⑩ |
| I7 | 前后端响应统一 {code,data,message} envelope；DELETE 返回 200+{id}，错误统一 ApiError | ⑭ |
| I8 | 双真源统一 LWW by updated_at；goals 后端权威、打卡/设置本地真源+上云 | ⑬ |
| I9 | 依赖装配收口于组合根：engine/SessionLocal/provider/router 集中 wiring，禁模块级互引副作用 | ⑮ |
| I10 | 所有 LLM 调用经 LLMClient 横切层：retry+超时+降级+预算/成本+统一 trace | ⑯ |
| I11 | 账号体系经 AccountService 聚合根：双令牌+用户↔记忆 A5 关联+多端会话；OAuth 留适配位 | ⑰ |
| I12 | 测试必须自动执行（CI 门禁）；存在 ≠ 跑，零 CI 即无回归护栏 | P0-a |
| I13 | 前端纯逻辑测试可经 Node 等价断言进标准 runner（绕过 SDK），权威 ArkUI 覆盖由自托管 runner 承载 | P0-c |
| I14 | 请求级 trace_id 由 HTTP 入口中间件统一种入并跨请求/跨 span 关联；主路径（含 stream）必须可 trace | P0-d |
| I15 | ⑪ 平台能力封装 为代码组织改进，无新增跨模块不变式 | ⑪ |
| I16 | 平台基线单一真源 = 鸿蒙（SRS 顶部声明 + ADR 对齐）；MVP 文档降历史、iOS 参考件标历史；§3 映射按 Q 真推进不假结 | ⑲ |
| I17 | 功能链真实完成度以 ADR「功能链现状」为准；禁止在文档/PR/前端文案中宣称 `align_check`/`progress_quant`/`DAILY_REVIEW`/`WEEKLY_REVIEW` 已支持，除非对应能力已注册且存在消费端点 | ㉑ |
| I18 | 所有 AI 能力经 `capabilities.Capability` Registry 统一承载；禁止在 `tools.py` 等位置另立裸 JSON Schema 草稿作为能力真源（增强须并入 capability 定义） | ⑳ |

---

## 4. 演进路线 Roadmap

- **Phase0（当前推进）**：轻量声明式 Orchestrator + 单次并行多工具 + 适配层 + F12 8 点全落地；**并行**前端架构清理 3 点（⑨–⑪）+ P0 契约 3 子点（⑬⑭）+ **后端地基 3 子点（⑮–⑰）** + **质量底座 P0（P0-a/c/d 三拍板 + P0-b 已结案验证）** + **数据 schema 镜像（⑱ 契约守卫）** + **需求一致性（⑲ 收敛单一基线）** + **功能链架构（⑳ 能力抽象统一 + ㉑ 编排层与落库）**。cap registry 即未来节点定义；前端 AppStorage/CanvasChart/GlassCard 等即未来可演进基件；后端 container.py/LLMClient/AccountService 即未来可演进基件；`ci.yml`（job1 backend 今天即跑 33 测试、job2 frontend 自托管非阻断）+ Node 等价快车道（前端纯逻辑今天即进 CI）+ `RequestIdMiddleware`（F12 终态可观测地基）即质量底座落点；`test_schema_contract.py` + 泛化 id 序列化器即 schema 守卫落点；SRS 顶部平台基线声明 + MVP 文档降历史 + iOS 参考件标历史即需求一致性落点。
- **Phase1**：记忆 RAG / 向量（Q37 定）、效果 eval 深化（P1 已有 golden 骨架）。
- **Phase2 — 套 LangGraph**：cap **零改**映射成节点（State 进出 = 图 state、`trigger/precondition` = 条件边、`side_effect` = 节点内写、⑦ try/catch = 节点 error handler + checkpointer）；拆 Guardian Supervisor / Memory Manager / Reflector / Motivator。（Phase2 节点即 Phase0 Orchestrator 执行层的具象化，`side_effect` 语义不变——仍返回结构化动作、由节点/Orchestrator 统一执行，④⑤ 闸门继续生效）
- **Phase3 — 自主化**：Reflector / Motivator 自主回路、跨 Agent 协作。**MCP 仅当跨应用共享工具时才引**（当前单应用非必须，见 SRS Q47 共识）。

---

## 5. 与 SRS 的边界

- **SRS（需求 / why）**：F12 三件套 + Q45–Q47 共识，论证"做什么、为什么"。
- **本文（架构决策 / how + 权衡）**：8 点怎么演进、取舍、不变式、路线图。
- **互不重复**：SRS 不写实现签名；本文不重复需求论证。
- 若需把 ⑧ 进 SRS：仅补一行 F12 共识 + 一行 Q48（路由契约测试），细节留本文。

---

## 6. 待办 / 开放问题

- [ ] **Phase0 实施设计**：聚合端点路径、`AgentState` 字段清单、适配层接口签名。
- [ ] **① 适配层 ↔ Phase2 LangGraph 终态的精确映射表**（确保零改）。
- [ ] **⑥ `user_memories` schema 细化**（字段、索引、写入触发点）。
- [ ] **⑧ 契约测试用例清单**（TC1–TC3 扩展 + 安全不变量用例）。
- [ ] **前端架构清理（⑩ 待落地，⑨⑪ 已落地 2026-07-17）**：⑩ CanvasChart 基类待落地；⑨ RepoSnapshot+AppStorage 已落地（`@Observed RepoSnapshot` + `publishSnapshot` + 三消费者 `@StorageLink`，StarMap `@Watch` 重绘 + `onVisibleAreaChange` 兜底，ChatPage `.then` 读源规避异步 flush）；⑪ GlassCard+KeyboardAware+SystemBar 已落地（`AppCard` 即 GlassCard、`utils/systemBar.ets`、`components/KeyboardAware.ets`，沙箱无 SDK 仅静态校验）。
- [ ] **P0 契约落地**：后端 DELETE 改 200+{id}、统一 envelope、前端 request() 集中解析；双真源 LWW 字段（updated_at）加进 goals schema。
- [ ] **P1 后端地基落地**：⑮ container.py 集中 wiring（消除 chat.py 惰性补丁、根因消循环导入）；⑯ LLMClient 横切层（retry+降级+预算+统一 trace）；⑰ AccountService 双令牌+用户聚合根+多端会话表（OAuth 适配位预留）。
- [ ] **质量底座 P0 落地**：P0-a 加 `ci.yml`（job1 backend 今天即跑 33 测试必过门禁；job2 frontend 自托管非阻断）；P0-c 加 Node 等价快车道（3 纯逻辑用例 port 成 TS，ubuntu 分钟级进 CI）+ 自托管 runner 接 A 道；P0-d 加 `RequestIdMiddleware`（入口种 trace_id + 前端 X-Trace-Id 透传）+ `/api/chat/stream` 补 `span("chat")`。（P0-b 已结案：33 passed 无需动作）
- [ ] **数据 schema 镜像落地（⑱）**：加 `test_schema_contract.py`（ORM⊇DTO / 路由映射覆盖 / 响应字段不丢，纯 Python 内省）；泛化 `id` 序列化器为 `STR_INT_FIELDS`/`StrInt`；`SCHEMA_CONTRACT.md` 写清"加字段 = 改 3-4 处"。进现有 pytest + P0-a CI 门禁。
- [ ] **需求一致性落地（⑲）**：SRS 顶部加"当前 = 鸿蒙 API13"平台基线声明；MVP 需求文档降 historical（顶部注 + iOS 行删线旁注）；iOS 参考件标"历史设计稿"或移 `docs/reference/ios-era/`；§3 映射按 Q15/17/21/29/30 推进到 🟢。
- [ ] **功能链架构落地（⑳㉑）**：⑳ 以 Capability Registry 为唯一范式，吸收 `tools.py` 增强（首周行动/可解释纠偏）进对应 capability、清理 `tools.py` 死代码草稿；㉑ 建 `services/llm/orchestrator.py` 编排层骨架（每日守护流水线，替换 chat.py 散落端点）+ 补 `Goal.deviation_*` / `Checkin.review_text` 落库字段 + 按 ⑳ 注册 align_check/daily_review/progress_quant 并接编排。（P2 阶段；影响已有库迁移，前端防偏离提示留 P2）
- [ ] **补 SRS Q48**：把 ⑧ 路由契约测试补进 SRS（F12 共识一行 + Q48 一行），细节留本文 §2.3。

---

## 7. 决策记录（拍板时间线）

| 点 | 取向 | 拍板日 |
|----|------|---------|
| ① State 归属边界 | A 过渡 | 2026-07-17 |
| ② Capability 节点接口 | A 推荐 | 2026-07-17 |
| ③ Stream/抽取解耦 | A 推荐 | 2026-07-17 |
| ④⑤ 安全前置 P0 | A 推荐 | 2026-07-17 |
| ⑥ 记忆早期形态 | A 推荐 | 2026-07-17 |
| ⑦ 失败隔离/恢复 | A 推荐 | 2026-07-17 |
| ⑧ 路由契约测试 | A 推荐 | 2026-07-17 |
| ⑨ 应用级快照 Store | A 推荐 | 2026-07-17 |
| ⑩ CanvasChart 基类 | A 推荐 | 2026-07-17 |
| ⑪ 平台能力封装 | A 推荐 | 2026-07-17 |
| ⑬ 双真源 LWW | A 推荐 | 2026-07-17 |
| 地址硬编码（随部署服务器消解） | — | 2026-07-17 |
| ⑭ 响应契约 envelope | A 推荐 | 2026-07-17 |
| ⑮ 显式组合根 | A 推荐 | 2026-07-17 |
| ⑯ LLMClient 横切层 | A 推荐 | 2026-07-17 |
| ⑰ 账号骨架 | A 推荐 | 2026-07-17 |
| P0-a 零 CI | A 双 job | 2026-07-17 |
| P0-b 后端可运行性 | 已结案（33 passed） | 2026-07-17 |
| P0-c 前端 CI 挂载 | A 双轨 | 2026-07-17 |
| P0-d 缺请求级 trace | A 中间件+stream | 2026-07-17 |
| ⑱ 数据 schema 契约守卫 | A 推荐 | 2026-07-17 |
| ⑲ 需求一致性收敛基线 | A 推荐 | 2026-07-17 |
| ⑳ AI 能力抽象统一（Capability Registry） | A 推荐 | 2026-07-17 |
| ㉑ 功能链编排层与判定结果落库 | A 推荐 | 2026-07-17 |

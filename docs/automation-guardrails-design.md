# 自动化守门脚本设计（Guardrail / Deploy / Teach）

> 状态：**设计稿**，尚未落地代码。落地顺序见 §5。
> 目标：把我们真实踩过的生产级 bug，从「靠 review 事后抓 / 靠人工自查」升级为「脚本自动拦截」。

---

## 0. 背景

我们把踩过的坑分成两类（见下方盘点）：

- **✅ 静态可拦截**：grep / 正则 / 轻量解析就能查——client_id 误填、@kit 误 import、8 位 hex、前端调 userinfo REST、测试结构缺失、课件漏 `.wrap`。
- **❌ 须真机 / 控制台 API**：华为账号能力未开通（`1001502002`）、模拟器限制、玻璃模糊 Previewer 不渲染、Canvas 须 subscribe、`@State` 异步不触发 ForEach、键盘 px、Tabs 白边。这些只能进「人工自查清单 + 真机验证」，脚本拦不了。

本设计只覆盖前者，把 `arkts.md` 的「Development-Phase Guardrails」从人工自查升级为自动执行。

### 设计原则
1. **零额外依赖**：仅 Python 3.13 标准库（`tomllib` / `re` / `argparse` / `pathlib`），不装第三方包。
2. **纯读文件**：不修改任何业务代码，fail-fast 报告。
3. **可组合**：三个脚本独立可跑，也支持 `--all` 一次跑完。
4. **误报可控**：每条规则带 exceptions，支持 `.guardrail.toml` 覆写忽略。

---

## 1. 共享设计

### 1.1 路径解析
- 仓库根：默认 `Path(__file__).resolve().parents[1]`（脚本落在 `scripts/` 下），接受 `--root` 覆盖。
- 入口 `main()`：`argparse` 接收 `--root` 与子命令 `guardrail|deploy|teach`（或 `--all`）。

### 1.2 报告格式
每条问题一行：
```
[LEVEL] <path>:<line> | <rule-id> | <message>
```
- **LEVEL**：`ERROR`（应阻断）/ `WARN`（建议修）/ `INFO`（提示人工确认）。
- **退出码**：`0`=无 ERROR；`1`=有 ERROR（供 CI / pre-commit 阻断）；`2`=脚本自身异常。

### 1.3 忽略配置 `.guardrail.toml`（可选）
```toml
[guardrail]
ignore = ["G3:harmonyos/entry/src/main/ets/legacy_shim.ts"]  # 已知合法默认导入
```

### 1.4 轻量解析工具（零依赖）
- `parse_json5(text)`：去掉 `//` 与 `/* */` 注释、去尾逗号，再 `json.loads`——用于 `module.json5` / `module.json`（JSON5）。
- `parse_env(text)`：逐行 `KEY=VALUE`，跳过 `#` 与空行，不依赖 `python-dotenv`。

---

## 2. guardrail_check.py —— 静态守门员（ROI 最高）

### 2.1 触发点
- **pre-commit**：只扫 staged 的 `.ets` / `.ts` / `.py`（增量，快）。
- **CI**：全量扫。
- **手动**：`python scripts/guardrail_check.py --root .`

### 2.2 规则清单

| ID | 规则 | 检测方式 | 严重级 | 溯源 |
|----|------|----------|--------|------|
| **G1** | client_id 一致性 | 读 `module.json5` 的 `metadata.client_id`，比对后端 `.env` 的 `HUAWEI_CLIENT_ID`；不一致 → 报 | ERROR | `module.json5:14`、`DEPLOYMENT.md:17`（`1001502003` 曾因误填旧值 `1999500496573875456`） |
| **G2** | `@kit.ArkUI` 误 import 全局组件 | 正则 `import\s*\{([^}]*)\}\s*from\s*['"]@kit\.ArkUI['"]`，提取标识符；命中 `GLOBAL_COMPONENTS` 集合 → 报 | ERROR | `arkts.md §1`（Toggle/Text/Button/Column/Row/Stack/Scroll/List/Image/ForEach/AppStorage/Scroller 等全局，import 触发 `10505001/10311006`） |
| **G3** | `@kit.*` 默认导入 | `^\s*import\s+\w+\s+from\s*['"]@kit` → 报（除非 exceptions） | ERROR | `arkts.md`（默认导入 ⇒ `10505001` 或 `00308018` 编译器崩溃） |
| **G4** | 8 位 hex 颜色陷阱 | 正则 `#[0-9A-Fa-f]{8}\b`（限 `.ets/.ts` 字符串/属性）；过滤已知合法 hash → 报 | WARN | `arkts.md §4`（`#FCF8F200` 被解析为 `#AARRGGBB`，渲染成不透明黄） |
| **G5** | 前端误调华为 userinfo REST | 扫 `.ets` 出现 `userinfo`（华为 userinfo 端点调用）→ 报 | ERROR | `CONTRIBUTING.md:33`、`huawei.py:7`（实测 404，unionID 应由 Account Kit 响应直给） |
| **G6** | 测试结构完整性 | `ohosTest/ets/test/` 下缺 `List.test.ets`（聚合）或 `ohosTest/resources/base/media/icon.png` 缺失 → 报；`describe/it` 名含非 ASCII → 报 | ERROR / WARN | `arkts.md` Testability 段（手写聚合、icon.png 必填、ASCII 命名） |

### 2.3 实现要点
- `GLOBAL_COMPONENTS` 常量集合从 `arkts.md §1` 提取，集中维护。
- G1 解析 `.env` 用自写 `parse_env`；解析 `module.json5` 用自写 `parse_json5`。
- G4 白名单：已知 8 位 hex 非颜色场景（如构建 hash、版本串）放 exceptions，避免噪声。

---

## 3. deploy_preflight.py —— 部署前预检

### 3.1 触发点
- 打包 / 上架前手动跑：`python scripts/deploy_preflight.py --root .`，或在 `hvigor assembleApp` 前 hook。

### 3.2 检查项

| ID | 项 | 自动/手动 | 说明 | 溯源 |
|----|----|-----------|------|------|
| **D1** | client_id == AGC APP ID | 自动 | 同 G1，FAIL 阻断 | `DEPLOYMENT.md:17` |
| **D2** | `.env` 字段齐全 | 自动 | `HUAWEI_CLIENT_ID` / `HUAWEI_CLIENT_SECRET` / 火山 `ARK_API_KEY` 存在且非空；缺失 → ERROR | `.env` 约定 |
| **D3** | 华为账号能力已开通 | **手动确认** | 脚本查不到，显式提示人去 AGC 开通，否则运行时 `1001502002` | `DEPLOYMENT.md:23`、`ARCHITECTURE.md:75` |
| **D4** | SHA-256 指纹已登记 | **手动确认** | AGC 控制台配置，提示人 | `DEPLOYMENT.md` |
| **D5** | 应用图标 216×216 已上传 | **手动确认** | 漏了 → 授权弹窗图标空白 | 长期记忆「授权弹窗图标空白」 |
| **D6** | `forceAuthorization=true` 登录参数 | 自动+提示 | 代码侧已在 `Index.ets:113` 处理；列出供人工复核 | `Index.ets:113` |

### 3.3 输出
- 自动项：`PASS` / `FAIL`（FAIL → 退出码 1）。
- 手动项：打印 checklist + 文档链接（`DEPLOYMENT.md`），不阻断但醒目标注「需人工确认」。

---

## 4. teach_check.py —— 课件质量守门

### 4.1 触发点
- 新增 / 修改 teach 课件后手动跑，或 pre-commit 扫 `lessons/*.html`。

### 4.2 检查项

| ID | 项 | 严重级 | 说明 |
|----|----|--------|------|
| **T1** | 课件含 `.wrap` 居中 | ERROR | 每个 `lessons/*.html` 须有 `<div class="wrap">` 且 `</footer>` 后闭合；漏了就回归满宽问题（刚修完 0003–0009） |
| **T2** | 新课接入地图 + 进度 | WARN | 新课 id 在 `0000-curriculum.html` 有链接、在 `0004-progress-tracker.md` 有行；防漏接 |
| **T3** | HTML 基本结构 | ERROR | 单一 `<body>`、`</body>` 闭合、无未闭合标签（轻量正则，不引第三方解析器） |

### 4.3 实现要点
- 纯正则 / 字符串匹配，不引 `bs4` 等。
- T2 从 `progress-tracker.md` 提取 `| <id> |` 行，与 `lessons/` 下文件前缀集合比对，缺则 WARN。

---

## 5. 落地顺序建议

1. **guardrail_check.py** —— 最高 ROI，覆盖最多真实坑（G1–G6）。
2. **deploy_preflight.py** —— 部署安全网，拦住上架级事故。
3. **teach_check.py** —— 课件一致性，防下次又批量漏 `.wrap`。

每个独立可运行、可单独提交。建议先建 1 跑通，再 2、3。

---

## 6. 明确不在范围内

以下坑**无法静态检测**，维持 `arkts.md` 的「Development-Phase Guardrails」人工自查 + 真机验证：
- 华为账号能力未开通（`1001502002`）、模拟器不支持 Account Kit
- 玻璃模糊 Previewer 不渲染、Canvas 须 subscribe 重绘
- `@State Array` 异步回调不触发 ForEach 重渲染
- 键盘 px 须 px2vp、Tabs 白边、沉浸状态栏避让
- 前端进度口径 `computePlanProgress` 与后端 `_expected_progress` 同步漂移（需语义比对，静态脆弱）

---

## 7. 挂接方式（可选，落地时再加）

- **pre-commit**：`.git/hooks/pre-commit` 调 `guardrail_check.py --staged`（纯 stdlib，无需安装）；或加 `Makefile` target `make guard`。
- **CI**：流水线加 step 跑三个脚本，`ERROR` 则 fail 构建。
- **deploy**：`hvigor` 前置 hook 或发布脚本首步调 `deploy_preflight.py`。

# Code Review Report — GoalKeeper 前端架构

**Generated:** 2026-07-15
**Repository:** /Users/karroy/WorkBuddy/GoalKeeper/harmonyos
**Reviewer:** code-reviewer skill（rules/universal.md + languages/typescript.md + code_quality_checker.py）+ AI 架构走查
**Scope:** entry/src/main/ets 下全部 12 个源文件（2249 行）

---

## Executive Summary

**Verdict:** REQUEST CHANGES（架构需先重构再扩展）
**Deterministic score (skill 工具):** 90.8 / 100 (A) — 但此分数**有误导性**，见下方说明
**Architecture review score (AI 走查):** ~62 / 100 (C)

**Rationale:** 代码可读性不错、三个复用组件（AppCard / BottomSheet / EntryRow）抽象干净、依赖无环。但**数据层是装饰性抽象 + 可变全局单例**，与 `GoalRepository.ets` 自身注释承诺的"换后端页面零改"直接矛盾；健康色等设计令牌外溢成多份真相源；`persona` / `witnesses` / 打卡状态存在"声明了却没接上"的悬空逻辑。确定性工具给 `GoalRepository.ts` 打了 100 分（仅 21 行、无函数），恰恰掩盖了"空壳"这一最关键问题——这正是 skill 要求"确定性分析 + AI 审查"双轨的原因。

---

## Issue Summary

| Severity | Count | 关键项 |
|----------|-------|--------|
| CRITICAL | 2 | 数据抽象是空壳；打卡状态不进数据层 |
| HIGH | 5 | 健康色三套真相源；persona 死状态；死数据字段；sheetRadius 令牌被架空；God 文件 |
| MEDIUM | 7 | 主题硬编码外溢；Sheet 复制粘贴；卡片雷同；星空魔法数；themeTokens 每帧重建；分隔线两套实现 |

**逐文件确定性指标（code_quality_checker.py，.ets 当 .ts 喂入）：**

| File | Score | Grade | Smells | 备注 |
|------|-------|-------|--------|------|
| BoardPage.ets | 63 | D | 14 | 最重，God 文件 |
| models.ts | 69 | D | 14 | 类型与 mock 混放 + 魔法数 |
| ChatPage.ets | 84 | B | 9 | |
| SettingsPage.ets | 88 | B | 6 | |
| LongGoalDetailSheet.ets | 91 | A | 3 | |
| ShortGoalDetailSheet.ets | 96 | A | 2 | |
| Index.ets | 98 | A | 1 | |
| EntryAbility.ets | 100 | A | 0 | |
| EntryRow.ets / BottomSheet.ets / AppCard.ets | 100 | A | 0–1 | 组件抽象干净 |
| GoalRepository.ets | 100 | A | 0 | ⚠️ 分数高但属空壳（见 CRITICAL-1） |

---

## CRITICAL Issues（Must Fix）

### C1. 数据层是装饰性抽象 + 可变全局单例
- **位置：** `data/GoalRepository.ets:13-21`
- **问题：** `MockGoalRepository` 只是把 `models.ts` 的导出逐个别名赋值；接口里数组类型是 `Goal[]`（非 `readonly`），`goalRepository` 是 `export const` 全局可变单例。页面在 `build()` / `ForEach` / 事件里直接对 `goalRepository.goals` 调 `.filter()` / `.slice()` / `goals[0]`（如 `BoardPage.ets:336,349,165,364,379`、`ChatPage.ets:83,89,235,357`）。
- **为什么是 CRITICAL：** 注释承诺"换后端页面零改"，但页面**同步消费数组形态**——一旦换成异步/HTTP 仓库，所有页面都要改。抽象在编译依赖图上是干净的，在语义上却是紧耦合。这违背了既有设计意图，且随功能增长成本会乘性地放大。
- **建议：** 把查询/订阅做成方法（如 `getGoals()` + 事件/回调或 observable），数组加 `readonly`，避免页面直连可变单例。

### C2. 今日打卡状态不进数据层
- **位置：** `ChatPage.ets:59,100-103`
- **问题：** 用户打卡只写组件内 `@State Map`，切 Tab 即丢失、不持久、不进仓库。
- **为什么是 CRITICAL：** 这是全应用**唯一一处用户输入**，却游离在已建的数据边界之外，与"已建数据层"的架构意图割裂。任何需要"跨会话保留打卡"的功能都无从谈起。
- **建议：** 打卡状态纳入 `GoalRepository`（持久化到 AppStorage / Preferences），页面经仓库读写。

---

## HIGH Priority Issues

### H1. 健康三色三套真相源
- `healthColor()` 在 `BoardPage.ets:19-27` 与 `ChatPage.ets:7-15` **完全相同地重复定义**；`milestoneColor()`（`LongGoalDetailSheet.ets:6-17`）与之重叠。
- 字面量 `#57A64B / #E6A53C / #E0443E` 散落在 4 个文件，同时 `color.json` 里又有同名 `health_green/yellow/red` 资源，`ChatPage.ets:281` 部分处用 `$r('app.color.health_green')`。
- **建议：** 收进 `themeTokens` / `uiTokens` 或 `color.json`，统一以 `$r` 引用，删掉函数与字面量。

### H2. 死状态 `persona`
- `SettingsPage.ets:14` 声明、`L60` 接受 UI 选择（注释"只影响话术" `L137`），但真正产出 AI 话术的 `ChatPage` **从不读取 `persona`** → 人设选择无效。`starReminderTime` 同理无消费者。
- **建议：** 要么在 `ChatPage` 接上消费方，要么先别在设置页暴露。

### H3. 死数据 / 死字段
- `witnesses`（`models.ts:224`）全局无引用；
- `alerts` 仅用于算 `alertCount`（`BoardPage.ets:64`）而该计数从未显示；
- "添加"按钮（`BoardPage.ets:308-321`）无 `onClick`。
- **建议：** 接上功能或暂时移除，避免误导后续维护者以为已接。

### H4. `sheetRadius` 令牌被架空
- `uiTokens.sheetRadius = 16`（`models.ts:282`），但详情 Sheet 硬写 `borderRadius({ topLeft: 24, topRight: 24 })`（`LongGoalDetailSheet.ets:186`、`ShortGoalDetailSheet.ets:121`）。定义即失真，且值不一致（16 vs 24）。

### H5. God 文件
- `BoardPage.ets` 588 行 = 页面 + `LongGoalCard` + `ShortGoalCard` + `starMapCard` Builder + `drawStarMap` Canvas 绘制（约 136 行）+ 4 个辅助函数。
- `ChatPage.ets` 496 行 = 页面 + `checkInCard` / `progressBar` / `draftCard` / `branchesCard` 四个 Builder + 5 个辅助函数。
- **建议：** 按"页面 / 卡片组件 / 绘制 util"拆分；`drawStarMap` 独立成 `StarMap` 组件。

---

## MEDIUM Issues

1. **主题相关硬编码外溢：** 金色 `#E8D49E`（BoardPage 5 处 + ChatPage:376）、近黑 `#1C1C1E`（SettingsPage 4 处 + 另两页各 1）、三页同款 `radialGradient`（`ChatPage.ets:490` / `BoardPage.ets:418` / `SettingsPage.ets:250`）、`ChatPage.ets:41-48` 私有的 `themeDot()` 色板——均应补进 `themeTokens` / `uiTokens` 或抽 `@Builder`。
2. **详情 Sheet 复制粘贴：** 两 Sheet 的 AI 评估块、行动清单、外壳结构几乎一致，应抽 `DetailSheetShell` + 内容插槽（约消 40 行重复）。
3. **`LongGoalCard` / `ShortGoalCard` 雷同**（`BoardPage.ets:437/517`），可合并为带 `variant` 的 `GoalCard`。
4. **星空节点魔法数：** `goalRepository.goals.slice(0,2)`（`BoardPage.ets:165`）硬编码只画 2 个节点，应参数化或基于真实目标集。
5. **`@StorageLink('theme')` 9 处重复 + `themeTokens()` 每帧多次重建对象**：可考虑 `@Provide/@Consume` 或把主题对象缓进 AppStorage 一次。
6. **分隔线两套实现：** `Index.ets:18` 硬写 `rgba(...)` 绕过 `uiTokens.dividerColor*`，与 `SettingsPage` 不一致。
7. **`models.ts` 类型与 mock 混放：** 类型定义（`L1-80`）与硬编码种子数据（`L82-230`）同文件，切真实后端时两者会一起动——应分层。

---

## What's GOOD（保持）

- 复用组件 `AppCard` / `BottomSheet` / `EntryRow` 抽象清晰、职责单一（确定性评分全 100）。
- 依赖方向是干净 DAG，无循环依赖；叶子层（components / sheets / GoalRepository）只依赖 `models`，不互相越权。
- `uiTokens` / `themeTokens` 集中化的**意图正确**，只是贯彻不到位。
- 导航是简单扁平 3-Tab，当前阶段够用（无 router 跳转在目前不是问题，但未来跨页深链会受限）。

---

## Action Items（按优先级）

| # | Priority | Action |
|---|----------|--------|
| 1 | **P0** | 让 `GoalRepository` 成为真抽象：数组改 `readonly`、查询/订阅做成方法，消除页面直连可变单例（C1） |
| 2 | **P0** | 打卡状态纳入数据层并持久化（AppStorage / Preferences）（C2） |
| 3 | **P1** | 健康三色收口到单一真相源（`themeTokens`/`color.json` + `$r`），删 `healthColor()`/`milestoneColor()` 字面量（H1） |
| 4 | **P1** | 接上或移除 `persona` / `starReminderTime` / `witnesses` / `alerts` / "添加"按钮的悬空逻辑（H2/H3） |
| 5 | **P1** | 落实 `sheetRadius` 令牌，统一 Sheet 圆角为 16（H4） |
| 6 | **P1** | 拆分 God 文件：BoardPage / ChatPage 抽出卡片组件与 `StarMap` 绘制 util（H5） |
| 7 | **P2** | 抽 `DetailSheetShell` 消除两 Sheet 复制；合并 `Long/ShortGoalCard` 为 `GoalCard`（M2/M3） |
| 8 | **P2** | 清理主题硬编码与分隔线双实现，统一进令牌（M1/M6） |
| 9 | **P2** | `models.ts` 类型与 mock 分层；星空 `slice(0,2)` 参数化（M4/M7） |

---

## Methodology（本次如何套用 code-reviewer）

1. **加载顺序（按 SKILL.md）：** 本仓库前端是 ArkTS（`.ets`）+ TypeScript（`.ts`），按分发表映射到 `languages/typescript.md`，配合必加载的 `rules/universal.md`。
2. **确定性分析：** 将 12 个 `.ets`/`.ts` 临时当 `.ts` 喂入 `code_quality_checker.py --language typescript`，得到逐文件质量分/坏味道数（上表）。
3. **AI 架构走查：** 依据 universal（资源/异常/并发）+ typescript（any 滥用、非空断言、浮空 promise、`==` 误用、硬编码密钥）规则，对模块边界、状态管理、令牌贯彻、依赖方向做结构性审查。
4. **双轨交叉验证：** 确定性工具漏掉"空壳抽象"（给 GoalRepository 打 100），由 AI 走查补出——印证 skill 设计"工具 + 人工"的必要性。

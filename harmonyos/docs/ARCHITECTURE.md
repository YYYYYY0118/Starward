# Starward 前端 — 架构（ARCHITECTURE）

> 面向人类与 AI 代理的架构说明。引用格式 `path::symbol` 指向 `harmonyos/entry/src/main/ets/` 下真实符号。未特别说明时路径相对该目录。

## 1. 目录结构

```
entry/src/main/ets/
├── entryability/EntryAbility.ets   # UIAbility 生命周期、测试注入、全屏沉浸
├── pages/
│   ├── Index.ets                   # 三 Tab 根 + 登录门控 + 周报弹窗 + Onboarding 覆盖层
│   ├── ChatPage.ets                # 今日：状态轮播、打卡、预警、对话流(SSE)、语音、抽取确认
│   ├── BoardPage.ets               # 星图：StarMap + 长期/短期卡 + 候航区 + 详情 Sheet
│   ├── SettingsPage.ets            # 我的：人设/主题/提醒/星徽/退出登录/清空数据
│   └── OnboardingPage.ets          # 登录引导覆盖层
├── components/
│   ├── AppCard.ets                 # 玻璃材质卡片（GlassCard）
│   ├── BottomSheet.ets             # 通用底部遮罩 + 显隐
│   ├── KeyboardAware.ets           # 键盘避让封装
│   ├── StarMap.ets                 # 我的星空 Canvas 星系 + 偏离变暗
│   ├── WeeklyReportSheet.ets       # 周报半屏卡片
│   ├── CanvasChart.ets             # Canvas 宿主封装（统一重绘触发）
│   ├── EntryRow.ets                # 设置页列表入口行
│   └── MascotStar.ets              # 品牌吉祥物金色星星
├── sheets/
│   ├── LongGoalDetailSheet.ets     # 长期目标详情 Sheet
│   └── ShortGoalDetailSheet.ets    # 短期冲刺详情 Sheet
├── data/
│   ├── GoalRepository.ets          # 数据抽象层（接口 + Mock/Http/Bridge 三实现 + 快照）
│   ├── http.ts                     # 网络基建（@kit.NetworkKit 封装）
│   ├── auth.ts                     # 鉴权层（设备/华为/手机号登录、登出、401）
│   └── tokenStore.ts               # Token 内存 + preferences 持久化
├── utils/
│   ├── goalLogic.ets               # 目标纯逻辑（健康色/里程碑色/文案，唯一真相源）
│   ├── systemBar.ets               # 系统栏配色 + 避让高度
│   ├── weeklyReportLogic.ets       # 周报弹出判定纯函数
│   └── SseParser.ets               # 手写 SSE 流式解析器
├── models.ts                       # 全部数据模型 + 本地 mock 种子
└── theme.ts                        # 主题令牌 ThemeTokens / UiTokens / themeTokens()
```

> 注：`theme.ts` / `models.ts` 在 `ets/` 顶层（非 `theme/`、`model/` 包）；网络层为 `data/http.ts`；`auth`/`tokenStore` 为 `data/auth.ts` / `data/tokenStore.ts`。

## 2. 应用入口

- `entryability/EntryAbility.ets::EntryAbility`：`onCreate` 调 `applyWeeklyForceFlag` / `applyMockFlag`（测试注入点）→ `goalRepository.init(this.context)`；`onNewWant` 重新应用两个标志；`onWindowStageCreate` 加载 `pages/Index` 并 `setWindowLayoutFullScreen(true)` + `applySystemBarProperties(win, 'liquid')`。
- `pages/Index.ets::Index`（@Entry）：三 Tab 根 + 登录门控。`aboutToAppear` 调 `loadData()`（`goalRepository.bootstrap()` → 就绪 → `maybeShowWeeklyReport()`）；读 `preferences('starward').onboarding_seen` 决定 `OnboardingPage` 覆盖层；`@StorageLink('needOnboarding'/'weeklyForceMonday'/'theme')` 驱动重弹/强制周报/主题。
- 三 Tab：`ChatPage`（今日）/`BoardPage`（星图）/`SettingsPage`（我的）。`gateView()` 在 `ready` 前显示加载/失败重试。

## 3. 数据层（`data/GoalRepository.ets`）

- `interface GoalRepository`：核心契约（`getGoals()`、`bootstrap()`、`createGoal`、`deleteGoal`、`fetchDeviations`、`generateWeeklyReport`、`subscribe` 等）。
- 三实现：
  - `MockGoalRepository`：持有 `models.ts` 种子，`bootstrap()` 空操作，用于无后端设备测试。
  - `HttpGoalRepository`：默认实现，`bootstrap()` 先 `ensureAuthToken()` 再 `get('/api/board')`；其余端点见 [API](./API.md)。
  - `BridgeGoalRepository`（私有）：按 `setMockMode(v)` 转发 mock/http；`export const goalRepository: GoalRepository = new BridgeGoalRepository()` 为页面统一单例。
- `setMockMode(enabled)`：测试注入点，仅当 `Want.mockData='true'` 置 true，生产恒 false。
- 快照：`@Observed class RepoSnapshot` + `buildSnapshot` / `publishSnapshot`（写 `AppStorage` 键 `repoSnapshot`）；每次 `notify()` 先发快照再通知 listener，消费者单向读（替代 `@State` 逐字段 tick）。
- `TodayStatusStore`（私有）：内存 `Map` 为源真相，`preferences('starward').checkin_state` 单 JSON 数组持久化。
- `synthesizeWeeklyReport(goals, deviations)`：无后端时本地降级合成（真实进度均值 + 偏离数，不造数）。
- 模型 `models.ts`：`Goal` / `Milestone` / `TodayTask` / `ParkItem` / `AlertItem` / `Deviation` / `WeeklyReport` / `ChatMessage` 及 `buildGoalFromDraft(d)`（由抽取草稿构造前端 Goal，默认 progress=0/health=green/里程碑 todo）。

## 4. 网络层

- `data/http.ts`：`API_BASE_URL`（let，默认 `http://192.168.1.80:8000`，`setApiBaseUrl`/`getApiBaseUrl`）；`ApiError`（携带 `code`）；`setUnauthorizedHandler` 注册式 401 处理（解耦 http↔auth 循环依赖）；`request/get/post/put/del` 薄封装，自动注入 `Authorization: Bearer`，`204` 视为成功返回 `{}`，非 2xx 抛 `ApiError`，401 触发 `unauthorizedHandler` 后 reject。
- `utils/SseParser.ets`：`SseParser` + `SseEvent`；`feed(chunk)` 即时解析（跨分片 UTF-8 拼接，不完整末行留 buffer），`flush()` 补残留末行。SSE 流式由 `ChatPage.streamOnce()` 直接用 `requestInStream` + `on('dataReceive')` + 本解析器（**不用 `fetch_event_source`**，因真机推迟到连接关闭才回调）。

## 5. 权限与登录（`data/auth.ts`）

- `getDeviceId()`：本地 UUID 持久化（不用 ODID，隐私最小）。
- `ensureAuthToken()`：内存 → `loadToken()` → 设备号登录 `post('/api/auth/device-login')` → `setToken()`。
- `onSessionExpired()`：`clearToken()` + `AppStorage.setOrCreate('needOnboarding', true)`（触发 Index 重弹，不再静默游客降级）。
- `logout()`：① `post('/api/auth/logout')` 后端吊销 JWT；② `createCancelAuthorizationRequest()` + `AuthenticationController.executeRequest` 取消华为授权；③ `clearToken()` + 清 `onboarding_seen`/华为昵称头像；④ `needOnboarding=true`。
- `huaweiLogin(code, unionId)` / `phoneSendCode` / `phoneLogin`：对应后端端点。
- `unionID` 来源：Account Kit 响应 `AuthorizationWithHuaweiIDCredential.unionID`（见 `pages/Index.ets::onHuaweiLogin`）；个人开发者仅 `openid`+`profile`（无手机号），`forceAuthorization=true` 必填否则 `1001502002`。
- `tokenStore.ts`：`getToken`/`loadToken`/`setToken`/`clearToken`（内存 + `preferences` `auth_token`）。

## 6. UI 组件库（`components/`）

| 组件 | 职责 / 关键 props |
|---|---|
| `AppCard`（GlassCard） | `@BuilderParam content`、`@Prop radius`(默认 `uiTokens.cardRadius`)、`@Prop pad`(默认 16)；liquid 加白色描边。Previewer 不渲染玻璃质感 |
| `BottomSheet` | `@Link show`、`@BuilderParam content`；半透遮罩 + 淡入淡出；点遮罩关 |
| `KeyboardAware` | `@Link statusBarH`、`@BuilderParam content`；手动顶起键盘并回传状态栏高度 |
| `StarMap` | `@StorageLink('repoSnapshot') @Watch('onSnapshotChange')`；Canvas 绘北极星+节点+偏离变暗 |
| `WeeklyReportSheet` | `@Link show`、`report: WeeklyReport\|null`、`onViewStarMap`；进度环 + 三段 |
| `CanvasChart` | `context`、`@Prop chartHeight`、`@Link chartWidth`、`onDraw`；统一重绘触发 |
| `EntryRow` | `@Prop title/subtitle/rightText/showArrow/titleColor`、`onClickRow?` |
| `MascotStar` | 品牌金色星星 Canvas + 浮动动画 |
| `LongGoalDetailSheet` / `ShortGoalDetailSheet` | `@Link show`、`goal: Goal`；70% 高上滑过渡 |

## 7. 状态管理（AppStorage 键）

| 键 | 默认 | 写入方 | 消费方 |
|---|---|---|---|
| `theme` | `'liquid'` | SettingsPage / Index / ChatPage | 所有页面/组件 `@StorageLink` |
| `persona` | `'gentle'` | SettingsPage | ChatPage（对话上下文） |
| `needOnboarding` | `false` | Index（finishOnboarding 复位）、auth.logout/onSessionExpired 置 true | Index(@Watch 重弹入口) |
| `weeklyForceMonday` | `false` | EntryAbility(Want 注入) | Index(@Watch 强制周报) |
| `repoSnapshot` | `RepoSnapshot` | GoalRepository.publishSnapshot | ChatPage/BoardPage/StarMap(@StorageLink 单向读) |
| `starReminderTime` | `'21:00'` | SettingsPage | （当前仅展示） |

> `needOnboarding` 复位必须配 `if(this.needOnboarding)` 守卫，否则 watch 误触发「登录要点两次才关」。

## 8. 已知坑 / 平台限制

1. **玻璃模糊 Previewer 不渲染**：`AppCard` 玻璃质感须模拟器/真机验证。
2. **键盘高度回调 px 须 px2vp 且扣减**：`KeyboardAware.onKeyboard` 做 `px2vp(h) - navSafeHeight - uiTokens.keyboardToolbarH`。
3. **Canvas 仅 onReady/onAreaChange 画一次须 subscribe 重绘**：`StarMap` 用 `@Watch('onSnapshotChange')`，`CanvasChart` 用 `requestRedraw()`。
4. **`@State Array` 元素替换不触发 ForEach（异步回调）**：流式用简单 `@State streamingText` 逐字刷；数组更新用不可变新数组 `this.messages = [...this.messages]`。
5. **系统栏 8 位 hex 按 #AARRGGBB 解析**：写 #RRGGBBAA 会把 alpha 当颜色变实心，建议 `rgba()`。
6. **全局类型不可 import**：`BlurStyle`/`ResourceColor` 为 ArkUI 全局类型，手动 import 触发静默崩溃。
7. **ArkTS 严格模式**：禁 `any/unknown`、禁对象 spread（`arkts-no-spread`）、禁索引签名、禁内联对象字面量类型 → 大量显式 `interface` 承接。
8. **登录坑**：`forceAuthorization=true` 必填否则 `1001502002`；模拟器不支持 Account Kit；个人开发者无手机号权限；`unionID` 取自 `credential.unionID`。
9. **SSE 不用 fetch_event_source**：真机推迟到连接关闭才回调，本解析器逐分片处理。
10. **周报防重依赖后端 upsert**：前端 `_weeklyMarkedWeekStart` 仅内存防重。

## 9. 配置与资源

- `AppScope/app.json5`：`bundleName: com.starward.app`、`vendor: starward`、`versionName: 1.0.0`、`icon: $media:layered_image`、`label: $string:app_name`（北极星）。
- `entry/src/main/module.json5`：`mainElement: EntryAbility`；`metadata` 含 `client_id: 6917611525006948349`（华为 AGC）；`requestPermissions`：`INTERNET`、`MICROPHONE`(inuse)；`icon/startWindowIcon: $media:startIcon`。
- `build-profile.json5`：`signingConfigs.default`（debug 证书）；`products.default`：`compatibleSdkVersion "5.0.1(13)"`、`targetSdkVersion "6.1.1(24)"`；`useNormalizedOHMUrl: true`。
- 资源：`entry/src/main/resources/base/media/`（glass_bg.png、star_face.svg、startIcon.png、transparent.png）、`AppScope/resources/base/media/`（layered_image.json + background/foreground）、`base/element/color.json`、`string.json`、`profile/main_pages.json`（单入口 `pages/Index`）。
- 主题：`theme.ts` 四套 `liquid/warm/dark/paper`，颜色令牌收口单一真相源（避免散硬编码）。

## 10. 关键符号稳定引用（速查）

- 入口：`entryability/EntryAbility.ets::EntryAbility` / `pages/Index.ets::Index` / `pages/ChatPage.ets::ChatPage` / `pages/BoardPage.ets::BoardPage` / `pages/SettingsPage.ets::SettingsPage`
- 数据：`data/GoalRepository.ets::GoalRepository` / `goalRepository` / `setMockMode` / `RepoSnapshot` / `synthesizeWeeklyReport`
- 网络/鉴权：`data/http.ts::ApiError` / `data/auth.ts::logout` / `data/tokenStore.ts::setToken` / `utils/SseParser.ets::SseParser`
- 模型/主题：`models.ts::buildGoalFromDraft` / `theme.ts::themeTokens`
- 工具：`utils/goalLogic.ets::healthColor` / `utils/systemBar.ets::applySystemBarProperties` / `utils/weeklyReportLogic.ets::shouldPopupWeeklyReport`
- 组件：`components/StarMap.ets::StarMap` / `components/WeeklyReportSheet.ets::WeeklyReportSheet` / `components/AppCard.ets::AppCard`

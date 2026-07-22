# Starward 前端 — README

> 显示品牌 **Starward（北极星）**；HarmonyOS NEXT 目标守护应用。本目录 `harmonyos/` 为前端工程（ArkUI / ArkTS，API 13，入口模块 `entry`）。
> 本文档是前端文档集入口；配套见 [ARCHITECTURE](./ARCHITECTURE.md) · [DEVELOPMENT](./DEVELOPMENT.md) · [API](./API.md) · [DEPLOYMENT](./DEPLOYMENT.md) · [CONTRIBUTING](./CONTRIBUTING.md)。

本套文档面向两类读者：**人类开发者**（理解结构与流程）与 **AI 编码代理**（通过「文件路径 + 符号名」稳定引用导航，不依赖行号）。文中 `path::symbol` 均可在 `harmonyos/entry/src/main/ets/` 下直接定位。

## 技术栈

- **HarmonyOS NEXT**（compatibleSdkVersion `5.0.1(13)` / API 13），ArkUI + ArkTS
- 三 Tab 架构：今日 `ChatPage` / 星图 `BoardPage` / 我的 `SettingsPage`
- 华为 Account Kit（标准登录，个人开发者）
- 网络：`@kit.NetworkKit`（`data/http.ts`）+ 手写 SSE 解析（`utils/SseParser.ets`）
- 状态：`AppStorage` 全局键 + `@StorageLink`；数据快照 `RepoSnapshot`
- 测试：Hypium（Local `src/test` + Instrument `src/ohosTest`）

## 仓库位置

`harmonyos/`（相对仓库根）。应用代码 `harmonyos/entry/src/main/ets/`；配置 `AppScope/app.json5`、`entry/src/main/module.json5`、`build-profile.json5`；测试 `entry/src/test/`（Local）与 `entry/src/ohosTest/`（Instrument）。

## 最小快速开始（需在 DevEco Studio）

> ⚠️ 本工程需在 **DevEco Studio + HarmonyOS SDK** 中打开与编译；沙箱/CI 无鸿蒙 SDK，纯 ArkTS 逻辑可用 Node 等价断言验证，UI 须在模拟器/真机运行。

1. 用 DevEco Studio 打开 `harmonyos/`。
2. 配置签名（`build-profile.json5` 的 `signingConfigs`，或 DevEco 自动生成 debug 证书）。
3. 配置后端地址：`data/http.ts::API_BASE_URL`（模拟器访问宿主机用 `10.0.2.2`；真机改局域网 IP）。
4. 运行 `entry` 模块到 API 13 模拟器或真机。
5. 首次进入走 `OnboardingPage` 引导（华为 / 手机号 / 游客）。

## 当前阶段与范围

MVP「打开即达」：三 Tab、目标抽取确认卡、日检视打卡、防偏离预警、周报弹窗、语音输入、四主题均已可用。
**已知平台限制**（详见 [ARCHITECTURE § 已知坑](./ARCHITECTURE.md#8-已知坑--平台限制)）：玻璃模糊 Previewer 不渲染、Canvas 须 subscribe 重绘、`@State Array` 元素替换不触发 ForEach、SSE 不用 `fetch_event_source`、华为 `id_token` 由后端解析（前端不调 userinfo REST）。

## 文档导航

| 文档 | 主要受众 | 内容 |
|---|---|---|
| [ARCHITECTURE](./ARCHITECTURE.md) | 架构师 / 维护者 | 目录、入口、数据层、网络、登录、组件、状态、配置、测试、坑 |
| [DEVELOPMENT](./DEVELOPMENT.md) | 开发者 | 环境、运行、调试、测试编写、代码约定 |
| [API](./API.md) | 后端 / 集成方 | 前端调用的后端端点、请求/响应、错误约定 |
| [DEPLOYMENT](./DEPLOYMENT.md) | 运维 / 发布 | 签名、打包、AGC、后端地址、发布检查 |
| [CONTRIBUTING](./CONTRIBUTING.md) | 贡献者 | 风格、提交约定、组件/能力添加流程、安全 |

> 后端技术文档见 `../backend/docs/`；产品级 ADR 见仓库根 `docs/GoalKeeper-Phase0-架构设计-ADR.md`。

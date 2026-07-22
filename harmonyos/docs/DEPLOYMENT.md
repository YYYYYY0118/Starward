# Starward 前端 — 部署与发布（DEPLOYMENT）

> 面向发布/运维。路径相对 `harmonyos/`。发布需在 DevEco Studio 完成，沙箱无法编译。

## 1. 打包前准备

- **签名**：`build-profile.json5` 的 `signingConfigs.default`（debug 证书用于调试；发布需 DevEco 生成 release 签名/证书）。⚠️ 签名含本地绝对路径与密码，已不应进版本库（见 CONTRIBUTING § 安全）。
- **后端地址**：确认 `data/http.ts::API_BASE_URL` 指向**已部署的后端**（生产域名或局域网固定 IP），不要留调试局域网 IP；根治待办见 DEVELOPMENT § 常见坑（设置页可填 + 持久化）。

## 2. 构建与发布

1. DevEco Studio：`Build` → `Build HAP(s)/APP(s)` 生成 HAP/APP。
2. 发布到华为应用市场（AGC）：
   - 在 AGC 创建应用 `com.starward.app`，开通 **华为账号（Account Kit）** 能力（项目设置 → 开放能力/API 管理 → 华为账号 → 开通并关联本应用）。
   - 上传应用图标（216×216 PNG）到「应用信息」——**授权弹窗图标空白即因未上传**（与本地 `startIcon.png` 无关）。
   - 登记调试证书 SHA-256 指纹（真机调试/授权依赖）。
   - `module.json5` 的 `metadata.client_id` 须等于 AGC 应用 APP ID / OAuth client_id（当前 `6917611525006948349`）。
3. 提交审核并发布。

## 3. 华为账号授权注意事项

- **标准登录**：个人开发者用 Account Kit 标准登录（scope `openid`+`profile`），不用一键登录（手机号，仅企业）也不用 AGC Auth Service（与自建 FastAPI 冲突）。
- **错误码 `1001502002 The application is not authorized`** = client_id 已被接受但 AGC 应用未开通/授权「华为账号」能力 → 去 AGC 开通并关联。
- **`unionID` 字段名**：Account Kit 响应 `AuthorizationWithHuaweiIDCredential` 字段为混合大小写（`unionID` 大写 D、`nickName` 大写 N、`avatarUri` 小写 u、`authorizationCode` 全小写），编译报 "Property does not exist" 多为大小写错。
- **授权状态账号级、卸载不清**：授权绑定 `com.starward.app`+华为账号，存于华为账号系统；重装/换机仍静默登录（`1001502003` 曾因误填 client_id 引起，已纠正）。要重新看面板须撤销授权（设置 → 华为账号 → 授权管理 → 撤销 Starward）或代码调 `createCancelAuthorizationRequest()`（即退出登录逻辑）。

## 4. 后端地址

- 模拟器访问宿主机：`10.0.2.2`（非 `192.168.x.x`）。
- 真机：同一局域网的实际后端 IP，或已部署域名。
- 前端不内置后端发现；地址由 `data/http.ts::API_BASE_URL` 常量决定，根治=启动探测/设置页可填+持久化（待办）。

## 5. 发布检查清单

- [ ] `API_BASE_URL` 指向生产后端（非调试 IP）
- [ ] AGC 应用已开通华为账号能力 + 上传图标 + 登记 SHA-256
- [ ] `module.json5` client_id 正确（= AGC APP ID）
- [ ] release 签名已配置
- [ ] 隐私声明/关于页齐备（SettingsPage 入口）
- [ ] 真机走通华为登录 + 退出登录（撤销授权后可重登）
- [ ] 后端 `ENVIRONMENT=production` 门禁通过（见 `../backend/docs/DEPLOYMENT.md`）

## 6. 已知发布限制

- **无自动后端地址探测**：硬编码 `API_BASE_URL` 随网络漂移；设置页可填+持久化待实现。
- **玻璃模糊 Previewer 不渲染**：发布前须真机验证视觉。
- **Push Kit 未接入**：`reminder_options` 仅为数据，不实际推送（后端同限）。

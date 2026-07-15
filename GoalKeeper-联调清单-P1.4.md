# GoalKeeper 联调清单与 DevEco 验收手册（P1.4）

## 0. 范围与现状

- P1.1~P1.3 已完成：契约对齐（后端 id→string）、网络+鉴权基建、HttpGoalRepository + Index 启动门控。
- 本轮（P1.4）目标：验证前后端联调链路 + 给出真机/模拟器 Run 验收清单。
- 沙箱无鸿蒙 SDK，无法编译/运行前端；后端链路已在沙箱完成硬验证（见 §1）。前端 Run 验收由你在 DevEco 完成（见 §2）。

## 1. 后端链路验证结果（沙箱已跑通）

本沙箱后端已在后台以 development 模式运行于 8000（dev 端点如 /api/dev/seed 可用）。逐项验证如下：

| 验证项  | 请求                          | 期望                                                   | 实测               |
| ---- | --------------------------- | ---------------------------------------------------- | ---------------- |
| 健康检查 | GET /health                 | 200                                                  | 200 [OK]         |
| 种子数据 | POST /api/dev/seed（带 token） | 写入 2 目标 + 1 候航区 + 1 预警                               | seeded:true [OK] |
| 设备登录 | POST /api/auth/device-login | 200 + accessToken（196 字符）                            | [OK]             |
| 看板拉取 | GET /api/board（带 token）     | 顶层键 goals/parkItems/alerts/allBadges/reminderOptions | 完全一致 [OK]        |
| 看板数据 | 同上                          | goals=2，含嵌套 milestones=3，id 全为 string                | [OK]             |
| 鉴权兜底 | GET /api/board（无 token）     | 401                                                  | 401 [OK]         |

契约对齐确认：

- 顶层键与前端 `GoalBoardDTO` 完全一致（顺序无关）。
- `goals[].id` 与 `milestones[].id` 均为 string（P1.1 生效）。
- goal 字段含 aiAssessment / archived / badges / currentActions / dueDays / endDate / health / id / milestones / nextAction / polaris / progress 等，与前端 `Goal` 结构对齐，`HttpGoalRepository` 的 `get<GoalBoardDTO>` 可直接断言，零字段映射。

## 2. DevEco 真机/模拟器 Run 验收清单（你来做）

### 前置条件

1. 后端已起（development，8000）。你本地需另起一份：  
   `cd backend && .venv/bin/uvicorn app.main:app --host 0.0.0.0 --port 8000`  
   首次需写示例数据（带 token，幂等）：  
   `curl -X POST http://<后端IP>:8000/api/dev/seed -H "Authorization: Bearer <token>"`  
   （token 由 `POST /api/auth/device-login` 拿，body 传 `{"deviceId":"任意串"}`）
2. DevEco + 模拟器/真机已就绪。

### BASE_URL 配置（关键）

- 文件：`harmonyos/entry/src/main/ets/data/http.ts:16`  
  `let API_BASE_URL = 'http://10.0.2.2:8000'`
- 模拟器：`10.0.2.2` 是 Android 模拟器宿主别名；[注意] 鸿蒙模拟器（DevEco Local Emulator）网络栈不同，可能不认 `10.0.2.2`，**建议直接用宿主机局域网 IP**（如 `http://192.168.x.x:8000`），并确认宿主机防火墙放行 8000。
- 真机：必须改局域网 IP（同 Wi-Fi 下电脑 IP），不能用 `10.0.2.2`。
- 改法：直接改 `http.ts` 常量，或运行时调 `setApiBaseUrl()`。

### 权限

`module.json5` 已加 `ohos.permission.INTERNET`（P1.2），真机/模拟器请求不会静默失败。

### 验收点（逐项勾选）

- [ ] 首屏门控：启动显示「正在唤醒你的星图…」→ 自动 device-login 换 token + 拉 /api/board → 进入三 Tab（今日/星图/我的）。
- [ ] 星图页：渲染 seed 的 2 目标（雅思长期目标 + 3 里程碑 / 短期阅读目标）+ 可折叠候航区 + 1 预警。
- [ ] 今日页：日检视打卡可点；打卡状态切 Tab 不丢（C2 进仓库）；重启 App 仍保留（preferences 持久化）。
- [ ] 我的页：见证人 / 收星提醒 / 星徽册 入口可进。[注意] 收星提醒选项当前为空（见 §3.1 缝隙）。
- [ ] 错误页兜底：临时停后端（或改错 BASE_URL）→ 退出重进 → 显示「星图加载失败」+ 错误文案 + 重试按钮；恢复后端后点重试可正常进入。

## 3. 已知缝隙 / 待确认（联调发现）

### 3.1 reminderOptions 空（建议 Run 前修复）

- 现象：`GET /api/board` 的 `reminderOptions=[]`，导致「我的 → 收星提醒」候选列表为空。
- 根因：后端 `board.py:68` `reminder_options=current_user.reminder_options or []`；前端 `HttpGoalRepository.bootstrap()` 调 `ensureAuthToken()` 未传参（`GoalRepository.ets:175`），`device-login` 不带 `reminderOptions`，`user.reminder_options` 始终空。
- 语义错配：`reminderOptions` 是「收星提醒时刻候选列表」（前端 `models.ts:230` = `['21:00','21:30','22:00']`），属全局配置项，却被当成 per-user 状态字段存。
- 修复选项：
  - A（前端最小改）：bootstrap 调 `ensureAuthToken(reminderOptions)` 传默认候选 → 后端存 `user.reminder_options` → board 返回。改动 1 行，但语义仍错（候选被当状态）。
  - B（后端语义正）：board 返回固定默认候选（从配置常量），不依赖 `user.reminder_options`。语义正确，需后端加常量 + 改 `board.py` 一行 + 重验。
- 建议：选 B（语义对，且前端零改承诺不被破坏）；不修则收星提醒页为空列表但不崩。

### 3.2 token 无自动刷新

- `ensureAuthToken` 仅内存 → 持久化 → 登录，无过期检测/自动续期。token 过期（默认 30 天）后请求 401 → 前端进错误页（非死循环，因 401 被 catch）。后续可加：401 时清 token + 重新 device-login + 重试原请求。

### 3.3 打卡仅本地（C2），未上报后端

- 今日打卡状态走前端 preferences 持久化（C2），未调用后端 `/api/checkin`。多设备不同步。P2/P3 再接。

### 3.4 鸿蒙模拟器 10.0.2.2 适用性

- 待你 DevEco 实测确认。若模拟器连不上，改宿主机局域网 IP。

## 4. 故障排查

- 首屏一直转 / 报错：看错误页文案（loadError）。常见：BASE_URL 错、后端未起、INTERNET 权限漏（已加）、token 接口 500。
- 星图页空：board 返回空 → seed 未成功（确认 `POST /api/dev/seed` 带 token 返回 `seeded:true`）。
- 模拟器/真机连不上后端：BASE_URL IP 不对 / 防火墙挡 8000 / 不在同网段。
- 401 反复：token 失效，清 App 重装或后端清 user。
- CORS：鸿蒙前端非浏览器，不需要 CORS（后端已加但无害）。

## 5. 后端常驻说明（沙箱）

本沙箱后端已在后台 8000 运行（development），供对照；你本地需自行起一份（见 §2 前置条件）。

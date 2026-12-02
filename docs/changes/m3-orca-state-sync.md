# M3 · Orca 代理状态联动变更记录

- **日期**：2026-12-02
- **仓库**：`/Users/poco/Projects/orca-pets`
- **基线**：`HEAD f9c33a3`（在 M1 + M2 工作区基础上继续迭代，未自动 `git commit`）
- **被验产物**：`dist/MikoPet.app`（release 构建、ad-hoc 签名并严格验签，`arm64` UUID `0E4A2FDF-AD67-382C-880D-120AC5F4F0CD`）

## 1. 目标与范围边界

### 目标（源自交接文档第 3.2、4.1、5、6 节 M3 定义与 `README.md` 已确认 v1 决策）
1. **严格白名单 CLI 解析与隐私红线**：仅执行 `<orcaBin> worktree ps --environment local --json`（优先运行中 Orca 应用内 CLI，回退 `/Applications/Orca.app/Contents/Resources/bin/orca`；不传 `--since`、不依赖 `--worktree active/current`）；子进程工作目录固定 `/`、清理 `ORCA_*` / `NODE_OPTIONS` / `NODE_REPL_EXTERNAL_MODULE`、直接丢弃 `stderr`；仅白名单解码状态与元数据，绝不解码、留存、持久化或打印 `prompt`、`toolInput`、`lastAssistantMessage`、`conversationName`、`preview`、`comment` 等敏感载荷；坏包/拒绝请求与成功空数组严格区分。
2. **状态映射、优先级与失败 7 秒边沿衰减**：全程过滤已归档工作区，按 `waiting > 边沿 failed > running > review > idle` 映射；支持 `sidebarStatus == "permission"` / `working`（即使 `agents` 非空），排除 `monitoring`；独立识别顶层 `working` 与主代理 `done/failure` 并存；仅在同一非归档工作区同时满足 `unread == true` 与成功完成证据时触发 `review`；按 `(worktreeId, trimmedPaneKey)` 与稳定起始时间判失败边沿（缺 `paneKey` 跳过、禁下标、仅 `updatedAt` 须退后重进）；首包与恢复首包仅建基线；同帧新失败优先于新工作、下一帧新工作清除旧失败；独立 7 秒衰减定时器防旧 ID 误清，后台 15 秒轮询仍准时回落；点击/双击仅确认实时 `failed` 并保留挥手/跳跃；支持截断分页（`truncated: true`）保基线与 `Live (Partial)` 状态提示。
3. **单飞节流轮询与零额外权限生命周期**：最大并发度 = 1、并发限量排空 `stdout` 防 64 KiB 管道死锁、超时/取消先 `SIGTERM` 宽限后 `SIGKILL` 并等彻底回收后再重启、代次与 PID 过滤迟到回调、停用清空 pending；Orca 未运行、手动暂停、隐藏、Preview 覆写、锁屏/系统休眠（独立闭锁）或 `Dock to Orca` 非前台/无可见窗口时完全停止轮询（0 子进程、绝不拉起 Orca）；前台 2.5s、桌面后台 15s、失败指数退避上限 60s；桌面模式零窗口枚举（不调用 `CGWindowListCopyWindowInfo`）、Dock 250ms 几何回调在资格未变时不触发额外 CLI 调用；保持 L0 零隐私权限边界。
4. **菜单联动、作用域切换与偏好持久化**：菜单栏与右键菜单同步提供状态头、默认 `All Workspaces` / `Focused Workspace Only` 切换、独立持久化 `Pause/Resume Orca Sync` 与 `Preview State -> Live (Auto from Orca)` 按来源勾选；M2 交互与共存角标、展示模式无退化。

### 明确非目标
- M4：L1 输入监控键盘敲击节奏同步与 L2 辅助功能 `AXUIElement` 监听。
- v2：Orca 插件桥 + Unix Domain Socket 实时推送。
- 工作区名称/对话文本提示弹窗、本地自签证书创建与 `Package.swift` 既有 CLT 路径 workaround。

## 2. 实际改动清单

- **核心层（`Sources/MikoPetCore/`）**
  - `OrcaAgentState.swift`（新增）：`AgentScope`、`OrcaSyncStatus`、严格白名单 `OrcaWorktreePSParser.decode(_:)` 与 `OrcaAgentStateTracker`（状态聚合、优先级、失败边沿检测、7 秒衰减、同帧/下一帧工作区与代理新工作清除、`truncated` 保基线、作用域重滤）。
  - `OrcaPolling.swift`（新增）：纯值 `OrcaPollPolicy`、`OrcaCLIRunner`（环境清理、运行中 Orca 优先路径解析、并发限量 `stdout` 排空、`stderr` `/dev/null` 丢弃、超时/取消 `SIGTERM -> SIGKILL` 回收）与 `@MainActor` 单一串行拥有者 `OrcaStatePoller`（单飞并发上限 1、代次/PID 过滤、退避与同上下文幂等）。
- **AppKit 应用层（`Sources/MikoPet/`）**
  - `PetPreferences.swift`：新增 `agentScope`（默认 `.allWorkspaces`）与 `isOrcaSyncPaused`（默认 `false`）持久化。
  - `OrcaWindowTracker.swift`：拆分轻量进程态查询 `currentOrcaProcessStatus()`（零窗口枚举，桌面模式不再调用 `CGWindowListCopyWindowInfo`），新增独立的锁屏（`com.apple.screenIsLocked` / `Unlocked`）与系统休眠（`willSleep` / `didWake`）闭锁监听。
  - `MikoPetApp.swift`：接入 `OrcaStatePoller` 与 `OrcaAgentStateTracker`、独立失败衰减定时器、点击/双击仅确认实时 `failed`、新失败重播防抖、实时/预览状态来源分离，以及菜单栏与右键菜单同步的代理作用域、暂停/恢复与 Live 切回入口。
- **测试与文档**
  - `Tests/MikoPetTests/OrcaAgentStateTests.swift`（新增 12 项测试）与 `OrcaPollingTests.swift`（新增 13 项测试，含假 CLI 真实子进程大输出/抗 TERM 强杀/退出 EOF 乱序/取消超时竞态/换 PID 回收单飞验证）；全量共 44 项测试。
  - `README.md`：更新 M3 功能说明、隐私边界与常用命令。

## 3. 验证与独立复核记录

### 自动化测试、构建与冷启动冒烟
- `swift test`：**44 / 44 项测试全部通过**（6 个测试套件，1.566s）。
- `swift build -Xswiftc -warnings-as-errors`：**0 Swift 源码警告**（仅有本机 CLT 既有链接搜索路径提示）。
- `bash Scripts/build_app.sh`：release 编译、打包 `dist/MikoPet.app` 及 `codesign --verify --deep --strict` 通过，`arm64` UUID `0E4A2FDF-AD67-382C-880D-120AC5F4F0CD` 与 release 二进制一致。
- 零隐私权限边界：`nm -u dist/MikoPet.app/Contents/MacOS/MikoPet`（436 条未定义符号）零命中辅助功能、输入监控或录屏权限符号。
- 真实 Orca CLI 解析验证：编译版 `MikoPetCore.OrcaCLIRunner` 在 `cwd=/`、清空 `ORCA_*` 环境下直连 `/Applications/Orca.app/Contents/Resources/bin/orca` 成功读取 15 个工作区（`truncated=false`，`all=running`）。
- 独立冷启动冒烟（`cwd=/`、清空 `ORCA_*`）：
  - `alwaysOnDesktop`（实时同步开启）：`layer=3`、`stdout_len=0`、`stderr_len=0`、CPU `0.0%`、RSS 约 99 MB；
  - `isOrcaSyncPaused=true`：连续 3.2s 观测 `max_children=0`（零子进程）；
  - `dockToOrca`：`stdout_len=0`、`stderr_len=0`；`UserDefaults` 仅含白名单偏好键。

### 独立复核（Neon + Astra 全新只读双审 + 1 轮交叉核对替代 Opus 5.5）
- **替代说明**：Opus 5.5 在本轮联合 Shape 启动时实测触发第三方配额上限（120h+），按开发流程切换为全新只读 **Neon**（`gemini-4-neon-xhigh`）与 **Astra**（`gpt-6.2-astra` `xhigh`）并行独立双审 + 1 轮交叉核对，随后针对确认阻断项完成定向复验。
- **已闭合阻断项（双方交叉核对一致确认并由 Astra 定向复验闭合）**：
  1. **仅通过 `sidebarStatus == "working"` 进入工作态的新工作未清除旧失败**（`Sources/MikoPetCore/OrcaAgentState.swift`）：新增 `workingSidebars` 边沿追踪并纳入 `newWorkInScope`（保留同帧新失败优先、作用域隔离与 `truncated` 基线）；补充回归测试，定向复验在 release 核心库实测 `idle → failed → running` 且 `activeFailureAlert == nil`。
  2. **`selectLiveMode()` 取消互动后在基础态相同时未同步动画导致停在互动末帧**（`Sources/MikoPet/MikoPetApp.swift`）：在 `applyEffectiveBaseState(forceSyncPresentation:)` 增加强制同步并在 `selectLiveMode()` 传入 `true`；定向复验调用真实 `AppDelegate` 确认 `Preview idle → jumping → Live` 立即切回 `.idle` 并连续循环帧 `0, 1, 2, 3, 4, 5, 0, 1`，无互动同态切换保留当前帧。
- **保留的非阻断观察项（不纳入本轮扩项，留作后续取舍）**：
  1. **同 PID 长时间连续断连恢复基线取舍**：双方交叉核对一致认为单次 3 秒瞬时超时不应重建基线（否则会吞掉超时窗口内刚发生的真实失败）；若同 PID 连续断连远超 7 秒后的历史失败补报策略，留作后续按实机体验决定。
  2. **`Dock to Orca` 锁屏期间 250ms 几何定时器**：锁屏时 CLI 轮询已完全停止（0 子进程），但 `shouldPollGeometry` 未额外门控 `!isScreenLocked && !isSystemAsleep`；不影响桌面模式零窗口枚举与锁屏零子进程要求，后续可按需补一行门控。
- **待人工实机点检项**：
  - 菜单栏与右键菜单实际点击验证（作用域切换、暂停持久化、Live/Preview 勾选、单击/双击确认实时 `failed`）；
  - 真实终端代理与结构化聊天全链路状态流转（工作中、等待输入、正常完成并点读消红点、报错失败、手动中断）以及锁屏/唤醒、Orca 退出/重启与 30–60 分钟前台资源能耗观察。

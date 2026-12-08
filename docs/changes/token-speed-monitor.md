# 可选菜单栏 Token 速度监控（TokSpeed 迁移整合）变更记录

- **日期**：2026-12-08
- **任务分支**：`feat/token-speed-monitor`（独立 Orca 托管工作树 `/Users/poco/orca/workspaces/orca-pets/token-speed-monitor`，基线 `main 17ecc623d22571ce6f1e06f36aef2ace6062efc0`）
- **来源基线**：`/Users/poco/Projects/tokspeed`（`ba74c9a`，MIT）
- **被验产物**：`dist/MikoPet.app`（Release 构建，`'MikoPet Local Dev'` 签名并严格验签）
- **作者与建审分离记录**：
  - **非 UI 核心、采集层与核心测试（Sol / `gpt-6.2-sol` / `xhigh`）**：`Package.swift`、`Sources/MikoSpeedCore/*.swift`、`Sources/MikoPet/Speed/{SpeedAntigravityReader,SpeedDirectoryWatcher,SpeedJSONLTailer,SpeedMonitor,SpeedRemoteSSHCollector}.swift`、`Tests/MikoPetTests/SpeedMonitorTests.swift`
  - **统一菜单栏、设置页、偏好、双语、打包与文档（Neon / Gemini 4 Neon）**：`Sources/MikoPet/Speed/{SpeedAgentIcons,SpeedMenuViews,SpeedStrings}.swift`、`Sources/MikoPet/{MikoPetApp,PetPreferences,SettingsView,SettingsWindowController}.swift`、`Sources/MikoPetCore/Localization.swift`、`Scripts/build_app.sh`、`THIRD_PARTY_NOTICES.md`、`AGENTS.md`、`README.md`、`docs/changes/token-speed-monitor.md`、`Tests/MikoPetTests/SpeedPresentationTests.swift`
  - **独立只读复核（Claude / `claude-opus-5-5` / `high` on `claude-vm`）**：未参与本轮任何实现或单测，基于同范围冻结证据包开展独立复核（见第 3 节）。

## 1. 目标与已确认产品决策

将 TokSpeed Lite 的完整 Token 输出速度监控能力迁移整合至 `MikoPet`，以单应用形态承接全部能力，并严格对齐 `orca-pets` 的隐私红线、低唤醒纪律、可测性与打包签名规范：

1. **统一菜单栏与下拉菜单**：复用 `MikoPet` 现有唯一 `NSStatusItem`。未开启测速时与原版纯爪印与精简菜单完全一致；开启后在爪印图标旁紧凑显示等宽数字速度（`72 t/s` / `· 68 t/s` / `— t/s` / `… t/s`），展开统一菜单顶部就地无闪烁实时刷新速度摘要、最多 12 行父子代理树与远端主机状态，底部保留全部 Miko 控制项；关闭菜单零下拉行视图刷新开销；桌宠右键菜单保持原版精简形态。
2. **隐藏常驻、锁屏/休眠归零唤醒**：手动隐藏 Miko 或在「吸附 Orca」模式下非前台隐藏时，已启用的菜单栏测速继续常驻运行；仅在关闭测速开关、锁屏或系统休眠时彻底停采（停止 FSEvents、取消所有定时器、终止 SSH 子进程并清空旧态与快照），恢复后重建基线；空闲态零周期轮询定时器，完全由 FSEvents 唤醒，仅在活跃生成或停留倒计时期间使用一次性刷新定时器。
3. **本机三源 + 可选远端 SSH + `UserDefaults` 统一配置**：完整支持本机 Antigravity / Codex / Claude Code 与可选远端 SSH Claude Code；所有配置收纳至 `MikoPet` 设置窗口并存于 `UserDefaults`，提供一次性单向只读导入旧 `~/.config/tokspeed.json`（绝不自动创建或覆写外部配置文件）；远端 SSH 强制 `BatchMode=yes` 与 `StrictHostKeyChecking=yes`（绝不自动改写 `~/.ssh/known_hosts`），断开原因以结构化枚举呈现、绝不回显原始 `stderr`。
4. **默认关闭、不驱动桌宠动作**：默认关闭且关闭态零调用（连采集器实例与队列都不提前创建）；测速快照绝不驱动 Miko 动画状态机、导演层或陪伴手账。

## 2. 实际改动与关键工程加固

- **纯值类型测速核心（`Sources/MikoSpeedCore/`，`Package.swift`）**：
  - 新增零第三方依赖库目标 `MikoSpeedCore`，包含 `SpeedTypes.swift`、`SpeedRunPolicy.swift`、`SpeedEngine.swift`、`CodexParser.swift`、`ClaudeParser.swift`、`Protobuf.swift`、`TimestampParser.swift`。
  - **隐私白名单改造**：彻底移除 `JSONSerialization.jsonObject` 整行反序列化，全面改用嵌套 `Decodable` + 显式 `CodingKeys` 仅解码测速/模型/思考档位/速度档位/血缘所需字段；彻底移除 Claude 读取用户消息文本前缀判断中断的逻辑；`CodexEffortCatalog` 改为白名单解码并执行 4 MiB 上限检查；`SpeedRemoteDisconnectReason` 取代自由文本错误；`LegacyConfigImportError` 错误不携带文件内容。
  - **零空闲定时策略**：新增纯值类型 `SpeedRunPolicy`（`shouldRun(for:)` 与 `nextRefreshDelayMs(for:nowMs:)`），空闲态严格返回 `nil`。
- **只读事件驱动采集层（`Sources/MikoPet/Speed/`）**：
  - `SpeedJSONLTailer.swift`：彻底消除跨轮缓存原始未完整行的 `pending` 缓冲区，改将 `offset` 停留在最后一个 `\n` 后待下轮完整重读，并跳过超长单行（> 2 MiB）；Codex 大文件 preamble 回溯同样采用白名单解码。
  - `SpeedAntigravityReader.swift`：自定义非默认只读 SQLite VFS（`mikopet-speed-ro`，`makeDflt = 0`），无 WAL 时 `immutable=1`，有 WAL 且 `-shm` 存在时 `mode=ro&readonly_shm=1`，有 `-wal` 无 `-shm` 时等待不创建文件，大 `gen_metadata` 使用 `sqlite3_blob_read` 跳读；路径仅留在内部，不暴露给 `SpeedAgentState.id`。
  - `SpeedDirectoryWatcher.swift`：基于 `CoreServices` `FSEventStream` 仅监控 `.jsonl`/`.db`/`.db-wal`/`.db-shm`（忽略 `conversation_summaries.db`）。
  - `SpeedRemoteSSHCollector.swift`：收紧为 `StrictHostKeyChecking=yes`（不自动改写 `~/.ssh/known_hosts`），结构化分类断开原因，远端内联 Python 脚本同步去除正文中断读取与跨轮半行缓冲。
  - `SpeedMonitor.swift`：统一串行 `.utility` 队列管理，维护进程内不透明 ID（`cx-*`/`cc-*`/`ag-*`/`rc-*`）隔离全部本地与远端路径；修复停采清理旧状态与 `fsEventScheduled` 重启卡死隐患；使用一次性刷新定时器与单调时钟防抖/清理，实现空闲零定时唤醒。
- **统一菜单栏、设置窗口、双语与版权打包**：
  - 新增 `Sources/MikoPet/Speed/{SpeedAgentIcons,SpeedMenuViews,SpeedStrings}.swift`，完整迁移原创几何来源徽标、树形连线、思考强度校准条、加速档位徽标与就地刷新自定义行视图并补齐完整中英双语。
  - 更新 `Sources/MikoPetCore/Localization.swift`、`Sources/MikoPet/{PetPreferences,SettingsView,SettingsWindowController,MikoPetApp}.swift`：新增侧栏第 5 页「Token 速度 / Token Speed」（含总开关、实时状态、三路本地源、停留秒数、远端主机增删改 Sheet 与状态指示、一键只读导入 `~/.config/tokspeed.json`），全程无 `@State` 宏以兼容 CLT Swift 工具链；更新统一菜单栏、菜单展开就地刷新、锁屏/休眠暂停与退出 `stopSync()`。
  - 新增根目录 `THIRD_PARTY_NOTICES.md`（保留 Popo Y 与 zoefix 完整 MIT 声明），更新 `Scripts/build_app.sh` 将 `LICENSE` 与 `THIRD_PARTY_NOTICES.md` 打入 `.app/Contents/Resources/`，同步更新 `AGENTS.md` 与 `README.md`。
- **测试覆盖**：
  - `Tests/MikoPetTests/SpeedMonitorTests.swift`（25 项）：覆盖时间戳/闰年、Codex/Claude 解析与去重/重放/fork/大文件回溯、Antigravity 只读 VFS/WAL-SHM/大 Blob 跳读、敏感字段与路径哨兵测试、偏移重读与超长行跳过、SSH 主机信任参数与结构化错误、内嵌 Python 合成日志实跑、启停与零空闲定时唤醒。
  - `Tests/MikoPetTests/SpeedPresentationTests.swift`（7 项）：覆盖状态栏标题各态格式、偏好默认关闭与持久化、双语全量覆盖、统一菜单禁用/启用/展开就地刷新/桌宠右键隔离/不干扰主宠、隐藏常驻与锁屏休眠停采、旧 `tokspeed.json` 只读导入安全报错、原创几何图标与远端主机编辑器校验。

## 3. 必检与独立复核记录

- **独立只读复核闭环（`claude-vm` Claude / `claude-opus-5-5` / `high`，未参与本轮任何实现与单测，严格建审分离）**：
  - **Round 1（`BLOCK`）**：基于同范围冻结证据包独立审计全部修改与新增核心代码，确认隐私白名单与产品功能契合已拍板决策，检出 2 项低唤醒阻断缺陷与若干观察项：
    1. **B1（`SpeedRemoteSSHCollector.swift`）**：`scheduleRetry()` 仅受 `!stopped` 保护且以 30 s 上限无限重试，导致 `StrictHostKeyChecking=yes` 下的预期首连失败（`.hostKeyUntrusted`）以及其他终态错误（`.authFailed`、`.missingPython3`、`.launchFailed`、`.invalidConfig`）或长期离线主机在空闲期仍每 30 s 定时唤醒并拉起 `/usr/bin/ssh`；
    2. **B2（`MikoPetApp.swift`）**：`refreshPlacementAndVisibility()` 无条件调用 `syncSpeedMonitor()`，导致 `dockToOrca` 模式下 0.25 s 几何跟踪定时器以 4 Hz 频率反复唤醒 `SpeedMonitor` 串行队列并在主线程重复解码 `UserDefaults` 配置，且关闭开关后未释放 `speedMonitor` 实例；
    3. 同步纳入顺手加固的非阻断项：**N4**（`decodeLegacyTokSpeedJSON` 应拒绝 `{}` 或全未知键对象防静默覆盖配置）、**N5**（`speedMenuSection` 懒加载与关闭态恢复 `.imageOnly`）、**N6**（移除 `SpeedTypes.swift` 末尾多余 `import Foundation`）及 **G1**（核实并补测被中断 Claude 轮次超过 `SpeedEngine.staleMs` 自动回落空闲、停止 500 ms 定时器）。
  - **按作者归属修复与补测**：
    - **Sol** 修复 `SpeedRemoteSSHCollector.swift`（新增纯函数 `nextRetryDelay(for:attempt:)`：终态错误 0 次重试立即停止，瞬态错误按 `5 / 10 / 20 / 30 s` 至多自动重试 4 次后停机等待手动重连或恢复；补加 `-o UpdateHostKeys=no -o ControlMaster=no -o ControlPath=none`）、`SpeedTypes.swift`（`LegacyConfig` 校验顶层至少含 1 个已识别键、删除多余 `import`）及 `SpeedMonitorTests.swift`（新增 3 项回归覆盖 B1、N4 与 G1）；
    - **Neon** 修复 `MikoPetApp.swift`（仅在锁屏/休眠边沿调用 `syncSpeedMonitor()`、对 `(context, config)` 去重早退、关闭即 `stopSync()` 并释放 `speedMonitor = nil`、`speedMenuSection` 懒加载与关闭态恢复 `.imageOnly`）及 `SpeedPresentationTests.swift`（新增 4 Hz 几何刷新零唤醒与关闭零残留回归测试）。
  - **Round 2（`APPROVE`）**：Claude 定向复验 B1、B2、N4、N5、N6、G1 全部闭合，无剩余阻断项。保留的非阻断观察与待验证缺口：
    - 非阻断观察：菜单打开/切换至测速页的 `currentSnapshot()` 与关闭开关的 `stopSync()` 在主线程同步等待串行队列；已连通 SSH 的 10 s 心跳 `H` 会唤醒本地读事件源；启动时不存在的日志根目录暂未监控父级创建；被中断 Claude 轮次在 `staleMs`（5 分钟）内可能维持估算展示；`READY` 后立刻断连的极端循环可按 5 s 重置重试计数。
    - 留存未实测边界：真实远端 SSH 主机实连、真机锁屏/休眠能耗监测，以及推送分支创建 PR 后的 GitHub Actions CI（`Build & Test`）。
- **最终交付必检（工作树 `feat/token-speed-monitor` 修复后实跑）**：
  - `bash -n Scripts/build_app.sh Scripts/setup_local_signing.sh Scripts/install_app.sh`：exit 0。
  - `clang -fsyntax-only -Wall -Wextra -ISources/MikoMotion/include Sources/MikoMotion/MikoMotion.c`：exit 0，零警告。
  - `swift test -Xswiftc -warnings-as-errors`：**214 / 214 项测试（27 个套件）全部通过**（含 `SpeedMonitorTests` 28 项与 `SpeedPresentationTests` 8 项），零 Swift 源码警告。
  - `bash Scripts/build_app.sh --release`、`plutil -lint dist/MikoPet.app/Contents/Info.plist`（`OK`）、`codesign --verify --deep --strict dist/MikoPet.app`（`MikoPet Local Dev`）、`dist/MikoPet.app/Contents/MacOS/MikoPet --verify-video-pack dist/MikoPet.app/Contents/Resources/VideoPack`（24/24 条 512×512 透明 HEVC，`errors = {}`）：全部 exit 0；确认 `dist/MikoPet.app/Contents/Resources/{LICENSE,THIRD_PARTY_NOTICES.md}` 均已打包入签名包。
  - 隐私符号审计（`nm -u dist/MikoPet.app/Contents/MacOS/MikoPet`）：禁用录屏符号命中 `0`。

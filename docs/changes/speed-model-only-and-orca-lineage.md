# 菜单栏 Token 速度纯模型展示与 Orca 父子代理适配变更记录

- **日期**：2026-12-08
- **任务分支**：`feat/speed-model-only-orca-lineage`（独立 Orca 托管工作树 `/Users/poco/orca/workspaces/orca-pets/speed-model-only-orca-lineage`，基线 `main 6e9484dce8934fd4bbf198060b4538ff22a23685`）
- **延续记录**：承接 [token-speed-monitor.md](token-speed-monitor.md)
- **被验产物**：`dist/MikoPet.app`（Release 构建，`'MikoPet Local Dev'` 签名并严格验签）
- **作者与建审分离记录**：
  - **实现与单测（Neon / Gemini 4 Neon）**：`Sources/MikoSpeedCore/{OrcaLineage,SpeedTypes,SpeedEngine}.swift`、`Sources/MikoPet/Speed/{SpeedAntigravityReader,SpeedOrcaLineageReader,SpeedMenuViews,SpeedMonitor,SpeedRemoteSSHCollector,SpeedStrings}.swift`（并删除未使用的 `SpeedAgentIcons.swift`）、`Tests/MikoPetTests/{SpeedMonitorTests,SpeedPresentationTests}.swift`、`README.md`、`docs/changes/speed-model-only-and-orca-lineage.md`
  - **独立只读复核（Astra / `gpt-6.2-astra` / `xhigh`，本地全新只读会话 `ctx_c8bc5b179fc1` → `ctx_57362d5e4d0d` → `ctx_a57ac7cf55d9` → `ctx_1b44c83bbef5`）**：未参与本轮任何实现或单测，满足严格建审分离（见第 3 节）。因被验改动位于本地隔离工作树，按 `orca-development` 口径直接采用本地适格独立复核方 Astra（替代远端 `claude-vm`）。

## 1. 目标与验收条件

1. **菜单栏 Token 速度只看模型、不展示工具来源且精简摘要**：
   - 下拉菜单顶部摘要不再展示「最近一轮」与「上轮」明细，仅保留实时输出（生成中）与简洁空闲态（无近期代理行时附「暂无近期输出记录」）。
   - 每行代理移除左侧工具图标（并删除未使用的 `SpeedAgentIcons.swift`），改为三态圆点（绿=生成中、橙=工具中、灰=空闲）与对齐的树形连线；主标签直接展示模型名（孤儿子代理保留 `↳ ` 前缀、远端附 `[host]`、未知模型显示 `未知模型` / `Unknown model`），思考强度条、加速档位与速率列保持不变。
   - 设置页本地数据源开关与远端 SSH 主机管理保持原样；主宠动画与手账不受影响。
2. **适配 Orca 父子代理结构（本机 + 远端，与工具原生父子自然组合）**：
   - 本机 Orca 派单：复用只读 SQLite VFS（`mikopet-speed-ro`，绝不创建 WAL/SHM，有 `-wal` 无 `-shm` 安全等待），仅按 ID 列读取 `orchestration.db` 与 `agent-session-domain.db`（主键分批查 `agent_session_records`，仅取 `$.provider` 与 `$.providerHandleChain`），严禁解码或缓存任何提示词、任务标题、目标、会话名或路径。
   - 远端 Orca 派单（如 `--on claude-vm`）：在现有只读 SSH 采集 Python 脚本中补充零落盘、零源目录创建的只读 Orca ID 关联采集（`O_RESET` / `O\t<json>` / `O_COMMIT` 快照帧），与宿主机 `remote_dispatches` / `remote_run_links` 对齐，支持多 `nativeId` 轮换、精确按 `dispatchId` / `taskId` 认领与歧义保护，远端无 Orca 库时静默降级。
   - 与原生子代理组合：工具原生 `parentSessionKey`（Codex `parent_thread_id` / Claude `subagents/` / Antigravity `parentCascadeId`）优先级高于 Orca 派单关系，两者可自然组成多级树（如本机协调者 → 远端/本机 Worker → Worker 原生子代理）；不新增 FSEvents 监听或空闲定时唤醒。

## 2. 实际改动

- **纯值类型 Orca 血缘核心（`Sources/MikoSpeedCore/OrcaLineage.swift`、`SpeedTypes.swift`、`SpeedEngine.swift`）**：
  - 新增 `SpeedOrcaRemoteLink`（严格白名单 `Decodable` + ASCII 标识符校验，支持完整 `parentNativeIds`、`hasUnseenInternalParent`、`dispatchId`、`taskId`、`homeRunId`、`peerRunId`、`conversationId`）、`SpeedOrcaHostLineage`（严格白名单 `decodeProviderHandleChain`）与 `SpeedOrcaLineageMap`（按 `dispatchId → taskId → peerRunId → conversationId → homeRunId` 精确优先解析，并优先命中 `SpeedEngine` 内仍可见的父 `sessionKey`）。
  - `SpeedMonitorConfig` 新增可选 `orcaDataDir: String?`（默认 `~/Library/Application Support/orca`，向后兼容旧 `UserDefaults`）。
  - `SpeedEngine.snapshot(...)` 新增默认值为 `.empty` 的 `orcaLineage` 参数，原生 `parentSessionKey` 始终优先，缺失时按 `orcaLineage` 补全并参与留存父节点拉回与树形排序。
- **本机与远端只读 Orca 血缘采集（`Sources/MikoPet/Speed/{SpeedAntigravityReader,SpeedOrcaLineageReader,SpeedRemoteSSHCollector,SpeedMonitor}.swift`）**：
  - 抽出共享只读 SQLite 工具 `SpeedReadOnlySQLiteVFS`（`mikopet-speed-ro`）、`SpeedSQLiteFileSignature` 与 `SpeedReadOnlySQLite`，供 `AntigravityTracker` 与 `SpeedOrcaLineageReader` 复用。
  - 新增 `SpeedOrcaLineageReader`：按文件签名缓存；读取 `dispatch_contexts`、`worker_dock_delegations`、`remote_dispatches` 与 `remote_run_links`；使用 `PRAGMA table_info` 适配列定义并经 `resolvedCreatorExpression` 在 `creator_orca_session_id` 为空且 `creator_pane_key` / `creator_handle` 无法证明匹配协调者时保守求值 `NULL`；对 `remote_dispatches` 的 `task_id` / `run_id` / `conversation_id` 做全表 `GROUP BY` 唯一性聚合（不受 `LIMIT` 截断），任一多创建者或含未知创建者键均标记歧义并传播至 `remote_run_links.peer_run_id`，防止共享 run/conversation 误挂。
  - 升级 `SpeedRemoteSSHCollector` 远端只读 Python 脚本：无 `-wal` 直接 `?immutable=1`；有 `-wal` 且 Python 3.11+ 支持 `deserialize` 且 `<= 64 MiB` 时经 Seqlock（前后比对 `db_sig` 含 `wal_ino`、主库前 100 字节与 WAL 前 32 字节头）做纯内存 WAL 帧叠加并剥离 WAL 模式头（含空 WAL / 仅头无提交 WAL），零磁盘临时文件、零源目录创建；macOS 使用 `?mode=ro&readonly_shm=1`（无 `-shm` 安全等待）；其余情况回退 `?immutable=1`；`extract_claude_ids` 改为复用 `TOKEN` + `object_fields` 字节级白名单扫描，ID 正则收紧为 `\A[A-Za-z0-9_-]{1,128}\Z`；跳过 `dispatch_contexts` 自派单记账行并补查 `worker_dock_delegations`；已知非 Claude 内部父节点发 `unseenParent: true` 保留孤儿身份不误挂宿主祖父；按协议行预算（12 KiB）打包完整父链并以 `O_RESET` / `O\t` / `O_COMMIT` 快照帧在 `SpeedMonitor` 内按 host 原子替换。
- **菜单栏纯模型 UI 与测试（`Sources/MikoPet/Speed/{SpeedMenuViews,SpeedStrings}.swift`、`Tests/MikoPetTests/{SpeedMonitorTests,SpeedPresentationTests}.swift`）**：
  - 移除 `Sources/MikoPet/Speed/SpeedAgentIcons.swift`；新增可测纯格式化器 `SpeedMenuFormatting`；`SpeedSummaryRowView` 与 `SpeedAgentRowView` 全面切换至模型名 + 三态圆点 + 对齐树形连线。
  - **附带修复实装发现的 SSH 断连崩溃（`Sources/MikoPet/Speed/SpeedRemoteSSHCollector.swift`）**：修复远端 SSH 进程先触发管道 EOF（关闭 `FileHandle`）后触发 `terminationHandler` 再次读取 `.fileDescriptor` 导致 `NSFileHandleOperationException` 闪退的竞态，改为在 EOF 取消读源时同步置空 `stdout`/`stderr` 引用并在 `terminationHandler` 与 `readAvailable` 中以非空读源作保护；新增 `sshExitAfterPipeEOFDoesNotCrash` 回归测试。
  - 新增 8 项回归测试覆盖纯模型菜单渲染、本机/远端/原生多级树组合、本机只读 VFS 与隐私哨兵、多创建者与 105 条填充派单下全表歧义隔离、非结构化 `creator_pane_key` 保守归属、远端零落盘 WAL 读取 / 17+ 父链 / 自派单与 dock 共存 / 末尾换行 ID 拒绝、空 WAL 头剥离与 Seqlock 竞态拦截，以及 SSH 管道 EOF 后退出不崩溃。

## 3. 独立只读复核与交付必检记录

- **独立只读复核闭环（Astra / `gpt-6.2-astra` / `xhigh`，4 轮闭环）**：
  - **Round 1（`BLOCK`）**：检出 5 项阻断缺陷——① 远端 `mode=ro` 存在 WAL/SHM TOCTOU 创建辅助文件风险；② 远端 `extract_claude_ids` 使用整段 `json.loads` 且 `IDENT_RE` 允许末尾 `\n`；③ 远端按 run/conversation 仅取最新创建者会在共享 run/conversation 时误挂较早 worker；④ 远端仅发单一最新父 ID 且 `SpeedMonitor` 追加而非覆盖旧边；⑤ 远端缺少 `worker_dock_delegations` 且非 Claude 内部父节点会回退误挂宿主祖父。
  - **Round 2（`BLOCK`）**：验证 ② 与多处旧反例闭合，新检出 4 项阻断——① 临时目录拷贝整库/WAL 违反敏感原文零落盘红线；③ `LIMIT 100` 截断导致多创建者唯一性误判；④ `[:16]` 截断第 17 个合法父 ID；⑤ 自派单行清空父后仍占坑阻塞 `worker_dock_delegations`。
  - **Round 3（`BLOCK`）**：验证零落盘、全表唯一性、256 UUID 完整父链与自派单让位 dock 全部闭合，新检出 3 项精准边界——① Python 3.12 `deserialize` 路径下 0 字节/仅头无提交 WAL 保留 `(2, 2)` WAL 模式头致首查失败，且无锁两次读存在 `A/X → B/X → B/Y` 幻影 `A/Y` 竞态；③ `creator_pane_key` 已知而 `creator_orca_session_id` 为空时盲目回退到 `runs.coordinator_orca_session_id`。
  - **Round 4（`APPROVE`）**：Astra 使用 Python 3.12.14 + SQLite 3.53.1 实测调用候选 `open_ro_db`、`deserialize` 与 `SELECT`，并在内存数据库验证创建者归属查询，确认全部反例彻底闭合。
  - **留存未实测边界**：真实远端 SSH 主机实连与菜单栏真人目测。
- **最终交付必检（工作树 `feat/speed-model-only-orca-lineage` 实跑）**：
  - `swift test -Xswiftc -warnings-as-errors`：**222 / 222 项测试（27 个套件）全部通过**，零 Swift 源码警告。
  - `bash Scripts/build_app.sh --release`：exit 0，构建并签名 `dist/MikoPet.app`（`'MikoPet Local Dev'`）。
  - `plutil -lint dist/MikoPet.app/Contents/Info.plist`：`OK`。
  - `codesign --verify --deep --strict dist/MikoPet.app`：exit 0。
  - `dist/MikoPet.app/Contents/MacOS/MikoPet --verify-video-pack dist/MikoPet.app/Contents/Resources/VideoPack`：24/24 条 512×512 透明 HEVC 校验通过，`errors = {}`。
  - 隐私符号审计（`nm -u dist/MikoPet.app/Contents/MacOS/MikoPet`）：禁用录屏符号命中 `0`。

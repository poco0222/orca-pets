# M8b · 跨态导演层、Orca 历史脉络叙事与中性降级设备共生信号变更记录

- **日期**：2026-12-03
- **仓库**：`/Users/poco/Projects/orca-pets`
- **基线版本**：`main 9cd1b36` + 已验收 M8a 工作区改动（衔接 [m8a-organic-idle-and-badges.md](./m8a-organic-idle-and-badges.md) 与 [miko-v2-design-blueprint.md](../miko-v2-design-blueprint.md)）
- **被验产物**：`dist/MikoPet.app`（release 构建、ad-hoc 签名并严格验签，`arm64` UUID `DED1635F-EF72-3303-963E-7AAAD8C010C0`，二进制 SHA-256 `40660f4d4b9f5472e190653769cfbda41dad331ee05f99cb3a33c52b5cf70bf4`，包体积 `43 MB`）

## 1. 目标与验收条件
- 落地 Miko 2.0 阶段二 **M8b（跨态导演层与 Orca 历史脉络叙事）**：
  1. 升级 `OrcaAgentStateTracker` 补齐 5.1 历史事件账本（白名单零新增、10 分钟单调时钟失败 TTL、多线并发统计、同 `(worktreeId, paneKey)` / 工作区 `sidebarStatus == "done"` 连败翻盘、二次失败自然到期回空闲暖场、防截断/切域/归档/删除/基线重置的满筐松果清零）；
  2. 新增纯值类型跨态导演层 `PetDirector` 并补齐 `PetStateController` 的 6.3 抢占仲裁表（P0–P3 & P5 反比注意力护栏；P4 `pouting` 与 `notice` 起念拍归属 M9），全部复用既有 18 态落地 5.2 复合战况脉络与 6.2 因果连招链（连败翻盘 `jumping → review`、高并发必接 `stretching → drinking`、普通长工 `stretching → [drinking → sitting]`、熟睡惊醒 3 s 观察窗 → 6 s `sitting`、L1 连续高频敲键 ≥8 s 停手 `peeking`、桌面模式工坊开张 `waving`/非熟睡打烊 `stretching`、每日初见 `stretching → waving` 与阔别 ≥48 h 重逢 `jumping → waving`）；
  3. 接入 L0 零权限、零轮询的中性降级设备共生信号（IOKit `IOPowerSources` 低电量 `<20%` 与插电恢复边沿；CoreAudio `DeviceIsRunningSomewhere` 连续活跃 `≥10 s` 温和加权 `listening` 与菜单关闭开关）及 `PetPreferences` 非敏感重逢时间戳与菜单一键清空。
- 约束与验收门禁：
  - 严格保持 4 态 LRU 缓存容量、既有 18 态 HEIC、v3 清单与 L0 零权限底线；零新增后台周期轮询定时器；双时钟（连续短窗口用单调时钟，跨重启每日/阔别用墙钟与本地日历）严格隔离；
  - 原有 114 项单测零回归，补齐历史边界、抢占仲裁、设备共生与跨时区单测；`swift test -Xswiftc -warnings-as-errors`、`bash Scripts/build_app.sh --release`、`plutil -lint`、`--verify-assets Assets`、`codesign --verify --deep --strict` 全部通过；
  - 独立复核闭合全部阻断项。

## 2. 实际改动
- **Orca 历史事件账本与叙事事件**（`Sources/MikoPetCore/OrcaAgentState.swift`）：
  - 新增 `OrcaNarrativeEvent`（`.comebackReview`、`.unreadBasketCleared`、`.repeatedFailureWarmth`）及 `consumeNarrativeEvents()`；暴露 `activeWorkingWorktreeCount` 与 `isHighConcurrencyActive`（仅 `All Workspaces` 完整非截断快照下非归档在工工作区 `≥3`）。
  - 在不改动任何白名单字段或轮询频率的前提下，维护 `600 s` 单调时钟失败历史账本（按 `(worktreeId, paneKey)` + 稳定 `stateStartedAt` 去重）与 `StateToken` 成功窗格基线；归档/删除或翻盘消费时仅将匹配记录的 `key` 置为 `nil`（阻止翻盘重播，同时完整保留全局 10 分钟暖场计数）。
  - 连败翻盘严格优先匹配本快照新转为成功的同 `(worktreeId, paneKey)`，回退匹配工作区级 `sidebarStatus == "done"` 且无残留 `hasFailed` 窗格；二次失败暖场仅在 7 s 告警自然到期且重算回 `.idle` 时触发（点击确认、新工作启动、源消失/归档/切域或非 `.idle` 到期均取消）；满筐松果清零严格限定连续非截断、同作用域且减少的未读工作区仍在非归档列表中转为 `unread == false`。
- **跨态导演层、抢占仲裁与反比注意力护栏**（`Sources/MikoPetCore/PetDirector.swift`、`Sources/MikoPetCore/PetStateController.swift`、`Sources/MikoPetCore/IdleCompanionEngine.swift`）：
  - 新增纯值类型 `PetDirector`（可注入 `SplitMix64` 种子与全量可测阈值）与 `DirectorStep` / `DirectorSequenceKind`：解耦账本在工会话（在 `waiting`/`failed` 覆盖期间持续累计在工时长与高并发锁存，截断页不误判收工，完整页确认回 `.idle` 后一次性结算，高并发 `stretching → drinking` 严格优先于普通长工 `stretching → [drinking → sitting]`，基线重置不误触收工）；落实惊醒后 `3 s` 迷糊观察窗 → `6 s` `sitting`、L1 连续无超过 `0.8 s` 断档且速率 `≥2.5` 拍/秒满 `8 s` 自然停手 `peeking`、仅 `Always on Desktop` 响应工坊开张/非熟睡打烊、低电量插电恢复 `stretching` 与每日初见/48 h 重逢链。
  - `PetStateController` 新增 `directorStep` 渲染与仲裁（优先级 `P1 鼠标 > P2 L1 敲键 > 导演步骤 > 自主空闲 > baseState`），收紧 `setDirectorStep` 仅允许 `allowsReviewBase` 步落到 `.review`、非 `review` 步落到 `.idle`，`jumping` 到达 `landingHold` 帧立即切下一步（翻盘期间保留 `.review` 共存角标），`handleHoverEnter` 仅在非熟睡且通过冷却后清 `directorStep`。
  - `IdleCompanionEngine` / `IdleScheduleContext` 扩展 `isLowPower`、`isSustainedAudioActive` 与 `isOrcaFrontmost`（默认 `false` 保持向后兼容）：低电量时按 `restFactor` 拉长闲置留白 `1.25×`、入睡阈值插值至 `90 s` 并偏向静坐/捧杯；音频持续活跃 `≥10 s` 温和加权 `listening`（`1.6×`，仍受近 2 动作冷却约束）；桌面模式 Orca 前台聚焦时立即停止进行中的 `strolling` 并抑制新散步，切离后恢复。
- **中性降级设备共生适配、非敏感持久化与菜单集成**（`Sources/MikoPetCore/DeviceSymbiosis.swift`、`Sources/MikoPetCore/Localization.swift`、`Sources/MikoPet/DeviceSymbiosisMonitors.swift`、`Sources/MikoPet/PetPreferences.swift`、`Sources/MikoPet/MikoPetApp.swift`、`Package.swift`）：
  - `DeviceSymbiosis.swift` 提供纯值类型 `PowerSourceSnapshot`、`PowerSignalTracker`、`AudioActivityTracker`（`10 s` 单调窗口）与 `PresenceGreetingEvaluator`（墙钟 + 当前本地 `Calendar` 自然日与 `48 h` 重逢，首次安装与时钟回拨不误触发重逢）。
  - `DeviceSymbiosisMonitors.swift` 实现事件驱动零轮询的 `PowerSourceMonitor`（IOKit `IOPSNotificationCreateRunLoopSource`）与 `AudioOutputMonitor`（CoreAudio `kAudioHardwarePropertyDefaultOutputDevice` + `kAudioDevicePropertyDeviceIsRunningSomewhere`，使用 `@convention(block)` + `@convention(c)` 函数指针确保注册/注销传递同一 ObjC block 对象，支持默认输出热切换摘旧挂新与无设备中性降级）。
  - `PetPreferences.swift` 与 `Localization.swift` / `MikoPetApp.swift` 仅新增非敏感键（`isAudioHintEnabled` 默认开、`lastVisibleTimestamp`、`lastVisibleDate`），在菜单栏与右键菜单同步提供 `可选增强 → 音频活跃伴听` 开关与主菜单 `清空重逢记录` 一键清空（清空后跳过本会话隐藏/退出写回）；启动记录初始 Orca 运行态基线不误播开张挥手，接入单次截止点 `directorTimer`（隐藏/锁屏/休眠/预览/静帧/熟睡期均为 `nil`）。
  - `Package.swift` 仅为测试目标 `MikoPetTests` 增加对 `MikoPet` 的依赖，用于确定性单测实际 `AudioOutputMonitor`（生产目标依赖无变化）。
- **测试套件扩充**（`Tests/MikoPetTests/OrcaAgentStateTests.swift`、`IdleCompanionEngineTests.swift`、`LocalizationTests.swift`、`PetDirectorTests.swift`、`DeviceSymbiosisTests.swift`）：
  - 完整保留原有 114 项单测，新增 29 项至 **143 项**（14 个测试套件），覆盖全部历史账本边界、双审反例、P0–P3/P5 抢占仲裁、CoreAudio block 身份注销与设备切换、低电量/音频权重与跨时区重逢。

## 3. 验证记录
- **自动化测试与静态检查**（完整原始输出留档于 `.build/m8b-verification.log`）：
  - `swift test -Xswiftc -warnings-as-errors`：**143 / 143** 项通过（14 个测试套件，耗时 `1.583 s`，0 Swift 源码警告；CLT 链接器搜索路径告警为本机基线既有）。
- **Release 打包、验签与本机 HAL 实测**：
  - `bash Scripts/build_app.sh --release`：输出 `Verified manifest v3, 18 states, 4 badges.`，构建并严格验签 `dist/MikoPet.app`（`43 MB`）。
  - `plutil -lint dist/MikoPet.app/Contents/Info.plist`：`OK`。
  - `dist/MikoPet.app/Contents/MacOS/MikoPet --verify-assets Assets`：`Verified manifest v3, 18 states, 4 badges.`（exit 0）。
  - `codesign --verify --deep --strict --verbose=2 dist/MikoPet.app`：`valid on disk` / `satisfies its Designated Requirement`。
  - 本机 CoreAudio ObjC `__weak id` 探针（以 `-O -swift-version 6 -warnings-as-errors` 编译生产源文件直连真实 HAL）：连续 3 个启停周期、两路监听共 6 次注销全部输出 `sameBlock=1 status=0`，停止后 6 次弱引用检查均为 `remaining=0`。
- **独立复核与 1 轮互评（因 Opus 5.5 第三方配额耗尽，按 `orca-development` 规范由 Neon + Astra 并行另开两路全新只读会话双审互评替代）**：
  - **首轮独立初审与 1 轮互评**：两路独立只读会话（Neon：`gemini-4-neon-xhigh`；Astra：`gpt-6.2-astra / xhigh`）各自独立审查并经 1 轮互评收敛确认 **6 项成立阻断**：
    1. `DeviceSymbiosisMonitors.swift` CoreAudio 监听闭包双次桥接导致 `stop()` 与设备热切换注销静默失效泄漏；
    2. 高并发收工在截断页仅含空闲工作区时误播，且被 `waiting`/`failed` 覆盖时漏记多线在工；
    3. 同工作区另一窗格新完成产生首次未读时，旧成功窗格借 `!knownReviewWorktrees.contains` 误触翻盘并绕过残留失败检查；
    4. 翻盘消费直接删除 `failureHistory` 元素，导致后续 10 min 内其他工作区失败失去全局暖场计数；
    5. `.review -> .idle` 切换未取消进行中的 `.comebackReview` 且 `setDirectorStep` 放行至 `.idle`，导致在 `.idle` 重播 `jumping#0` 并吞掉同帧 `.unreadBasketCleared`（同步收紧 `handleHoverEnter` 冷却拒绝保护）；
    6. `TypingRhythmEngine` 1.8 s 保持窗下，每隔 1.7 s 慢按或首段 0.4 s 短爆发后慢按误触「持续高频连打 ≥8 s」停手托腮。
  - **定点回流修复与定向复验终审**：6 项阻断回流 Codex 精准修复、补齐 7 项回归单测并完成实机 CoreAudio 探针与反例复放后，向原两路只读复核会话续派定向复验，**Neon 与 Astra 双审终审均返回 PASS（0 阻断，6/6 项闭合，本轮 9 个与全量 15 个改动文件及最新 Release 二进制指纹全部核验一致）**。
  - **留存非阻断观察与待证边界**：
    - 口径裁定记录：多工作区先将未读 A 在非归档列表内明确读完（`unread: true → false`），再于后续读完 B 时归档已读的 A，经双审互评与协调者裁定保持触发一次 `.unreadBasketCleared`（无任何未读项因归档丢失，符合 Orca 逐项审完即归档工作流）；
    - 非阻断观察：启动/解锁后若尚未收到首个异步快照，面板先以 `.idle` 评估问候并在首个工作态快照到达后立即打断让位；`PowerSourceMonitor` 由 `AppDelegate.applicationWillTerminate` 成对停源（未设 `deinit` 防御性停源）；`IdleCompanionEngine.consumeGap` 在上下界相等测试构造下与默认 `16...40` 区间分支不对称；
    - 待证项（不阻断本轮交付）：真机系统锁屏/睡眠唤醒、实体电池 `<20%` 与插拔 AC 边沿、物理音频输出设备热切换及真实 L1 授权敲键留待用户实机抽检（GitHub Actions 尚未远端触发）。

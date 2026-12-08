# 彻底移除 L1/L2 隐私模块与时间陪伴轻养成变更记录

- **日期**：2026-12-08
- **当前分支**：`poco0222/feat-time-companion`（基线 `main 4eceea6`）
- **被验产物**：`dist/MikoPet.app`（Release 构建并以 `MikoPet Local Dev` 本地签名验签，内置 26 条透明视频）
- **作者分工与建审分离**：
  - **Phase 0（移除 L1/L2）与 Phase 1 非 UI 核心实现（`codex` 家族 / Sol）**：
    - 移除键盘监听、AX 窗口追踪与权限入口相关源码与测试（删除 `Sources/MikoPet/{KeyboardRhythmMonitor,OrcaAccessibilityTracker,PrivacyPermissions}.swift`、`Sources/MikoPetCore/{EnhancementControllers,TypingRhythmEngine}.swift`、`Tests/MikoPetTests/{EnhancementControllersTests,TypingRhythmEngineTests}.swift`）；
    - 新增并更新时间陪伴核心、持久化迁移、视频时段导演、菜单时段轻互动与核心测试（`Sources/MikoPetCore/{TimeCompanion,CompanionJournal,BreakReminderEngine,GrumpinessEngine,IdleCompanionEngine,PetDirector,PetStateController,SettingsPresentation,WindowPlacement}.swift`、`Sources/MikoVideoCore/{VideoDirectorEngine,VideoPackManifest,VideoSpeechBubble}.swift`、`Sources/MikoVideo/VideoPetView.swift`、`Sources/MikoPet/{MikoPetApp,OrcaWindowTracker,PetPreferences,VideoCommands}.swift`、`Scripts/{build_app,install_app,setup_local_signing}.sh` 及 `Tests/MikoPetTests/` 相关核心/集成测试套件）。
  - **UI / 双语文案 / 原生探针 / 文档收口（`antigravity` 家族 / Hydrogen）**：
    - 打造独立「陪伴（`.companion`）」设置页完整 UI（`Sources/MikoPet/SettingsView.swift`）；
    - 补全并精修中英双语时间陪伴/星火成长/手账文案，清理残留 L1/L2 过时文案，并润色部分时段气泡短语（`Sources/MikoPetCore/Localization.swift`、`Sources/MikoVideoCore/VideoSpeechBubble.swift`）；
    - 扩充 `Tests/MikoPetTests/LocalizationTests.swift` 与 `Tests/Probes/SettingsWindowProbe.swift`（新增 `.companion` 多状态、窄宽边界、浅/深/系统外观及 SF Symbol 验证）并实跑验证；
    - 同步 `AGENTS.md`、`README.md` 与本变更记录，执行全部项目必检与 Release 产物符号审计。
  - **独立只读 Verify（`claude` 家族 / Claude Opus 5.5 high，未参建）**：基于冻结整包候选（SHA-256 `1b7ba6cac833f52b844c295915bbf0e721527af0042eecd5e0054f1860dcd72c`）完成独立只读复核，结论 **`APPROVE`（0 阻断项，8 项非阻断观察）**。

## 1. 目标与已确认边界

1. **彻底移除 L1/L2 回归纯净 L0 零权限底线**：
   - 全面删除键盘敲击节奏监听（`CGEventTap` / `IsSecureEventInputEnabled`）、辅助功能窗口追踪（`AXUIElement` / `AXObserver`）与系统权限请求界面，仅保留零权限 `CGWindowListCopyWindowInfo` Z-order 选窗与按需 `HIDIdleTime` 空房间守卫（及默认关闭的 `MikoSpeedCore` 可选测速）。
   - Release 二进制 `nm -u` 审计确保 7 个 L1/L2 隐私符号零命中；设置窗口移除旧「隐私与增强」分栏。
2. **四时段语境、双语气泡与零新增定时器的时间陪伴**：
   - 清单增加可选时段标签 `clipTimePhases`（保持 v1 向后兼容）；`VideoDirectorEngine` 在未显式指定片段提示时按当前本地时段筛选片段并由预取逻辑统一复用；`VideoSpeechBubble` 为全部核心槽位补齐清晨 / 白昼 / 傍晚 / 深夜双语气泡短语。
   - 新增 `DailyRitualKind` 三时段轻互动（清晨道早安 `06:00–11:00`、午后/傍晚一起喝茶 `15:00–22:00`、深夜打气 `22:00–06:00`，午间 `11:00–15:00` 静守窗口不提供），接入状态栏菜单与主宠右键菜单；仅自然播完计入手账，主动喝茶与自动喝茶分离记账，且主动喝茶免疫首口前打断闹脾气。
   - 全部时间陪伴逻辑不新增周期定时器，自然日翻页仅响应系统日历变更通知与既有交互边界并单向向前推进（拒绝过去日期回拨写入）。
3. **匿名今日小结、星火成长与独立「陪伴」设置页（零负罪感）**：
   - `CompanionDayLedger` 与 `CompanionJournalSnapshot` 作为同一匿名 JSON 快照保存于本地 `UserDefaults`（仅含日期键 `YYYY-MM-DD`、匿名整数计数与时段/互动枚举，首次更新时无缝迁移旧整数键），清空手账与清空重逢记录各自独立。
   - `CompanionProgress` 基于累计计数计算星火值、4 档温和头衔（`0 / 10 / 30 / 60`）与 6 枚零负罪感里程碑徽章；`SettingsPage.companion` 独立呈现「今日小结」「星火成长与里程碑」「陪伴手账（含新增时段共度）」「日常共生与重逢记录」四组原生 Grouped `Form`，支持系统浅色 / 深色外观与中英双语即时切换。

## 2. 实际改动清单

- **核心纯值类型、时间陪伴与双语文案（`MikoPetCore`）**：
  - 新增 `Sources/MikoPetCore/TimeCompanion.swift`（`DailyRitualKind`、`DailyRitualEvaluator`、`CompanionDayLedger`、`CompanionJournalEvent`、`CompanionRank`、`CompanionMilestone`、`CompanionProgress`）。
  - 更新 `Sources/MikoPetCore/CompanionJournal.swift`、`BreakReminderEngine.swift`、`GrumpinessEngine.swift`、`IdleCompanionEngine.swift`、`PetDirector.swift`、`PetStateController.swift`、`SettingsPresentation.swift`、`WindowPlacement.swift`、`Localization.swift`。
  - 删除 `Sources/MikoPetCore/{EnhancementControllers,TypingRhythmEngine}.swift`。
- **视频引擎与气泡（`MikoVideoCore` / `MikoVideo`）**：
  - 更新 `Sources/MikoVideoCore/{VideoDirectorEngine,VideoPackManifest,VideoSpeechBubble}.swift` 与 `Sources/MikoVideo/VideoPetView.swift`。
- **AppKit 运行时、独立「陪伴」设置页与打包脚本（`MikoPet` / `Scripts`）**：
  - 更新 `Sources/MikoPet/{MikoPetApp,OrcaWindowTracker,PetPreferences,SettingsView,VideoCommands}.swift` 与 `Scripts/{build_app,install_app,setup_local_signing}.sh`。
  - 删除 `Sources/MikoPet/{KeyboardRhythmMonitor,OrcaAccessibilityTracker,PrivacyPermissions}.swift`。
- **测试、探针与文档（`Tests` / `docs`）**：
  - 新增 `Tests/MikoPetTests/TimeCompanionTests.swift`，更新 `LocalizationTests.swift`、`CompanionJournalTests.swift` 等全部受影响测试套件与 `Tests/Probes/SettingsWindowProbe.swift`；删除 `EnhancementControllersTests.swift` 与 `TypingRhythmEngineTests.swift`。
  - 更新 `AGENTS.md`、`README.md` 并新建本变更记录。

## 3. 验证与独立复核记录

### 3.1 自检台账（Hydrogen 最终交付前实测）

| 检查项 | 状态 | 实测结果与原始数据 |
|---|---|---|
| `bash -n Scripts/build_app.sh Scripts/setup_local_signing.sh Scripts/install_app.sh` | `RAN-PASS` | exit 0，3 份脚本语法检查全部通过（`BASH_AND_CLANG_OK`） |
| `clang -fsyntax-only -Wall -Wextra -ISources/MikoMotion/include Sources/MikoMotion/MikoMotion.c` | `RAN-PASS` | exit 0，C 运动模块零警告 |
| `swift test -Xswiftc -warnings-as-errors` | `RAN-PASS` | `Test run with 229 tests in 27 suites passed after 30.890 seconds.`（零 Swift 源码警告） |
| `SettingsWindowProbe`（`swiftc -warnings-as-errors` 编译并针对 `Assets/VideoPack` 实跑） | `RAN-PASS` | exit 0；覆盖 `.companion` 13 个 SF Symbol 校验、`quiet-paused`（light）、`morning-uncompleted-lv1`（light）、`active-tea-lv2`（dark）、`done-night-max-lv4`（system）、`580 / 450 / 860 pt` 窄宽零水平溢出、全 6 页中英标题、遮挡暂停/恢复、`860..450 pt` 动作预览布局、Escape 与 `⌘W` 释放 `slots=0` |
| `bash Scripts/build_app.sh --release` | `RAN-PASS` | exit 0（`Build complete! (38.32秒)`，使用 `MikoPet Local Dev` 签名组装 `dist/MikoPet.app`） |
| `plutil -lint dist/MikoPet.app/Contents/Info.plist` | `RAN-PASS` | `dist/MikoPet.app/Contents/Info.plist: OK` |
| `codesign --verify --deep --strict dist/MikoPet.app` | `RAN-PASS` | exit 0（`CODESIGN_OK`） |
| `dist/MikoPet.app/Contents/MacOS/MikoPet --verify-video-pack dist/MikoPet.app/Contents/Resources/VideoPack` | `RAN-PASS` | exit 0，26 条 `512×512` `hasAlpha: true` 片段全部通过，`errors: {}` |
| Release 产物隐私符号审计（`nm -u dist/MikoPet.app/Contents/MacOS/MikoPet \| grep -E "CGEventTapCreate\|CGPreflightListenEventAccess\|CGRequestListenEventAccess\|IsSecureEventInputEnabled\|AXIsProcessTrusted\|AXUIElementCreateApplication\|AXObserverCreate"`） | `RAN-PASS` | 扫描 `1,403` 行未定义符号，`ZERO_L1L2_SYMBOLS`（0 命中） |
| `git diff --check` | `RAN-PASS` | exit 0（无空白/冲突标记问题） |
| 真机交互视觉观感（桌宠运行 + 实机设置窗截图/肉眼审视）与远端 GitHub CI | `NOT-RUN` | 本次探针已在真实 `NSWindow`/`NSSplitViewController`/`NSHostingController` 下校验控件树与无溢出边界；真机交互观感待协调者/用户启动 `dist/MikoPet.app` 确认，远端 CI 待建 PR 后触发 |

### 3.2 独立只读复核记录（Claude Opus 5.5 high，未参建干净家族）

- **被验对象**：工作树 `/Users/poco/orca/workspaces/orca-pets/feat-time-companion`（分支 `poco0222/feat-time-companion`，基线 `4eceea6dba39fc9c672d99c412483268514467c9`），46 个已跟踪改动路径 + 3 个新增文件，候选快照 SHA-256 `1b7ba6cac833f52b844c295915bbf0e721527af0042eecd5e0054f1860dcd72c`（复核前后一致、零漂移）。
- **复核结论**：**`APPROVE`（0 阻断缺陷）**。
- **复核侧独立核验台账**：
  - 全量 46 个改动 diff 与 3 个新增文件逐行静态只读审计对照 `AGENTS.md` 与既定需求：`RAN-PASS`
  - `bash -n Scripts/build_app.sh Scripts/setup_local_signing.sh Scripts/install_app.sh`：`RAN-PASS`
  - `git diff --check`：`RAN-PASS`
  - Release 二进制 `dist/MikoPet.app/Contents/MacOS/MikoPet` 字节级符号扫描：7 个 L1/L2 隐私符号 0 命中（`CGWindowListCopyWindowInfo` 作为阳性对照命中）：`RAN-PASS`
  - `swift test`、`SettingsWindowProbe`、`build_app.sh --release`、`plutil`、`codesign`、`--verify-video-pack` 与实机 `nm`：`NOT-RUN`（复核侧无 Swift/Xcode 工具链，采信 3.1 节本地同指纹构建实测证据）。
- **已核实满足的核心要求**：L1/L2 源码/测试/符号/文案彻底移除、旧 `true` 偏好安全忽略、`SelectedOrcaWindow.windowID` 拖拽换窗保护保留、L0 休息提醒与 `HIDIdleTime` 空房间守卫保留；`canPresentDirector` 正确门控 `breakOverlay`/`activePrompt`、首见问候忙碌期保留不吞且跨日重装；`CompanionDayLedger` 仅单向向前翻页并拒写时钟回拨、`clearCompanionJournal` 与 `clearGreetingHistory` 严格独立；时段仪式仅自然播完计次、主动喝茶与 `drinksShared` 独立且免疫首口前赌气；精确词干匹配与预取一致、`clipTimePhases` 校验完备、零新增周期定时器。
- **保留的非阻断观察项（交用户决定是否在提交前顺手微调）**：
  1. `VideoDirectorEngine.swift:70-71` 仅在 `samePhase` 成立时保活 `working` 循环，跨 06/10/18/22 时段边界后首次 `running ↔ workIntense` 切换会播 `work-end → work-start` 闪动一次。
  2. 在 Miko 头部直接右键呼出菜单时，光标悬停先触发 `hovering/petted`，导致 `canRunIdleCompanion == false` 而隐藏右键菜单里的时段轻互动项（身体/尾巴右键或状态栏菜单可见）。
  3. 其余低优先级/潜在观察：`clipTimePhases` 过滤后若将某 relay/one-shot 槽位滤空会回退 `idle`（当前内置包无标签不触发）；`PetPreferences.companionJournal` 未来若遇降级解码失败会回退已删除的旧键；纯忙碌会话期间未刷新 `lastVisibleTimestamp`；`nightWatchCheer`（22:00–06:00）跨午夜自然日键可在一晚各完成一次；`syncStatus == .reconnecting` 期间抑制问候与仪式；设置窗持续开启跨时段时不自动刷新；`Today's Digest` 未单列 `comebacksWitnessed`；历史蓝图 `docs/miko-v2-design-blueprint.md` 仍保留历史 L1 叙述。

### 3.3 定向修复与定向复验（闭合 3.2 节观察 #1 与 #2）

- **修复内容（Sol）**：
  - 头部悬停时，状态栏和右键菜单均可发起时段互动（`canPresentDirector(allowingHover:)` 仅在菜单入口放行 `.hovering`）。选中时先核对状态并结束摸头，经 `PetContentView.suppressHeadHoverUntilPointerMoves()` 抑制菜单关闭瞬间的原地悬停回弹，后续主动移动指针自动恢复摸头；拖拽、Orca 告警与休息提醒继续拦截并在已打开菜单点击旧项时二次核验防误记。
  - `VideoDirectorEngine` 工作接力跨时段时检查当前 `relay.loop` 在新时段是否仍允许：允许则保持播放不重走 `work-end → work-start`，被排除时正常收尾切换且预取与实播一致。
- **修复后全量复检（Sol）**：定向回归先 `RAN-FAIL` 复现（3 项测试 / 5 处断言失败），修复后 4 项定向测试全绿；`swift test -Xswiftc -warnings-as-errors` **232 项 / 27 套件全通过**；`SettingsWindowProbe` 编译与实跑、Release 构建、`plutil -lint`、`codesign --verify --deep --strict`、26 条内置视频校验、7 个 L1/L2 隐私符号零命中审计、`bash -n` 与 `git diff --check` 全部 `RAN-PASS`。
- **定向只读复验（Claude Opus 5.5 high，未参建干净家族）**：
  - 核对新候选快照 SHA-256 `0192bfbf4755f147c22184e01fdbc7185bc4cf1328c9f110279185ed4ae897fc`（复核前后一致、仅 7 个声明文件变更、暂存区为空），**定向复验结论：`APPROVE`（0 阻断缺陷，延续 3.2 节整包 `APPROVE` 结论）**。
  - 复核侧执行 `bash -n`、`git diff --check` 与重编 `dist/MikoPet.app/Contents/MacOS/MikoPet` 字节扫描（7 个隐私符号 0 命中）全部 `RAN-PASS`；无 Swift/Xcode 与实机指针环境项标 `NOT-RUN` 并采信本地实测证据。
  - 极轻微观察：原地悬停抑制采用精确 `CGPoint` 比较，若真实硬件下右键收起伴随亚像素光标抖动，最坏情况仅让真实悬停提前取消仪式（绝不误记完成）。

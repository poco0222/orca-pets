# 定时喝水与站起合并提醒（「起来接杯水」）及 Google Flow 双动作入库变更记录

- **日期**：2026-12-08
- **当前分支**：`feat/break-reminders`（基线 `main 7c87e50`）
- **被验产物**：`dist/MikoPet.app`（Release 构建并严格验签，内置 26 条透明视频）
- **分工与建审分离**：
  - **联合 Shape**：Neon（`antigravity`）+ Claude（`claude-vm` 只读审查）
  - **Builder**：Hydrogen（`antigravity`，`gemini-4-hydrogen-xhigh`）负责全部 Swift/AppKit/SwiftUI 代码、测试与提示词文档；Neon 负责通过 Orca 内置浏览器调用 Google Flow 出片、抠像质检与内置视频包合拢
  - **独立只读 Verify**：Claude（`claude-vm`，`claude-opus-5-5 / high`，未参建）

## 1. 目标与已确认边界

引入面向写代码与 Orca 工作节奏的**「起来接杯水」合并休息提醒**（喝水 + 站起合一），在严守 L0 零权限、低唤醒与零负罪感契约的前提下真正做到“提醒到位且不烦人”：

1. **合并节律与可配置性**：默认每 **60 分钟**提醒一次（支持 `30 / 45 / 60 / 90` 分钟快捷档与 `15–180` 分钟步进微调；稍后推迟 `5–30` 分钟、默认 `10` 分钟）；总开关关闭时零定时器、零空闲时长读取、零 UI。
2. **起势动作 + 无焦点交互浮卡 + 正向反馈**：
   - 到点时触发一次轻微弹跳 + 1 次面向镜头的单次 5–6 秒招手/递水动作（`remind-water.mov` 与 `remind-stand.mov` 轮换），并按设置播放轻柔系统提示音（默认开启）；若 45 秒未回应温和补招手 1 次（静音）；120 秒后自动收起为菜单栏静默青点标记，绝不升级轰炸，不记录跳过次数。
   - 贴身弹出无焦点原生毛玻璃悬浮卡片（`BreakReminderPanel`，`.nonactivatingPanel`），不抢占 Orca 或其他应用的键盘焦点，提供「喝了 / 起来了」「稍后 N 分钟」「跳过」按钮；确认后播 `cheer.mov` 欢呼，并记入匿名陪伴手账 `breaksTaken`（试演不计入、不改动真实计时）。
3. **连续时钟、空房间守卫与 Orca 空档顺势触发**：
   - 使用休眠期继续递增的 `mach_continuous_time()` 连续时钟（替代休眠会停表的 `systemUptime`），监听锁屏、系统休眠与息屏（`screensDidSleep` / `screensDidWake`）：离开 `≥ 5` 分钟自动算作已休息并重置计时；短时离开 `< 5` 分钟暂停平移计时（包括展示提醒期间短时锁屏会在解锁后恢复）。
   - 仅在到期/临期触发瞬间按需读取一次无需权限的 IOKit `IOHIDSystem` `HIDIdleTime`（零轮询）；若已空闲 `≥ 5` 分钟则静默重置，不提醒空座位。
   - 独立于 `PetDirector` 运行：临期窗口内若 Orca 切入 `working`（刚派给 Agent 干活）顺势触发；遇 `waiting` / `failed` / 拖拽主动礼让延后，L1 高频打字提供上限 5 分钟宽限。
4. **隐藏 / 吸附隐藏兜底**：默认 `.peekMiko`——`Dock to Orca` 自动隐藏期间 Miko 临时探头现身并配浮卡（不写坐标、不启跟随轮询与闲置引擎，确认/推迟/跳过/超时后干净退回并释放播放器），手动隐藏时尊重隐藏仅弹独立浮卡；另支持 `.cardOnly` 与 `.menuBarOnly`（菜单栏青点标记 + tooltip + 可选轻提示音）。
5. **Google Flow 双动作资产与向后兼容**：新增 `remind-water.mov`（奶白爪印不透明陶杯、无热气）与 `remind-stand.mov`（单手斜向上侧腰拉伸、指尖与耳尖稳留顶部 10% 安全区内）入库 `Assets/VideoPack/`（全包 26 条，仍保持 `manifest.json` `version: 1`）；缺新槽位的旧 24 条视频包平滑回退 `drinking-tea.mov` / `click-wave.mov`。

## 2. 实际改动

- **纯值类型引擎、手账与双语文案（`MikoPetCore`）**：
  - 新增 `Sources/MikoPetCore/BreakReminderEngine.swift`（`BreakReminderConfig`、`BreakReminderPhase`、`BreakPromptState`、`BreakReminderContext`、`BreakReminderEffect`、`BreakReminderEngine`）。
  - 更新 `Sources/MikoPetCore/CompanionJournal.swift`（新增向后兼容匿名计数 `breaksTaken`）、`PetStateName.swift`、`PetStateController.swift`（独立 `BreakOverlay` 覆盖层，受 P1 鼠标互动与 P3 强状态抢占）与 `Localization.swift`。
- **视频槽位、导演与预览（`MikoVideoCore` / `MikoVideo`）**：
  - 更新 `Sources/MikoVideoCore/{VideoPackManifest,VideoDirectorEngine,VideoSpeechBubble,VideoPreviewEngine}.swift` 与 `Sources/MikoVideo/{VideoPackLibrary,VideoPetView}.swift`：新增 `.remindWater` / `.remindStand` 单次槽位、自然倍速（原速/灵动 `1.0×`、轻快 `1.15×`）、旧包回退、批导命名别名与 `unload` 禁用隐式图层动画。
- **AppKit 运行时、设置页与偏好（`MikoPet`）**：
  - 新增 `Sources/MikoPet/BreakReminderPanel.swift`（`ContinuousClockSource`、`SystemIdleReader`、`BreakReminderPlacement` 与无焦点 `BreakReminderPanel`）。
  - 更新 `Sources/MikoPet/{MikoPetApp,OrcaWindowTracker,PetPreferences,SettingsView,VideoCommands}.swift`：接入息屏监听、单一截止点定时器、菜单栏青点提示与快捷操作项、吸附探头/退回协调、拖拽平滑重定位、偏好持久化及设置侧栏「休息提醒」页（含「立即试演提醒」）。
- **内置视频包、提示词与单测**：
  - 通过 Google Flow（Omni 1.2 Flash · 720p · 6 秒 · 无声 · 锁死 `miko-reference-16x9-magenta.png` 首尾帧）出片并经 `--ingest-video --strict-quality` 入库 `Assets/VideoPack/clips/{remind-water,remind-stand}.mov`（`remind-water` 内部洋红残岛 `0`、裁切 `0`、`loopSeamMAE 0.91`；`remind-stand` 内部残岛最大 `4 px`、裁切 `0`），更新 `Assets/VideoPack/manifest.json`（26 条）。
  - 更新 `docs/miko-video-prompts.md`、`README.md` 与 `Tests/MikoPetTests/{BreakReminderTests,VideoPreviewTests,VideoPackTransactionTests}.swift`。

## 3. 验证与独立复核记录

- **Claude 独立只读复核闭环（`claude-vm`，`claude-opus-5-5 / high`）**：
  - **Round 1（`BLOCKED`）**：检出 1 项阻断（`.menuBarOnly` 与 120 秒收起后的 `.quietBadge` 在菜单栏图标无可见变化且跳过了提示音）及若干边界观察（提醒展示中短时锁屏重置满周期、吸附隐藏与到期竞态残留面板、真提醒上叠加试演隐藏原卡片、拖拽期间重复重建卡片视图）。
  - **Round 2 修复与定向复验（`BLOCKED`）**：上述 5 项全部通过；复验捕获 1 处 Round 2 引入的回归——`retreatBreakPeekIfNeeded()` 无条件清空 `breakOverlay`，导致主宠正常可见时点确认后下一次 Orca 轮询截断 `cheer.mov`。
  - **Round 3 修复与定向复验（`PASS`）**：Hydrogen 修正 `retreatBreakPeekIfNeeded()` 与 `reconcileBreakPresentationAfterPlacementChange()` 保护条件并补齐 `confirmCelebrateSurvivesOrcaPollAndSyncUntilClipCompletes()` 回归单测；Claude 复核全部 11 处调用点与新单测，签发 `PASS`，无剩余阻断。
- **最终交付必检（macOS 本机实跑原始结果）**：
  - `swift test -Xswiftc -warnings-as-errors` → `RAN-PASS`：**245 tests in 28 suites passed**（零源码警告）
  - `bash Scripts/build_app.sh --release` → `RAN-PASS`：成功构建并签名 `dist/MikoPet.app`（`MikoPet Local Dev`）
  - `plutil -lint dist/MikoPet.app/Contents/Info.plist` → `RAN-PASS`：`OK`
  - `codesign --verify --deep --strict dist/MikoPet.app` → `RAN-PASS`（exit 0）
  - `dist/MikoPet.app/Contents/MacOS/MikoPet --verify-video-pack dist/MikoPet.app/Contents/Resources/VideoPack` → `RAN-PASS`：**26 条** 512×512 `hasAlpha: true` 全部通过，`errors: {}`
- **未在 CI/无头环境验证项**：实机点击悬浮卡片首击无焦点触发与系统提示音听感待你在本机打开 `dist/MikoPet.app` 实测确认。

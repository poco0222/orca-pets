# M4 · 可选键盘敲击节奏同步与辅助功能增强（L1 / L2）变更记录

- **日期**：2026-12-02
- **仓库**：`/Users/poco/Projects/orca-pets`
- **基线**：`HEAD f9c33a3`（在 M1 + M2 + M3 工作区基础上继续迭代，未自动 `git commit`）
- **被验产物**：`dist/MikoPet.app`（release 构建、ad-hoc 签名并严格验签，`arm64` UUID `1E23702E-8E3F-3FEB-BC9A-0D8DF626DF0D`）

## 1. 目标与范围边界

### 目标（源自交接文档第 4.1、5、6 节 M4 定义与 `README.md` 已确认 v1 决策）
1. **L0 零权限守恒与默认零调用短路**：`isKeyboardSyncEnabled`（L1）与 `isAccessibilityTrackingEnabled`（L2）各自独立持久化且默认关闭（`false`）。关闭项在冷启动、菜单打开、前后台切换、休眠/唤醒与重复几何 tick 中对系统权限 preflight、安全输入检查、事件监听与辅助功能 API 均为 **0 调用**；未授权或运行期撤权时优雅降级至 L0，不崩溃、不死循环重试、不重复弹窗。
2. **L1 · 可选键盘敲击节奏同步（Input Monitoring）**：
   - 使用 `.cgSessionEventTap` + `.headInsertEventTap` + `.listenOnly` 仅监听 `.keyDown`，回调只分辨事件类型并向主线程转发无载荷 `Void` 节拍，绝不读取、存储或上报字符、keycode、修饰键、autorepeat 或事件时间戳。
   - 仅在 Orca（`com.stablyai.orca`）为前台应用且面板可见、非隐藏、非预览、非锁屏、非休眠且非安全输入时挂载监听，消费节拍前二次校验前台 PID、代次与安全输入状态。
   - 主线程通过 `IsSecureEventInputEnabled()` 配合仅在合资格期间运行的 1 秒轻量观察，在无按键事件下也能自动发现进入/退出安全输入与运行期撤权；进入安全输入立即撤 tap 并重置打字态，退出后自动复挂。
   - `tapDisabledByTimeout` 离开回调复核资格后单会话至多恢复 1 次，再次超时进入 `Unavailable` 等待显式重试，且切离 Orca（如跳转系统设置）期间保留 `Unavailable` 状态及恢复/路径提示；`tapDisabledByUserInput` 停用并按安全输入/权限状态归类。
   - 纯值 `TypingRhythmEngine` 驱动 `running` 行：首击或静置后首击直落 Frame 1，80ms 视觉节流仍刷新最后活跃时间，停手 350ms 落 Frame 0 准备姿，停手 1800ms 退出打字态；800ms 内 5 次被接受视觉拍穿插 Frame 5 专注姿态并重新武装（不黏帧）。
   - 优先级 `dragging > clicking/doubleClicking > hovering > typing > baseState`；打字期间复用右上角共存角标展示 `waiting (?)` / `failed (!)` / `review (★)`，`running` 与 `idle` 不叠加冗余角标，鼠标互动仍保留原有 `running` 角标；敲键盘不自动确认实时 `failed`；打字态停止普通 `frameTimer`，退出后无论基础态是否同为 `running` 均立即恢复清单帧时钟，鼠标互动结束仅恢复未过期打字姿。
3. **L2 · 可选辅助功能窗口增强（Accessibility / `AXUIElement`）**：
   - 仅在 `dockToOrca` 且已授权、未隐藏、未锁屏、未休眠、Orca 前台非隐藏时启用（不以面板已显示阻塞观测）；`alwaysOnDesktop` 模式下零 observer、零 AX 探查、零 `CGWindowListCopyWindowInfo`。
   - 单 PID 至多 1 个主 RunLoop `AXObserver`（容忍 Electron 部分通知不支持）；异步探查运行在专用串行队列，对 app 与 window 句柄均设 0.15s 短 messaging timeout，物理探查最大并发度 1，通知风暴合并为至多 1 次待发重探，连续失败按 1s → 2s → 4s → 8s → 10s 指数退避并回退 L0；绝不读取 `AXTitle`、`AXValue`、子树或写入 Electron AX 属性。
   - 同轮仅拉取一次 on-screen CG 窗口候选：AX 先试 `AXFocusedWindow` 再回退 `AXMainWindow`，校验同 PID、`AXWindow`、`AXStandardWindow`、非最小化、有限坐标与宽高 `>= 200×150`，在左上原点全局点坐标下按四边 `<= 2pt` 容差匹配可见 CG 候选；仅唯一匹配时采用该 CG 窗口并登记 `trackedWindowID` 供拖动跟随，0 匹配（无已锁定窗口）或 `>= 2` 歧义均回退前到后首个有效 CG 候选并将菜单状态同步为 `Active (Fallback to L0)`，无候选时隐藏。
   - 换 Space / 换 PID / 切出时清空 `lastOrcaWindowFrame` 与 AX 缓存；自动吸附与 `handleDragEnded` 统一选窗规则，拖拽期间目标窗口关闭或变更时不写入错位偏移且单次事件不重复枚举窗口；AX 通知回调不触发额外 CLI 立即轮询；补齐 `shouldPollGeometry` 的 `!isScreenLocked && !isSystemAsleep` 门控。
4. **菜单同步与授权引导**：状态栏与右键菜单共用 `populateMenu`，新增 `Optional Features` 子菜单，提供两项独立开关、实时状态（Off / Active / Standby / Secure Input / Permission Needed / Unavailable / Only in Dock to Orca / Active (Fallback to L0)）、仅在显式点击时触发的权限请求与系统设置跳转（单次操作不同时弹窗又跳设置）、Input Monitoring 重启生效说明及深链失败路径提示。

### 明确非目标
- 不自动修改用户 Keychain 或创建本地签名证书（继续沿用 `Scripts/setup_local_signing.sh` 手动可选脚本）。
- 不自动执行 `git commit` / `git push`。
- 不新增“全部应用键盘同步”作用域开关。
- 不修改 `Package.swift` 既有 CLT 测试宏插件路径 workaround。
- 真实人工授予/撤销 TCC 权限后的实机点检、固定签名双构建持久性与 30–60 分钟能耗观察留作交付后人工实机验收项。

## 2. 实际改动清单

- **核心层（`Sources/MikoPetCore/`）**
  - `TypingRhythmEngine.swift`（新增）：纯值键盘敲击节拍状态机（80ms 视觉节流、350ms 准备姿、1800ms 回落、800ms/5 拍爆发与重新武装、延迟定时器直达阶段）。
  - `EnhancementControllers.swift`（新增）：可注入驱动的 `@MainActor` `KeyboardSyncController`（L1 默认短路、Secure Input 1 秒观察与无按键恢复、单次超时恢复上限、跨失焦 `Unavailable` 保持、代次与前台 PID 二次校验）与 `AccessibilityTrackingController`（L2 默认短路、单 observer/单飞异步探查、通知合并、连续失败退避、CG 匹配回退状态与复探防闪回）。
  - `PetStateController.swift`（修改）：`PetPresentation` 增加可选 `manualFrameIndex`，在鼠标互动与基础态之间新增独立打字层并复用右上角共存角标规则。
  - `WindowPlacement.swift`（修改）：新增 `SelectedOrcaWindow`、`isValidOrcaWindowFrame(_:)` 与 `selectOrcaWindow(...)`（AX 矩形 `<= 2pt` 唯一匹配、区分 0 匹配拖动跟随与多窗歧义 L0 回退、单次坐标转换）。
- **AppKit 应用层（`Sources/MikoPet/`）**
  - `PrivacyPermissions.swift`（新增）：`CGPreflightListenEventAccess` / `CGRequestListenEventAccess` / `IsSecureEventInputEnabled` / `AXIsProcessTrusted` / `AXIsProcessTrustedWithOptions` 封装与系统设置深链（失败回退打开系统设置并返回深链结果供菜单展示路径提示）。
  - `KeyboardRhythmMonitor.swift`（新增）：`.listenOnly` `CGEventTap` 驱动（C 回调零事件载荷读取、仅转发 `Void`、安全停用与释放顺序）及 1 秒主 RunLoop 安全输入观察定时器。
  - `OrcaAccessibilityTracker.swift`（新增）：专用串行队列 + 0.15s messaging timeout 的 `AXUIElement` 焦点/主窗几何探查与单 PID 主 RunLoop `AXObserver`（绝不读标题/文本值/子树或写属性）。
  - `PetPreferences.swift`（修改）：新增 `isKeyboardSyncEnabled` 与 `isAccessibilityTrackingEnabled`（默认均 `false`）。
  - `OrcaWindowTracker.swift`（修改）：区分 `OrcaTrackerChangeReason`（含 `.spaceChanged`）、新增 `currentFrontmostApplicationPID()` 与 `currentOrcaResolution(...)`。
  - `MikoPetApp.swift`（修改）：接入 L1/L2 控制器、单一定时器驱动的打字节奏与 `frameTimer` 交接、Space 切换与拖拽失目标单次枚举收敛、拖拽目标变更保护、锁屏/休眠几何门控，以及同步的 `Optional Features` 子菜单与权限引导动作。
- **测试与文档**
  - `Tests/MikoPetTests/TypingRhythmEngineTests.swift`（新增）、`EnhancementControllersTests.swift`（新增）、`PetStateControllerTests.swift`（修改）、`WindowPlacementTests.swift`（修改）：新增 22 项测试（全量 8 个套件共 66 项）。
  - `README.md` 与 `docs/changes/m4-keyboard-and-accessibility.md`：更新 M4 功能、菜单、隐私与签名说明及本变更记录。

## 3. 验证与独立复核记录

### 自动化测试、构建、符号隐私审计与冷启动冒烟
- `swift test`：**66 / 66 项测试全部通过**（8 个测试套件，1.568s）。
- `swift build -Xswiftc -warnings-as-errors`：**0 Swift 源码警告**（仅本机 CLT 既有链接搜索路径提示）。
- `bash Scripts/build_app.sh`：release 编译、打包 `dist/MikoPet.app` 及 `codesign --verify --deep --strict` 通过，`arm64` UUID `1E23702E-8E3F-3FEB-BC9A-0D8DF626DF0D` 与 `.build/release/MikoPet` 一致。
- 隐私符号审计：`nm -u dist/MikoPet.app/Contents/MacOS/MikoPet` 零命中 `CGEventGet*` / `CGEventKeyboard*` / `ScreenCapture` / `AXUIElementSetAttribute*` / `kAXTitle` / `kAXValue` / `kAXChildren`；仅含预期的可选 L1/L2 权限与最小只读几何/监听符号。
- 隔离冷启动冒烟（`cwd=/`、清空 `ORCA_*`、临时参数覆盖偏好不写盘）：
  - `L0-default-desktop`：`alive=True`、`stdout=0`、`stderr=0`、`max_children=1`、不抢前台焦点、`windows=1`、`layers=[3]`；
  - `L1L2-enabled-ungranted-paused`：`alive=True`、`stdout=0`、`stderr=0`、`max_children=0`、无弹窗平稳降级 L0；
  - `L2-enabled-ungranted-dock`：`alive=True`、`stdout=0`、`stderr=0`、`max_children=0`、非前台自动隐藏；
  - `defaults read com.poco.miko-pet` 无污染。

### 独立复核（Neon + Astra 全新只读双审 + 1 轮互评替代 Opus 5.5）
- **替代说明**：默认复核方 Opus 5.5 在本轮联合 Shape 启动时实测触发第三方配额上限（119h+），按开发流程切换为全新只读 **Neon**（`gemini-4-neon-xhigh`）与 **Astra**（`gpt-6.2-astra` `xhigh`）并行独立双审 + 1 轮交叉核对，并由 Astra 完成全部修复项的只读定向复验。
- **已闭合问题（全部 4 项均修复、补充回归测试并经 Astra 定向复验闭合）**：
  1. **[A1] 多窗同矩形歧义时旧 `trackedWindowID` 覆盖 L0 回退**（`Sources/MikoPetCore/WindowPlacement.swift`）：区分 `ambiguousAXMatch` 与 0 匹配，歧义时直接回退前到后首个有效 CG 候选且 `usedAccessibilityMatch == false`，0 匹配拖动时保留 `trackedWindowID` 跟随。定向复验确认 `[1, 3, 2]` 歧义选 1 且 `AX=false`，40pt 拖动位移仍跟随 2。
  2. **[A2] L0 回退选窗后菜单仍显示 `Active`**（`Sources/MikoPetCore/EnhancementControllers.swift`）：`AccessibilityTrackingController` 记录 `lastCGMatchFailed`，`recordMatchedWindowID(nil, forPID:)` 时立即切至 `.fallbackL0`，并在 2.5s 周期复探返回相同未匹配矩形时保持 `.fallbackL0` 不闪回 `.active`，重新唯一匹配后恢复 `.active`。定向复验确认 2.5s / 5s 两次复探状态零闪回。
  3. **[N1] L1 进入 `Unavailable` 后切离 Orca（含点击打开系统设置）状态被改写为 `Standby` 并提前清除深链失败路径提示**（`Sources/MikoPetCore/EnhancementControllers.swift`）：将 `guard !unavailable` 移至 `verifyPermission()` 之后、`verifyForeground()` 之前，失焦与菜单刷新维持 `.unavailable` 完整保留恢复入口、重启提示与失败路径，显式重试转 `.standby`/`.active`，撤权转 `.permissionNeeded`。定向复验完整重放确认通过。
  4. **[A3] Space 切换与拖拽失目标松手同事件二次枚举 CG 窗口**（`Sources/MikoPet/MikoPetApp.swift`）：Space 切换将 `noteSpaceChanged()` 纳入 `isRefreshingPlacement` 保护内，拖拽失目标分支通过 `precomputedDockResolution` 复用已拉取候选。定向复验确认三种场景（Space 切换、失目标尚有窗 1、全窗关闭）均仅访问一次候选列表、0 次错位偏移写入、0 次额外立即 CLI 轮询。
- **保留的非阻断观察项（不纳入本轮扩项）**：
  - `AXObserver` 通知到达清空旧缓存至异步探查回包前的数毫秒窗口会短时按 L0 前台 CG 候选定位；未实测到可见闪动，留作实机观察。
- **待人工实机点检项**：
  - 在干净权限状态下真实拒绝、单独授予并撤销 Input Monitoring 与 Accessibility 权限（保持录屏权限始终关闭），验证授权引导、系统设置深链跳转、重启生效及无权限优雅降级；
  - 实机测试 Orca 与其他应用间切换打字、持续长按、同前台进入/退出密码框（Secure Input）及首个普通按键、锁屏/唤醒，以及 Electron 多窗/Sheet/最小化/关闭重开/原生全屏 Space/负坐标混合缩放多屏与拖动；
  - 使用本地自签名证书（`Scripts/setup_local_signing.sh`）固定签名身份连续两次不同构建打包，验证 TCC 授权持久性，并做 30–60 分钟前台资源能耗观察。

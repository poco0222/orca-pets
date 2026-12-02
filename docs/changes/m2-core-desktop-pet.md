# M2 · 零权限核心桌宠（L0）变更记录

- **日期**：2026-12-02
- **仓库**：`/Users/poco/Projects/orca-pets`
- **基线**：`HEAD f9c33a3`（M1 工作区基础上继续迭代，未自动 `git commit`）
- **被验产物**：`dist/MikoPet.app`（release 构建、ad-hoc 签名并严格验签）

## 1. 目标与范围边界

### 目标（源自交接文档第 6 节 M2 与 `README.md` 已确认 v1 决策）
1. **透明无焦点悬浮窗**：无标题栏 `.nonactivatingPanel` 悬浮 `NSPanel`，点击/拖拽不抢夺 Orca 或其他前台应用键盘焦点；`CALayer` 最近邻插值、禁用帧切换隐式淡入淡出、去掉强制 1.2s 上下浮动。
2. **9 态逐帧播放器**：覆盖 `Assets/miko-animations.json` 全部 9 态，严格按每帧 `frameDurationsMs` 单次调度下一帧，区分循环态与一次性动作态。
3. **鼠标真交互与重要状态共存角标**：单击（`waving`）、双击（`jumping`）、悬停（带冷却并在移出后平滑结束）、左键 4pt 阈值拖拽奔跑（`running-left` / `running-right` 方向迟滞防抖）、右键 / Control+点击上下文菜单；在 `waiting` / `failed` / `review` / `running` 基础态上互动时，右上角自动叠加轻量状态角标（`?` / `!` / `★` / `⋯`）。
4. **L0 零权限展示与 Orca 窗口基础吸附**：默认**全桌面常驻**（`alwaysOnDesktop`），支持切换**仅 Orca 前台吸附并自动隐藏**（`dockToOrca`）；仅使用 `NSWorkspace` 与 `CGWindowListCopyWindowInfo(.optionOnScreenOnly)`，不链接也不请求录屏、辅助功能、输入监控任何隐私权限，绝不拉起未运行的 Orca。
5. **菜单栏与右键菜单同步**：显示/隐藏、展示模式切换、位置重置、4 档尺寸缩放（96 / 128 / 192 / 256 pt）、9 态预览、退出。

### 明确非目标
- M3：`orca worktree ps` 代理状态单飞轮询与全局/聚焦工作区作用域切换。
- M4：L1 输入监控键盘节奏同步与 L2 辅助功能 `AXUIElement` 监听。
- 本地钥匙串签名证书创建及 `Package.swift` 既有 CLT 插件路径观察项。

## 2. 实际改动清单

- **核心层（`Sources/MikoPetCore/`）**
  - `SpriteAnimator.swift`：纯值类型 9 态逐帧调度状态机，精确返回当前帧时长并在一次性动画结束时停在末帧。
  - `PetStateController.swift`：鼠标交互状态机（单击、双击、4pt 阈值拖拽与 2pt 方向迟滞、悬停冷却与移出收口）及状态共存角标 `PetBadge` 解析。
  - `WindowPlacement.swift`：CoreGraphics→AppKit 多屏坐标换算（基准为主屏高度）、Orca 窗口 z-order 过滤、`alwaysOnDesktop` 拔屏回收、`dockToOrca` 吸附/自动隐藏与跨屏夹紧（按 `screensHaveSeparateSpaces` 区分共用空间与独立空间，共用空间仅在与 Orca 窗口存在正面积交集的屏幕间选屏，原生全屏用全屏边界、普通窗口避让 Dock）。
- **AppKit 应用层（`Sources/MikoPet/`）**
  - `SpriteSheet.swift`：一次性通过 `ImageIO` 解码并校验 `3072×4608` 精灵图，按清单零拷贝裁剪 9 态全部帧。
  - `PetPanel.swift`：`PetPanel`（`.nonactivatingPanel`、`canBecomeKey/Main == false`、`level = .floating`）与 `PetContentView`（最近邻渲染、禁用隐式动画、`acceptsFirstMouse = true`、右上角缓存式角标图层、全套鼠标与右键事件）。
  - `OrcaWindowTracker.swift`：L0 零权限 Orca 前台与应用/空间/屏幕变化监听，仅在 `dockToOrca` 且 Orca 在前台时开启 250ms 跟随刷新。
  - `PetPreferences.swift`：`UserDefaults` 持久化展示模式、尺寸档位、桌面位置与吸附相对偏移。
  - `MikoPetApp.swift`：串联菜单栏图标、同步右键菜单、帧定时器生命周期（隐藏即停）、拖拽与吸附统一夹紧。
- **测试与文档**
  - `Tests/MikoPetTests/SpriteAnimatorTests.swift`、`PetStateControllerTests.swift`、`WindowPlacementTests.swift`（新增 13 项测试，连同 M1 原 6 项共 19 项）。
  - `README.md`：更新 M2 功能说明、命令与交互/唤醒细节。

## 3. 验证与独立复核记录

### 自动化测试、构建与冷启动冒烟
- `swift test`：**19 / 19 项测试全部通过**（4 个测试套件，0 源码编译警告）。
- `bash Scripts/build_app.sh`：release 编译、打包 `dist/MikoPet.app` 及 `codesign --verify --deep --strict` 通过。
- 零隐私权限边界：`nm -u dist/MikoPet.app/Contents/MacOS/MikoPet` 零命中 `AXIsProcessTrusted` / `AXUIElement` / `CGEventTap` / `CGRequestListenEvent` / `CGRequestScreenCapture` / `IOHIDRequestAccess`。
- 独立冷启动冒烟（`cwd=/`，清空 `ORCA_*`）：
  - `alwaysOnDesktop`：`.accessory` 后台常驻、不抢前台焦点、`layer=3` 精确落于主屏右下 `(2408, 1296, 128, 128)`（CG 坐标）、`stderr` 为空、静置 CPU `0.0%`、RSS 约 99 MB。
  - `dockToOrca`：前台非 Orca 时 `onScreenWindows=0`（自动隐藏）。

### 独立复核（Neon + Astra 双审替代 Opus 5.5）
- **替代说明**：默认 Opus 5.5 只读会话触发第三方配额上限，按开发流程自动切换为全新只读 **Neon**（`gemini-4-neon-xhigh`）与 **Astra**（`gpt-6.2-astra` `xhigh`）并行独立双审 + 1 轮交叉核对。
- **已闭合阻断项**：
  1. **跨屏 Orca 窗口吸附偏差（484 pt）与 `dockToOrca` 拖拽夹紧不一致**：修复为 `WindowPlacement.clampDockedOrigin` 统一驱动拖拽与吸附刷新，并按 `NSScreen.screensHaveSeparateSpaces` 区分共用空间与独立空间；在第一轮定向复验后进一步补齐高低错位副屏与零宽贴边场景（共用空间限定正面积交集屏幕）。Astra 二次定向复验确认 `(-1000,500,1500,800)` 共用/独立空间分别落 `(356,516)` / `(-128,516)`，高低错位 `(-930,100,900,800)` 落 `(-174,360)`，零宽贴边 `(-900,100,900,800)` 落 `(-144,360)`，拖拽/松手/刷新位置完全一致，新 `.app` 签名与零隐私符号均通过。
- **已确认的产品口径决定**：
  - **双击 `jumping` 末帧 6 秒静立停顿**：精灵图实测 `jumping[5]` 与 `idle[0]` 像素完全一致（原 `.codex-pet` 为悬停循环防连跳拼接的 6000ms 停顿）。当前实现中，`SpriteAnimator`、`Preview State -> jumping` 与持续悬停均完整播放 6 帧（7110ms）；双击在 1110ms 播完前 5 帧落地到达 `jumping[5]` 时无缝切回基础态，避免在 `waiting`/`failed` 等状态下僵站 6 秒。**用户已确认保持现状**。
- **待人工实机点检项**（未通过模拟点击自动操作桌面）：
  - 真实桌面单击/双击/悬停/拖拽/右键是否完全不抢 Orca 键盘焦点；
  - 切入 `Dock to Orca` 后前台 Orca 多窗口切换、最小化、原生全屏 Space 与外接显示器热插拔的视觉表现。

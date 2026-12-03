# MikoPet (orca-pets)

MikoPet 是一个面向 Orca 的原生 macOS（Swift / AppKit）桌面宠物应用。当前已完成 **M1（资产归档与工程骨架）**、**M2（零权限核心桌宠 L0）**、**M3（Orca 代理状态联动）**、**M4（可选键盘节奏同步与辅助功能增强 L1 / L2）**、**M5（方案 C 高清角色重塑与 18 态桌宠升级）**、**M6（18 态全量 30 帧升级与分状态按需加载）**、**M7（OpenBone 全 18 态动作重制与物理/过渡联动）** 以及 **原生 macOS 侧栏设置窗口与精简菜单升级**。

## 已完成里程碑

### 原生 macOS 侧栏设置窗口与精简菜单

- **原生侧栏设置窗口**（`Sources/MikoPet/SettingsWindowController.swift`、`Sources/MikoPet/SettingsView.swift`、`Sources/MikoPetCore/SettingsPresentation.swift`、`Sources/MikoPetCore/Localization.swift`）：
  - 以固定内容区（`660 × 500 pt`，小屏自动收敛）的无最小化原生 `NSWindow` + `NSSplitViewController` 半透明侧栏 + 四页原生 SwiftUI Grouped `Form`（**常规外观**、**Orca 联动**、**隐私与增强**、**动作预览**）承载全部配置、权限引导与动作预览，全部控件跟随 macOS 系统强调色。
  - **吸附模式窗旁临时展示**：在 `Dock to Orca` 模式下打开设置窗口（且未手动隐藏/锁屏/休眠）时，真实 `PetPanel` 自动临时展示于设置窗口旁，移动设置窗口时轻量跟随；临时展示绝不写入保存坐标、禁止拖拽、不触发额外 CLI/L1/L2/250 ms 轮询及闲置陪伴计时，窗口失焦、切 Space 或关闭即刻恢复。
  - **动作预览与关窗恢复**：仅展示当前清单实际声明的状态（兼容 v1 9 态与 v3 18 态），按「工作与状态 / 互动反馈 / 日常陪伴」三组网格点击即播、窗口不关闭；支持应用内 `⌘W` / `⌘,` / `⌘Q` 与 `Esc` 结束预览，真正关闭设置窗口时自动结束预览并释放窗口视图与订阅（零后台轮询）。
- **精简菜单**（`Sources/MikoPet/MikoPetApp.swift`）：
  - 状态栏左键菜单与宠物右键菜单统一瘦身为高频操作入口（只读状态头、预览态置顶「结束预览」、「设置… (`⌘,`)」、显示/隐藏、暂停/恢复 Orca 同步、重置位置与退出），移除原有 4 组嵌套子菜单且打开菜单不再触发权限检查。

### M7 · OpenBone 全 18 态动作重制与物理/过渡联动

- **OpenBone 骨骼工程与全 18 态重导资产**（`Art/*.obone`、`Art/Export/`、`Art/README.md`、`Assets/states/*.heic`、`Assets/miko-animations.json`、`Assets/miko-fox-animated.png`）：
  - 全部 18 个状态的动作帧统一改由 5 个 OpenBone 骨骼工程（`Miko-Jump.obone`、`Miko-Idle-Work.obone`、`Miko-Walk-Carry.obone`、`Miko-Standing.obone`、`Miko-Rest.obone`）制作并经 `Art/Export/export.py` 导出为 `2304×1920`（6×5 @ `384×384`）透明 HEIC 分态图集（18 态合计约 41 MB）与 `idle` 透明 APNG；移除已不再使用的早期资产生成脚本（`merge_miko_assets.swift`、`build_miko_spritesheet.swift`、`build_miko_30fps_assets.swift`）。
- **物理驱动运动、分段入场/收势与头部悬停命中**（`Sources/MikoMotion/`、`Sources/MikoPetCore/AnimationManifest.swift`、`Sources/MikoPetCore/DragGrip.swift`、`Sources/MikoPetCore/SpriteAnimator.swift`、`Sources/MikoPet/PetPanel.swift`、`Sources/MikoPet/MikoPetApp.swift`）：
  - 新增 `MikoMotion` C 运动模块与 `DragGrip` 抓点补偿：`running-left` / `running-right` 拆分为 0–23 格步伐与 24–29 格边缘转身，按窗口横移距离选帧并对齐支撑脚像素；`dragged` 改为以第 14 格为中立悬停位的阻尼弹簧摆动，结合清单 `dragGripOffsets` / `dragPickupOffsets` 反向补偿光标抓点，静止悬停时零多余帧唤醒。
  - 扩展清单语义字段与 `SpriteAnimator` 过渡：`idle` 支持按呼吸节奏穿插轻眨眼（`idleBlinkStartFrame`）；`running` 支持 24–29 格可逆坐下/起身（`workEntryStartFrame`）与敲键回弹（`typingRecoilFrames`）；`waiting` / `review` / `failed` 首拍承接当前敲键姿态并支持被鼠标互动遮挡后的断点续播；`petted` / `peeking` / `sitting` / `drinking` 区分一次性入场段与循环段（`loopStartFrame`），回待机时平滑倒放收势（`drinking` 先落杯收杯再起身）；`sleeping` 同样区分入睡入场段与呼吸循环段，熟睡中单击经 `startled` 惊醒起身。
  - `PetContentView` 启用透明通道采样与分姿态头部区域命中，`petted` 仅响应头部悬停（移到衣服或透明区即结束）；熟睡期间悬停不抢占单击惊醒起身（`startled`）。

### M6 · 18 态全量 30 帧升级与分状态按需加载

- **18 态 × 30 帧高清透明分态资产**（`Assets/states/*.heic`、`Assets/miko-animations.json`；原 `Scripts/build_miko_30fps_assets.swift` 已在 M7 移除）：
  - 全部 18 个状态由 4–6 帧升级为 **每态 30 帧（共 540 帧）**：采用 B2 管线先绘制 15 张连贯加密关键帧，再经 macOS 原生 Apple Silicon `VideoToolbox`（`VTOpticalFlowConfiguration` + `VTFrameRateConversionConfiguration`）共享运动场双通道（RGB + Alpha 遮罩）与防重影护栏做小步长 `2×` 补帧。
  - 清单升级至 schema `v3`（完整向后兼容 `v1` / `v2` 单表清单），按状态拆分存储为 `Assets/states/<state>.heic`（`2304×1920`，6×5 @ `384×384` 直通 RGBA8 透明 HEIC，18 态合计仅 `22 MB`），并移除旧版单张大图 `miko-spritesheet.png`；`miko-fox-animated.png` 同步更新为 30 帧透明 `idle` APNG。
- **按需解码 LRU 缓存、30 FPS 无漂移帧时钟与语义解耦**（`Sources/MikoPetCore/AnimationManifest.swift`、`Sources/MikoPetCore/SpriteAnimator.swift`、`Sources/MikoPetCore/PetStateController.swift`、`Sources/MikoPet/SpriteSheet.swift`、`Sources/MikoPet/MikoPetApp.swift`、`Scripts/build_app.sh`）：
  - `SpriteSheet` 改为启动仅解码 `idle`，按需解码其余状态并采用 4 态有界 LRU 缓存（峰值解码缓存上限约 `67.5 MiB`，较旧版 6 帧全表更省内存），启动后后台预热 `petted` / `waving` / `dragged` 避免首次互动卡顿。
  - 引入单调截止点帧时钟 `FrameClock`，在 30 FPS（`34–44ms`）播放期消除定时器抖动漂移，并在唤醒/取消隐藏时夹紧陈旧延迟防止跳帧爆发，同时严格保持隐藏、锁屏、休眠、手动敲键和一次性动作停末帧时的零唤醒。
  - 通过清单 `typingPoseFrames` 与 `landingHoldFrameIndex` 解耦 `TypingRhythmEngine` 固定帧索引和 `jumping` 落地停留帧判定，兼容 6 帧旧清单与 30 帧新清单；`build_app.sh` 升级为暂存组装并全态校验 v2 / v3 资产与严格验签。

### M5 · 方案 C 高清角色重塑与 18 态桌宠升级

- **全新方案 C 软糯治愈桌宠资产**（`Assets/`；原 `Scripts/build_miko_spritesheet.swift` 已在 M7 移除）：
  - 全面告别早期侧边栏低分辨率像素风，升级为约 2.2 头身暖可可描边赛璐璐高清 Q 版插画，统一双侧薄荷丝带、帽兜、左胸金星徽章、爪印笔记本与蓬松狐尾设定。
  - `miko-spritesheet.png` 升级为 `3072×9216`（6 列 × 18 行，每帧 `512×512` 透明直通 RGBA8，经封闭背景空隙剔除与边缘去晕染处理，深浅壁纸均无白边）。
  - `miko-animations.json` 升级至 schema `v2`，声明 `renderingMode: "smooth"`，保留原有 9 个标准状态键兼容并新增 9 个桌宠专属态（共 18 态）：`dragged`、`petted`、`sleeping`、`startled`、`stretching`、`drinking`、`listening`、`peeking`、`sitting`。
  - `miko-fox-animated.png` 同步更新为新版 `idle` 透明 APNG 参考动图。
- **高清平滑渲染与桌宠专属交互**（`Sources/MikoPet/PetPanel.swift`、`Sources/MikoPetCore/PetStateController.swift`、`Sources/MikoPetCore/IdleCompanionEngine.swift`、`Sources/MikoPet/MikoPetApp.swift`）：
  - `PetContentView` 按清单 `effectiveRenderingMode` 切换 `CALayer` 滤波（`v2` 启用 `.linear` / `.trilinear` 高清平滑渲染，兼容 `v1` `.nearest` 像素模式）。
  - 拖拽升级为被鼠标拎起悬空踢脚晃荡（`dragged`）；头部悬停触发摸头享受（`petted`，移出即时恢复）；长时间闲置自动抱尾打盹（`sleeping`，零多余定时器唤醒），单击熟睡中的 Miko 触发惊醒起身（`startled`）；持续工作结束后自动伸懒腰（`stretching`）。
  - 新增纯函数确定性闲置陪伴调度器 `IdleCompanionEngine`：在空闲可见期轮播托腮看你、捧杯喝热饮、哼歌摇摆、乖巧坐姿、伸懒腰等日常小剧场；仅在全桌面常驻模式穿插屏内夹紧的轻快散步（`running-right` / `running-left`），吸附 Orca 模式绝不漂移离窗；隐藏、锁屏、休眠与预览模式下零闲置定时器唤醒。
  - 状态栏与右键菜单的 `状态预览 / Preview State` 同步覆盖全部 18 态中英双语标签。

### M1 · 自包含 9 状态资产与工程骨架

- **自包含 9 状态资产**（`Assets/`）：
  - `miko-spritesheet.png`（`3072×4608`，6 列 × 9 行，每帧 `512×512`）
  - `miko-animations.json`（覆盖 `idle`、`running-right`、`running-left`、`jumping`、`waiting`、`running`、`review`、`waving`、`failed` 9 个标准状态）
  - `miko-fox-animated.png`（参考动图）
- **SwiftPM 与 `.app` 骨架**：
  - `MikoPetCore`：动画清单 `Codable` 模型、9 状态强校验逻辑、`.app` Bundle / 开发期仓库目录资产解析器（零外部硬编码路径）。
  - `Scripts/build_app.sh` / `Scripts/setup_local_signing.sh`：打包 `dist/MikoPet.app` 与可选本地代码签名辅助脚本。

### M2 · 零权限核心桌宠（L0）

- **透明无焦点悬浮窗**（`Sources/MikoPet/PetPanel.swift`）：无标题栏 `.nonactivatingPanel` 悬浮 `NSPanel`，点击/拖拽不抢夺 Orca 或其他应用的键盘焦点；`CALayer` 最近邻插值渲染、禁用帧切换隐式淡入淡出、无强制上下浮动；隐藏时暂停动画帧定时器，在全桌面常驻或 Orca 非前台时零轮询唤醒（仅 `Dock to Orca` 且 Orca 在前台时每 250ms 跟踪窗口几何变化）。
- **9 态逐帧播放器**（`Sources/MikoPetCore/SpriteAnimator.swift`、`Sources/MikoPet/SpriteSheet.swift`）：启动时一次性校验并裁剪 9 态全部帧，严格按每帧独立 `frameDurationsMs` 调度下一帧，区分循环态与一次性动作态。
- **完整鼠标交互与状态共存角标**（`Sources/MikoPetCore/PetStateController.swift`）：
  - 单击挥手（`waving`）、双击跳跃（`jumping`，播完前 5 帧跳跃动作到达与 `idle[0]` 相同的 6 秒静立末帧时无缝回落基础态；完整 6 帧可通过 `Preview State -> jumping` 或持续悬停查看）、头部悬停摸头（移到衣服或窗口外即结束）、左键 4pt 阈值拖拽奔跑（`running-left` / `running-right` 方向迟滞防抖）、右键 / Control+点击上下文菜单。
  - 当基础状态为 `waiting` / `failed` / `review` / `running` 且触发鼠标互动时，右上角自动显示轻量叠加角标（`?` / `!` / `★` / `⋯`），让互动反馈与重要状态同时可见。
- **L0 零权限展示与 Orca 窗口吸附**（`Sources/MikoPetCore/WindowPlacement.swift`、`Sources/MikoPet/OrcaWindowTracker.swift`）：
  - 默认 **全桌面常驻（`Always on Desktop`）**，支持多屏坐标夹紧、位置持久化与拔屏自动回收。
  - 可在菜单栏或右键菜单切换 **仅 Orca 前台吸附（`Dock to Orca (Auto-Hide)`）**：仅使用 `NSWorkspace` 与 `CGWindowListCopyWindowInfo(.optionOnScreenOnly)`（零录屏/辅助功能/输入监控权限，绝不拉起未运行的 Orca），精准完成多屏 CoreGraphics→AppKit 坐标换算、吸附前台 Orca 窗口右下角，并在 Orca 非前台、最小化、关闭窗口或切 Space 时自动隐藏。
- **菜单栏与右键菜单同步**：支持显示/隐藏、展示模式切换、位置重置、4 档尺寸缩放（96 / 128 / 192 / 256 pt）、9 态预览与退出。

### M3 · Orca 代理状态联动

- **严格白名单 CLI 解析与隐私隔离**（`Sources/MikoPetCore/OrcaAgentState.swift`）：
  - 仅调用 `<orcaBin> worktree ps --environment local --json`（优先解析运行中 Orca 应用内 CLI，回退 `/Applications/Orca.app/Contents/Resources/bin/orca`；不传 `--since`，不依赖 `--worktree active/current`），子进程固定工作目录 `/`、清理全部 `ORCA_*` / `NODE_OPTIONS` / `NODE_REPL_EXTERNAL_MODULE` 环境变量、直接丢弃 `stderr` 并不记录原始输出载荷。
  - 仅白名单解码 `worktreeId`、`isActive`、`isArchived`、`unread`、`status`、`sidebarStatus` 与顶层 `agents` 的状态/结果/时间戳字段，绝不解码或留存 `prompt`、`toolInput`、`lastAssistantMessage`、`conversationName`、`preview`、`comment` 等敏感内容。
- **状态聚合、优先级与失败 7 秒边沿衰减**（`Sources/MikoPetCore/OrcaAgentState.swift`）：
  - 忽略已归档工作区，按 `waiting > 边沿 failed > running > review > idle` 映射；支持独立识别顶层 `working` 与主代理 `done/failure` 并存、仅在同一非归档工作区同时满足 `unread` 与成功完成证据时触发 `review`，排除 `monitoring` 误报。
  - 失败/中断按 `(worktreeId, paneKey)` 与稳定起始时间做边沿检测（忽略 `updatedAt` 抖动、禁止下标兜底），启动或暂停/锁屏/离线恢复后的首包仅建基线不误播历史失败；新失败通过独立定时器在 **7 秒**后自动回落，并支持单击/双击实时确认或在后续快照出现新工作时提前清除；支持截断分页（`truncated: true`）保基线与 `Live (Partial)` 状态提示。
- **单飞节流轮询与零额外权限生命周期**（`Sources/MikoPetCore/OrcaPolling.swift`、`Sources/MikoPet/OrcaWindowTracker.swift`）：
  - 严格单飞（并发度 ≤ 1）、并发限量读取 `stdout` 防止 64 KiB 管道死锁、超时/取消先 `SIGTERM` 宽限后 `SIGKILL` 回收、失败指数退避（上限 60 秒）与代次/PID 过滤。
  - Orca 未运行、手动暂停、隐藏、手动预览、锁屏/系统休眠（独立闭锁）或 `Dock to Orca` 非前台/无可见窗口时完全停止轮询（绝不拉起 Orca）；前台 2.5 秒轮询、`Always on Desktop` 后台运行退避至 15 秒，且桌面模式完全不调用 `CGWindowListCopyWindowInfo`。
- **菜单联动与实时/预览切换**（`Sources/MikoPet/MikoPetApp.swift`、`Sources/MikoPet/PetPreferences.swift`）：
  - 菜单栏与右键菜单同步提供状态头（Live / Live (Partial) / Syncing / Paused / Orca Offline / Preview）、作用域切换（`All Workspaces` 默认 / `Focused Workspace Only`）、独立持久化 `Pause/Resume Orca Sync` 及 `Preview State -> Live (Auto from Orca)` 切回入口。

### M4 · 可选键盘敲击节奏同步与辅助功能增强（L1 / L2）

- **默认关闭、零调用 L0 守恒**（`Sources/MikoPetCore/EnhancementControllers.swift`、`Sources/MikoPet/PetPreferences.swift`）：
  - L1（`Keyboard Rhythm Sync`）与 L2（`Enhanced Orca Tracking (AX)`）独立持久化且默认均关闭（`false`）。关闭状态下不执行任何权限 preflight、安全输入检查、事件监听或 `AXUIElement` / `AXObserver` 调用，未授权或运行期撤权时平稳降级回 L0。
- **L1 · 可选键盘敲击节奏同步**（`Sources/MikoPetCore/TypingRhythmEngine.swift`、`Sources/MikoPet/KeyboardRhythmMonitor.swift`）：
  - 仅在 Orca 为前台应用且面板可见、非隐藏、非预览、非锁屏、非休眠、非安全输入时挂载 `.listenOnly` `CGEventTap`（仅监听 `.keyDown`）；回调绝不读取字符、keycode、修饰键、autorepeat 或事件时间戳，仅转发无载荷敲击节拍。
  - 按敲击节拍驱动 `running` 行（80ms 视觉节流、停手 350ms 进准备姿、停手 1800ms 恢复基础态及普通清单时钟、800ms 内 5 拍高频连打穿插专注姿态并重新武装）；优先级低于鼠标交互、复用右上角共存角标展示 `waiting` / `failed` / `review`，敲键盘不误消实时 `failed`。
  - 通过主线程 `IsSecureEventInputEnabled()` 与轻量 1 秒观察自动容错密码框等安全输入并在退出安全输入后自动复挂；单会话超时至多恢复 1 次，异常停用时切离 Orca 仍保持 `Unavailable` 与菜单恢复入口。
- **L2 · 可选辅助功能窗口增强**（`Sources/MikoPetCore/WindowPlacement.swift`、`Sources/MikoPet/OrcaAccessibilityTracker.swift`）：
  - 仅在 `Dock to Orca` 且已授权、未锁屏/休眠、Orca 前台可见时启用；专用串行队列配合 0.15s 短超时查询 `AXFocusedWindow` / `AXMainWindow`（校验 `AXWindow`、`AXStandardWindow`、非最小化与合法尺寸，绝不读 `AXTitle`/`AXValue`/子树或写属性），并挂载单 PID `AXObserver` 加速选窗刷新（不触发额外 CLI 轮询）。
  - 同轮单次拉取当前 Space 可见 CG 窗口候选，按四边 `<= 2pt` 容差唯一匹配后锁定 `windowID` 供拖动跟随；0 匹配或同矩形歧义平稳回退 L0 选窗并将状态标记为 `Active (Fallback to L0)`，拖拽中失目标不写入错位偏移。
- **菜单授权引导、双语界面与签名说明**（`Sources/MikoPetCore/Localization.swift`、`Sources/MikoPet/MikoPetApp.swift`、`Sources/MikoPet/PrivacyPermissions.swift`）：
  - 状态栏与右键菜单同步提供 `语言 / Language` 子菜单（默认`跟随系统`，支持随时切换`简体中文` / `English` 并持久化，即时生效无需重启），覆盖全部菜单项、状态头、尺寸档位、可选增强状态与引导文案。
  - 状态栏与右键菜单同步提供 `Optional Features / 可选增强` 子菜单，显示实时状态并提供显式授权请求、一键打开系统设置（深链失败自动展示手动路径）及 Input Monitoring 重启生效说明。
  - 若使用默认 ad-hoc 签名重编应用，CDHash 变化可能导致已授 L1/L2 权限失效；长期使用可选权限时建议先按 `Scripts/setup_local_signing.sh --help` 配置持久化本地签名证书，并在固定安装路径下构建。

## 已确认的 v1 产品决策

1. **代理状态默认作用域**：默认采用**全局全部工作区聚合**视图，同时在设置窗口（`Orca 联动`）保留**仅当前聚焦工作区**切换选项（已在 M3 实装并持久化，现已迁入原生设置窗口）。
2. **键盘/鼠标事件与代理状态共存策略**：不强制二选一互斥；M2 建立的右上角轻量叠加角标机制已同时服务 M3 实时代理状态与 M4 键盘敲击节奏同步，让键鼠互动反馈与重要代理状态（如等待回复、新触发失败、待阅）同时可见。
3. **默认展示模式**：默认**全桌面常驻**显示，同时在设置窗口（`常规外观`）保留**仅 Orca 前台吸附并在非前台时自动隐藏**切换选项。

## 常用命令

```bash
# 1. 从 Art/*.obone 重新导出分态 HEIC、清单与离线预览（完整依赖与分组命令见 Art/README.md）
python3 Art/Export/export.py Art/Miko-Idle-Work.obone Assets/miko-animations.json build/miko-art

# 2. 运行单元测试（校验 v1/v2/v3 清单、LRU 缓存、30fps 帧时钟、MikoMotion 步态/摆动、状态过渡、闲置陪伴引擎、多屏吸附、Orca 白名单解析、单飞子进程轮询与 M4 键鼠/L1/L2 控制器）
swift test

# 3. 构建并打包 dist/MikoPet.app（默认 release；可传 --debug）
bash Scripts/build_app.sh
# 指定签名身份（可选）
SIGN_IDENTITY="MikoPet Local Dev" bash Scripts/build_app.sh

# 4. 启动应用（零权限直接运行）
open dist/MikoPet.app

# 5. （可选）查看或创建持久化本地代码签名证书说明（不会自动改动 Keychain）
bash Scripts/setup_local_signing.sh --help
```

## 隐私红线

- **L0 零隐私权限即可完整使用核心桌宠**：默认不启用任何辅助功能、输入监控或录屏权限（两项可选能力均默认关闭且零调用）；录屏权限全版本永不请求。
- **绝不记录、持久化或缓存敏感对话与工具载荷**：永远不写入或缓存 `prompt`、`toolInput`、`lastAssistantMessage` 等内容；辅助功能增强绝不读取窗口标题、文本值或控件子树。
- **可选键盘同步仅感知敲击节奏**：启用后仅通过 `.listenOnly` 事件监听感知按键触发节拍，绝不读取、记录或上报任何字符、keycode、修饰键或事件时间戳，并在安全输入（密码框等）期间自动静默停用。

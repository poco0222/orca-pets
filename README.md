# MikoPet (orca-pets)

MikoPet 是一个面向 Orca 的原生 macOS（Swift / AppKit）桌面宠物应用。当前已全面收敛至**纯 L0 零权限原生 HEVC-with-Alpha 透明视频引擎与内置开箱即用视频包（`Assets/VideoPack/`）**，支持零权限桌面伴随与 Orca 窗口吸附（L0）、Orca 代理状态实时联动、四时段轻互动与星火成长陪伴、可选菜单栏 Token 速度监控（Antigravity / Codex / Claude Code 本机与可选远端 SSH）、匿名陪伴手账、分级动作调速、无 `ffmpeg` 原生抠像入库管线，以及**不干扰真实桌宠的设置页内嵌动作预览与 macOS 官方外观切换**（早期 M1–M10 的 2D 图集、OpenBone 与历史能力演进记录保留在下方历史里程碑与 Git 历史中）。

## 已完成里程碑

### 彻底移除 L1/L2 隐私模块与时间陪伴轻养成

- **回归纯净 L0 零权限架构（`Sources/MikoPet/`、`Sources/MikoPetCore/`、`Scripts/`）**：
  - 彻底删除旧键盘敲击节奏监听（`TypingRhythmEngine` / `KeyboardRhythmMonitor`）、辅助功能窗口追踪（`EnhancementControllers` / `OrcaAccessibilityTracker`）与权限申请入口（`PrivacyPermissions`）及其对应单测，同步清理设置窗口旧「隐私与增强」分栏及脚本提示；保留零权限 `CGWindowListCopyWindowInfo` Z-order 选窗与按需 `HIDIdleTime` 空房间守卫，Release 产物保持零输入监控 / 辅助功能 / 录屏权限符号。
- **时间陪伴核心、四时段语境与菜单轻互动（`Sources/MikoPetCore/{TimeCompanion,CompanionJournal,IdleCompanionEngine,PetDirector,PetStateController,Localization}.swift`、`Sources/MikoVideoCore/{VideoDirectorEngine,VideoPackManifest,VideoSpeechBubble}.swift`、`Sources/MikoPet/{MikoPetApp,PetPreferences}.swift`）**：
  - 扩展清单可选时段标签 `clipTimePhases` 与 4 时段双语气泡（清晨 / 白昼 / 傍晚 / 深夜），视频导演在未指定片段提示时按当前本地时段筛选并由预取逻辑统一复用；新增 `DailyRitualKind` 三时段轻互动（清晨道早安 `06:00–11:00`、午后/傍晚一起喝茶 `15:00–22:00`、深夜打气 `22:00–06:00`，午间 `11:00–15:00` 安静守候）并接入状态栏与主宠右键菜单，仅自然播完计入手账且主动共饮与自动喝茶分离记账（主动共饮免疫首口前打断闹脾气）。
  - 摸头悬停时可从菜单发起时段互动，选中后原地停留的指针不会打断动画，后续移动仍可摸头。工作循环在跨时段后仍适用时会连贯播放。
  - 新增纯值类型 `CompanionDayLedger`（单向向前翻页、拒绝过去日期回拨写入、与 `CompanionJournalSnapshot` 同包匿名持久化并兼容迁移旧整数键）、`CompanionProgress`（星火积分与 4 档温和头衔 `0 / 10 / 30 / 60`）与 6 枚零负罪感里程碑徽章；清空陪伴手账与清空重逢记录各自独立，零新增周期定时器。
- **独立「陪伴」设置页、双语文案与原生探针验收（`Sources/MikoPet/SettingsView.swift`、`Sources/MikoPetCore/Localization.swift`、`Tests/MikoPetTests/LocalizationTests.swift`、`Tests/Probes/SettingsWindowProbe.swift`）**：
  - 将 `SettingsPage.companion` 独立打造为 4 组原生 Grouped `Form` 区块：今日小结（当前时段标识 + 4 时段同行灯标、时段轻互动状态行、今日匿名计数摘要）、星火成长与里程碑（当前头衔与 `ProgressView` + 2 列 `LazyVGrid` 6 枚零负罪感徽章）、陪伴手账（含新增「时段共度」共 7 项累计统计与独立清空）、日常共生与重逢记录；同步完成中英双语全覆盖、`LocalizationTests` 扩充与 `SettingsWindowProbe` 原生窗口实跑校验，详录见 [docs/changes/remove-l1l2-and-time-companion.md](docs/changes/remove-l1l2-and-time-companion.md)。

### 定时喝水与站起合并提醒（「起来接杯水」）与 Flow 双动作入库

- **纯值类型连续时钟引擎、L0 空房间守卫与 Orca 顺势触发（`Sources/MikoPetCore/{BreakReminderEngine,CompanionJournal,PetStateController,PetStateName,Localization}.swift`、`Sources/MikoPet/{BreakReminderPanel,OrcaWindowTracker,PetPreferences,MikoPetApp,SettingsView}.swift`）**：
  - 将喝水与站起合为一条低打扰的「起来接杯水」休息提醒（默认每 **60 分钟**，支持 `30 / 45 / 60 / 90` 快捷档与 `15–180` 分钟自由步进、可配稍后 `5–30` 分钟、默认开启轻柔系统提示音，关闭总开关后零定时器、零采集、零 UI）；采用休眠期间持续计时的 `mach_continuous_time()` 与锁屏/休眠/息屏监听（离开 `≥ 5` 分钟自动算作已休息并重置计时，短时离开暂停平移不丢进度），并仅在触发瞬间按需单次读取无需权限的 IOKit `HIDIdleTime` 避免对着空座位提醒。
  - 独立于 `PetDirector` 运行：临期窗口内趁 Orca 刚切入 `working`（把任务交给 Agent）时顺势弹出，绝不打断 `waiting` / `failed` 告警或拖拽；到点先轻弹跳并播放 1 次面向镜头的单次招手/递水动作 + 贴身无焦点毛玻璃交互卡片（`BreakReminderPanel`，点「喝了 / 起来了」「稍后」「跳过」不抢键盘焦点，45 秒静默补招手一次，120 秒自动收起为菜单栏青点标记）；确认后播 `cheer.mov` 并记入匿名陪伴手账 `breaksTaken`；`Dock to Orca` 自动隐藏期间默认支持 Miko 临时探头现身并在回应后干净退回，设置页新增「休息提醒」侧栏标签与「立即试演提醒」按钮。
- **Google Flow 双动作成片与 26 条内置视频包（`Assets/VideoPack/clips/{remind-water,remind-stand}.mov`、`Assets/VideoPack/manifest.json`、`Sources/MikoVideoCore/{VideoPackManifest,VideoDirectorEngine,VideoSpeechBubble,VideoPreviewEngine}.swift`、`Sources/MikoVideo/VideoPackLibrary.swift`、`docs/miko-video-prompts.md`）**：
  - 通过 Google Flow（Omni 1.2 Flash · 720p · 6 秒 · 无声 · 锁死洋红幕参考图首尾帧）产出「奶白爪印陶杯递水」（`remind-water.mov`）与「单手斜向上侧腰拉伸」（`remind-stand.mov`）并经 `--ingest-video --strict-quality` 入库，内置视频包扩充至 **26 条** 512×512 HEVC-with-Alpha `.mov`，同时保持旧 24 条视频包平滑回退兼容；全量 245 项零警告单测、Release 严格验签与 Claude 独立只读复核全通过，详录见 [docs/changes/break-reminders.md](docs/changes/break-reminders.md)。

### 可选菜单栏 Token 速度监控（迁移整合 TokSpeed）

- **纯值类型白名单测速核心（`Sources/MikoSpeedCore/`）与只读事件驱动采集层（`Sources/MikoPet/Speed/`）**：
  - 完整迁入 `TokSpeed Lite` 测速能力（保留 MIT 与 [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md) 归属，打包时随 `LICENSE` 一并写入 `Contents/Resources/`），支持本机 Antigravity / Codex / Claude Code 与可选远端 SSH Claude Code 的 3 秒滑动窗口实时输出速度（`t/s`）、在途参考速度估算、结束后停留展示、模型思考强度校准条、加速档位（`Fast` / `Ultrafast` / `Flex`）与最多 12 行父子代理树。
  - **严格对齐 MikoPet 隐私与低唤醒红线**：默认关闭且零后台调用（未开启时不创建采集器、队列、监听或定时器）；Codex / Claude Code JSONL 全面改写为嵌套 `Decodable` 白名单解码，消除整行字典反序列化、跨轮原始半行缓存（改按字节偏移重读并跳过超长行）与用户消息文本中断读取；Antigravity 使用非默认只读 SQLite VFS（`mikopet-speed-ro`，绝不创建 WAL/SHM，大 Blob 跳读）；文件路径止步采集层、引擎仅使用进程内不透明 ID；远端 SSH 使用 `BatchMode=yes` 与 `StrictHostKeyChecking=yes`（绝不自动改写 `~/.ssh/known_hosts`），断开原因为结构化枚举、不回显原始 `stderr`；空闲期零周期定时器唤醒（纯 FSEvents 驱动，仅在活跃生成或停留期挂一次性刷新定时器），锁屏/休眠/关闭开关立即彻底停采归零唤醒并清空旧态。
- **统一状态栏菜单、纯模型视图、Orca 父子代理树与原生设置页（`Sources/MikoPet/{MikoPetApp,SettingsView,SettingsWindowController,PetPreferences}.swift`、`Sources/MikoPet/Speed/{SpeedMenuViews,SpeedOrcaLineageReader,SpeedStrings}.swift`、`Sources/MikoSpeedCore/OrcaLineage.swift`、`Sources/MikoPetCore/Localization.swift`）**：
  - 复用 `MikoPet` 现有唯一状态栏项：未开启时保持原版纯爪印与精简菜单；开启后在爪印旁紧凑显示实时速度（`72 t/s` / `· 68 t/s` / `— t/s`），展开统一菜单顶部就地无闪烁实时刷新速度摘要、最多 12 行代理树与远端主机状态（关闭菜单零行视图刷新开销，桌宠右键菜单保持精简）；隐藏 Miko 或吸附非前台期间菜单栏测速继续常驻，结果不驱动 Miko 动作。
  - **菜单栏只看模型且精简摘要**：下拉顶部摘要仅保留实时输出与空闲状态（不再展示「最近一轮 / 上轮」明细），代理行统一去除工具来源图标与来源名称（`Antigravity` / `Codex` / `Claude Code`），改以三态状态圆点（绿=生成中、橙=工具中、灰=空闲）+ 模型名（远端附 `[host]`，未知模型显示中性占位）+ 树形连线呈现。
  - **Orca 父子代理树适配（本机 + 远端）**：在不新增 FSEvents 监听与空闲定时唤醒的前提下，复用只读 SQLite VFS（`mikopet-speed-ro`）仅提取本机 `orchestration.db` / `agent-session-domain.db` 的不透明会话与派单 ID（以及远端只读 SSH 通道内的零落盘白名单 ID 映射，支持多 nativeId 轮换、精确按派单/任务认领与非结构化 pane 歧义保护），将跨工具 Orca 派单与各工具原生子代理自然组合成多级树（工具原生父子关系优先级更高）；详录见 [docs/changes/speed-model-only-and-orca-lineage.md](docs/changes/speed-model-only-and-orca-lineage.md) 与 [docs/changes/token-speed-monitor.md](docs/changes/token-speed-monitor.md)。
  - 设置窗口新增中英双语「Token 速度 / Token Speed」页：管理总开关、本机三路来源、结束停留秒数、远端 SSH 主机（增删改/启停/立即重连）以及单向只读导入旧 `~/.config/tokspeed.json`（绝不自动创建或覆写外部 JSON 文件）。

### 设置窗口内嵌动作预览、拓宽分栏布局与 macOS 官方外观基准

- **动作预览集成、左右分栏布局与默认尺寸升级**（`Sources/MikoPet/{ActionPreviewController,SettingsView,SettingsWindowController,PetPreferences,MikoPetApp}.swift`、`Sources/MikoPetCore/{SettingsPresentation,Localization}.swift`）：
  - 移除独立预览小窗（`ActionPreviewWindowController`、`PreviewWindowPlacement`）及自定义浅/深/透明底色切换；将设置窗口拓宽至 `860 × 540 pt`（小屏按可见区自动收敛，支持最小化），「动作预览」页升级为左侧可滚动动作分组网格 + 右侧固定原生预览舞台（超窄屏自动降级为上下布局）；「常规外观」与「动作预览」中的**动作速度**统一采用与「尺寸」一致的分段选择器（`原速 / 灵动 / 轻快`），实时同步偏好、主宠与预览倍率；默认桌宠尺寸升级为 `256 pt`（适配 4K/高分屏）。
  - 进入「动作预览」页时自动在独立 `VideoPetView` 中播放，**完全不干扰真实桌宠的动作、位置、Orca 同步、L1/L2 增强与陪伴手账**；切离「动作预览」页或关闭设置窗口时立即 `unload()` 释放全部播放器槽（`slotCount == 0`），窗口隐藏/最小化、应用隐藏、锁屏或系统休眠时自动暂停。
- **macOS 官方外观基准**（`Sources/MikoPetCore/{SettingsPresentation,Localization}.swift`、`Sources/MikoPet/{PetPreferences,SettingsView,SettingsWindowController}.swift`）：
  - 在「设置… → 常规外观 → 界面」新增官方外观偏好 `AppAppearance`（**跟随系统** `nil` / **浅色** `.aqua` / **深色** `.darkAqua`）并持久化，统一驱动整个设置窗口与内嵌预览舞台的原生系统材质与配色；详见 [docs/changes/integrated-action-preview.md](docs/changes/integrated-action-preview.md)。

### 全面收敛原生透明视频引擎、内置视频包与独立动作预览窗口

- **彻底剥离旧 2D 图集与 OpenBone 管线**（`Sources/MikoPet/`、`Sources/MikoPetCore/`、`Sources/MikoMotion/`、`Package.swift`）：
  - 全量清理旧 2D 渲染代码与历史静态资产（移除 `SpriteSheet`、`AnimationManifest`、`SpriteAnimator`、`DragGrip`、`BadgePNG`、`MikoWalk`、`RendererBackend`、`Art/`、`Assets/states/`、`Assets/badges/`、`Assets/miko-animations.json`、`Assets/miko-fox-animated.png` 与旧审片 Skill，仅保留 `Assets/AppIcon.png` 与新内置视频包）。
  - 精简 `MikoPetCore` 为纯视频语义状态模型（新增 `PetStateName.swift`，保留 Orca 同步、导演连招交接、昼夜闲置调度、键盘爆发节奏、喝茶首口媒体时间打断、拖拽倾角闹脾气与陪伴手账；移除步态、探边、着陆长帧、叠加角标与主宠预览覆写）；`MikoMotion` C 模块精简为仅保留拖拽阻尼倾角弹簧 `MikoSway` / `miko_sway_step`。
- **内置 `Assets/VideoPack/`、安全打包校验与只读资源保护**（`Assets/VideoPack/`、`Sources/MikoVideoCore/VideoPackResolver.swift`、`Sources/MikoVideo/{VideoPackLibrary,VideoChromaIngestor}.swift`、`Sources/MikoPet/VideoCommands.swift`、`Scripts/{build_app,install_app}.sh`、`.github/workflows/ci.yml`）：
  - 将 24 条严格质检通过的 512×512 透明 HEVC `.mov` 与 `manifest.json`（含实测标定的喝茶首口完成时间 `76/24 s`）迁入 `Assets/VideoPack/`（严格 25 个文件，不含 sidecar），新增离线命令 `--package-video-pack` 并在 `build_app.sh` 暂存区打包与 `--verify-video-pack` 逐帧核验后移入 `dist/MikoPet.app/Contents/Resources/VideoPack` 签名发布，移除废弃 `--verify-assets` / `--package-assets` / `--renderer`。
  - 实现 `VideoPackResolver` 四级解析（CLI `--video-pack` 临时覆盖 → 已保存外部包 → 打包 App 内置包 → 仅非打包开发期仓内 `Assets/VideoPack`）：内置包快速启动首帧，外部包异步完整媒体验证并在媒体损坏或失效时依次回退并保留诊断；启动校验期间的并发选包失败可自动恢复原候选，排队单片导入在全部候选失败时自动转入用户包创建路径不静默丢弃。
  - 所有公开离线输出与运行期单片/批量导入统一拦截 `.app/Contents/Resources` 与仓库 `Assets/VideoPack`（含目录软链接别名）；从内置只读包导入时在单次目录锁与原子 staging 事务中复制基线并发布至 `~/Library/Application Support/MikoPet/VideoPack`，绝不破坏应用签名，CLI 临时会话与同目标并发导入均保持偏好与发布一致性。
- **独立动作预览窗口与设置页整合**（`Sources/MikoVideoCore/VideoPreviewEngine.swift`、`Sources/MikoPet/{ActionPreviewWindowController,SettingsView,SettingsWindowController,MikoPetApp}.swift`、`Sources/MikoPetCore/{SettingsPresentation,Localization}.swift`）：
  - 新增原生可拖动独立预览窗口（首次贴设置窗侧边弹出，支持浅色 / 深色 / 透明三种背景切换、重播、接力演示收尾与播放阶段提示），持有完全独立的 `VideoPetView` 与确定性 `VideoPreviewPlaybackState`（3 循环固定变体不切走、6 单次播完停末帧且锁屏解锁不重播、7 接力按实际声明播放 `start → loop → end`），**完全不干扰真实桌面宠物的当前动作、位置、Orca 同步、L1/L2 与陪伴手账**；即使主宠手动隐藏或吸附隐藏时预览窗仍可独立使用，关闭/最小化/锁屏/休眠时即时暂停或释放全部播放器槽。
  - 将动作速度、互动气泡开关与视频包管理（查看来源、选择外部包、导入视频、恢复内置包）整合至「设置… → 常规外观」，彻底移除旧“吸附模式搬动主宠到设置窗旁”行为并精简状态栏/右键菜单；详见 [docs/changes/video-only-and-action-preview.md](docs/changes/video-only-and-action-preview.md)。

### 原生透明视频引擎（HEVC-with-Alpha）与无 `ffmpeg` 抠像入库管线

- **核心清单、三区命中、接力导演、分级调速与确定性气泡**（`Sources/MikoVideoCore/{VideoPackManifest,VideoTouchZone,VideoDirectorEngine,VideoSpeechBubble}.swift`）：
  - 全部采用纯值类型、可注入单调时钟与确定性随机种子：定义 `VideoPackManifest`（版本、画布尺寸、脚底基线、站高比例、可选整包统一锚点 `referenceAnchor`、可选分层倍率 `playbackRates`、头/身/尾三区椭圆与路径边界安全校验）、基于不透明像素采样（`alpha >= 128`）的 `VideoTouchZone` 三区交互判定、支持多句防连播短语轮换的 `VideoSpeechBubble`，以及 `VideoDirectorEngine`（循环池防近期连播、`idle` 每 2–4 轮循环边界 `0 ms` 自然轮换 `idle-ear-play` / 偶发 `idleVignette`、`start → loop → end` 接力 `0 ms` 硬切、未播完 `intro` 排队保护、打字态 `working` 最短 1 轮循环 + `1.5 s` 自然回落防抖而不拖慢互动与告警，以及内置 `original` / `lively` / `brisk` 三档语义分级播放倍率与热切换）。
- **双槽透明视频播放器与原生抠像入库链**（`Sources/MikoVideo/{VideoPetView,ChromaFrame,VideoChromaIngestor,VideoPackLibrary,VideoMedia}.swift`、`Sources/MikoPet/VideoCommands.swift`）：
  - `VideoPetView` 基于 macOS 原生 `AVQueuePlayer` + `AVPlayerLooper` + `AVPlayerLayer` 实现双槽预载与倍速 `preroll`、三区悬停预载、非透底顶层 `easeInEaseOut` 淡入与接力/循环边界 `0 ms` 硬切、`AVPlayer.defaultRate` 跨循环倍速保持与实时热切换、`AVPlayerLooper.loopCount` KVO 零定时器轮换、旋转元数据（`preferredTransform`）显示方向适配、单指针 Alpha 像素命中、抓点支点拖拽倾角阻尼弹簧与停稳停解码、纯 CoreAnimation 瞬时微物理手感（120 ms 点击轻压弹、摸头轻晃、松手落地弹跳）与约 2.5 s 自动淡出自适应短气泡，保持隐藏/锁屏/休眠零活跃播放器和零多余定时器唤醒。
  - 无外部 `ffmpeg` 依赖：基于 `AVFoundation` / `VideoToolbox` 原生实现 `--ingest-video`、`--ingest-batch`、`--verify-video-pack`、`--render-video-preview` 离线 CLI（支持 `--reference-clip` 与 `--strict-quality`）；支持按首帧四边中位数估计幕布色、洋红幕四边洪泛 + 全局内部封闭高置信孔洞剔除（面积 ≥ 12 px）、自适应宽度柔边与小面积悬浮半透明道具反混合去溢色（保护薄荷绿卫衣、翡翠瞳、橙发、白袜与浅粉腮红）、基于 `idle` 脚底与躯干中心的整包统一缩放锚点、显式 `PremultipliedAlpha + BT.709` HEVC-with-Alpha 编码、`IngestReport` 内部/边缘残留统计与严格质检门槛、防软链接越界校验与 128 pt 深浅底审片导出。
- **双渲染后端接入、精确语义映射与出片指南**（`Sources/MikoPet/{MikoPetApp,PetPanel,PetPreferences,OrcaWindowTracker}.swift`、`docs/miko-video-prompts.md`）：
  - 默认保持经典 2D 透明 HEIC 图集启动（旧 v1–v4 资产包零回归）；视频模式精确映射喝茶/偷吃/小动作/伸展与睡醒单次动作并在无走路素材时禁用窗口水平散步与贴边位移，单击/双击优先走短收尾、仅拖拽使用硬打断；支持 `--renderer video --video-pack <目录>` 临时启动、状态栏菜单切换（含视频模式专属「动作速度」原速/灵动/轻快实时切换）与拖放导入。
  - 全程严守 L0 零权限与隐私红线；实测完成 29 个套件 **244 项**严格零警告测试、多轮独立只读复核（含 `claude-vm` 独立复核全闭环）与全套 24 条 720p 洋红幕真实原片整包重建与严格质检，详录见 [docs/changes/video-playback-speed.md](docs/changes/video-playback-speed.md)、[docs/changes/video-alpha-chroma-and-liveliness.md](docs/changes/video-alpha-chroma-and-liveliness.md)、[docs/changes/miko-video-engine.md](docs/changes/miko-video-engine.md) 与 [docs/miko-video-prompts.md](docs/miko-video-prompts.md)。

### 动画资产重塑 · 全 31 态（932 帧）`master-v3-3q` 统一收官（Batch 1–4）

- **美术与视线表演契约、离线 Visual QA 与审片 Skill**（`docs/miko-art-direction.md`、`docs/miko-openbone-rigging.md`、`.agents/skills/miko-animation-review/SKILL.md`、`Art/Export/{qa_review.py,poses.mjs,export.py,replay.py,replay_standing.py,replay_rest.py}`）：
  - 确立「原画先行」微左 3/4 斜向分层契约、全 31 态视线交流规则（看我态采用头部向镜头自然微转 + 柔和偏头 + 耳尾联动的整头件，工作态保持朝向笔记本的温和自然俯角 `-3.6° / -5.5°`）、全库 27 处等姿零像素接缝校验、五组起拎逐源实测与 300% 双底验收门槛；落地零新依赖的 `qa_review.py`，并升级 `poses.mjs` / `export.py` 兼容分层头耳与既有单槽旧工程。
- **全 5 套 OpenBone 工程 31 态（932 帧）正式重导与清零验收**（`Art/Sources/master-v3-3q/`、`Art/Miko-{Idle-Work,Jump,Standing,Walk-Carry,Rest}.obone`、`Assets/states/*.heic`、`Assets/miko-fox-animated.png`、`Assets/miko-animations.json`）：
  - 基于批准版微左 3/4 站/坐双母稿、多视角连续转体原画与 **228 件**带遮挡延展透明拆件，以纯三次贝塞尔曲线完成全部 5 套骨骼工程（合计 `22.92 MiB`、`283` 张嵌入贴图，**`0` 线性键、`0` 物理约束**，`22` 组跨工程共享母件哈希 `0` 差异，其中 `Miko-Rest.obone` 由 `20.14 MiB / 183 贴图` 瘦身至 `4.81 MiB / 58 贴图`）共 **31 态（932 帧）** 统一迁至 `master-v3-3q`；
  - 全量 31 态自动审片 **PASS（阻断 `0`、观察 `0`）**：全库 **27 / 27 处等姿接缝**（含站姿、着陆、步态转身、入睡哈欠与惊醒回待机）全部 **`0` 差异像素（MAD `0.00000`）**；`MikoMotion` C 步态防脚滑支撑脚最大漂移 `≤ 0.0000133 px`，五组起拎逐源实测与各态头耳命中区全通过，199 项 Swift 严格零警告测试与 Release 严格验签全绿。详录见 [docs/changes/animation-overhaul-foundation.md](docs/changes/animation-overhaul-foundation.md)。

### 原生 macOS 侧栏设置窗口与精简菜单

- **原生侧栏设置窗口**（`Sources/MikoPet/SettingsWindowController.swift`、`Sources/MikoPet/SettingsView.swift`、`Sources/MikoPetCore/SettingsPresentation.swift`、`Sources/MikoPetCore/Localization.swift`）：
  - 以固定内容区（`660 × 500 pt`，小屏自动收敛）的无最小化原生 `NSWindow` + `NSSplitViewController` 半透明侧栏 + 四页原生 SwiftUI Grouped `Form`（**常规外观**、**Orca 联动**、**隐私与增强**、**动作预览**）承载全部配置、权限引导与动作预览，全部控件跟随 macOS 系统强调色。
  - **吸附模式窗旁临时展示**：在 `Dock to Orca` 模式下打开设置窗口（且未手动隐藏/锁屏/休眠）时，真实 `PetPanel` 自动临时展示于设置窗口旁，移动设置窗口时轻量跟随；临时展示绝不写入保存坐标、禁止拖拽、不触发额外 CLI/L1/L2/250 ms 轮询、自主活动或重逢，也不计入陪伴手账，窗口失焦、切 Space 或关闭即刻恢复。
  - **动作预览与关窗恢复**：仅展示当前清单实际声明的状态（v1、v2、v3、M9-v4、M10-v4 分别为 9、18、18、23、31 态），按「工作与状态 / 互动反馈 / 日常陪伴」三组网格点击即播、窗口不关闭；支持应用内 `⌘W` / `⌘,` / `⌘Q` 与 `Esc` 结束预览，真正关闭设置窗口时自动结束预览并释放窗口视图与订阅（零后台轮询）。
- **精简菜单**（`Sources/MikoPet/MikoPetApp.swift`）：
  - 状态栏左键菜单与宠物右键菜单统一瘦身为高频操作入口（只读状态头、预览态置顶「结束预览」、「设置… (`⌘,`)」、显示/隐藏、暂停/恢复 Orca 同步、重置位置与退出），移除原有 4 组嵌套子菜单且打开菜单不再触发权限检查。

### M10 · 灵光剧场、边缘习性与匿名陪伴手账

- **五套 OpenBone 骨骼扩充与 31 态 Schema v4 资产**（`Art/Miko-{Idle-Work,Jump,Rest,Standing,Walk-Carry}.obone`、`Art/Export/{export.py,head_region.py,replay_rest.py}`、`Assets/states/{rain-shelter,cheer-jump,sleeping,tail-grooming,sneak-snack,edge-peek-left,edge-peek-right,tiptoe-left,tiptoe-right}.heic`、`Assets/miko-animations.json`）：
  - 在全部 5 套 OpenBone 工程增量产出 8 个可选 v4 扩展态，并为 `sleeping` 追加 12 帧睡前哈欠前摇切片 `slices.yawn`（`30–41`，原 `0–29` 抱尾入睡与呼吸像素逐通道零改动），清单维持 `version: 4` 扩充至 **31 态**（18 核心态 + 13 可选 v4 态，保留 4 枚手绘角标），全部 9 张导出 HEIC 双重复导逐字节一致、`4:4:4` 无损 Alpha 零差异。
  - 新增 `rain-shelter`（头顶迷你雷云与翠绿荷叶小伞，全 30 帧下巴贴合 `seated-neckline`、`headHitRegion` 排除伞/雷云）、`cheer-jump`（翻盘欢呼小跳，落地对齐 `idle[0]`）、`tail-grooming`（怀里抱尾梳毛）、`sneak-snack`（偷吃橡果糖 + `slices.hide` 320 ms 惊慌藏糖立正）、`edge-peek-left/right`（紧贴画布左右物理边半脸探头 + 实测头区）与 `tiptoe-left/right`（抱尾轻步慢走，每圈步长严格对齐 `MikoMotion` `62.4 px` 并补齐 `dragged.dragPickupOffsets` 5 组源）。
- **灵光剧场、物理外沿探头与深夜轻步运行时接入**（`Sources/MikoPetCore/{AnimationManifest,SpriteAnimator,OrcaAgentState,PetDirector,PetStateController,IdleCompanionEngine,WindowPlacement}.swift`、`Sources/MikoPet/{PetPanel,MikoPetApp}.swift`）：
  - 完整落地 13 个可选 v4 态统一回退表，收紧 `sleeping.slices.yawn` / `sneak-snack.slices.hide` 的 `loopStartFrame` 强校验与循环主段截断护栏，五套资源包（v1/v2/v3/M9-v4/M10-v4）均支持双 CLI 和设置窗口的分组预览。
  - 接入连环阵雨失败提醒 `rain-shelter`（单次失败沿用 `failed`，10 分钟 ≥2 次失败边沿升级 `rain-shelter` 并共享提醒身份/角标/覆盖续播/敲键承接）、翻盘 `cheer-jump → running[24..29] → review[0]`（清理旧待阅断点防跳坐下）、`sleeping` 睡前哈欠前摇、`sneak-snack` 仅靠面板视图内鼠标进入触发快速藏糖 `hide`（严禁全局鼠标监听，直落头区保持 P1 摸头 0 延迟）。
  - 落地 `WindowPlacement.evaluateEdgePeek` 与 `canMaintainEdgePeek`：全桌面模式拖至物理屏左右外沿 `≤ 8 pt` 且无侧 Dock 内缩、非多屏接缝时，保存原落点、临时贴齐 `0 pt` 播放 `edge-peek-*`（倒放收势全程维持贴边，退出或抢占后恢复原落点），遇侧 Dock 或邻屏接缝降级为普通 `sitting`；深夜或低电量散步自动切换 `16 pt/s` `tiptoe-*`（受 Orca 前台与吸附模式反比注意力护栏拦截，碰边按 65% 折返 / 35% 坐下且保留原入睡截止点）。
- **可选匿名陪伴手账**（`Sources/MikoPetCore/{CompanionJournal,Localization}.swift`、`Sources/MikoPet/{PetPreferences,MikoPetApp}.swift`）：
  - 新增纯值类型匿名陪伴手账，仅在 `UserDefaults` 持久化开关、本地日期键（`YYYY-MM-DD`）与 5 项匿名整数计数（陪伴天数、被摸头次数、见证完成稿、见证连败翻盘、捧杯共饮），绝不写入任何路径、工作区名、对话或按键信息；打开「设置…」（⌘,），在「常规外观 → 陪伴手账」查看五项统计、切换记录或清空手账。清空保留记录开关与重逢记录；详录与独立双审记录见 [docs/changes/m10-expressive-theater-edge-habits-and-journal.md](docs/changes/m10-expressive-theater-edge-habits-and-journal.md)。

### M9 · 核心骨骼扩充、变长/子切片管线、Schema v4 与表现态落地

- **OpenBone 变长/子切片导出管线与 5 个扩展态成片**（`Art/Export/{export.py,poses.mjs,head_region.py}`、`Art/Miko-{Idle-Work,Rest,Walk-Carry}.obone`、`Assets/states/{idle,notice,work-intense,drowsy-sit,pouting,landing}.heic`、`Assets/miko-animations.json`）：
  - 解除导出器 30 帧固定限制，支持按清单 `slices` 拼接采样、原子临时目录替换与基于 `head`/`earL`/`earR` 权重顶点的分状态归一化头部命中区（`headHitRegion`）自动推导与解码 Alpha 成片复核；保持 `384×384` `3×` 超采样与无损 4:4:4 Alpha 校验。
  - 在 3 套骨骼工程中增量产出 8 条时间轴：`idle` 追加 `doubleBlink`（30–36）与 `earTwitch`（37–41）升级至 42 帧；新增 `notice`（站姿起念，8 帧 / 264 ms）、`work-intense`（飞机耳高频疾打，24 帧 / 748 ms）、`drowsy-sit`（惊醒迷糊缓神，30 帧）、`pouting`（背手侧身赌气，30 帧）与 `landing`（标准屈膝回弹 12 帧 + 低概率坐倒起身 18 帧），清单升级至 schema `v4` 并为 `drinking` 标注首口完成节点 `firstSipCompleteFrame: 26`。
- **Schema v4 向后兼容层与表现态运行机制**（`Sources/MikoPetCore/{AnimationManifest,SpriteAnimator,GrumpinessEngine,PetStateController,PetDirector,IdleCompanionEngine,Localization}.swift`、`Sources/MikoPet/{SpriteSheet,PetPanel,MikoPetApp}.swift`）：
  - 保持 v1（9 态）与 v2/v3/v4（18 核心态）必填校验不变，新增 5 态作为 v4 可选扩展态按统一回退表解析帧、尺寸、URL、头部命中区与 LRU 槽位（`notice → idle`、`work-intense → running`、`landing → idle`、`drowsy-sit → sitting`、`pouting → sitting`）；`--verify-assets` / `--package-assets` 与设置窗口的动作预览仅解码校验和列出当前包实际声明的态（坏声明态、拼接切片空洞/缺尾与 `landing`/`notice` 循环声明均严格拒绝）。
  - 接入站姿异步起念 `notice`（直接键鼠与 L1 敲键零额外延迟，坐姿工作态互切与停手抬眼保持 `heldWorkPose` 不走站姿 `notice`，散步待起念播完再启动位移）、多线高并发（`working ≥ 3`）切入 `work-intense`、拖拽松手原地 `landing`（不改写保存坐标，换目标窗跳过着陆、宿主移窗/缩放先结束着陆再跟随）、惊醒后 `drowsy-sit` 及待机单眨/连眨/单耳轻抖非均匀穿插。
  - 新增纯值类型确定性 P4 小赌气态引擎 `GrumpinessEngine` 与 `DragShakeDetector`：在 60 s 单调窗内累计 ≥2 次粗暴打断（首口放杯前点击/拖拽且排除轻柔摸头与 v1 无喝水回退、入睡 `< 15 s`、单次拖拽真实光标快速反向 `≥ 4` 次或拖拽期 `|sway.lean| > 0.75` 累计 `> 2.0 s` 且排除微调与松手回摆，单次手势至多计 1 次）后，于当前手势/动作结束后进入 15 s `pouting`；期间抑制普通点击但不阻碍 live `failed` 消除，头部连续悬停 2 s 立即破功和好（含左键未拖移出头区立即重置），遇 P3 工作态/拖拽/L1 敲键/隐藏/锁屏/休眠/预览立即清空并释放 `poutingTimer`。
- **同机性能基线与 4 态 LRU 维持决策**：实测 M7 vs M9 冷解码、进程 RSS / `phys_footprint` 与桌面模式唤醒水平（`notice` p95 `14.6 ms`、`work-intense` `31.5 ms`、4 态切态后 `phys_footprint` `61.2 MiB` 与 M7 持平，扩至 5/6 态未增命中率且增加 RSS，静止/隐藏态保持零帧表唤醒），维持 4 态 LRU 与现有预热策略；详录见 [docs/changes/m9-openbone-v4-and-expressive-states.md](docs/changes/m9-openbone-v4-and-expressive-states.md)。

### M8b · 跨态导演层、Orca 历史脉络叙事与中性降级设备共生信号

- **Orca 历史事件账本与复合战况脉络**（`Sources/MikoPetCore/OrcaAgentState.swift`）：
  - 在严守白名单字段零新增与原轮询频率的前提下，补齐 `10 分钟` 单调时钟失败历史账本（按 `(worktreeId, paneKey)` + 稳定 `stateStartedAt` 去重）、`All Workspaces` 完整快照多线并发（`working ≥ 3`）计数与三大叙事事件：同窗格新成功优先 / `sidebarStatus == "done"` 无残留失败回退的 **连败绝地翻盘**（消费翻盘归属但不破坏全局 10 分钟暖场计数）、二次及以上失败告警自然到期回 `.idle` 触发的 **连环阵雨暖场**（点击确认/新工作/源消失/非空闲到期均取消），以及连续非截断同作用域真检阅归零的 **满筐松果清零**（严格拦截截断缺页、切域、归档/删除未读项与基线重置误报）。
- **跨态导演层、P0–P3/P5 抢占仲裁与反比注意力护栏**（`Sources/MikoPetCore/PetDirector.swift`、`Sources/MikoPetCore/PetStateController.swift`、`Sources/MikoPetCore/IdleCompanionEngine.swift`）：
  - 新增纯值类型确定性导演引擎 `PetDirector`，全部复用既有 18 态与 4 态 LRU 缓存落地因果连招：连败翻盘（`jumping` 到达着陆帧立即衔接 `review` 并保留 `.review` 角标）、高并发收工（必播 `stretching → drinking`，严格优先于普通长工且在 `waiting`/`failed` 覆盖期持续计在工、截断页不误播）、普通长工收工（`stretching` 高概率顺接 `drinking → sitting`）、熟睡惊醒 `3 s` 迷糊观察窗（未被摸头安抚则接 `6 s` `sitting`）、L1 连续高频敲键（无 `>0.8 s` 断档且 `≥2.5` 拍/秒满 `8 s`）自然停手 `peeking`、全桌面模式工坊开张（`waving`，启动已运行时不误播）与非熟睡打烊（`stretching`），以及每日初见（`stretching → waving`）与阔别 `≥48 h` 重逢（`jumping → waving`）。
  - 落实 6.3 抢占仲裁（P0 隐藏/锁屏/休眠/预览 > P1 直接键鼠 > P2 L1 敲键 > P3 Orca 工作态 > P5 导演连招与自主空闲）与 P5 **反比注意力护栏**：全桌面常驻且底态 `.idle` 时，只要 Orca 处于前台聚焦即刻停止进行中的屏内散步并保存坐标、抑制新散步，切离后恢复。
- **中性降级设备共生信号、双时钟重逢**（`Sources/MikoPetCore/DeviceSymbiosis.swift`、`Sources/MikoPet/DeviceSymbiosisMonitors.swift`、`Sources/MikoPet/PetPreferences.swift`、`Sources/MikoPetCore/Localization.swift`、`Sources/MikoPet/MikoPetApp.swift`）：
  - 接入零权限、零后台轮询的事件监听适配器：IOKit `IOPowerSources` 识别低电量（`<20%`，拉长闲置留白 `1.25×`、入睡阈值插值至 `90 s`、偏向静坐/捧杯）与插电恢复边沿（`stretching`），无电池/缺失字段安全降级为中性值；CoreAudio `DeviceIsRunningSomewhere` 以同一 `@convention(block)` 引用完成注册/注销与默认输出热切换清理，仅连续活跃 `≥10 s` 时温和加权 `listening`（受近 2 动作冷却与锁屏/休眠清零约束）。
  - 严格区分单调时钟（短窗口与倒计时）与墙钟/本地日历（跨时区自然日初见与 48 h 重逢，首次安装与时钟回拨不误触发重逢）；`PetPreferences` 仅持久化非敏感时间戳与开关，在「设置… → 隐私与增强」可开关音频活跃伴听、清空重逢记录。

### M8a · 有机闲置节律、非均匀眨眼与手绘共存角标

- **暖可可绘本风手绘共存角标与完整校验打包**（`Assets/badges/*.png`、`Assets/miko-animations.json`、`Sources/MikoPetCore/AnimationManifest.swift`、`Sources/MikoPetCore/BadgePNG.swift`、`Sources/MikoPet/SpriteSheet.swift`、`Sources/MikoPet/PetPanel.swift`）：
  - 将原先硬编码系统字体圆圈共存角标升级为 4 枚同画风 `128×128 px` 透明 RGBA8 手绘微符贴图（`waiting` 暖琥珀歪斜小问号气泡、`failed` 迷你小雷云配雨珠、`review` 亮薄荷金星徽章、`running` 暖橙爪印星火），配备暖可可主描边与 `7–8 px` 暖奶油浅色外描边衬底，在最小 `96 pt` 档（角标 `23×23 pt`）深浅壁纸下均保持高辨识度。
  - 清单保持 `v3` 并新增可选 `"badges"` 声明：`AssetResolver.packageAssets` 自动校验与打包声明角标；`SpriteSheet` 在不占用 4 态 LRU 状态图集缓存的前提下独立解码角标，并新增纯 Swift PNG chunk 边界与逐块 IEEE CRC-32 完整性校验（`BadgePNG`），阻止截断或损坏 IDAT 的残图通过 `--verify-assets` / `--package-assets`；无 `"badges"` 字段的旧版 v1/v2/v3 资产包继续平滑回退矢量角标绘制。
- **有机闲置调度与自然非均匀眨眼**（`Sources/MikoPetCore/IdleCompanionEngine.swift`、`Sources/MikoPetCore/SpriteAnimator.swift`、`Sources/MikoPet/MikoPetApp.swift`）：
  - 重构 `IdleCompanionEngine`：废除固定秒数与顺序取模轮播，改为内置确定性 `SplitMix64` 种子驱动的对称三角抖动间隔（白昼 `16–40 s`，深夜按 `1.25×` 拉长留白）、最近 2 次动作冷却降权、昼夜 4 时段情境权重与按需连续插值入睡阈值（白昼 `180 s` ↔ 深夜 `90 s`，零额外后台轮询）；离开任意非 `.idle` 工作底态回到空闲时重置空闲起点，保持长工 `≥10 s` 收工伸懒腰、`Dock to Orca` 禁散步与隐藏/锁屏/休眠零截止点唤醒。
  - 升级 `SpriteAnimator` 待机眨眼（复用 `idle 27–29`）：支持可注入 `blinkSeed`，在保持首轮完整遍历与 M7 过渡语义零回归的前提下，将后续眨眼呼吸间隔改为 `1–5` 次呼吸非均匀自然分布（偏重 `2–3` 次呼吸）；应用运行时注入非敏感随机种子，单测保持 100% 确定性可重放。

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
  - 设置窗口的「动作预览」提供这 18 个状态的中英双语标签。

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
  - 单击挥手（`waving`）、双击跳跃（`jumping`，播完前 5 帧跳跃动作到达与 `idle[0]` 相同的 6 秒静立末帧时无缝回落基础态；完整 6 帧可通过 `动作预览 → 跳跃` 或持续悬停查看）、头部悬停摸头（移到衣服或窗口外即结束）、左键 4pt 阈值拖拽奔跑（`running-left` / `running-right` 方向迟滞防抖）、右键 / Control+点击上下文菜单。
  - 当基础状态为 `waiting` / `failed` / `review` / `running` 且触发鼠标互动时，右上角自动显示轻量叠加角标（`?` / `!` / `★` / `⋯`），让互动反馈与重要状态同时可见。
- **L0 零权限展示与 Orca 窗口吸附**（`Sources/MikoPetCore/WindowPlacement.swift`、`Sources/MikoPet/OrcaWindowTracker.swift`）：
  - 默认 **全桌面常驻（`Always on Desktop`）**，支持多屏坐标夹紧、位置持久化与拔屏自动回收。
  - 可在「设置… → 常规外观」切换 **仅 Orca 前台吸附（`Dock to Orca (Auto-Hide)`）**：仅使用 `NSWorkspace` 与 `CGWindowListCopyWindowInfo(.optionOnScreenOnly)`（零录屏/辅助功能/输入监控权限，绝不拉起未运行的 Orca），精准完成多屏 CoreGraphics→AppKit 坐标换算、吸附前台 Orca 窗口右下角，并在 Orca 非前台、最小化、关闭窗口或切 Space 时自动隐藏。
- **显示与尺寸**：精简菜单提供显示/隐藏、重置位置与退出。设置窗口提供展示模式、4 档尺寸（96 / 128 / 192 / 256 pt）与动作预览。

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
  - 菜单栏与右键菜单显示同步状态，提供暂停/恢复同步与「结束预览」。「设置… → Orca 联动」可切换监听范围（默认全部工作区，或仅当前聚焦工作区）。

### M4 · 可选键盘敲击节奏同步与辅助功能增强（L1 / L2）

- **默认关闭、零调用 L0 守恒**（`Sources/MikoPetCore/EnhancementControllers.swift`、`Sources/MikoPet/PetPreferences.swift`）：
  - L1（`Keyboard Rhythm Sync`）与 L2（`Enhanced Orca Tracking (AX)`）独立持久化且默认均关闭（`false`）。关闭状态下不执行任何权限 preflight、安全输入检查、事件监听或 `AXUIElement` / `AXObserver` 调用，未授权或运行期撤权时平稳降级回 L0。
- **L1 · 可选键盘敲击节奏同步**（`Sources/MikoPetCore/TypingRhythmEngine.swift`、`Sources/MikoPet/KeyboardRhythmMonitor.swift`）：
  - 仅在 Orca 为前台应用且面板可见、非隐藏、非预览、非锁屏、非休眠、非安全输入时挂载 `.listenOnly` `CGEventTap`（仅监听 `.keyDown`）；回调绝不读取字符、keycode、修饰键、autorepeat 或事件时间戳，仅转发无载荷敲击节拍。
  - 按敲击节拍驱动 `running` 行（80ms 视觉节流、停手 350ms 进准备姿、停手 1800ms 恢复基础态及普通清单时钟、800ms 内 5 拍高频连打穿插专注姿态并重新武装）；优先级低于鼠标交互、复用右上角共存角标展示 `waiting` / `failed` / `review`，敲键盘不误消实时 `failed`。
  - 通过主线程 `IsSecureEventInputEnabled()` 与轻量 1 秒观察自动容错密码框等安全输入并在退出安全输入后自动复挂；单会话超时至多恢复 1 次，异常停用时切离 Orca 仍保持 `Unavailable` 与设置窗口内的重试入口。
- **L2 · 可选辅助功能窗口增强**（`Sources/MikoPetCore/WindowPlacement.swift`、`Sources/MikoPet/OrcaAccessibilityTracker.swift`）：
  - 仅在 `Dock to Orca` 且已授权、未锁屏/休眠、Orca 前台可见时启用；专用串行队列配合 0.15s 短超时查询 `AXFocusedWindow` / `AXMainWindow`（校验 `AXWindow`、`AXStandardWindow`、非最小化与合法尺寸，绝不读 `AXTitle`/`AXValue`/子树或写属性），并挂载单 PID `AXObserver` 加速选窗刷新（不触发额外 CLI 轮询）。
  - 同轮单次拉取当前 Space 可见 CG 窗口候选，按四边 `<= 2pt` 容差唯一匹配后锁定 `windowID` 供拖动跟随；0 匹配或同矩形歧义平稳回退 L0 选窗并将状态标记为 `Active (Fallback to L0)`，拖拽中失目标不写入错位偏移。
- **设置窗口授权引导、双语界面与签名说明**（`Sources/MikoPetCore/Localization.swift`、`Sources/MikoPet/MikoPetApp.swift`、`Sources/MikoPet/PrivacyPermissions.swift`）：
  - 「设置… → 常规外观」提供 `语言 / Language` 选项（默认`跟随系统`，支持随时切换`简体中文` / `English` 并持久化，即时生效无需重启），覆盖全部菜单项、状态头、尺寸档位、可选增强状态与引导文案。
  - 「设置… → 隐私与增强」显示实时状态，提供显式授权请求、一键打开系统设置（深链失败自动展示手动路径）及 Input Monitoring 重启生效说明。
  - 若使用默认 ad-hoc 签名重编应用，CDHash 变化可能导致已授 L1/L2 权限失效；长期使用可选权限时建议先按 `Scripts/setup_local_signing.sh --create` 配置持久化本地签名证书，再通过 `Scripts/install_app.sh` 安装并原地更新至 `/Applications/MikoPet.app`（详见 [docs/changes/app-icon-and-local-install.md](docs/changes/app-icon-and-local-install.md)）。

## 已确认的 v1 产品决策

1. **代理状态默认作用域**：默认采用**全局全部工作区聚合**视图，同时在设置窗口（`Orca 联动`）保留**仅当前聚焦工作区**切换选项（已在 M3 实装并持久化，现已迁入原生设置窗口）。
2. **键盘/鼠标事件与代理状态共存策略**：不强制二选一互斥；M2 建立的右上角轻量叠加角标机制已同时服务 M3 实时代理状态与 M4 键盘敲击节奏同步，让键鼠互动反馈与重要代理状态（如等待回复、新触发失败、待阅）同时可见。
3. **默认展示模式**：默认**全桌面常驻**显示，同时在设置窗口（`常规外观`）保留**仅 Orca 前台吸附并在非前台时自动隐藏**切换选项。

## 常用命令

```bash
# 1. 运行严格零警告全量单测（覆盖核心仲裁、时间陪伴、视频包解析/只读事务保护、设置内嵌动作预览与主宠隔离、macOS 外观切换、Orca 同步与手账）
swift test -Xswiftc -warnings-as-errors

# 2. 检查 C 运动模块零警告与 Shell 脚本语法
clang -fsyntax-only -Wall -Wextra -ISources/MikoMotion/include Sources/MikoMotion/MikoMotion.c
bash -n Scripts/build_app.sh Scripts/setup_local_signing.sh Scripts/install_app.sh

# 3. 构建、校验内置视频包并严格验签打包 dist/MikoPet.app（默认 release；可传 --debug）
bash Scripts/build_app.sh --release
plutil -lint dist/MikoPet.app/Contents/Info.plist
codesign --verify --deep --strict dist/MikoPet.app
dist/MikoPet.app/Contents/MacOS/MikoPet --verify-video-pack dist/MikoPet.app/Contents/Resources/VideoPack

# 4. （可选）一次性创建持久化本地代码签名证书（保留稳定签名身份跨重建不变，不会自动改动 Keychain）
bash Scripts/setup_local_signing.sh --create

# 5. 一键打包、验签、原子安装/原地更新到 /Applications/MikoPet.app 并重启（默认拒绝 ad-hoc 防签名身份漂移）
bash Scripts/install_app.sh
# 如需安装到其他目录（例如 ~/Applications）或仅替换不重启：
bash Scripts/install_app.sh --dest ~/Applications --no-launch

# 6. 直接运行内置视频包的 dist 产物（零权限开箱即用）或指定临时外部视频包启动
open dist/MikoPet.app
open -n dist/MikoPet.app --args --video-pack ~/Desktop/miko-video-pack

# 7. 原生无 ffmpeg 抠像批量制作透明视频包、打包精简运行包、校验与导出审片（提示词与命名见 docs/miko-video-prompts.md）
dist/MikoPet.app/Contents/MacOS/MikoPet --ingest-batch ~/Desktop/miko-raw ~/Desktop/miko-video-pack --key magenta --strict-quality
dist/MikoPet.app/Contents/MacOS/MikoPet --package-video-pack ~/Desktop/miko-video-pack ~/Desktop/miko-video-pack-clean
dist/MikoPet.app/Contents/MacOS/MikoPet --verify-video-pack ~/Desktop/miko-video-pack
dist/MikoPet.app/Contents/MacOS/MikoPet --render-video-preview ~/Desktop/miko-video-pack ~/Desktop/miko-preview.png
```

## 隐私红线

- **全版本严守纯 L0 零隐私权限底线**：永不请求、不链接、不调用任何辅助功能（AX）、输入监控（`CGEventTap`）或录屏权限，已彻底移除旧 L1/L2 相关代码。
- **绝不记录、持久化或缓存敏感对话与工具载荷**：永远不写入或缓存 `prompt`、`toolInput`、`lastAssistantMessage` 等内容；陪伴手账与今日小结仅在本机存储日期键、匿名整数计数与时段/互动枚举，绝不存储路径、工作区名或文本内容。
- **可选 Token 速度监控默认关闭且严格白名单只读**：默认关闭且零调用；启用后仅按嵌套 `Decodable` 白名单与只读 SQLite VFS 提取速度与轻量元数据，绝不解码或缓存对话正文、工具入参或本地文件路径，不自动创建 `~/.config/tokspeed.json`，远端 SSH 仅以 `StrictHostKeyChecking=yes` 连接已信任主机且不改写 `~/.ssh/known_hosts`，锁屏、休眠或关闭时彻底停采归零唤醒。

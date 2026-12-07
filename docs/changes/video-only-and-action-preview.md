# 全面收敛原生透明视频引擎、内置视频包与独立动作预览窗口变更记录

- **日期**：2026-12-07
- **工作树**：`/Users/poco/orca/workspaces/orca-pets/video-only-preview`
- **当前分支**：`poco0222/video-only-preview`（基线 `main feb680ca16f619ba4c3906e00bccb89430fe98c9`，衔接 [video-playback-speed.md](./video-playback-speed.md)）
- **被验产物**：`dist/MikoPet.app`（Release 构建并严格验签，`MikoPet Local Dev`），内置 `dist/MikoPet.app/Contents/Resources/VideoPack`（1 `manifest.json` + 24 条 512×512 透明 HEVC `.mov`）

## 1. 目标与已确认边界

在确认原生 `HEVC-with-Alpha` 视频方案稳定跑通后，彻底剥离原 2D 透明图集（`sprite2D` / OpenBone）渲染模式，并将设置页面的动作预览升级为独立原生预览窗口，确保预览完全不影响桌面上正在运行的真实 Miko。

用户确认的 3 项产品边界：
1. **D1 彻底清理旧渲染资产与代码**：一并移除旧 2D 渲染代码、旧单测、`Assets/states/`、`Assets/badges/`、`Assets/miko-animations.json`、`Assets/miko-fox-animated.png`、`Art/` 与 `.agents/skills/miko-animation-review/`，仅保留 `Assets/AppIcon.png`（历史保留在 Git）。
2. **D2 内置视频包开箱即用**：将本机 24 条透明成片迁入仓库 `Assets/VideoPack/`（仅 25 个运行必需文件，不含 sidecar png/json/report），由 `Scripts/build_app.sh` 打包进 `dist/MikoPet.app/Contents/Resources/VideoPack` 并逐帧校验，同时保留外部视频包选择、单片/目录导入与一键恢复内置包能力，且严格保护已签名内置资源不被改写。
3. **D3 原生独立动作预览窗口与设置页整合**：新增可拖动独立原生预览小窗（贴设置窗弹出、支持浅/深/透明底切换、重播、接力演示收尾），按当前视频包实际槽位与变体预览且完全独立于主宠；将视频包管理、动作速度、互动气泡整合进设置页并精简菜单；彻底移除旧的「设置窗旁临时搬动真实 Miko（`temporaryBesideSettings`）」与主宠 `previewStateOverride`。

## 2. 实际改动

- **旧 2D 渲染与资产彻底剥离**：
  - 删除 `Art/`、`.agents/skills/miko-animation-review/`、`Assets/states/`、`Assets/badges/`、`Assets/miko-animations.json`、`Assets/miko-fox-animated.png`，清理 `.gitignore` 中过时的 `Art/` 忽略项。
  - 删除 `Sources/MikoPet/SpriteSheet.swift`、`Sources/MikoPetCore/{AnimationManifest,SpriteAnimator,DragGrip,BadgePNG}.swift` 及 8 套旧 2D 专项测试；精简 `Sources/MikoMotion/MikoMotion.{h,c}` 仅保留 `MikoSway` 与 `miko_sway_step`，在 `Package.swift` 中移除 `MikoPet` 对 `MikoMotion` 的直接依赖。
  - 新增 `Sources/MikoPetCore/PetStateName.swift` 承载纯视频语义状态；精简 `PetStateController`、`IdleCompanionEngine`、`PetDirector`、`TypingRhythmEngine`、`WindowPlacement`、`OrcaPolling`、`EnhancementControllers`、`PetPreferences`、`PetPanel` 与 `MikoPetApp`，移除旧角标、手动帧、步态、探边、着陆长帧、渲染切换、主宠预览门控及临时窗旁展示逻辑。
  - 无损承接两项情绪机制：在 `VideoPackManifest` 新增可选 `drinkingFirstSipSeconds`（经实测 `drinking-tea.mov` 144 帧 24 fps 标定于零基第 76 帧，即 `76/24 s`），打断时直接读取主宠当前 `AVPlayerItem` 媒体时间比较，重导对应片时自动清标记；在 `VideoPetView.tickSway` 新增主宠专属 `onSwayLeanChanged` 回调上报真实倾角给 `DragShakeDetector.noteLean`。
- **内置 `Assets/VideoPack/`、安全打包与只读保护**：
  - 迁入 `Assets/VideoPack/`（1 `manifest.json` + 24 条 `.mov`，与源包 24/24 SHA-256 一致）。
  - `Sources/MikoPet/VideoCommands.swift` 与 `MikoPetApp.swift` 移除废弃 `--verify-assets` / `--package-assets` / `--renderer`（传参均非零退出并输出 Usage），保留 4 条离线视频命令与 `--video-pack <dir>` 启动参数，新增 `--package-video-pack <src> <dst>`（仅拷贝声明普通文件数据、消除软链接、拒绝重叠与非空目标）。
  - `Scripts/build_app.sh` 改为在签名前的应用外暂存目录打包与 `--verify-video-pack` 逐帧校验，通过后移入 `Contents/Resources/VideoPack` 再签名验签；同步更新 `Scripts/install_app.sh` 与 `.github/workflows/ci.yml`。
  - 新增 `Sources/MikoVideoCore/VideoPackResolver.swift` 实现四级解析（CLI 临时覆盖 → 已保存外部包 → 打包 App 内置包 → 仅非打包开发期仓内 `Assets/VideoPack`）：内置包快速启动首帧，外部包异步执行完整媒体校验并在损坏时依次回退且累积诊断；启动校验期间选择无效目录且无活动包时自动恢复原候选并保留新选择失败诊断；全部启动候选失败时已受理的排队单片导入转交无包导入路径创建用户包不静默丢弃。
  - 统一在 `VideoPackResolver` / `VideoPackLibrary` / `VideoChromaIngestor` 拦截指向 `.app/Contents/Resources` 与仓库 `Assets/VideoPack`（含目录软链接别名及副产物 PNG/JSON）的任何输出；从内置只读包导入时在单次目录锁与原子 staging 事务中复制基线并发布至 `~/Library/Application Support/MikoPet/VideoPack`，CLI 临时会话导入不覆盖长期偏好，同目标重复导入在覆盖请求标识前即拒绝并保留首次发布。
- **独立动作预览窗口与设置页整合**：
  - 新增 `Sources/MikoVideoCore/VideoPreviewEngine.swift`（抽出共享倍率解析器），按 `VideoPackManifest.slots` 构建 3 组 16 项可预览目录（3 循环 + 6 单次 + 7 接力，完整覆盖 24 条 `.mov`）与确定性 `VideoPreviewPlaybackState`（循环固定变体、单次与接力收尾停末帧且 `VideoPetView` 在锁屏/解锁/显隐恢复时不重播已完结条目，快切/重播/换包/关窗由代次过滤过期回调）。
  - 新增 `Sources/MikoPet/ActionPreviewWindowController.swift`：原生可拖动独立预览小窗（贴设置窗弹出并限制于宿主屏幕内，支持浅色 / 深色 / 透明底切换、重播、有 `end` 时显示「演示收尾」、实时同步全局倍速与气泡偏好，挂起/最小化暂停、关闭与退出 `unload()` 释放全部播放器槽）。
  - 更新 `SettingsView`、`SettingsWindowController`、`SettingsPresentation`、`Localization` 与 `MikoPetApp`：侧栏使用应用图标替代启动解码缩略图；「常规外观」整合动作速度、互动气泡与视频包管理（选择/导入/恢复内置/错误诊断）；「动作预览」在主宠隐藏或吸附隐藏时依然可用；`⌘W` 优先关闭当前焦点窗口，关设置窗级联释放预览窗；精简状态栏与右键菜单；更新 `Tests/Probes/SettingsWindowProbe.swift` 及 25 个测试套件（176 项测试）。
- **权威文档同步**：更新 `AGENTS.md`、`README.md`、`docs/miko-video-prompts.md` 及本变更记录。

## 3. 验证与独立复核记录

- **联合 Shape 与独立复核替代关系**：
  - 因本次执行期间处于美东 `00:00–08:00` 禁派窗且 `claude-vm` 离线，按 `orca-development` 规范由 **Neon + Astra** 完成联合 Shape，并由**本地全新只读 Astra**（不复用 Shape 与实施会话）完成独立复核与两轮定向复验。
- **三轮独立只读复核闭环**：
  - **Round 1（`BLOCK`）**：确认旧 2D 剥离、内置 24 条 MOV 完整性、独立预览与双窗隔离、主宠仲裁与隐私符号审计均通过；检出 4 项阻断（启动时外部包媒体损坏未回退、CLI 只读包导入覆盖长期偏好、同目标并发首次导入作废首次发布、公开离线输出未拦截已签名资源目录）。
  - **Round 2（`BLOCK`）**：确认阻断 2、3、4 及阻断 1 的 4 个损坏回退反例全部闭合；隔离只读探针检出异步启动校验引入的 2 个失败时序（启动校验期选无效目录后未自动恢复原可用候选；全部启动候选失败时清空了排队单片导入）。
  - **Round 3（`APPROVE`）**：确认上述 2 个启动失败时序全部闭合（5 种情形先复现失败后转绿），无剩余阻断。
- **最终交付必检（文档收口后在目标工作树实跑）**：
  - `bash -n Scripts/build_app.sh Scripts/setup_local_signing.sh Scripts/install_app.sh`：全部 exit 0。
  - `clang -fsyntax-only -Wall -Wextra -ISources/MikoMotion/include Sources/MikoMotion/MikoMotion.c`：exit 0，零诊断。
  - `swift test -Xswiftc -warnings-as-errors`：**176 / 176 项测试（25 个套件）全部通过**，零 Swift 源码警告。
  - `bash Scripts/build_app.sh --release`、`plutil -lint dist/MikoPet.app/Contents/Info.plist`（`OK`）、`codesign --verify --deep --strict dist/MikoPet.app`（`MikoPet Local Dev`）：全部 exit 0。
  - `dist/MikoPet.app/Contents/MacOS/MikoPet --verify-video-pack dist/MikoPet.app/Contents/Resources/VideoPack`：exit 0，24 条 512×512 透明 HEVC 共 3,288 帧，`errors = {}`；源目录、仓库 `Assets/VideoPack` 与打包成品 24/24 MOV 逐字节 SHA-256 一致，两份内置包均恰为 25 个普通文件。
  - 原生窗口探针（`Tests/Probes/SettingsWindowProbe.swift`）：验证设置/预览窗口双语标题、侧栏分栏、4 种第一响应者 `Esc`/`⌘W` 路由、透明/浅/深背景属性、首次定位及关窗 `slots=0` 释放。
  - 隔离签名 `.app` 副本 CLI 保护实测：12/12 次写入尝试全部退出 1，29 个普通文件路径与 SHA-256 前后一致，严格验签通过。
  - 隐私符号审计（`nm -u dist/MikoPet.app/Contents/MacOS/MikoPet`）：1,100 个未定义符号中禁止列表命中 `0`。
- **留存未实测边界**：
  - GitHub Actions CI（`Build & Test`）将在提交推送并建 PR 后由远端流水线验证；
  - `macOS 14` 实机、长时间物理合盖休眠功耗，以及真实桌面壁纸透出预览窗透明底的目视像素观感待用户本机实测验收。

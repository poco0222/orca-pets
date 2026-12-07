# 原生透明视频引擎（`videoAlpha`）播放层分级调速变更记录

- **日期**：2026-12-07
- **仓库**：`/Users/poco/Projects/orca-pets`
- **当前分支**：`poco0222/video-playback-speed`（基线 `main fee8c7d`）
- **被验产物**：`dist/MikoPet.app`（Release 构建并严格验签，`MikoPet Local Dev`），以及本地 24 条 24 fps 透明视频包 `/Users/poco/Library/Application Support/MikoPet/VideoPack`（只读校验，全部 74 文件哈希未变更）

## 1. 目标与验收条件

- 在零触碰经典 2D 透明 HEIC 图集与严守 L0 零权限、隐藏/锁屏/休眠/停稳零唤醒、`MikoVideoCore` 纯值类型与确定性重放、旧 v1 视频包向后兼容红线的前提下，解决 Google Flow 24 fps 4–8 秒成片（尤其是 4–6 秒过渡段与 5 秒即时点击反馈）体感偏慢的问题：
  1. **分级节奏预设与清单可选覆盖**：新增 `VideoPlaybackTempo`（`original` / `lively` 默认 / `brisk`）与 `VideoPackManifest.playbackRates`（可选 `transitions`、`slots`、`clips`，校验区间 `0.25...4.0` 及槽位/路径合法性，旧包缺省自动向后兼容，增量入库保持既有倍率）。
  2. **导演引擎确定性倍率解析与实时切速**：`VideoDirectorEngine` 为每条 `VideoPlaybackCommand` 解析 `playbackRate`（`original` 恒为 `1.0×`；覆盖优先级 `clips > transitions > slots > 内置语义分级`；`brisk` 对显式覆盖按 `×1.18` 四舍五入至两位小数并钳制在 `0.25...4.0`）；`setTempo(_:)` 原地刷新当前指令倍率并保持阶段与循环预测确定性。
  3. **播放器无缝倍速、实时调速与状态栏切换**：`VideoPetView` 基于 `AVPlayer.defaultRate` 统一驱动播放、循环与 `preroll(atRate:)`，回调传递最新 `slot.command`，支持实时更新活跃/待显/延迟与备用预载槽倍率且不唤醒暂停/隐藏/停稳拖拽播放器；`PetPreferences` 持久化所选节奏，视频模式状态栏菜单新增中英双语「动作速度 / Playback speed」子菜单（经典模式菜单保持扁平不变）。
  4. **回归验证与独立复核**：补齐清单、导演引擎与真机 `AVQueuePlayer`/`AVPlayerLooper` 跨循环倍率保持及实时切速测试，通过全套 `AGENTS.md` 必检与 `claude-vm` 独立只读复核。

## 2. 实际改动

- **清单与核心导演引擎**（`Sources/MikoVideoCore/{VideoPackManifest,VideoDirectorEngine}.swift`）：
  - 新增 `VideoPlaybackTempo`（`original` / `lively` / `brisk`）与可选 `VideoPlaybackRates`（`transitions` / `slots` / `clips`，`validRange = 0.25...4.0`），接入 `VideoPackManifest` 解码与严格校验（旧 v1 清单缺省解码为 `nil`）。
  - `VideoPlaybackCommand` 新增 `playbackRate: Double`；`VideoDirectorEngine` 新增 `tempo`（默认 `.lively`）与 `setTempo(_:)`，内置 5 档语义分级倍率：
    - 过渡段（`intro` / `outro` 及 `startled` 单次 `sleep-end`）：`1.0 / 1.6 / 1.9`
    - 即时互动单次动作（`clickWave` / `pokeBody` / `touchTail` / `cheer`）：`1.0 / 1.45 / 1.7`
    - 活跃循环与状态（`working` / `petted` / `pouting` / `dragged` / `review` / `failed` / `waiting`）：`1.0 / 1.3 / 1.5`
    - 舒缓待机与小剧场（`idle` / `idleVignette`）：`1.0 / 1.15 / 1.3`
    - 熟睡循环（`sleeping` loop）：`1.0 / 1.0 / 1.1`
- **原生倍速播放与实时热切换**（`Sources/MikoVideo/VideoPetView.swift`）：
  - `Slot` 改为可变 `command`，在初始化、`startPlaying()` 与 `prerollIfReady()` 统一使用 `Float(command.playbackRate)`；循环结束与单次完成回调改传 `slot.command`，保证实时切速后仍与 `VideoDirectorEngine.command` 精确匹配。
  - 新增 `updateActiveCommand(_:)`：实时同步 `deferred`、当前或 `pending` 槽位的 `command` 与 `defaultRate`（仅在可见、非 `pending`、非停稳拖拽且 `player.rate > 0` 时更新 `player.rate`，绝不误唤醒静默播放器），淘汰旧悬停预载并刷新后继预载槽。
  - `preload(_:root:hover:)` 对同文件同循环属性的备用槽原地更新 `command`、`defaultRate` 并重做 `preroll(atRate:)`，避免切速时重建播放器。
- **持久化与双语菜单**（`Sources/MikoPet/{PetPreferences,MikoPetApp}.swift`）：
  - `PetPreferences` 新增 `videoPlaybackTempo`（键 `mikoPet.videoPlaybackTempo`，默认 `.lively`）。
  - `AppDelegate` 在 `installVideo` 注入已保存节奏，仅在透明视频模式显示状态栏「动作速度 / Playback speed」子菜单（原速 `1.0×` / 灵动（推荐）/ 轻快），切换时持久化偏好、清空 `preparedReturn` 并即时刷新活跃播放与预载。
- **回归测试补齐**（`Tests/MikoPetTests/Video{PackManifest,DirectorEngine,Revision}Tests.swift`）：
  - 新增 8 项回归用例（全套测试由 236 项增至 **244 项**），覆盖旧清单兼容、倍率校验边界、全语义分级与覆盖优先级/缩放钳制、`setTempo` 预测一致性、真机 `AVQueuePlayer` + `AVPlayerLooper` 跨 `>= 2` 轮循环保持 `1.15/1.30` 与 `1.80/2.12`、实时菜单切换不重建图层/播放器、备用槽原位重 `preroll`、悬停预载回收、隐藏/延迟/停稳拖拽零唤醒与恢复新倍率，以及 `importClip` 保留既有 `playbackRates`。

## 3. 验证与独立复核记录

- **交付必检（2026-12-07 实跑全部退出 0）**：
  - Shell 语法检查（`bash -n Scripts/build_app.sh && bash -n Scripts/setup_local_signing.sh && bash -n Scripts/install_app.sh`）：退出 0。
  - C 运动模块零警告检查（`clang -fsyntax-only -Wall -Wextra -ISources/MikoMotion/include Sources/MikoMotion/MikoMotion.c`）：零诊断退出 0。
  - 严格 Swift 全量单测（`swift test -Xswiftc -warnings-as-errors`）：**244 / 244 项测试（29 个套件）全部通过**，零 Swift 源码警告（本机 CLT 存在 2 条既有的缺失搜索路径链接器告警）。
  - Release 构建、资产校验与严格验签：`bash Scripts/build_app.sh --release`、`plutil -lint dist/MikoPet.app/Contents/Info.plist`（`OK`）、`dist/MikoPet.app/Contents/MacOS/MikoPet --verify-assets Assets`（`Verified manifest v4, 31 states, 4 badges.`）与 `codesign --verify --deep --strict dist/MikoPet.app` 全部退出 0。
  - 既有 24 条真片视频包只读校验：`dist/MikoPet.app/Contents/MacOS/MikoPet --verify-video-pack "/Users/poco/Library/Application Support/MikoPet/VideoPack"` 24/24 通过（`errors: {}`），全部 74 个文件前后 SHA-256 逐一匹配。
- **远端 `claude-vm` 独立只读复核（`claude-opus-5-5`）**：
  - 结论：**`APPROVE`（0 阻断）**；核实倍率优先级、`brisk` `×1.18` 舍入钳制、`setTempo` 确定性、`defaultRate`/`preroll` 联动、`slot.command` 回调一致性、停稳/隐藏零唤醒、双语菜单隔离与旧包兼容均满足规范与红线。
  - 协调者补充核查 `VideoPetView.swift` 全文确认无残留硬编码 `rate = 1` 或 `preroll(atRate: 1)`。
- **实机安装与主观手感验收**：
  - 经 `bash Scripts/install_app.sh` 原地更新安装至 `/Applications/MikoPet.app`（`MikoPet Local Dev` 签名身份保持不变）并重启运行，用户已完成桌面实机三档手感体验确认。
- **留存未实测边界**：
  - GitHub Actions CI 运行结果将在提 PR 后由 `Build & Test` 流水线验证；`macOS 14` 实机与长期物理锁屏/休眠功耗延续既有未测边界。

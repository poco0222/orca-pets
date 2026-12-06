# 原生透明视频引擎（HEVC-with-Alpha）与无 `ffmpeg` 抠像入库管线变更记录

- **日期**：2026-12-06
- **仓库**：`/Users/poco/Projects/orca-pets`（工作树 `/Users/poco/orca/workspaces/orca-pets/miko-video-engine`）
- **当前分支**：`poco0222/miko-video-engine`（基线 `main 640fe03`）
- **被验产物**：`dist/MikoPet.app`（release 构建并严格验签，`MikoPet Local Dev`）

## 1. 目标与验收条件

- 在零破坏既有经典 2D 透明 HEIC 图集（v1–v4 全 31 态）与 L0 零权限/隐私红线的前提下，为 MikoPet 新增**原生 macOS HEVC-with-Alpha 透明视频播放引擎**与**零外部 `ffmpeg` 依赖的原生色度抠像入库 CLI**，让用户可直接将外部 AI 视频模型（如 Google Flow `Omni 1.2 Flash`、即梦 Seedance、可灵 Kling 等）生成的洋红幕/绿幕视频一键转化为标准桌宠视频包并运行。
- 验收条件：
  1. `MikoVideoCore` 为纯值类型与可注入确定性随机种子设计，覆盖视频包清单与路径边界安全校验、基于透明通道采样的头/身/尾三区命中（`alpha >= 128`）、循环池防近期重复与 `start → loop → end` 三段接力导演引擎。
  2. `MikoVideo` 基于原生 `AVQueuePlayer` + `AVPlayerLooper` + `AVPlayerLayer` 实现双槽预载与 120 ms 交叉淡化、旋转元数据（`preferredTransform`）显示方向适配、拖拽倾角弹簧与停稳停解码、隐藏/锁屏/休眠零活跃解码器和零定时器唤醒。
  3. 原生离线 CLI（`--ingest-video`、`--ingest-batch`、`--verify-video-pack`、`--render-video-preview`）基于 `AVFoundation` / `VideoToolbox` 实现洋红幕/绿幕四边连通域洪泛保护与去溢色（保护 Miko 薄荷绿卫衣与翡翠绿瞳孔不误抠）、512×512 脚底归一化、完全出画裁边统计、硬编 HEVC-with-Alpha `.mov`、严格包目录防软链接越界校验与 128 pt 深浅底审片导出。
  4. 应用支持默认经典图集启动、`--renderer video --video-pack <目录>` 临时启动（不覆盖持久化偏好且模式往返保留临时包）、状态栏菜单切换与导入/短气泡开关，以及窗口拖放 `.mp4`/`.mov`/视频包目录。
  5. 全套 `AGENTS.md` 必检通过、独立只读复核全部阻断闭合，并以真实外部 AI 成片完成端到端入库与审片验收。

## 2. 实际改动

- **包清单与新增核心模块**：
  - `Package.swift`：新增纯值类型库 `MikoVideoCore`、媒体与播放库 `MikoVideo`，接入 `MikoPet` 与 `MikoPetTests`。
  - `Sources/MikoVideoCore/VideoPackManifest.swift`：定义 `VideoSlot`（14 槽位）、`VideoRelay`、`VideoSlots`、`VideoPackManifest` 与严格路径/目录遍历校验。
  - `Sources/MikoVideoCore/VideoTouchZone.swift`：定义头/身/尾三区椭圆与透明通道门槛（`alpha >= 128`）命中逻辑。
  - `Sources/MikoVideoCore/VideoDirectorEngine.swift`：确定性可重放视频导演引擎，支持防近期连播、三段接力与单次动作完成回落仲裁。
- **原生透明播放器与无 `ffmpeg` 抠像入库管线**：
  - `Sources/MikoVideo/VideoPetView.swift`：双槽 `AVQueuePlayer` + `AVPlayerLooper` + `AVPlayerLayer` 播放器、120 ms 交叉淡化槽身份校验、旋转元数据适配与逆变换像素命中、拖拽倾角阻尼弹簧与二维位移停稳停解码。
  - `Sources/MikoVideo/ChromaFrame.swift`、`Sources/MikoVideo/VideoChromaIngestor.swift`：四边连通域洪泛保护抠像、去溢色、脚底归一化裁切、完全出画帧统计、HEVC-with-Alpha 硬件编码与首尾无缝 MAE 质检。
  - `Sources/MikoVideo/VideoMedia.swift`、`Sources/MikoVideo/VideoPackLibrary.swift`：按显示方向回读校验视频与渲染 128 pt 深浅底审片图、文件名自动槽位归位、文件锁与目录描述符（`O_NOFOLLOW`）防历史报告软链接越界读取。
- **应用集成与文档**：
  - `Sources/MikoPet/VideoCommands.swift`、`Sources/MikoPet/MikoPetApp.swift`、`Sources/MikoPet/PetPanel.swift`、`Sources/MikoPet/PetPreferences.swift`、`Sources/MikoPet/OrcaWindowTracker.swift`：接入 4 个离线视频 CLI、双渲染后端切换、临时 `--video-pack` 会话保持、三区点击/摸头、窗口文件拖放与 Orca 快照驱动接力。
  - `Tests/MikoPetTests/Video{PackManifest,DirectorEngine,ChromaIngestor,PetIntegration,Revision}Tests.swift`：新增 5 个视频专项与复核回归测试套件。
  - `docs/miko-video-prompts.md`、`docs/changes/miko-video-engine.md`、`README.md`：补充 AI 出片提示词与 Google Flow 实战避坑指南、里程碑说明与验证记录。

## 3. 验证与独立复核记录

- **最终交付必检（2026-12-06 实跑全部退出 0）**：
  - Shell 语法检查（`bash -n` 逐个检查 `Scripts/build_app.sh`、`Scripts/setup_local_signing.sh`、`Scripts/install_app.sh`）：均退出 0。
  - C 运动模块检查（`clang -fsyntax-only -Wall -Wextra -ISources/MikoMotion/include Sources/MikoMotion/MikoMotion.c`）：零诊断退出 0。
  - 严格 Swift 全量单测（`swift test -Xswiftc -warnings-as-errors`）：**217 / 217 项测试（29 个套件）全部通过**（含 199 项既有测试、9 项首轮视频测试与 9 项复核/CI 回归测试），零 Swift 源码警告。
  - Release 构建、资产与严格验签：`bash Scripts/build_app.sh --release`、`plutil -lint dist/MikoPet.app/Contents/Info.plist`（`OK`）、`dist/MikoPet.app/Contents/MacOS/MikoPet --verify-assets Assets`（`Verified manifest v4, 31 states, 4 badges.`）与 `codesign --verify --deep --strict dist/MikoPet.app` 均退出 0。
  - GitHub Actions `macos-26` CI 挂死与竞态修复：首轮因虚拟化 runner 缺乏硬件 HEVC-with-Alpha 编码器且 3 核虚拟机下 Swift 协作线程池仅有 3 条线程，并发单测将全部协作线程占满在 `AVAssetReaderTrackOutput.copyNextSampleBuffer()`（经 CI Run `47621313356` 线程采样与本机 14 核 18 路并发复现确认，经典读接口与 macOS 26 `outputProvider.next()` 均会触发协作池饥饿死锁）；现已改为 `EnableHardwareAcceleratedVideoEncoder`（真机优先硬编、VM/CI 自动回退原生软编）、将 `VideoReader` 与 `MovieWriter` 的全部同步 AVFoundation 读写与取消隔离到独立私有串行 `DispatchQueue`（带 `autoreleasepool` 与状态/取消检查）、修复 `VideoPetView` `copyPixelBuffer` 缓冲持有、移除 `revealIfReady()` 对异步 `slot.transform` 的多余切换门控并改为先同步挂载 `32BGRA` `AVPlayerItemVideoOutput` 再绑定 `layer.player`（避免高负载下首帧就绪后重配置解码管线导致预载层延迟提交），并补充 `softwareHEVCPreservesAlpha` 与 `concurrentReadsExceedingCoreCountDoNotStarveCooperativePool` 回归测试（14 核本机 18 路并发 0.264 s 通过）。
- **独立只读复核与定向复验闭环**：
  - 首轮独立只读复核（Codex Astra）检出 7 项阻断：交叉淡化撤层过早、单次动作结束双跳、水平/垂直拖拽停稳后继续解码、前景整体移出画布漏报、旋转元数据导致命中和审片方向错误、模式往返丢失 CLI 临时包、历史入库报告可能跨越包目录。
  - 全部 7 项阻断完成修复并补充 `VideoRevisionTests` 回归用例（7 个测试函数覆盖 12 个场景）；二轮独立只读定向复验全部通过，**首轮 7 项阻断 100% 闭合**；1080p 30 fps 300 帧素材原生入库用时 3.95 s、峰值常驻内存 175.0 MiB，回读 300 帧完整。
- **外部 AI 真片端到端实测（Google Flow · Omni 1.2 Flash + Nano Banana）**：
  - 使用仓内 16:9 洋红幕标准参考图生成全套 **16 条** 720p 无声原片（覆盖 `idle`、`clickWave`、`petted`、`pokeBody`、`touchTail`、`waiting`、`review`、`failed`、2 条 `idleVignette`，以及 `working` 与 `sleeping` 两组完整 `start → loop → end` 三段接力），经 Release 二进制 `--ingest-batch` 与 `--verify-video-pack` 全部通过（整包 48.4 MB，0 报错）。
  - 针对首轮试跑中 `work-start` 与 `review-cheer` 因大面积发散星光导致的瞬帧洋红封闭岛/色渍，改为无粒子不透明实体道具重刷并覆写入库，重导后两者 `clippedFrameCount` 均归零且 16/16 审片图深浅底目检全部干净（经验已沉淀至 `docs/miko-video-prompts.md`）。
- **留存未实测边界与后续计划**：
  - macOS 14 实机、物理锁屏/休眠长期整机功耗、跨应用透明区域点击穿透与 Finder 实际拖拽投递尚未真机测量（当前在 macOS 27.3 Apple Silicon 实测通过）。
  - 视频模式切换与选包当前提供状态栏菜单、拖放与启动参数入口，独立设置窗口（`SettingsView.swift`）的视频配置页留待后续迭代补齐。

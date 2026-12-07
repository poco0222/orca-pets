# 原生透明视频引擎（`videoAlpha`）幕布抠像修复与 P0 “活人感”调优变更记录

- **日期**：2026-12-07
- **仓库**：`/Users/poco/Projects/orca-pets`（工作树 `/Users/poco/orca/workspaces/orca-pets/video-alpha-tuning`）
- **当前分支**：`poco0222/video-alpha-tuning`（基线 `main 74a4236`）
- **被验产物**：`dist/MikoPet.app`（Release 构建并严格验签，`MikoPet Local Dev`），以及全套 24 条 720p 洋红幕原片重建后的本地视频包 `/Users/poco/Library/Application Support/MikoPet/VideoPack`

## 1. 目标与验收条件

- 在零触碰 OpenBone 经典 2D 图集逻辑与严守 L0 零权限、隐藏/锁屏/休眠/停稳零唤醒、`MikoVideoCore` 纯值类型与确定性时钟/种子、旧包向后兼容红线的前提下，对 `videoAlpha` 引擎完成两项集中调优：
  1. **幕布抠像、HEVC 编码与整包统一锚点修复**：根治内部封闭洋红孔洞、外轮廓粉/灰残边与半透明残晕、悬浮半透明道具染粉（如 `sleep-loop` 白字 `Z`）；显式配置 HEVC-with-Alpha 预乘通道模式与 BT.709 色彩空间并补齐硬件/软件双路解码回读单测；批处理与增量入库支持以 `idle` 脚底 + 躯干中心作为整包统一锚点；在 `IngestReport` 固化内部/边缘残留统计与严格质检门槛。
  2. **P0 “活人感”动画与交互优化**：待机循环自然轮换（KVO 驱动、零新增定时器）、修正状态语义错配与视频模式“滑动雕像”、消除交叉淡化透底虚影与接力卡顿（含 `0 ms` 接力/循环硬切、备用槽 `preroll`、三区悬停预载）、打字态最短停留与 `1.5 s` 退出防抖及 `intro` 排队保护、纯 CoreAnimation 瞬时微物理手感与抓点摇摆支点，以及多句确定性轮换自动淡出短气泡。
  3. **端到端验证与独立复核**：完成 `AGENTS.md` 全套必检、`claude-vm` 独立只读复核全部阻断闭合，以及全部 24 条真实洋红幕 `.mp4` 原片重建与深浅底审片验收。

## 2. 实际改动

- **幕布抠像、HEVC 编码、统一锚点与质检门槛**（`Sources/MikoVideo/{ChromaFrame,VideoMedia,VideoChromaIngestor,VideoPackLibrary}.swift`、`Sources/MikoVideoCore/VideoPackManifest.swift`、`Sources/MikoPet/VideoCommands.swift`）：
  - `ChromaFrame`：新增四边边缘带中位数幕布色估计 `estimateScreenColor(for:)`；对 `.magenta` 键新增全局高置信内部封闭洋红连通域剔除（`excess >= 110`、`|r-b| <= 0.35*max(r,b)`、`g <= 0.45*min(r,b)`、面积 `>= 12 px`），并对 `.green`/`.blue` 键补充严格高纯度封闭孔洞剔除（`excess >= 130` 且其余通道 `<= 35%`、面积 `>= 12 px`，解决软件 H.264 压断双鞋窄缝场景且完全保护 `maxEx = 59` 的绿卫衣/绿瞳）；将外部背景与剔除孔洞合并做自适应半径 `N = max(4, 0.6% × width)` 膨胀；对主体边缘（死区 `lo = 36`）与小面积独立悬浮连通域（`lo = 12`）执行无 `30/255` 死下限的连续软抠像、前景反混合与去溢色钳制（保护薄荷绿卫衣、绿瞳、橙发、白袜与浅粉腮红）；非洋红键额外对四边弱连通且 `excess >= 96` 的窄缝执行柔边去溢色；`primaryAnchor()` 水平中心改为中段躯干带均值，新增 `chromaResidualMetrics(for:)`。
  - `VideoMedia`：`MovieWriter` 为 `.hevcWithAlpha` 显式写入 `kVTAlphaChannelMode_PremultipliedAlpha` 与 BT.709 色彩配置（并在 `CVPixelBuffer` 附加对应附件）；`MovieInspection.inspect` 回读全部解码帧统计 `ChromaQualityStats` 与 `VideoChromaQualityGate` 判定。
  - `VideoPackManifest` / `VideoChromaIngestor` / `VideoPackLibrary` / `VideoCommands`：新增可选持久化 `VideoReferenceAnchor`（兼容缺省该字段的旧 v1 清单）与可选 `IngestReport.chromaQuality`（兼容旧 `ingest-report.json`）；批处理默认以 `idle-breathe`（或显式 `--reference-clip`）测算整包统一锚点，增量 `importClip` 与局部 `batch` 严格沿用已有包锚点不覆盖（仅缺省锚点、显式指定或全包覆盖重建时刷新）；CLI 增量支持 `--reference-clip <path>` 与 `--strict-quality`。
- **P0 “活人感”动画与交互优化**（`Sources/MikoVideoCore/{VideoDirectorEngine,VideoSpeechBubble}.swift`、`Sources/MikoVideo/VideoPetView.swift`、`Sources/MikoPet/{VideoCommands,PetPanel,MikoPetApp}.swift`）：
  - `VideoDirectorEngine`：保持纯值类型、确定性种子与注入式单调时钟 `now: TimeInterval`；新增 `loopCompleted(now:)` / `peekNextLoopCommand(now:)` 实现 `idle-breathe` 每 2–4 轮在循环边界以 `0 ms` 切入 `idle-ear-play` 或偶发 `idleVignette` 后自然回切；`intro → loop`、`loop → outro` 与循环边界切段统一 `crossfadeMs = 0`；未播完 `intro` 收到非打断退出改为排队；手动打字触发的 `working` 仅在回落 `idle`/`idleVignette` 时执行 `start + >= 1 轮 loop` 最短停留与 `1.5 s` 退出防抖，用户点击/摸头与 Orca 状态告警立即取消防抖走正常收尾段。
  - `VideoCommands` / `MikoPetApp` / `PetPanel`：新增 `VideoActivityRequest` 精确映射 `drinking → drinking-tea`、`sneakSnack → sneak-snack`、`peeking/listening/tailGrooming → idle-ear-play`、`stretching`（单次完成）、`startled → sleep-end`（单次不重播）；视频模式无走路片段时拦截 `strollTimer` 水平位移与拖拽贴边 `edgePeek` 窗口位移；同槽位切换新活动允许重播；单击/双击不再使用硬打断，仅拖拽传 `interrupt: true`；三区悬停预载接入空闲备用槽，打字退出防抖使用单次可撤销定时器且在隐藏/锁屏/休眠/卸载/拖拽时立即销毁。
  - `VideoPetView` / `VideoSpeechBubble`：保留 `canvas` 图层结构，交叉淡化保持旧层 `opacity = 1` 仅淡入顶层新层（`easeInEaseOut`）后撤旧层，`0 ms` 硬切立即撤旧层；观测 `AVPlayerLooper.loopCount` KVO 驱动待机轮换（零定时器）；备用槽就绪后执行 `preroll` 并在停止/隐藏时取消；纯 CoreAnimation 实现 120 ms 点击轻压弹、摸头轻晃、松手落地弹跳，并将拖拽摇摆支点移至抓点（停稳复原）；新增 `VideoSpeechBubble` 多句确定性轮换，气泡按文本自适应尺寸并于入场约 2.5 s 后 CA 自动淡出（兼容 `showsSpeechBubble` 开关）。
- **回归测试补齐**（`Tests/MikoPetTests/Video{ChromaIngestor,DirectorEngine,PackManifest,PetIntegration,Revision}Tests.swift`）：新增 19 项回归用例（全套测试由 217 项增至 236 项），覆盖内部封闭洋红/绿/蓝高纯度孔洞、悬浮白字反混合、绿卫衣/绿瞳/腮红保护、HEVC-with-Alpha 硬件与软件 BT.709 预乘回读、整包锚点与增量锚点保护、旧清单/旧报告兼容、严格质检门槛、待机确定性轮换、打字防抖与互动/告警即时响应、交叉淡化旧层不透底、视频模式零散步位移、抓点支点拖拽及纯 CA 微物理与气泡淡出。

## 3. 验证与独立复核记录

- **交付必检（2026-12-07 实跑全部退出 0）**：
  - Shell 语法检查（`bash -n Scripts/build_app.sh Scripts/setup_local_signing.sh Scripts/install_app.sh`）：退出 0。
  - C 运动模块零警告检查（`clang -fsyntax-only -Wall -Wextra -ISources/MikoMotion/include Sources/MikoMotion/MikoMotion.c`）：零诊断退出 0。
  - 严格 Swift 全量单测（`swift test -Xswiftc -warnings-as-errors`）：**236 / 236 项测试（29 个套件）全部通过**，零 Swift 源码警告。
  - Release 构建、资产校验与严格验签：`bash Scripts/build_app.sh --release`、`plutil -lint dist/MikoPet.app/Contents/Info.plist`（`OK`）、`dist/MikoPet.app/Contents/MacOS/MikoPet --verify-assets Assets`（`Verified manifest v4, 31 states, 4 badges.`）与 `codesign --verify --deep --strict dist/MikoPet.app` 全部退出 0。
- **远端 `claude-vm` 独立只读复核与定向复验闭环**：
  - 首轮独立只读复核（`claude-vm` `claude`）结论 `REQUEST_CHANGES`，检出 2 项阻断：
    - **B1**：打字态 `working` 防抖与最少 1 轮循环误拦点击/摸头及 Orca `review`/`failed`/`waiting` 告警；
    - **B2**：向已有 `referenceAnchor` 的包增量导入 `idle` 片段会覆盖原锚点引发缩放漂移。
  - 全部 2 项阻断完成定向修复与先失败后通过的回归验证（全量单测增至 235 项），二轮 `claude-vm` 独立只读定向复验结论 **`APPROVE`**，阻断 100% 闭合。
- **全套 24 条真实洋红幕 `.mp4` 原片重建与对比验收**：
  - 从用户 Google Flow 项目完整取回并逐帧相关性验证匹配全部 24 条 1280×720 原片，使用 Release 二进制执行 `--ingest-batch --strict-quality` 重建 `/Users/poco/Library/Application Support/MikoPet/VideoPack`（整包 `75 MB`，统一锚点取自 `idle-breathe.mp4`：`centerX=0.5042`、`footY=0.8486`、`subjectHeight=0.6486`），`--verify-video-pack` 24/24 通过（`errors: {}`），全部 24 条通过默认严格门槛（内部残留 `≤ 12`、边缘溢色 `≤ 64`）：
  - 全包单帧内部洋红残留峰值总和由 **`2,071 px → 9 px`**（降幅 **99.6%**），边缘溢色峰值总和由 **`1,056 px → 209 px`**（降幅 **80.2%**）；关键问题片段：`work-end` 内部残留 `768 → 0`、`sneak-snack` `383 → 1`、`review-cheer` `371 → 0`、`click-wave` `172 → 0`、`work-start` `118 → 3`、`pouting-start` `110 → 0`、`drinking-tea` `68 → 1`、`failed-rain` `41 → 3`、`sleep-loop` 边缘溢色（悬浮白字 `Z`）`407 → 7`。
  - 24 条全量深浅底审片图目检确认白字 `Z`、金色糖果星光、雨云荷叶伞、腋下/双腿间封闭区与跨片段脚底基准/人物比例全部稳定干净（`failed-rain` 因统一站高放大后头顶迷你雨云在 4 帧轻触画布上沿 1 px，主体与荷叶伞均完整无裁切）。
- **留存未实测边界**：
  - 实机桌面人工目测连续交互手感（点击轻压弹、摸头轻晃、抓点摇摆、松手落地弹跳与 2.5 s 气泡观感）留待用户运行新版应用确认；macOS 14 实机与物理锁屏/休眠长期整机功耗延续既有未测边界。

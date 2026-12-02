# M6 · 18 态全量 30 帧升级与分状态按需加载变更记录

- **日期**：2026-12-02
- **仓库**：`/Users/poco/Projects/orca-pets`
- **基线**：`HEAD bbd0967`（衔接 [m5-scheme-c-character-redesign.md](./m5-scheme-c-character-redesign.md)）
- **被验产物**：`dist/MikoPet.app`（release 构建、ad-hoc 签名并严格验签，`arm64` UUID `A39A186C-82A4-3463-932D-862C965230C7`）

## 1. 目标与验收条件
- 将全部 18 个桌宠状态从 4–6 帧单表（共 80 帧，`3072×9216` PNG，磁盘 16 MB、常驻解码约 108 MiB）升级为 **每态 30 帧（共 540 帧）** 的真逐帧动画（路线 B2：每态绘制 15 张连贯加密原画 → 原生 Apple Silicon `VideoToolbox` 共享光流双通道 + 防重影护栏做 `2×` 补帧）。
- 重构资源与播放引擎以控制内存与保持高帧率流畅度：
  - `AnimationManifest` 升级至 schema `v3`（每态独立帧表、严格路径安全校验与符号链接逃逸拦截），同时保持对历史 `v1`（9 态）与 `v2`（18 态单图）清单的向后兼容；
  - `SpriteSheet` 改为启动仅解码 `idle`、按需解码其余状态、4 态有界 LRU 缓存（4 态驻留上限约 `67.5 MiB`）与启动后后台预热 `petted` / `waving` / `dragged`；
  - `SpriteAnimator` + `MikoPetApp` 引入单调截止点帧时钟 `FrameClock`，30 FPS 播放期消除累计定时器漂移、休眠/隐藏恢复时夹紧陈旧延迟防跳帧爆发，并严格保持隐藏/锁屏/休眠/手动敲键/一次性末帧停顿零唤醒；
  - 通过清单 `typingPoseFrames`（`[0, 6, 10, 12, 22]`）与 `landingHoldFrameIndex`（`29`）解耦 `TypingRhythmEngine` 固定帧索引与 `jumping` 双击提前回落判定；
  - `Scripts/build_app.sh` 支持暂存装配、全态校验与 v2 / v3 资产打包及严格代码签名；
  - 全量 18 态 30 帧视觉验收通过：深底 `#181C24` 与浅底 `#F4F6FA` 无白边晕染、无明显重影、0 边缘裁切像素、全部 30/30 帧有效占用。

## 2. 实际改动
- **核心引擎与清单（由 Codex Astra 实施）**：
  - `Sources/MikoPetCore/AnimationManifest.swift`：扩展 schema `v3` 分状态/混合表模型、`typingPoseFrames` / `landingHoldFrameIndex` 语义映射、严格相对路径与符号链接防逃逸校验，并保留 `v1` / `v2` 兼容。
  - `Sources/MikoPetCore/SpriteAnimator.swift`：新增单调截止点帧时钟 `FrameClock` 与 4 态有界 LRU 缓存数据结构。
  - `Sources/MikoPetCore/PetStateController.swift`：支持显式 `landingHoldFrameIndex` 提前回落，同时兼容旧版长时长末帧判定。
  - `Sources/MikoPet/SpriteSheet.swift`：升级为按需解码与 4 态 LRU 缓存，启动仅解码 `idle`，后台低优先级预热 `petted` / `waving` / `dragged`，淘汰状态即时释放底层位图引用。
  - `Sources/MikoPet/MikoPetApp.swift`：接入 `FrameClock` 无漂移调度与键盘节奏语义帧映射，保持全路径零多余唤醒，隐藏时清空图元引用、显示时恢复。
  - `Scripts/build_miko_30fps_assets.swift`（新增）：零外部依赖的原生 Swift 15→30 帧构建与自检工具（静默接缝切图、Scheme-C 抠图去晕染、跨页头身比例与基线对齐、`640×480` 居中画布 `VTOpticalFlowConfiguration` + `VTFrameRateConversionConfiguration` 共享运动场 RGB+Alpha 双通道补帧、突变防重影护栏、HEIC/PNG 导出、30 帧 APNG 与深浅底 QA 接触表生成）。
  - `Scripts/build_app.sh`：升级为暂存目录组装、清单驱动选择性拷贝、全态解码校验与验签后替换旧包（替换失败时自动回滚恢复），支持 v2 / v3 资源布局且不会带入未引用或遗留格式文件。
  - `Tests/MikoPetTests/AnimationManifestTests.swift`、`Tests/MikoPetTests/SpriteAnimatorTests.swift`、`Tests/MikoPetTests/PerStateAnimationTests.swift`（新增）：覆盖 v1/v2/v3 兼容、路径逃逸拦截、30 帧键盘语义帧、显式落地停留帧、帧时钟防漂移与 LRU 淘汰释放单测。
- **全量 18 态 30 帧生产资产（核心 9 态由 Neon 统筹生图，扩展 9 态由 2 路 Codex 并行生图，统一由原生脚本编译）**：
  - `Assets/states/*.heic`（新增 18 个分态文件）：每态 `2304×1920`（6×5 @ `384×384` 透明 HEIC，单态 `1.1–1.4 MB`，18 态合计 `22 MB`）。
  - `Assets/miko-animations.json`（更新至 `version: 3`，纯分状态布局，全部 18 态均为 `frames: 30`）。
  - `Assets/miko-fox-animated.png`（更新为 30 帧透明 `idle` APNG）。
  - `Assets/miko-spritesheet.png`（删除已废弃的 16 MB v2 单图精灵表）。
- **文档**：
  - `README.md`（更新 M6 里程碑与构建命令）。
  - `docs/changes/m6-30fps-animation-upgrade.md`（本变更记录）。

## 3. 验证记录
- **美术与补帧视觉验收**：
  - 36 / 36 张 `4×2` 加密原画表逐张人工审图通过；
  - 运行 `swift Scripts/build_miko_30fps_assets.swift --format heic --frame-size 384` 编译全部 18 态，18 / 18 态均为 `2304×1920`、`30/30` 有效帧、`0` 边缘裁切像素，单态暖解码 `25–38 ms`，v3 清单往返校验通过；
  - 逐张复检全部 18 态深底（`#181C24`）30 帧接触表（以及 `running-right` 浅底对比）：暖可可描边锐利无暗底白边、无重影残影、`dragged` / `petted` / `listening` 狐尾摆动连贯无瞬移。
- **自动化测试与构建**：
  - `swift test`：**85 / 85** 项通过（11 个测试套件），含全部 18 态生产 HEIC 文件实测解码尺寸校验，以及复核回流补齐的清单符号链接边界、第 0 帧落地停留拒绝与 4 帧旧包敲键截断映射单测。
  - `swift build -Xswiftc -warnings-as-errors`：通过，0 Swift 源码警告（3 条 CLT 缺失 Xcode 搜索路径的链接器警告在未改动基线 `bbd0967` 上同样存在）。
  - `bash Scripts/build_app.sh`：输出 `Verified manifest v3 and 18 states.`，构建并严格验签 `dist/MikoPet.app`（`arm64` UUID `A39A186C-82A4-3463-932D-862C965230C7`），包内仅含 `miko-animations.json` 与 `states/*.heic`（22 MB）；另以 v2 清单 + 遗留 HEIC 临时夹具实测验证仅打包清单引用的文件（0 遗留 HEIC）。
  - 冷启动冒烟测试（直接启动包内可执行文件 2 秒后 `SIGTERM` 退出）：`stdout = 0 bytes`、`stderr = 0 bytes`。
- **独立复核（双审替代 Opus）**：
  - 因默认独立复核角色 Opus（`claude-opus-5-5`）第三方配额耗尽（实测提示 `Resets in 115h50m14s`），按规程另开两路全新只读会话（**Neon + Astra 双审**）并完成 1 轮交叉互评。
  - 首轮与互评结果：双方一致确认 1 项阻断（`build_app.sh` 冗余预拷贝导致切格式或回退 v2 时带入未引用文件），Astra 另提 3 项边界缺陷（`landingHoldFrameIndex == 0`、4 帧旧包敲键映射、清单文件本身符号链接校验）与文档措辞观察；Astra 同时实测排除了 Neon 提出的 LRU 预热顺序与混合切帧风险。
  - 回流修复与终审闭合：4 项代码边界问题均已派回 Codex 定向修复并补齐单测（81 → 85 项），文档措辞已同步修正；随后向两路独立只读复核会话（Astra 与 Neon）续派定向复验上述 4 项原反例与新打包产物，双方均返回 **PASS（0 阻断）**，独立复核正式闭合。
- **待人工实机体验**：运行 `open dist/MikoPet.app`，在桌面实际感受全部 18 态 30 帧流畅度、悬停摸头、拖拽晃荡、键盘敲击同步与菜单预览切换。

# M10 · 灵光剧场、边缘习性与匿名陪伴手账变更记录

- **日期**：2026-12-04
- **仓库**：`/Users/poco/Projects/orca-pets`
- **基线版本**：`main 9cd1b36`（M7）+ 已验收 M8a/M8b/M9 工作区改动（衔接 [m8a-organic-idle-and-badges.md](./m8a-organic-idle-and-badges.md)、[m8b-cross-state-director.md](./m8b-cross-state-director.md)、[m9-openbone-v4-and-expressive-states.md](./m9-openbone-v4-and-expressive-states.md) 与 [miko-v2-design-blueprint.md](../miko-v2-design-blueprint.md)）
- **被验产物**：`dist/MikoPet.app`（release 构建、ad-hoc 签名并严格验签，`arm64` UUID `22CC2CC7-639F-3722-A152-056DC66C9532`，Mach-O SHA-256 `dd270f03a15cbac7e2d11bd8ee29a8ce7e2ac74fe4dd50a6f62e4d67b487db9a`，应用包磁盘分配 `70788 KiB`）

## 1. 目标与验收条件
- 落地 Miko 2.0 阶段四 **M10（灵光剧场、边缘习性与长线陪伴）**：
  1. **五套 OpenBone 骨骼扩充与 31 态资产导出（Phase A）**：在全部 5 套 `.obone` 工程增量产出 8 个可选 v4 扩展态（`rain-shelter`、`cheer-jump`、`tail-grooming`、`sneak-snack`、`edge-peek-left`、`edge-peek-right`、`tiptoe-left`、`tiptoe-right`）及 `sleeping` 睡前哈欠前摇切片 `slices.yawn`（`30–41`）；更新 `export.py`、`head_region.py`、`replay_rest.py` 以支持单耳裁切兼容、全新增态 `headHitRegion` 实测、5 组 `dragPickupOffsets`（纳入 `tiptoe-left/right`）与 42 帧 `sleeping` 回放兼容；交付 9 张接触表、`128 pt` 1×/2× 剪影盲辨总卡与量化报告经 Neon 逐片审片通过；
  2. **31 态运行时接入、边缘习性与匿名陪伴手账（Phase B）**：在保持 v1（9 态）/ v2（18 态）/ v3（18 态）/ M9-v4（23 态）100% 向后兼容的前提下，接入连环阵雨 `rain-shelter`、连败翻盘 `cheer-jump → running[24..29] → review[0]`、`sleeping` 睡前哈欠前摇、`tail-grooming` 抱尾顺毛、`sneak-snack` 视图内鼠标撞见快速藏糖 `slices.hide`（零全局监听/轮询）、物理屏左右外沿 `≤ 8 pt` 贴边 `edge-peek-*`（无侧 Dock 内缩且非多屏接缝时临时贴齐 `0 pt` 并在倒放结束后恢复原落点，否则降级 `sitting`）、深夜/低电量 `tiptoe-*` 轻步慢走与碰边 65%/35% 折返或坐下权重，以及菜单底部可选匿名陪伴手账与一键清空；
  3. **必检门禁、长时自动化实测与独立只读复核**：完成全量零警告单测、Release 严签、五包双 CLI 与真实 `NSMenu` 回归、白昼 `180 s` 防看穿调度/入睡实测、Orca 前台专注 `600 s` 零干扰护栏实测及冷解码/内存/唤醒采集；通过独立只读复核并闭合全部阻断项。

## 2. 实际改动
- **五套 OpenBone 骨骼资产与导出管线**（`Art/Miko-{Idle-Work,Jump,Rest,Standing,Walk-Carry}.obone`、`Art/Export/{export.py,head_region.py,replay_rest.py}`、`Assets/states/{rain-shelter,cheer-jump,sleeping,tail-grooming,sneak-snack,edge-peek-left,edge-peek-right,tiptoe-left,tiptoe-right}.heic`、`Assets/miko-animations.json`）：
  - 清单维持 `version: 4` 并扩至 **31 态**（18 核心态 + 5 M9 态 + 8 M10 态，保留全部 4 枚手绘角标，SHA-256 `cb321675afeaf60416a7567219b8c62eb36919363d1dda0621b17d64210b549b`）；9 张导出 HEIC 与清单经两次空目录独立复导逐字节一致，全部满足 `384×384` `3×` 超采样、`4:4:4` 无损 Alpha 零差异。
  - `Miko-Idle-Work.obone` 新增 `rain-shelter`（`30` 帧 / `2460 ms`，停末格、`holdsPreviousWorkFrame: true`）：头顶迷你雷云配雨珠 + 翠绿荷叶小伞，全 30 帧下巴与 `seated-neckline` 交叠 `685–764 px`（最低 Alpha `209`），后段 `16–29` 稳态 `headHitRegion` 排除伞/雷云后命中 `1050/1050`、`nonHeadPixels = 0`；在 `128 pt` 1×/2× 深浅壁纸与纯黑白剪影中与 `work-intense`/`waiting`/`review` 辨识度鲜明。
  - `Miko-Jump.obone` 新增 `cheer-jump`（`30` 帧，`1125 ms` 欢呼小跳 + 末格 `6000 ms` `landingHoldFrameIndex: 29`），第 0 格与第 29 格均与 `idle[0]` 147,456 像素完全一致。
  - `Miko-Rest.obone` 扩充 `sleeping` 至 `42` 帧（`6×7`）：原 `0–29` 共 4,423,680 个 RGBA 像素与时长逐通道零改动，追加 12 帧 `slices.yawn`（`30–41` / `1532 ms`，`sleeping[30] == idle[0]`、`sleeping[41] == sleeping[0]`）；`replay_rest.py` 适配 42 帧主循环止于 30 并回归通过。
  - `Miko-Standing.obone` 新增 `tail-grooming`（`30` 帧 / `3314 ms`，`loopStartFrame: 9`）与 `sneak-snack`（`36` 帧 `6×6`，`loopStartFrame: 9` 主段 `9–27` 偷吃橡果糖 + `slices.hide` `28–35` / `320 ms` 惊慌藏糖立正，`sneak-snack[35] == idle[0]`）。
  - `Miko-Walk-Carry.obone` 新增 `edge-peek-left` / `edge-peek-right`（各 `30` 帧 / `3268 ms`，`loopStartFrame: 9`，循环段左第 0 列 / 右第 383 列完全不透明贴边像素 `297–302` / `239–248`，搭边手爪 `35–36 px` 接触屏边）与 `tiptoe-left` / `tiptoe-right`（各 `30` 帧，`strollTurnStartFrame: 24`，两步循环 `1392 ms` + 转身 `6×45 ms`，每圈步长严格 `62.4 px`、最大误差 `0.0000023 px`）；`export.py` 将 `tiptoe-left/right` 纳入 `dragged.dragPickupOffsets`（共 5 组源、每帧 `2500 B`，原 `dragGripOffsets` 与既有 3 组源逐字节保持不变）；`head_region.py` 支持带后置切片的循环态主段截取与单耳裁切保护，8 个新增态 145 个稳态帧探针 `10,875 / 10,875` 全命中、`nonHeadPixels = 0`。
- **Schema v4 31 态兼容与严格校验**（`Sources/MikoPetCore/AnimationManifest.swift`）：
  - `PetStateName` 新增 8 个 M10 态并纳入 `optionalV4Cases`（共 13 个可选 v4 态，保持 `v1CoreCases` 9 态与 `coreCases` 18 态不变），完整落地蓝图 4.2 回退表（`rain-shelter → failed`、`cheer-jump → jumping`、`tail-grooming → sitting`、`sneak-snack / edge-peek-* → peeking`、`tiptoe-* → running-*`，含 v1 级联回退）。
  - `isLandingHoldFrame` 同时支持 `.jumping` 与 `.cheerJump`；`strollTurnStartFrame` 白名单扩至 `tiptoe-left/right`；禁止 `cheer-jump` 与 `rain-shelter` 声明 `loop: true`；对含 `sleeping.slices["yawn"]` 或 `sneak-snack.slices["hide"]` 的状态强制校验 `loop && loopStartFrame != nil` 且 `slice.startFrame > loopStartFrame`；`primaryFrameCount` 在循环态下自动截断至后置尾切片之前，即使绕过校验也不会越界播入尾切片。
- **跨态播放、边缘习性与轻步慢走**（`Sources/MikoPetCore/{SpriteAnimator,OrcaAgentState,PetDirector,PetStateController,IdleCompanionEngine,WindowPlacement}.swift`、`Sources/MikoPet/{PetPanel,MikoPetApp}.swift`）：
  - `rain-shelter` 与 `failed` 共享 `isFailureAlert` 生命周期、提醒身份、`.failed` 角标、`holdsPreviousWorkFrame` 敲键承接、覆盖断点续播与 `pouting` 期单击消除；`OrcaAgentStateTracker.isRepeatedFailureAlertActive` 驱动连环阵雨（10 分钟内 ≥2 次独立失败边沿）自动升级为 `rain-shelter`，单次失败沿用 `failed`。
  - `PetDirector` 的 `.comebackReview` 升级为 `.cheerJump`；`SpriteAnimator` 进入 `.cheerJump` 时清空旧 `coveredStatuses[.review]` 避免多工作区已有待阅时跳过坐下，欢呼达 `landingHoldFrameIndex` 后自动衔接 `running[24..29] → review[0]`，并保留坐下过渡期被鼠标/L1 覆盖时的断点续播。
  - `sleeping` 声明 `slices["yawn"]` 时先播 `30–41` 再接 `0–20` 入睡并纯循环 `21–29`；`tail-grooming`、`edge-peek-*` 与自然到期 `sneak-snack` 退出走倒放收势；`PetContentView` 仅复用现有视图内 `NSTrackingArea`（无全局鼠标监听/轮询）在 `sneak-snack` 期收到非头区指针进入时触发 `slices["hide"]`（`28–35` / `320 ms`）快速藏糖立正，直落头区保持 P1 摸头 0 延迟。
  - `WindowPlacement.evaluateEdgePeek` 与 `canMaintainEdgePeek` 落地物理屏左右外沿 `≤ 8 pt` 纯函数几何判定：在 `Always on Desktop` 拖拽松手且无侧边 Dock 内缩、非多屏相邻接缝且包内声明 `edge-peek-*` 时，保存原松手 `clampedOrigin` 至 `preferences.desktopOrigin`、临时贴齐 `0 pt` 播放 `edge-peek-left/right` 并在含倒放 `8→1` 收势全程维持贴边，退出或被抢占/屏变时恢复原落点；遇侧 Dock 或邻屏接缝则原地降级 `sitting` 不贴边；旧包未声明 `edge-peek-*` 亦不贴边。
  - `IdleCompanionEngine` 新增 `.tailGrooming`、`sneakSnack` 与深夜/低电量 `.tiptoeing`（速度 `16 pt/s`、持续 `4.2 s`）；到达 `strollBounds` 尽头时经 `handleHorizontalEdgeReached` 按 65% 折返 / 35% 原地 `.sitting`（保留原 `lastActiveTime`，绝不推迟白昼 `180 s` / 深夜 `90 s` 入睡）；`Dock to Orca` 与 Orca 前台聚焦反比注意力护栏同时抑制并立即中止 `.strolling` 与 `.tiptoeing`；`handleDragBegan` 通过 `dragPickupOffsets` 与 `walkPaintOffset` 对 `tiptoe-left/right` 全 30 帧提供精准抓点补偿。
- **匿名陪伴手账与双语菜单**（新增 `Sources/MikoPetCore/CompanionJournal.swift`，更新 `Sources/MikoPetCore/Localization.swift`、`Sources/MikoPet/PetPreferences.swift`、`Sources/MikoPet/MikoPetApp.swift`）：
  - 纯值类型 `CompanionJournalSnapshot` 仅持久化独立开关、本地自然日键 `YYYY-MM-DD` 与 5 个匿名整数计数（陪伴天数、被摸头次数、见证完成稿、见证连败翻盘、捧杯共饮），绝不写入任何路径、工作区名、对话或按键信息；`OrcaAgentStateTracker` 发出受基线/非截断/作用域保护的 `.reviewWitnessed` 边沿防轮询重复计次；支持跨午夜自然日去重、关闭开关停记与一键清空（仅清空手账数据键，保留开关与重逢记录）。
  - 状态栏菜单与右键菜单同步补齐 8 个新态中英双语标题，并在底部新增 **`陪伴手账 / Companion Journal`** 子菜单（5 项匿名只读统计、启用开关与一键清空），保留既有 `清空重逢记录`。
- **测试套件扩充**（新增 `M10ManifestTests.swift`、`M10PlaybackTests.swift`、`M10EdgeAndTiptoeTests.swift`、`CompanionJournalTests.swift`，同步更新 6 个既有测试文件）：
  - 扩充至 **189 项测试（23 个测试套件）**，全面覆盖 v1–M10-v4 五包兼容与 7 类负面坏包、31 态真实 `PetContentView` 归一化命中区与解码像素探针、连环阵雨/翻盘坐下/哈欠前摇/视图内藏糖/物理外沿贴边与侧 Dock 邻屏退化/踮步抓点与前台护栏/自主碰边不推迟入睡以及陪伴手账隐私与双语菜单。

## 3. 门禁实测与同机性能基线（M7 vs M9 vs M10）
- **测试环境**（完整原始日志留档于 `build/m10-art-preview/` 与 `build/m10-verify/`）：Apple M4 Pro（24 GiB，arm64）、macOS 27.3、Apple Swift 6.4.2、Release 构建、128 pt、L0 零权限。
- **白昼 `180 s` 防看穿观感与入睡验证**（`build/m10-verify/schedule.log`、`daytime.log`）：
  - 固定 14:00 的 64 组种子各回放 `180 s`：317 次抽取间隔均值 `28.01 s`、方差 `24.22 s²`（范围 `16.62–39.40 s`），连续重复仅 `2/253`、隔一个重复 `11/189`；单眨/连眨/耳抖分布 `622 / 223 / 166`；动作覆盖 9 项日常活动（托腮 58、伴听 55、梳尾 40、向左散步 36、偷吃 34、向右散步 33、喝茶 26、静坐 23、伸展 12）。
  - 同机 180 s 实测（回流修复后重采 `daytime.log`）：`t = 176.56 s` 向右散步碰边坐下时，下一截止点仍精确锚定 `180.000 s` 并于 `t = 180 s` 准时进入 `sleeping`（`movedByUser=false`）。
- **Orca 前台专注 `600 s` 零干扰自动化护栏验证**（`build/m10-verify/focus-desktop.log`、`focus-docked.log`）：
  - 使用真实 `NSPanel`、`AppDelegate` 与 RunLoop 定时器在桌面常驻与吸附 Orca 模式各连续采样 `600 s`（每秒核查，第 `300 s` 执行拖放测试）：两种模式均记录 **0 次自主横移、0 个额外可见窗口、默认落点与松手落点最大偏差 `0 pt`**，桌面模式进入熟睡后每 30 s 约 99 次帧回调（`3.30/s`）。
- **冷解码、4 态 LRU 内存与帧表唤醒对比**（`build/m10-verify/cache.log`、`wake.log`、`release-memory.log`，沿用修复前同机 M10 基准）：
  - **主线程冷解码首帧耗时（p50 / p95 / max，ms）**：M7 `35.3 / 37.4 / 39.5`；M9 `35.6 / 40.9 / 51.5`；M10（620 样本）`27.5 / 39.4 / 120.1`（峰值出现在第 17 轮 `landing`，新增 8 态 p95 介于 `21.6–42.4 ms`，42 帧 `sleeping` 为 `36.6 / 43.3 / 46.5 ms`）。
  - **4 态 LRU 内存（RSS / `phys_footprint`，MiB）**：启动首帧 M10 `81.6 / 66.5`（M9 `81.3 / 66.1`）；预热后 `88.6 / 82.9`（M9 `88.2 / 82.4`）；260 次切换后 `108.3 / 66.4`（M9 `92.2 / 61.2`）；31 态全冷读后 `89.9 / 70.6`。继续维持 **4 态 LRU**。
  - **帧回调唤醒（次/秒，8 s 窗口）**：待机 `8.62`（M7 `8.62` / M9 `8.57`）、熟睡 `3.24`（M7 `3.41` / M9 `3.32`）、赌气结束 `8.42`（M9 `8.38`）；拖拽静止、一次性停末格、隐藏均为 **`0.00`** 且 `frameTimer == nil`。

## 4. 验证与独立复核记录
- **自动化必检与历史包回归**（原始日志留档于 `build/m10-verify/`）：
  - `bash -n Scripts/build_app.sh Scripts/setup_local_signing.sh`、`clang -fsyntax-only -Wall -Wextra -ISources/MikoMotion/include Sources/MikoMotion/MikoMotion.c`：退出 0，零诊断。
  - `swift test -Xswiftc -warnings-as-errors`：**189 / 189** 项通过（23 个套件，耗时 `43.723 s`，零 Swift 源码警告；CLT 链接器搜索目录告警为本机基线既有）。
  - `bash Scripts/build_app.sh --release`、`plutil -lint dist/MikoPet.app/Contents/Info.plist`（`OK`）、`dist/MikoPet.app/Contents/MacOS/MikoPet --verify-assets Assets`（`Verified manifest v4, 31 states, 4 badges.`）、`codesign --verify --deep --strict --verbose=2 dist/MikoPet.app`（`valid on disk` / `satisfies its Designated Requirement`）：全部通过。
  - 五包 CLI 与真实 `NSMenu` 回归（`pack-matrix.py`）：v1（`c9c9628`，9 态）、v2（`bb23297`，18 态）、v3（`9cd1b36`，18 态）、M9-v4（23 态）、M10-v4（31 态）共 15 次双 CLI 校验/打包/复验全部通过且菜单精准列出 `9 / 18 / 18 / 23 / 31` 态；7 类坏包（缺声明图、藏糖切片侵入循环、睡眠拼接空洞、`cheer-jump`/`rain-shelter` 误设循环、`sleeping`/`sneak-snack` 保留尾切片却缺 `loopStartFrame`）双 CLI 共 14 次按预期返回 1。
- **独立复核与互评回流记录（因 Opus 5.5 第三方配额耗尽，按 `orca-development` 规范由全新只读 Neon + Astra 并行双审 + 1 轮互评替代）**：
  - **首轮独立双审 + 1 轮互评**：Neon 初审 `BLOCKED`（2 项阻断），Astra 初审 `BLOCKED`（3 项阻断）；经 1 轮只读互评双方一致收敛为 **3 项范围内阻断**：
    1. `#1` 多工作区已有另一工作区处于 `review` 时，新翻盘切入 `.cheerJump` 误把旧 `review` 断点存入 `coveredStatuses[.review]`，落地时直接恢复旧 `review` 跳过 `running[24..29] → review[0]`；
    2. `#2` 自主散步/踮步碰边抽中 35% 坐下时复用了拖拽松手入口 `startDegradedEdgeSitting` → `startAtEdge` 改写 `lastActiveTime = now`，推迟白昼 `180 s` / 深夜 `90 s` 自动入睡（在首轮 `daytime.log` 第 174 s 复现）；
    3. `#3` 保留 `sleeping.slices["yawn"]` 或 `sneak-snack.slices["hide"]` 但移除可选 `loopStartFrame` 的 v4 包可通过双 CLI，且运行期 `primaryFrameCount` 落回整表帧数导致熟睡循环播哈欠、无鼠标循环播藏糖。
  - **第 1 轮极小回流修复与定向终审双 PASS**：Codex 修复 3 项（进入 `.cheerJump` 不保存并清空旧 `coveredStatuses[.review]`；自主碰边坐下不改写 `lastActiveTime`；`validate()` 对带 `yawn`/`hide` 尾切片的状态强制校验 `loop && loopStartFrame != nil` 且 `primaryFrameCount` 对所有 `loop: true` 态防御截断至尾切片前），补齐回归单测（升至 189 项）、扩充 7 类坏包矩阵、重建 Release 并定向重采 `daytime.log`（第 176.56 s 碰边坐下仍准时 180 s 入睡）。续派原两路只读会话定向复验，**Neon 与 Astra 终审均返回 `PASS`（0 阻断，3/3 阻断全部闭合，最新 Release 二进制 UUID `22CC2CC7-639F-3722-A152-056DC66C9532`、SHA-256、严签、双 CLI 与 50 份源码指纹独立核对一致）**。
- **非阻断观察与待证项**：
  - **非阻断观察**：(1) 620 次冷读中第 17 轮 `landing` 出现单次 `120.1 ms` 峰值，260 次切换后 RSS `108.3 MiB`（`p95` `39.4 ms`、`phys_footprint` `66.4 MiB` 与唤醒基线均正常）；(2) 离线导出 `Art/Export/poses.mjs` 对个别非法元数据较应用 CLI 宽松（冻结包与交付双 CLI 已严格把关）；(3) `focus-docked.log` 实机采样期出现两次短时鼠标经过触发 `petted`，不影响零横移、零弹窗、零漂移结果。
  - **待用户实机/观察者补验项**：
    1. **≥3 名观察者 `128 pt` `0.5 s` 剪影盲辨验收**：审片原尺寸盲辨卡已生成于 `build/m10-art-preview/128pt-silhouette-blindtest-1x.png` 与 `128pt-silhouette-blindtest-2x.png`（答案索引见 `build/m10-art-preview/phase-a.md` 末行）；
    2. **真人 10 分钟 Orca 前台专注编码/审阅 Diff 主观体验**（物理多屏实体侧 Dock / 外沿拖拽手感一并抽检）；
    3. 本地离线导出与验证目录 `build/`、`Art/Export/node_modules/` 与 `dist/` 按 `.gitignore` 规则不纳入 Git 提交。

2026-12-04 与 [PR #4 原生设置窗口](./settings-window.md) 整合后，陪伴手账位于「常规外观」，音频伴听和重逢记录位于「隐私与增强」，五类包的动作预览分别列出 9 / 18 / 18 / 23 / 31 态。窗旁试玩不计入手账或重逢。合并自检通过 198 项测试、AppKit 窗口探针、五包双 CLI、7 类坏包拒收及 Release 严格验签，原始日志位于 `build/m10-merge-verify/`。

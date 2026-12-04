# M9 · 核心骨骼扩充、变长/子切片管线、Schema v4 与表现态落地变更记录

- **日期**：2026-12-03
- **仓库**：`/Users/poco/Projects/orca-pets`
- **基线版本**：`main 9cd1b36`（M7）+ 已验收 M8a/M8b 工作区改动（衔接 [m8a-organic-idle-and-badges.md](./m8a-organic-idle-and-badges.md)、[m8b-cross-state-director.md](./m8b-cross-state-director.md) 与 [miko-v2-design-blueprint.md](../miko-v2-design-blueprint.md)）
- **被验产物**：`dist/MikoPet.app`（release 构建、ad-hoc 签名并严格验签，`arm64` UUID `CE7A3BD9-69D0-3737-9832-334E016A5AB2`，二进制 SHA-256 `516dba489c62c37d4fc4c256f80cf07892fe3f14862a67ce6218f30417b31bc2`，包体积 `53 MB`）

## 1. 目标与验收条件
- 落地 Miko 2.0 阶段三 **M9（核心骨骼扩充 · 变长导出、起念、着陆与小脾气）**：
  1. **导出管线与骨骼资产扩充（Phase A）**：升级 `Art/Export/poses.mjs`、`Art/Export/export.py` 并新增 `Art/Export/head_region.py`，解除 30 帧硬编码限制、支持清单声明驱动的变长网格与命名子切片拼接、自动基于 `head`/`earL`/`earR` 权重顶点推导并复核分状态 `headHitRegion`；在 `Miko-Idle-Work.obone`、`Miko-Rest.obone`、`Miko-Walk-Carry.obone` 中增量产出 `idle` 连眨与单耳轻抖子段、`notice`（站姿起念，8 帧 / 264 ms）、`work-intense`（飞机耳高频疾打，24 帧 / 748 ms）、`drowsy-sit`（惊醒迷糊缓神，30 帧）、`pouting`（背手侧身赌气，30 帧）与 `landing`（标准屈膝回弹 12 帧 + 低概率坐倒揉揉起身变体 18 帧），升级 `Assets/miko-animations.json` 至 schema `v4` 并经 Neon 逐片审片验收；
  2. **Schema v4 向后兼容与运行时接入（Phase B）**：新增 5 个可选 v4 扩展态且不破坏 v1（9 态）/ v2（18 态）/ v3（18 态）必填校验；运行时缺可选态统一回退至目标态的帧、尺寸、URL、头部命中区与 LRU 槽位；`--verify-assets` / `--package-assets` 与预览菜单仅解码校验/列出当前包实际声明的态（已声明但损坏或非法切片/循环声明必拒）；落地异步站姿起念 `notice`（直接键鼠与 L1 敲键零额外延迟）、多线高并发 `work-intense`、拖拽松手原地 `landing`（不改写保存坐标，宿主重定位时先结束着陆）、惊醒后 `drowsy-sit`、待机三路子切片非均匀穿插，以及 6.3 P4 量化小赌气态 `pouting`（60 s 窗内 ≥2 次粗暴打断、手势/动作结束后进入 15 s、抑制普通点击但不抑制 live `failed` 消除、头部连续悬停 2 s 立即破功和好且中途移出重置计时、遇 P3 工作态/拖拽/L1 敲键/隐藏/锁屏/休眠/预览立即清空释放定时器）；
  3. **同机真机性能基线实测与独立复核**：对比 M7（`9cd1b36`）与 M9 在同设备、L0 桌面模式下的资产体积、主线程冷解码首帧耗时、进程 RSS / `phys_footprint` 与各模式唤醒水平，据此拍板 4 态 LRU 策略；通过独立只读复核并闭合全部阻断项。

## 2. 实际改动
- **OpenBone 变长/子切片导出管线与骨骼资产**（`Art/Export/{export.py,poses.mjs,head_region.py}`、`Art/Miko-{Idle-Work,Rest,Walk-Carry}.obone`、`Assets/states/{idle,notice,work-intense,drowsy-sit,pouting,landing}.heic`、`Assets/miko-fox-animated.png`、`Assets/miko-animations.json`）：
  - `poses.mjs` 与 `export.py` 解除 30 帧限制，按 `slices` 顺序采样并校验无重叠、拼接无空洞与尾帧覆盖；原子临时目录导出并阻断路径穿越；继续保持 `384×384` `3×` 超采样无接缝渲染、`4:4:4` 无损 Alpha 逐像素校验（6 张图集 164 帧累计 24,182,784 个 Alpha 值零差异，两次独立复导逐字节一致）与原有 `dragGripOffsets` / `dragPickupOffsets` 完整保留；`miko-fox-animated.png` 保持 `idle` 基础呼吸+单眨 30 帧。
  - `head_region.py` 从 `head` 槽网格排除下垂双马尾 `hairL`/`hairR` 主导顶点，取稳态/循环帧交集生成归一化 `headHitRegion` 并按解码后透明 RGBA 成片复核，6 态 115 个主段/循环帧固定三点（脸/左耳/右耳各 `5×5` px）命中 `8625/8625`、`nonHeadPixels = 0`；`work-intense` 全部 24 帧下巴与 `seated-neckline` 交叠 675–723 像素（最低 Alpha 215）。
  - 清单升级至 `version: 4`：保留全部 18 核心态与 4 枚手绘角标；`drinking` 增 `firstSipCompleteFrame: 26`；`idle` 扩充至 `42` 帧（`6×7`，新增 `doubleBlink` 30–36 与 `earTwitch` 37–41）；新增 `notice`（`4×2` 8 帧 / 264 ms）、`work-intense`（`6×4` 24 帧 / 748 ms）、`drowsy-sit`（`6×5` 30 帧，`loopStartFrame: 10`）、`pouting`（`6×5` 30 帧，`loopStartFrame: 9`）、`landing`（`6×5` 30 帧，`slices.standard` 0–11 480 ms + `slices.stumble` 12–29 820 ms）。
- **Schema v4 模型、兼容校验与按需缓存**（`Sources/MikoPetCore/AnimationManifest.swift`、`Sources/MikoPet/SpriteSheet.swift`）：
  - `PetStateName` 分层为 `v1CoreCases`（9 态）、`coreCases`（18 态必填基线）与 `optionalV4Cases`（5 个 M9 扩展态），统一经 `resolvedStateName(for:)` 解析帧数、尺寸、sheet URL、`headHitRegion`（缺省平滑回落既有分姿态硬编码表）与 LRU 缓存键（`notice → idle`、`work-intense → running`、`landing → idle`、`drowsy-sit → sitting`、`pouting → sitting`，支持 v1 级联回退）。
  - 新增 `AnimationSlice`、`HeadHitRegion` 与 `firstSipCompleteFrame` 校验：对含 `clip` 的拼接切片执行与 `poses.mjs` 对齐的相邻连续与尾帧覆盖检查（保留无 `clip` 稀疏命名切片）；禁止 `landing` 与 `notice` 声明 `loop: true`；`SpriteSheet.verifyDeclaredAssets()` 对当前包声明的全部态（含未知扩展态名）逐一解码校验。
- **动画播放、起念与坐姿衔接**（`Sources/MikoPetCore/SpriteAnimator.swift`）：
  - `idle` 保持首轮完整 `0–29` 呼吸+单眨，后续按 `blinkSeed` 非均匀穿插单眨（58%）、`doubleBlink`（22%）与 `earTwitch`（20%），每段结束精确回第 0 格。
  - 新增站姿起念 `isShowingNotice`：仅当 `allowStandingNotice == true`、包内声明 `notice` 且从站姿 `.idle` 切入异步白名单状态时播 8 格 `notice`，结束后自动衔接坐下或目标态；坐姿工作态互切（`running ↔ work-intense`）与进入 `waiting`/`review`/`failed` 不走站姿 `notice` 且通过 `heldWorkPose` 保留实际工作图集与帧号；直接键鼠与 L1 敲键零延迟退出 `notice`；`drowsy-sit` 与 `pouting` 回 `.idle` 接入倒放收势；`landing` 按种子 15% 概率触发 `stumble`（预览固定 `standard`），且播放层对 `landing`/`notice` 强制单次结束；`isInPreFirstSipDrinking` 强制要求 `manifest.hasDeclaredState(.drinking)`，避免 v1 历史包将回退 `idle` 误判为首口喝水。
- **P4 小赌气态引擎与拖拽甩动检测**（新增 `Sources/MikoPetCore/GrumpinessEngine.swift`）：
  - `DragShakeDetector` 严格基于原始光标屏幕 X 判定快速水平反向（单段 `≥ 18 pt`、间隔 `≤ 0.6 s`、`2 s` 窗内 `≥ 4` 次，排除 `2 pt` 微调与慢拖）或拖拽进行期 `|sway.lean| > 0.75` 累计 `> 2.0 s`（松手即清空，排除松手回摆）。
  - `GrumpinessEngine` 维护 `60 s` 单调打断窗，对首口放杯前点击/拖拽（排除轻柔摸头）、入睡 `< 15 s` 点击/拖拽与单次拖拽甩动（单手势至多计 1 次）累计 `≥ 2` 次后挂起，待 P1 手势/动作结束后按 6.3 优先级进入 `15 s` `pouting`（覆盖惊醒后 `drowsyWake`；期间遇 P3 工作态直接清零）；支持 `2 s` 连续头部悬停破功安抚（重复命中不重置、移出立即重置）与单次截止点定时器管理。
- **状态仲裁、导演层、命中区与 App 接入**（`Sources/MikoPetCore/{PetStateController,PetDirector,IdleCompanionEngine,Localization}.swift`、`Sources/MikoPet/{PetPanel,MikoPetApp}.swift`）：
  - `PetStateController` 纳入 `.landing`（`endDrag(playLanding:)`）与 P4 `isPouting` 仲裁（P1 > P2 > P3 > P4 > P5）；在恢复点精准区分 L1 已坐稳工作态与站姿鼠标互动覆盖，兼顾“起念中 L1 敲键停手不重复落座 24–29”与“鼠标覆盖 `running[26]`/`notice[4]` 结束后按蓝图断点续播”；`pouting` 期间抑制普通点击挥手/双击且不阻碍前置 `dismissLiveFailureAlertIfActive()`；`.workIntense` 覆盖角标为 `.running`（L1 敲键覆盖无多余角标）。
  - `PetDirector` 的 `.drowsyWake` 步骤切至 `.drowsySit`（旧包自动回退 `.sitting`）；`AppStrings` 补齐 5 个新态中英双语标题。
  - `PetPanel` 使用 `manifest.resolvedHeadHitRegion(for:)` 叠加 `alpha >= 128`，透传真实光标屏幕 X，并在左键按下未达拖拽门槛（`< 4 pt`）离头时立即触发 `onHoverExit`（配合截止点回调前 `refreshHeadHover()` 双重兜底）。
  - `MikoPetApp` 接入高并发 `work-intense` 映射、异步起念开关（散步等待 8 格 `notice` 结束后再启动 `strollTimer`）、原地 `landing`（拖拽换目标窗时跳过着陆，宿主移窗/缩放时先结束着陆并激活挂起赌气再重定位，绝不改写保存坐标）、单次截止点 `poutingTimer`（隐藏/锁屏/休眠/预览/P3/L1/退出全清 `nil`），以及仅展示/校验当前包已声明态的预览菜单与 `--verify-assets` / `--package-assets`。
- **测试套件扩充**（`Tests/MikoPetTests/{AnimationManifestTests,PerStateAnimationTests,PetDirectorTests,SpriteAnimatorTests}.swift`，新增 `M9ManifestTests.swift`、`M9PlaybackTests.swift`、`GrumpinessTests.swift`、`M9LandingPlacementTests.swift`、`M9HeadHoverTests.swift`）：
  - 在兼容既有全部测试语义基础上扩充至 **168 项测试（19 个测试套件）**，全面覆盖 v1–v4 兼容与负面校验、起念与 P1/P2 零延迟及指针/L1/混合覆盖恢复、待机三切片与着陆两切片、宿主换窗/移窗着陆收口、左键轻移出头区取消安抚以及 P4 全部量化阈值。

## 3. 真机性能基线实测与 LRU 决策（M7 `9cd1b36` vs M9 v4）
- **测试环境与口径**（完整原始日志见 `build/m9-perf/performance.md`）：Apple M4 Pro（24 GiB，arm64）、macOS 27.3（26C5056a）、Swift 6.4.2、Release 构建、128 pt 全桌面常驻模式、L0 零权限（输入监控/AX 关闭，Orca 同步暂停）。
- **资产磁盘体积**：打包引用资产由 M7（18 态）`43,182,616 B` 增至 M9（23 态 + 4 角标）`54,061,003 B`（`+10.37 MiB / +25.2%`）。
- **主线程冷解码首帧耗时（p50 / p95 / max，单位 ms）**：
  - M7 原版 × v3（全态 359 次冷读）：`35.3 / 37.4 / 39.5`
  - M9 × v4（全态 460 次冷读）：`35.6 / 40.9 / 51.5`；其中新增 5 态为 `notice` `13.7 / 14.6 / 14.6`、`work-intense` `28.6 / 31.5 / 32.5`、`landing` `36.8 / 39.3 / 41.5`、`drowsy-sit` `36.0 / 36.8 / 37.2`、`pouting` `35.3 / 37.3 / 37.8`，42 帧 `idle` 为 `49.1 / 51.2 / 51.5`（启动常驻解码）。
- **进程内存（RSS / `phys_footprint`，MiB）与 LRU 容量对比（3 条快速切态序列 20 轮共 260 次请求）**：
  - M7 / v3（4 态 LRU）：启动 `69.3 / 50.5` → 预热后 `87.2 / 60.1` → 切换后 `90.0 / 61.2`
  - M9 / v4（4 态 LRU）：启动 `81.3 / 66.1` → 预热后 `88.2 / 82.4` → 切换后 `92.2 / 61.2`（命中 `1/260`）
  - M9 / v4（5 态 LRU）：切换后 `94.6 / 61.3`（命中 `1/260`）
  - M9 / v4（6 态 LRU）：切换后 `99.9 / 64.1`（命中 `1/260`）
  - 交付独立进程 5 s 采样（含面板与系统服务初始化）：v3 `126.8 / 86.7 MiB`，v4 `138.8 / 116.8 MiB`。
- **桌面模式唤醒水平（约 8 s 窗口帧回调 / 秒）**：待机呼吸 M7 `8.62` vs M9 `8.57`；熟睡 M7 `3.41` vs M9 `3.32`；拖拽静止、一次性停末格、隐藏均为 `0.00` 且 `frameTimer == nil`；赌气到期后 `8.38` 且 `poutingTimer == nil`。
- **架构决策**：**维持 4 态 LRU 缓存与既有预热列表**（L0 预热 `petted`/`waving`/`dragged`，L1 预热 `running`/`petted`/`waving`）。原因：新增短态 `notice`（14.6 ms p95）与 `work-intense`（31.5 ms p95）冷解码轻量，4 态切态后 `phys_footprint` 与 M7 持平（`61.2 MiB`），扩至 5/6 态增加 2.4–7.7 MiB RSS 且对跨序列切态未带来命中收益。

## 4. 验证与独立复核记录
- **自动化测试、打包与历史兼容 CLI 必检**（原始日志留档于 `build/m9-perf/`）：
  - `swift test -Xswiftc -warnings-as-errors`：**168 / 168** 项通过（19 个套件，耗时 `1.594 s`，零 Swift 源码警告；原始日志 `build/m9-perf/round2-swift-test.log`；CLT 链接器搜索目录告警为本机基线既有）。
  - `bash -n Scripts/build_app.sh Scripts/setup_local_signing.sh`、`clang -fsyntax-only -Wall -Wextra -ISources/MikoMotion/include Sources/MikoMotion/MikoMotion.c`：零警告通过。
  - `bash Scripts/build_app.sh --release`、`plutil -lint dist/MikoPet.app/Contents/Info.plist`（`OK`）、`dist/MikoPet.app/Contents/MacOS/MikoPet --verify-assets Assets`（`Verified manifest v4, 23 states, 4 badges.`）、`codesign --verify --deep --strict --verbose=2 dist/MikoPet.app`（`valid on disk` / `satisfies its Designated Requirement`）：全部通过。
  - 历史资源包 CLI 与真实 `NSMenu` 预览回归（`build/m9-perf/verify-packs.py`，40 次 CLI 调用：18 次预期退出 0、22 次预期退出 1）：v1（`c9c9628`，9 态）、v2（`bb23297`，18 态）、v3（`9cd1b36`，18 态）、20 态子集 v4、有效未知态全部通过校验/打包/复验且菜单精准列出 `9/18/18/20/23` 态；缺文件、坏图、尺寸错、非法/空洞/缺尾拼接切片、非法头区、非法首口、`landing`/`notice` 循环声明与坏图未知态在双 CLI 均返回 1。
- **独立复核与互评回流记录（因 Opus 5.5 第三方配额耗尽，按 `orca-development` 规范由全新只读 Neon + Astra 并行双审 + 1 轮互评替代）**：
  - **首轮独立双审 + 1 轮互评**：Neon 初审 `PASS`（0 阻断，3 项非阻断观察），Astra 初审 `BLOCKED`（6 项阻断）；经 1 轮只读互评收敛为 **5 项双方确认阻断 + 1 项着陆越窗收口**：
    1. `#1` 起念中被 L1 敲键覆盖后，1.8 s 自然停手因恢复点保存了未落座的 `finishNotice()` 副本导致已坐稳角色重播 24–29 落座（双方明确首轮 191 ms 坐下属 M7 既有契约）；
    2. `#2` 拖拽换目标窗或着陆中宿主移窗/缩放时面板移动而 `landing` 跨落点续播（Astra 维持收窄，Neon 降级为非阻断并建议 `!targetUnchanged` 跳过着陆，协调者统一纳入收口）；
    3. `#3` 赌气期悬停 1.9 s 后按住左键轻移 2 pt 越过下巴（`< 4 pt` 拖拽门槛），`trackHead` 跳过导致未重置 2 s 安抚计时并误触发 `.soothed`（升级 Neon 初审观察 #3）；
    4. `#4` 真实 6 帧 v1 包无 `drinking` 回退 `idle` 时仍推算第 2 帧放杯，点击普通待机画面误计首口打断；
    5. `#5` 含 `clip` 的拼接切片出现空洞或缺尾帧时 Swift 校验与双 CLI 放行（与 `poses.mjs` 契约不一致）；
    6. `#6` 省略 `slices` 且声明 `loop: true` 的 v4 `landing` 通过双 CLI 并在松手后无限循环占住 P1 前景。
    （另顺手对齐 `idle` 三切片权重 `0.58 / 0.22 / 0.20` 与单测期望。）
  - **第 1 轮回流修复与定向复验**：Codex 修复 6 项并补齐 `M9LandingPlacementTests` / `M9HeadHoverTests` 后，Neon 终审 `PASS`，Astra 确认 `#2–#6` 与 `#1` L1 原反例闭合但检出 `#1` 保存条件误排除了 P1 鼠标覆盖（`running[26]` / `notice[4]` 单击挥手后丢失落座断点续播）。
  - **第 2 轮极小修复与终审双 PASS**：Codex 改为保留覆盖保存并在恢复点精确区分 L1 坐姿工作态与站姿鼠标互动，补齐 v3/v4 鼠标断点、混合覆盖与 L1 停手矩阵用例（168/168 通过）；续派原两路只读会话定向复验，**Neon 与 Astra 双审终审均返回 PASS（0 阻断，6/6 项全部闭合，最新 Release 二进制 UUID `CE7A3BD9-69D0-3737-9832-334E016A5AB2`、SHA-256、严签与 168 项测试独立复核一致）**。
- **非阻断观察与待证边界**：
  - 本轮 LRU 压测 3 条序列由 13 个互异状态顺序轮播，未采集真实用户高频复访分布，M10 扩态后可按需补测复访工作集；
  - 自定义 v3 清单若私自声明同名 `notice` 会按名称纳入起念/预览（历史 v1/v2/v3 发行包无冲突）；
  - 物理系统锁屏/整机休眠、系统级 L1/L2 权限弹窗以及多屏/Orca 实体窗口手工拖拽手感留待用户实机抽检；本地离线导出目录 `build/` 与 `Art/Export/node_modules/` 不纳入 Git 提交。

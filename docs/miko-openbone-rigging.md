# Miko OpenBone 绑定与动作制作规范

本文档定义 `Art/*.obone` 工程架构、关键帧/约束用法、导出管线契约与工具安全边界，配合 [docs/miko-art-direction.md](./miko-art-direction.md) 和 [Art/README.md](../Art/README.md) 执行。

---

## 1. 工具链与版本契约

- **锁定运行时版本**：当前导出管线锁定 [Art/Export/package.json](../Art/Export/package.json) 中的 `@openbone/runtime@0.4.15`（依赖 `@openbone/core@0.4.15`）。
- **OpenBone 编辑器与 `@openbone/mcp` 安全边界**：
  - OpenBone 编辑器（桌面版或 Web 版）与官方 **`@openbone/mcp@0.4.15`** 仅用于**制作与调校阶段**，应用运行时不嵌入骨骼渲染器（严守 [AGENTS.md](../AGENTS.md) 离线 `3×` 透明 HEIC + 4 态 LRU 红线）。
  - **副本往返铁律**：接入或升级 `@openbone/mcp` 时，必须先在**仓库外临时副本**上执行“打开 → 查询/微调姿势 → 保存 → 用 `Art/Export/export.py` 导出 → 与基线对比”，验证无字段丢失、无姿势偏移、无意外写回后再接触正式工程。
  - **自动保存风险**：OpenBone MCP 对带文件路径打开的工程会执行自动保存，操作正式 `.obone` 前须确认所在分支为独立任务分支且工作区干净，方便 `git diff` 随时回溯。

---

## 2. 五工程架构与共享母件规范

- **保留 5 份独立 `.obone` 工程**：延续 `Miko-Idle-Work.obone`、`Miko-Jump.obone`、`Miko-Rest.obone`、`Miko-Standing.obone`、`Miko-Walk-Carry.obone` 按动作家族拆分的格局，便于分批交付、局部重导与隔离回归风险。
- **共享核心母件与一致性校验**：
  - 5 套工程中通用的基础角色部位（如正脸 `head`、站姿 `body`/`skirt`/`legL`/`legR`、基准站姿原点 `(180, 361)`）必须来自同一批批准的分层母稿，不得各自局部修图导致跨工程头身比例、线宽或肤色漂移；
  - 每次变更母件后，用 `Art/Export/qa_review.py` 校验跨工程同名母件的贴图哈希与基准站姿帧对齐。
- **`Miko-Rest.obone` 渐进瘦身策略**：
  - 当前 `Miko-Rest.obone` 约 20.14 MB / 183 张贴图（含 `drinking-*` 58 张双袖附件、`front-*` 31 张与 `turn-*` 31 张 400×400 抱尾/尾根序列图）；
  - 重构时**禁止一次性强删旧序列**，应按时间轴逐段改用骨骼 + 少量关键替换帧，确认杯沿手指贴合、下巴领口无缝与抱尾/尾根遮挡全部达标后，再清理已被替代的冗余序列贴图。

---

## 3. 骨架、曲线、IK 与物理约束准则

### 3.1 稀疏关键帧与贝塞尔曲线（取代密集线性烘烤）
- 历史工程中 20,684 个密集 `linear` 采样键虽可表达加减速，但无法在 OpenBone 曲线编辑器中直观精修节奏。
- **新制与重制时间轴一律采用稀疏关键帧 + OpenBone 原生贝塞尔/缓动曲线**（`easeIn` / `easeOut` / `easeInOut` / `backOut` / 自定义四元组 `[cx1, cy1, cx2, cy2]`），仅对附件切换、显隐与层级变更使用 `stepped`。
- 每条动作遵循标准阻塞顺序：**关键极值（Key）→ 过冲/预备（Anticipation / Overshoot）→ 中间弧线（Breakdown）→ 次级错峰（Follow-Through）**。

### 3.2 关节拆绑与按需 IK
- **手臂绑定**：大幅度动作必须具备 `shoulder → elbow → wrist` 真实两段骨链（禁止 `wrist` 直接挂在 `shoulder` 上靠网格拉伸硬拗）；肘部弯折角度过大或手掌翻面时，优先结合少量替换手型/前臂附件，避免网格自交或锯齿。
- **按需启用 IK**：仅在需要刚性定位的接触点按需添加 2-bone IK（如站立/屈膝双脚锁定地面防脚滑、双手扶杯/握伞柄/敲键接触点），**不强求全骨架 IK 化**。

### 3.3 次级动态与 OpenBone Physics 约束边界（关键工程约束）
- **当前默认方案（错峰曲线）**：狐耳尖、双马尾、发梢与大狐尾的延迟摆动优先通过**错峰 2–4 帧的贝塞尔关键帧**实现，确保循环态首尾完美闭合且与当前采样器 100% 兼容。
- **Physics 约束启用前置条件**：现行 [Art/Export/poses.mjs](../Art/Export/poses.mjs) 第 85 行仅调用 `seekAnimation(skeleton, animation, elapsedMs / 1000)`，而 `@openbone/runtime` 的 `seekAnimation`（`animation.js:255–264`）**不会调用 `skeleton.update(dt)`**（物理步进入口在 `skeleton.js:357`）。因此**在升级 `poses.mjs` 支持确定性定步长 `update(dt)` 与循环态 prewarm 之前，不得在 `.obone` 中依赖 Physics 约束驱动核心表现**。

---

## 4. 不可破坏的导出与运行时契约

重做任何动画前，必须核对并保留以下清单与运行时语义，保证与 `MikoPetCore`、`MikoMotion` 和旧包兼容层无缝协作：

| 类别 | 硬契约要求 | 相关文件 |
| :--- | :--- | :--- |
| **渲染与编码** | `384×384` 单格、`SCALE = 3` 超采样、单 UV 面片无接缝采样、`4:4:4` 无损 Alpha 逐像素校验、同输入双次导出逐字节可复现 | [Art/Export/export.py](../Art/Export/export.py) |
| **站姿基准与起念** | 全部站姿起止对齐 `idle[0]`；`idle` 保留 `0–26` 呼吸、`27–29` 单眨、`slices.doubleBlink`、`slices.earTwitch`；重做 `notice` 与 `running[24..29]` 衔接时须同步评估 `SpriteAnimator.finishNotice()` 的过渡一致性 | [Sources/MikoPetCore/SpriteAnimator.swift](../Sources/MikoPetCore/SpriteAnimator.swift) |
| **工作与异常承接** | `running` 保留 `typingPoseFrames`（5 档）、`typingRecoilFrames`（5 档）与 `workEntryStartFrame: 24`；`waiting`/`review`/`failed`/`rain-shelter` 保持 `holdsPreviousWorkFrame: true` 及全帧下巴紧贴 `seated-neckline` | [Assets/miko-animations.json](../Assets/miko-animations.json) |
| **步态与防脚滑** | `running-left/right` 与 `tiptoe-left/right` 保持 `0–23` 两步循环严格对齐 `MikoMotion` `62.4 px` 整圈步长、`strollTurnStartFrame: 24`（6 格等时长转身） | [Sources/MikoMotion/MikoMotion.c](../Sources/MikoMotion/MikoMotion.c) |
| **拖拽与抓点补偿** | `dragged` 保留 `dragNeutralFrame: 14`，导出器同步重算 `dragGripOffsets` 与 5 组 `dragPickupOffsets`（`idle`、`running-left/right`、`tiptoe-left/right`）；`landing` 两切片首格对齐 `dragged[14]`、末格对齐 `idle[0]` | [Art/Export/grip.py](../Art/Export/grip.py) |
| **头部命中区** | 所有稳态与扩展态须通过 `head_region.py` 实测（`nonHeadPixels == 0`，全部 5×5 探针命中 100%），道具（伞/雷云/马克杯/完成稿）不得落入 `headHitRegion` | [Art/Export/head_region.py](../Art/Export/head_region.py) |
| **尾切片与循环护栏** | `sleeping`（`slices.yawn`）与 `sneak-snack`（`slices.hide`）必须保留 `loop: true` 且 `slice.startFrame > loopStartFrame`；`landing`/`notice`/`cheer-jump`/`rain-shelter` 必须 `loop: false`；`drinking` 维护准确的 `firstSipCompleteFrame` | [Sources/MikoPetCore/AnimationManifest.swift](../Sources/MikoPetCore/AnimationManifest.swift) |
| **交付必检与兼容** | v1/v2/v3/M9-v4/M10-v4 五类包均须通过校验与预览；每次资产改完必跑 `swift test -Xswiftc -warnings-as-errors`、`Scripts/build_app.sh --release`、`--verify-assets Assets` 与 `plutil -lint` | [AGENTS.md](../AGENTS.md) |

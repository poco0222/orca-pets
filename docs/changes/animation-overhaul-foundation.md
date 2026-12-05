# 动画资产重塑基线：美术与绑定契约、Visual QA 审片脚本与 OpenBone MCP 往返验证

- **日期**：2026-12-04
- **分支 / 基线**：`feat/animation-overhaul-foundation`（基于 `main 175562d`）
- **分工**：Neon（契约文档、审片 Skill、浏览器实机验收与收口）× Codex（`Art/Export/qa_review.py`、`replay.py`/`replay_standing.py` 兼容修复与 `@openbone/mcp@0.4.15` 副本往返实测）

## 1. 目标与验收条件
1. 固化动画从头优化的美术、拆件、128 pt 剪影与 OpenBone 绑定硬契约，并沉淀 1 份仓内专用审片 Skill；
2. 落地零新依赖的离线 Visual QA 与 A/B 审片脚本 `Art/Export/qa_review.py`（含静态对照图、纯剪影盲辨卡、量化报告与单文件离线 HTML 审片页），并在当前 31 态资产上建立完整基线报告；
3. 修复 `Art/Export/replay.py` 与 `Art/Export/replay_standing.py` 在本机缺失 `PingFang.ttc` / `ffmpeg` 时的运行兼容；
4. 在不修改正式 `.obone` 的前提下，验证 `@openbone/mcp@0.4.15` 与本仓锁定 `@openbone/runtime@0.4.15` + `export.py` 的副本往返一致性。

## 2. 实际改动
- **权威契约与仓内审片 Skill**：
  - 新增 [docs/miko-art-direction.md](../miko-art-direction.md)：锁定约 2.2 头身比例、暖可可色板、2× 分层母稿像素密度基准、手臂肩–肘–腕拆件与替换手型库、连续抱尾结构、128 pt 剪影可读门槛与 3 批垂直切片重制优先级；
  - 新增 [docs/miko-openbone-rigging.md](../miko-openbone-rigging.md)：明确 5 工程共享母件约定、稀疏关键帧 + 贝塞尔曲线、按需 IK、`poses.mjs` 不推进 `skeleton.update(dt)` 的物理约束红线、`Miko-Rest.obone` 逐段替换策略及全量清单/运行时契约；
  - 新增 [.agents/skills/miko-animation-review/SKILL.md](../../.agents/skills/miko-animation-review/SKILL.md)：统一驱动 `qa_review.py` 量化卡点与视觉必检项。
- **离线 Visual QA 与回放工具**（`Art/Export/`）：
  - 新增 [Art/Export/qa_review.py](../../Art/Export/qa_review.py)：支持单基线扫描与 `--baseline` A/B 对比，输出 `report.md`、`report.json`、96/128 pt 深浅底拼图、128 pt 纯剪影盲辨卡、384×384 原尺寸特写与离线交互审片页 `review.html`；
  - 修改 [Art/Export/replay.py](../../Art/Export/replay.py) 与 [Art/Export/replay_standing.py](../../Art/Export/replay_standing.py)：补齐 `STHeiti Light.ttc` / `ImageFont.load_default()` 字体回退，抽离共用 `frame_writer` 在缺失 `ffmpeg` 时回退 OpenCV `avc1` H.264 编码（保留原 `ffmpeg` 主路径）。

## 3. 验证与实测结果
- **Python 语法与全量基线扫描**：
  - `build/miko-art-venv/bin/python -m py_compile Art/Export/qa_review.py Art/Export/replay.py Art/Export/replay_standing.py Art/Export/replay_rest.py`：通过；
  - 全量 31 态（932 帧）基线扫描（`build/qa-baseline/report.md`）准确检出 2 项既定阻断项与关键观察项：`rain-shelter` 第 16–22 帧左缘触边（11–15 px）、`review[29]` 稿纸 128 pt 轮廓增量仅 80 px（目标 ≥ 220 px）、`notice[7] → running[24]` 384 px RGBA MAD 18.37031、`rain-shelter[29]` 伞/雷云采样密度为同帧 `head` 的 4.01×；
  - 四态同源 A/B 冒烟（`build/qa-ab-smoke/`）98 帧零差异，单像素 127→128 边界单测检出 1 差异像素与 1 触边帧。
- **Orca 内置浏览器实机验收**：
  - 在 Orca 内置浏览器通过 `file://` 打开 `build/qa-baseline/review.html`，实测加载、切换状态（`cheer-jump` → `rain-shelter`）、暂停/步进、叠加 `头部命中区` 与切换 `纯剪影` 全部正常渲染，控制台错误 `0` 条（无 `file://` Canvas 跨域污染）。
- **回放脚本与 Swift 回归**：
  - `replay.py` 与 `replay_standing.py` 在无 `ffmpeg` 环境下经 OpenCV H.264 成功输出 3 段 60 fps MP4（219 / 297 / 1,769 帧，全部完整解码）；
  - `swift test -Xswiftc -warnings-as-errors`：24 套件 **199 / 199** 项通过，零 Swift 源码警告。
- **`@openbone/mcp@0.4.15` 副本往返实测**（原始留档 `build/qa-baseline/openbone-mcp-roundtrip.md`）：
  - 以 `npx --yes @openbone/mcp@0.4.15 --no-bridge` 在副本 `build/openbone-mcp-roundtrip/Miko-Idle-Work-copy.obone` 实测全部 147 个工具；
  - `open_project` / `get_summary` / `inspect_pose` / `validate` / `render_frame` 只读操作不写盘；`set_keys` 编辑后**立即自动写盘**；
  - 还原编辑并保存后，解析 JSON 与原文件 100% 深度相等（但序列化由紧凑格式展开，文件由 1.64 MB 增至 4.03 MB）；经 `Art/Export/export.py` 重导 `notice`（8 格），HEIC 文件 SHA-256 与解码后 1,179,648 个 RGBA 像素均 0 差异，`headHitRegion` 600/600 全命中。

## 4. 路线 A 纠偏与后续安排
- 首轮尝试在旧 227×186 挖空底图上局部补丁 Batch 1 时，经用户逐处放大复核检出 4 项根本硬伤：旧 `body` 无脖子导致 `notice` 头悬空及旧腿顶露方块、旧 `head` 耳发未拆层导致 `work-intense` 压耳撕裂右马尾、以及脚本绘制的几何胶囊手臂与畸形肉团手掌。
- 已将首轮 Batch 1 的 6 态资产/母稿/探针改动完整回退回改前状态，并收紧 [miko-art-direction.md](../miko-art-direction.md) 与 [miko-animation-review](../../.agents/skills/miko-animation-review/SKILL.md) 规则：**严禁代码几何画人物部位、强制 300% 局部放大验收、切换至路线 A（原画先行：先用真实图像生成模型产出完整高清立绘与带遮挡延展的独立分层部件，经极端姿态压力测试与用户确认后再进 OpenBone 绑定）**。
- 全局 `@openbone/mcp@0.4.15`（`--no-bridge`）已写入 `~/.codex/config.toml` 与 `~/.gemini/config/mcp_config.json`，桌面端沿用 Web 版 OpenBone。

## 5. 路线 A 落地：微向左 3/4 斜向母稿（`master-v3-3q`）与 Batch 1 十态重制验收

### 5.1 朝向纠偏与视线表演定稿（`Art/Sources/master-v3-3q/`）
- 首版路线 A 母稿（`master-v2`）验证了高清手绘分层与 300% 无硬伤链路，但采用正正面平拍导致站姿、坐姿与笔记本立体感弱于原版且与其余 21 态微左 3/4 朝向不一致；按用户拍板已整套改回原版 **微向左 3/4 斜向**并清理废弃 `master-v2`，同步在 [miko-art-direction.md](../miko-art-direction.md) 固化全 31 态视线表演规则：
  - **看向用户（直接对视）**：`idle`、`notice`、`waiting`、`review`、`failed`、`rain-shelter`、`jumping` 与 `cheer-jump` 起落帧均采用同一自然对视眼神；
  - **看向电脑（整头轻低头）**：`running` 与 `work-intense` 保持双眼纹理与默认待机/等待逐像素一致，通过整个头组绕领口支点自然轻低头（`running[12]` 双眼中点相对 `waiting[15]` 位移 `(-12.39, +7.34) px`、眼线 `-5.70°`，`work-intense[12]` 为 `(-20.01, +12.07) px`、`-12.02°`，精准对齐原版低头幅度），切入 `waiting`/`review`/`failed`/`rain-shelter` 时自然抬头恢复对视。
- 归档两张 1024×1024 透明母稿（`master-standing-3q.png`、`master-seated-3q.png`）、32 张带遮挡延展透明拆件与 `manifest.json`：站姿与坐姿 100% 共用同一套头、双耳、双马尾、丝带、卫衣上身与狐尾；站姿整体轮廓 IoU **99.603%**（脸颊下巴 `100.000%`、卫衣 `99.425%`、双腿 `99.561%`），坐姿 **99.549%**；领口支点锁定在站姿 `(475, 513)` / 坐姿 `(475, 587)`，消除鼻尖杂点与眨眼嘴线虚影，23,202 个半透明外缘样本近白/近黑溢边均为 `0`。

### 5.2 OpenBone 工程重建与导出管线升级
- **导出脚本向后兼容升级**（`Art/Export/poses.mjs`、`Art/Export/export.py`、`Art/Export/qa_review.py`）：
  - 新增 `layeredHead` 分层头/耳推导（含 `fit_layered_ears` 自动避开高位置薄荷丝带对远耳命中框的裁切，以及面向 `AppKit` 像素中心的椭圆圆心对齐）；
  - 保留既有单槽 `head` 推导分支，隔离重导未迁移的 3 套旧工程 21 张 HEIC 与修改前导出器逐字节一致（正式仓库内旧 21 张 HEIC 均保留原字节不动）。
- **两套核心工程完全重建**（纯三次贝塞尔 + 离散关键帧，`0 linear` / `0 physics`）：
  - `Art/Miko-Idle-Work.obone`（2.03 MiB，29 张嵌入贴图，470 bezier / 117 stepped / 0 linear / 0 physics）：输出 `idle`（42 帧）、`notice`（8 帧）、`running`（30 帧，含 `24–29` 六格入座切片）、`work-intense`（24 帧）、`waiting`（30 帧，含抬头对视承接）、`review`（30 帧，含电脑后取稿与举稿缓冲）、`failed`（30 帧）、`rain-shelter`（30 帧）及 30 帧透明 `Assets/miko-fox-animated.png`；
  - `Art/Miko-Jump.obone`（1.29 MiB，16 张嵌入贴图，236 bezier / 18 stepped / 0 linear / 0 physics）：输出 `jumping`（30 帧，`29°` 欢快外展摆臂与腾空踢腿）与 `cheer-jump`（30 帧，整袖遮马尾防截断 + 双拳弯月大笑）。
- **单测探针同步**：按重导后实测头区更新 `Tests/MikoPetTests/M9ManifestTests.swift` 与 `Tests/MikoPetTests/M10ManifestTests.swift` 中对应 10 态像素探针；`Sources/` 源码零改动。

### 5.3 量化与 300% 视觉验收证据
- **OpenBone 校验与双重复导一致**：`@openbone/core@0.4.15` `validate` 对两套工程均无报错（`[]`）；两次独立导出的 10 张 HEIC、APNG 与 `Assets/miko-animations.json` 共 12 个文件逐字节 SHA-256 完全一致。
- **关键视觉与量化指标**（完整报告 `build/qa-v3-3q-batch1-ab/report.md`、`build/qa-v3-3q-batch1-full/report.md`）：
  - `notice[7] → running[24]` 接缝 MAD 由 `18.37031` 降至 **`0.00000`**；`idle` 四分支接回 `idle[0]`、`notice[0]`、`running[29]→[0]`、`work-intense`、`waiting[29]→[15]`、`jumping[0,29]`、`cheer-jump[0,29]` 全部 **`0.00000`**，`running` 打字主循环接缝 `0.16614`（远低于 P95 `1.19732`）；
  - `review[29]` 暖金星稿纸在 128 pt 轮廓外净增 **`+442 px`**（原 `80 px`），举稿过程包含抬头与电脑后取稿，手指捏角与肩袖过渡自然；
  - `rain-shelter` 30 帧触边数由 `7` 降至 **`0`**（Alpha ≥ 128 左/上/右/下最小边距 `12 / 37 / 54 / 32 px`，非零 Alpha 最小边距 `10 px`），荷叶伞 + 雷云 128 pt 净增 **`+497 px`**，采样密度与 `head` 比值 `0.95× / 1.00×`（原 `4.01×`），`headHitRegion` 全 30 帧零天气道具侵入；
  - 300% 深/浅双底逐帧复检 `notice`、`running`、`work-intense`、`review`、`rain-shelter`、`jumping`、`cheer-jump` 及全部过渡条带，确认零头悬空、零长颈、零腿根方块、零压耳断尾、零手掌/手臂畸形与零深浅底白边/暗晕；
  - Orca 内置浏览器实测 `build/qa-v3-3q-batch1-ab/review.html` 加载、切换至 `rain-shelter` 256 pt 与 `头部命中区` 叠加，控制台错误 `0` 条。
- **工程必检全绿**：
  - `py_compile` 五份导出/审片/回放脚本通过；
  - `swift test -Xswiftc -warnings-as-errors`：24 套件 **199 / 199** 通过（零 Swift 源码警告）；
  - `bash Scripts/build_app.sh --release`、`plutil -lint dist/MikoPet.app/Contents/Info.plist`（`OK`）、`dist/MikoPet.app/Contents/MacOS/MikoPet --verify-assets Assets`（`Verified manifest v4, 31 states, 4 badges.`）、`codesign --verify --deep --strict dist/MikoPet.app`（`valid on disk`）全部通过（本机独立 Apple CLT 链接阶段有两个无关的系统搜索目录缺失提示，不影响产物与严格验签）。
- **阶段性过渡说明（待 Batch 2 / Batch 3 闭合）**：
  - 未迁移的 3 套旧工程（`Miko-Standing.obone`、`Miko-Walk-Carry.obone`、`Miko-Rest.obone`，共 21 态）保持原字节未动，因此 `landing[11, 29]`、`sleeping[30]`、`sneak-snack[35]`、`startled[29]` 接回新版 `idle[0]` 暂存 5 处新旧画风跳变（MAD `26.15456`），以及既有 `petted[29] → [7]` 观察项（`1.83534 > P95 1.81363`），将在后续批次统一迁至 `master-v3-3q` 时一并消除。

### 5.4 2026-12-05 整头微转向与柔和偏头精修（Batch 1 终审定稿）
- **根因纠偏**：此前局部尝试锁定左 3/4 头壳轮廓与 `0°` 头轴仅移动瞳孔导致“纯转眼珠、头僵死”的机器人感，且 `work-intense` 出现大额头、怒眉与脸颊灰痕；按用户反馈调整为**整头自然微转向 + 柔和偏头 + 双耳/双马尾联动**方案，先在 `build/v3-face-refine-v2-preview/` 完成两轮静态审片（Neon 200% 审片拦截并打回修复 `face-user-sad` 刘海 `y=199` 水平拼接缝与 `face-work-intense` 2 px 细眉后通过用户终审），再正式落地至 `master-v3-3q` 与 Batch 1 十态工程。
- **母件与工程更新**：
  - 将 5 张定稿整头件（`face-user-idle`、`face-user-proud`、`face-user-sad`、`face-work-gentle`、`face-work-intense`，`head-base.png` 与 `face-user-idle.png` 逐字节一致）与 3 张同头型配套整头件（`face-user-blink-half`、`face-user-blink-closed`、`face-user-happy`）归档入 `Art/Sources/master-v3-3q/parts/`，移除已弃用的 7 张旧版错位 `expr-*` 贴片并同步 `manifest.json`；
  - `Art/Miko-Idle-Work.obone`（3.00 MiB，29 贴图，740 bezier / 119 stepped / 0 linear / 0 physics）与 `Art/Miko-Jump.obone`（1.39 MiB，16 贴图，236 bezier / 19 stepped / 0 linear / 0 physics）统一改在 `head` 槽位切换整头件（`expr` 槽置空），落地 `idle` `+2.5°`、`waiting` `+6°`、`review` `+7°`、`failed`/`rain-shelter` `+5.5°`（配垂耳 `16°/17°`）及 `running` `-3.6°`、`work-intense` `-5.5°`（配 `39°` 飞机耳）姿态，同步更新 `Tests/MikoPetTests/M9ManifestTests.swift` 与 `M10ManifestTests.swift` 对应 10 态探针；`Sources/`、`Scripts/`、`Art/Export/` 与 3 套未迁移旧工程/21 张旧 HEIC 共 1,065 个受保护文件零变动。
- **终审与全量必检证据**（完整报告 `build/qa-v3-head-tilt-ab/landing-summary.md`、`report.md`、`build/qa-v3-head-tilt-full/report.md`）：
  - `@openbone/core@0.4.15` `validate` 均返回 `[]`，50 组共享母件哈希零不一致/零缺失；双次独立导出 12 文件（10 HEIC + APNG + `miko-animations.json`）逐字节 SHA-256 12/12 一致；
  - 十态 284 帧零实色触边（`rain-shelter` 左/上/右/下最小余量 `12 / 37 / 59 / 32 px`，伞云 128 pt 净增 `+505 px`；`review[29]` 稿纸净增 `+453 px`）；`notice[7] → running[24]`、`idle` 四分支、`waiting[29] → [15]`、`work-intense`、`jumping[0,29]`、`cheer-jump[0,29]` 接缝 MAD 全部 **`0.00000`**，`running` 主循环接缝 `0.18151`（P95 `1.75839`）；
  - 全十态 7,100 帧列领口采样 0 列露底；177 稳定帧共 **13,275 / 13,275** 头部探针全命中、`nonHeadPixels == 0` 且道具零侵入；
  - Neon 亲自目检 `companion-faces-200pct.png`、`transitions-strip.png`、`chin-collar-300pct.png`、`closeup_384_dark.png`，并在 Orca 内置浏览器实测打开 `build/qa-v3-head-tilt-ab/review.html` 切换 `waiting` / `rain-shelter` 256 pt 与 `头部命中区` 叠加，控制台错误 `0` 条；
  - `bash -n`、`clang -fsyntax-only -Wall -Wextra`、`swift test -Xswiftc -warnings-as-errors`（24 套件 **199 / 199** 通过，0 警告）、`bash Scripts/build_app.sh --release`、`plutil -lint`（`OK`）、`--verify-assets Assets`（`v4, 31 states, 4 badges`）与 `codesign --verify --deep --strict dist/MikoPet.app` 全部通过。

---

## 6. QA 补洞与 Batch 2 落地：`Miko-Standing.obone` 七态（216 帧）迁至 `master-v3-3q`

### 6.1 排期重排与 QA 等姿零像素契约升级
- 结合 Neon 与 Codex 两轮工程复核，在 [docs/miko-art-direction.md](../miko-art-direction.md) 与 [miko-animation-review](../../.agents/skills/miko-animation-review/SKILL.md) 中明确 v2.0 全 31 态坚持 OpenBone 收官、按 **Batch 2（`Miko-Standing` 7 态）→ Batch 3（`Miko-Walk-Carry` 8 态）→ Batch 4（`Miko-Rest` 6 态）** 推进，优先消除高频交互（清醒单击 `waving`、摸头 `petted`）首帧对新 `idle[0]` 的 56,805 px 换脸断层，并借 `tail-grooming` 先行验证连续抱尾结构。
- 升级 [Art/Export/qa_review.py](../../Art/Export/qa_review.py)：补全 8 处站姿等姿接缝检查（`waving[0, 29]`、`petted[0]`、`stretching[0, 29]`、`peeking[0]`、`tail-grooming[0]`、`sneak-snack[0]` ↔ `idle[0]`），明确区分等姿精确契约（`exact: true`，严格要求 `384 px` RGBA 差异像素数为 `0`，不放宽至 `MAD < 0.5`）与连续过渡参考（`exact: false`），缺失参照帧 fail-closed 阻断。

### 6.2 原画先行两轮审片与 23 件站姿母件正式入库
- 经 Neon 300% 首轮审片拦截并打回返修 4 项阻断问题（抱尾缩水与悬空右臂、伸懒腰/挥手细长管与摆腕黑缝、托腮扁窄手臂、偷吃胸口断臂）及音符 `1.3×` 放大后，以 `master-standing-3q.png` 全身同比例参考重绘产出全部 23 件透明母件，经 300% 复检与用户门禁确认后正式归档入 `Art/Sources/master-v3-3q/parts/`（总计 56 件）并登记于 `Art/Sources/master-v3-3q/manifest.json`：
  - 新增 4 张 `401×371` 同头型整头表情（`face-self-petted`、`face-self-groom`、`face-self-snack`、`face-user-caught`，与待机头外轮廓 Alpha/RGB 0 差异）；
  - 新增 8 套饱满 Q 版鼓袖 + 短萌手型、1 条连续蓬松抱尾（`tail-groom-wrap.png`，`397×303`，面积为常态尾 `1.134×`，裙侧到怀中单一完整连通区）及 2 件暖可可道具（`prop-acorn-candy`、`prop-music-note`）；16,379 个半透明外缘样本近白/近黑溢边 `0 / 0`。

### 6.3 `Miko-Standing.obone` 重建、终审与全量必检证据
- **骨骼工程重建与单测同步**：
  - `Art/Miko-Standing.obone`（3.43 MiB，50 根骨骼、40 槽位、39 嵌入贴图，663 bezier / 129 stepped / 0 linear / 0 physics）：`@openbone/core@0.4.15` `validate` 返回 `[]`，46 组跨工程同名母件哈希 0 不一致/0 缺失，基准站姿与 `Miko-Idle-Work.obone` 第 0 帧逐像素完全一致；
  - 导出 `Assets/states/{waving,petted,stretching,peeking,listening,tail-grooming,sneak-snack}.heic`（7 态共 216 帧）并更新 `Assets/miko-animations.json` 对应 7 态 `headHitRegion` 及 `Tests/MikoPetTests/M10ManifestTests.swift` 7 行探针坐标；两次独立导出 8 个文件逐字节 SHA-256 100% 一致，1,129 个受保护文件（含其余 24 张 HEIC、4 套工程、Batch 1 母件与 `Sources/`）零变动。
- **量化、300% 成片与 Orca 内置浏览器终审证据**（完整报告 `build/qa-batch2-standing-ab/landing-summary.md`、`report.md`、`build/qa-batch2-standing-full/report.md`）：
  - 七态 A/B 审片 **PASS（阻断 0、观察 0）**：9 处站姿等姿接缝（`waving[0,29]`、`petted[0]`、`stretching[0,29]`、`peeking[0]`、`tail-grooming[0]`、`sneak-snack[0,35]` → `idle[0]`）全部 **`0` 差异像素（MAD `0.00000`）**；5 个主循环首尾（含旧版观察项 `petted[29]→[7]`）接缝 MAD 全部 **`0.00000`**；全片 216 帧零实色触边（实色最小余量 `18 px`、含半透明最小 `15 px`）；173 稳态帧 **12,975 / 12,975** 头耳探针 100% 命中、`nonHeadPixels == 0`、道具与双臂入侵头区 `0 px`；
  - `replay_standing.py` 输出 60 fps 128 pt 2× 站姿回放（`build/batch2-standing-128pt.mp4`，3,022 帧 / 50.37 s，全部解码通过）；Neon 亲自 300% 目检 `baked-300pct-check.png`、`transitions-strip.png`、`closeup_384_dark.png` 与 `silhouette_128.png`，并在 Orca 内置浏览器实机打开 `build/qa-batch2-standing-ab/review.html` 切换 `tail-grooming` / `sneak-snack` 256 pt 并叠加 `头部命中区` 核验正常，控制台错误 `0` 条；
  - 全套必检全绿：`py_compile` 7 份脚本、`bash -n`、`clang -fsyntax-only -Wall -Wextra`、`swift test -Xswiftc -warnings-as-errors`（24 套件 **199 / 199** 通过，0 Swift 源码警告）、`bash Scripts/build_app.sh --release`、`plutil -lint`（`OK`）、`--verify-assets Assets`（`v4, 31 states, 4 badges`）与 `codesign --verify --deep --strict dist/MikoPet.app` 全部通过。
- **阶段性过渡说明（待 Batch 3 / Batch 4 闭合）**：
  - 全量 31 态报告观察项已归 `0`，仅剩未迁移的 `Miko-Walk-Carry.obone`（Batch 3，8 态）与 `Miko-Rest.obone`（Batch 4，6 态）对应的 5 处既有接缝阻断（`landing[0]→dragged[14]` 差 `10 px`、`landing[11, 29]` / `sleeping[30]` / `startled[29]` → `idle[0]` 各差 `56,805 px`），将随 Batch 3 / Batch 4 整套迁移依次清零。

---

## 7. Batch 3 落地：`Miko-Walk-Carry.obone` 八态（240 帧）迁至 `master-v3-3q` 与五组起拎逐源实测

### 7.1 原画先行门禁与 134 件母件入库
- 以批准版 `master-standing-3q.png` 为基准，独立绘制 13 张全身多视角/动作参考原画（左/右正侧、微右 3/4、左/右及斜侧抱尾踮步、悬空三档摆位、屈膝/摔坐着陆与左/右贴边探头），产出 134 张新增配准透明母件（95,619 个半透明外缘像素近白/近黑溢边 `0 / 0`，最大轴密度比 `0.933×`），严格守恒左走/左踮步/左探头露左马尾丝带与左胸金章、右朝向丝带与金章转入遮挡（`0 px` 误露）；
- 首轮一次通过 Neon 300% 审片与用户门禁确认后，全部 134 张透明 PNG 归档入 `Art/Sources/master-v3-3q/parts/`（总计 190 件）并增量登记于 `Art/Sources/master-v3-3q/manifest.json`；同步在 [Art/Export/qa_review.py](../../Art/Export/qa_review.py) 补入 `landing[12] → dragged[14]` 零像素接缝校验。

### 7.2 13 槽 `Miko-Walk-Carry.obone` 重建、五组起拎与防脚滑实测
- **骨骼工程与单测同步**：
  - `Art/Miko-Walk-Carry.obone`（45 根骨骼、13 核心槽 + 5 着陆/贴边专用槽、141 嵌入纹理，3,164 bezier / 430 stepped / 0 linear / 0 physics）：`@openbone/core@0.4.15` `validate` 返回 `[]`，跨工程共享纹理哈希差异 `0`，`setupPose` 与 `Miko-Idle-Work.obone` 第 0 帧逐像素完全一致；
  - `setupPose`、120 个步态帧与 30 个悬空帧全程保持核心 13 槽非空与同槽顶点数/三角形索引一致（零改动兼容 `grip.py`），5 个附加槽在起拎来源与悬空段保持为空；
  - 导出 `Assets/states/{running-left,running-right,tiptoe-left,tiptoe-right,dragged,landing,edge-peek-left,edge-peek-right}.heic`（8 态共 240 帧）并更新 `Assets/miko-animations.json` 对应 8 态头区与 `dragged` 抓点网格，同步更新 `Tests/MikoPetTests/M10ManifestTests.swift` 8 行探针坐标；两次独立导出 9 文件逐字节 SHA-256 一致，177 个受保护文件零变动。
- **量化、五组起拎、防脚滑与浏览器终审证据**（完整报告 `build/qa-batch3-walk-carry-ab/landing-summary.md`、`report.md`、`pickup-5sources-check.json`、`stride-slip-check.json`）：
  - 八态 A/B 审片 **PASS（阻断 0、观察 0）**：着陆全部四处端点（`landing[0,12] → dragged[14]`、`landing[11,29] → idle[0]`）与四组步态八处转身端点全部 **`0` 差异像素（MAD `0.00000`）**；四组步态循环接缝均低于片内 P95，左右贴边循环接缝 MAD 均为 `0.00000`；非贴边 6 态全帧零触边（实色最小余量 `19 px`、含半透明 `16 px`），左右贴边稳态双耳均可见、180 稳态帧 **13,500 / 13,500** 探针全命中、`nonHeadPixels == 0`；
  - **五组起拎逐源实测**：覆盖全部 121 个来源网格与 484 个双方可见实色抓点（实调编译后 `MikoPetCore.AnimationState.gripCompensation` 与离线双线性插值误差 `≤ 0.000024 pt`），中位/最大残差为 `idle` `0.10 / 0.15 pt`、`running-left` `0.13 / 0.75 pt`、`running-right` `0.10 / 1.14 pt`、`tiptoe-left` `0.21 / 2.77 pt`、`tiptoe-right` `0.81 / 3.54 pt`（最大点位于右踮步第 17 帧重叠双鞋边界，小于单网格 `5.33 pt` 步距）；
  - **C 步态防脚滑实测**：经 `MikoMotion` 连续驱动（固定 60 Hz 与抖动步长）核验四组 `62.4 px` 步态，`running-left/right` 与 `tiptoe-left/right` 支撑鞋底最大世界 X 漂移仅 **`0.0000023–0.0000133 px`**；`replay.py` 两段 60 fps 回放（219 / 297 帧）完整解码；
  - Neon 亲自 300% 目检 `baked-300pct-check.png`、`transitions-strip.png`、`pickup-5sources-check.png` 与 `closeup_384_dark.png`，并在 Orca 内置浏览器实机打开 `build/qa-batch3-walk-carry-ab/review.html` 切换 `tiptoe-left` / `edge-peek-right` 256 pt 并叠加 `头部命中区` 核验正常，控制台错误 `0` 条；
  - 全套必检全绿：`py_compile` 7 份脚本、`bash -n`、`clang -fsyntax-only -Wall -Wextra`、`swift test -Xswiftc -warnings-as-errors`（24 套件 **199 / 199** 通过，0 源码警告）、`bash Scripts/build_app.sh --release`、`plutil -lint`（`OK`）、`--verify-assets Assets`（`v4, 31 states, 4 badges`）与 `codesign --verify --deep --strict dist/MikoPet.app` 全部通过。
- **阶段性过渡说明（仅余 Batch 4 收官）**：
  - 全量 31 态报告观察项为 `0`，仅余未迁移的 `Miko-Rest.obone`（Batch 4，6 态）对应的最后 2 处旧接缝阻断（`sleeping[30] → idle[0]` 与 `startled[29] → idle[0]`，各差 `56,805 px`），将在 Batch 4 统一切至 `master-v3-3q` 后彻底清零。

---

## 8. Batch 4 收官与全 31 态（932 帧）统一完成：`Miko-Rest.obone` 六态迁至 `master-v3-3q`

### 8.1 原画先行门禁与 38 件母件入库
- 以批准版 `master-standing-3q.png` 与 `master-sitting-3q.png` 为基准，独立绘制 8 景 Rest 动作参考原画（乖坐、捧杯轻啜与落杯、站姿掩嘴哈欠、抱尾蜷睡、惊醒扶膝半起、困倦托颊缓神、背手鼓腮赌气），产出 38 件新增配准透明母件（含 6 张 `401×371` 同头型整头表情、马克杯/三段热气与抱尾/托颊/背手肢体件，近白与近黑溢边 `0 / 0`，最大线性密度比 `1.690×`）；
- 首轮一次通过 Neon 300% 审片与用户门禁确认后，全部 38 件透明 PNG 原字节归档入 `Art/Sources/master-v3-3q/parts/`（母件库增至 **228 件**）并增量登记于 `Art/Sources/master-v3-3q/manifest.json`（保留原画坐标并补录 11 组正式成片配准，逆向校验可逐字节还原）；同步在 [Art/Export/qa_review.py](../../Art/Export/qa_review.py) 补齐 Rest 6 处等姿接缝校验，使全库等姿零差异边界达 **27 处**。

### 8.2 授权的两处分层导出器微调与 `Miko-Rest.obone` 瘦身重建
- **受控导出器调整（仅作用于 `layered_head` 工程，旧单槽路径零改动）**（[Art/Export/export.py](../../Art/Export/export.py)）：
  - 分层 `sleeping` 改用与 `idle` 相同的标准 `from_pillow` 4:4:4 无损编码，消除旧色度舍入在 `sleeping[0]` 与 `sleeping[41]` 相对 `idle[0]` 各产生的 19 像素差异（`rain-shelter` 与旧单槽 `sleeping` 保持原路径）；
  - 分层 `startled` 沿用 `running` / `jumping` 先例，在熟睡承接帧 `0` 测量运行时固定 `headHitRegion`（因抱尾起姿与站姿终点的双耳可见 Y 区间完全不相交），并另以离线逐帧动态头耳探针核验全部 30 格（**2,250 / 2,250** 命中）。
- **骨骼工程大幅瘦身与清单/测试同步**：
  - `Art/Miko-Rest.obone` 由旧版 **183 张纹理、20.14 MiB、4,559 个线性键** 重建为 **58 张纹理、4.81 MiB**（体积缩小 **76.1%**，43 根骨骼、19 槽位，**1,533 bezier / 327 stepped / 0 linear / 0 physics**），`@openbone/core@0.4.15` `validate` 返回 `[]`，基准设姿与 `idle[0]` 逐像素一致；
  - 导出 `Assets/states/{sitting,drinking,sleeping,startled,drowsy-sit,pouting}.heic`（6 态 7 条时间轴共 192 帧，全部 4:4:4、Alpha 0 差异）并仅更新 `Assets/miko-animations.json` 对应 6 态 `headHitRegion`（保留全部切片与 `firstSipCompleteFrame: 26`）；两次独立导出 7 文件逐字节 SHA-256 100% 一致，317 个受保护文件哈希零变动；
  - `drowsy-sit` 以地面原点 94.5% 缩放配准（+41 px X）、`pouting` 配准（+28 px X），完整兼容既有 `Tests/MikoPetTests/M9ManifestTests.swift` 探针零改动，并同步更新 `Tests/MikoPetTests/M10ManifestTests.swift` 对应 6 行探针坐标。

### 8.3 全 31 态（932 帧）终审、浏览器实机核验与全套必检证据
- **全库 31 态终审清零（完整报告 `build/qa-batch4-rest-ab/landing-summary.md`、`report.md`、`build/qa-31states-final-full/report.md`）**：
  - 六态 A/B 与 **全 31 态（932 帧）自动审片均为 PASS，阻断 `0`、观察 `0`**；全库 **27 / 27 处等姿接缝**（含原先最后 2 处 `sleeping[30] → idle[0]` 与 `startled[29] → idle[0]`）在 384 px 与 128 pt 下全部为 **`0` 差异像素（MAD `0.00000`）**；
  - 全部 5 套 OpenBone 工程统一收官（合计 `22.92 MiB`、`283` 张嵌入贴图，**`0` 线性键、`0` 物理约束**，跨工程 `22` 组共享同名母件哈希不一致 `0`、核心母件缺失 `0`）：`Miko-Idle-Work.obone`（3.00 MiB / 29 贴图）、`Miko-Jump.obone`（1.39 MiB / 16 贴图）、`Miko-Standing.obone`（3.43 MiB / 39 贴图）、`Miko-Walk-Carry.obone`（10.29 MiB / 141 贴图）、`Miko-Rest.obone`（4.81 MiB / 58 贴图）；
  - Rest 六态全帧最小实色边距 `17 px`、足底 `y = 360–361`；89 个固定探针采样帧 100% 命中、`nonHeadPixels == 0`，马克杯/蒸汽/托颊手/怀中尾毛连同 Alpha ≥ 1 半透明边与头区交集全为 `0 px`；`pouting` 稳态固定指针连续 `2,979 ms` 持续命中；左马尾丝带与左胸金章全帧守恒。
- **300% 目检、60 fps 回放与 Orca 内置浏览器实机核验**：
  - `replay_rest.py` 导出 60 fps 128 pt 回放 `build/batch4-rest-replay/Miko-Sitting-Tea-128pt.mp4`（606 / 606 帧，10.10 s）与 `Miko-Sleep-Wake-128pt.mp4`（784 / 784 帧，13.07 s），全部完整解码；
  - Neon 亲自 300% 目检 `baked-300pct-check.png`、`transitions-strip.png` 与 `closeup_384_dark.png`，并在 Orca 内置浏览器打开 `build/qa-batch4-rest-ab/review.html`（切换 `drinking` / `sleeping` / `pouting` 256 pt 并叠加 `头部命中区`）与 `build/qa-31states-final-full/review.html`（展开全部 31 态核验）目检通过，两页控制台错误均为 `0` 条；
- **全套交付必检全绿**：
  - `py_compile`（7 份导出与审片脚本）、`bash -n Scripts/build_app.sh Scripts/setup_local_signing.sh`、`clang -fsyntax-only -Wall -Wextra` 均退出 `0`；
  - `swift test -Xswiftc -warnings-as-errors`（24 套件 **199 / 199** 通过，Swift 源码 0 警告；注：本机 Command Line Tools 链接器带两条既有搜索目录提示 `Developer/usr/lib` 与 `Developer/Library/Frameworks`，不影响编译与测试结果）；
  - `bash Scripts/build_app.sh --release`、`plutil -lint dist/MikoPet.app/Contents/Info.plist`（`OK`）、`dist/MikoPet.app/Contents/MacOS/MikoPet --verify-assets Assets`（`v4, 31 states, 4 badges`）与 `codesign --verify --deep --strict dist/MikoPet.app` 全部通过。

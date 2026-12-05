---
name: miko-animation-review
description: >-
  Review and QA MikoPet animation assets (Art/*.obone, Assets/states/*.heic, Assets/badges/*.png,
  Assets/miko-animations.json) against art direction, OpenBone rigging contracts, 96/128pt
  readability, cross-state seams, and A/B baselines. Use before accepting or exporting any Miko
  animation or character art change.
---

# Miko 动画资产审片与 Visual QA 指南

本 Skill 为 `orca-pets` 仓库专用审片规程，用于评估现有动画或验收重制批次。审片标准严格以两份仓内权威契约为准：
- 美术、比例、色板、拆件与 128 pt 剪影规范：[docs/miko-art-direction.md](../../../docs/miko-art-direction.md)
- OpenBone 绑定、曲线、物理边界与清单契约：[docs/miko-openbone-rigging.md](../../../docs/miko-openbone-rigging.md)

## 1. 运行离线 Visual QA 报告脚本

所有审片产物一律输出到仓库 `build/` 目录（已被 `.gitignore` 忽略，严禁提交到 Git）。

```bash
# A. 对当前仓库 Assets 执行全量或指定状态基线体检
build/miko-art-venv/bin/python Art/Export/qa_review.py \
  --assets Assets \
  --art Art \
  --out build/qa-baseline

# B. 修改资产后，对候选导出目录与基线做 A/B 同屏对比（推荐指定本次改动的状态列表）
build/miko-art-venv/bin/python Art/Export/qa_review.py \
  --assets build/miko-candidate \
  --baseline Assets \
  --art Art \
  --states idle notice running work-intense review rain-shelter cheer-jump \
  --out build/qa-ab-batch1
```

若需要原速检查动作流畅度，可直接用浏览器（在 Orca 中优先使用 `orca-cli` 内置浏览器）打开输出的 `build/<dir>/review.html` 互动审片页，支持 96/128/192/256 pt 缩放、深浅底切换、原速 / 0.25× 慢放、逐帧步进与 A/B 并排对照。

## 2. 自动化量化卡点（必须逐项核对 `report.json` / `report.md`）

1. **非预期裁边检查**：除有意贴边的 `edge-peek-left` / `edge-peek-right` 外，其余全部状态在 `Alpha ≥ 128` 下触及四边（`x=0/383`、`y=0/383`）的帧数必须为 `0`。
2. **关键道具 128 pt 轮廓增量**：在 `128 × 128`、`Alpha ≥ 128` 尺度下核对道具向外扩展角色剪影的有效像素（例如 `review[29]` 举稿目标 `≥ 220 px`，且与眼部保留清晰负空间）。
3. **跨状态真实播放接缝**：重点核对真实衔接边界的像素跳变，防止“一帧硬切回正”；契约约定为**完全同一姿势的首尾帧**必须按**零像素差异**（`pixels == 0` / `MAD == 0`）验收，不得放宽至 `MAD < 0.5`：
   - 站姿核心与高频互动：`notice[0]`、`jumping[0, 29]`、`cheer-jump[0, 29]`、`waving[0]`、`petted[0]`、`stretching[0]`、`peeking[0]`、`tail-grooming[0]`、`sneak-snack[0, 35]` ↔ `idle[0]`（以及 `waving[29]`、`stretching[29]` 回 `idle[0]`）
   - 工作入座：`notice[7] → running[24]`（站姿起念进坐下工作）
   - 拖拽与着陆：`landing[0] ↔ dragged[14]`、`landing[11] / landing[29] ↔ idle[0]`
   - 睡眠与惊醒：`sleeping[30] ↔ idle[0]`、`startled[0] ↔ sleeping[21..29]`、`startled[29] ↔ idle[0]`
4. **循环接缝与静帧诊断**：循环态末帧→首帧像素差必须与**同状态片内相邻帧中位 / P95** 对比（**禁止跨不同动作直接比绝对像素差**）；仅当末→首差值显著高于本状态 P95 时判为疑似跳帧；标注片内零变化重复帧供确认是否为有意停顿（如末格静立/眨眼停顿）。
5. **骨架与母件健康度**：
   - 核对 `.obone` 约束与曲线统计（新改动作须减少密集线性烘烤、避免未升级导出器前引入 Physics 约束）；
   - 核对 5 套 `.obone` 共享母件哈希一致性与同帧主要部件有效采样密度比（防止某道具清晰度远超角色本体 2× 以上）。
6. **头部命中区与物理抓点**：导出日志须确认 `nonHeadPixels == 0`、全部稳态 5×5 探针 100% 命中，且走路/踮步每圈 24 格对齐 `62.4 px` 步长、5 组 `dragPickupOffsets` 完整更新；验收 `Miko-Walk-Carry.obone` 时须**逐源核验** `idle`、`running-left/right`、`tiptoe-left/right` 全部 5 组起拎贴手无瞬移（不可仅凭 `replay.py` 的单点 `idle` 起拎放行）。

## 3. 人工/视觉必检项（禁止仅凭数值或缩略图放行）

必须用 `read_file` 对关键部位做 **1:1 原尺寸及 300% 局部放大裁切目检**（不仅看 96/128 pt 缩略图），重点核查以下一票否决红线：
- **原画来源合规**：严禁出现程序化几何图元（PIL/Canvas 胶囊、多边形肉团）拼画的人物手掌、手臂、头发或五官；
- **颈部与腿根（零悬空、零方块）**：头部上移/歪头 18° 时下巴与脖子/领口紧密相接、零悬空白缝；裙摆上提时大腿根平滑自然、无像素拉伸方块；
- **耳根与双马尾（零网格撕裂）**：压低飞机耳 40° 或大幅甩头时，独立耳层与独立双马尾层各自完整，严禁出现三角形缺失缺口或丝带硬折；
- **手臂与手掌（零香肠节、零畸形肉团）**：大动作（举臂、举伞、举稿、欢呼、持糖）手臂具有自然布料褶皱与连续线条，手掌具有清晰自然的 Q 版五指/拇指比例；
- **深浅壁纸边缘**：半透明抗锯齿边缘在深底（`#262A30`）与浅底（`#E6E8EC`）下均无白边、黑圈或杂色像素；
- **128 pt 辨识度**：`0.5 s` 一瞥可分辨工作/疾打/等待/待阅/撑伞与各类闲置小剧场。

## 4. 审片输出格式

每次审片须输出结构化结论，明确区分 **阻断项（必须修）** 与 **观察项（可后续优化）**：
- **审片判定**：`PASS` 或 `BLOCKED`
- **被验对象**：分支/提交或候选目录、涵盖状态清单
- **阻断项**：精确到 `<state>[<frame>]`、对应 `.obone` 槽位/图层、量化指标与视觉表现
- **必检回归证据**：`swift test -Xswiftc -warnings-as-errors`、`Scripts/build_app.sh --release`、`--verify-assets Assets`、`plutil -lint`（涉及正式资产入仓时必跑）

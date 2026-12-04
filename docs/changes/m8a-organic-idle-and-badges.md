# M8a · 有机闲置节律、非均匀眨眼与手绘共存角标变更记录

- **日期**：2026-12-03
- **仓库**：`/Users/poco/Projects/orca-pets`
- **基线版本**：`main 9cd1b36`（衔接 [m7-openbone-animation-unification.md](./m7-openbone-animation-unification.md) 与 [miko-v2-design-blueprint.md](../miko-v2-design-blueprint.md)）
- **被验产物**：`dist/MikoPet.app`（release 构建、ad-hoc 签名并严格验签，`arm64` UUID `3C632C6B-C438-3E5F-94E8-A73F6B5066B1`，二进制 SHA-256 `417ae92e2181583e4ac12ee8ecf75321796993c0c11b6d5006ddd528df7053fc`，包体积 `43 MB`）

## 1. 目标与验收条件
- 落地 Miko 2.0 阶段一 **M8a（零新角色图集 · 有机闲置与绘本角标）**：
  1. 重构 `IdleCompanionEngine`：废除固定 `[24, 30, 26, 34]` 秒数组与 `playlist` 顺序取模，改为可注入种子的非周期抖动间隔（白昼 `16–40 s`，深夜拉长留白）、近期 2 动作冷却降权、昼夜 4 时段情境权重与按需平滑插值入睡阈值（白昼 `180 s` → 深夜 `90 s`，零额外后台轮询）；
  2. 升级 `SpriteAnimator` 待机眨眼（复用 `idle 27–29`）：废除 `[2, 3, 2]` 固定周期，改为可注入种子的 `1–5` 次呼吸非均匀自然分布（偏重 `2–3` 次呼吸）；
  3. 制作并接入 4 枚同画风手绘共存角标贴图（`Assets/badges/{waiting,failed,review,running}.png`，`128×128 px` 透明 RGBA8，暖可可描边 + `6–8 px` 暖奶油浅色外描边衬底），在 `miko-animations.json`（保持 `v3`）显式声明并接入 `AssetResolver.packageAssets`、`--verify-assets` / `--package-assets` 与 `PetContentView` 缓存加载（兼容无角标旧包矢量回退）。
- 约束与验收门禁：
  - 保持 4 态 LRU 缓存容量、既有 18 态 HEIC、L0 零权限与低唤醒纪律；不引入新权限或 M8b 跨态剧情；
  - 既有 v1/v2/v3 清单与原有 104 项单测零回归；`swift test -Xswiftc -warnings-as-errors`、`bash Scripts/build_app.sh --release`、`plutil -lint`、`--verify-assets Assets` 全部通过；
  - 独立复核闭合全部阻断项。

## 2. 实际改动
- **手绘共存角标资产与打包校验链路**：
  - `Assets/badges/waiting.png`、`Assets/badges/failed.png`、`Assets/badges/review.png`、`Assets/badges/running.png`：新增 4 枚 `128×128 px` 透明 RGBA8 暖可可描边手绘微符（暖琥珀歪斜小问号气泡、迷你小雷云配水蓝雨珠、亮薄荷金星徽章、暖橙爪印星火），实测四向暖奶油外描边宽度 `7–8 px`，外缘全透明无裁切。
  - `Assets/miko-animations.json`：保持 `version: 3`，顶层新增 `"badges"` 声明 4 枚角标相对路径。
  - `Sources/MikoPetCore/PetStateController.swift`、`Sources/MikoPetCore/AnimationManifest.swift`：`PetBadge` 补齐 `CaseIterable`；`AnimationManifest` 新增可选 `badges: [String: String]?` 字段及未知 key/路径安全校验；`ResolvedAssets` 新增 `badgeURLs`，`AssetResolver` 复用沙箱与防符号链接逃逸检查并在 `packageAssets` 中自动按清单复制角标，缺失或越界抛 `AssetResolverError.missingBadgeImage`；无 `badges` 的旧 v1/v2/v3 资产包完全兼容。
  - `Sources/MikoPetCore/BadgePNG.swift`、`Sources/MikoPet/SpriteSheet.swift`、`Sources/MikoPet/PetPanel.swift`、`Sources/MikoPet/MikoPetApp.swift`：新增纯 Swift PNG chunk 边界、IEEE CRC-32、`IHDR`、连续非空 `IDAT` 与无尾随 `IEND` 完整性校验（防 macOS ImageIO 宽容放行截断或损坏 IDAT 的 PNG）；`SpriteSheet` 独立解码 `badgeImages`（不占用 4 态 `StateFrameCache` 槽位）并在 `--verify-assets` / `--package-assets` 校验输出中报告角标数量；`PetContentView` 启用 `badgeLayer` 的 `.linear`/`.trilinear` 滤波并优先使用手绘贴图（缺省时平滑回退原矢量绘制）。
- **有机闲置引擎与非均匀眨眼**：
  - `Sources/MikoPetCore/IdleCompanionEngine.swift`：内置确定性 `SplitMix64` `SeededGenerator`、昼夜 4 时段 `TimeOfDayPhase` 与本地小时归一化上下文 `IdleScheduleContext`；实现白昼 `16–40 s` 对称三角抖动间隔（深夜按 `1.25×` 平滑拉长）、白昼 `180 s` ↔ 深夜 `90 s` 按需线性平滑插值入睡阈值、4 时段候选权重与最近 2 次动作冷却降权（倒数第 2 次 `0.35×`、最近 1 次 `0.10×`，含 `postWorkStretch`）、`Dock to Orca` 禁散步与即时取消、离开任意非 `.idle` 底态回 `.idle` 时重置空闲锚点，以及 `reset()`/`.sleeping`/one-shot 期间 `nextDeadline == nil`。
  - `Sources/MikoPetCore/SpriteAnimator.swift`：新增可注入 `blinkSeed`（保留首轮 `breathsUntilBlink = 1` 确保前 30 帧遍历与 M7 过渡零回归），将后续眨眼呼吸间隔升级为 `1–5` 次非均匀分布（`1: 12%`、`2: 34%`、`3: 30%`、`4: 16%`、`5: 8%`）。
  - `Sources/MikoPet/MikoPetApp.swift`：运行时向 `IdleCompanionEngine` 与 `SpriteAnimator` 注入非敏感随机种子，向 `idleEngine` 各调用点传入 `IdleScheduleContext.current()`，并将 `spriteSheet.badgeImages` 注入 `PetContentView`。
- **测试套件扩充**：
  - `Tests/MikoPetTests/IdleCompanionEngineTests.swift`、`SpriteAnimatorTests.swift`、`AnimationManifestTests.swift`、`PerStateAnimationTests.swift`：完整保留原有 104 项测试，扩充至 **114 项**，覆盖种子可重放与非周期间隔、昼夜插值与跨时段入睡、近期 2 动作冷却、离开长时工作态重置锚点、1–5 次呼吸非均匀眨眼分布、4 枚 128 px RGBA 角标核验、PNG chunk/CRC 完整性、坏声明/逃逸符号链接拒收与无角标旧包兼容。

## 3. 验证记录
- **自动化测试与静态检查**（完整原始输出见 `.build/m8a-verification.log`）：
  - `swift test -Xswiftc -warnings-as-errors`：**114 / 114** 项通过（12 个测试套件，耗时 `1.605 s`，0 Swift 源码警告；CLT 链接器搜索路径告警为本机基线既有）。
- **Release 打包、验签与 CLI 回归验证**：
  - `bash Scripts/build_app.sh --release`：输出 `Verified manifest v3, 18 states, 4 badges.`，成功打包并严格验签 `dist/MikoPet.app`（`Contents/Resources` 含 `miko-animations.json`、18 张 `states/*.heic` 与 4 张 `badges/*.png`，共 `41 MB`）。
  - `plutil -lint dist/MikoPet.app/Contents/Info.plist`：`OK`。
  - `codesign --verify --deep --strict --verbose=2 dist/MikoPet.app`：`valid on disk` / `satisfies its Designated Requirement`。
  - `dist/MikoPet.app/Contents/MacOS/MikoPet --verify-assets Assets`：`Verified manifest v3, 18 states, 4 badges.`（exit 0）。
  - 仓库外隔离目录 CLI 兼容与负例复测：无角标 v1/v2/v3 旧包及 JPEG 角标在 `--verify-assets` / `--package-assets` 均退出 0；截半 IDAT（`11,657 / 23,315` 字节）与 IDAT 偏移 `8,326` 单字节翻转的 `review.png` 在两项 CLI 中均报 `Failed to decode badge 'review' ...` 并退出 1。
  - 视觉与离屏核验：离线对比图 `build/miko-badges-preview.png`（不纳入提交）实测深/中灰/浅三底色下 `128 px`、`46 px (@2x)`、`23 px (@1x)` 与 `96 pt` / `128 pt` 角色叠加图均清晰可辨；离屏 `PetContentView` 验证 `96 pt`（角标 `23×23 pt`）与 `128 pt`（角标 `31×31 pt`）布局、贴图加载、矢量回退与滤波生效。
- **独立复核与 1 轮互评（因 Opus 5.5 第三方配额耗尽，按 `orca-development` 规范由 Neon + Astra 并行另开两路全新只读会话双审互评替代）**：
  - **首轮独立初审与 1 轮互评**：两路独立只读会话（Neon：`gemini-4-neon-xhigh`；Astra：`gpt-6.2-astra / xhigh`）交叉识别并经 1 轮互评收敛确认 2 项阻断：
    1. `SpriteSheet.swift` 仅依赖 macOS ImageIO 放行了截断在 IDAT 中段或 IDAT 单字节损坏的 PNG 角标；
    2. `IdleCompanionEngine.swift:133` 离开 `.review`/`.waiting`/`.failed` 返回 `.idle` 时未重置空闲锚点，导致深夜阈值降至 `90 s` 后在 `90–180 s` 区间回空闲约 `50 ms` 瞬睡。
  - **定点回流修复与定向复验终审**：两项阻断回流 Codex 最小修复（新增 `BadgePNG.swift` 完整 chunk/CRC-32 校验、修正 `noteBaseStateChanged` 为 `oldState != .idle` 并补齐单测与 CLI 负例）后，向原两路只读会话续派定向复验，**Neon 与 Astra 双审终审均返回 PASS（0 阻断，原反例、直接影响及最新二进制/角标 SHA-256 全部核验闭合）**。
  - **留存非阻断观察与待证项**：
    - 非阻断观察：`AnimationManifest.swift` 校验空 `badges` 路径复用 `validateSheetPath`，抛出的诊断错误枚举为 `emptySpritesheetName`（校验已严格拒收，仅文案细节，不扩项改动）；
    - 待证项（不阻断交付）：蓝图第 175 行要求的真实桌面 `96 pt` 深浅壁纸实屏目视抽检，可由用户直接运行 `open dist/MikoPet.app` 确认。

# 方案 C 角色重塑与 18 态桌宠升级变更记录

- **日期**：2026-12-02
- **仓库**：`/Users/poco/Projects/orca-pets`
- **基线**：`HEAD c9c9628`（衔接 [m4-bilingual-language-setting.md](./m4-bilingual-language-setting.md)）
- **被验产物**：`dist/MikoPet.app`（release 构建、ad-hoc 签名并严格验签，`arm64` UUID `55EF598B-AD73-3435-9AF3-7C8B66851799`）

## 1. 目标与验收条件
- 将原侧边栏像素小宠 Miko 全面重塑为**方案 C（软糯治愈高清 Q 版桌宠）**，锁定约 2.2 头身、暖可可描边、薄荷丝带双马尾、薄荷奶油连帽卫衣 + 左胸金星徽章、藏青百褶裙、爪印笔记本与蓬松狐尾。
- 扩展为 **18 行完整桌宠精灵表**（`3072×9216`，6 列 × 18 行，每帧 `512×512` 透明直通 RGBA8，`version: 2`，`renderingMode: "smooth"`）：
  - 保留原有 9 个状态名与行序兼容（`idle`、`running-right`、`running-left`、`jumping`、`waiting`、`running`、`review`、`waving`、`failed`，完整兼容 L1 `TypingRhythmEngine` 帧索引与 M3 Orca 代理状态）；
  - 新增 9 个桌宠专属态：`dragged`、`petted`、`sleeping`、`startled`、`stretching`、`drinking`、`listening`、`peeking`、`sitting`。
- 桌宠交互与渲染升级：
  - `PetPanel` 按清单切换 `.linear` / `.trilinear` 高清平滑滤波（保留对 v1 `.pixelated` 清单的兼容）；
  - 拖拽改播被拎起悬空晃荡（`dragged`）；悬停直接触发摸头享受（`petted`）且移出即时结束；
  - 长时间静默空闲自动进入抱尾打盹（`sleeping`，零多余唤醒），单击打盹中的 Miko 触发惊醒（`startled`）；持续工作结束后自动伸懒腰（`stretching`）；
  - 闲置期在全桌面常驻模式下轮播托腮、喝热饮、哼歌、坐姿、伸懒腰及屏内夹紧的轻快散步；吸附 Orca 模式下绝不漂移散步；隐藏、锁屏、休眠与预览模式下零闲置定时器运行。

## 2. 实际改动
- `Assets/miko-spritesheet.png`、`Assets/miko-animations.json`、`Assets/miko-fox-animated.png`（替换）：由方案 C 三视图与 18 组多帧素材经自动透明抠图、封闭背景空隙剔除、暗底边缘去晕染、跨状态头身比例统一及基线对齐生成。
- `Scripts/build_miko_spritesheet.swift`（新增）：无外部依赖的原生 Swift 精灵表构建与自检工具（支持深/浅色接触表预览、边缘防裁切校验、帧占用校验与 APNG 生成）。
- `Sources/MikoPetCore/AnimationManifest.swift`（修改）：扩展 `PetStateName` 至 18 态，新增 `SpriteRenderingMode` 与 `effectiveRenderingMode`（v2 默认 `.smooth`，v1 默认 `.pixelated`）。
- `Sources/MikoPetCore/PetStateController.swift`（修改）：新增 `PetIdleActivity`、`wakingStartled` 交互、拖拽切 `dragged`、悬停切 `petted` 并移出即止、单击唤醒熟睡态触发 `startled`、一次性 `stretching` 完播回落及高优先级事件自动清空闲置活动。
- `Sources/MikoPetCore/IdleCompanionEngine.swift`（新增）：纯函数确定性闲置陪伴调度引擎（含 3 分钟入睡、10 秒工作后伸懒腰、模式区分小剧场轮播及屏幕可见区内夹紧折返散步）。
- `Sources/MikoPetCore/Localization.swift`（修改）：补全 18 态中英双语标签。
- `Sources/MikoPet/PetPanel.swift`（修改）：新增 `setRenderingMode(_:)` 并在平滑模式启用 `.linear` / `.trilinear` 滤波。
- `Sources/MikoPet/MikoPetApp.swift`（修改）：接入渲染模式切换、单次定时 `idleBehaviorTimer`、散步 `strollTimer` 及隐藏/锁屏/休眠/预览/拖拽/重置位置全路径生命周期回收。
- `Tests/MikoPetTests/`（修改 + 新增 `IdleCompanionEngineTests.swift`）：更新 18 态清单/动画/交互单测，新增闲置轮播、入睡、完工伸懒腰、吸附禁散步与屏边折返测试。
- `README.md`（修改）：同步更新 M5 说明与重建资产命令。

## 3. 验证记录
- 美术抠图与对齐视觉验收：18/18 态原图逐张审图；生成深色（`#181C24`）与浅色接触表及 1:1 512×512 放大复核，确认无白边晕染、封闭空隙剔除干净且笔记本爪印等小细节完整保留，0 边缘裁切像素。
- `swift test`：**73 / 73** 项通过（10 个测试套件，1.570s）。
- `swift build -Xswiftc -warnings-as-errors`：通过，0 Swift 源码警告。
- `bash Scripts/build_app.sh`：构建并严格验签 `dist/MikoPet.app`（`arm64` UUID `55EF598B-AD73-3435-9AF3-7C8B66851799`）。
- 冷启动冒烟测试（直接启动打包内可执行文件 2 秒后 `SIGTERM` 退出）：`stdout = 0 bytes`、`stderr = 0 bytes`，资源解码与面板初始化无错误。
- 待人工实机体验：运行 `open dist/MikoPet.app`，实际体验 96–256pt 高清平滑观感、悬停摸头、拖拽拎起、右键预览全部 18 态及全桌面常驻闲置小剧场。

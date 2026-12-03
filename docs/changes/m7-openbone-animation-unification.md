# M7 · OpenBone 全 18 态动作重制与物理/过渡联动变更记录

- **日期**：2026-12-03
- **仓库**：`/Users/poco/Projects/orca-pets`
- **当前分支**：`miko/animation-style-unification`（基线 `main b5d1d43`，分支原 HEAD `6ed94fb`，衔接 [m6-30fps-animation-upgrade.md](./m6-30fps-animation-upgrade.md)）
- **被验产物**：`dist/MikoPet.app`（release 构建、ad-hoc 签名并严格验签，`arm64` UUID `38FE238B-275E-3A94-9105-89051E12AF2D`，包体积 `42 MB`）

## 1. 目标与验收条件
- 使用 `miko/animation-style-unification` 分支内以 OpenBone 重新制作的 18 态动作帧（`Assets/states/*.heic`、`Assets/miko-animations.json`、`Assets/miko-fox-animated.png`）及其配套运动/过渡代码替换原 M6 方案 B2 补帧资产，并保留 `Art/` 中的 5 个 `.obone` 源工程与导出/回放脚本。
- 清理不再使用的早期资产生成脚本（`Scripts/merge_miko_assets.swift`、`Scripts/build_miko_spritesheet.swift`、`Scripts/build_miko_30fps_assets.swift`），同步更新 `README.md` 与变更记录。
- 验收条件：
  - 当前分支在 Swift 6.4 工具链下 `swift test -Xswiftc -warnings-as-errors` 全量通过（0 编译错误、0 Swift 源码警告）；
  - `bash -n Scripts/build_app.sh Scripts/setup_local_signing.sh`、`bash Scripts/build_app.sh --release` 与 `plutil -lint dist/MikoPet.app/Contents/Info.plist` 全部通过；
  - `dist/MikoPet.app` 正常启动并常驻，经双审互评闭合阻断项后通过 PR 合并回 `main`。

## 2. 实际改动
- **分支既有 OpenBone 资产与运行时代码（`b5d1d43..6ed94fb`）**：
  - `Art/Miko-Idle-Work.obone`、`Art/Miko-Jump.obone`、`Art/Miko-Walk-Carry.obone`、`Art/Miko-Standing.obone`、`Art/Miko-Rest.obone`、`Art/Export/*`、`Art/README.md`：保留 5 套 OpenBone 源工程及导出/离线回放脚本（合计约 `27 MB`）。
  - `Assets/states/*.heic`、`Assets/miko-animations.json`、`Assets/miko-fox-animated.png`：全 18 态重导为 OpenBone 版本（`2304×1920`，6×5 @ `384×384`，`Assets/states` 合计约 `41 MB`），清单新增 `typingRecoilFrames`、`workEntryStartFrame`、`loopStartFrame`、`holdsPreviousWorkFrame`、`strollTurnStartFrame`、`dragNeutralFrame`、`dragGripOffsets`、`dragPickupOffsets`、`idleBlinkStartFrame` 语义与抓点数据。
  - `Package.swift`、`Sources/MikoMotion/MikoMotion.c`、`Sources/MikoMotion/include/MikoMotion.h`、`Sources/MikoPetCore/DragGrip.swift`：新增 `MikoMotion` C 运动模块与抓点像素位移反向补偿，驱动散步步长/边缘转身（零脚滑）与拖拽阻尼弹簧摆动。
  - `Sources/MikoPetCore/AnimationManifest.swift`、`Sources/MikoPetCore/SpriteAnimator.swift`、`Sources/MikoPetCore/IdleCompanionEngine.swift`、`Sources/MikoPetCore/PetStateController.swift`、`Sources/MikoPet/PetPanel.swift`、`Sources/MikoPet/MikoPetApp.swift`：实现待机呼吸间隔眨眼、工作态坐下/起身与敲键回弹、状态覆盖断点续播、休息/互动态分段循环与倒放收势，以及头部透明通道像素级悬停命中。
- **本次接入与复核回流修复改动**：
  - `Sources/MikoPet/MikoPetApp.swift`：
    - 抽出 `currentFailurePlaybackID` 并在 `hidePanel()` 同步传入 `baseState` 与 `failureAlertID`，修复隐藏/显示、锁屏/解锁或切离/切回 Orca 时已结束的 `failed` 动画被判作新提醒而重播的问题；
    - 在 `handleStrollTick()` 边缘换向时改按新方向的 `strollTurnStartFrame` / `frames` / `frameDurationsMs` 计算并夹紧转身帧（新方向无转身段时清空 `walk`），并在 `handleDragBegan()` 对 `maps.indices.contains(index)` 做范围保护，消除非对称自定义 v3 清单或边界帧抓点越界风险。
  - `Sources/MikoMotion/MikoMotion.c`：在 `miko_walk_step()` 进行中转身分支（第 45–47 行）同样对 `pivot < turnFrames` 夹紧，消除特定时长组合下 IEEE-754 浮点舍入越界可能。
  - `Sources/MikoPetCore/DragGrip.swift`：对 `dragGripOffsets` 下标访问补充 `indices.contains(frame)` 保护。
  - `Tests/MikoPetTests/SpriteAnimatorTests.swift`、`Tests/MikoPetTests/DesktopMotionTests.swift`：
    - 修复 Swift 6.4.2 `#expect(...)` 宏内联 `mutating` 调用导致的 3 处编译错误与 `supportsAllStatesAndResetFlag` 对 `dragNeutralFrame` 的过期断言；
    - 新增隐藏恢复保留已结束失败末帧（`finishedFailurePreservedAcrossHideRestore`）、`MikoMotion` 浮点边界夹紧（`turnFrameClampsAtFloatingPointBoundary`）与 `DragGrip` 越界保护回归测试。
  - `Scripts/merge_miko_assets.swift`、`Scripts/build_miko_spritesheet.swift`、`Scripts/build_miko_30fps_assets.swift`：删除已废弃的 M1/M5/M6 资产生成脚本。
  - `README.md`：补充 M7 里程碑说明（明确区分 `petted`/`peeking`/`sitting`/`drinking` 倒放收势与 `sleeping` 单击经 `startled` 惊醒），将常用命令第 1 条更新为 OpenBone 导出入口，并标注旧脚本已在 M7 移除。
  - `docs/changes/m7-openbone-animation-unification.md`：本变更记录。

## 3. 验证记录
- **脚本语法、C 静态检查与自动化测试**：
  - `bash -n Scripts/build_app.sh Scripts/setup_local_signing.sh`：通过。
  - `clang -fsyntax-only -Wall -Wextra -ISources/MikoMotion/include Sources/MikoMotion/MikoMotion.c`：通过，0 警告。
  - `swift test -Xswiftc -warnings-as-errors`：**104 / 104** 项通过（12 个测试套件，耗时 `1.579 s`，0 Swift 源码警告；3 条 CLT `ld` 框架搜索路径告警为基线既有）。
- **Release 打包与验签**：
  - `bash Scripts/build_app.sh --release`：输出 `Verified manifest v3 and 18 states.`，成功打包并严格验签 `dist/MikoPet.app`（`arm64` UUID `38FE238B-275E-3A94-9105-89051E12AF2D`，`Contents/Resources` 仅包含 `miko-animations.json` 与 18 张 `states/*.heic`，共 `41 MB`）。
  - `plutil -lint dist/MikoPet.app/Contents/Info.plist`：`OK`。
  - 实机试跑确认：构建后已通过 `open dist/MikoPet.app` 启动并常驻，用户实机验收后指示开展互审并提 PR。
- **双审独立复核与 1 轮互评（按用户要求执行 Neon + Astra 并行只读双审，替代单路 Opus 复核）**：
  - **首轮独立初审与互评**：另开两路全新只读会话（Neon：`gemini-4-neon-xhigh`；Astra：`gpt-6.2-astra / xhigh`）开展独立审查并交换初稿完成 1 轮互评。
    - **双方一致确认阻断（已回 Build 修复）**：`MikoPetApp.swift` `hidePanel()` 遗漏 `baseState` 与 `failureAlertID`，导致隐藏/显示、锁屏/解锁或切离/切回 Orca 时已结束的 `failed` 动画重播并清空 `failureAlertID`。
    - **协调者顺手闭合的高优先级防线与文档项（已回 Build 修复）**：非对称自定义 v3 清单边缘转身帧按旧方向计算导致 `maps[index]` 越界、`MikoMotion.c:45-46` 浮点上界未夹紧、`DragGrip.swift:8` 缺少数组范围保护，以及 `README.md:13` 睡眠倒放措辞与本记录第 21 行误列未改动的 `Localization.swift`。
    - **经互评核实留作非阻断观察（不纳入本轮修改）**：
      1. 散步中左键按住未达 4 pt 拖动阈值时 30 Hz `strollTimer` 早退（相对 `main` 基线原有的双 30 Hz 定时器持续移动重绘严格降耗，且仅限于起拖前 ≤ 3.2 s 瞬态，非回归）；
      2. `Art/Export/replay.py:55` 字体候选路径在本机缺失（属非目标离线美术回放脚本）；
      3. `AnimationManifest.swift:296-303` `loopStartFrame` 未与 `strollTurnStartFrame`/`idleBlinkStartFrame` 校验互斥（随仓清单未组合使用）。
  - **定向复验终审结论**：向 Neon 与 Astra 两路独立只读复核会话续派修复项定向复验，双方均返回 **PASS（0 阻断，原反例与直接影响全部闭合）**，独立复核正式闭合。

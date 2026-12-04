# 原生 macOS 侧栏设置窗口与精简菜单变更记录

- **日期**：2026-12-03
- **工作树**：`/Users/poco/orca/workspaces/orca-pets/settings-window`
- **当前分支**：`poco0222/settings-window`（基线 `main 9cd1b36`，衔接 [m7-openbone-animation-unification.md](./m7-openbone-animation-unification.md)）
- **被验产物**：`dist/MikoPet.app`（release 构建、ad-hoc 签名并严格验签，`minos 14.0 / sdk 27.2`，`dist/MikoPet.app/Contents/MacOS/MikoPet` SHA-256 `b9ab6a18c5108a6cfa10fc2c9a304f72252a792d27ea92a04d64c4a4bb59c3a3`）

## 1. 目标与验收条件
- 用独立原生 macOS 侧栏设置窗口（方案 B）替代原有嵌套 4 组子菜单的长 `NSMenu` 配置体验，并将状态栏菜单与宠物右键菜单瘦身为高频操作入口。
- 验收条件：
  - **纯原生组件与材质**：普通 `.normal` 层级无最小化/缩放按钮的 `NSWindow`（固定内容区约 `660 × 500 pt`，小屏按可见区收敛），`NSSplitViewController` 原生侧栏毛玻璃（固定宽 `196 pt`、禁折叠）+ 4 项原生侧栏与 4 页 SwiftUI `Form(.grouped)`，全部控件跟随 macOS 系统强调色。
  - **精简菜单**：状态栏左键与宠物右键共用精简菜单（只读状态头、预览中置顶「结束预览」、「设置… (`⌘,`)」、显隐、暂停/恢复同步、重置位置、退出 `⌘Q`）；保留资产失败诊断分支；打开菜单零权限 preflight。
  - **吸附模式窗旁临时展示与隐私/低唤醒红线**：吸附模式下正常不可见且设置窗处于当前 Space 可见 Key Window（未手动隐藏/锁屏/休眠）时，在设置窗旁临时展示真实 `PetPanel`；绝不写持久化坐标，绝不激活 CLI 轮询 / L1 / L2 / 250 ms 几何轮询 / `IdleCompanionEngine` 与散步；临时展示期超过 4 pt 拖动取消按压防误触单击，拖设置窗仅轻量重算坐标。
  - **生命周期、快捷键与旧包兼容**：真正关窗时摘掉临时上下文、自动结束预览、重算放置并释放控制器/双栏/模型；`⌘W`/`⌘,`/`⌘Q` 交 AppKit 本地菜单分派，`Esc` 经响应链末端 `interpretKeyEvents` 结束预览且不自读字符/keycode；预览列表严格过滤 `manifest.states[state.rawValue] != nil`（兼容 v1 9 态与 v3 18 态）；隐藏态横幅提示、提供「显示 Miko」并禁用动作网格。
  - **必检通过**：`swift test -Xswiftc -warnings-as-errors`、`bash Scripts/build_app.sh --release`、`plutil -lint dist/MikoPet.app/Contents/Info.plist` 与 `--verify-assets Assets` 全量通过。

## 2. 实际改动
- **核心纯逻辑与双语文案（`MikoPetCore`）**：
  - `Sources/MikoPetCore/SettingsPresentation.swift`（新增）：实现 `PetPlacementSource`、`SettingsWindowAnchor`、`SettingsPresentation.resolve(...)`（正常 / 窗旁临时 / 隐藏优先级与窗旁/窄屏角落夹紧）、`IdleCompanionEngine.notePanelActivity(now:placement:)`（临时展示隔离闲置活动计时）与 `PreviewGroup`（按 `manifest.states[state.rawValue] != nil` 稳定分组过滤）。
  - `Sources/MikoPetCore/EnhancementControllers.swift`：为 `KeyboardSyncController.update` 与 `AccessibilityTrackingController.update` 增加 `refreshPermission: Bool = false`，支持聚焦单次去重刷新且关闭态零驱动调用。
  - `Sources/MikoPetCore/Localization.swift`：补充 `SettingsText` 枚举与 `AppStrings` 中英双语下标文案（含设置窗口四页、精简菜单、临时展示提示及条件句重置说明）。
- **构建脚本与 SDK 链接修复**：
  - `Scripts/build_app.sh`：通过 `xcrun --sdk macosx --show-sdk-version` 读取当前编译机真实 SDK 版本并在 `swift build` 传入 `-Xlinker -platform_version -Xlinker macos -Xlinker 14.0 -Xlinker "${SDK_VERSION}"`，修复 SwiftPM `-reproducible` 默认将 `LC_BUILD_VERSION.sdk` 压低至 `14.0` 导致 macOS 26/27 退回旧版兼容渲染的问题（保持 `minos 14.0` 向后兼容，本机链接为 `sdk 27.2`）。
- **原生设置窗口、精简菜单与宿主接入（`MikoPet`）**：
  - `Sources/MikoPet/SettingsWindowController.swift`（新增）：管理单实例原生 `NSWindow`（`[.titled, .closable, .fullSizeContentView]`）、标准统一工具栏（`toolbarStyle = .unified`、`titleVisibility = .visible`、`NSTrackingSeparatorToolbarItem`）、`NSSplitViewController` 原生玻璃侧栏与详情双栏（`detailItem.titlebarSeparatorStyle = .none`，保留系统原生 `NSScrollPocket` 滚动边缘与 `#available(macOS 26.0, *)` 下的 `automaticallyAdjustsSafeAreaInsets = true`）、分页与语言同步更新当前页标题、启动待机帧 72×72 缩略图拷贝、小屏尺寸夹紧、应用内 `⌘W`/`⌘,`/`⌘Q` 与 `keyDown(with:)` -> `interpretKeyEvents([event])` -> `cancelOperation(_:)` 真实 `Esc` 分派、窗体移动轻量回调与关窗释放。
  - `Sources/MikoPet/SettingsView.swift`（新增）：实现单向快照 `SettingsSnapshot` / `SettingsViewModel`（`@MainActor ObservableObject`，仅值变发布）、原生侧栏 `List` 顶部不可选头像状态行（底部加 `6 pt` 呼吸间距，总间距 `10 pt`）+ 4 项 SF Symbols 圆角图标导航（常规外观 `.gray` / Orca 联动 `.teal` / 隐私与增强 `.indigo` / 动作预览 `.orange`），以及「常规外观 / Orca 联动 / 隐私与增强 / 动作预览」四页直接铺满右侧的原生 Grouped `Form`（启用系统滚动边缘柔化效果）。
  - `Sources/MikoPet/MikoPetApp.swift`：替换为精简菜单与本地应用命令菜单；接入单实例设置窗口生命周期、单向快照更新点、窗旁临时展示门控与拖动轻量跟随；单击/双击/摸头/重置位置改为 `notePanelActivity`，`handleKeyboardTap()` 与 `syncIdleCompanion()` 统一按 `placementSource.allowsRuntimeActivity` 门控。
  - `Sources/MikoPet/PetPanel.swift`：新增 `allowsDragging` 开关，临时展示期间拖拽越过 4 pt 阈值时直接 `cancelActiveDrag()` 防止松手误触单击。
- **测试与独立窗口探针**：
  - `Tests/MikoPetTests/SettingsPresentationTests.swift`（新增）：覆盖正常/窗旁临时/隐藏优先级、手动隐藏/锁屏/休眠/无屏硬覆盖、窗旁左右择优与窄屏角落夹紧、临时展示 25 s / 181 s 互动后切回桌面常驻不提前触发微动作/入睡、v1 9 态与 v3 18 态预览分组与双语文案检查。
  - `Tests/MikoPetTests/EnhancementControllersTests.swift`：补充聚焦显式刷新权限与关闭态零驱动调用单测。
  - `Tests/Probes/SettingsWindowProbe.swift`（新增独立探针，位于 `Tests/MikoPetTests` 之外不干扰 `swift test`）：复跑 4 种真实 `firstResponder` × 预览/非预览共 8 个真实 `Esc` `NSEvent` 场景验证。
- **文档**：
  - `README.md`、`docs/changes/settings-window.md`：同步更新设置窗口与精简菜单说明及验收记录。

## 3. 验证记录
- **自动化必检（含 macOS 26/27 Liquid Glass 升级后的最终版本）**：
  - `bash -n Scripts/build_app.sh Scripts/setup_local_signing.sh`：通过。
  - `swift test -Xswiftc -warnings-as-errors`：**13 个套件、111 项测试全部通过**（0 编译错误、0 Swift 源码警告；CLT `ld` 搜索路径提示为基线既有）。
  - `bash Scripts/build_app.sh --release`：打包 `dist/MikoPet.app` 并完成严格验签（`valid on disk`、`satisfies its Designated Requirement`），二进制 SHA-256 `b9ab6a18c5108a6cfa10fc2c9a304f72252a792d27ea92a04d64c4a4bb59c3a3`。
  - `otool -l dist/MikoPet.app/Contents/MacOS/MikoPet | grep -A 6 LC_BUILD_VERSION`：`minos 14.0`、`sdk 27.2`、`ntools 1`（确认解锁 macOS 26/27 Liquid Glass 渲染，同时保留 macOS 14.0 部署目标）。
  - `plutil -lint dist/MikoPet.app/Contents/Info.plist`：`OK`。
  - `dist/MikoPet.app/Contents/MacOS/MikoPet --verify-assets Assets`：`Verified manifest v3 and 18 states.`。
  - 隐私符号审计（`nm -u dist/MikoPet.app/Contents/MacOS/MikoPet`）：零命中 `CGEventGet*` / `CGEventKeyboard*` / `ScreenCapture` / `SCStream` / `SCShareable` / `CGWindowListCreateImage` / `AXUIElementSetAttribute*` / `kAXTitle` / `kAXValue` / `kAXChildren` / `RegisterEventHotKey`。
- **窗口级探针验证（macOS 27.3 / 链接 SDK 27.2）**：
  - 原生玻璃架构与几何验证：窗口 `660 × 500 pt`，四角圆角 `16 pt`，统一工具栏高 `66 pt`（仅含 `NSTrackingSeparatorToolbarItem`）；侧栏由系统渲染 `NSGlassEffectView`（宽度 `196 pt`、上安全区 `66 pt`），详情区自动接收 `left = 196 pt` / `top = 66 pt` 安全区并启用顶部 `NSScrollPocket` 滚动边缘效果；红绿灯位于 `y = 467 pt`，头像位于 `y = 394 pt`（垂直间距 `37 pt`，零遮挡）；4 页 × 中英共 8 项窗口标题与侧栏选中态稳定同步；关窗后控制器、双栏与模型弱引用均释放；应用内 `⌘W`/`⌘,`/`⌘Q` 分派通过。
  - 真实 `Esc` 探针（`Tests/Probes/SettingsWindowProbe.swift`）：在 `SettingsWindow`、`SwiftUIOutlineListView`、`NSHostingView<SettingsDetail>`、`NSScroller` 四种第一响应者下，预览态发送真实 `Esc` `NSEvent` 均触发 `endPreview=1`、非预览态为 `0` 且均不关窗；普通字符正常输入原生文本框。
- **独立复核与回流（替代关系说明）**：
  - 首轮完整实现经两路全新独立只读会话（**Neon** `gemini-4-neon-xhigh` 与 **Astra** `gpt-6.2-astra / xhigh`，因 Opus 5.5 配额耗尽按规范替代）完成并行双审、1 轮互评与 B1/B2 阻断修复后定向复验全部通过。
  - 随后的 macOS 26/27 SDK 链接与统一工具栏/侧栏外壳升级（5 个文件增量调整）已通过全部 6 项构建/单测/验签命令及 `sdk 27.2` 布局/Esc/释放探针自验，待用户真机目视确认外观后再视需要补充终审或提交。
- **待真机人工点检项（本轮未运行 GUI 实机交互）**：
  - 深浅色模式与不同系统强调色下的原生侧栏毛玻璃质感及左侧头像/右侧标题顶部视觉对齐；
  - 从 `.nonactivatingPanel` 宠物右键菜单或状态栏点击「设置…」时，`NSApp.activate()` 协作激活在 Orca 位于前台时是否稳定将设置窗口置前并取得键盘焦点；
  - 真实展开的 `Picker` 弹出菜单与中文输入法组合候选窗下按 `Esc` 的消费优先级；
  - Orca 原生全屏/多屏与双显示器跨屏拖窗时的窗旁临时跟随、失焦收回与关窗焦点；
  - 固定安装路径及持久化本地签名下的真实 TCC（输入监控 / 辅助功能）授权与系统设置深链往返（当前构建为 ad-hoc 签名）。

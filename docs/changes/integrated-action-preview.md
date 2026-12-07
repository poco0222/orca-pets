# 设置窗口内嵌动作预览、拓宽分栏布局、macOS 官方外观与默认 256 pt 变更记录

- **日期**：2026-12-07
- **当前分支**：`poco0222/integrated-action-preview`（基线 `main baffc8a`，衔接 [video-only-and-action-preview.md](./video-only-and-action-preview.md)）
- **被验产物**：`dist/MikoPet.app`（Release 构建并严格验签）

## 1. 目标与已确认边界

将动作预览从独立小窗彻底集成进原生设置窗口的「动作预览」页，统一控件语言与外观基准，同时将默认桌宠尺寸升级为适配 4K/高分屏的 `256 pt`：

1. **移除独立预览窗口与自定义背景切换**：删除 `ActionPreviewWindowController`、`PreviewBackdrop`（浅色/深色/透明）与 `PreviewWindowPlacement`，彻底消除双窗生命周期与透明底方案。
2. **拓宽设置窗口并采用左右分栏预览布局**：设置窗口拓宽至 `860 × 540 pt`（小屏按可见区自动夹紧，启用 `.miniaturizable`）；「动作预览」页采用左侧可滚动动作分组网格 + 右侧固定原生预览舞台（超窄屏自动降级为上下布局），进入该页自动播放，切离页面或关窗立即 `unload()` 释放全部播放器槽（`slotCount == 0`），窗口隐藏/最小化、应用隐藏、锁屏及系统休眠时暂停播放且完全不干扰桌面真实主宠、Orca 同步、L1/L2 增强与陪伴手账。
3. **统一动作速度分段控件**：将「常规外观」与「动作预览」两处的动作速度统一为与「尺寸」一致的 `.pickerStyle(.segmented)` 分段选择器（`原速 / 灵动 / 轻快`，`Original / Lively / Brisk`），实时同步偏好、主宠与预览播放倍率。
4. **提供 macOS 官方外观基准**：在「常规外观 → 界面」新增持久化外观选项 `AppAppearance`（`跟随系统` `nil` / `浅色` `.aqua` / `深色` `.darkAqua`），统一作用于设置窗口与内嵌预览舞台，不污染系统状态栏菜单或桌宠窗口。
5. **默认尺寸升级为 `256 pt`**：`PetPreferences.sizePreset` 缺省值由 `.medium`（`128 pt`）调整为 `.extraLarge`（`256 pt`）。

## 2. 实际改动

- **核心纯值类型与双语文案（`MikoPetCore`）**：
  - `Sources/MikoPetCore/SettingsPresentation.swift`：新增 `AppAppearance`（`.system` / `.light` / `.dark`），移除已废弃的 `PreviewWindowPlacement`。
  - `Sources/MikoPetCore/Localization.swift`：新增 `AppStrings.appearanceOptionTitle(_:)` 与 `SettingsText.interface` / `.appearanceMode`；移除独立预览窗及底色切换废文案（`.closed` / `.openPreview` / `.endPreview` / `.light` / `.dark` / `.transparent` / `.backdrop` / `.previewing`）；将速度分段文案精简为 `原速 / 灵动 / 轻快`（`Original / Lively / Brisk`）并更新 `.previewHelp`。
- **内嵌动作预览、设置窗口与偏好（`MikoPet`）**：
  - 删除 `Sources/MikoPet/ActionPreviewWindowController.swift`，新增 `Sources/MikoPet/ActionPreviewController.swift`（`AppAppearance.nsAppearance` 映射 + `@MainActor ObservableObject` 内嵌预览状态与播放器生命周期控制，支持按页激活/切离释放、代次防过期回调、重播、接力演示收尾、倍速热切换与换包无缝衔接）。
  - 更新 `Sources/MikoPet/SettingsWindowController.swift`：窗口拓宽至 `860 × 540 pt` 并启用 `.miniaturizable`；应用 `window.appearance = appearance.nsAppearance`；监听窗口显隐/最小化/遮挡与应用显隐以同步预览播放器；切换侧栏离开 `.animations` 或关窗时立即 `unload()`。
  - 更新 `Sources/MikoPet/SettingsView.swift`：`SettingsViewModel` 同步维护 `selectedPage`；「常规外观」将「界面」（外观分段选择器 + 语言）提至首屏可见区，动作速度改为与尺寸一致的分段选择器；「动作预览」页通过 `VideoPreviewStageView`（`NSViewRepresentable`）实现左侧分组动作网格 + 右侧固定舞台卡片（含标题、阶段/文件名、动作速度分段选择器、重播与演示收尾按钮）。
  - 更新 `Sources/MikoPet/PetPreferences.swift` 与 `Sources/MikoPet/MikoPetApp.swift`：新增 `appAppearance` 持久化（默认 `.system`），`sizePreset` 默认值改为 `.extraLarge`（`256 pt`），移除 `lastPreviewFrame` 与 `.endPreview` 命令，补齐无包回退时的 `replacePreviewPack(nil)` 清理。
- **测试、原生探针与权威文档**：
  - 更新 `Tests/MikoPetTests/{ActionPreviewIntegrationTests,SettingsPresentationTests,CompanionJournalTests,M9LandingPlacementTests,VideoRevisionTests}.swift` 及 `Tests/Probes/SettingsWindowProbe.swift`。
  - 同步更新 `AGENTS.md`、`README.md` 与本变更记录。

## 3. 验证与独立复核记录

- **独立只读复核替代关系**：
  - 本次执行期间处于美东 `00:00–08:00` 禁派窗（`04:49 EST`），按 `orca-development` 规范由**本地全新只读 Astra**（`gpt-6.2-astra / xhigh`）承接独立只读复核与定向复验。
- **独立复核闭环**：
  - **Round 1（`BLOCK`）**：确认主宠隔离、宽/窄/宽切布局保持同一已挂载视频、macOS 官方 `.aqua` / `.darkAqua` / `nil` 外观继承、应用隐藏/取消隐藏暂停与恢复、坏包与关窗 `slots=0` 与控制器/预览/视频弱引用清零、统一分段速度控件与 256 pt 默认值均通过；检出 2 项阻断与 1 项探针观察：
    1. 设置窗被其他不透明窗口完全遮挡时，`syncPreviewVisibility()` 未纳入 `window.occlusionState.contains(.visible)`，导致遮挡期间播放器继续推进媒体时间；
    2. `720–740 pt` 窄窗下（可用内容宽 `524–544 pt`）仍命中 `>= 520 pt` 左右分栏阈值，且英文速度行固有宽度超过窄列导致分段控件与视频右边界裁切；
    3. `SettingsWindowProbe` 原使用 `detail.bounds.width`（含侧栏宽度）而非扣除安全区后的可用内容宽度。
  - **修复与定向复验**：
    1. 在 `SettingsWindowController.syncPreviewVisibility()` 接入 `window.occlusionState.contains(.visible)`（默认生产实现；提供 `@MainActor (NSWindow) -> Bool` 注入点供无窗口事件循环的 `swift test` 确定性测试遮挡暂停/恢复与停末帧保持）；
    2. 在 `SettingsView.swift` 将左右分栏阈值提高至可用内容宽 `>= 620 pt`（左侧比例 `0.46`、最小 `260 pt`），速度控制行改为 `ViewThatFits(in: .horizontal)`（宽列单行横排、窄列自动上下堆叠），实测 `860 / 816 / 740 / 720 / 690 / 580 / 450 pt` 全宽度无裁切；
    3. 更新 `Tests/Probes/SettingsWindowProbe.swift` 改用扣除 `safeAreaInsets` 后的可用内容宽度，并纳入真实不透明遮挡窗覆盖/移开检验与多宽度边界断言。
  - **Round 2（`APPROVE`）**：Astra 以 `-warnings-as-errors` 编译并实跑补充原生 AppKit 探针，验证初始即被遮挡的「动作预览」页保持 `0` 槽位直至露出、播放中完全遮挡即停在 `rate=0` 且媒体时间冻结、移开即恢复，以及 `860 / 816 / 740 / 720 / 690 / 580 / 450 pt` 全部 7 档宽度下英文速度分段控件与视频区均位于可用详情区内无裁切，两项阻断全部闭合，无剩余阻断。
- **最终交付必检（目标工作树实跑）**：
  - `swift test -Xswiftc -warnings-as-errors`：**177 / 177 项测试（25 个套件）全部通过**，零 Swift 源码警告。
  - 原生窗口探针（`swiftc -warnings-as-errors ... Tests/Probes/SettingsWindowProbe.swift`）：零警告编译通过并实跑验证 `860×540` 拓宽窗口、4 页双语标题、进入「动作预览」自动播放、真实不透明窗遮挡 `rate=0` 且媒体时间冻结、移开恢复、`860 / 816 / 740 / 720 / 690 / 580 / 450 pt` 英文分段速度控件与视频区零裁切、`.light`/`.dark`/`.system` 官方 `NSAppearance` 切换、切离「动作预览」立即 `slots=0`、4 种第一响应者 `Esc` 保留与 `⌘W` 关窗 `slots=0`。
  - `bash Scripts/build_app.sh --release`、`plutil -lint dist/MikoPet.app/Contents/Info.plist`（`OK`）、`codesign --verify --deep --strict dist/MikoPet.app`（`MikoPet Local Dev`）、`dist/MikoPet.app/Contents/MacOS/MikoPet --verify-video-pack dist/MikoPet.app/Contents/Resources/VideoPack`（24/24 条 512×512 透明 HEVC，`errors = {}`）：全部 exit 0。
  - 隐私符号审计（`nm -u dist/MikoPet.app/Contents/MacOS/MikoPet`）：禁止列表命中 `0`。
- **留存未实测边界**：
  - GitHub Actions CI（`Build & Test`）将在提交推送并建 PR 后由远端流水线验证；
  - 本机实景桌面下的真实深浅色毛玻璃视觉观感与 256 pt 默认尺寸桌面观感待用户打开体验确认。

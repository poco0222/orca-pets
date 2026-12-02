# 中英双语语言设置变更记录

- **日期**：2026-12-02
- **仓库**：`/Users/poco/Projects/orca-pets`
- **基线**：`HEAD f9c33a3`（在 M4 工作区基础上增量调整，衔接 [m4-keyboard-and-accessibility.md](./m4-keyboard-and-accessibility.md)）
- **被验产物**：`dist/MikoPet.app`（release 构建、ad-hoc 签名并严格验签，`arm64` UUID `A5A0D3A9-9309-3BF2-B6CA-9DD874683EB1`）

## 1. 目标与验收条件
- 在状态栏菜单与右键菜单同步增加 `语言 / Language` 子菜单，支持 `跟随系统 / System Default`（默认）、`简体中文`、`English` 三项并持久化至 `UserDefaults`（`mikoPet.language`）。
- 切换语言后无需重启，下次打开任一菜单即即时生效；`简体中文` 与 `English` 选项自身始终保持可读原名，避免误切后无法找回。
- 完整覆盖菜单状态头、显示/隐藏、工作区作用域、展示模式、尺寸档位、状态预览、可选增强状态及授权/路径提示等全部可见文案。

## 2. 实际改动
- `Sources/MikoPetCore/Localization.swift`（新增）：`AppLanguage`、`ResolvedLanguage`（按 `Locale.preferredLanguages` 顺序匹配 `zh` / `en` 回退规则）与全量中英双语文案表 `AppStrings`。
- `Sources/MikoPet/PetPreferences.swift`（修改）：新增 `language` 偏好持久化（键 `mikoPet.language`，默认 `.system`）。
- `Sources/MikoPet/MikoPetApp.swift`（修改）：`populateMenu` / `buildOptionalFeaturesMenu` / `addQuitItem` 统一接入 `AppStrings`，新增 `语言 / Language` 子菜单与 `selectLanguage(_:)` 动作。
- `Tests/MikoPetTests/LocalizationTests.swift`（新增）：新增 2 项测试覆盖系统语言解析与全量双语枚举文案完整性。
- `README.md`（修改）：补充中英双语设置说明。

## 3. 验证记录
- `swift test`：**68 / 68** 项通过（9 个测试套件，1.564s）。
- `swift build -Xswiftc -warnings-as-errors`：通过，0 Swift 源码警告。
- `bash Scripts/build_app.sh`：构建并严格验签 `dist/MikoPet.app`（`arm64` UUID `A5A0D3A9-9309-3BF2-B6CA-9DD874683EB1`）。
- 隔离冷启动冒烟（`-mikoPet.language zh-Hans` 与 `-mikoPet.language en`）：均正常启动与退出（`stdout=0`、`stderr=0`）。
- 待人工实机点检：在桌面实际点击状态栏与右键菜单切换 `跟随系统 / 简体中文 / English`，确认全部中英文文案排版观感。

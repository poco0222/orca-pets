# 应用图标与本机安装/原地更新工作流变更记录

- **日期**：2026-12-04
- **仓库**：`/Users/poco/Projects/orca-pets`
- **当前分支**：`miko/app-icon-local-install`（基线 `main cee25e8`）
- **被验产物**：`dist/MikoPet.app`（release 构建并严格验签，`AppIcon.icns` SHA-256 `e379390048c58f17aaa07b9114bdb4da1fa1b46ce417a3f88e519445f4a8359c`；`Scripts/install_app.sh` SHA-256 `8637ba8aea729c2161a6539c7a68a60102664b71d6d24cbe00a7118910fef60d`）

## 1. 目标与验收条件
- 为 MikoPet 补齐原生 macOS 应用图标（用户选定方案 A：Miko 正脸头像 `1024×1024` macOS 圆角方标），让应用在 `/Applications`、Spotlight、Dock 与系统设置隐私列表中具备清晰品牌辨识度。
- 新增本机一键打包、安装到标准位置 `/Applications/MikoPet.app` 与原地更新的脚本工作流，配合 [Scripts/setup_local_signing.sh](../../Scripts/setup_local_signing.sh) 的持久化本地签名证书（`"MikoPet Local Dev"`），避免每次重打包因 ad-hoc `cdhash` 变化导致辅助功能（L2）与输入监控（L1）授权重置。
- 验收条件：
  1. `Assets/AppIcon.png` 为 `1024×1024` RGBA8 透明底原图；`Scripts/build_app.sh` 在源图存在时生成全部 10 档 `.iconset` → `Contents/Resources/AppIcon.icns` 并写入 `CFBundleIconFile=AppIcon`，缺失源图时省略两项，保持 `--debug`/`--release`/`SIGN_IDENTITY`（含 CI ad-hoc）与旧 v1/v2/v3/v4 资产包兼容。
  2. `Sources/MikoPet/MikoPetApp.swift` 仅在 GUI 启动路径优雅处理 `SIGTERM`（主队列调用 `NSApplication.shared.terminate(nil)`），不干扰 `--verify-assets`/`--package-assets` CLI、不引入后台轮询或权限调用。
  3. `Scripts/install_app.sh` 默认目标 `/Applications/MikoPet.app`（支持 `INSTALL_DIR` / `--dest`），具备：默认拒绝 ad-hoc 与跨稳定身份覆盖、防覆盖无关 `.app`/符号链接/自身 `dist`、同卷暂存并二次验签、按真实可执行路径精准停止旧实例（含首次从 `dist` 迁移，且 `--no-launch` 不误杀 `dist`）、已有目标采用内核单次 `renameatx_np(..., RENAME_SWAP)` 零空窗原子替换、刷新 LaunchServices 并按绝对路径重启校验 PID。
  4. `.github/workflows/ci.yml` 逐一检查三个 Shell 脚本语法，全量必检命令通过并经独立复核闭环。

## 2. 实际改动
- **应用图标与打包链路**：
  - `Assets/AppIcon.png`（新增）：用户选定的方案 A `1024×1024` RGBA8 透明底 Miko 正脸头像 macOS 圆角方标（SHA-256 `d1e9e3c3bedfc81825e02bc47275c0d8925781f993dbc4f4e7ae5b386941c923`）。
  - `Scripts/build_app.sh`：存在 `Assets/AppIcon.png` 时，在暂存目录通过 macOS 原生 `sips` + `iconutil -c icns` 生成全部 10 档（`16×16` 至 `512×512@2x`）`Contents/Resources/AppIcon.icns` 并用 `plutil -insert CFBundleIconFile -string AppIcon` 写入 `Info.plist`，先于 `codesign` 封印；缺少源图时跳过两项。
- **GUI 优雅退出**：
  - `Sources/MikoPet/MikoPetApp.swift`：在 `MikoPetApp.main()` GUI 启动路径中忽略默认 `SIGTERM` 并以主队列 `DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)` 触发 `NSApplication.shared.terminate(nil)`（随 `delegate` 纳入 `withExtendedLifetime`），使更新脚本无需调用 `osascript`（零 AppleEvents/Automation 权限风险）即可触发 `applicationWillTerminate` 清理落盘。
- **本机安装与原地更新脚本**：
  - `Scripts/install_app.sh`（新增，`0755`）：
    - 构建前 fail-fast 校验签名身份，默认自动识别 `"MikoPet Local Dev"`，无稳定证书或显式 `-` 时默认拒绝（需显式 `--allow-adhoc`）；
    - 调用 `Scripts/build_app.sh` 构建并复跑 `plutil -lint`、`--verify-assets`、`codesign --verify --deep --strict`，对比已安装目标的 Designated Requirement（ad-hoc → 稳定证书自动放行并输出一次性重授/`tccutil reset` 引导，稳定身份变更默认拦截除非 `--allow-identity-change`）；
    - 使用 `shlock` 保护构建目录与目标父目录，同卷暂存并二次验签；通过内联轻量 C 辅助程序（`proc_pidpath` + `KERN_PROCARGS2` 回退）按内核真实路径识别并定向停止运行中的旧目标（启动模式下兼顾停止旧 `dist` 进程，`--no-launch` 跳过 `dist`，其他未知路径仅提示），`ps -ax -o pid=,ucomm=` 不读取无关进程参数；
    - 已有目标使用 `renameatx_np(AT_FDCWD, ..., RENAME_SWAP)` 单次内核原子交换（零目标路径消失空窗，内核拒绝时原目标丝毫未动），首次安装使用同卷单次 `mv`；刷新 `lsregister -f` 后按绝对路径 `open` 并复核运行 PID 路径。
- **CI 与文档**：
  - `.github/workflows/ci.yml`：改为循环逐个对 `Scripts/build_app.sh`、`Scripts/setup_local_signing.sh`、`Scripts/install_app.sh` 运行 `bash -n`（避免单条 `bash -n a b` 仅解析首个参数脚本）。
  - `README.md`、`docs/changes/app-icon-and-local-install.md`：更新图标与本机一键安装/更新说明及验收记录。

## 3. 验证与独立复核记录
- **自动化必检与隔离验收**：
  - `bash -n` 逐个检查 `Scripts/build_app.sh`、`Scripts/setup_local_signing.sh`、`Scripts/install_app.sh`：均退出 0。
  - `clang -fsyntax-only -Wall -Wextra -ISources/MikoMotion/include Sources/MikoMotion/MikoMotion.c`：零诊断退出 0。
  - `swift test -Xswiftc -warnings-as-errors`：**199 / 199 项测试（24 个套件）全部通过**，零 Swift 源码警告。
  - `bash Scripts/build_app.sh --release`、`plutil -lint dist/MikoPet.app/Contents/Info.plist`（`OK`）、`dist/MikoPet.app/Contents/MacOS/MikoPet --verify-assets Assets`（`Verified manifest v4, 31 states, 4 badges.`）与 `codesign --verify --deep --strict`（`valid on disk`、`satisfies its Designated Requirement`）全部通过；反解 `AppIcon.icns` 确认完整 10 档且 SHA-256 已封印于 `CodeResources`；无源图回退构建测试通过。
  - `/tmp` 隔离实测：默认无证书拒绝 ad-hoc、拒绝非法路径/无关 bundle/符号链接/自身 `dist`、含空格目录首装与二次原地更新（Release → Debug `RENAME_SWAP`，53,408 次并发 `stat` 采样 `missing=0`）、`uchg` 触发内核拒绝交换后原目标 inode/内容哈希/签名完好未动、旧 `dist` 进程被 `build_app.sh` 替换后仍能经 `KERN_PROCARGS2` 准确识别、子进程 `Foundation.Process` `SIGTERM` 保持 `SIG_DFL`、`open` 精准拉起绝对路径新实例。
- **独立复核与回流（Opus 5.5 触发第三方配额上限，按 `orca-development` 规范由全新只读 Neon + Astra 双审互评替代）**：
  - 首轮双审及 1 轮互评：Neon 判 `PASS`，Astra 经互评将旧损坏包覆盖降为观察项，仅保留 1 项阻断（两步 `mv` 存在路径消失空窗）。
  - 定点回流修复：仅修改 `Scripts/install_app.sh` 将已有目标替换升级为 `renameatx_np(..., RENAME_SWAP)` 并精简 `ps` 字段；回交 Astra 定向复验，**双审终审均为 PASS（0 阻断）**。
- **留存非阻断观察项**：
  - 既有已安装目标若主程序缺失且 `codesign -dvv` 返回非零，脚本按修复覆盖放行；极端损坏导致 `codesign -dvv` 成功而 `codesign -dr -` 失败时会中止安装。
  - 脱离 `open` 以相对路径直接执行旧 `dist` 二进制时，`KERN_PROCARGS2` 记录相对路径不会被绝对路径过滤命中。
- **待用户授权后完成的实机收尾验收**：
  - 运行 `bash Scripts/setup_local_signing.sh --create` 创建 `"MikoPet Local Dev"` 本地签名证书，随后执行 `bash Scripts/install_app.sh` 实机安装到 `/Applications/MikoPet.app`（确认旧 `dist` 进程优雅退出并落盘、Finder/Spotlight/系统设置显示方案 A 图标）；
  - 为新签名身份重新授权一次 L1/L2 后，连续两次不同构建运行 `bash Scripts/install_app.sh` 原地更新，实测 macOS 27.3 下两项 TCC 权限保留且连续签名不反复弹窗。

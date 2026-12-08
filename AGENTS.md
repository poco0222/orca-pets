# orca-pets (MikoPet) 项目协作与工程规则

本文件为仓库根目录权威项目规则。所有参与本仓设计、实现与复核的代理均须遵守；角色分工、模型参数与独立复核（Verify）统一遵循全局规则及 `orca-development`，通过 Orca 派单至新工作树或子会话时须附带本文件路径。

## 1. 权威参考文档

- 项目现状与隐私基线：[README.md](README.md)
- 透明视频提示词与出片约定：[docs/miko-video-prompts.md](docs/miko-video-prompts.md)
- 2.0 演进总蓝图与交互参考：[docs/miko-v2-design-blueprint.md](docs/miko-v2-design-blueprint.md)
- 历史里程碑变更与验收记录：`docs/changes/`

## 2. 不可突破的工程红线

1. **纯 L0 零权限底线与可选 Token 速度监控**：
   - 全版本彻底不请求、不调用任何辅助功能（AX）、输入监控（`CGEventTap` / `IsSecureEventInputEnabled`）或录屏权限（已彻底移除旧 L1/L2 模块与相关系统隐私 API 调用）。
   - 唯一可选采集能力 **Token 速度监控（`MikoSpeedCore`）** 默认关闭且关闭态零调用；仅在用户显式启用后，通过嵌套 `Decodable` 白名单（Codex / Claude Code JSONL，偏移增量重读且不跨轮缓存原始半行）、只读 SQLite VFS（Antigravity `mikopet-speed-ro`，绝不创建 WAL/SHM）及显式启用的只读 SSH（`StrictHostKeyChecking=yes`，绝不改写 `~/.ssh/known_hosts`，结构化错误枚举不回显原始 stderr）提取速度与轻量元数据，文件路径止步于采集层绝不进入模型或快照，不自动创建或修改 `~/.config/tokspeed.json`，且不驱动桌宠动作。
   - 严禁解码、记录、缓存或持久化任何敏感内容（`prompt`、`toolInput`、`lastAssistantMessage`、`conversationName`、`preview`、`comment`、窗口标题、控件子树、按键字符/keycode）。时间陪伴与手账（`TimeCompanion`、`CompanionJournalSnapshot`、`CompanionDayLedger`）仅在本机保存日期键（`YYYY-MM-DD`）、匿名整数计数、活跃时段枚举与当日已达成互动枚举，绝不落盘路径、工作区名、对话或按键信息。
2. **渲染管线与低唤醒纪律**：
   - 采用原生 `HEVC-with-Alpha` 双槽透明视频引擎（`MikoVideo` / `MikoVideoCore`）与内置 `Assets/VideoPack/`，不做实时骨骼拼装，不引入外部 `ffmpeg` 依赖。
   - 隐藏、锁屏、系统休眠、单次动作停末帧、拖拽停稳，以及设置内嵌动作预览切离页面或设置窗口关闭/隐藏/最小化时，须保持零活跃播放器与零多余后台定时唤醒；内嵌动作预览绝不干扰主宠动作、位置、Orca 同步与陪伴手账。时间陪伴（时段判定、今日小结、星火成长、气泡语境）绝不新增周期定时器，自然日翻页仅响应系统日历变更与既有交互边界并单向向前推进。已显式启用的菜单栏 Token 速度监控在隐藏主宠或吸附非前台期间继续在菜单栏常驻（空闲态零定时唤醒，仅依赖 FSEvents 事件驱动并在活跃/停留窗口内使用一次性定时刷新），在锁屏、系统休眠或关闭开关时彻底停采归零唤醒并清空旧态。
   - 连续短窗口与采集防抖/重连退避使用单调时钟（`ProcessInfo.processInfo.systemUptime`），跨重启自然日/阔别时长使用墙钟与本地日历，日志时间戳窗口对齐使用源事件 Unix 毫秒并单调推进。
3. **可测性、包兼容与签名保护**：
   - `MikoPetCore`（含 `TimeCompanion`、`CompanionJournalSnapshot`、`CompanionDayLedger`、`CompanionProgress`）、`MikoVideoCore` 与 `MikoSpeedCore` 核心决策、解析与预览状态机保持纯值类型，时钟（`Date`/`Calendar` 及单调时间）与随机数种子可注入，保证 `swift test -Xswiftc -warnings-as-errors` 100% 确定性可重放。
   - 保持 `VideoPackManifest` v1 向后兼容（可选字段缺省平滑降级，坏清单与损坏媒体严格校验并安全回退）；所有公开离线输出与运行期导入均须拦截已签名 `.app/Contents/Resources` 与仓库 `Assets/VideoPack/`（含目录软链接别名），内置只读包导入必须在原子事务中写入用户可写副本，绝不原地改写签名资源。
4. **仓库与构建整洁**：
   - 离线导出临时目录（如 `build/`）与 `.app` 产物（`dist/`）不纳入 Git 提交；遵守 `.gitignore`，不强行添加被忽略文件。

## 3. 分支、工作树与合入流程

1. **单任务独立分支**：所有改动任务（代码、资产、脚本或文档）均须从最新 `main` 切出独立任务分支执行，不得直接在 `main` 上开发或提交。
2. **并行任务独立工作树**：同时推进多个独立任务，或派发多代理并行写入时，须为各并行任务使用独立工作树（在 Orca 中优先使用 Orca 托管工作树，并附带本文件路径），避免共用同一工作区造成改动冲突或构建产物互踩。
3. **禁止直推 `main`，仅经 PR + CI 合入**：
   - 远端仓库已对 `main` 启用分支保护，**拒绝直接推送 `main`**，亦禁止强推或删除 `main`。
   - 所有变更须推送到任务分支并创建指向 `main` 的 Pull Request，保持分支与 `main` 同步（strict status checks），待 GitHub Actions CI（[ci.yml](.github/workflows/ci.yml) 中的 `Build & Test`）通过后，再以 Squash 方式合入 `main`。
   - 提交、推送分支、创建 PR 与合入仍须遵循当次用户授权，不擅自执行远端写入或合并。

## 4. 交付必检与留档

按实际改动范围执行对应检查并保留原始输出作为验收证据：

```bash
# Shell 脚本语法检查（改动 Scripts/ 时必跑）
bash -n Scripts/build_app.sh Scripts/setup_local_signing.sh Scripts/install_app.sh

# C 运动模块零警告检查（改动 Sources/MikoMotion/ 时必跑）
clang -fsyntax-only -Wall -Wextra -ISources/MikoMotion/include Sources/MikoMotion/MikoMotion.c

# Swift 全量单测（严格零源码警告，代码改动必跑）
swift test -Xswiftc -warnings-as-errors

# Release 构建、内置视频包校验、严格验签与 Info.plist 校验（发版/打包或改资产必跑）
bash Scripts/build_app.sh --release
plutil -lint dist/MikoPet.app/Contents/Info.plist
codesign --verify --deep --strict dist/MikoPet.app
dist/MikoPet.app/Contents/MacOS/MikoPet --verify-video-pack dist/MikoPet.app/Contents/Resources/VideoPack
```

- 每项独立里程碑或行为变更在 `docs/changes/<主题>.md` 补齐变更与验证记录（沿用 `m2`–`m7` 格式），并同步更新 [README.md](README.md)。

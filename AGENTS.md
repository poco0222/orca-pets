# orca-pets (MikoPet) 项目协作与工程规则

本文件为仓库根目录权威项目规则。所有参与本仓设计、实现与复核的代理均须遵守；通过 Orca 派单至新工作树或子会话时，须附带本文件路径。

## 1. 角色分工（Neon 指挥 × Codex 落地）

本仓采用 **Neon 规划指挥、Codex 全面实现** 的固定分工，优先于一般前端/后端默认拆分：

| 角色 | 默认派单参数 | 职责边界 |
| :--- | :--- | :--- |
| **Neon（协调与总设计师）** | `--agent antigravity --model gemini-4-neon-xhigh` | 负责需求拆解、架构/交互/分镜设计（Shape）、向 Codex 下发可执行的具体任务单（明确目标、写入范围、约束、验收标准与自检命令）、审验收口、与用户对齐决策，以及维护设计/规划/变更文档（`AGENTS.md`、`README.md`、`docs/`）。**不直接承担生图、操作 `.obone`、写核心逻辑或导出脚本实现。** |
| **Codex（全栈与资产实施者）** | `--agent codex --model gpt-6.2-astra --effort xhigh` | 按 Neon 发出的具体指令执行全部落地工作：<br>1. **生图与美术素材**：角标、贴图、道具等视觉资产生成与后处理（`Assets/` 及配套素材）；<br>2. **OpenBone 骨骼与导出**：编辑 `Art/*.obone`、维护 `Art/Export/` 导出/回放脚本并重导透明 HEIC/APNG 与抓点数据；<br>3. **核心代码与测试**：实现 `Sources/MikoPetCore/`、`Sources/MikoPet/`、`Sources/MikoMotion/`、`Tests/`、`Scripts/` 改动并跑完必检后回传完整证据。 |
| **独立复核（Verify）** | 沿用 `orca-development`（默认另开只读 Opus 5.5；不可用时 Neon + Astra 双审互评） | 涉及权限、状态仲裁、旧资产包兼容、打包签名等高风险变更时另开只读会话独立复核，不复用实施会话。 |

派单要求：
- Neon 向 Codex 派单时，须将多行任务说明写入仓库外临时文件并通过 `--spec-file` / `--body-file` 传入，明确写入范围、参考文档行号、边界条件与必跑验收命令；Codex 未经派单明确要求不再向外嵌套委派。

## 2. 权威参考文档

- 项目现状与隐私基线：[README.md](README.md)
- OpenBone 骨骼与导出规范：[Art/README.md](Art/README.md)
- 2.0 演进总蓝图与 M8a–M10 契约：[docs/miko-v2-design-blueprint.md](docs/miko-v2-design-blueprint.md)
- 历史里程碑变更与验收记录：`docs/changes/`

## 3. 不可突破的工程红线

1. **L0 零权限与隐私底线**：
   - 默认不请求、不调用任何辅助功能（AX）、输入监控或录屏权限；**录屏权限全版本永不请求**。
   - L1（输入监控）与 L2（AX）默认关闭且关闭态零调用；未授权、撤权或安全输入时平稳降级，绝不将 L1 关闭/安全输入等价为空闲。
   - 严禁解码、记录、缓存或持久化任何敏感内容（`prompt`、`toolInput`、`lastAssistantMessage`、`conversationName`、`preview`、`comment`、窗口标题、控件子树、按键字符/keycode）。
2. **渲染管线与低唤醒纪律**：
   - 沿用 OpenBone 离线 `3×` 超采样透明 HEIC + 有界按需 LRU 缓存，不做实时骨骼碎块拼装。
   - 隐藏、锁屏、系统休眠、静帧停末格与拖拽停稳时须保持 `frameTimer == nil`；禁止引入无必要的高频后台轮询。
   - 连续短窗口严格使用单调时钟（`ProcessInfo.processInfo.systemUptime`），跨重启自然日/阔别时长使用墙钟与本地日历。
3. **可测性与旧资产包兼容**：
   - `MikoPetCore` 核心决策逻辑保持纯值类型，时钟与随机数种子可注入，保证 `swift test` 100% 确定性可重放。
   - 既有 v1/v2/v3 资产包须持续通过清单校验、`--verify-assets` / `--package-assets` 与预览菜单加载（缺失可选扩展态按回退表降级，坏声明态仍必须报错）。
4. **仓库与构建整洁**：
   - 离线导出临时目录（如 `build/`）与 `.app` 产物（`dist/`）不纳入 Git 提交；遵守 `.gitignore`，不强行添加被忽略文件。

## 4. 分支、工作树与合入流程

1. **单任务独立分支**：所有改动任务（代码、资产、脚本或文档）均须从最新 `main` 切出独立任务分支执行，不得直接在 `main` 上开发或提交。
2. **并行任务独立工作树**：同时推进多个独立任务，或派发多代理并行写入时，须为各并行任务使用独立工作树（在 Orca 中优先使用 Orca 托管工作树，并附带本文件路径），避免共用同一工作区造成改动冲突或构建产物互踩。
3. **禁止直推 `main`，仅经 PR + CI 合入**：
   - 远端仓库已对 `main` 启用分支保护，**拒绝直接推送 `main`**，亦禁止强推或删除 `main`。
   - 所有变更须推送到任务分支并创建指向 `main` 的 Pull Request，保持分支与 `main` 同步（strict status checks），待 GitHub Actions CI（[ci.yml](.github/workflows/ci.yml) 中的 `Build & Test`）通过后，再以 Squash 方式合入 `main`。
   - 提交、推送分支、创建 PR 与合入仍须遵循当次用户授权，不擅自执行远端写入或合并。

## 5. 交付必检与留档

按实际改动范围执行对应检查并保留原始输出作为验收证据：

```bash
# Shell 脚本语法检查（改动 Scripts/ 时必跑）
bash -n Scripts/build_app.sh Scripts/setup_local_signing.sh

# C 运动模块零警告检查（改动 Sources/MikoMotion/ 时必跑）
clang -fsyntax-only -Wall -Wextra -ISources/MikoMotion/include Sources/MikoMotion/MikoMotion.c

# Swift 全量单测（严格零源码警告，代码改动必跑）
swift test -Xswiftc -warnings-as-errors

# Release 构建、资产校验、严格验签与 Info.plist 校验（发版/打包或改资产必跑）
bash Scripts/build_app.sh --release
plutil -lint dist/MikoPet.app/Contents/Info.plist
dist/MikoPet.app/Contents/MacOS/MikoPet --verify-assets Assets
```

- 每项独立里程碑或行为变更在 `docs/changes/<主题>.md` 补齐变更与验证记录（沿用 `m2`–`m7` 格式），并同步更新 [README.md](README.md)。

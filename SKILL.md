---
name: yf-gemini-calling
description: >-
  通过 GemLatch v0.8.2+ 将多步勘察、并发修改、闭环验收与交叉审查自主委派给 Gemini 网页端（仅限 Ego 浏览器、强制 Task 模式、Neon 规划审查 + Helium 并发执行、最多 4 路 Swarm 与零轮次等待）。当需要调用网页端节省本地额度、编排网页端蜂群、使用 @gemlatch-lead 或排查 GemLatch/Ego/ngrok 故障时加载。
---

# `yf-gemini-calling` — Gemini 网页端自主 Swarm 委派手册

本技能规范如何安全、高速、极低本地额度消耗地将工程任务委派给 **Gemini Web**（底层网关 `GemLatch v0.8.2+`）。完整模板与排错手册按需读取：
- **Swarm 模板、零轮次等待与退出码**：[references/swarm-and-cli.md](./references/swarm-and-cli.md)
- **安装部署、双号秒切、Windows 验收预设与排错**：[references/ops-and-troubleshooting.md](./references/ops-and-troubleshooting.md)

---

## 1. 不可违背的硬约束

1. **仅限 Ego 浏览器（最小化防弹窗）**
   - 调试端口 `127.0.0.1:9222` 仅允许使用 Ego 浏览器（`ego.exe` + 独立 `%LOCALAPPDATA%\gemlatch-ego-profile`），**严禁**回退到 `chrome.exe`、`msedge.exe`、Playwright 默认浏览器或宿主内置 webview `browser` 子代理。
   - 日常保持调试 Ego 最小化在任务栏（配合 `start-ego-cdp.ps1` 防翻译/防休眠与派单前自动最小化），不弹窗、不抢焦点；双号互备时通过 `switch-ego-account.ps1` 走独立 Profile 隔离秒切（严禁同 Profile 多账号 `/u/0/` 与 `/u/1/` 共存，App 名严格全小写 `gemlatch` / `gemlatch-lead`）。
2. **强制 `Task` 模式（Fail-Closed）**
   - 所有委派必须显式保持 `ui_mode: "task"` / `-UiMode 'task'`，**严禁**退回普通 `Chat` 模式。遇退出码 `13`（`gate_mismatch`）时停止排查页面状态，不得关闭 `task` 门禁绕过。
3. **角色分工（`Neon` 规划/调度/审查，`Helium` 执行）**
   - **`Neon`**（Task 菜单 `Deeper analysis`）：调度拆单（含日常 Ego 窗口 `@gemlatch-lead`）、架构与方案规划、复杂根因排查、独立代码审查（`cross_review: true` / `-CrossReview -ReviewModel 'Neon' -FailOnReviewBlocker`），以及 `Helium` 返工 1 轮未过时的升级接管。
   - **`Helium`**（Task 菜单 `Everyday help`，快近 1 倍）：边界明确的具体执行——并发只读侦察（`recon`）、按规划施工改码（`build`）、单测编写与修复、文档/配置批量更新。
   - 注意：`--web-model` 与 `--task-reasoning` 互斥，传 `web_model` 时禁止同时传 `task_reasoning`。
4. **并发上限 ≤ 4 与安全边界**
   - 蜂群并发上限严格 `<= 4`（`-MaxGlobalWorkers 4`、`max_parallel: 1..4`），避免单账号高并发触发限流冷却（退出码 `15`）。
   - **严禁**绕过或自动点击 Google `Allow / Deny` 授权卡、登录页或 CAPTCHA；**严禁**读取、打印或写入 `secret.key`、`lead.key`、`current-mcp-url.txt`、`current-lead-mcp-url.txt` 或 `ngrok.yml`。
   - 网关不可达（退出码 `10`）时立即停止并请用户拉起网关，**严禁**静默回退到主 Agent 消耗本地大额配额。

---

## 2. 任务分流决策树

| 场景 | 执行路径 | 预期本地消耗 |
| :--- | :--- | :--- |
| `<= 2` 次工具调用或核心架构拍板 | 主 Agent 本地直出 | 极低 |
| `>= 2` 个可并行/分阶段子任务（多模块勘察、并行改码、「规划→施工→审查」DAG） | **默认自主启用网页端 Swarm**（本机 `gemlatch` MCP：`batch_concurrency_advice` → `batch_submit` → 零轮次等待） | 极低（1 轮提交 + 1 轮收卷） |
| 严格单一、不可拆分且需 `>= 3` 次工具调用的任务 | 单会话兜底 `dispatch-delegate.ps1`（预喂 `-ContextFile`、`48 KiB` 预算） | 低 |
| 预计 `> 5` 步的超大型多阶段重构 | 建议用户在**日常 Ego 浏览器**直呼 **`@gemlatch-lead`**（`Neon` 总控 Swarm） | **0 本地额度** |

---

## 3. 自主网页端 Swarm 标准 4 步流（默认首选）

凡可拆分为 `>= 2` 个子任务，**无需用户提醒**，按以下 4 步执行：

1. **确认工作区与 Git 并发边界**
   - 沙箱模式下，若目标子仓库不同于网关当前 `root`，先调 `workspace_switch` 切换（不要向 `batch_submit` 硬传跨工作区 `workspace_root`，会触发 `HTTP 403`）。
   - 目标为 **Git 仓库**时，并发写自动隔离 `git worktree`（同层并行任务的 `allow_write` 必须互不重叠）。
   - 目标为 **非 Git 目录**（如文稿/报告目录）且需多模块并行写时，先征得用户同意执行一次 `git init && git add -A && git commit -m "init"` 解锁 `2..4` 路真并发；否则仅允许并发只读，写任务通过 `depends_on` / `exclusive_group` 串行。
2. **先校验再提交**
   - 先调 `batch_concurrency_advice` 校验 DAG 宽度、写入冲突与并发建议（不派单）。
   - 再调 `batch_submit`：传内联 `manifest`（MCP 路径仅接受内联 `prompt` 与无参 `preset:<name>` 验收）、`max_parallel: 2..4`、`defaults.ui_mode = "task"`、`defaults.mention = "gemlatch"`、`defaults.auto_context = true`、`idempotency_key`。
3. **零轮询等待（省本地额度核心）**
   - **预计 `> 2` 分钟的大批次**：提交后立即用异步 `run_command` 运行 `scripts/wait-batch.ps1 -BatchId <batch_id>`（**等待全程 0 本地模型消耗**，每完成 1 个子任务即精准关闭其对应 Ego `target_id` 标签页，保底留 1 个待命页防退出、绝不误关 `needs_human`/运行中页，终态或人工介入时一次性自动唤醒）。
   - **常规短批次**：直接调 `batch_wait(batch_id, wake_on="terminal")`（`mcp-stdio-bridge.mjs` 已自动注入本地 `progressToken`、`85s` 静音续接空等 `continue_wait`，并在观测到子任务终态时自动精准关闭对应 `target_id` 标签页）。严禁高频短循环轮询。
4. **紧凑收卷与断点续跑**
   - 终态先看紧凑 `results`、`report_handle` 与 `merge_readiness`，禁止本地反复 `read_file` 当监工。
   - 若单步遇偶发 CDP 错误失败，保持 `stop_on_error: false` 并用 `gemlatch.exe delegate-batch --resume <batch_id>` 断点续跑，不重跑已完成步骤。

---

## 4. 防返工与提质铁律（实测沉淀）

1. **MCP `acceptance` 严禁填需要文件名的预设**：`batch_submit` 的 `acceptance` 仅支持无参 `preset:<name>`。**禁止**填 `preset:py_compile` 或 `preset:node_check`（空参执行必报 `exit 2` 把全批打成 `needs_input`）；Python 项目用无参 `preset:py_check` 或 `preset:py_unittest`，TS/Rust 用 `preset:tsc_check` / `preset:cargo_check`。
2. **禁止非致命歧义推诿**：在执行类 `prompt` 中明确写入「非致命细节按仓库既有约定与最小改动原则自主落实，**禁止**以 `needs_input` 暂停反问，将假设记入 `risk_points`」。
3. **前置 `Neon` 审查红线**：开启 `cross_review: true`（`review_model: "Neon"`）时，把兼容要求、异常边界、必跑验证与预期输出直接前置写进 `Helium` 的 `prompt` / `acceptance_criteria`，把常见 `BLOCKER` 消灭在第一轮提交前。
4. **预喂上下文砍掉往返 RTT**：派单优先填 `context_files` / `-ContextFile`（支持 `path:start-end` 与 `path#symbol`，默认 `GEMLATCH_CONTEXT_FILES_BYTES=49152` 即 `48 KiB`）；前端/PPT/UI 任务启用 `read_image` 视觉直审。
5. **严控本地子代理成本**：可由网页端 Swarm 承接的工作禁止拉本地 `subagent`；必须使用本地只读子代理时显式传 `Model: "flash"` 或 `"flash_lite"`，禁止默认 `inherit`。

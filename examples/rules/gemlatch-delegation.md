---
trigger: always_on
description: "将多步工程任务委派给 Gemini Web，并在本地验收。"
---
# GemLatch 委派规则（精简省额版）

> 使用前请将 `<GEMLATCH_HOME>` 替换为本机实际 GemLatch 目录。

## 何时使用

- `<= 2` 次工具调用可完成的任务和核心架构拍板，由主 Agent 直接处理。
- `>= 3` 次工具调用的勘察、多文件修改、测试或可并行任务，必须委派 GemLatch，禁止本地微管理。

## 最短调用与自主 Swarm 铁律（省本地额度 + 网页端提速提质）

1. **网页端调用默认自主启用 Swarm（并发 `2..4` 路，无需用户提醒）**：
   - 凡可拆分为 `>=2` 个子任务（多模块勘察、多文件并行改码、或「规划/侦察 → 执行 → 审查」DAG），**必须自主用 `gemlatch` MCP 的 `batch_concurrency_advice` → `batch_submit`（传内联 `manifest`、`max_parallel: 2..4`、`defaults.ui_mode="task"`、`defaults.mention="gemlatch"`、`defaults.auto_context=true`）** 打包并发执行（若目标子仓库不同于网关当前 `root`，沙箱模式下先调 `workspace_switch` 切换，不要硬传跨工作区 `workspace_root`）；严禁对可拆分任务在本地循环串行跑 `dispatch-delegate.ps1`。
   - **零轮询等待（核心省本地额度）**：预计 `>2` 分钟的批次提交后，优先用异步 `run_command` 跑 `powershell.exe -NoProfile -ExecutionPolicy Bypass -File '<GEMLATCH_HOME>\scripts\wait-batch.ps1' -BatchId <batch_id>`（等待期间 **0 本地模型消耗**，终态/人工介入时一次性唤醒）；常规短批次直接用 `batch_wait(wake_on="terminal")`（桥接器已自动 85s 长等）。严禁高频短循环轮询。
   - **真并发与断点续跑**：Git 仓库并发写自动隔离 worktree（`allow_write` 互不重叠）；若目标是**非 Git 目录**且需多模块并行写入，先向用户建议或初始化本地 Git 仓以解锁 `2..4` 路真并发（否则只能并发只读、写入走 `depends_on` 串行）。批次偶发单步失败（如 CDP 500）优先用 `stop_on_error: false` + `delegate-batch --resume <batch_id>` 断点续跑，不重跑已完成子任务。仅严格单一不可拆分任务才用单会话 `dispatch-delegate.ps1`。
2. **`Neon` 规划/调度/审查，`Helium` 执行**：
   - **调度、规划、拆单、架构/根因分析、代码审查** → **`Neon`**（中等以上改码必开 `cross_review` / `-CrossReview -ReviewModel 'Neon' -FailOnReviewBlocker` 由独立 `Neon` 会话交叉审；预计 `>5` 步超大型迭代优先提示用户切日常 Ego 用 `@gemlatch-lead` 走 `Neon` 总控 Swarm，本地 0 消耗）。
   - **边界明确的施工、单测、多路并发只读侦察** → **`Helium`**（快近 1 倍）；`Helium` 返工 1 轮未过升级交 `Neon` 接管。
3. **预喂上下文 + 禁止本地当监工 & 严控本地子代理**：
   - 派单优先预喂 `context_files` / `-ContextFile`（`path:start-end` / `path#symbol`，默认 `48 KiB` 预算），施工必带无参 `preset:<name>` 验收门禁（Python 用 `preset:py_check` / `preset:py_unittest`，禁填有参 `preset:py_compile`），前端/PPT/UI 可用 `read_image` 直审；终态先看紧凑 `results`/`report_handle`/`merge_readiness`，禁止本地反复 `read_file` 或自写补丁返工。
   - 可由网页端 Swarm 承接的工作禁止拉本地 `subagent`；必须用本地只读子代理时显式传 `Model: "flash"` 或 `"flash_lite"`，禁止默认 `inherit`。
4. **单会话兜底**：仅单任务时调用 `powershell.exe -NoProfile -ExecutionPolicy Bypass -File '<GEMLATCH_HOME>\examples\dispatch-delegate.ps1'`（默认 `-UiMode 'task'`、`48 KiB` 预算、`-CrossReview` 默认 `Neon`，勿与 `-TaskReasoning` 同传，调试浏览器仅限 Ego `9222`）。完整模板、退出码与排错见按需技能 `yf-gemini-calling`。

## 安全边界

- 禁止绕过或自动点击 Allow/Deny、登录或验证码；这些决定由用户本人完成。
- 网关不可达时停止，不静默回退消耗宿主配额；禁止打印或写入 `secret.key`、`lead.key`、`current-*mcp-url.txt` 等任何凭证。

## 宿主检查

- 先确认实际可用工具；正常等待超时不等于失败。按需加载 `yf-gemini-calling` 查看进度、取消、诊断日志与本机回退说明。

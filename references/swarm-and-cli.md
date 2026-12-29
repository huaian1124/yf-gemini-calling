# Swarm 编排、CLI 派单模板与退出码速查

> 文中 `<GEMLATCH_HOME>` 表示本机 GemLatch 目录（例如 `$env:GEMLATCH_HOME` 或实际安装路径）。Windows PowerShell 5.1 调用 `.ps1` 一律使用 `powershell.exe -NoProfile -ExecutionPolicy Bypass -File ...`，且禁止使用 `&&` / `||`。

---

## 1. 自主 Swarm 内联 Manifest 模板（`batch_submit` 实测通过）

提交前先调 `batch_concurrency_advice` 校验，再调 `batch_submit`（MCP 路径仅支持内联 `prompt` 与无参 `preset:<name>` 验收）：

```json
{
  "max_parallel": 3,
  "stop_on_error": false,
  "defaults": {
    "mention": "gemlatch",
    "ui_mode": "task",
    "mode": "new",
    "auto_context": true,
    "timeout_sec": 300
  },
  "tasks": [
    {
      "id": "recon-module-a",
      "template": "recon",
      "access": "read_only",
      "web_model": "Helium",
      "context_files": ["src/module_a.py:1-120"],
      "prompt": "只读摸清 module_a 的接口契约与改动边界，不修改任何文件，按只读协议汇报行号与风险点。"
    },
    {
      "id": "build-module-a",
      "depends_on": ["recon-module-a"],
      "template": "build",
      "access": "write",
      "web_model": "Helium",
      "allow_write": ["src/module_a.py"],
      "acceptance": ["preset:py_check"],
      "cross_review": true,
      "review_model": "Neon",
      "fail_on_review_blocker": true,
      "prompt": "按既定边界修改 src/module_a.py，保持既有 CLI 与返回字段向后兼容；非致命细节按仓库现有约定自主落实，禁止以 needs_input 反问，将假设写入 risk_points；完成后先自跑带文件名的 scoped_exec 验证再提交。"
    }
  ]
}
```

### 并发写隔离检查清单
- **Git 仓库**：同层并行写任务必须配置互不重叠的 `allow_write`，由网关自动创建隔离 `git worktree`。
- **非 Git 目录**：如需多模块并发写，先在目标目录初始化本地基线：
  ```powershell
  git -C '<TARGET_DIR>' init; git -C '<TARGET_DIR>' add -A; git -C '<TARGET_DIR>' commit -m 'init baseline for swarm isolation'
  ```
  未初始化 Git 时仅允许并发只读，写任务通过 `depends_on` 或 `exclusive_group` 串行。

---

## 2. 零本地轮次等待（`>2` 分钟批次首选）

提交 `batch_submit` 拿到 `<batch_id>` 后，立即发起异步 `run_command`（设 `WaitMsBeforeAsync: 5000`、`NotificationTimeoutSeconds: 600`）后结束本轮，等待系统自动唤醒：

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File '<GEMLATCH_HOME>\scripts\wait-batch.ps1' -BatchId '<batch_id>' -Port 3006 -CdpPort 9222
```

- 等待期间消耗 **0 轮本地大模型**。
- 批次到达终态（`completed` / `failed` / `cancelled`）或需人工介入（`paused` / `needs_human`）时输出紧凑 JSON 并退出（终态空闲时自动瘦身多余 Ego `9222` 旧标签页）。

### 断点续跑与批次管理

```powershell
# 查看批次摘要
& '<GEMLATCH_HOME>\gemlatch.exe' task batch-status '<batch_id>' --port 3006 --summary

# 偶发单步失败（如 CDP 500）后断点续跑，不重跑已完成子任务
& '<GEMLATCH_HOME>\gemlatch.exe' delegate-batch --resume '<batch_id>' --port 3006 --cdp-port 9222

# 仅在用户明确要求时取消批次（默认不传 --abort-inflight）
& '<GEMLATCH_HOME>\gemlatch.exe' task batch-cancel '<batch_id>' --port 3006
```

---

## 3. 单会话派单模板（仅严格单一不可拆分任务使用）

```powershell
$taskFile = [IO.Path]::GetTempFileName()
try {
    $taskText = @'
明确写出目标、修改范围、兼容性约束与验收标准。非致命细节按仓库既有约定落实，禁止 needs_input 反问。
'@
    [IO.File]::WriteAllText($taskFile, $taskText, (New-Object System.Text.UTF8Encoding($false)))
    powershell.exe -NoProfile -ExecutionPolicy Bypass -File '<GEMLATCH_HOME>\examples\dispatch-delegate.ps1' `
        -TaskFile $taskFile `
        -TargetDir (Get-Location).Path `
        -Mode new `
        -Template build `
        -ContextFile 'src/target.py:1-120' `
        -Acceptance 'preset:py_check' `
        -CrossReview -ReviewModel 'Neon' -FailOnReviewBlocker `
        -Mention 'gemlatch' `
        -AutoSwitchWorkspace `
        -UiMode 'task' `
        -WebModel 'Helium' # 规划/复杂根因排查/纯审查改为 'Neon'
    $dispatchExit = $LASTEXITCODE
} finally {
    Remove-Item -LiteralPath $taskFile -ErrorAction SilentlyContinue
}
exit $dispatchExit
```

### 分层验收与两轮熔断
1. 先读 `<= 3 KiB` 的紧凑 JSON，核查 `status`、`exit_code`、`changed_files`、`acceptance_passed`、`risk_points` 与 `review`；按需再读 `report_path`。
2. 同一子任务最多返工 **2 轮**（`Helium` 返工 1 轮未过则升级交 `Neon` 接管；第 2 轮仍未过即熔断，由主 Agent 接管收尾）。

---

## 4. 纯网页端零本地额度总控（`@gemlatch-lead`）

预计 `> 5` 步超大型迭代时，在**日常 Ego 浏览器**（不要动 9222 调试窗口）打开 Gemini Web，选 **`Neon`**，新对话首条消息直接发送：

```text
@gemlatch-lead 你作为总控，用 GemLatch Swarm Mode 调度最多 4 路并发 Worker 完成以下任务：
- 目标仓库：<填绝对路径>
- 角色分工：你（Neon）负责规划拆单和最终审查；侦察/施工/单测子任务用 batch_submit 打包派给 Helium（ui_mode="task", web_model="Helium", auto_context=true），中等以上改码开启 cross_review（review_model="Neon"）。
- 先查 batch_concurrency_advice，再用 batch_submit 提交 DAG 清单，最后用 batch_wait(wake_on="terminal") 收卷汇总。

任务需求：<写具体需求>
```

---

## 5. 退出码速查表

| 退出码 | 状态 | 标准处理方式 |
| :---: | :--- | :--- |
| `0` | `completed` | 进入分层验收与合入 |
| `1` | `local_error` | 检查参数、路径边界与本地前置条件 |
| `2` | `failed` | 读取 `summary`、`blockers` 与验收日志，必要时升级 `Neon` 返工 |
| `3` | `needs_input` | 先检查是否误传有参 `preset:` 给无参 `acceptance`；否则补充约束继续 |
| `4` | `needs_human` | **停止等待用户本人**处理登录、验证码或 `Allow / Deny` 授权卡片 |
| `5` | `timed_out` | 缩小单步范围、预喂 `context_files` 或调大 `timeout_sec` |
| `6` | `cancelled` | 确认任务已取消 |
| `7` | `completed_unreported` | 读取 `web_reply_excerpt`，在当前会话追问 `report_task_done` |
| **`10`** | **`gateway_unreachable`** | **立即停止（STOP），请用户启动网关；禁止静默回退消耗宿主大额配额** |
| `11` | `workspace_conflict` | 检查运行中任务或先调 `workspace_switch` |
| `12` | `cdp_unavailable` | 检查 Ego `9222` 在线状态、登录态及 `.runtime/errors.jsonl`；若报 `an unsent draft is present`，需对 `Task` 输入框执行真实键盘清空以消除 Gemini 持久化作废草稿 |
| `13` | `gate_mismatch` | 核查 Gemini Web 语言是否为 `en`、是否处于 `Task` 模式（禁止取消 `-UiMode 'task'`） |
| `14` | `review_rejected` | 按 `Neon` 审查意见定点返工 |
| `15` | `rate_limited` | 按 `retry_after_sec` 冷却后重试或降低并发 |

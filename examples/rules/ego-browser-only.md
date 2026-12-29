---
trigger: always_on
description: "强制所有网页端调用仅使用 Ego 浏览器，且 GemLatch 委派必须使用 Gemini Web Task 模式。"
---
# 仅限 Ego 浏览器 & 强制 Task 模式规则

1. **网页端仅限 Ego 浏览器**：
   - 凡涉及打开网页、操作网页端、读取动态页面或为 `GemLatch` 提供浏览器环境，**必须且仅使用 Ego 浏览器**（常规网页操作用 `ego-browser`；`GemLatch` 调试端口 `127.0.0.1:9222` 仅允许 `ego.exe` 搭配独立目录 `%LOCALAPPDATA%\gemlatch-ego-profile`）。
   - **严禁**拉起或使用普通 Google Chrome（`chrome.exe`）、Microsoft Edge（`msedge.exe`）、Playwright 自带浏览器或 Antigravity 内置 webview `browser` 子代理。
2. **Gemini 网页端委派必须使用 `Task` 模式，并按角色在 `Neon` / `Helium` 间分工**：
   - 通过 `GemLatch` 调用 Gemini 网页端时，**必须启用 `-UiMode 'task'` / `--ui-mode task` 硬性门禁（fail-closed）**。
   - **严禁**退回普通 `Chat` 模式发送委派任务；遇到退出码 `13`（`gate_mismatch`）时停止并排查页面状态，不得关闭 `task` 门禁绕过。
   - 派单时严格按角色分工选模：**`Neon` 负责调度、规划、审查（`-Template review` / `-CrossReview -ReviewModel 'Neon'`）与复杂根因排查**；**`Helium` 负责边界明确的执行（编码施工、单测、并发只读侦察），执行快且返工 1 轮未过时升级由 `Neon` 接管**；`-WebModel` 与 `-TaskReasoning` 互斥，传 `-WebModel` 时不要同时传 `-TaskReasoning`。

# 部署、Windows 验收预设与排错手册

---

## 1. 推荐生产架构（Windows）

| 组件 | 推荐版本 / 位置 | 作用与关键避坑 |
| :--- | :--- | :--- |
| **GemLatch 网关** | `v0.8.2+`（`<GEMLATCH_HOME>\gemlatch.exe`） | 监听 `127.0.0.1:3006`，开启 `--enable-delegate --enable-web-lead --max-global-workers 4`；含 Worker Schema 精简、`Neon Connecting` 自愈与 `errors.jsonl` 脱敏落盘 |
| **持久配置外置目录** | `%LOCALAPPDATA%\gemlatch-keys\` | 存放 `allowlist.toml`、`secret.key`、`lead.key`；**严禁放到 `%TEMP%`**（系统清理 `%TEMP%` 会连带删掉 `allowlist.toml` 与 `.runtime\3006` 触发 `HTTP 403 / os error 2 & 3`），也严禁留在 `--root` 工作区内 |
| **公网静态隧道** | `ngrok v3.39+`（`<GEMLATCH_HOME>\ngrok.exe`） | 绑定个人免费静态域名（重启不变，无需反复改 DevMode URL）；放在 `<GEMLATCH_HOME>` 根目录以防命中旧版 WinGet `ngrok 3.3.1` |
| **本机 MCP 回环桥** | `scripts/mcp-stdio-bridge.mjs` | 零外部依赖、零明文密钥落盘；自动给 `batch_wait` 注入本地 `progressToken` 并 85s 静音续接 `continue_wait`；在 `mcp_config.json` 中设置 `"trust": true` |
| **调试浏览器** | Ego 浏览器（`ego.exe`，CDP `127.0.0.1:9222`） | 独立 `--user-data-dir="%LOCALAPPDATA%\gemlatch-ego-profile"`，`--disable-features=Translate --lang=en-US` 防翻译，防后台休眠 + 自动 `SW_MINIMIZE` 不弹窗 |
| **环境变量** | 用户级 `GEMLATCH_CONTEXT_FILES_BYTES=49152` | 将默认上下文预喂预算由 `24 KiB` 提升至 `48 KiB`，大幅减少网页端 MCP 往返次数 |
| **Git for Windows** | 系统 `PATH` 可达的 `git.exe` | 供 Swarm `--isolate` 创建隔离 `git worktree` 与合并预检 |

---

## 2. Windows 验收预设速查（`examples/allowlist.windows.toml`）

`GemLatch` 的 `scoped_exec` 在 Windows 下默认禁止 `.cmd/.bat` 批处理封装，且商店占位符 `python.exe` 常返回 `exit 9009`，因此全部直调原生 `node` / `py` / `cargo` / `git`：

| 预设名 | 可否用于无参 MCP `acceptance` | 说明 |
| :--- | :---: | :--- |
| `py_check` | **可以**（推荐） | `py -m compileall -q .` 全仓 Python 语法检查（无参即过） |
| `py_unittest` | **可以** | `py -m unittest discover -s .` 标准库单元测试 |
| `tsc_check` | **可以** | `node ./node_modules/typescript/bin/tsc --noEmit` |
| `cargo_check` | **可以** | `cargo check --message-format=short` |
| `git_readonly` | **可以** | `git status --short`（只读状态校验） |
| `py_compile` | **不可**（需文件名） | 仅用于任务内带 `args: ["path/to/file.py"]` 的 `scoped_exec` |
| `node_check` | **不可**（需文件名） | 仅用于任务内带 `args: ["path/to/file.mjs"]` 的 `scoped_exec` |
| `node_test` | 视项目参数 | `node --test`（传测试文件路径） |

- `max_timeout_ms = 45000`（45 秒，避免大项目检查误超时）
- `allow_read_image = true`（允许网页端直读工作区内 PNG/JPEG/WebP/GIF 截图做 UI/PPT 视觉自审）

---

## 3. 高频故障根因与一招解决

1. **`HTTP 403 workspace_root_forbidden: allowlist.toml cannot reside inside workspace_root: os error 2`** 或 **`HTTP 500 runtime_error: os error 3`**
   - **根因**：旧版启动脚本把 `allowlist.toml` 拷到了 `%TEMP%`，Windows 清理 `%TEMP%` 时把 `allowlist.toml` 和 `%TEMP%\.runtime\3006\leases` 一并删掉。
   - **解决**：将外置 `allowlist.toml` 固定放到持久目录 `%LOCALAPPDATA%\gemlatch-keys\allowlist.toml` 并重启网关。
2. **`ngrok exited early: unknown version '3'. valid versions are: [1 2]`**
   - **根因**：系统 PATH 中存在旧版 WinGet `ngrok 3.3.1`，不兼容新版 `version: "3"` 的 `ngrok.yml`。
   - **解决**：将官方最新 `ngrok.exe`（`v3.39+`）放到 `<GEMLATCH_HOME>\ngrok.exe`（`start.ps1` 会优先加载根目录版本）。
3. **Agent 终端里启动的网关/隧道一结束命令就全部退出**
   - **根因**：Antigravity / 宿主 `run_command` 在 Windows Job Object（`KILL_ON_JOB_CLOSE`）下运行，且可能注入临时 `SSL_CERT_FILE` 干扰 Go 程序 TLS。
   - **解决**：长驻网关、`ngrok` 与 Ego `9222` 必须通过桌面快捷方式或 Windows 开机启动项（`autostart-delegate.vbs` → `autostart-delegate.ps1`）在外部独立拉起。
4. **`exit_code=13 (gate_mismatch)` 或 `ui_mode=unknown`**
   - **根因**：Ego 自动翻译将英文界面翻成中文（`Task → 任务`、`Neon → 氖`），或 Google 账号语言未设为 `English (United States)`。
   - **解决**：确保 Ego 启动带 `--disable-features=Translate --lang=en-US` 且 URL 带 `?hl=en`。
5. **整批 Python 任务全部报 `needs_input (exit 3)`**
   - **根因**：把需要文件名参数的 `preset:py_compile` 填进了无参 `acceptance`。
   - **解决**：改用无参 `preset:py_check` 或 `preset:py_unittest`。
6. **偶发 `CDP error: HTTP 500` 或 `cdp_unavailable (exit 12)`**
   - **排查**：读取 `<GEMLATCH_HOME>\.runtime\errors.jsonl`（`v0.8.2+` 脱敏 DOM 异常日志）；关闭多余积灰旧标签页（`wait-batch.ps1` 与 `autostart-delegate.ps1` 空闲时会自动保留最新 1 个页面），对中断批次执行 `gemlatch.exe delegate-batch --resume <batch_id>` 断点续跑。
7. **升级 `GemLatch` 或开启 `allow_read_image` 后网页端看不到新工具**
   - **解决**：在 Ego 打开 `https://gemini.google.com/devmode?hl=en` → `Choose an app` 分别选中 `gemlatch` 与 `gemlatch-lead` → `Tool schemas` → 点一次 **`Sync schema`**。首次调用新工具时需由用户本人点一次 `Always allow`。
8. **反复报 `dispatch_blocked: Gemini Web dispatch blocked before sending: an unsent draft is present; it was left untouched`（新开标签页也会持续报错）**
   - **根因**：某次发单在“已填入 `@gemlatch` 芯片和提示词、尚未完成提交”时触发偶发中断（如 `send_state_unknown`）；Gemini Web 会将 `/app` `Task` 模式输入框内未发出的草稿自动持久化到该 Profile 的浏览器存储中，导致之后无论新开多少个空白 `/app?hl=en` 标签页、切到 `Task` 模式都会自动复活同一条作废机器草稿，进而反复触发 GemLatch 的防误删锁进入死循环。
   - **解决**：不要只关标签页或直接重试（旧草稿会在新标签页继续复活）。在调试 Ego `9222` 切到 `Task` 模式输入框，**确认内容为已作废的 GemLatch 机器草稿（含旧 `task_id`）后**，用真实键盘事件（`Ctrl+A` + `Backspace`，让前端状态同步清空持久化草稿）清空输入框并关掉多余标签页；最后新开一个 `https://gemini.google.com/app?hl=en` 标签页切到 `Task` 模式复测确认输入框为空（`draftLen=0, chips=0`）再重派。

---

## 4. 双号无感互切与网页端总控实战经验

### 4.1 双号独立 Profile 秒切（A 号用完切 B 号，网关/隧道零重启）
- **核心原理**：本机网关、`ngrok` 静态域名、密钥与规则全部与 Google 账号无关。两个 Google 账号只需各自绑定**同一条本机 MCP URL** 与**同名全小写 App（`gemlatch` / `gemlatch-lead`）**，即可共用同一套本地基础设施。
- **独立目录隔离**：
  - 账号 1：`%LOCALAPPDATA%\gemlatch-ego-profile`
  - 账号 2：`%LOCALAPPDATA%\gemlatch-ego-profile-2`
- **一键切换与开机持久化**：通过 `scripts/switch-ego-account.ps1`（或无黑框桌面快捷方式调用 `switch-ego-account.vbs 1` / `2` / `toggle`）：
  1. 切换前自动核查 `127.0.0.1:3006/health`，有活跃任务时安全拦截不打断；
  2. 仅重启 `9222` 调试 Ego，不触碰日常 Ego 与网关/`ngrok`；
  3. 首次切到空白 Profile 自动前台弹出供本人登录，登录后每次互切默认后台最小化；
  4. 自动写入 `.runtime\active-ego-profile.txt`，`autostart-delegate.ps1` 开机自动沿用当前活跃账号。

### 4.2 双号切换 4 大实测避坑
1. **严禁在同一个调试 Profile 里多账号共存（`/u/0/` vs `/u/1/` 陷阱）**：如果调试窗口同时登了旧号（`/u/0/`）与新号（`/u/1/`），即便你在 `/u/1/` 页面上操作，GemLatch 每次新开 `https://gemini.google.com/app?hl=en` 仍会被 Google 默认路由回 `/u/0/` 旧号！必须点 **`Sign out of all accounts`** 清空后**单登目标账号**，或严格按上述独立 Profile 隔离。
2. **Custom MCP App 名称严格区分大小写**：注册名称必须全小写 **`gemlatch`** 与 **`gemlatch-lead`**；若误建为首字母大写（如 `Gemlatch`），在 `customize/connectors` 删除后重新建全小写同名应用，避免 `@gemlatch` 芯片匹配异常。
3. **新号首次授权独立计算**：Google 的 `Always allow` 授权按账号绑定。切到新号后的第一单需对 `get_pending_task`、`report_task_done` 等工具各点一次 `Always allow`，之后恢复长期无感运行。
4. **切号与模型冷却**：若旧号刚触发 `exit 15`（`rate_limited`）立即切新号，网关内存中可能短暂残留几分钟冷却记录；急用时重启一次网关即可清零。若旧号不再归本人使用，运行 `scripts/rotate-key.ps1` 轮换密钥即可令旧号立即失效。

### 4.3 两种调度模式对照（双号能力完全对等）

| 模式 | 谁当总控（拆单/调度） | 谁当工人（执行） | 本地 Antigravity 额度 |
| :--- | :--- | :--- | :---: |
| **常规模式** | 本机 Antigravity | 后台 9222 调试 Ego 里的 `@gemlatch`（12 工具） | 极低 |
| **网页端总控模式** | 日常 Ego 网页里的 Gemini `Neon` + `@gemlatch-lead`（17 工具） | 后台 9222 调试 Ego 里的 `@gemlatch`（12 工具） | **0 消耗** |

- “总控模式”不是账号属性，而是取决于你在哪发单与 `@` 了谁：两个号均同时拥有 `@gemlatch` 与 `@gemlatch-lead`，既可单号自导自演，也可**日常 Ego 登账号 1 喊 `@gemlatch-lead` 总控 + 后台 9222 切账号 2 跑 Worker 混搭**。


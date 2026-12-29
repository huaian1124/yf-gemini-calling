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

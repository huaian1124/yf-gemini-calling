# yf-gemini-calling

面向 **Antigravity / 本地 Coding Agent + Gemini Web + Ego 浏览器** 的生产级网页端委派技能与自动化脚本套件（基于开源网关 [DicSeek/gemlatch](https://github.com/DicSeek/gemlatch) `v0.8.2+`）。

核心目标：**把多步代码勘察、并发修改、本地闭环验收与独立交叉审查交给 Gemini 网页端额度执行，把本地 Antigravity 额度消耗压到最低，同时保持后台静默不弹窗、稳定可回滚。**

---

## 核心特性

1. **自主网页端 Swarm（并发 `2..4` 路）**
   - 可拆分任务默认走本机 `gemlatch` MCP 的 `batch_concurrency_advice` → `batch_submit` 打包并发，配合 Git `worktree` 隔离写与 `allow_write` 路径防冲突，告别本地串行微管理。
2. **角色分工（`Neon` 规划/调度/审查 + `Helium` 并发执行）**
   - 强制锁定 Gemini Web **`Task` 模式**（fail-closed，绝不退回普通 `Chat`）。
   - `Neon` 负责规划、拆单、复杂根因排查与独立交叉审查（`cross_review`）；`Helium` 负责边界明确的施工、单测与并发只读侦察（速度快近 1 倍，返工 1 轮未过再升级 `Neon`）。
3. **消灭轮询本地额度黑洞（砍掉 80%–95% 轮询消耗）**
   - [`scripts/mcp-stdio-bridge.mjs`](scripts/mcp-stdio-bridge.mjs)：零依赖、零明文密钥回环桥，对 `batch_wait` 自动注入本地 `_meta.progressToken` 并在 `85s` 预算内静音续接空等 `continue_wait`，同时在子任务进入安全终态后按 `target_id` 自动精准关闭其对应 Ego 标签页（保底留 1 页防掉线，绝不误关 `needs_human` 页）。
   - [`scripts/wait-batch.ps1`](scripts/wait-batch.ps1)：面向 `>2` 分钟超长批次的 **0 本地模型轮次** 后台等待脚本，**每完成 1 个子任务实时精准关闭其对应标签页**，终态或需人工授权时一次性唤醒。
4. **Ego 浏览器独占 + 后台最小化防弹窗**
   - [`scripts/start-ego-cdp.ps1`](scripts/start-ego-cdp.ps1)：严格仅用 Ego 浏览器 + 独立调试 Profile，内置 `--disable-features=Translate --lang=en-US`（防自动翻译破坏 `Task` 检测）、防后台休眠参数与 Win32 `SW_MINIMIZE` 自动收起，派单与 `Page.bringToFront` 不弹窗、不抢键盘焦点。
5. **Windows 实战避坑沉淀**
   - [`examples/allowlist.windows.toml`](examples/allowlist.windows.toml)：直调 `node` / `py` 绕开 `.cmd/.bat` 与 WindowsApps 占位符限制，提供无参全仓验收 `py_check`（杜绝 `py_compile` 空参把整批打成 `needs_input`），开启 `read_image` 视觉直审与 `45s` 超时预算。
   - 持久化外置配置建议（`%LOCALAPPDATA%\gemlatch-keys\`），彻底避免 Windows 清理 `%TEMP%` 删掉 `allowlist.toml` 与 `.runtime\3006` 引发 `HTTP 403 / os error 2 & 3`。
   - 纯网页端零本地消耗模式：支持通过 `@gemlatch-lead`（Web Lead Mode）在日常 Ego 窗口直接总控调度最多 4 路 Worker。
6. **双号独立 Profile 无感秒切**
   - [`scripts/switch-ego-account.ps1`](scripts/switch-ego-account.ps1) / [`scripts/switch-ego-account.vbs`](scripts/switch-ego-account.vbs)：A 号额度用完时 3 秒切到 B 号独立调试 Profile（`gemlatch-ego-profile` ↔ `gemlatch-ego-profile-2`），带活跃任务安全守卫、不碰日常 Ego、不重启网关与隧道，并自动持久化供下次开机沿用；彻底规避 Google `/u/0/` vs `/u/1/` 多号串号与大小写匹配陷阱。

---

## 目录结构

```text
yf-gemini-calling/
├── SKILL.md                               # 精炼主技能入口（Antigravity 按需加载）
├── references/
│   ├── swarm-and-cli.md                   # 自主 Swarm Manifest 模板、零轮次等待、单会话、@gemlatch-lead 与退出码表
│   └── ops-and-troubleshooting.md         # 完整部署指南、Windows 验收预设与实测高频排错手册
├── scripts/
│   ├── mcp-stdio-bridge.mjs               # 零明文密钥回环桥（batch_wait 85s 智能长等 + 终态按 target_id 自动关页）
│   ├── wait-batch.ps1                     # 零本地轮次批次等待 + 逐子任务实时精准关页
│   ├── start-ego-cdp.ps1                  # Ego 独占 CDP 启动（防翻译 + 防休眠 + 自动最小化）
│   ├── switch-ego-account.ps1             # 双号独立 Profile 一键秒切（活跃任务守卫 + 持久化）
│   ├── switch-ego-account.vbs             # 无黑框静默桌面切号入口
│   └── autostart-delegate.ps1             # Windows 静默开机自启 + 重试 + 记住当前账号 + 标签页清理
└── examples/
    ├── allowlist.windows.toml             # Windows 原生 Node/TS/Python 验收预设模板
    └── rules/
        ├── ego-browser-only.md            # Ego 独占 + 强制 Task + Neon/Helium 分工常驻规则
        └── gemlatch-delegation.md         # 精简省额 + 自主 Swarm 常驻规则
```

---

## 5 分钟快速上手（Windows）

1. **安装上游组件**
   - 从 [DicSeek/gemlatch Releases](https://github.com/DicSeek/gemlatch/releases/latest) 下载 `gemlatch-v0.8.2+-windows-x86_64.zip`（校验 `SHA256SUMS.txt`）解压到 `<GEMLATCH_HOME>`。
   - 下载最新版 `ngrok`（`v3.39+`）放到 `<GEMLATCH_HOME>\ngrok.exe`，配置个人 authtoken 与免费静态域名。
   - 安装 [Git for Windows](https://git-scm.com/download/win) 并加入系统 `PATH`（解锁 Swarm `--isolate` 并发写）。
2. **安装本技能与配套脚本**
   - 将本仓库的 `SKILL.md` 和 `references/` 复制到 `~/.gemini/config/skills/yf-gemini-calling/`。
   - 将 `scripts/` 中的配套脚本复制到 `<GEMLATCH_HOME>\scripts\`，参考 `examples/allowlist.windows.toml` 配置 `<GEMLATCH_HOME>\allowlist.toml`。
   - 将 `examples/rules/*.md` 按需复制到 `~/.gemini/config/rules/`（替换其中的 `<GEMLATCH_HOME>` 路径）。
3. **接入本机 MCP（零明文密钥）**
   在 `~/.gemini/config/mcp_config.json` 中注册回环桥：
   ```json
   {
     "mcpServers": {
       "gemlatch": {
         "command": "node",
         "args": ["<GEMLATCH_HOME>\\scripts\\mcp-stdio-bridge.mjs"],
         "trust": true
       }
     }
   }
   ```
4. **启动与 DevMode 注册**
   - 外部运行 `autostart-delegate.ps1`（或自建桌面快捷方式）拉起网关、`ngrok` 与最小化 Ego `9222`。
   - 在 Ego 中登录 Google 账号（账号语言设为 **English (United States)**），打开 `https://gemini.google.com/devmode` 注册 Worker App（`gemlatch`）与可选 Web Lead App（`gemlatch-lead`）。
   - 执行 `gemlatch.exe doctor --cdp-port 9222` 确认全部 `[PASS]`，新开 Antigravity 对话即可生效。

详细排错与进阶用法见 [SKILL.md](SKILL.md)、[references/swarm-and-cli.md](references/swarm-and-cli.md) 与 [references/ops-and-troubleshooting.md](references/ops-and-troubleshooting.md)。

---

## 安全边界声明

- 本仓库**不含任何密钥、Token、私密 URL 或第三方可执行二进制**。
- 严格禁止绕过或自动点击 Google 的 `Allow / Deny` 授权卡片、登录页或验证码；所有权限确认必须由用户本人操作。
- 禁止读取、打印或提交 `secret.key`、`lead.key`、`current-mcp-url.txt`、`current-lead-mcp-url.txt` 或 `ngrok.yml`。

## 致谢

底层 MCP 网关与 CDP 委派引擎基于开源项目 [DicSeek/gemlatch](https://github.com/DicSeek/gemlatch)。

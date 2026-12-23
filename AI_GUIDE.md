# AI_GUIDE — Glance (`CodexTouchBar`)

## 1. 项目背景与关键文件

- **定位**：原生 macOS Swift/AppKit Touch Bar 状态与剩余额度伴侣应用（原名 `CodexTouchBar`，0.2.8 更名为 `Glance.app`，Bundle ID `com.whitney.CodexTouchBar` 与可执行文件名保持不变以兼容权限与配置）。支持 **Codex**、**Claude Desktop / Claude Code** 与 **Antigravity** 三端自动跟随前台切换。
- **源码策略**：注册于 `vibecoding-development`（项目 ID：`codex-touch-bar`，仓库 `ORDOABCHAOWT/Glance`，`ephemeral` 临时检出工作树，安装路径 `/Applications/Glance.app`）。
- **关键文件**：
  - `Sources/TouchBarPrivateBridge/TouchBarPrivateBridge.m`：动态解析 Touch Bar / MediaRemote 私有符号，以及只读查询 `~/.codex` SQLite（`sqlite/codex.db`、`logs_<N>.sqlite`、`state_<N>.sqlite`）获取 Codex 活跃任务与紧凑显示标题。
  - `Sources/CodexTouchBar/CodexActivityMonitor.swift` & `StatusStore.swift`：1 秒级 Codex 任务合并、标题优先级决策与活跃回合起止联动通知。
  - `Sources/CodexTouchBar/CodexAppServerClient.swift`：通过官方 `codex app-server --stdio` 读取 5h/周剩余额度与线程显式名称，具备配置超时重连、二进制热更新检测（Sparkle 更新后自动重启子进程）及睡眠唤醒重连机制。
  - `Sources/CodexTouchBar/HookConfiguration.swift` & `Sources/CodexTouchBarCore/HookPacketParser.swift`：`~/.codex/config.toml` 状态连接配置块安装与安全卸载（保护意外插入标记块内的其他 TOML 表）。
  - `Sources/CodexTouchBar/ClaudeStore.swift` & `AntigravityStore.swift`：Claude 与 Antigravity 额度刷新与状态管理。
  - `Sources/CodexTouchBarCoreChecks/main.swift` & `scripts/verify_project.sh`：核心单测与隐私静态红线校验。

## 2. 当前进展与下一步

- **当前版本（0.3.4 / build 27，2026-12-23）**：
  - 修复 Codex 任务只显示 `"Codex 任务"`：优先读取新版 `~/.codex/sqlite/codex.db` 的 `local_thread_catalog.display_title`（兼容回退旧版 `sqlite/codex-dev.db` 与 `state_<N>.sqlite` 的显式 `threads.name`，再回退有意义的工作区目录名），并修复 `StatusStore.updateDetectedTasks` 每轮用占位标题覆盖已有真实标题的问题。
  - 修复 Codex 活跃任务起止延迟：结合 `sqlite/codex.db` 的 `active_chat_turns`（含精确毫秒级起始时间 `observed_at_ms`）与 `logs_<N>.sqlite` 退出日志标记，轮询间隔缩短至 1 秒，桌面回合结束后数秒内即可下屏，且长思考回合不会中途消失。
  - 修复额度连接卡死与更新滞后：`CodexAppServerClient` 在 `account/rateLimits/read` 遇到配置超时/连接错误或检测到 ChatGPT.app / Codex.app 二进制 inode 更新时自动销毁旧子进程并指数退避重连；新增切回前台（>=8 秒即刷，前台 20 秒轮询）、任务开始/结束联动刷新（回合结束 2.5 秒后追刷一次扣费）以及系统睡眠唤醒后 3 秒重连刷新（同步补齐 `ClaudeStore` 唤醒刷新）。
  - 加固 `HookConfiguration.removingOwnedBlock`：若外部工具在起止注释标记之间追加了 `[mcp_servers.*]` 等无关 TOML 段，卸载或重装钩子时完整保留无关段。
- **下一步**：
  - 如需将 0.3.4 提交并推送到 `ORDOABCHAOWT/Glance` 及清理临时工作树，获 Whitney 授权后执行 `vibecoding_harness.py publish` 与 `cleanup`。

## 3. Whitney 偏好与 DO / DON'T 红线

- **DO**：
  - 保持纯原生 Swift/AppKit，零第三方运行时依赖，不落盘任何任务标题、提示词、路径、模型名或凭证。
  - 本地构建替换 `/Applications/Glance.app` 时始终传入 `CODESIGN_IDENTITY="Whitney Local Code Signing"`，保持固定证书签名（designated requirement 不变），避免 macOS 辅助功能（Accessibility）授权失效。
  - 面向用户的状态提示与错误文案统一用自然简洁的中文，不把英文底层 RPC 报错直接暴露在提示气泡或预览面板上。
- **DON'T**：
  - **严禁**读取或拼接 `threads.title`、`threads.preview`、`threads.first_user_message` 或日志正文作为 Touch Bar 标签（`scripts/verify_project.sh` 有强制静态扫描拦截）。
  - **严禁**绕过或篡改 Codex `config.toml` 中的 `[hooks.state]` `trusted_hash`，也严禁触碰由 WhitneyHarness 管理的 `~/.codex/hooks.json` 软链接。
  - **严禁**提交 `.build/` 或 `dist/`，或修改 `scripts/clt-swift-env.sh`（CI 校验 SHA-256）。

## 4. 经验沉淀与避坑

- **Codex 本地数据库演进**：Codex 桌面正式版将 `local_thread_catalog` 放在 `~/.codex/sqlite/codex.db`（旧开发版 `codex-dev.db` 已停更），且主目录 `logs_<N>.sqlite`、`state_<N>.sqlite` 版本号会随 schema 升级递增，需动态选取最新编号文件。
- **预热空线程干扰**：Codex 桌面端打开新对话输入框时会通过 `startup_prewarm` 预建 `tokens_used = 0` 的空线程并写入 `codex_skills_extension::step_state` 日志；活动查询只能匹配真实回合执行 target（如 `stream_events_utils`、`session::turn`、`tools::parallel`）与 `active_chat_turns`，否则会把空白预热线程误显示为运行中任务。
- **Sparkle 自动更新孤儿进程**：ChatGPT.app 通过 Sparkle 后台静默升级后，原先由 Glance 拉起的 `codex app-server --stdio` 仍运行在 `~/Library/Caches/.../Sparkle/...` 旧 inode 上，可能因云端配置加载超时进入永久报错态；必须校验磁盘可执行文件 inode 并在连续 RPC 错误时主动重启子进程。

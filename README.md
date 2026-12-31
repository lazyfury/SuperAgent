# Super Agent

原生 macOS 菜单栏小工具集合：**Super Agent** 是宿主外壳，**Keep Awake** 是其中一个工具（手动/定时保持唤醒，或在 AI Agent 工作时自动保持唤醒），另内置 **Human Help**（通过 MCP `ask_human` 让 AI Agent 请人类点击/验证，并在目标位置显示引导悬浮窗）、**Agent Integrations** 管理各 AI Agent 的 hooks，以及两个独立工具：**Screen Capture（截图）**（列出窗口/屏幕信息，按屏幕、窗口或区域保存分档 JPEG/PNG 截图）与 **OCR**（用 macOS Vision 读取屏幕/窗口/区域文字，默认纯文本、按需返回坐标框）。另有不依赖 App 的图片缩放工具（CLI `superagent image resize` / MCP `image_resize`）。原先的 **Browser Control（浏览器控制）** 与 **Mac Control（点击/输入/AX/窗口操作）** 已移除，需要时请直接使用开源替代工具，见 [docs/open-source-tools.md](./docs/open-source-tools.md)。Swift 6 + SwiftUI + AppKit，无第三方依赖，无 Xcode 也可构建（仅需 Command Line Tools）。

- 产品设计文档：[docs/DESIGN.md](./docs/DESIGN.md)
- AI Agent Hook 调研与设计：[docs/AGENT-HOOKS.md](./docs/AGENT-HOOKS.md)
- 浏览器控制 / 电脑控制开源替代工具直接用指南：[docs/open-source-tools.md](./docs/open-source-tools.md)

## 多工具架构

```
菜单栏图标 ── 左键 Popover（App 头部 + 工具切换 + 当前工具面板）
          ── 右键菜单（打开主窗口 / 隐藏图标 / 设置… / 退出）
主窗口（侧边栏：工具列表 + 状态圆点 | 右侧：当前工具详情）
设置窗口（侧边栏：通用 / 各工具设置 / 关于）
```

- **ToolKit 外壳协议**：`HelperTool`（id、名称、SF Symbol、简介、`ToolStatusSummary`、`menuBarTitle`、`popoverSize`、三个视图工厂 `makePopoverPanel/makeMainView/makeSettingsView`、`start/stop`）；`ToolRegistry` 按顺序持有工具；`ToolSelection`（`@Observable`）让 Popover、主窗口侧边栏与 `superagent://tool?id=…` 共享当前选中工具。
- **当前内置工具**：
  - `keep-awake`（Keep Awake）：状态卡/模式/时长/倒计时、电量保护、通知、AI Agent 自动保持（租约列表）；消费 `--tool keep-awake` 的 hook 事件。
  - `human`（Human Help）：接收 `op: human`（agent 通过 MCP `ask_human` 或 CLI `superagent human ask` 请求），在目标屏幕位置显示引导悬浮卡片与高亮圈，等待人类点击「完成/取消」，并把结果（含可选备注）返回给 Agent；主窗口显示当前请求与历史。
  - `agents`（Agent Integrations）：检测本机 Codex CLI / pi / OpenCode / Claude Code，安装/卸载/重装 hooks 与 MCP 配置（`superagent mcp`），App 启动时自动修复指向旧位置的集成路径，展示 Hook 通道（socket/CLI 路径、监听状态）。
  - `screen-capture`（Screen Capture）：`permissions` / `list_windows` / `screen_info`、ScreenCaptureKit 截图（`capture_screen` / `capture_window` / `capture_region`，默认长边 1280px JPEG q0.8，可指定 `full/l/m/s/xs` 档位或 `max_edge`）；消费 `op: "capture"` 的 IPC 请求。
  - `ocr`（OCR）：系统 Vision OCR（`ocr_screen` / `ocr_window` / `ocr_region`），默认只返回纯文本、按需 `boxes=true` 返回屏幕点坐标框，不保存图片；消费 `op: "ocr"` 的 IPC 请求。
  - `world-feed`（World Feed / 世界对话）：接收 `op: "world-feed"` 的 Agent 进度播报，在屏幕左下角 Dock 旁以紧凑的单行文本（类游戏世界频道）展示（无边框、直角、高透明背景；纯展示、点击穿透、不抢焦点，新消息从底部弹出、旧消息向上推并自动过期）；主窗口历史页支持按 Agent / 类型 / 关键字筛选与清空，设置页可开关悬浮窗、调整停留时长与同屏条数。
- **Hook 路由**：`IntegrationKit` 只管 socket；`IPCRequest.tool` 指定目标工具，`AgentIntegrationService.registerHandler(toolID:handler:)` 把 `event` / `human` 请求分发给实现 `AgentHookHandling` 的工具（未指定 tool 的旧事件默认走 `keep-awake`，`op == human` 默认走 `human`）。
- **新增工具** = 新建模块实现 `HelperTool`（需要 hook 事件再实现 `AgentHookHandling`）→ 在 `Sources/SuperAgentApp/AppEnvironment.swift` 里构造并加入 `ToolRegistry` + 注册 handler。外壳（Popover 切换、主窗口侧边栏、设置侧边栏、菜单栏状态）自动生效，无需改动 shell 代码。
- **应用级服务**：`AppCore`（Keep Awake 领域模型、Human Help 请求/状态模型、`AwakeCoordinator`、Screen/OCR 请求模型、设置存储、L10n、`AppInfo`、`ImageTranscoder`）、`PowerKit`（IOKit 断言/电源/通知/登录项）、`AgentHookKit`（IPC、CLI 协议、进程探测、hook 安装器、`HumanHelpClient`、`ScreenClient`、MCP 协议处理与配置安装器）、`IntegrationKit`（UNIX socket 服务与路由）、`KeepAwakeFeature`、`HumanFeature`、`AgentsFeature`、`ScreenFeature`、`SuperAgentApp`（外壳 UI + 组合根）。

## 功能

- 菜单栏常驻（无 Dock 图标）：左键 Popover（带工具切换），右键菜单；可在设置/右键菜单/主窗口里**隐藏菜单栏图标**（App 继续后台运行，用 `superagent settings` 或 `superagent://settings` 恢复）
- **主窗口**：双击 App 图标（Dock/Finder/Launchpad）或 `superagent main` 打开 — 左侧工具列表（工具名 + 运行状态 + 活跃圆点），右侧工具详情
- **单实例与静默启动**：重复启动不会出现第二个实例/第二个菜单栏图标，会唤起已有实例的主窗口（但静默的工具拉起不会唤起窗口）；登录项启动、URL 启动与 CLI/MCP/Hook 自动拉起（`--background`）默认不弹出主窗口，可在 设置 → 通用 里用「开机时静默启动」「运行工具时静默启动」分别开关
- **设置窗口**：侧边栏布局 — 通用（登录启动、开机时静默启动、运行工具时静默启动、隐藏菜单栏图标）/ 保持唤醒 / Agent 集成 / 关于
- **Keep Awake**：屏幕常亮 / 仅后台运行两种模式；无限 / 15m / 30m / 1h / 2h / 自定义时长；倒计时显示在菜单栏；电量保护（默认 20%，接电/回血自动恢复）；自动停止通知
- **Human Help（人工协助 · MCP）**：AI Agent 在需要人点击测试/确认时调用 MCP 工具 `ask_human`（或 CLI `superagent human ask`），传入具体指令、可选步骤列表和屏幕坐标；App 在目标位置旁弹出不抢焦点的悬浮引导卡片（标题、来自哪个 Agent、指令、编号步骤、可选备注输入框、完成/取消按钮），同时在目标点/区域画出脉冲高亮圈；等待人类确认后把 `completed / cancelled / timedOut` 与备注返回给 Agent；多个请求排队，主窗口可查看当前请求与历史
- **Agent 集成**：Codex CLI / pi / OpenCode v2 已真机验证（Claude Code 适配器已写、本机未安装）；AI Agent 工作时自动保持唤醒，结束/崩溃/等待输入自动释放。hooks 与 MCP 配置均可在「Agent 集成」中一键安装到全部已检测 Agent；移动 App 后启动时会自动修复过期的 CLI 路径
- **World Feed（世界对话 / 进度播报）**：Agent 在长任务中通过 MCP 工具 `report_progress`（或 CLI `superagent report`）在每个完整阶段结束时推送一条进度消息；左下角的紧凑文本悬浮窗（固定主屏左下角 Dock 旁空白处、宽约 304pt、跨 Space/全屏可见、点击穿透、不抢焦点、无声音）以单行文本 `Agent 消息 [百分比]` 从底部弹出新消息并把旧消息向上顶，默认每条停留 20 秒、同屏最多 3 条，`progress` 显示百分比、`kind` 以状态色点区分为 info/progress/success/warning/error；无边框、直角、背景高透明（黑色条 opacity 约 0.26–0.40，文字带轻阴影）。悬浮窗纯展示，无法回复；历史消息保留在主窗口「世界对话」工具页，可按 Agent、类型、关键字筛选或清空，记录持久化到 `~/Library/Application Support/SuperAgent/world-feed.json`（0600，最多 100 条）。设置页可关闭悬浮窗（历史仍记录）、调整默认停留时长（3–120s）与同屏条数（1–6）。
- **Screen Capture（截图）**：Agent 可通过 MCP / CLI 列出窗口（id/标题/坐标/层级）、显示器信息（坐标、缩放、光标、前台应用）；按窗口 id 截图（被遮挡也可截、最小化窗口会提示先恢复）、按屏幕点区域截图或整屏截图——默认 **JPEG q0.8 + tier `m`（长边 1280px）**，可选 `full`(原图)/`l`(1600)/`s`(1024)/`xs`(800) 或 `max_edge`，结果带 `pixel_to_point` 供图片像素坐标换算屏幕点；内核会缓存 1s 内的 `SCShareableContent` 减少枚举开销；截图存到 `~/Library/Application Support/SuperAgent/captures/`（`.jpg`/`.png`，自动清理 24h 前文件、最多保留 500 张）
- **OCR（文字识别）**：`ocr_screen` / `ocr_window` / `ocr_region` 使用 macOS Vision（`zh-Hans` + `en-US`），默认只返回纯文本、不写图片，按 `max_chars` 截断（默认 6000，可调 200–50000）；`boxes=true` 才附带屏幕点行坐标框；默认过滤低置信度噪声；应用进程内热身后 `accurate` 约 1s、`fast` 约 0.1–0.5s
- **区域划选与重复对比**：主窗口的 Screen Capture / OCR 工具提供「划选区域…」按钮，弹出全屏遮罩拖拽选择区域（Esc 取消，支持多屏），完成后立即截图/OCR 并记住该区域；「上次区域」按钮可一键在完全相同的位置重复截图/OCR。Agent 可调用 MCP `pick_region`（或 `superagent capture pick`）让人类划选并返回 `x/y/width/height` 复用。`capture_sequence`（`superagent capture sequence`）在同一区域连续截图 N 次并合成一张对比图：`diff` 模式按行输出 `[基准 | 当前 | 差异热力图]` 并给出变化像素比例与包围盒，`grid` 模式平铺所有截图；`compare_images`（`superagent image compare`）可对任意已有图片做同样的 grid/diff 合成（纯本地，不需要 App）
- **独立图片缩放**：MCP `image_resize` / CLI `superagent image resize`（不依赖 App/IPC），默认 tier `m` + JPEG q0.8，支持 `tier`/`max_edge`/`format jpeg|png`/`quality`/`out`
- **已移除：浏览器控制 / 电脑控制**：不再内置 `browser_*`、`click`、`type_text`、`press_key`、`ax_*`、窗口聚焦/移动/最小化等工具；需要时请直接用开源替代（`chrome-devtools-mcp`、`playwright-mcp`、`hangwin/mcp-chrome`、`agent-desktop`、`Peekaboo`、`macos-automator-mcp` 等），接入示例与对照见 [docs/open-source-tools.md](./docs/open-source-tools.md)
- 中英文（跟随系统）；配置从 Agent Helper v2.x（`com.suke.agenthelper`）与 KeepAwake ≤ 1.x（`com.suke.keepawake`）自动迁移
- **pi 扩展的 bash 输出保护**：`superagent.ts` 的 `tool_result` hook 会把超过 8000 字符的 bash 输出保留头尾（5500+1200 字符）并省略中间，完整内容保存到 `~/.pi/agent/tool-output/`（最多保留 200 个文件），避免超长命令输出长期占用上下文

## 构建 / 运行 / 测试

```bash
# 跑全部单元测试（156 项，Swift Testing）
./Scripts/test.sh

# 生成 App 图标（仅需在更换图标时运行）
swift Scripts/make-icon.swift

# 构建 dist/SuperAgent.app（release，ad-hoc 签名；同时清理旧的 dist/KeepAwake.app）
./Scripts/bundle.sh

# 构建并启动
./Scripts/run.sh
```

可选环境变量：`MARKETING_VERSION`、`BUILD_NUMBER`、`UNIVERSAL=1`（arm64+x86_64）、`CODE_SIGN_IDENTITY="Developer ID Application: ..."`（加 hardened runtime）。

说明：本机仅安装 Command Line Tools，没有 Xcode。`Scripts/test.sh` 会为 Swift Testing 框架补上 `-F` 与 `-rpath`；打包不依赖 `.xcodeproj`/`actool`。

## AI Agent 集成

### 安装

```bash
CLI="$(pwd)/dist/SuperAgent.app/Contents/MacOS/superagent"
"$CLI" hooks install --all        # 安装检测到的所有 agent（keep-awake 工具的事件订阅）
"$CLI" hooks status               # 查看状态（加 --json 供脚本使用）
"$CLI" hooks uninstall --all      # 卸载
```

也可以在「设置 → Agent 集成」或主窗口侧边栏的「Agent 集成」工具里安装/卸载/重装。Hook 里写的是 CLI 的绝对路径；**移动 App 后请点一次「重新安装」**（或重跑上面的命令）——集成页会检测到旧路径并提示重新安装。安装器会自动清理 KeepAwake ≤ 1.x 的旧命令/旧扩展文件（`keepawake.ts`），并保留其它已有 hook（如 rex 的 `SessionStart`）。

| Agent | 方式 | 文件 | 生效 |
|---|---|---|---|
| **Codex CLI** | 合并 hooks（`UserPromptSubmit` / `PreToolUse` / `PostToolUse` / `Stop` / `SessionEnd` / `Interrupt`），命令为 `… superagent hook --tool keep-awake --agent codex --event <Event>` | `~/.codex/hooks.json` | **下次启动 Codex 如提示 `Hooks need review`，选择 Trust**（安装器不伪造 `trusted_hash`） |
| **pi** | TypeScript extension（`agent_start` → 保持，`agent_settled` / `session_shutdown` → 释放，`tool_execution_start/end` → 刷新，传 `process.pid`） | `~/.pi/agent/extensions/superagent.ts` | `/reload` 或重启 pi |
| **OpenCode v2** | 单文件 server 插件：订阅事件总线 `session.execution.started/succeeded/failed/interrupted`、`session.step.started`、`session.tool.called`、`session.retry.scheduled`；按 `event.id` 去重 | `~/.config/opencode/plugins/superagent.ts` | `opencode reload` 或重启 OpenCode |
| **Claude Code** | 合并 `~/.claude/settings.json` 的 `hooks` | `~/.claude/settings.json` | 适配器已写并单测；本机未安装，未真机验证 |

### 工作方式

```
Agent hook ──stdin JSON──▶ superagent CLI ──UNIX socket──▶ SuperAgentApp
                                                             ├─ AgentIntegrationService（按 --tool 路由）
                                                             │    └─ keep-awake → KeepAwakeTool（AgentHookHandling）
                                                             │         └─ AgentLeaseStore（agent:session 计数）
                                                             │         └─ 进程祖先探测+pid 存活 / TTL(30m) / 硬上限(12h)
                                                             │         └─ AwakeCoordinator（手动 ∪ 租约 → 1 个断言）
                                                             └─ agents ↔ AgentIntegrationsController（安装/状态）
```

- **+ 会话**：多个 Codex 窗口 / 多 Agent 并行时各自持有租约，最后一个结束才释放。
- **兜底**（不假设 hook 成对）：`kill -9`/崩溃后每秒检查 pid + start time，≤ 2s 释放；拿不到 pid（daemon/远程会话）时用空闲 TTL（默认 30 分钟）；pid 存活但长时间无事件按 `max(2×TTL, 10 分钟)` 宽松上限；总时长超过 12h 强制释放并通知。
- **快捷控制**：Popover / 主窗口里手动关闭会暂停到下一个 agent `begin` 事件；电量保护同样作用于 agent 租约。
- **不阻塞 agent**：CLI 300ms 超时、永远 `exit 0`、不写 stdout；App 未运行时 `begin` 类事件会尝试 `open -g … --args --background` 限频拉起 App 后重试；失败即丢弃。
- **事件→动作映射**放在 App 的 `AgentHookKit.AgentEventRules` 里按 agent 定义（`begin` / `refresh` / `end` / `ignore`），改规则不用改用户配置。
- **URL scheme**（注册 `superagent://` 与旧 `keepawake://`）：`superagent://hook?tool=keep-awake&agent=codex&event=…&session=…` 备选传输；`superagent://main`、`superagent://settings`、`superagent://icon?show=1|0`、`superagent://tool?id=agents`。

### 人类协助（Human Help / MCP）

AI Agent 需要人帮忙点击、验证或测试界面时使用 MCP 工具 **`ask_human`**（`superagent mcp` 是一个本地 stdio MCP server）：

```json
{
  "name": "ask_human",
  "arguments": {
    "title": "Click test",
    "message": "请点击设置窗口里的「继续」按钮，确认是否弹出成功提示。",
    "steps": ["打开设置窗口", "点击「继续」", "告诉我是否出现提示"],
    "x": 640, "y": 360, "width": 120, "height": 44,
    "timeout_seconds": 900
  }
}
```

- `x` / `y`（可选 `width` / `height`）是**主显示器、左上角原点、单位屏幕点**的坐标；Retina 截图像素坐标请除以 2。只传 `x`/`y` 显示点高亮圈，同时传宽高则高亮目标区域。不传坐标时卡片居中显示。
- Super Agent 在目标旁边显示悬浮引导卡片 + 目标高亮圈；人类可填写可选备注后点「完成」或「取消」。返回 JSON：`{"status":"completed|cancelled|timedOut","request_id":"…","human_note":"…"}`。默认超时 15 分钟（`timeout_seconds` 范围 3–7200）。
- 多个请求会排队；App 未运行时 CLI/ MCP server 会以 `--background` 拉起 App。主窗口的「人工协助」工具展示当前请求与最近历史。
- 新请求成为当前悬浮卡片时会同时发送系统通知并播放提示音（首次使用会请求通知权限），避免卡片在其他 Space/屏幕时被忽略。
- 卡片标题栏显示真实调用方：App 通过 socket 的 `LOCAL_PEERPID` 获取连接进程，若其由已知 Agent 进程（Codex/pi/OpenCode/Claude）启动则显示所属 Agent，否则显示连接进程名与 pid；同时保留调用方自报的 agent 名称作参考（显示为 `来自 <agent>（进程 <name>，pid N）`）。
- **一键安装到已检测的 Agent**（也可在「Agent 集成」主窗口逐项安装/卸载/修复）：

```bash
CLI="$(pwd)/dist/SuperAgent.app/Contents/MacOS/superagent"
"$CLI" mcp install --all        # 写入所有已检测 Agent 的用户级 MCP 配置
"$CLI" mcp status               # 查看配置状态（--json 供脚本使用）
"$CLI" mcp install --agent pi   # 或指定 codex / pi / opencode / claude-code
"$CLI" mcp uninstall --all
```

  各 Agent 写入位置与格式（合并已有配置，不覆盖其他 MCP server）：
  - **pi**：`~/.pi/agent/mcp.json` 的 `mcpServers.superagent`（`exposure: direct`、`timeout: 1800`）
  - **OpenCode v2**：`~/.config/opencode/opencode.json`（存在 `.jsonc` 时写 `.jsonc`）的 `mcp.servers.superagent`，`type: "local"`、`command: ["…/superagent","mcp"]`，并设置 `timeout.execution = 1800000` 以允许 `ask_human` 长时间等待；会移除旧版直接放在 `mcp.superagent` 的 V1 条目
  - **Codex CLI**：`~/.codex/config.toml` 的 `[mcp_servers.superagent]`，`command`、`args = ["mcp"]`、`startup_timeout_sec = 30`、`tool_timeout_sec = 1800`（覆盖该表，保留其他配置）
  - **Claude Code**：`~/.claude.json` 的 `mcpServers.superagent`，`{"type":"stdio","command":"…/superagent","args":["mcp"]}`（新建文件权限 0600，合并保留其余键）
  - 安装后按提示重载/重启对应 Agent。若 `SuperAgent.app` 被移动，App 启动时会自动重写带标记且路径过期的 hooks/MCP 配置。
- 也可以直接用 CLI 请求（阻塞直到人类回应，stdout 输出 JSON）：

```bash
superagent human ask --title "Click test" --message "请点击蓝色按钮" \
  --steps "看工具栏;点击蓝色按钮" --x 600 --y 300 --width 120 --height 40 --timeout 600
superagent human status --id <id>
superagent human cancel --id <id>
```

### 进度播报（World Feed / MCP）

`superagent mcp` 还提供 MCP 工具 **`report_progress`**，用于 Agent 向人类单向汇报长任务进度：

- **使用约定（已写入 MCP `instructions`）**：多步骤任务在每个**完整阶段/里程碑**结束时调用一次，任务完成时再发一条最终总结；不要在每次小工具调用或思考时刷屏。消息保持简短（做了什么 / 下一步），悬浮窗纯展示，人类不能在这里回复（需要交互请用 `ask_human`）。
- **参数**：`message`（必填，≤500 字符）、`title`（可选阶段/任务标题）、`session`（可选短会话/任务标签，≤32 字符，用于区分同一 Agent 的多个并发会话）、`progress`（0–100，显示进度条与百分比）、`kind`（`info` 默认 / `progress` / `success` / `warning` / `error`）、`ttl_seconds`（3–120s，缺省用 App 设置，默认 20s）、`agent`（可选显示名覆盖，默认取 MCP `clientInfo.name`）。
- **多会话区分**：每条消息显示 `agent·session`（例如 `opencode·k9x`、`pi·task-login`），悬浮窗中按发送者标签使用稳定的游戏风格名字颜色（同一会话颜色一致、不同会话/Agent 用不同颜色）；未显式传 `session` 时 MCP 会自动附加当前 MCP 进程的 3 位短标签作为兜底；`superagent report` 在 Agent 的 shell 中调用时会沿父进程链识别所属 Agent，并用其进程生成会话标签，也可用 `--session` 手动指定。主窗口「世界对话」页新增「会话」筛选，可按 Agent / 会话 / 类型 / 关键字筛选。
- 返回 JSON：`{"ok":true,"id":"…","agent":"…","session":"…","kind":"…","expires_at":…}`；App 未运行时 CLI/MCP 会以后台方式拉起（静默）。
- **CLI**：

```bash
superagent report "阶段 2 完成：MCP 工具已接入" --title "实现" --progress 60 --kind success --ttl 25 --session task-login
superagent report "全部测试通过，准备提交" --kind success --progress 100
```

- **悬浮窗**：固定在主屏左下角 Dock 旁的空白处，无边框、不激活、跨 Space 与全屏应用可见、鼠标完全穿透，不显示 Dock 图标；每行是无边框、直角的深色高透明条上的紧凑文本（状态色点 + Agent 名 + 单行消息 + 可选百分比），新消息在底部、旧消息向上推，无消息时自动隐藏。
- **历史与筛选**：主窗口「世界对话」页可按 Agent、会话（`agent·session`）、类型、关键字筛选历史（最多 100 条，持久化到 `world-feed.json`），支持清空；设置 → 世界对话可开关悬浮窗、设置默认停留时长（3–120s）与同屏最多条数（1–6）。

### 截图 / OCR / 图片缩放（独立工具）

同一个 `superagent mcp` stdio server 提供 `ask_human` 以及以下独立工具（注册过 `superagent mcp` 的 Agent 重载即可看到）：

- **Screen Capture**：`permissions`、`list_windows`、`screen_info`、`capture_screen`、`capture_window`、`capture_region`、`pick_region`、`capture_sequence`。`capture_*` 支持 `inline=true`，在文本结果之外附带 base64 内联图片内容块（`type: "image"`），方便多模态宿主直接查看截图；默认仍只返回文件路径。`pick_region` 弹出全屏遮罩等待人类拖拽划选区域并返回屏幕点坐标（约 120s 超时，不需要屏幕录制权限）；`capture_sequence` 对同一区域按 `count`（2–6）/`interval_ms`（0–5000）连续截图后用 `compare_images` 的引擎合成对比图（`mode=diff` 默认或 `grid`），一次调用即可完成「反复截图 → 合成一张图看不同」。
- **图片对比**：`compare_images`（纯本地）把 2–12 张图片合成一张对比图：`mode=grid` 带标签平铺；`mode=diff` 以第一张为基准逐张做像素级对比，每行输出 `[基准 | 当前 | 差异热力图]`，返回 `comparisons[]`（`changed_pixels`、`total_pixels`、`changed_ratio`、`bounding_box` 像素坐标，左上原点）。默认输出 `tier=l`(1600px) JPEG q0.85。
- **OCR**：`ocr_screen`、`ocr_window`、`ocr_region`
- **文本查找**：`find_text`（`query` 必填，可选 `window_id` 或 `x/y/width/height`、`level`、`case_sensitive`、`max_matches` 1–100）——内部执行带坐标框的 OCR 后只返回命中行及屏幕点坐标，适合定位按钮/标签，避免把整屏文字塞进上下文。
- **图片缩放**：`image_resize`（纯本地执行，不需要运行 App）
- **权限门控**：使用 `capture_*`/`ocr_*`/`find_text` 前先调用 `permissions`。当 `screen_recording=false` 或截图/OCR 返回权限错误时，MCP 会在当前会话暂时禁用这些工具（后续调用本地短路并返回 `error_code: permission_unavailable`、`disabled_tools`、`do_not_retry: true` 和 `guidance`），Agent 会被告知停止调用/重试；`list_windows`、`screen_info`、`ask_human`、`image_resize` 仍可用。用户授权后重新调用 `permissions` 得到 `true` 即恢复。
- **MCP 并发与取消**：`tools/call` 在独立任务中并发执行，`ask_human` 等待人类时不会阻塞 `tools/list` 或其他工具调用；收到 `notifications/cancelled` 或 stdin 关闭时会取消对应请求并撤回 App 端待处理卡片。

也可用 CLI（输出 JSON 到 stdout，成功 exit 0 / 失败 exit 1）：

```bash
superagent capture permissions
superagent capture list_windows [--app Chrome] [--title Docs] [--pid 123] [--all]
superagent capture screen_info
superagent capture screen [--display 1] [--tier m] [--format jpeg|png] [--quality 0.8]
superagent capture window --window-id 123 [--tier full|l|m|s|xs] [--max-edge 1280]
superagent capture region --x 100 --y 100 --width 400 --height 300 [--tier m]
superagent capture pick                    # 弹出遮罩由人划选区域，输出 JSON {x,y,width,height,display}
superagent capture sequence --x 100 --y 100 --width 400 --height 300 \
    [--count 3] [--interval-ms 500] [--mode diff|grid] [--out compare.jpg] \
    [--tier l] [--format jpeg|png] [--quality 0.85]

superagent ocr screen [--display 1] [--level accurate|fast] [--boxes] [--max-chars 6000]
superagent ocr window --window-id 123 [--level accurate|fast] [--boxes]
superagent ocr region --x 100 --y 100 --width 400 --height 300 [--level accurate|fast] [--boxes]

superagent find --text "Save" [--window-id 123 | --x 100 --y 100 --width 400 --height 300]
                  [--display 1] [--level accurate|fast] [--case-sensitive] [--max-matches 20]

superagent image resize input.png [--tier full|l|m|s|xs | --max-edge <px>] [--format jpeg|png] [--quality 0.1-1.0] [--out out.jpg]
superagent image compare a.jpg b.jpg [c.jpg ...] [--mode grid|diff] [--columns 1-6] \
    [--tier l] [--max-edge <px>] [--format jpeg|png] [--quality 0.85] [--out sheet.jpg]
```

- `capture_sequence` / `image compare` 输出的对比图 JSON 含 `path/width/height/bytes/mode`；diff 模式另有 `comparisons[]`（每张后续图相对基准图的 `changed_ratio` 与 `bounding_box`）。`grid` 模式可用 `--columns`/`columns` 控制列数。

`find` 输出 `{query,count,total_matches,truncated,matches:[{text,x,y,width,height}],line_count,ocr_truncated,...}`；`matches` 最多 `max_matches` 条，`total_matches` 为命中总数。

- 坐标统一为**主显示器左上角原点、单位屏幕点**（与 `CGWindowBounds` 一致）；`ocr_*` 返回的 bounding box 已是屏幕点。截图缩小后请用结果里的 `pixel_to_point`（`point = pixel * pixel_to_point`，或 `logical_width / width`），同时返回 `logical_width`/`logical_height`。区域截图只取交集最大的显示器并钳制到该屏。
- 截图走 **ScreenCaptureKit**（`SCScreenshotManager`）；被遮挡/不在屏上的窗口仍可截，最小化窗口需先恢复。默认按目标尺寸直接截屏（不先截全尺寸再缩放）并编码为 JPEG q0.8、tier `m`（长边 1280px）；可用 `tier=full|l|m|s|xs` 或 `max_edge` 覆盖，`format=png` 保留无损。结果返回 `path`、实际像素宽高、`format`、`tier`、`logical_width/height`、`pixel_to_point`、字节数与区域/窗口信息。
- **OCR** 使用 macOS Vision：识别语言 `zh-Hans` + `en-US`，默认 `level=accurate`，`level=fast` 约 0.25s 但小字准确率明显下降。结果按 `max_chars=6000`（可调 200–50000）在 App 服务端与 CLI/MCP 客户端双侧截断，超限时返回 `truncated: true` / `returned_lines`。默认过滤低置信度（<0.4）噪声后返回 `text`（换行拼接）、`line_count`、`level`、`frame`，不写入截图文件；传 `boxes=true` 才追加 `lines`（`text` 与整数化屏幕点 `x/y/width/height`）。
- **图片缩放**：`superagent image resize`（CLI）或 MCP `image_resize`，默认 tier `m` + JPEG q0.8，未指定输出路径时写到输入文件旁的 `<name>-<edge>.<ext>`，返回 `path/width/height/bytes/format/quality/tier`；仅支持 JPEG/PNG（macOS ImageIO 不支持写 WebP）。
- 权限：仅需 **屏幕录制**（Screen Recording）；截图工具与 OCR 工具各自在主窗口/设置页显示授权状态，提供「授权… / 设置…」按钮，也可用 `superagent capture permissions` 检查。不再需要辅助功能/事件发送权限。
- 截图文件：`~/Library/Application Support/SuperAgent/captures/`（目录 0700、文件 0600，`.jpg`/`.png`）。
- **隐私开关与审计日志**：设置 → 通用（或菜单栏右键）提供「允许 Agent 使用屏幕工具」开关，也可用 `superagent screen-tools pause|resume|status`。暂停后 Agent 发起的截图/OCR/`find_text` 请求会被拒绝并记录，但界面里人工点击的按钮仍可用。每次截图、OCR、`find_text` 与 Human Help 请求/结果都会追加到 `~/Library/Application Support/SuperAgent/audit.jsonl`（目录 0700、文件 0600、2MB 轮转），可用 `superagent audit tail [--limit 20]` 查看、`superagent audit path` 查看路径；审计不记录 Human Help 的指令正文，只记录 id/标题与状态。

### 浏览器控制与电脑控制（已移除，改用开源工具）

内置 Browser Control 与 Mac Control 已从代码和 MCP 工具中移除；App 不再提供浏览器扩展桥接/无头 Chrome/点击键盘输入/AX 操作。需要这些能力时请直接使用成熟开源项目：

- 网页搜索/读取/已登录 Chrome：`chrome-devtools-mcp`、`playwright-mcp`、`hangwin/mcp-chrome`
- macOS 桌面控制/截图+AX+OCR：`agent-desktop`、`Peekaboo`、`macos-automator-mcp`

直接的 `npx` / `npm` / `brew` 试跑命令、pi MCP 配置示例、能力对照与 TCC 权限注意事项见 **[docs/open-source-tools.md](./docs/open-source-tools.md)**。

### CLI 参考

```
superagent hook [--tool <id>] --agent <codex|pi|claude-code|opencode> --event <Event> [--pid N] [--session ID]
superagent hooks status [--json]
superagent hooks install   --agent <name> | --all
superagent hooks uninstall --agent <name> | --all
superagent ping
superagent main                          # 打开主窗口（已运行则唤起已有实例）
superagent settings                      # 打开设置窗口（隐藏图标后的恢复入口）
superagent menubar show|hide|status      # 显示/隐藏菜单栏图标，或查询状态
superagent human ask --message <text> [--title <text>] [--steps "a;b"]
                       [--x <pt> --y <pt> [--width <pt> --height <pt>]] [--timeout <seconds>]
superagent human status --id <id> | cancel --id <id>
superagent report <message> [--title <text>] [--progress 0-100]
                            [--kind info|progress|success|warning|error] [--ttl <3-120>] [--agent <name>] [--session <label>]
                                         # 推送一条进度播报到左下角世界对话悬浮窗
superagent capture <action> [options]   # Screen Capture: windows/screen_info/screenshots
superagent ocr <action> [options]       # Vision OCR: screen/window/region
superagent find --text <q> [options]    # OCR search returning only matching lines
superagent screen-tools status|pause|resume  # Pause/resume agent capture & OCR
superagent audit path|tail [--limit N]  # View the capture/OCR/human-help audit log
superagent image resize <input> [--tier ...] [--max-edge px] [--format jpeg|png] [--quality q] [--out path]
superagent image compare <img1> <img2> ... [--mode grid|diff] [--out path]
superagent capture pick                  # 划选区域（返回坐标）
superagent capture sequence --x/--y/--width/--height ...  # 同一区域重复截图并合成对比图
superagent mcp                           # 运行 MCP stdio server（ask_human + 截图/OCR/find_text/区域划选/对比/图片缩放）
superagent mcp status [--json]
superagent mcp install   --agent <codex|pi|opencode|claude-code> | --all
superagent mcp uninstall --agent <codex|pi|opencode|claude-code> | --all
superagent doctor
superagent version
```

调试：`KEEPAWAKE_DEBUG=1` 时 hook 事件会追加写入 `~/Library/Logs/SuperAgent-hook.log`；用 `pmset -g assertions | grep "Super Agent"` 查看断言；`superagent doctor` 检查 socket 与集成状态。

## 文件位置

| 内容 | 路径 |
|---|---|
| 构建产物 | `dist/SuperAgent.app`（`SuperAgentApp` 主程序 + 同 bundle 的 `superagent` CLI） |
| Socket | `~/Library/Application Support/SuperAgent/ipc.sock`（目录 0700、socket 0600；可用 `KEEPAWAKE_SOCKET` 覆盖） |
| 设置 | `UserDefaults`（`defaults read com.suke.superagent`，键前缀 `ka.`；首次启动从 `com.suke.keepawake` 迁移） |
| hook 调试日志（可选） | `~/Library/Logs/SuperAgent-hook.log` |
| pi MCP 配置（`mcp install --agent pi`） | `~/.pi/agent/mcp.json` |
| 截图输出（最多 500 张，24h 自动清理） | `~/Library/Application Support/SuperAgent/captures/` |
| 审计日志（JSONL，0600，2MB 轮转） | `~/Library/Application Support/SuperAgent/audit.jsonl` |
| 世界对话历史（JSON，0600，最多 100 条） | `~/Library/Application Support/SuperAgent/world-feed.json` |
| Codex hook 备份 | `~/.codex/hooks.json.keepawake-backup` |

## 项目结构

```
Sources/
├── AppCore/            领域层：AppInfo、L10n、Keep Awake 模型/AwakeCoordinator/AgentLeaseStore、HumanHelp 模型、SettingsStore、ImageTranscoder 图片缩放/编码工具、协议
├── ToolKit/            外壳协议：HelperTool、ToolRegistry、ToolSelection、ToolStatusSummary
├── PowerKit/           IOPMAssertionDriver、PowerSourceMonitor、LaunchAtLoginService、NotificationService
├── ScreenKit/          SystemScreenDriver、窗口/屏幕枚举、ScreenCaptureKit 截图（分档 JPEG/缓存）、Vision OCR
├── AgentHookKit/       IPC/NDJSON、SocketPath、HookClient、AppLauncher、HumanHelpClient、ScreenClient、
│                       MCP 协议处理（ask_human + 截图/OCR/图片缩放工具）与配置安装器、
│                       ProcessProbe、CLIPaths、AgentHookHandling、Hook 安装器
├── IntegrationKit/     AgentLeaseServer（UNIX socket）、AgentIntegrationService（ping/show/按 tool 路由）
├── KeepAwakeFeature/   KeepAwakeTool、AwakeController、AwakePanelView、KeepAwakeMainView、KeepAwakeSettingsView
├── HumanFeature/       HumanHelpTool、HumanHelpController、HumanHelpWindowController、HumanHelpViews、HumanHelpLayout
├── ScreenFeature/      CaptureTool、OCRTool、ScreenToolController、ScreenViews
├── AgentsFeature/      AgentsTool、AgentIntegrationsController、AgentsPopoverView、AgentsMainView
├── SuperAgentCLI/     可执行目标 superagent（main.swift、CLI.swift、MCPServer.swift）
└── SuperAgentApp/     AppKit 入口、AppDelegate、AppEnvironment（组合根）、ShellController、ShellViews、
                        StatusItemController、MainWindowController、
                        SettingsWindowController、WindowPlacement
Tests/                  AppCoreTests / AgentHookKitTests / IntegrationKitTests / KeepAwakeFeatureTests / HumanFeatureTests / ScreenFeatureTests
App/                    Info.plist、zh-Hans.lproj/Localizable.strings
Scripts/                bundle.sh、run.sh、test.sh、make-icon.swift
Artwork/                AppIcon.png（1024 源图）
docs/                   DESIGN.md、AGENT-HOOKS.md、open-source-tools.md
```

## 已知限制

- Keep Awake 只防「空闲睡眠」：合盖睡眠（尤其电池）、手动「睡眠」、低电量/热保护强制睡眠、Dark Wake 场景不受控；`PreventSystemSleep` 已被 Apple 废弃，不提供「强防睡眠」模式；若系统单独设置了更短的屏保启动时间，屏保仍可能启动。
- 断言不会点亮已熄灭的屏幕（开始时调用 `IOPMAssertionDeclareUserActivity` 尝试唤醒）。
- 当前未启用 App Sandbox（App 与 CLI 共享 socket 路径）；上架 App Store 需再评估。
- Codex 新 hook 需用户在 TUI 中 Trust；Claude Code 适配器未真机验证；OpenCode 插件依赖 v2.6.7 的 server 事件名（升级 OpenCode 后如事件改名需适配）；通知在 ad-hoc 签名下若未授权会静默丢弃。
- 登录项启动不弹主窗口依赖 `keyAELaunchedAsLogInItem` Apple Event 标志（标准机制，但未做真实注销登录测试）。
- 隐藏菜单栏图标后没有托盘入口：恢复请用 `superagent menubar show`、`open superagent://settings` 或运行 `superagent settings`。
- 截图 / OCR：本机实测单显示器（1280×832 pt @2x）下窗口/区域/整屏截图与 OCR 可用；多显示器区域截图/坐标映射未真机验证（区域会选交集最大的显示器并钳制）。最小化窗口不可截（会提示先恢复）。`superagent.app` 需要单独授予屏幕录制权限（ad-hoc 重签名后可能需重新授权）。OCR 使用 Vision `zh-Hans`+`en-US`，`accurate` 档应用进程内热身后约 1s，复杂密集小字可能漏识别/截断，需要视觉核验时配合小图；图片缩放仅支持 JPEG/PNG（ImageIO 不支持写 WebP，HEIC 编码慢故未提供）。
- 浏览器控制 / 电脑控制（点击、键盘、AX、浏览器扩展桥接/无头 Chrome）已移除；请使用 [docs/open-source-tools.md](./docs/open-source-tools.md) 中的开源工具，它们需要各自单独授予 TCC 权限。
- 未做通知点击跳转、全局热键、自动更新、公证/DMG。

## 开发约定

- 领域逻辑只改 `AppCore`，系统副作用走协议注入（单测全部用 Fake）。
- 新工具：实现 `HelperTool`（+ 可选 `AgentHookHandling`），在 `AppEnvironment` 注册到 `ToolRegistry`；`SuperAgentApp/ShellViews.swift` 里的 Popover/主窗口/设置界面会自动列出新工具。
- 修改 hook 事件映射只改 `AgentEventRules`，重新打包即可，无需用户重装 hook。
- 跑测试用 `./Scripts/test.sh`（不要直接 `swift test`，CLT 需要额外 framework 路径）。

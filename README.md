# Agent Helper

原生 macOS 菜单栏小工具集合：**Agent Helper** 是宿主外壳，**Keep Awake** 是其中一个工具（手动/定时保持唤醒，或在 AI Agent 工作时自动保持唤醒），另内置 **Human Help**（通过 MCP `ask_human` 让 AI Agent 请人类点击/验证，并在目标位置显示引导悬浮窗）、**Agent Integrations** 管理各 AI Agent 的 hooks，以及两个独立工具：**Screen Capture（截图）**（列出窗口/屏幕信息，按屏幕、窗口或区域保存分档 JPEG/PNG 截图）与 **OCR**（用 macOS Vision 读取屏幕/窗口/区域文字，默认纯文本、按需返回坐标框）。另有不依赖 App 的图片缩放工具（CLI `agenthelper image resize` / MCP `image_resize`）。原先的 **Browser Control（浏览器控制）** 与 **Mac Control（点击/输入/AX/窗口操作）** 已移除，需要时请直接使用开源替代工具，见 [docs/open-source-tools.md](./docs/open-source-tools.md)。Swift 6 + SwiftUI + AppKit，无第三方依赖，无 Xcode 也可构建（仅需 Command Line Tools）。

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

- **ToolKit 外壳协议**：`HelperTool`（id、名称、SF Symbol、简介、`ToolStatusSummary`、`menuBarTitle`、`popoverSize`、三个视图工厂 `makePopoverPanel/makeMainView/makeSettingsView`、`start/stop`）；`ToolRegistry` 按顺序持有工具；`ToolSelection`（`@Observable`）让 Popover、主窗口侧边栏与 `agenthelper://tool?id=…` 共享当前选中工具。
- **当前内置工具**：
  - `keep-awake`（Keep Awake）：状态卡/模式/时长/倒计时、电量保护、通知、AI Agent 自动保持（租约列表）；消费 `--tool keep-awake` 的 hook 事件。
  - `human`（Human Help）：接收 `op: human`（agent 通过 MCP `ask_human` 或 CLI `agenthelper human ask` 请求），在目标屏幕位置显示引导悬浮卡片与高亮圈，等待人类点击「完成/取消」，并把结果（含可选备注）返回给 Agent；主窗口显示当前请求与历史。
  - `agents`（Agent Integrations）：检测本机 Codex CLI / pi / OpenCode / Claude Code，安装/卸载/重装 hooks，展示 Hook 通道（socket/CLI 路径、监听状态）。
  - `screen-capture`（Screen Capture）：`permissions` / `list_windows` / `screen_info`、ScreenCaptureKit 截图（`capture_screen` / `capture_window` / `capture_region`，默认长边 1280px JPEG q0.8，可指定 `full/l/m/s/xs` 档位或 `max_edge`）；消费 `op: "capture"` 的 IPC 请求。
  - `ocr`（OCR）：系统 Vision OCR（`ocr_screen` / `ocr_window` / `ocr_region`），默认只返回纯文本、按需 `boxes=true` 返回屏幕点坐标框，不保存图片；消费 `op: "ocr"` 的 IPC 请求。
- **Hook 路由**：`IntegrationKit` 只管 socket；`IPCRequest.tool` 指定目标工具，`AgentIntegrationService.registerHandler(toolID:handler:)` 把 `event` / `human` 请求分发给实现 `AgentHookHandling` 的工具（未指定 tool 的旧事件默认走 `keep-awake`，`op == human` 默认走 `human`）。
- **新增工具** = 新建模块实现 `HelperTool`（需要 hook 事件再实现 `AgentHookHandling`）→ 在 `Sources/AgentHelperApp/AppEnvironment.swift` 里构造并加入 `ToolRegistry` + 注册 handler。外壳（Popover 切换、主窗口侧边栏、设置侧边栏、菜单栏状态）自动生效，无需改动 shell 代码。
- **应用级服务**：`AppCore`（Keep Awake 领域模型、Human Help 请求/状态模型、`AwakeCoordinator`、Screen/OCR 请求模型、设置存储、L10n、`AppInfo`、`ImageTranscoder`）、`PowerKit`（IOKit 断言/电源/通知/登录项）、`AgentHookKit`（IPC、CLI 协议、进程探测、hook 安装器、`HumanHelpClient`、`ScreenClient`、MCP 协议处理与配置安装器）、`IntegrationKit`（UNIX socket 服务与路由）、`KeepAwakeFeature`、`HumanFeature`、`AgentsFeature`、`ScreenFeature`、`AgentHelperApp`（外壳 UI + 组合根）。

## 功能

- 菜单栏常驻（无 Dock 图标）：左键 Popover（带工具切换），右键菜单；可在设置/右键菜单/主窗口里**隐藏菜单栏图标**（App 继续后台运行，用 `agenthelper settings` 或 `agenthelper://settings` 恢复）
- **主窗口**：双击 App 图标（Dock/Finder/Launchpad）或 `agenthelper main` 打开 — 左侧工具列表（工具名 + 运行状态 + 活跃圆点），右侧工具详情
- **状态悬浮窗**：桌面常驻的 **圆形 48pt 图标**（与 Dock 应用图标等大，无文字）装在 **Dock 风格的磨砂玻璃外容器**里（圆角 20pt、内边距 8pt、顶部高光+描边+阴影；2 个瓦片时整体 118×64pt）——AI Agent 工作时每个 Agent 一个圆形瓦片（pi 显示 π、Codex `</>`、OpenCode `{}`、Claude `✳`，右下角绿点=工作中），手动保持唤醒显示杯子瓦片+绿点，空闲显示 Agent Helper 图标+灰点，电量/会话暂停显示橙点；多瓦片横向排列。支持吸附屏幕左/右侧、停靠 Dock 左右空白处、自由拖动并自动吸附；点击瓦片打开主窗口。设置 → 状态悬浮窗、菜单栏右键复选、`agenthelper floating …` 控制显隐与位置
- **单实例与静默启动**：重复启动不会出现第二个实例/第二个菜单栏图标，会唤起已有实例的主窗口（但静默的工具拉起不会唤起窗口）；登录项启动、URL 启动与 CLI/MCP/Hook 自动拉起（`--background`）默认不弹出主窗口，可在 设置 → 通用 里用「开机时静默启动」「运行工具时静默启动」分别开关
- **设置窗口**：侧边栏布局 — 通用（登录启动、开机时静默启动、运行工具时静默启动、隐藏菜单栏图标）/ 状态悬浮窗（显隐、位置）/ 保持唤醒 / Agent 集成 / 关于
- **Keep Awake**：屏幕常亮 / 仅后台运行两种模式；无限 / 15m / 30m / 1h / 2h / 自定义时长；倒计时显示在菜单栏；电量保护（默认 20%，接电/回血自动恢复）；自动停止通知
- **Human Help（人工协助 · MCP）**：AI Agent 在需要人点击测试/确认时调用 MCP 工具 `ask_human`（或 CLI `agenthelper human ask`），传入具体指令、可选步骤列表和屏幕坐标；App 在目标位置旁弹出不抢焦点的悬浮引导卡片（标题、来自哪个 Agent、指令、编号步骤、可选备注输入框、完成/取消按钮），同时在目标点/区域画出脉冲高亮圈；等待人类确认后把 `completed / cancelled / timedOut` 与备注返回给 Agent；多个请求排队，主窗口可查看当前请求与历史
- **Agent 集成**：Codex CLI / pi / OpenCode v2 已真机验证（Claude Code 适配器已写、本机未安装）；AI Agent 工作时自动保持唤醒，结束/崩溃/等待输入自动释放
- **Screen Capture（截图）**：Agent 可通过 MCP / CLI 列出窗口（id/标题/坐标/层级）、显示器信息（坐标、缩放、光标、前台应用）；按窗口 id 截图（被遮挡也可截、最小化窗口会提示先恢复）、按屏幕点区域截图或整屏截图——默认 **JPEG q0.8 + tier `m`（长边 1280px）**，可选 `full`(原图)/`l`(1600)/`s`(1024)/`xs`(800) 或 `max_edge`，结果带 `pixel_to_point` 供图片像素坐标换算屏幕点；内核会缓存 1s 内的 `SCShareableContent` 减少枚举开销；截图存到 `~/Library/Application Support/AgentHelper/captures/`（`.jpg`/`.png`，自动清理 24h 前文件、最多保留 500 张）
- **OCR（文字识别）**：`ocr_screen` / `ocr_window` / `ocr_region` 使用 macOS Vision（`zh-Hans` + `en-US`），默认只返回纯文本、不写图片，按 `max_chars` 截断（默认 6000，可调 200–50000）；`boxes=true` 才附带屏幕点行坐标框；默认过滤低置信度噪声；应用进程内热身后 `accurate` 约 1s、`fast` 约 0.25s
- **独立图片缩放**：MCP `image_resize` / CLI `agenthelper image resize`（不依赖 App/IPC），默认 tier `m` + JPEG q0.8，支持 `tier`/`max_edge`/`format jpeg|png`/`quality`/`out`
- **已移除：浏览器控制 / 电脑控制**：不再内置 `browser_*`、`click`、`type_text`、`press_key`、`ax_*`、窗口聚焦/移动/最小化等工具；需要时请直接用开源替代（`chrome-devtools-mcp`、`playwright-mcp`、`hangwin/mcp-chrome`、`agent-desktop`、`Peekaboo`、`macos-automator-mcp` 等），接入示例与对照见 [docs/open-source-tools.md](./docs/open-source-tools.md)
- 中英文（跟随系统）；配置从 KeepAwake ≤ 1.x（`com.suke.keepawake`）自动迁移
- **pi 扩展的 bash 输出保护**：`agenthelper.ts` 的 `tool_result` hook 会把超过 8000 字符的 bash 输出保留头尾（5500+1200 字符）并省略中间，完整内容保存到 `~/.pi/agent/tool-output/`（最多保留 200 个文件），避免超长命令输出长期占用上下文

## 构建 / 运行 / 测试

```bash
# 跑全部单元测试（156 项，Swift Testing）
./Scripts/test.sh

# 生成 App 图标（仅需在更换图标时运行）
swift Scripts/make-icon.swift

# 构建 dist/AgentHelper.app（release，ad-hoc 签名；同时清理旧的 dist/KeepAwake.app）
./Scripts/bundle.sh

# 构建并启动
./Scripts/run.sh
```

可选环境变量：`MARKETING_VERSION`、`BUILD_NUMBER`、`UNIVERSAL=1`（arm64+x86_64）、`CODE_SIGN_IDENTITY="Developer ID Application: ..."`（加 hardened runtime）。

说明：本机仅安装 Command Line Tools，没有 Xcode。`Scripts/test.sh` 会为 Swift Testing 框架补上 `-F` 与 `-rpath`；打包不依赖 `.xcodeproj`/`actool`。

## AI Agent 集成

### 安装

```bash
CLI="$(pwd)/dist/AgentHelper.app/Contents/MacOS/agenthelper"
"$CLI" hooks install --all        # 安装检测到的所有 agent（keep-awake 工具的事件订阅）
"$CLI" hooks status               # 查看状态（加 --json 供脚本使用）
"$CLI" hooks uninstall --all      # 卸载
```

也可以在「设置 → Agent 集成」或主窗口侧边栏的「Agent 集成」工具里安装/卸载/重装。Hook 里写的是 CLI 的绝对路径；**移动 App 后请点一次「重新安装」**（或重跑上面的命令）——集成页会检测到旧路径并提示重新安装。安装器会自动清理 KeepAwake ≤ 1.x 的旧命令/旧扩展文件（`keepawake.ts`），并保留其它已有 hook（如 rex 的 `SessionStart`）。

| Agent | 方式 | 文件 | 生效 |
|---|---|---|---|
| **Codex CLI** | 合并 hooks（`UserPromptSubmit` / `PreToolUse` / `PostToolUse` / `Stop` / `SessionEnd` / `Interrupt`），命令为 `… agenthelper hook --tool keep-awake --agent codex --event <Event>` | `~/.codex/hooks.json` | **下次启动 Codex 如提示 `Hooks need review`，选择 Trust**（安装器不伪造 `trusted_hash`） |
| **pi** | TypeScript extension（`agent_start` → 保持，`agent_settled` / `session_shutdown` → 释放，`tool_execution_start/end` → 刷新，传 `process.pid`） | `~/.pi/agent/extensions/agenthelper.ts` | `/reload` 或重启 pi |
| **OpenCode v2** | 单文件 server 插件：订阅事件总线 `session.execution.started/succeeded/failed/interrupted`、`session.step.started`、`session.tool.called`、`session.retry.scheduled`；按 `event.id` 去重 | `~/.config/opencode/plugins/agenthelper.ts` | `opencode reload` 或重启 OpenCode |
| **Claude Code** | 合并 `~/.claude/settings.json` 的 `hooks` | `~/.claude/settings.json` | 适配器已写并单测；本机未安装，未真机验证 |

### 工作方式

```
Agent hook ──stdin JSON──▶ agenthelper CLI ──UNIX socket──▶ AgentHelperApp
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
- **URL scheme**（注册 `agenthelper://` 与旧 `keepawake://`）：`agenthelper://hook?tool=keep-awake&agent=codex&event=…&session=…` 备选传输；`agenthelper://main`、`agenthelper://settings`、`agenthelper://icon?show=1|0`、`agenthelper://tool?id=agents`。

### 人类协助（Human Help / MCP）

AI Agent 需要人帮忙点击、验证或测试界面时使用 MCP 工具 **`ask_human`**（`agenthelper mcp` 是一个本地 stdio MCP server）：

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
- Agent Helper 在目标旁边显示悬浮引导卡片 + 目标高亮圈；人类可填写可选备注后点「完成」或「取消」。返回 JSON：`{"status":"completed|cancelled|timedOut","request_id":"…","human_note":"…"}`。默认超时 15 分钟（`timeout_seconds` 范围 3–7200）。
- 多个请求会排队；App 未运行时 CLI/ MCP server 会以 `--background` 拉起 App。主窗口的「人工协助」工具展示当前请求与最近历史。
- **为 pi 安装**（写入 `~/.pi/agent/mcp.json`，`exposure: direct`、`timeout: 1800`）：

```bash
CLI="$(pwd)/dist/AgentHelper.app/Contents/MacOS/agenthelper"
"$CLI" mcp install --agent pi   # 然后在 pi 里 /reload 或重启
"$CLI" mcp status               # 查看配置状态（--json 供脚本使用）
"$CLI" mcp uninstall --agent pi
```

- 其他 Agent 可手动注册 stdio MCP server `agenthelper mcp`：
  - **Claude Code**：`claude mcp add --scope user agenthelper /path/to/agenthelper mcp`，或 `~/.claude.json` 的 `mcpServers` 加 `{"type":"stdio","command":"…/agenthelper","args":["mcp"]}`。
  - **Codex CLI**：`~/.codex/config.toml` 加 `[mcp_servers.agenthelper]`，`command = "…/agenthelper"`、`args = ["mcp"]`。
  - **OpenCode**：`opencode.json` 的 `mcp` 加 `"agenthelper": {"type":"local","command":["…/agenthelper","mcp"],"enabled":true}`。
- 也可以直接用 CLI 请求（阻塞直到人类回应，stdout 输出 JSON）：

```bash
agenthelper human ask --title "Click test" --message "请点击蓝色按钮" \
  --steps "看工具栏;点击蓝色按钮" --x 600 --y 300 --width 120 --height 40 --timeout 600
agenthelper human status --id <id>
agenthelper human cancel --id <id>
```

### 截图 / OCR / 图片缩放（独立工具）

同一个 `agenthelper mcp` stdio server 提供 `ask_human` 以及以下独立工具（注册过 `agenthelper mcp` 的 Agent 重载即可看到）：

- **Screen Capture**：`permissions`、`list_windows`、`screen_info`、`capture_screen`、`capture_window`、`capture_region`
- **OCR**：`ocr_screen`、`ocr_window`、`ocr_region`
- **图片缩放**：`image_resize`（纯本地执行，不需要运行 App）

也可用 CLI（输出 JSON 到 stdout，成功 exit 0 / 失败 exit 1）：

```bash
agenthelper capture permissions
agenthelper capture list_windows [--app Chrome] [--title Docs] [--pid 123] [--all]
agenthelper capture screen_info
agenthelper capture screen [--display 1] [--tier m] [--format jpeg|png] [--quality 0.8]
agenthelper capture window --window-id 123 [--tier full|l|m|s|xs] [--max-edge 1280]
agenthelper capture region --x 100 --y 100 --width 400 --height 300 [--tier m]

agenthelper ocr screen [--display 1] [--level accurate|fast] [--boxes] [--max-chars 6000]
agenthelper ocr window --window-id 123 [--level accurate|fast] [--boxes]
agenthelper ocr region --x 100 --y 100 --width 400 --height 300 [--level accurate|fast] [--boxes]

agenthelper image resize input.png [--tier full|l|m|s|xs | --max-edge <px>] [--format jpeg|png] [--quality 0.1-1.0] [--out out.jpg]
```

- 坐标统一为**主显示器左上角原点、单位屏幕点**（与 `CGWindowBounds` 一致）；`ocr_*` 返回的 bounding box 已是屏幕点。截图缩小后请用结果里的 `pixel_to_point`（`point = pixel * pixel_to_point`，或 `logical_width / width`），同时返回 `logical_width`/`logical_height`。区域截图只取交集最大的显示器并钳制到该屏。
- 截图走 **ScreenCaptureKit**（`SCScreenshotManager`）；被遮挡/不在屏上的窗口仍可截，最小化窗口需先恢复。默认按目标尺寸直接截屏（不先截全尺寸再缩放）并编码为 JPEG q0.8、tier `m`（长边 1280px）；可用 `tier=full|l|m|s|xs` 或 `max_edge` 覆盖，`format=png` 保留无损。结果返回 `path`、实际像素宽高、`format`、`tier`、`logical_width/height`、`pixel_to_point`、字节数与区域/窗口信息。
- **OCR** 使用 macOS Vision：识别语言 `zh-Hans` + `en-US`，默认 `level=accurate`，`level=fast` 约 0.25s 但小字准确率明显下降。结果默认由 CLI/MCP 客户端截断到 `max_chars=6000`（可调 200–50000），超限时返回 `truncated: true` / `returned_lines`。默认过滤低置信度（<0.4）噪声后返回 `text`（换行拼接）、`line_count`、`level`、`frame`，不写入截图文件；传 `boxes=true` 才追加 `lines`（`text` 与整数化屏幕点 `x/y/width/height`）。
- **图片缩放**：`agenthelper image resize`（CLI）或 MCP `image_resize`，默认 tier `m` + JPEG q0.8，未指定输出路径时写到输入文件旁的 `<name>-<edge>.<ext>`，返回 `path/width/height/bytes/format/quality/tier`；仅支持 JPEG/PNG（macOS ImageIO 不支持写 WebP）。
- 权限：仅需 **屏幕录制**（Screen Recording）；截图工具与 OCR 工具各自在主窗口/设置页显示授权状态，提供「授权… / 设置…」按钮，也可用 `agenthelper capture permissions` 检查。不再需要辅助功能/事件发送权限。
- 截图文件：`~/Library/Application Support/AgentHelper/captures/`（目录 0700、文件 0600，`.jpg`/`.png`）。

### 浏览器控制与电脑控制（已移除，改用开源工具）

内置 Browser Control 与 Mac Control 已从代码和 MCP 工具中移除；App 不再提供浏览器扩展桥接/无头 Chrome/点击键盘输入/AX 操作。需要这些能力时请直接使用成熟开源项目：

- 网页搜索/读取/已登录 Chrome：`chrome-devtools-mcp`、`playwright-mcp`、`hangwin/mcp-chrome`
- macOS 桌面控制/截图+AX+OCR：`agent-desktop`、`Peekaboo`、`macos-automator-mcp`

直接的 `npx` / `npm` / `brew` 试跑命令、pi MCP 配置示例、能力对照与 TCC 权限注意事项见 **[docs/open-source-tools.md](./docs/open-source-tools.md)**。

### CLI 参考

```
agenthelper hook [--tool <id>] --agent <codex|pi|claude-code|opencode> --event <Event> [--pid N] [--session ID]
agenthelper hooks status [--json]
agenthelper hooks install   --agent <name> | --all
agenthelper hooks uninstall --agent <name> | --all
agenthelper ping
agenthelper main                          # 打开主窗口（已运行则唤起已有实例）
agenthelper settings                      # 打开设置窗口（隐藏图标后的恢复入口）
agenthelper menubar show|hide|status      # 显示/隐藏菜单栏图标，或查询状态
agenthelper floating show|hide|status     # 显示/隐藏状态悬浮窗，或查询状态
agenthelper floating position <left|right|dockLeft|dockRight|free>
agenthelper human ask --message <text> [--title <text>] [--steps "a;b"]
                       [--x <pt> --y <pt> [--width <pt> --height <pt>]] [--timeout <seconds>]
agenthelper human status --id <id> | cancel --id <id>
agenthelper capture <action> [options]   # Screen Capture: windows/screen_info/screenshots
agenthelper ocr <action> [options]       # Vision OCR: screen/window/region
agenthelper image resize <input> [--tier ...] [--max-edge px] [--format jpeg|png] [--quality q] [--out path]
agenthelper mcp                           # 运行 MCP stdio server（ask_human + 截图/OCR/图片缩放）
agenthelper mcp status [--json]
agenthelper mcp install   --agent pi | --all
agenthelper mcp uninstall --agent pi | --all
agenthelper doctor
agenthelper version
```

调试：`KEEPAWAKE_DEBUG=1` 时 hook 事件会追加写入 `~/Library/Logs/AgentHelper-hook.log`；用 `pmset -g assertions | grep "Agent Helper"` 查看断言；`agenthelper doctor` 检查 socket 与集成状态。

## 文件位置

| 内容 | 路径 |
|---|---|
| 构建产物 | `dist/AgentHelper.app`（`AgentHelperApp` 主程序 + 同 bundle 的 `agenthelper` CLI） |
| Socket | `~/Library/Application Support/AgentHelper/ipc.sock`（目录 0700、socket 0600；可用 `KEEPAWAKE_SOCKET` 覆盖） |
| 设置 | `UserDefaults`（`defaults read com.suke.agenthelper`，键前缀 `ka.`；首次启动从 `com.suke.keepawake` 迁移） |
| hook 调试日志（可选） | `~/Library/Logs/AgentHelper-hook.log` |
| pi MCP 配置（`mcp install --agent pi`） | `~/.pi/agent/mcp.json` |
| 截图输出（最多 500 张，24h 自动清理） | `~/Library/Application Support/AgentHelper/captures/` |
| Codex hook 备份 | `~/.codex/hooks.json.keepawake-backup` |

## 项目结构

```
Sources/
├── AppCore/            领域层：AppInfo、L10n、Keep Awake 模型/AwakeCoordinator/AgentLeaseStore、HumanHelp 模型、SettingsStore、FloatingWidget 布局、ImageTranscoder 图片缩放/编码工具、协议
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
├── AgentHelperCLI/     可执行目标 agenthelper（main.swift、CLI.swift、MCPServer.swift）
└── AgentHelperApp/     AppKit 入口、AppDelegate、AppEnvironment（组合根）、ShellController、ShellViews、
                        StatusItemController、FloatingStatusController、MainWindowController、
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
- 隐藏菜单栏图标后没有托盘入口：恢复请用 `agenthelper menubar show`、`open agenthelper://settings` 或运行 `agenthelper settings`。
- 状态悬浮窗显示在主屏幕；多显示器/跨屏拖动未独立处理。Dock 图标区域没有免权限的公开 API，Dock 左右位置采用 48pt 图标瓦片横向排列（1–3 个瓦片可适配 1280pt 屏约 190pt 的空白区；4 个以上同时活跃时可能贴近 Dock 图标）。· 各 Agent 的瓦片 logo 为自绘的辨识图形/字形（pi=π、Codex=`</>`、OpenCode=`{}`、Claude=`*`），未内置官方素材。
- 截图 / OCR：本机实测单显示器（1280×832 pt @2x）下窗口/区域/整屏截图与 OCR 可用；多显示器区域截图/坐标映射未真机验证（区域会选交集最大的显示器并钳制）。最小化窗口不可截（会提示先恢复）。`agenthelper.app` 需要单独授予屏幕录制权限（ad-hoc 重签名后可能需重新授权）。OCR 使用 Vision `zh-Hans`+`en-US`，`accurate` 档应用进程内热身后约 1s，复杂密集小字可能漏识别/截断，需要视觉核验时配合小图；图片缩放仅支持 JPEG/PNG（ImageIO 不支持写 WebP，HEIC 编码慢故未提供）。
- 浏览器控制 / 电脑控制（点击、键盘、AX、浏览器扩展桥接/无头 Chrome）已移除；请使用 [docs/open-source-tools.md](./docs/open-source-tools.md) 中的开源工具，它们需要各自单独授予 TCC 权限。
- 未做通知点击跳转、全局热键、自动更新、公证/DMG。

## 开发约定

- 领域逻辑只改 `AppCore`，系统副作用走协议注入（单测全部用 Fake）。
- 新工具：实现 `HelperTool`（+ 可选 `AgentHookHandling`），在 `AppEnvironment` 注册到 `ToolRegistry`；`AgentHelperApp/ShellViews.swift` 里的 Popover/主窗口/设置界面会自动列出新工具。
- 修改 hook 事件映射只改 `AgentEventRules`，重新打包即可，无需用户重装 hook。
- 跑测试用 `./Scripts/test.sh`（不要直接 `swift test`，CLT 需要额外 framework 路径）。

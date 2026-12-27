# 开源替代工具直接用指南（浏览器控制 / 电脑控制）

> 调研时间：2026-12。Agent Helper 现已**移除内置 Browser Control 与 Mac Control（点击/输入/AX/窗口操作）**，只保留独立的 **Screen Capture（截图）**、**OCR** 与 **Image Resize（图片缩放）** 工具。需要浏览器操作或电脑控制时，优先直接使用下面这些成熟开源项目——不需要先改 Agent Helper。
>
> 星标/版本会变化，接入前请以项目 README 为准；本机已确认有 `node`（v26）、`npm`（11）、`brew`、`npx`。

## 1. 先选型：你要做什么？

| 需求 | 首选 | 备选 |
|---|---|---|
| 网页搜索、读页面文字/链接（最快最省 token） | `chrome-devtools-mcp`（CDP，默认连本机 Chrome） | `playwright-mcp`、`hangwin/mcp-chrome` |
| 控制**已登录**的 Chrome 标签页 / 扩展环境 | `hangwin/mcp-chrome`（扩展 + 本地服务）或 `chrome-devtools-mcp` 连接已启动的 Chrome | `playwright-mcp`（持久化 profile / 扩展模式） |
| 复杂自动化、表单、上传、等待、截图/PDF、隔离 profile | `playwright-mcp` | `chrome-devtools-mcp` |
| 高层任务型网页操作（自然语言目标驱动） | `browser-use`（Python 生态） | Playwright MCP |
| macOS 应用/窗口观察与点击输入（AX 优先，省 token） | `agent-desktop`（`openclaw` 生态） | `Peekaboo` |
| 截图 + OCR + AX 合并“看一眼屏幕再操作” | `Peekaboo`（`see` 命令/MCP） | Agent Helper 自带截图/OCR + `agent-desktop`/`Peekaboo` 执行输入 |
| AppleScript / JXA 脚本封装成 MCP | `macos-automator-mcp` | 直接用 `osascript` + CLI |

> 如果你只需要**读屏文字或截图**，继续用本仓库的 `agenthelper ocr ...` / `agenthelper capture ...` / `image_resize` 即可（无需额外授权，只需屏幕录制）。外部浏览器/电脑控制工具通常还需要它们自己的 TCC 权限。

## 2. 浏览器控制类

### 2.1 `ChromeDevTools/chrome-devtools-mcp`
- 仓库：<https://github.com/ChromeDevTools/chrome-devtools-mcp>（BSD-3-Clause，Google Chrome DevTools 团队维护）
- 连接本机 Chrome（CDP），能力较全：页面导航、a11y snapshot/ref、点击/填表/上传、网络/控制台/性能/trace、设备模拟、等待条件、截图等。
- **直接试跑**（不改任何配置）：

```bash
npx -y chrome-devtools-mcp@latest --help
npx -y chrome-devtools-mcp@latest --slim   # slim 模式暴露更少工具，省上下文
```

- 作为 MCP 接入（示例：pi 的 `~/.pi/agent/mcp.json`，按需手动添加；不要覆盖已有 `agenthelper` 项）：

```json
{
  "mcpServers": {
    "chrome-devtools": {
      "command": "npx",
      "args": ["-y", "chrome-devtools-mcp@latest", "--slim"]
    }
  }
}
```

- 注意：默认会启动/连接 Chrome；要复用已登录 profile 通常需要先用调试端口启动 Chrome（如 `--remote-debugging-port=9222`），或按 README 用隔离 profile；工具数量多时上下文占用明显，优先 `--slim`。

### 2.2 `microsoft/playwright-mcp`
- 仓库：<https://github.com/microsoft/playwright-mcp>（Apache-2.0，Microsoft 维护）
- 面向可访问性（a11y ref）的浏览器 MCP；隔离 profile 默认开启，支持持久化 profile、storage-state、扩展模式、表单/上传/等待/截图/PDF 等。
- **直接试跑**：

```bash
npx @playwright/mcp@latest --help
npx @playwright/mcp@latest --headless=false
```

- 适合需要可靠隔离环境、复杂表单流程或跨浏览器自动化的场景；搜索类任务通常用 `chrome-devtools-mcp` 或浏览器 CLI 更轻。

### 2.3 `hangwin/mcp-chrome`
- 仓库：<https://github.com/hangwin/mcp-chrome>（MIT）
- 形态最接近本仓库已移除的 Browser Control：**Chrome 扩展 + 本地服务**，直接复用用户已登录 Chrome，无需重新登录。
- 使用流程大致是：安装其 Chrome 扩展 → 启动本地服务（按 README，通常为 `npx`/npm 全局命令）→ 让 Agent 通过 MCP 调用。具体命令以仓库 README 为准（版本变化较快）。
- 适合：需要保持登录态、在已打开标签页里执行搜索/读取/交互；缺点是需要安装扩展并保持本地服务运行。

### 2.4 `browser-use/browser-use`
- 仓库：<https://github.com/browser-use/browser-use>（MIT，Python）
- 面向“给目标让 Agent 自己操作浏览器”的框架/CLI；不只是 MCP，适合自动化脚本或高层任务，不是轻量读页面的首选。
- 本机未装 uv/poetry；如要试用，先按 README 建 Python 虚拟环境或用官方安装方式，不污染全局 Python。

### 2.5 轻量“搜索优先”替代
- 如果只是网页搜索并读取文字/链接，外部浏览器 MCP 的价值有限：直接用 `curl`/`lynx`/项目自己封装的搜索读取器往往更快、更省 token；本仓库之前实测 CLI 读取页面文本约 15–30ms，而截图+OCR 约数百 ms 且产生图片 token。
- 仍建议把外部浏览器 MCP 当作“需要登录态/动态页面/点击交互”时再启用。

## 3. macOS 电脑控制类

### 3.1 `vercel-labs/agent-desktop`
- 仓库：<https://github.com/vercel-labs/agent-desktop>（Apache-2.0）
- AX-first 的 macOS 桌面控制：应用/窗口枚举、a11y ref 观察、点击/输入/滚动/拖拽、等待、剪贴板等；按 README 支持默认 headless-by-default 的 ref 模式以省 token。
- **直接安装/试用**（选其一）：

```bash
npm i -g agent-desktop
# 或
brew install agent-desktop
```

装好后按 README 启动其 MCP/CLI；首次使用需要在“系统设置 → 隐私与安全性”里为实际运行的可执行文件授予辅助功能/屏幕录制等 TCC 权限（与 Agent Helper 的授权互相独立）。

### 3.2 `openclaw/Peekaboo`
- 仓库：<https://github.com/openclaw/Peekaboo>（MIT）
- macOS 截图 + 辅助功能 + OCR 综合工具，`see` 类能力把屏幕观察和操作结合；提供 CLI 与 MCP，权限诊断也较完善。
- **直接试用**（选其一）：

```bash
brew install openclaw/tap/peekaboo
# 或
npx -y @steipete/peekaboo --help
```

- 适合“先看一眼屏幕再点按”的桌面任务；注意它同样需要独立授权，且图片/OCR 输出要限长以免浪费 token。

### 3.3 `ghostwright/ghost-os`
- 仓库：<https://github.com/ghostwright/ghost-os>（MIT）
- 更轻量的 macOS 桌面 Agent 控制工具，具体能力/安装以仓库为准；适合作为 `agent-desktop`/`Peekaboo` 之外的轻量备选。

### 3.4 `steipete/macos-automator-mcp`
- 仓库：<https://github.com/steipete/macos-automator-mcp>（MIT）
- 把 AppleScript/JXA 脚本能力封装成 MCP，适合确定性的系统/应用自动化（菜单、脚本、文件处理），而不是通用 GUI 视觉操作。
- 适合已经知道要执行什么脚本/菜单命令的场景，稳定性通常好于坐标点击，但依赖目标应用的 AppleScript 支持与自动化权限。

## 4. 推荐组合

1. **搜索 / 读取网页（默认）**：`chrome-devtools-mcp --slim`（需要已登录页面时用 `hangwin/mcp-chrome` 或持久化 Chrome profile）。
2. **桌面观察**：继续用本仓库 `ocr_screen` / `ocr_window` / `capture_*`；需要 AX 操作时加 `agent-desktop` 或 `Peekaboo`。
3. **确定性 macOS 自动化**：`macos-automator-mcp` 或直接 `osascript`，少用坐标点击。
4. **不要一次全装**：每个 MCP server 的 tools 都会进入每次会话上下文；只启用当前需要的 1–2 个，并优先选 `--slim` 或按需 CLI 调用。

## 5. 从 Agent Helper 迁移的对照

| 原 Agent Helper 能力 | 现在怎么做 |
|---|---|
| `browser_open` / `browser_read` / `browser_tabs` / `browser_eval` 等 | 外部浏览器 MCP（上方第 2 节）；搜索/读文本优先 `chrome-devtools-mcp` 或直接 HTTP/CLI 抓取 |
| `click` / `type_text` / `press_key` / `ax_press` | `agent-desktop` / `Peekaboo` / `macos-automator-mcp`（按需选一个） |
| `ui_elements` / 窗口聚焦移动最小化 | 外部桌面 MCP（`agent-desktop` / `Peekaboo`） |
| `list_windows` / `screen_info` / `capture_*` / `ocr_*` | 保留：Agent Helper 内置 `screen-capture` / `ocr` 工具或 `agenthelper capture/ocr` |
| 图片缩放 | 保留：MCP `image_resize` 或 `agenthelper image resize`（纯本地，无需 App） |
| Chrome 扩展桥接文件 | 已不再生成；如曾在 Chrome 加载旧扩展，请在 `chrome://extensions` 中移除该扩展，并删除 `~/Library/Application Support/AgentHelper/browser-extension/`（如仍存在） |

## 6. 接入注意

- **TCC 权限**：Agent Helper、外部桌面工具、终端/Node 进程是不同权限主体；在系统设置里分别授权，ad-hoc 重签名后可能需要重新授权。换可执行文件路径也可能导致需要重新勾选。
- **上下文成本**：MCP 工具描述和返回内容都会占 token；优先选择返回纯文本/结构化结果、可截断输出的工具，避免默认返回整屏截图或巨大 AX 树。
- **安全边界**：MCP server 是本地进程，不等同于安全沙箱；只接入可信开源项目，不要把 token/密码写进仓库或提示词。
- **本仓库不自动修改你的 MCP 配置**：上面的 JSON 是手动接入示例；目前 `~/.pi/agent/mcp.json` 中仍只有 `agenthelper`。

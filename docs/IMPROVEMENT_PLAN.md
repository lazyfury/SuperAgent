# Super Agent 改进与扩展执行计划

> 基线：`main` @ `eb9ba58`（已含移除悬浮状态窗、MCP 屏幕权限门控）。
> 原则：先修正确性/可靠性，再补信任与安全，最后扩展能力与发布工程；每一步都带测试并保持可独立回滚。

## 阶段 0：工程基线

- [x] 新增 `LICENSE`（MIT）
- [x] 新增 GitHub Actions CI（`test.sh` + `bundle.sh` + 产物上传）
- [x] 建立本计划文档并持续勾选

## 阶段 1：正确性与可靠性（P0/P1）

### 1.1 IPC 与截屏/OCR 异步化

- [x] `AgentLeaseServer` 移出主线程：accept/读写在专用队列，handler 改为 `async`，连接数设上限
- [x] 单实例加固：`flock` 锁文件避免并发启动 unlink/bind 竞态；`getpeereid` 失败直接拒绝
- [x] `ScreenControlling.perform`、`ScreenToolController.handle`、`AgentHookHandling` 改为 `async`
- [x] `SystemScreenDriver` 直接 `await` ScreenCaptureKit，移除 `runSyncCapture` 信号量；Vision/编码放后台任务
- [x] 更新相关单元测试并新增慢客户端/并发请求测试

### 1.2 MCP 并发与取消

- [x] 新增 `MCPConcurrentDispatcher`：`tools/call` 在独立 Task 中并发执行，stdout 写入串行化
- [x] `notifications/cancelled` 取消对应任务；`HumanHelpClient.ask` 支持 `isCancelled` 并撤回 App 端请求
- [x] `SuperAgentMCPHandler` 线程安全（状态加锁），支持 MCP 协议版本协商
- [x] stdin EOF 时取消在途请求并短暂等待收尾

### 1.3 Hook / 集成可靠性

- [x] Codex / Claude Code 安装器加入 `SessionStart`，修复 `keepAwakeOnSessionStart` 无效问题
- [x] CLI `hook` 的 begin 类事件在冷启动 App 时有界重试（最长约 2s）
- [x] `SocketPath` 缓存容器目录候选，避免每次调用遍历 `~/Library/Containers`
- [x] `HumanHelpClient` 提交后固定使用已连接路径轮询，减少重复枚举

### 1.4 IPC 与大响应

- [x] OCR 结果在 App 服务端即按 `max_chars` 截断（保留客户端兜底）
- [x] 调大 IPC 单行上限并提高读缓冲；`HookClient` 区分超时/非法响应，`ScreenClient` 准确报错
- [x] `AgentLeaseServer` 非法 JSON 响应保持兼容

### 1.5 Human Help 生命周期

- [x] `HumanHelpController.records` 随历史淘汰清理，避免长驻内存增长
- [x] `human ask` CLI 捕获 SIGINT/SIGTERM，取消 App 端排队请求并退出

## 阶段 2：信任与安全

- [x] 审计日志 `AuditLog`：JSONL、目录 0700/文件 0600、2MB 轮转；记录 screenshot / OCR / human help
- [x] CLI `superagent audit tail [--limit N]` 与 `superagent audit path`
- [x] 新增 `ka.agentScreenToolsEnabled` 开关：暂停 Agent 的截图/OCR 工具（返回明确错误并引导）
- [x] 设置 → 通用增加开关；菜单栏右键增加快捷复选；CLI `superagent screen-tools status|pause|resume`
- [x] 相关设置/暂停/审计测试

## 阶段 3：Agent 能力扩展

- [x] MCP `find_text`：OCR + 关键字过滤，只返回命中的行/坐标，省 token
- [x] `capture_*` 支持 `inline=true`：MCP 结果附带内联图片内容块（base64），便于多模态宿主直接查看
- [x] 文档与 README 更新（新命令、隐私开关、审计日志、find_text/inline）

## 阶段 4：Agent Integrations 2.0

- [x] MCP 自动安装扩展到 OpenCode v2 / Codex CLI / Claude Code（保留 pi）
- [x] OpenCode v2 `mcp.servers.<name>` 格式（`type: local`、`command: [cli, "mcp"]`、`timeout.execution`），支持读取 JSONC，自动迁移/清理 V1 条目
- [x] Codex `config.toml` 的 `[mcp_servers.superagent]` 合并/替换/卸载，保留其他配置与注释
- [x] Claude Code `~/.claude.json` 的 `mcpServers.superagent` 合并/卸载，保留其余键
- [x] 「Agent 集成」主窗口增加 MCP 分区（逐项安装/重装/卸载/修复 + 全部安装），Popover 显示 MCP 状态摘要
- [x] 路径自愈：`AgentHookStatus.needsRepair` + App 启动时自动修复过期 hook / MCP 路径
- [ ] 更多 Agent 适配器（Gemini CLI、Qwen Code、Cursor、Cline、Amp 等）
- [ ] Agent 版本 / hook schema 兼容性检测，升级后提示重装
- [ ] OpenCode `.jsonc` 保留注释的增量编辑（当前重写为标准 JSON，配置语义不变但注释会丢失）

## 阶段 5：Human Help 2.0（进行中）

- [x] 新请求成为当前卡片时发送系统通知 + 提示音（`AwakeNotification.humanHelpRequested`）
- [x] 调用方真实进程身份：socket `LOCAL_PEERPID` → 解析父级 Agent 进程或连接进程名 + pid，在卡片副标题显示并保留在 `HumanHelpRequest.requesterPID/requesterName`
- [ ] 结构化回复（单选/多选、确认/拒绝、表单）
- [ ] 待处理数量显示在菜单栏/Popover 图标（已有 Popover 内文字）
- [ ] 请求历史持久化、`superagent://human?...` 深链
- [ ] 多显示器卡片/高亮定位细节验证与优化

## 阶段 6：区域划选与重复截图对比

- [x] 主窗口 Screen Capture / OCR 增加「划选区域…」全屏拖拽遮罩（Esc 取消、多屏、返回左上原点屏幕点）
- [x] 记住上次区域（`ka.lastScreenRegion`）并提供「上次区域」一键重复截图 / OCR
- [x] MCP `pick_region` / CLI `superagent capture pick`：由人类划选区域并返回 `x/y/width/height` 供 Agent 复用（约 120s 超时，无需屏幕录制权限）
- [x] `compare_images` / CLI `superagent image compare`：grid 拼图 + diff 热力图（基准/当前/差异三列 + changed_ratio + bounding_box）
- [x] `capture_sequence` / CLI `superagent capture sequence`：同一区域连续截图 N 次并自动合成对比图（MCP 权限门控、参数校验）
- [ ] UI 内连续对比历史视图（目前通过 CLI/MCP 或多次截图后调用 `image compare`）

## 阶段 7：世界对话（World Feed 进度悬浮窗）

- [x] 屏幕左下角 Dock 旁紧凑文本悬浮窗（单行「状态点 + Agent + 消息 + 百分比」，宽 304pt）：无边框、直角、高透明背景、非激活、点击穿透、跨 Space/全屏可见
- [x] 新消息从底部弹出、旧消息向上推（SwiftUI 过渡动画），默认同屏 3 条、超时自动隐藏、无消息自动隐藏
- [x] Agent 驱动：MCP `report_progress` + CLI `superagent report`，写入 MCP `instructions` 提示「每个完整阶段推送一次」，不在每步刷屏
- [x] 消息字段：message / title / agent / progress(0–100 进度条) / kind(info·progress·success·warning·error) / ttl_seconds(3–120)
- [x] App 主窗口「世界对话」工具页：历史消息、按 Agent / 类型 / 关键字筛选、清空历史；设置页可开关悬浮窗、默认停留时长、同屏最多条数
- [x] 历史持久化 `world-feed.json`（0600，最多 100 条）；IPC `op: "world-feed"` 路由与测试
- [x] 多会话区分：消息增加 `session` 标签，显示 `agent·session` 并按发送者标签着色；MCP 未传 `session` 时自动附加进程短标签兜底，CLI 自动识别所属 Agent/进程会话并支持 `--session`；主窗口增加「会话」筛选
- [x] 样式收敛：左下角 Dock 旁紧凑单行文本、无边框直角、高透明背景、左边距 2pt
- [ ] 可选后续：悬浮窗样式主题（字号/多屏跟随）、更多消息来源（Human Help/系统事件汇入世界频道）

## 后续路线（未在本次范围）

- 更多 Agent 适配器与版本/兼容性检测（见阶段 4 未完成项）
- Human Help 2.0 剩余项（见阶段 5 未完成项）
- Keep Awake 2.0：时间计划、按进程触发、`superagent awake -- <cmd>`、电池模式自动降级、使用统计
- 新工具：`notify_user`、剪贴板、系统状态、Agent 活动时间线、首启引导向导
- 分发：Developer ID 签名 + 公证 + DMG/Sparkle 更新、英文 README、CHANGELOG
- 其他：`image_resize` EXIF orientation/缩略图解码、定时器合并节能、`DockUIPrototype` 移出默认构建

# Super Agent 改进与扩展执行计划

> 基线：`main` @ `eb9ba58`（已含移除悬浮状态窗、MCP 屏幕权限门控）。
> 原则：先修正确性/可靠性，再补信任与安全，最后扩展能力与发布工程；每一步都带测试并保持可独立回滚。

## 阶段 0：工程基线

- [ ] 新增 `LICENSE`（MIT）
- [ ] 新增 GitHub Actions CI（`test.sh` + `bundle.sh` + 产物上传）
- [ ] 建立本计划文档并持续勾选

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

- [ ] MCP `find_text`：OCR + 关键字过滤，只返回命中的行/坐标，省 token
- [ ] `capture_*` 支持 `inline=true`：MCP 结果附带内联图片内容块（base64），便于多模态宿主直接查看
- [ ] 文档与 README 更新（新命令、隐私开关、审计日志、find_text/inline）

## 后续路线（未在本次范围）

- Human Help 2.0：结构化回复（选项/表单）、待处理系统通知与提示音、调用方真实进程身份（peer pid）
- Agent Integrations 2.0：OpenCode / Codex / Claude Code 的一键 MCP 安装、路径自愈、更多 Agent 适配器
- Keep Awake 2.0：时间计划、按进程触发、`superagent awake -- <cmd>`、电池模式自动降级、使用统计
- 新工具：`notify_user`、剪贴板、系统状态、Agent 活动时间线、首启引导向导
- 分发：Developer ID 签名 + 公证 + DMG/Sparkle 更新、英文 README、CHANGELOG
- 其他：`image_resize` EXIF orientation/缩略图解码、定时器合并节能、`DockUIPrototype` 移出默认构建

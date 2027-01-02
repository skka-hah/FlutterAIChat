# 通用远程 MCP 接入与授权边界

## 目标

定义用户自定义的远程 Streamable HTTP MCP 服务在配置存储、传输限额、回合级授权、工具命名与确认策略、结果投影方面的长期边界，确保远端工具与认证凭据在本地 Agent 执行链路中可控且隔离。

## 核心定义

- **Remote MCP Server（`RemoteMcpServerConfig`）**：用户配置的外部 MCP Streamable HTTP 服务端点、认证模式（`none` / `bearer` / `customHeader` / `queryParam`）、可选认证头或查询参数名、持久化密钥、连接状态、连接修订号（`connectionRevision`）及已发现工具快照。
- **连接修订号（`connectionRevision`）与代次（`generation`）**：`connectionRevision` 在每次成功握手连接时持久化生成；`generation` 为内存内按服务 ID 递增的失效计数器。二者共同绑定某次本地对话回合所获得的工具权限。
- **运行时工具名（`runtimeToolName`）**：向模型注册并参与策略判断的确定性工具标识，格式为 `mcp__<serverSlug>_<hash>__<toolSlug>`。
- **非信任外部数据**：远程 MCP 服务返回的工具描述、结构化参数 Schema 与调用输出均属于外部不可信输入，仅作为受限上下文呈现给模型，不得提升权限或覆盖系统规则。

## 总体架构

```text
Settings UI (McpCatalogPanel / RemoteMcpServerFormPage)
        │
        ▼
RemoteMcpManager ──► AppSettingsRepository (`mcp.remote_servers_json`)
        │
        ├──► RemoteMcpClient (Streamable HTTP: initialize / tools/list / tools/call)
        │
        └──► buildToolHandlers(ownerActive, ownerCancellation)
                    │
                    ▼
             RemoteMcpToolHandler
                    │
                    ├──► ToolRuntimeRegistry (过滤内置保留名，禁止 Web 端暴露)
                    ├──► ToolPolicyService (isDynamicToolAvailable + 确认/显式授权策略)
                    └──► ToolResultContextProjector (来源标注、非信任提示与长度裁剪)
```

## 模块边界

| 模块 | 职责 | 边界 |
| --- | --- | --- |
| [remote_mcp_server.dart](../../lib/models/mcp/remote_mcp_server.dart) | 配置模型、URL/请求头/查询参数名校验、工具命名、JSON Schema 清洗 | 仅输出 `originPreview` 与脱敏 `authSummary`；`toString()` 必须隐藏密钥与路径查询串 |
| [curated_mcp_presets.dart](../../lib/services/mcp/curated_mcp_presets.dart) | 精选现实服务远程 MCP 预设目录（端点与认证模式模板） | 仅提供公开端点与配置说明模板，严禁硬编码真实 API Key 或私有凭据 |
| [app_settings_repository.dart](../../lib/repositories/app_settings_repository.dart) | 以独立键 `mcp.remote_servers_json` 串行读写配置 | 与 `additionalConfig`、`LLMConfig` 严格隔离 |
| [remote_mcp_client.dart](../../lib/services/mcp/remote_mcp_client.dart) | MCP Streamable HTTP 会话握手、分页发现与工具调用 | 仅在单次请求时附带认证头或查询参数；不做重试与重定向跟随；统一实施响应体、页数、超时、输出上限与错误消息密钥脱敏 |
| [remote_mcp_manager.dart](../../lib/services/mcp/remote_mcp_manager.dart) | 服务生命周期、修订号与代次管理、在途请求中止、动态处理器装配 | 断开、编辑、删除或禁用工具时立即递增代次并中止该服务所有在途客户端 |
| [remote_mcp_tool_handler.dart](../../lib/tools/handlers/remote_mcp_tool_handler.dart) | 注解到策略字段的映射、基础参数类型校验、结果封装 | 仅在绑定修订号、代次与宿主回合均有效时发起调用 |
| [tool_result_context_projector.dart](../../lib/services/tool_result_context_projector.dart) | 将成功结果投影为模型可见文本 | 标注服务名、Origin、远端工具名与非信任提示，并截断至受限长度 |
| [mcp_catalog_panel.dart](../../lib/widgets/settings/mcp_catalog_panel.dart) / [remote_mcp_server_form_page.dart](../../lib/widgets/settings/remote_mcp_server_form_page.dart) | 服务列表、详情、单工具开关、连接/断开/删除与表单编辑 | 表单不回显已存明文密钥；列表与详情仅展示 `originPreview` 与脱敏认证摘要 |

## 数据与协议约束

### 1. 存储隔离与凭据边界

- 远程 MCP 配置必须仅存储在 `AppSettingsRepository` 的专用键 `mcp.remote_servers_json` 中，不得写入 `additionalConfig`、模型服务商配置或会话持久化记录。
- 认证凭据（`authSecret`）仅允许用于向对应服务配置的端点构造认证请求头或单次请求查询参数（`queryParam`），不得进入持久化 `endpointUrl`、日志、异常消息、界面列表摘要、`authSummary`、`toString()`、`ToolResult.data` 或模型上下文。
- 端点地址仅允许 `https://`，仅对本机回环地址（`localhost`、`127.0.0.1`、`::1`）放宽 `http://`；不得包含 URL 内嵌凭据（`user:pass@`）或 `#` 片段；在 `queryParam` 模式下，端点地址不得直接携带敏感查询参数密钥。
- 自定义认证头名称仅允许 `^[A-Za-z0-9-]+$`（最长 64 字符），且不得使用协议保留头（`accept`、`connection`、`content-length`、`content-type`、`host`、`mcp-protocol-version`、`mcp-session-id`、`transfer-encoding`）。
- 查询参数认证名称（`authQueryParamName`）仅允许 `^[A-Za-z0-9_.-]{1,32}$`；`RemoteMcpClient` 仅在单次发送 HTTP 请求时将认证参数拼接到请求 URI，且绝不将含密钥的 URI 写入异常或日志。

### 2. Streamable HTTP 传输与限额

- `RemoteMcpClient` 每次发现或调用均先完成 `initialize`（客户端协议版本 `2025-03-26`）与 `notifications/initialized` 握手，按服务端返回的 `Mcp-Session-Id` 与 `MCP-Protocol-Version` 发起后续 RPC。
- 响应仅接受 `application/json` 或 `text/event-stream`（SSE 中跳过 `notifications/*` 通知帧并提取匹配请求 ID 的 JSON-RPC 结果）；HTTP 重定向必须禁用（`followRedirects = false`），防止认证头或查询参数密钥跨源泄露。
- 传输与解析必须受以下上限约束：
  - 单次操作超时：默认 30 秒（`mcp_timeout`）
  - 单次 HTTP 响应体：最多 512 KiB（`mcp_response_too_large`）
  - `tools/list` 分页：最多 5 页，单服务最多发现 100 个去重工具
  - `tools/call` 文本输出：最多 12,000 runes，超长追加截断标记；图片与音频块仅保留类型/MIME 占位说明，不内联二进制数据
  - 工具输入 Schema 清洗：嵌套深度不超过 8 层，单层键或数组项不超过 64 个，字符串不超过 1,024 字符，并移除 `$schema` 与 `$id`
  - 投影到模型上下文的文本：上限为 `ToolResultContextProjector.readablePageRuneLimit`（3,000 runes）

### 3. 回合级授权与即时撤销

- 本地 Agent 回合在 [start_app.dart](../../lib/bootstrap/start_app.dart) 启动时通过 `RemoteMcpManager.buildToolHandlers(ownerActive, ownerCancellation)` 构建当轮处理器；Web 端及无归属会话（`kIsWeb || owner == null || groupId <= 0`）不得暴露远程 MCP 工具。个人助手子任务工作组通过 [assistant_worker_capabilities.dart](../../lib/services/assistant_worker_capabilities.dart) 复用普通本地对话已启用的远程 MCP 工具，所有未标注只读、写操作或破坏性远程工具均沿用既有 `ToolPolicyService` 审批确认与通知流，不会绕过用户确认。
- 每个处理器绑定创建时的 `connectionRevision`、`generation` 与回合持有者状态。策略层（`ToolPolicyService.isDynamicToolAvailable`）与执行层（`RemoteMcpManager.callTool`）在调用前与返回前均必须再次校验 `isToolAuthorized(...)`。
- 发生服务断开、删除、重新保存/编辑或禁用任一工具时，必须立即递增该服务的 `generation` 并关闭所有关联在途 `RemoteMcpClient`；等待用户确认的挂起调用在状态失效后恢复时必须被阻止（`tool_blocked` / `mcp_revoked`），不得触发远端请求。
- 回合取消（`ownerCancellation`）必须同步关闭该回合发起的在途 MCP 客户端连接。

### 4. 工具命名空间与注解驱动审批

- 运行时工具名由 `RemoteMcpServerConfig.runtimeToolNameFor` 生成：`mcp__<serverSlug>_<hash>__<toolSlug>`，其中 `<hash>` 为 `SHA-256("$serverId\u0000$remoteToolName")` 前 6 位十六进制字符，总长不超过 64 字符且符合 `^[a-z0-9_-]{1,64}$`。
- [default_tool_runtime_registry.dart](../../lib/tools/default_tool_runtime_registry.dart) 必须保留全部内置工具名称，禁止远程 MCP 工具覆盖内置工具。
- 处理器根据远端工具的 MCP 注解映射审批与并发属性：
  - **显式只读且非破坏性（`readOnlyHint == true && destructiveHint != true`）**：`requiresConfirmation = false`、`requiresBoundApproval = false`、`requiresExplicitApproval = false`、`isConcurrencySafe = true`。
  - **未标注或非只读（默认）**：`requiresConfirmation = true`、`requiresBoundApproval = true`、`requiresExplicitApproval = false`、`isConcurrencySafe = false`。
  - **破坏性（`destructiveHint == true`，即使同时误标 `readOnlyHint == true`）**：`requiresConfirmation = true`、`requiresBoundApproval = true`、`requiresExplicitApproval = true`、`isConcurrencySafe = false`。在任何执行模式与信任列表中都必须每次显式确认。
- 工具执行前必须校验 `inputSchema` 中的必填字段（`mcp_missing_argument`）与已声明的顶层 JSON 类型（`mcp_invalid_argument_type`）。

## 约束与禁止事项

- 必须将所有远程 MCP 工具结果标注为外部非信任数据后再提供给模型。
- 必须在每个回合使用新装配的处理器实例与绑定修订号，不得跨回合复用旧处理器或跨会话共享未重新校验的授权。
- 不得把 `RemoteMcpServerConfig` 或其认证头合入 `LLMConfig`、`additionalConfig`、日志输出或 `ToolResult.data`。
- 不得在未确认状态下自动执行未标注为只读的远程工具，不得允许 `readOnlyHint: true` 覆盖 `destructiveHint: true`。
- 不得通过跟随 HTTP 重定向将认证头或查询参数密钥转发至第三方源站。
- 远程 MCP 连接的新增、编辑、启停与删除仅允许在设置页内完成，不得通过聊天工具或外部回调静默变更连接配置。
- 精选预设目录不得硬编码任何真实 API Key 或私有凭据。

## 验证要求

改动远程 MCP 模型、客户端、管理器、处理器、投影器或设置界面后，必须运行对应离线回归测试：

- 传输协议、URL/请求头/查询参数校验与命名：[remote_mcp_client_test.dart](../../test/services/mcp/remote_mcp_client_test.dart)
- 精选现实服务预设目录与端点匹配：[curated_mcp_presets_test.dart](../../test/services/mcp/curated_mcp_presets_test.dart)
- 存储隔离、TurnHarness 集成、确认挂起与断开撤销：[remote_mcp_manager_test.dart](../../test/services/mcp/remote_mcp_manager_test.dart)
- 处理器参数校验、注解审批映射、错误映射与上下文投影：[remote_mcp_tool_handler_test.dart](../../test/tools/handlers/remote_mcp_tool_handler_test.dart)
- 设置目录交互、脱敏展示、单工具开关与删除确认：[mcp_catalog_panel_test.dart](../../test/widgets/settings/mcp_catalog_panel_test.dart)

## 相关文档

- [架构总览](project-architecture-overview.md)
- [本地 Agent 执行边界](agent-loop-boundaries-and-decoupling.md)
- [工具批量调用与并发边界](tool-batching.md)
- [会话上下文管理](session-context-management.md)
- [Skill 与宿主动作边界](skill-and-host-actions.md)

# 会话后端边界

## 目标与范围

每个会话在创建时绑定一个执行后端，执行期间归属不变。Standard 只提供本地 Agent。Labs 可连 DSH，允许两类会话并存。模型供应商和执行后端独立选择，使用 DeepSeek 模型不启用 DSH。

## 产品装配

- `lib/main.dart` 直接调用 `startApp`。`lib/main_labs.dart` 传入 `labsOverrides()`。两者由 `AppBootstrapScope` 在第一次创建容器时完成装配。首帧、异步初始化、设置和控制器共享同一容器。
- 公共代码提供可选的 `productSettingsProvider`、扩展 ID 集合、按 ID 解析的 `additionalBackendProvider` 和新建默认值。DSH 凭据、协议、连接、历史投影和设置只允许在 `lib/labs/`。Standard 依赖闭包由 `tool/check_product_imports.dart` 检查。
- 注册表在容器内保持稳定，按命令读取最新连接。界面订阅 `sessionAvailabilityProvider`。可用、未连接、当前产品不支持和绑定无效分别处理。只有可用状态才可下发命令。授权仍由当前执行单独校验。
- Labs 通过只读请求验证连接。切换或断开宿主时重置新建偏好、待决项、流式预览和历史游标，废弃原连接的展示代次。旧审批即使具有相同事件 ID 也不能确认新请求。

## 分层

```mermaid
flowchart TD
    UI[聊天 UI] --> Commands[ChatController 会话命令]
    Commands --> Registry[ChatBackendRegistry]
    Registry --> Local[LocalAgentSessionBackend]
    Registry --> Other[Labs DshSessionBackend]
    Local --> Harness[AgentRunManager 与 TurnHarness]
    Harness --> Processor[AgentEventProcessor]
    Processor --> LocalStore[本地轮次、事件与消息]
    Processor --> Projections[会话的时间线、发送状态与预览]
    Commands --> History[ChatSessionCoordinator]
    History --> LocalStore
    Other --> OwnedRuntime[backend 自有运行时与历史]
    Other --> Sink[ChatBackendPresentationSink]
    Sink --> Projections
    Projections --> UI
```

`ChatBackendRegistry` 按持久化的后端 ID 解析 `ChatSessionBackend`，后者提供执行命令和历史读取接口。`ChatBackendSession` 同时携带应用会话 ID 与不透明 backend session ID。执行、交互 ID 均由 backend 创建并由原 backend 消费。

外部后端通过 `ChatBackendPresentationSink` 将历史页、消息更新、流式预览、执行状态和待决交互写入绑定会话的投影。删除会话后展示代次变化，旧回调失效。本地后端通过 [AgentEventProcessor](../../lib/controllers/agent_event_processor.dart) 和[时间线投影](streaming-message-preview-and-projection-pipeline.md)更新展示。

## 持久化归属

- `chat_groups.backend_id` 确定会话 backend；`backend_session_id` 仅保存 backend 侧标识。
- 初始默认值是 `local_agent`。[Labs](../../lib/labs/labs_product.dart) 仅在连接验证通过且用户显式开启后将新对话默认交给 DSH。更换连接会重置该偏好。版本 18 及更早的数据库升级到版本 19 时，为现存会话填充 `local_agent`，不重建历史表。
- backend ID 在会话生命周期内固定。当前没有更改 backend ID 的 UI 或迁移 API。
- 本地 Agent 的消息、turn、step、event 和恢复点由本地存储管理。
- 其他 backend 的 transcript 与运行状态由 backend 自己持有。应用侧通用 timeline message 是展示投影，不代表其他 backend 必须写入本地 transcript 表。
- 只有缺少外部引用的旧本地记录才允许补全默认后端。未知 ID 保留原值，缺失 ID 却有外部引用、标为本地却有外部引用或宿主绑定损坏时拒绝执行。不可用记录允许查看状态并另开本地对话，禁止自动改绑、回放或把外部请求交给本地 Agent。
- DSH 绑定保存宿主标识与会话 ID。端内标识不含临时端口，远端使用 origin。连接令牌仅保留在进程中。端内宿主的自定义 API Key 由 Labs Android Keystore 加密保存，旧偏好中的密钥仅在安全写入成功后移除。远端连接要求 HTTPS，设备回环允许 HTTP。两种产品的数据库、附件、偏好、记忆和小应用存储依靠不同 Android 应用身份隔离，升级不会把旧记录复制给 Labs。
- 端内运行时按载荷摘要保存。升级先复制宿主数据到独立目录，默认预设和会话目录验证成功后才原子切换活动版本。启动失败时仅在 Node 摘要匹配且旧运行时符合当前工具策略的情况下回退。进程退出通知按运行 ID 校验，旧运行的通知不能断开新连接。已验证版本运行期间发生故障时不得自动恢复旧数据快照。

## 行为与能力

`ChatBackendCapabilities` 描述停止、Steer、Queue、工具确认、结构化回答、分页、附件和流式 preview 能力。输入区、确认入口和分页操作按当前会话能力启用。本地草稿保留本地能力。外部草稿固定创建时的宿主身份，落库前后都要检查连接归属。

[本地适配器](../../lib/services/chat_backends/local_agent_session_backend.dart)转发发送、停止、审批和追问回答。[会话协调器](../../lib/controllers/chat_session_coordinator.dart)负责加载、分页与删除。本地历史通过 `LocalChatHistory` 或数据库读取，外部历史交给对应的后端加载。删除本地记录由协调器和存储完成。

[DSH 后端](../../lib/labs/dsh/dsh_session_backend.dart)的停止命令调用 `cancel`。删除会话时清理观察、重连和待决交互。移除本地会话记录不能保证远端任务已停止或远端历史已删除。

其他 backend 可采用不同执行状态和交互类型，通过 opaque execution/interaction reference 与通用 presentation model 暴露给 UI。待处理面板按会话汇总后端请求和本地投影，按题目与审批计数。每页使用对应的交互组件，提交仍绑定原请求，面板收起不改变执行状态。

## 回归要求

调整会话后端时应覆盖下列行为。

- 本地 Agent 的 send、stop、确认、回答、并发会话、分页、preview takeover 和启动恢复继续通过真实 `TurnHarness` parity 测试。
- 旧库升级保留消息、turn 和等待中的审批状态，既有行继续绑定本地 Agent。
- fake backend 与本地会话可在同一 ProviderContainer 交替运行。fake 的 history、执行状态、交互、停止与迟到事件按 session 隔离，且不写本地 turn/event 表。
- backend 缺少能力时对应操作不可触发。新建本地草稿仍保留本地 Agent 原有能力。

详细阶段门槛见[双 Agent 后端改造计划](../superpowers/plans/2026-11-22-dual-agent-backend-implementation-plan.md)。

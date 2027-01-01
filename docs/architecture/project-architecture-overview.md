# 项目架构总览

## 从哪条链路开始

[Standard](../../lib/main.dart) 和 [Labs](../../lib/main_labs.dart) 共用 [startApp](../../lib/bootstrap/start_app.dart)。`AppBootstrapScope` 持有启动容器，首帧后装配 `AppRuntime`。只有 Labs 入口安装 [labsOverrides](../../lib/labs/labs_product.dart)。选择 DeepSeek 模型只改变模型请求的配置。DSH 会话另有执行后端和历史所有者。

```mermaid
flowchart TD
    UI["聊天页与 Riverpod 投影"] --> Controller["ChatController 与协调器"]
    Controller --> Owner{"按会话解析后端和可用性"}
    Owner -->|本地| Local["LocalAgentSessionBackend"]
    Owner -->|Labs 外部会话| DSH["DshSessionBackend"]
    Owner -->|未连接或绑定无效| Block["保留记录，拒绝执行"]
    Local --> Run["ChatSendCoordinator / AgentRunManager"]
    Run --> Harness["每次执行创建 TurnHarness"]
    Harness --> Context["SessionContextService"]
    Harness --> Planner["AgentPlannerService"]
    Planner --> Model["协议适配器与运行时"]
    Harness --> Tools["工具策略与执行器"]
    Harness --> Events["本地事件与步骤"]
    Events --> Projection["AgentEventProcessor 与会话投影"]
    DSH --> Gateway["DSH 网关持有执行与历史"]
    Gateway --> Sink["绑定会话与连接代次的展示接口"]
    Projection --> UI
    Sink --> UI
```

Android 两个产品有独立应用 ID、私有存储和系统授权。公共 Activity 负责附件、语音、通知等应用能力。最近照片按用户授权读取，两版均保留系统选图。只有 Labs 编译 Android DSH 宿主。见[会话后端边界](chat-session-backend-boundary.md)与[产物检查](../ci/README.md#android-隔离验收)。

## 请求生命周期

1. **确认归属。** [ChatController](../../lib/controllers/chat_controller.dart) 通过[注册表](../../lib/services/chat_backends/chat_backend_registry.dart)按会话绑定派发命令。发送、恢复、停止、分页和审批必须使用原会话及当前有效连接。切换页面只改变正在查看的会话。
2. **预留本地主任务。** [AgentRunManager](../../lib/services/agent_run_manager.dart) 按会话保留主任务，默认允许两个执行尝试并发。[ChatSendCoordinator](../../lib/controllers/chat_send_coordinator.dart) 处理发送事务与终态。等待用户决定时保留任务、释放执行额度。恢复使用新的 `runId` 和执行依赖。详见[本地执行边界](agent-loop-boundaries-and-decoupling.md)。
3. **准备决策。** [TurnHarness](../../lib/services/turn_harness.dart) 按当前轮次重建[模型上下文](session-context-management.md)，调用 `planNextDecision()`。主模型的 API 风格优先使用显式配置，缺省时按 URL 解析。协议转换和传输由[模型适配与运行时](provider-adapter-runtime-and-live-matrix.md)负责。
4. **执行或挂起。** [工具注册表](../../lib/tools/default_tool_runtime_registry.dart)提供工具与能力信息。[执行器](../../lib/services/decision_tool_call_executor.dart)按[工具批量调用与并发边界](tool-batching.md)处理调用、授权和交互。普通工具结果回到下一轮决策。仅当满足明确请求、结果验证和结束条件时，才可直接以工具产物完成交付。最终文本经过 [TurnVerifier](../../lib/services/turn_verifier.dart) 检查。
5. **持久化与展示。** [事件和步骤](append-only-transcript.md)保留调用、结果、追问与最终回答的区别。[事件处理器](../../lib/controllers/agent_event_processor.dart)推动[流式预览](streaming-message-preview-and-projection-pipeline.md)和[工具展示](tool-presentation-event-boundary.md)。中断后只恢复可编辑内容或明确待决的交互，禁止自动重放外部动作。

## 数据与能力的归属

| 范围 | 负责内容 |
| --- | --- |
| 产品 | 可装配的后端、平台宿主、服务与交付渠道。Standard 的依赖闭包不得包含 Labs |
| 会话 | 后端绑定、[模型运行配置](../../lib/services/session_runtime_config_service.dart)、历史、摘要、队列、草稿和[阅读位置](../../lib/providers/chat_reading_position_providers.dart)。抽屉按会话筛选任务，浏览不得触发授权。未读标记跟随已交付的本地消息，按消息 ID 核销 |
| 本地轮次与执行尝试 | `turnId` 标记持久化轮次和原模型绑定，`runId` 区分执行尝试。启动仅恢复有事件和步骤支持的本地交互。迟到的回调不得修改新的执行或其他会话 |
| 工作区与全局资产 | [文件沙盒](file-sandbox-architecture.md)管理工作区、记忆和技能。共享目录不授予其他会话的历史访问权。原生图片副本只在冷启动时按创建登记、跨会话引用和文件版本回收 |
| Skill 与宿主动作 | [Skill](skill-and-host-actions.md)定义可复用流程。宿主动作负责执行需要应用、系统或外部服务介入的操作，按轮校验预装 Skill 的激活与用户授权 |
| 宿主能力复用 | [宿主能力复用规范](host-capabilities-and-ai-native-reuse.md)要求将设备、系统与外部现实能力沉淀为共享宿主层，在安全边界内默认投影到 Agent 工具、Answer UI 行动、小应用与系统入口，并保持双端契约与门控一致 |
| 远程 MCP | [远程 MCP 边界](remote-mcp-boundary.md)管理自定义 Streamable HTTP 服务、动态工具发现、按连接代次与修订绑定的执行授权，以及密钥隔离 |
| HTML 成果 | `create_visualization` 在消息中展示。`create_application` 保存后由用户打开，数据按实例隔离。宿主校验声明、前台归属和用户确认，脚本不能调用 DSH |
| 原生富回答界面 | [Answer UI 渲染框架](answer-ui-framework.md)以独立包 `packages/answer_ui` 通过 6 端口契约向最终回答提供可拆卸的流式原生组件、媒体桥接与纯文本投影 |
| 排障与回归 | [日志](logging.md)记录运行过程。个人移动端开启后仅传输白名单诊断字段，按启动和会话检索。[CI 回归清单](../ci/README.md)将历史故障关联到实际执行的断言 |

[文档导航](../README.md)列出各模块的验证入口、实施计划与历史依据。

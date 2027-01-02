# 工具展示事件与渲染边界

## 执行、投影与展示

同一调用可以产生多个执行阶段，时间线只展示用户需要的部分。隐藏、合并或展开某个阶段不得改写步骤状态、模型可见记录或用户授权。

| 层次 | 职责 |
| --- | --- |
| 执行 | `TurnHarness` 与工具执行器记录调用、结果、交互和步骤状态。[AgentEventProcessor](../../lib/controllers/agent_event_processor.dart) 将正式事件投影为所属会话的界面消息 |
| 阶段事件 | [ChatTimelineProjectionService](../../lib/services/chat_timeline_projection_service.dart) 从调用、确认和结果消息重建 [ToolPresentationEvent](../../lib/models/chat/tool_presentation_event.dart)，提取中断轮次及待决交互 |
| 时间线块 | [ToolPresentationBlockProjector](../../lib/services/tool_presentation_block_projector.dart) 按调用关联阶段，结合注册的可见性规则生成工作流块和结果块。作品由 [ArtifactTurnResolver](../../lib/services/artifact/artifact_turn_resolver.dart) 解析并汇入同一时间线 |
| 展示 | [ToolUiRendererRegistry](../../lib/services/tool_ui_renderer_registry.dart) 提供专属渲染器，未匹配或返回空值时使用通用展示。[TurnPresentationPolicy](../../lib/services/presentation/turn_presentation_policy.dart) 决定如何组织连续过程和独立成果 |

`ToolPresentationEvent` 只用于展示。它带有工具名、轮次、阶段、来源消息、时间、结构化数据，以及可用的步骤和调用标识。它不能替代 [transcript](append-only-transcript.md) 或步骤账本，也不得用于重新执行工具。

## 调用关联与终态

- 阶段包括 `proposed`、`awaitingConfirmation`、`running` 和 `result`。同一轮内按工具名和调用标识关联，优先使用 `providerCallId`，缺失时使用 `stepId`。两者均缺失时，只有唯一可确认的工作流才允许接收结果，可结合资源 ID 或路径排除歧义。
- 相同工具的并行调用必须分开。结果接管对应工作流的位置，迟到进度不得让已结束的调用重新运行。中断只关闭未完成步骤，已经取得的结果继续保留。
- 专属成果可以接管成功结果。失败、取消和未执行仍须保留明确状态，不能被成功路径的隐藏规则吞掉。用户取消、已发起分享与外部操作成功必须使用实际返回的语义。
- `ask_user_question` 由交互链路处理，回答写入对应步骤和事件。提问、待确认操作及其结果必须按身份配对。浏览历史、展开步骤、折叠过程与重建卡片都不能提交答案或授予权限。

## 渲染器与过程分组

[注册入口](../../lib/providers/chat_dependency_providers.dart) 分别为工作流和结果选择渲染器。`visibilityForPhase` 控制阶段是否进入普通时间线块。新增展示应复用阶段事件和调用关联规则，不得由各个控件扫描整段历史或直接解析提供方增量。

`ToolPreparationRenderer` 标识为后续操作提供规范的工具。`ToolDeliveryRenderer` 标识直接承载交付结果的渲染器。智能或详细阅读模式仅改变过程的展示，不能改变回答、附件、待确认操作和独立交付物的归属。思考和正文在同一消息中时，可以拆分展示，必须保留原消息。

[来源汇总](../../lib/services/presentation/turn_sources.dart) 分别记录回答中引用的链接与本轮成功读取正文的页面。`web_search` 候选可提供标题，不能仅凭候选将页面标为已读。`fetch_webpage` 须有实际提取的内容才算读取。

成功加载 Skill 指令时，时间线独立展示实际读取的 Skill 名称。目录查询和复用结果保留在执行过程中。斜杠调用的回执绑定触发加载的用户消息，拥有独立展示标识。点按回执时按记录的 Skill ID 和安装路径打开详情，查看动作只读取安装内容。

## 可视化作品与小应用

| 交付目标 | 规范与创建工具 | 时间线行为 |
| --- | --- | --- |
| 内联可视化 | `create_visualization__guideline`、`create_visualization` | 支持 HTML 或 SVG，按[流式预览规则](streaming-message-preview-and-projection-pipeline.md) 展示中间状态，成功后由作品块接管 |
| 独立小应用 | `create_application__guideline`、`create_application` | HTML 参数流只表示创建进度，成功后展示打开入口。创建和历史回放均不得加载或运行应用代码 |

两类工具按交付目标区分，共用[源码发布流程](../../lib/tools/handlers/artifact_source_publisher.dart)与[工作区文件存储](file-sandbox-architecture.md)。规范调用只显示准备状态，不能把模型使用的规范正文当作用户交付物。可视化的流式与保存版本必须使用本轮成功工具返回的同一组受限照片引用。

作品创作规则与 WebView 行为必须通过共享默认值、显式 HTML 语义和实测布局保持对齐。源码编辑基于解析后的标记结构，脚本诊断使用 JavaScript 引擎。不得根据题材、元素名、形状、颜色、兄弟节点数量或位置推断意图；场景示例保留在测试中，通用创作指南不绑定具体控件类型；评审时需核对初始构图以及每项交互是否服务用户需求。

[ApplicationPage](../../lib/pages/application_page.dart) 在用户主动打开后核验所属会话、已保存的创建结果、实例、源文件与声明模块。[ApplicationSession](../../lib/services/application/application_session.dart) 核对当前前台页面、请求身份和能力策略，按操作要求获取用户确认。失效回调不得继续操作。重新创建同名应用拥有独立实例，编辑既有源文件保留原实例。

[ApplicationLifecycle](../../lib/services/application/application_lifecycle.dart) 从所属会话的成功结果恢复应用身份。对原路径的成功 Edit 或 Write 在当前回复显示入口，同一轮多次修改合并为最后一项。较早入口收为历史记录，打开时读取当前源码。删除源文件后入口显示不可用，重建同一路径不得恢复原身份。

仅显式指定 `replaces_source_path` 且通过所属会话当前应用校验的创建可以替代旧实例。旧入口指向仍可用的最终替代实例，旧源码和私有数据保留，旧应用仍可从对话文件主动打开。新实例使用独立数据空间。不得按名称或 ID 推断替代关系。时间线必须依据完整会话的生命周期状态启用打开操作。状态读取期间保留进度，读取失败提供重试。

## 仅交付成果的结束条件

`final_delivery` 表示模型显式请求以工具成果结束本轮。保留提供方原始调用用于回放，执行工具前移除该控制字段。满足以下条件时，[TurnDelivery](../../lib/services/turn_delivery.dart) 与 [TurnHarness](../../lib/services/turn_harness.dart) 才允许省去额外正文轮次。

1. 本批最后一次调用显式设置 `final_delivery: true`，且整批只含 `create_visualization` 或 `generate_image`。
2. 每个调用都有唯一对应的成功结果，作品标识与路径或生成图引用通过相应校验。当前没有待接收的本轮引导。
3. 执行仍有效，步骤全部完成且不含独立应用创建。应用保存回执进入正常收尾规划，应用卡可在正文就绪前打开。仅成果校验验证本地具备可展示的结果，设备绘制另由宿主验证。

满足条件时，空正文的终止事件携带 `deliveryOnly` 和 `resultSequences`。事件处理器完成交接，不插入空白回答。其他情况按主循环继续计划、等待交互或处理失败。展示层不得从正文措辞或卡片数量推断执行已经结束。

## 验证要求

- [阶段投影](../../test/services/tool_presentation_block_projector_test.dart) 与[过程展示](../../test/widgets/turn_presentation_test.dart) 核对交错调用、缺失标识、中断、失败可见性和展开行为。
- [应用生命周期](../../test/services/application/application_lifecycle_test.dart)与[创建工具](../../test/tools/handlers/create_application_tools_test.dart)核对更新合并、替代归属和删除。
- [仅交付成果](../../test/services/turn_delivery_test.dart)、[作品解析](../../test/services/artifact/artifact_turn_resolver_test.dart)、[应用打开](../../test/pages/application_page_test.dart)及[宿主会话](../../test/services/application/application_session_test.dart) 核对结果配对、回放、拒绝和会话失效。

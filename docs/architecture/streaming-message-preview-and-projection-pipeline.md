# 流式消息预览与投影管道架构

## 事件与归属

本地 App Agent 用两类事件描述一轮对话。`StreamingMessageEvent` 描述仍在接收的消息与内容块。`ChatEvent` 描述已经产生的用户输入、模型决策、工具与交互事实以及最终回答。预览可用于反馈进度，不能授权工具、提交结果或判定本轮已经结束。

```mermaid
flowchart LR
    A["协议运行时与适配器"] --> B["StreamingMessageEvent"]
    B --> C["StreamingDecisionAccumulator"]
    C --> D["完整 ModelTurnDecision"]
    D --> E["TurnHarness"]
    E --> F["ChatEvent"]
    B --> G["按会话排队的 TurnProjectionDispatcher"]
    F --> G
    G -->|预览| H["RuntimeStreamingPreviewProjector"]
    G -->|正式事件| I["AgentEventProcessor"]
    H --> J["预览状态"]
    I --> K["界面消息与运行中草稿"]
    J --> L["ChatTimelineProjectionService"]
    K --> L
```

- [协议运行时和适配器](provider-adapter-runtime-and-live-matrix.md) 负责提供方数据块、标识及增量格式的转换。[ConfigurableHttpLLM](../../lib/models/llm/configurable_http_llm.dart) 通过 `StreamingDecisionAccumulator` 汇总决策。主循环只按完整决策推进，禁止根据未完成的工具参数执行。
- [AgentPlannerService](../../lib/services/agent_planner_service.dart) 为预览补充 `streamGroupId`、`streamRunId`、`streamTurnId` 与 `streamTraceId`。[启动装配](../../lib/bootstrap/start_app.dart) 按发起会话和执行编号分派，不能以当前选中的聊天代替原会话。
- [外部会话](chat-session-backend-boundary.md) 由所属后端提供消息与预览快照。[RiverpodChatBackendPresentationSink](../../lib/providers/chat_backend_providers.dart) 按会话替换状态，拒收会话失效后的回调。外部数据不得为了显示预览而进入本地执行循环。

## 提交、接管与清理

1. [TurnProjectionDispatcher](../../lib/services/turn_projection_dispatcher.dart) 在每个会话内串行处理两种事件。预览出队时重新校验 `runId`，已失去执行权的回调不得写入新一轮。
2. [RuntimeStreamingPreviewProjector](../../lib/services/runtime_streaming_preview_projector.dart) 按 `messageId` 和 `contentBlockId` 累积思考、正文与工具参数。新消息开始时，同一轮中较早的消息仍可保留。[预览控制器](../../lib/providers/chat_ui_providers.dart) 逐事件消费并合并高频状态发布，控件不直接解释提供方增量。
3. [AgentEventProcessor](../../lib/controllers/agent_event_processor.dart) 顺序处理正式事件，更新所属会话的消息、草稿和发送状态。正式回答抵达时不整批清空预览，以免抹去其他仍在流式生成的内容。
4. [ChatTimelineProjectionService](../../lib/services/chat_timeline_projection_service.dart) 按 `logicalId` 让正式块接管相应预览。即使同一执行的迟到增量仍存在于预览状态，也不能覆盖或重复显示已经接管的内容。已保存作品和被跳过的可视化调用只撤下对应预览。
5. 本轮接收[立即引导](agent-loop-boundaries-and-decoupling.md)并重新规划时，`discardPlannerPreview` 清除尚未提交的预览，保留已提交消息及本轮 Trace。执行结束释放处理器时清理运行时状态，等待交互与异常中止须分别记录。

## 历史、实时状态与恢复

- `chatTimelineProjectionProvider` 将 `prepareHistory` 整理出的历史与当前草稿、预览合并。会话、消息列表或投影服务变化时重建历史。修改消息必须发布新列表。实时块的身份、顺序和接管关系不变时可复用排列位置，不得修改已发布的投影快照。
- `visibleTimelineProjectionProvider` 在单独浏览历史页时只投影该页已保存的消息。待答问题、待确认工具与后台进度沿用最新会话状态。翻页、滚动和展开过程均不产生授权。
- 原始预览块不得写入 `chat_events`、`chat_turn_steps` 或模型上下文。进程异常恢复有单独的文本检查点，只保留本轮可见回答正文，不保存思考或工具参数。[ChatTurnRepository](../../lib/repositories/chat_turn_repository.dart) 核对本地会话和轮次后，可把未完成正文标为中断。不得自动重放调用、延续授权或将片段当作完成答案。

## 内容展示

正文进入可绘制视口后才记录首次可见时间，离屏预建不计入。该记录描述展示时点，不证明用户已阅读。流式 Markdown 仅在解析器确认的顶层块边界复用已完成部分。交互组件、正文媒体引用、跨段引用定义和块级公式需要完整文档。复制、摘录与朗读由完整正文生成可读文本，保留图注。

本地 Agent 的最终正文可使用顶层 [answer-media 围栏](../../lib/models/chat/answer_media.dart)，把本轮成功工具回执中的照片或图解放到相关段落旁。[投影服务](../../lib/services/presentation/answer_media_projector.dart)按执行轮次和结果标识解析引用，一项成果由首个有效位置接管。照片在阅读区域内按原始宽高比完整展示，过高的照片按可用高度等比缩小。加载失败时保留紧凑提示、图注和来源，取不到结果时保留图注。独立交付和未引用的图解沿用成果栏。正文引用的解析与展示属于界面投影，消息原文、工具回执与执行记录分别保存。

[RuntimeArtifactPreviewParser](../../lib/services/artifact/runtime_artifact_preview_parser.dart) 只为 `create_visualization` 解析内联作品预览。HTML 预览提取可绘制片段，排除脚本。预览与保存结果复用本轮成功工具返回的[受限照片引用](../../lib/services/artifact/artifact_search_photos.dart)。`create_application` 参数流只更新创建状态，禁止把应用代码作为内联预览执行。两类工具的最终展示见[工具展示边界](tool-presentation-event-boundary.md)。

## 验证要求

- [分派测试](../../test/services/turn_projection_dispatcher_test.dart) 和[模拟执行集成测试](../../test/services/simulated_turn_projection_integration_test.dart) 核对交错事件、同轮多条消息、迟到增量与正式消息接管。
- [投影服务测试](../../test/services/chat_timeline_projection_service_test.dart) 和[流式投影测试](../../test/providers/streaming_timeline_projection_test.dart) 核对历史复用、等待状态、作品替换、跳过调用与照片引用范围。
- 排查首个数据块、正文可见或作品交接耗时时，按[日志与 Trace](logging.md) 区分模型、执行、投影与绘制阶段。

## 长内容反馈

图解首帧前和应用参数生成期间，聊天列表使用原生代码输入卡片；悬浮状态可显示实际收到的参数字符数。满宽模糊笔画不包含真实源码或可读关键字，字符数不是完成百分比，也不代表已保存或已渲染。超过二十秒没有内容增长时暂停书写并显示等待新内容；恢复增量后回到生成状态。原始参数增量驱动等待判定，不得仅以可渲染 HTML 边界作为进度。停止、完成和切换拥有者时清理反馈计时。

流式 HTML 不执行脚本，复杂内容可能需要完整生成后显示。WebView 就绪等待与 JavaScript 更新分别限时；更新超时使旧控制器失效，自动恢复最多一次，迟到结果不得覆盖新控制器。

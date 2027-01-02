# 本地 Agent 的执行边界

[项目架构总览](project-architecture-overview.md)中的 Standard 与 Labs 共用本地 Agent。本文描述本地会话和无界面任务的执行。会话命令先按[会话后端边界](chat-session-backend-boundary.md)校验归属。Labs 的 DSH 会话由 DSH 持有历史和运行状态，连接失效时禁止改交本地执行。

## 一次请求由谁负责

| 边界 | 入口 | 必须保持的行为 |
| --- | --- | --- |
| 会话路由 | [ChatBackendRegistry](../../lib/services/chat_backends/chat_backend_registry.dart)、[LocalAgentSessionBackend](../../lib/services/chat_backends/local_agent_session_backend.dart) | 发送、停止、恢复与确认都使用原会话的绑定。当前页面选择不改变执行归属 |
| 应用编排 | [ChatSendCoordinator](../../lib/controllers/chat_send_coordinator.dart)、[ChatInteractionCoordinator](../../lib/controllers/chat_interaction_coordinator.dart) | 建立发送事务，保存输入与交互，驱动执行并处理终态。禁止在控制器内另写规划循环 |
| 运行调度 | [AgentRunManager](../../lib/services/agent_run_manager.dart) | 每个会话最多保留一个主任务，跨会话共享有限的执行槽位。执行尝试有独立的 `runId` |
| 依赖装配 | [start_app.dart](../../lib/bootstrap/start_app.dart)、[turnHarnessFactoryProvider](../../lib/providers/chat_dependency_providers.dart) | 每次发送或恢复都创建新的 `TurnHarness`、规划器与工具执行依赖。会话队列、存储与共享文件资源按各自作用域协调 |
| 本地循环 | [TurnHarness](../../lib/services/turn_harness.dart) | 读取结构化事实，准备上下文，取得决策，执行工具或挂起，判断继续或结束 |
| 展示 | [AgentEventProcessor](../../lib/controllers/agent_event_processor.dart)、[TurnProjectionDispatcher](../../lib/services/turn_projection_dispatcher.dart) | 按所属会话和执行尝试处理事件与预览。切换会话不会重定向在途回调 |

`groupId` 标识会话，`turnId` 标识持久化轮次，`runId` 标识一次执行尝试。一次交互恢复可以保留 `turnId` 并取得新的 `runId`。当前轮压缩后，执行尝试也可以切换到关联的接续轮。三种标识不得相互代替。

`TurnHarness` 是本地循环的唯一入口。提示、摘要与历史窗口可以改变模型看到的内容，不能定义停止或恢复规则。数据库读写通过[轮次](../../lib/repositories/chat_turn_repository.dart)、[步骤](../../lib/repositories/chat_turn_step_repository.dart)和[事件](../../lib/repositories/chat_event_repository.dart)仓库完成。判断待决状态不能只扫描 `ChatMessage.payloadJson`。

由模型选择工具或根据中间结果继续规划的任务，无论是否有界面，都必须进入 `TurnHarness`。同一循环通过 `AgentPlannerService.planNextDecision` 请求模型决策，再运行获准的工具并处理后续规划。业务入口只负责装配输入、工具和预算，以及交付结果。连接和协议探测、摘要、记忆判断与网页内容提取等固定用途请求使用各自的既有入口，由宿主确定请求和结果校验规则。

[模型推荐](../../lib/services/model_recommendation_runner.dart)也从 `TurnHarness.runTurn` 进入，使用任务私有存储、工具集合和截止时间。[应用级控制器](../../lib/services/model_recommendation_controller.dart)按供应商保留任务状态，经 `AgentRunManager.startDetached` 与聊天共用执行槽位。任务使用独立身份，不占用聊天会话的主轮次归属。报告从任务轮次中已记录的成功工具结果取得。显式保存时按当前目录版本和供应商配置校验。

## 发送、挂起与恢复

1. 已落库的会话在启动异步执行前通过 `AgentRunManager.start` 同步保留主任务。其他会话可以并发，同一会话的新输入进入追加输入流程。等待调度的执行与等待用户处理的交互分别管理。
2. 新轮从 `TurnHarness.runTurn` 进入。工具授权和问题回答分别通过 `resumeAfterConfirmation` 与 `resumeAfterQuestionAnswered` 回到同一循环。恢复之前重新核对会话、轮次、待决步骤和用户操作。
3. 工具确认或问题挂起时，持久化相应状态与步骤，释放执行槽位，保留会话主任务。已持久化的等待项可以在启动后恢复。`resume` 只接续匹配的等待项，取消尚未调度的恢复尝试需保留原等待项。
4. 停止按 `runId` 取消执行尝试及其规划请求。工具在异步准备后、实际派发前必须重新检查取消状态。支持协作取消的写操作在提交前再次检查。每项未派发的调用按原步骤结算，已完成的操作照实记录。运行中的任务完成清理后再释放槽位，启动时禁止自动重试外部动作。

Standard 的[个人助手交办](../superpowers/specs/2026-12-30-personal-assistant-delegation.md)要求宿主提供 SQLite 事务与私有文件存储。交办必须先在来源会话与工具步骤下持久化，再通过[发送协调器](../../lib/controllers/chat_send_coordinator.dart)显式发往任务所属本地会话。接收回执与执行结果分别读取，已接收输入仅在目标轮次持久化后绑定。执行会话使用独立上下文和受限工具目录。接续按助手拥有的任务 ID 路由。打开个人助手、回执或任务详情不得自动提交输入。启动时标记未领取请求中断，禁止重放。

个人助手的人格文件仅作为其主会话的补充偏好，不得进入交办子执行或通用 Agent 文件工具访问范围。修改人格文件沿用与其他文件编辑相同的权限与确认策略，每次写入必须绑定文件版本，并在等待确认期间保留已绑定目标。

### 生成中的追加输入

本地首条输入等候执行槽时，按所属会话保存输入和附件的恢复记录。用户输入持久化后撤销这条记录。停止或重启后留下的输入仅允许编辑，禁止自动重发。启动时存储批量读取本地未完成轮次，仅可用同一会话和轮次中仍未结算的事件与计划步骤恢复交互。缺失的卡片允许重建一次，只有等待状态而无可操作证据时按中断处理。

[FollowUpDispatchQueue](../../lib/services/follow_up_dispatch_queue.dart) 按会话保留尚未接收的内容、附件和提交时配置。提交时选定的投递方式不随默认设置变化。

- 排队项在主任务结束后按顺序启动后续轮次。只有相邻且配置相同的输入可以合并。尚未领取的排队项可以改为立即引导。
- 立即引导在允许重新规划时可以中断未完成的 `PlannerRequest`。清除对应预览，已完成的响应和已启动的工具照常结算。未开始的调用按原步骤记录为未执行，不能越过授权或追问。
- 引导写入本轮事件后才确认接收。正常收尾时未被接收的引导按下一轮输入处理。停止、取消和进程中断后的草稿留给用户核对，禁止自动发送。

### 挂起轮次的模型

[模型绑定](../../lib/models/session/turn_model_binding.dart)记录原提供方、模型、协议、服务地址指纹与主模型推理强度，禁止写入密钥或服务地址原文。新选择对后续轮次生效。接续时保留原绑定，确认或提交答案前重新解析并核对。原主模型不可用时保留交互，允许恢复配置后重试或主动结束本轮。不得先执行工具再发现协议不匹配。

辅助模型不可用时不得擅自改发。普通聊天仍可使用主模型，暂停依赖辅助模型的记忆和压缩，网页工具只读取原文。含图请求仅在轮次完成后才允许写入运行时图片输入支持记录。

模型推荐的排队和运行状态以调度器分配执行槽为界。停止只影响对应供应商的任务，迟到结果不得覆盖用户已经恢复的输入。

## 一次规划与执行

1. [SessionContextService](session-context-management.md) 按会话构建预算和本轮可见输入。当前轮压缩成功后从新边界准备接续轮，不能继续使用旧请求。
2. [AgentPlannerService.planNextDecision](../../lib/services/agent_planner_service.dart) 组装系统提示、运行时信息和可见工具。工具描述来自 `ToolDefinition.descriptionForModel`，参数遵循 `argumentSchema`。执行端仍需检查策略、可用性和授权。
3. [模型适配层](provider-adapter-runtime-and-live-matrix.md) 通过 `BaseLLM.planTurnDecision` 返回 `ModelTurnDecision`。模型协议、原始流事件、请求超时和传输重试停留在适配层。预览只消费规范化流事件。
4. `TurnHarness` 先保存助手快照和必要的中间文本。[DecisionToolCallExecutor](../../lib/services/decision_tool_call_executor.dart) 按依赖、工具权限与并发条件处理批次。每个调用都要有独立结果，过滤、取消、未执行与执行失败必须可区分。详见[事件与步骤约束](append-only-transcript.md)。
5. `AskUserQuestion` 通过 [QuestionCheckpoint](../../lib/services/question_checkpoint.dart) 合并同批连续问题，保留每个原调用与步骤。挂起前只允许已获准且独立的本地读取，不能跨越写入、外部调用、授权或其他依赖。用户提交或明确跳过后逐项记录结果。
6. 工具结果通常进入下一轮规划。[TurnVerifier](../../lib/services/turn_verifier.dart) 检查正文结束条件，包括是否有待决动作、未完成步骤和可交付的正文。含独立应用创建的执行段通过正文结束路径收尾，已保存的应用入口可立即展示。允许仅交付成果的批次只含 `create_visualization` 和 `generate_image`。只有最后的调用明确请求 `final_delivery`、整批符合 [TurnDelivery](../../lib/services/turn_delivery.dart) 校验且没有待接收引导，才可以写入 `deliveryOnly` 终态并省去额外的文字回合。

[网页查询预算](../../lib/services/web_lookup_budget.dart)按实际运行 `web_search` 或 `fetch_webpage` 的决策批次计数。同批并行调用只占一轮，审批恢复和压缩接续保留计数，接收新的用户补充后重置。超出[配置上限](../../lib/models/agent/agent_loop_limits.dart)的查询按未执行结算，不得阻断其他工具或冒充检索结果。见[预算测试](../../test/services/web_lookup_budget_test.dart)。

本地聊天的[执行预算](../../lib/models/agent/agent_loop_limits.dart)限制一个用户任务的规划轮数和工具执行数。接续轮继承前一轮已用额度。批次按剩余工具数接纳调用，超额调用必须按原调用标识结算为未执行。独立的执行时限覆盖一次活跃的运行和其中的压缩接续。等待用户回答或确认不占用活跃时限，恢复后获得新的时间窗口。到达时限后停止等待规划，并在已启动的工具批次结算后停止派发。

[工具重复失败拦截](../../lib/services/tool_failure_guard.dart)按当前用户输入、工具名和规划轮计数。同工具出现三轮失败后暂停该工具，后续规划仍可使用其他工具和已有结果。同一轮的多个失败只计一次，达到上限前该工具在一轮中成功且无失败时重置。取消、策略拒绝和未执行等回执不计数。审批恢复和压缩接续保留计数，新一轮输入或已领取的用户引导重置。模型仍提交已暂停的调用时，必须按原调用标识结算为未执行。仅提出暂停调用时允许一次纠正，未取得其他工具回执便重复时必须以失败结束。服务请求的暂态重试仍由各自的传输层负责。

## 展示和观测

- [聊天投影](../../lib/providers/chat_ui_providers.dart) 用 `chatTimelineProjectionProvider` 提供实际最新状态。`visibleTimelineProjectionProvider` 可以只展示历史窗口，历史翻页不得恢复过期的授权。
- [pendingDecisionBatchesProvider](../../lib/providers/pending_decision_providers.dart) 合并本地最新问题、确认请求和当前会话的后端待决项。收起面板、查看历史或切换页面均不构成授权。
- [应用内通知](../../lib/providers/task_notifications.dart) 从持久化轮次和个人任务结果取得会话、轮次与消息标识。当前阅读面由会话归属、导航覆盖状态及阅读位置共同判定。结果和待回应事项只能在用户主动打开通知时导航，待回应必须按原请求校验。应用内收件箱独立于系统通知权限。
- [流式预览](streaming-message-preview-and-projection-pipeline.md)、[工具展示](tool-presentation-event-boundary.md)和[日志](logging.md)可以观察执行过程。禁止根据界面消息、展示文案或 trace 是否存在来决定重试、执行或恢复。

## 验证要求

- [模型入口边界测试](../../test/scripts/model_execution_boundary_test.dart)在离线回归中检查生产代码的规划入口引用，覆盖业务直接调用和方法引用两种绕过路径。
- [运行管理测试](../../test/services/agent_run_manager_test.dart) 验证跨会话调度、挂起、恢复和取消。
- [循环测试](../../test/services/turn_harness/) 与[工具批次测试](../../test/services/decision_tool_call_executor/) 验证逐调用结算、授权边界、追加输入和结束条件。
- [接续轮测试](../../test/services/turn_harness_auto_compaction_restart_test.dart) 验证压缩后的轮次切换。
- [模拟集成测试](../../test/services/simulated_turn_projection_integration_test.dart) 优先使用可控的规划与工具结果，连通真实执行、事件处理和投影，协议兼容性单独验证。
- [只读子任务与 Eval 基准](../../test/services/agent_eval_suite_test.dart) 验证 `workspace_files`、`workspace_explore` 与 `web_research` 三类只读档位、每轮分阶段配额、辅助模型优先路由、来源防幻觉核验及[报告基线对比](../../scripts/compare_agent_eval.py)。

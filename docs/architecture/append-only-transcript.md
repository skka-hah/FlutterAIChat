# 本地 Agent 的追加式事件与步骤

本文约束[本地 Agent 循环](agent-loop-boundaries-and-decoupling.md)的规划、工具调用、交互和恢复。外部会话的历史由对应后端持有，参见[会话后端边界](chat-session-backend-boundary.md)。

## 各层记录的事实

| 对象 | 持久化载体 | 职责 |
| --- | --- | --- |
| [ChatEvent](../../lib/models/chat_event.dart) | `chat_events` | 按轮内 `sequence` 追加输入、助手快照、调用、结果、交互与终态。后续决策从这里回放本轮 |
| [ChatTurn](../../lib/models/chat_turn.dart) | `chat_turns` | 维护会话归属、执行状态、停止原因和运行时信息 |
| [ChatTurnStep](../../lib/models/agent/chat_turn_step.dart) | `chat_turn_steps` | 维护各调用的参数、状态、结果、等待点以及对应的提供方标识 |
| [会话上下文](session-context-management.md) | `session_context_snapshots` | 保存已覆盖范围的压缩摘要和边界。后续输入从边界之后继续读取 |
| 时间线 | `messages` | 承载展示、历史浏览与交互投影。禁止直接以时间线重建模型请求 |

运行时允许更新轮次和步骤的状态。事件记录按顺序追加，禁止为了缩短请求而改写既有调用与结果。压缩改变后续读取的边界，不能把摘要插入聊天历史。

## 从一次决策到下一次请求

1. [TurnHarness](../../lib/services/turn_harness.dart) 追加实际接收的用户输入。待领取、取消和中断恢复的草稿不能提前记为已提交。
2. [AgentPlannerService.planNextDecision](../../lib/services/agent_planner_service.dart) 通过 `BaseLLM.planTurnDecision` 获得 `ModelTurnDecision`。若决策包含 `raw_assistant_message` 和协议类型，先写一条 `assistantTurnSnapshot`，保存 `apiStyle` 与 `rawAssistantMessage`。工具前的可见正文另存为 `assistantPlannerMessage`，供时间线展示。
3. [工具执行器](../../lib/services/decision_tool_call_executor.dart) 记录调用与步骤。提问和授权分别使用 `assistantQuestionPrompt` 与 `assistantToolConfirmation`，等待用户时保留原调用的身份。
4. 执行或交互完成后，按每次原调用的 `providerCallId` 记录 `toolResult`、`toolError` 或 `userInteractionResult`。同一轮的不同规划决策可能重用标识，关联时还要核对所属决策、轮次与步骤。
5. 下一次规划调用 [SessionContextService.transcriptCarriers](../../lib/services/session_context_service.dart) 构建模型输入。需要结束时再写 `finalAnswer`。仅成果交付的空正文终态带有 `deliveryOnly` 标记，展示结果由对应的事件序号确定。

### 模型回放

| 事件 | [PlannerContextCarrier](../../lib/models/context/planner_context_carrier.dart) |
| --- | --- |
| `userMessage` | `SyntheticCarrier.user`，包含输入和文档节选，图片单独附带 |
| `assistantTurnSnapshot` | `RawAssistantCarrier`，保留提供方原始助手消息中的正文、工具调用和协议结构 |
| `toolResult`、`toolError` | `SyntheticCarrier.toolResult`，使用原调用 ID 和结构化结果投影 |
| `userInteractionResult` | `SyntheticCarrier.toolResult`，使用原调用 ID 和交互结果正文 |
| `assistantPlannerMessage`、`assistantToolCall`、提问、确认、流式增量和 `finalAnswer` 等 | 仍有展示或诊断用途。规划回放不把这些片段另外拼成第二份助手消息 |

`ModelTurnDecision.providerState` 可携带生成快照所需的原始消息，`ChatTurn.providerStateJson` 还保存运行时上下文。它们不能替代已追加的事件。禁止传入 `previous_response_id` 等续传标识来删减回放内容，禁止把原始调用改写成助手摘要。

[PlannerInvariantValidator](../../lib/models/llm/planner_invariant_validator.dart) 检查助手快照的协议与当前协议一致。`currentTurnRunning` 为 `false` 时还会拒绝缺少结果的调用。运行中的请求允许存在暂未结算的调用，执行器和交互恢复路径仍须保证逐项配对。缺少 `providerCallId` 或结果正文时不会生成对应的工具结果载体。提供方的响应 ID 不能代替调用 ID。

## 逐项结算

- 工具回执的结构化 payload 来自 [ToolResult.toJson](../../lib/models/tool/tool_result.dart)。`summary` 和事件 `content` 用于紧凑展示。规划输入由 [ToolResultContextProjector](../../lib/services/tool_result_context_projector.dart) 根据 `toolName`、`status`、`data` 与 `errorMessage` 生成。缺少可用数据时使用明确的空结果或失败说明，禁止拿展示文案冒充事实。
- 调用被过滤或未开始执行时，使用 `skipped` 步骤、`tool_not_executed` 和原因结算。遇到交互挂起时，允许延后写回尚待配对的结果。拒绝授权必须说明未执行。无法确认结果的调用保留不确定状态，不得声称外部动作已完成。
- 普通派发和审批恢复必须使用所属执行的停止信号。工具在分派前停止，或在受保护的文件提交点前退出时，以 `turn_cancelled` 结算原调用。回执必须携带原步骤和供应商调用标识，且不得增加执行或失败计数。
- [QuestionCheckpoint](../../lib/services/question_checkpoint.dart) 的合并表单只用于交互。回答或明确跳过后，原请求逐项写回 `ChatTurnStep.resultJson` 和交互事件。禁止把合并后的表单 ID 作为新的工具调用 ID。
- 冷启动发现未结算的轮次时，读取所属会话和轮次已持久化的终答。成功或失败终答复用已有消息标识，缺失时补建时间线投影。仅成果交付按成功结算。恢复只补齐投影和轮次状态，保留原事件。
- 已停止或进程中断的历史走[只读投影](../../lib/services/interrupted_turn_context.dart)，不重放未闭合的原生调用链，不继承授权。

## 删除范围

追加规则适用于保留中的记录。删除普通问答必须验证所属本地会话、完整单轮与用户消息引用。多输入、工具链、接续轮及活跃会话不得拆删。存储同时移除对应消息、附件引用、轮次和事件，并使相关上下文快照失效。整组删除只处理所属本地数据，禁止清扫共享工作区或代删外部服务历史。

SQLite 连接必须启用外键，删除在事务内提交。Web 持久化删除意图后即从读取中排除相应记录，并按意图继续清理。已删除消息的 ID 不得重新关联旧附件。验证见[删除一致性用例](../../test/storage/question_answer_deletion_test.dart)。

## 回归入口

- [协议和配对校验](../../test/models/llm/planner_invariant_validator_test.dart) 覆盖协议不匹配、运行中的等待项和已结束的未配对调用。
- [会话上下文测试](../../test/services/session_context_service_test.dart) 与[结果投影测试](../../test/services/tool_result_context_projector_test.dart) 核对实际载体、摘要边界和结构化回执。
- [执行器测试](../../test/services/decision_tool_call_executor_test.dart) 与[循环测试](../../test/services/turn_harness_test.dart) 验证并发、跳过、等待和恢复。
- [冷启动回归](../../test/repositories/chat_turn_recovery_test.dart) 覆盖 SQLite 与 Web 的终答投影缺失、重复恢复和压缩接续恢复。
- 变更请求格式还需按[提供方适配与实测](provider-adapter-runtime-and-live-matrix.md)核对真正发出的请求。分别构造缺少响应 ID、缺少调用 ID 和缺少原始助手消息的输入。缺少响应 ID 不能改变完整事件的回放，缺少配对数据时不得伪造调用或回执。

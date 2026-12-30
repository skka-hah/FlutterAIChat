# 本地会话的上下文管理

[本地 Agent](agent-loop-boundaries-and-decoupling.md) 按 `groupId` 管理上下文和压缩边界。工作区只决定文件访问范围，多个会话使用同一工作区也不能共享历史、摘要或授权。外部会话使用[所属后端](chat-session-backend-boundary.md)的历史。

## 规划输入

[SessionContextService.preparePlannerIteration](../../lib/services/session_context_service.dart) 在每次决策前构建一次上下文，用同一份状态评估预算和准备请求。工具返回、交互恢复或收到已接收的追加输入后重新构建。若发生当前轮压缩，只返回压缩结果，在接续轮按新边界准备请求。

[AgentPlannerService](../../lib/services/agent_planner_service.dart) 组织系统提示和必要的历史检索提醒。系统提示包括基础规则、阶段差异和运行时段落。用户自定义系统提示只能作为补充。后续输入按以下顺序组织。

| 输入 | 来源和边界 |
| --- | --- |
| 运行时用户上下文 | 当前工作区、平台和可用技能置于历史之前 |
| 历史摘要 | 当前会话最近有效的 `session_context_snapshots` 记录，包含已压缩区间的 `summary_text` |
| 近期历史 | 快照边界之后选取的已完成轮次和符合条件的中断记录 |
| 当前轮 | 当前轮尚未被快照覆盖的事件。接续提示放在这些事件之前，工具进度和图片提醒按需附加 |
| 规划时钟 | 每次规划读取精确到秒的本机时间并附 UTC 数字偏移。已绑定的本地轮次将变化的纯时钟采样放在用户输入或已结算工具批次之后，并在同进程的近期原生回放中保留其位置。采样相同无需重复添加。超出保留上限时，最新时间放在请求尾部。时钟采样只在进程内保留 |
| 请求尾部提醒 | 在回放之后按需附加最新时钟采样、允许使用的记忆和历史窗口提示。提醒不得写入会话历史、轮次或摘要 |

历史摘要、近期历史和当前轮覆盖范围必须互斥。`covered_until_turn_id` 记录轮次边界。同一轮内还有 `covered_until_event_id` 时，仅回放该边界之后的事件。禁止直接发送 UI 的 `messages`。时间线可以显示 `contextBoundary` 压缩标记，不能写入摘要正文。

## 同一份事件的不同投影

- **模型回放**使用 `SessionContextService.transcriptCarriers`。用户输入与带调用 ID 的工具或交互结果生成 `SyntheticCarrier`。`assistantTurnSnapshot` 生成 `RawAssistantCarrier`，承载原始助手消息。独立保存的 `assistantPlannerMessage`、`assistantToolCall` 和 `finalAnswer` 不会重复插入请求。配对与缺失数据的处理见[追加式事件与步骤](append-only-transcript.md)。
- **文本投影**由 [SessionContextProjector](../../lib/services/session_context_projector.dart) 提取用户输入、工具结果与交互结果，供摘要、估算和检查使用。它不重建原生助手消息。压缩已完成的历史时，额外将已交付的非空正文标为历史助手回答。仅交付成果的空事件和未完成的正文不能充当已交付答案。
- **工具语义**由 [ToolResultContextProjector](../../lib/services/tool_result_context_projector.dart) 从结构化结果提取。工具需在 `data` 中保存继续决策所需的路径、标识、返回内容和失败细节。`summary` 只承担紧凑展示。`create_visualization` 和 `create_application` 返回稳定的 `sourcePath`，创建应用只表明文件已保存，不能声称代码已运行。后续 `Write` 和 `Edit` 仍走真实工具回执。禁止另设 `contextText`、`toolResultText` 或 `additionalContextMessages` 绕过事件记录。

新增事件类型必须分别检查模型回放、文本投影、预算、压缩、恢复和时间线，不能只改其中一种表示。

## 历史窗口与中断

普通请求按时间向前分批读取事件。空轮次不占窗口名额。[默认窗口](../../lib/models/session/context_compaction_config.dart)给近期原文分配有效输入预算的 10%，有合格历史时至少保留最近一轮。超过六轮后，仅用剩余空间向前连续扩展，最多共 24 轮。遇到更早的附件或预算不足就停止，扩展窗口本身不应触发摘要。

快照和原文之间存在未覆盖区间时，只在预算允许且可使用 [search_chat_history](../../lib/tools/handlers/search_chat_history_tool_handler.dart) 的请求中提示历史边界。字面检索每次最多返回 10 条命中。范围检索可按 `earliest` 或 `earlier` 获取最多三组已完成文字问答，按时间正序返回首问和最终回答节选，可能省略中途修订。两种方式都受工具访问策略和本次请求之前的历史边界限制。

手动停止（`cancelled_by_user`）和进程退出（`app_process_interrupted`）的轮次由 [InterruptedTurnContext](../../lib/services/interrupted_turn_context.dart) 生成标明未交付的只读历史。普通规划、自动压缩与手动压缩共享此投影和快照边界。执行中、待授权、待回答、其他失败或原因未知的取消不走这条路径。

- 保留原问题、最近五项已提交补充或选择、最多十二条工具结果或错误节选、无回执的操作提示和明确标记的未完成正文。长任务优先保留外部操作和失败回执。裁剪与省略均需标记。
- 跳过思考、系统提醒、原生调用、工具参数、媒体内容和未提交的草稿。禁止重放中断的原生调用链、假定操作已经成功或沿用旧授权。

## 运行时信息

- [MemorySession](../../lib/services/memory/memory_session.dart) 绑定一次本地执行和辅助模型。跨对话召回与自动整理独立开启。辅助模型从当前用户消息和主题索引选择最多两个主题，召回内容只作为待核实线索。摘要生成后需重新校验已选记忆和使用权限。自动整理在主任务成功结束后异步执行，单次至多更新或创建一个主题。遵守设置、文件访问、忽略记忆、附件和本轮已操作记忆等限制。不得把附件或工具输出发送给记忆辅助请求。
- [DocumentInput.context](../../lib/services/attachments/document_input.dart) 在当前轮和历史回放中使用同一份文档节选与截断标记，将文档内容标识为外部数据。图片单独进入图片协议。未发送的分享内容和恢复草稿不进入模型请求。
- [网页查证提醒](../../lib/services/prompt/web_lookup_reminder.dart) 和[重复调用提醒](../../lib/services/prompt/repeat_tool_reminder.dart) 根据当前轮可见事件生成，附在工具结果之后，计入输入预算。候选网址不代表已核实的独立信源。重复调用可能是合理重试或轮询。提醒不能代表授权、改写工具回执或替代执行端策略，不能作为用户消息保存到历史或摘要中。

## 预算与观察

`SessionContextService` 优先按会话读取运行配置并通过 [SessionLlmConfigResolver](../../lib/services/session_llm_config_resolver.dart) 解析。预算估算拿不到会话配置时可以读取应用设置，再缺失时按模型名称估算。估算时的回退不允许改变实际请求绑定。

[ModelCapabilityResolver](../../lib/services/model_capability_resolver.dart) 同步读取本地覆盖、能力缓存和内置默认值。异步刷新优先采用本地覆盖，按需查询提供方元数据和目录，缺失字段使用默认值补齐。[ModelBudgetRegistry](../../lib/services/model_budget_registry.dart) 负责输出、推理和安全预留以及压缩策略。两者形成 [ResolvedModelBudget](../../lib/models/llm/resolved_model_budget.dart)。

[SessionTokenBudgetService](../../lib/services/session_token_budget_service.dart) 按以下口径评估输入。

1. 总窗口优先采用模型的 `contextWindowTotal`，缺省时使用策略窗口。扣除输出、推理和安全预留后，若提供方或策略另有输入上限，取较小值作为 `effectiveInputBudget`。
2. 从有效输入预算减去 `autoCompactBufferTokens`，将结果限制在零到有效输入预算之间，得到 `autoCompactTriggerTokens`。
3. `totalInputTokens` 汇总系统提示、运行时上下文、摘要、近期历史、当前轮及传入的工具定义预算。达到或超过自动压缩阈值时 `shouldCompact` 为真。

[SessionContextInspectorService](../../lib/services/session_context_inspector_service.dart) 仅在用户进入上下文用量详情时对其所属的本地会话做只读估算。读取当前已保存的摘要、相关轮次与事件，使用已加载的模型配置和本地能力资料。估算不得发起模型请求、刷新提供方资料、召回记忆、索引 Skill、压缩或写入会话。详情关闭或切换会话后释放订阅，结果只在所属会话的详情中显示。三个比例的分子均为估算输入量，执行时由正式预算评估决定是否压缩。

| 指标 | 分母 | 使用位置 |
| --- | --- | --- |
| `totalWindowUsageRatio` | 总上下文窗口 | [详情中的总占用与图格](../../lib/widgets/context_window/context_window_bottom_sheet.dart) |
| `effectiveInputUsageRatio` | 有效输入预算 | [详情面板](../../lib/widgets/context_window/context_window_bottom_sheet.dart) |
| `plannerInputUsageRatio` | 自动压缩阈值 | 详情面板的压缩压力指标 |

## 压缩与接续

1. 达到阈值后补齐快照边界之后的合格历史，先将较早轮次按时间顺序滚动压缩。历史摘要失败且原窗口低于有效输入上限时，继续使用原窗口，不推进边界。达到上限后也不得跳过尚未覆盖的历史。
2. 若仍需压缩当前轮，覆盖快照后的历史和当前轮到边界事件为止的前缀。[SessionSummaryService](../../lib/services/session_summary_service.dart) 优先提取 `<summary>` 正文，找不到该标签时使用去除首尾空白的返回文本。空摘要会失败。自动压缩沿用执行绑定，手动压缩按会话解析辅助模型，已配置的绑定失效时停止生成。
3. 若活跃轮摘要遗漏了不超过 1024 个 UTF-16 单元的原始短请求，快照保留原文作为参考并重算预算。按事件类型收集已提交的补充与问答选择，在剩余空间内最多保留估算 1024 个 token。从最新一项向前取完整记录，遇到放不下的记录即停止，再按原顺序写入。用户更新中不混入工具数据、运行时提示或授权。剩余预算可保留[有限的来源链接](../../lib/services/compacted_web_sources.dart)。取回过内容的网页优先，搜索候选与已取回的页面分别标记，不能据此宣称已核实。
4. 候选摘要在内存中保留。旧轮以 `completed` 和 `auto_compacted_continue` 结束，必须和创建关联的接续轮原子提交。接续轮承继逻辑任务的迭代数和工具调用数。`runtime_context` 记录前一轮编号和修订信息。运行归属切换至接续轮后，才能发布当前轮的摘要快照和边界事件。
5. 接续提示说明摘要中的任务仍待交付，应按最新要求继续。长请求在提示中保留首尾各 256 个 Unicode 码点并标记省略。提示计入预算，只在接续轮运行时使用。后续独立提问使用自己的执行状态。
6. 进程中断后，仅沿同一会话显式关联的接续轮恢复已提交的输入、问答选择、附件与步骤状态。接续轮即使尚无事件或快照也能根据已提交的关联恢复。草稿区分已有返回与结果未确认的操作，保留用户输入和可核对的步骤状态。恢复只生成可编辑草稿。

## 回归入口

[窗口选择与预算](../../test/services/session_context_service_test.dart)、[当前轮压缩](../../test/services/session_context_service_active_turn_compaction_test.dart)、[摘要绑定](../../test/services/session_summary_binding_test.dart)、[中断历史](../../test/services/interrupted_turn_context_test.dart)、[接续轮恢复](../../test/services/turn_harness_auto_compaction_restart_test.dart)和[上下文检查](../../test/services/session_context_inspector_service_test.dart)分别验证上述边界。

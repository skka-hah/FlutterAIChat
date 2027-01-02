# 模型协议、执行运行时与真实服务验证

[本地 Agent 循环](agent-loop-boundaries-and-decoupling.md) 只消费统一决策和规范化流事件。选择 DeepSeek 等模型供应商不会启用 Labs 的 DSH 会话后端。会话后端与模型协议的归属见[会话后端边界](chat-session-backend-boundary.md)。

## 请求路径

1. [AgentPlannerService](../../lib/services/agent_planner_service.dart) 调用 `BaseLLM.planTurnDecision`。请求包含 [PlannerContextCarrier](../../lib/models/context/planner_context_carrier.dart)、当前协议、可用工具和执行配置。[事件回放约束](append-only-transcript.md)规定哪部分输入可以进入模型。
2. [ConfigurableHttpLLM](../../lib/models/llm/configurable_http_llm.dart) 解析执行配置，调用 [PlannerInvariantValidator](../../lib/models/llm/planner_invariant_validator.dart)，选择适配器与运行时。它负责请求用途、预算、重试、超时、取消、日志和流式结果汇总。
3. [ApiStyleAdapter](../../lib/models/llm/adapters/api_style_adapter.dart) 描述协议能力，规范化请求选项，将载体映射到 [ProtocolRequestSpec](../../lib/models/llm/runtime/protocol_request_spec.dart)，把结果转换成统一决策。禁止在适配器中自行启动网络请求。
4. [ProtocolRuntimeRegistry](../../lib/models/llm/runtime/protocol_runtime_registry.dart) 按协议选择 [ProtocolExecutionRuntime](../../lib/models/llm/runtime/protocol_execution_runtime.dart)。运行时负责 SDK、HTTP、传输兼容和不同协议流事件的归一化。
5. 流式请求将规范化事件传给[预览管线](streaming-message-preview-and-projection-pipeline.md)与 [StreamingDecisionAccumulator](../../lib/models/llm/streaming_decision_accumulator.dart)。最终交给循环的对象是 [ModelTurnDecision](../../lib/models/agent/model_turn_decision.dart)。不得让控制器或 `TurnHarness` 解释提供方原始分片。

## 当前默认装配

| `ApiStyle` | 协议适配器 | 执行运行时 |
| --- | --- | --- |
| `chatCompletions` | [SdkChatCompletionsAdapter](../../lib/models/llm/adapters/sdk_chat_completions_adapter.dart) | [OpenAiChatCompletionsRuntime](../../lib/models/llm/runtime/openai_chat_completions_runtime.dart) |
| `responses` | [SdkResponsesAdapter](../../lib/models/llm/adapters/sdk_responses_adapter.dart) | [OpenAiResponsesRuntime](../../lib/models/llm/runtime/openai_responses_runtime.dart) |
| `anthropicMessages` | [SdkAnthropicMessagesAdapter](../../lib/models/llm/adapters/sdk_anthropic_messages_adapter.dart) | [AnthropicMessagesRuntime](../../lib/models/llm/runtime/anthropic_messages_runtime.dart) |

实际装配以 `ConfigurableHttpLLM` 的默认映射、运行时注册和 [LLMFactory](../../lib/models/llm/llm_factory.dart) 为准。Chat Completions 还可由已有偏好显式选中 `LegacyChatCompletionsAdapter`。它已标记弃用。新增能力应验证上表中的生产路径，仅通过同名非 SDK 实现的测试不能说明生产链路可用。

## Chat Completions 流式计时

运行时按 SSE 数据帧转交增量。仅独立的 `[DONE]` 标记结束协议流，正文中的同名文本保留。尾部用量帧可以没有候选消息，消费完事件后从 `cacheUsage` 读取，不写入会话回放。非流式 JSON 仍等完整响应。

Chat Completions 的 `finish_reason: length` 属于运行时诊断。该请求含工具调用或未生成可读正文时，规划以 `planner_output_truncated` 结束。截断批次的参数不进入执行或会话回放，当前请求不自动重试。纯文本输出和此前已保存的工具结果继续按会话投影规则展示。

`llm.first_chunk` 记录从规划请求开始到收到首个适配事件，可能包含重试等待。它与 HTTP 首字节、首段思考、首段正文和屏幕首次显示是不同时间点。排查时分别测量这些阶段，并区分工具参数生成与实际执行。用[增量交付测试](../../test/models/llm/runtime/chat_completions_incremental_test.dart)验证连接保持打开期间就能收到正文与工具参数。

## 会话绑定与协议选择

- 主规划请求优先使用 `runtimeConfigOverride`。缺省时读取应用设置。会话绑定的配置由 [SessionLlmConfigResolver](../../lib/services/session_llm_config_resolver.dart) 解析。
- [ApiProtocolResolver](../../lib/models/llm/api_protocol_resolver.dart) 为主规划、辅助文本、模型目录和[连接探测](../../lib/services/llm_model_test_service.dart)统一解析协议。已保存的 `apiStyle` 优先。缺省时识别 URL 路径中的协议后缀，没有已知后缀时使用 `responses`。流式传输、SDK 非流式传输和探测从同一规则构造请求路径，保留网关前缀。已知后缀与所选协议不同时按所选协议置换后缀。Anthropic Messages 在既有 `/v1` 之后追加 `/messages`。
- `ConfigurableHttpLLM` 会检查实际请求协议与当前轮的协议是否一致。助手快照也须匹配当前协议。禁止遇到不匹配就丢弃快照、忽略工具结果或换用其他提供方重新发送。
- 摘要、网页处理等辅助文本任务复用适配器和运行时。`_resolveSideRuntimeConfigFor` 优先使用 `sideRuntimeConfigOverride`，其次是主执行配置和应用设置。自动压缩与手动压缩需遵守[会话摘要的绑定规则](session-context-management.md)。

## 模型能力与预算

协议名称只决定消息格式与执行路径。某个上游是否支持流式或非流式请求、并行工具、图像、缓存提示和多轮回放，需要分别核实。

[ModelCapabilityResolver](../../lib/services/model_capability_resolver.dart) 解析能力事实，[ModelBudgetRegistry](../../lib/services/model_budget_registry.dart) 提供预算策略。请求和上下文压缩对同一运行配置使用 [ResolvedModelBudget](../../lib/models/llm/resolved_model_budget.dart) 的一致口径。

- [ModelProfileResolver](../../lib/services/model_profile_resolver.dart) 按字段合并保守预算、models.dev 参考资料、[内置模型资料](../../lib/models/llm/builtin_model_catalog.dart)、已保存的供应商发现资料、运行时供应商资料和本地覆盖。后者优先。未声明的能力保持未知。
- 内置资料必须使用明确的模型 ID，附官方来源和核对日期。移动别名的行为可能随上游变化。
- [ModelsDevCatalog](../../lib/services/models_dev_catalog.dart) 在启动后异步获取公开目录，使用本地缓存支持离线运行。原生端按公开目录的 ETag 复用未变化的快照。请求不得携带凭据、模型选择或聊天内容。参考资料仅匹配已核对的官方连接地址、协议和精确模型 ID。账号可用目录仍来自供应商接口，缓存中的参考资料须保留来源。获取失败时保留已有缓存。
- 启动时先提供缓存。没有可用缓存时立即尝试获取目录，有缓存时在上次成功检查满 24 小时后刷新。有效的 `200` 和对已有快照的 `304` 均须更新时间。发出请求前记录重试期限，失败后从失败时刻起至少等待 1 小时。冷启动继续遵守已保存的期限。
- 常用供应商预设使用经核对的官方地址与协议。用户保存连接时通过供应商接口发现可用模型。自定义代理地址不得仅凭模型名称套用官方目录。图片输出声明不得直接启用生图接口。
- 输入上限、输出上限与总上下文分别记录。只有输入上限时不得将其与输出上限相加推导总窗口。预算策略可以保守估算可用输入量。
- 供应商发现按所选协议发送认证信息。运行时官方资料按服务与模型缓存，失败时保留已有资料。更改服务地址或模型 ID 后必须清除对应的发现资料。
- 推理强度必须属于该模型声明的档位。未指定时保留上游默认值。适配器负责将选项映射为对应协议字段。工具不可用时不得向模型发布工具。
- 会话可保存主模型的推理强度覆盖。会话选择优先于模型默认设置，显式选择自动时使用上游默认值。未知档位仅允许用户明确选择的标准值，界面必须提示核对供应商支持情况。
- 生图能力与图片输入能力分别记录。本地聊天、默认模型与文本辅助模型共用同一套文本对话模型准入筛选；专用生图模型仅保留在生图设置与完整供应商目录中，支持图片输入的文本对话模型正常保留。生图使用显式选定的供应商和模型，质量、尺寸、格式和背景受该模型的约束。当前生成入口使用 OpenAI Images 接口。资料中的编辑能力不代表应用已经提供编辑工具。

| 请求用途 | 输出上限来源 |
| --- | --- |
| `planner` | 默认使用 `plannerMaxOutputTokens`，显式启用推理档位时使用 `summaryMaxOutputTokens` |
| `summary`、`webpageProcessing`、`sideTask` | `summaryMaxOutputTokens` |

适配器接收 `LlmRequestOptions.maxOutputTokens` 并转换成协议字段。上下文窗口、预留区与压缩阈值见[会话上下文管理](session-context-management.md)。提供方对流格式、超时和 SDK 路由的差异不得影响工具授权或轮次停止条件。

## 验证要求

[公开目录测试](../../test/services/models_dev_catalog_test.dart)覆盖无凭据请求、缓存恢复、连接匹配、字段合并与推荐输入。[供应商表单测试](../../test/pages/provider_form_page_test.dart)核对预填地址、切换确认和保存时探测。[聊天导航测试](../../test/widgets/chat_top_navigation_test.dart)覆盖目录更新后推理档位与图片输入提示同步。

修改真实请求、适配器、运行时或协议选择时，应按以下顺序核验。默认离线测试不得依赖凭据或外网。

1. 先跑 [ConfigurableHttpLLM 契约测试](../../test/models/llm/configurable_http_llm_test.dart)，再按变更补充 [SDK 适配器测试](../../test/models/llm/adapters/)和[运行时测试](../../test/models/llm/runtime/)。对照三种协议在通用地址或不同协议后缀下的本机 HTTP 回环，核对主规划、摘要、网页处理和探测的实际请求路径、认证头及请求体。协议与当前轮次绑定不一致时应在发出请求前拒绝。
2. 用 [live 脚本](../../scripts/run_live_llm_contract_tests.sh) 选择每种受影响协议的真实上游。脚本运行 [headless 集成测试](../../test/integration/chat_send_live/)。例如 `bash scripts/run_live_llm_contract_tests.sh --api-style chat-completions minimax-openai`。每个 `--api-style` 仅作用于紧随的提供方 ID。外部配置文件通过 `LIVE_LLM_LOCAL_DEFAULTS_PATH` 指定。
3. 独立检查首轮决策解析、工具调用与结果配对、追加回放和最终交付。普通文本通路成功不能覆盖工具回合、非流式摘要和待决交互。握手失败、超时与真实返回格式异常必须单独定位，按[日志约束](logging.md)保留脱敏证据。

### 测试矩阵的边界

[选择器](../../test/test_utils/local_test_provider_selector.dart) 读取显式指定的提供方并检查协议。[实测预期矩阵](../../test/test_utils/headless_live_provider_matrix.dart) 仅定义 `askUserInteraction`、`toolConfirmation`、`multiToolContinuation` 三项测试预期。未登记的提供方默认按 `required` 处理。

- `required` 要求模型稳定产出约定的结构化交互。
- `opportunistic` 允许该上游不一定触发目标交互。记录实际观察到的分支，不能据此认定未触发的路径已经通过。

矩阵只用于解释真实服务测试结果。禁止把供应商名称或测试预期写入运行中的工具选择、授权规则或 UI 分支。

## 流式进度与时限

传输层限制连接及数据空闲时间。统一模型入口另以非空正文、推理或工具参数增量刷新进度时限；签名、空增量和生命周期元数据不算内容推进。持续生成不得因单次流式请求的固定总时长被打断。每次尝试结束必须释放对应请求，迟到事件不得更新后续尝试。

整轮任务的执行预算由 TurnHarness 独立维护，不因内容增量续期；等待用户与执行时间遵循任务预算边界。生成超时不得表示工具已执行或成果已保存。

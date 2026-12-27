# Session 上下文管理架构

## 目标

本文档定义项目当前的 Session 上下文管理架构。
它说明同一个 `group` 内的多轮上下文如何进入 planner、何时触发压缩，以及为什么旧的消息裁剪策略已经被移除。

## 核心定义

### Session

当前项目中，一个 `group` 对应一个 Session 级上下文单元。
Session 代表“同一个会话容器下的完整连续上下文对话”。

### 三层边界

项目中的上下文相关数据必须保持三层分离：

1. UI 时间线层
   - 载体：`messages`
   - 作用：渲染用户可见聊天历史
2. Turn Ledger 层
   - 载体：`chat_turns`、`chat_turn_steps`、`chat_events`
   - 作用：记录单轮执行状态、tool step、turn transcript
3. Session Context 层
   - 载体：`SessionContextService`、`session_context_snapshots`
   - 作用：构建真正发给模型的 Session 上下文

基于这一层，项目还提供一个只读观察能力：

- `SessionContextInspectorService`
  - 作用：把当前真实 planner 上下文和预算保留区整理为 `ContextWindowSnapshot`，供主界面状态条和详情面板展示

任何新逻辑都不应再把 UI `messages` 直接当成模型输入，也不应把压缩摘要伪装成 UI 消息。

补充说明：

- 长期记忆属于 `runtime user context` 的一部分，和当前 `group` 的 session summary、recent working set、current turn transcript 分离。
- 记忆的 runtime 注入会先加载 `/memories/MEMORY.md` 索引，再通过 `side` 辅助选择少量 topic files。
- 记忆内容只作为线索使用；如果记忆提到文件、函数、flag 或 repo 状态，必须先验证当前观察。

## 组件

### SessionContextService

主入口，负责构建 planner 可见上下文。

`TurnHarness` 每次决策只调用一次 `preparePlannerIteration`，由同一份上下文计算预算并构建请求。触发当前轮压缩时只返回压缩结果，下一轮从新边界重建。工具返回、交互恢复和后续决策都重新读取上下文。

普通请求按时间向前分批读取最近已完成及已中断轮次的事件。没有有效内容的轮次不占窗口名额。默认原文窗口占可用输入预算的 10%，至少保留最近一轮。超过最近六轮后，只在剩余空间内连续向前扩展，最多共 24 轮。遇到早期附件或预算不足即停止，不因扩展触发压缩。

快照和原文之间有未覆盖的历史时，仅在预算允许且历史检索可用的请求中提示原文边界。提示不写入事件和摘要。达到压缩阈值后补齐快照边界之后其余符合条件的历史轮次，再按时间顺序生成摘要。摘要生成后重新校验本轮已选的记忆和使用权限，避免把期间删除或暂停的内容发给模型。

连续使用 `web_search`、`fetch_webpage` 后，下一次规划在本轮工具结果之后附一条临时提醒。`webLookupReminder` 从快照边界后的本轮事件统计连续决策轮数、成功搜索、去重的候选网址、成功读页和失败次数。提醒只包含统计和查证原则，计入当前输入预算，保留每个原始调用与结果的配对。候选网址不代表已核实的独立信源。用户追加指令、回答提问或执行其他种类的工具后，重新统计。提醒不作为用户输入落库，不进入历史或摘要，也不按次数禁用工具。

手动停止（`cancelled_by_user`）和进程退出（`app_process_interrupted`）的轮次，由 `InterruptedTurnContext` 生成一份标明未交付的只读历史。普通规划、自动压缩和手动压缩共享同一份投影和快照边界，计入历史预算。未完成的执行、授权和提问、其他失败、未知原因的取消都不会进入这一路径。

- 保留原问题、最近五项已提交补充或选择、最多十二条工具结果或错误的节选、仍无回执的操作提示和明确标记的可见未完成正文。长任务优先保留涉及外部操作或失败的回执，同时覆盖首尾和中间阶段。裁剪和省略均有标记。完整记录仍保留在原会话事件中。
- 只引用历史数据。跳过思考、系统提醒、原生调用、工具参数、媒体内容和未提交的草稿，不把片段当成正式回答或可执行的工具消息。新消息才是本轮请求，旧记录不携带执行权限。切换会话不共享进度。

历史检索工具 `search_chat_history` 在本会话内按原文字面检索，或在没有关键词时按时间取已完成的文字问答。范围 `earliest` 取最早几组，`earlier` 取指定轮次之前的几组。每次最多三组，以时间正序提供首问和最终回答的节选，可能不含中途选择和修订。读取仅限本次请求之前的内容，边界由宿主核验。工具访问策略对两种模式同时生效。

输出结构固定为：

- 历史 snapshot 摘要
- snapshot 边界之后的最近 working set
- 当前 turn transcript

补充约束：

- `history summary`、`recent working set`、`current turn transcript` 三段必须互斥
- 若 snapshot 命中了当前 turn 且存在 event 级边界，则当前 turn 只保留边界之后的 transcript 后缀
- active-turn 自动压缩后，会结束旧 turn 并立即切到一个新的 continuation turn；新的 planner 请求只依赖 `runtime user context + snapshot summary + continuation turn 新增 transcript`。如果活跃轮摘要遗漏了原始短请求（去除首尾空白后不超过 1024 个 UTF-16 单元），快照会将原文作为参考一并保留，并按合并后的内容估算 token。续跑仍以最新选择和已执行的进度为准。
- 压缩当前任务时，按事件类型收集用户实际提交的补充与问答选择。扣除摘要和续跑提示后，最多保留估算 1024 个 token，从最新一条向前取完整记录，按原顺序写入快照。遇到放不下的记录即停止，防止较早的要求覆盖新修订。工具数据、运行时提示和授权记录不参与此项保护。
- 接续轮通过 `runtime_context` 记录这组修订和前一轮编号。即使没有可保留的修订，仍保留编号供同一任务继续压缩和恢复草稿。正常请求从快照读取，不额外回放。后续独立提问不会继承该续跑状态。
- 恢复中断任务时，只沿同一会话显式关联的压缩接续轮读取已提交的用户输入、问答选择、附件和步骤状态。草稿区分已有返回与结果未确认的操作，不复制工具正文或授权，不自动发送或重新执行。

### SessionContextProjector

负责把消息和事件投影成模型可见上下文。

保留：

- 用户消息
- tool result / tool error 的紧凑文本
- ask-user-question 的提问与用户回答
- `assistantTurnSnapshot` 对应的 provider-native assistant message
- `assistantPlannerMessage` 对应的中间 assistant 文本（通过 carrier 路径继续参与后续 loop）

过滤：

- `toolExecutionStarted`
- `turnStatus`
- 其他纯内部过程噪音

说明：

- 当前代码实现已经保留 `assistantToolCall` 对应的 tool use 结构语义
- 文档中若出现“tool call 一律过滤”的旧描述，以当前实现为准，不再适用
- `create_visualization`、`create_application` 与后续 `Write/Edit` 仍按真实 tool transcript 进入上下文；当前架构不为 artifact 额外注入 summary-style 派生回传

### ToolResult 结果约定

`ToolResult` 当前正式 contract 只保留两类核心结果字段：

- `summary`
- `data`

两者职责固定如下：

- `summary`
  - 只面向 UI 时间线、tool result summary row、结果卡片等展示层
  - 也用于 transcript event `content` 的紧凑可读文本
  - 要求短、稳、易扫读
- `data`
  - 是 tool result 的唯一结构化结果真相
  - 面向后续 planner / Session 上下文投影
  - 承载搜索命中、网页片段、文件路径、动作标识、失败细节等真正可继续决策的结果

统一规则如下：

1. transcript payload 是 tool result 的唯一语义来源
   - `toolResult` / `toolError` 事件必须持久化 `ToolResult.toJson()`
   - `SessionContextProjector` 必须从 payload 解析结构化 `ToolResult`
   - planner-visible tool result 文本必须由统一投影逻辑基于 `toolName + status + data + errorMessage` 派生
2. `summary` 不得承担 planner 语义职责
   - 不允许再把 `summary` 回退成模型上下文文本
3. 不允许再引入 `contextText` / `toolResultText`
   - 也不允许保留另一个与 `data` 平行的 planner-facing 文本字段
4. 不允许再引入 `additionalContextMessages`
   - handler 不得绕过 transcript，直接附加另一份“给模型看的消息列表”
5. `TurnHarness` / orchestration 层不生成派生语义文本
   - orchestration 只持久化 transcript event `content`
   - 真实模型可见语义来自 payload 中的结构化结果投影

文件类工具推荐做法：

- 成功时：
  - 若后续模型还需要稳定路径，应把真实相对路径稳定写入 `data`
- 失败时：
  - 若后续恢复/继续决策仍需要路径、原因、约束，也应进入 `data`

artifact 相关补充：

- `create_visualization` 和 `create_application` 应把稳定 `sourcePath` 写入 `data`。应用回放只说明文件已保存和声明的模块，不能声称已实际执行。
- Session 上下文层不为 artifact 额外生成“摘要回投”文本；继续编辑所需的语义应尽量由真实 transcript 与结构化结果表达

实现与防漂移约束：

- 代码 contract 见 [`lib/models/tool/tool_result.dart`](../../lib/models/tool/tool_result.dart)
- transcript-only 约束见 [`append-only-transcript.md`](append-only-transcript.md)
- 本轮收口设计见 [`2026-05-04-tool-result-single-source-context-design.md`](../superpowers/specs/2026-05-04-tool-result-single-source-context-design.md)

### SessionTokenBudgetService

负责统一预算计算。

当前预算链路已经拆成两层：

1. capability facts
   - 由 `ModelCapabilityResolver` 解析
   - 来源顺序为：
     - 当前选中 model 的 local override
     - provider metadata cache
     - built-in fallback
   - 异步刷新顺序为：
     - local override
     - provider metadata
     - catalog
     - built-in fallback
   - provider metadata 或 catalog 若字段不完整，允许按字段级回退到 fallback，而不是整条来源作废
2. budget policy
   - 由 `ModelBudgetRegistry` 提供 `ModelBudgetProfile`
   - 负责 `reservedOutputTokens`、`reasoningReserveTokens`、`safetyMarginTokens`、`compactionConfig`

两层合并后的正式运行时结果是 `ResolvedModelBudget`：

- `capability`
  - 表示当前 model/provider/baseUrl 对应的上下文事实
- `policy`
  - 表示 app 内部的保守预算策略

`SessionContextService` 在构建 planner 上下文时，会优先从 `AppSettingsRepository.getLlmConfig()` 解析当前 runtime 配置，并通过 `SessionTokenBudgetService.resolveCachedBudgetForRuntime()` 读取 `ResolvedModelBudget`。
只有在拿不到 runtime 配置时，才退回按 `modelName` 的旧兼容预算路径。

正式输入预算公式：

```text
effectiveInputBudget =
  min(
    providerInputCap 或 +inf,
    maxContextTokens
      - reservedOutputTokens
      - reasoningReserveTokens
      - safetyMarginTokens
  )
```

正式自动压缩阈值：

```text
autoCompactTriggerTokens =
  effectiveInputBudget - autoCompactBufferTokens
```

其中 `plannerInputUsageRatio = estimatedPlannerInputTokens / autoCompactTriggerTokens` 是当前唯一正式主指标。

补充说明：

- `maxContextTokens`
  - 取自 `ResolvedModelBudget.maxContextTokens`
  - 即 capability `contextWindowTotal` 优先，缺省时回退到 policy `maxContextTokens`
- `effectiveInputBudget`
  - 由 capability `maxInputTokens` 与 policy 保留区共同裁剪得出
- `shouldCompact`
  - 现在严格由 `totalInputTokens >= autoCompactTriggerTokens` 判断
- `capabilitySource`
  - 会随 `SessionPlannerBudgetEvaluation` 一起输出，供 inspector/UI 显示当前预算事实来自 local override、provider metadata、catalog 还是 built-in fallback

### SessionSummaryService

负责把较早历史整理为稳定摘要。自动压缩沿用当前任务绑定的辅助模型。手动压缩按会话解析辅助模型，已配置的绑定失效时停止生成，避免把历史交给其他供应商。

压缩已完成的历史轮次时，除常规事件投影外，还会把该轮已交付的非空正文标为历史助手回答。仅交付成果的空事件、失败轮次和正在生成的正文不作为正式回答写入摘要输入。普通规划请求仍使用原始助手快照回放，不额外拼接这份正文。

当前使用 Claude 风格 continuation summary prompt：

- 输出要求包含 `<analysis>...</analysis>` 与 `<summary>...</summary>`
- 持久化时只保留 `<summary>` body
- summary 仍按一整块原始文本存储，不做字段级结构化解析

### SessionContextSnapshotRepository

负责读取与写入 `session_context_snapshots`。

第一版只关心每个 `group` 的最近有效 snapshot。

### SessionContextInspectorService

负责把当前会话的真实上下文窗口整理为 UI 可见快照。

输出重点包括：

- `plannerInputUsageRatio`
- 占总上下文窗口的比例
- 占 effective input budget 的比例
- planner 可见 segment 拆解
- `reserved output`、`reasoning reserve`、`safety margin`、`free headroom`
- 当前是否已经触发历史压缩
- 当前 budget capability source

UI 约束：

- 顶部模型面板内的用量环与颜色分级只看 `plannerInputUsageRatio`
- `totalWindowUsageRatio` 与 `effectiveInputUsageRatio` 只在 bottom sheet 中作为诊断值展示

### 长期记忆与文档输入

`MemorySession` 绑定一次本地执行和其辅助模型。跨对话召回与自动整理由用户分别开启。辅助模型从当前用户消息和主题索引中选出最多两个主题。召回内容只放入运行时上下文，明确标记为待核实线索。自动整理在主任务成功结束后异步执行，单次至多更新或创建一个主题。读写失败、设置关闭、明确忽略、当前轮已操作记忆或包含附件时跳过相关处理。主题内容和索引通过 `MemoryStore` 在记忆目录内管理。

文档附件保存的是可预览的文字节选及截断标记。当前轮的模型输入和历史重放均通过 `DocumentInput.context` 投影这些文字。文档内容标记为外部数据，图片仍交由图片协议处理。未发送的分享和恢复草稿不会进入模型输入。

## 存储模型

`session_context_snapshots` 字段：

- `group_id`
- `summary_text`
- `covered_until_turn_id`
- `covered_until_event_id`
- `estimated_tokens`
- `created_at`
- `updated_at`

其中：

- `covered_until_turn_id` 用来定义 snapshot 已覆盖到哪个 turn
- `covered_until_event_id` 允许同一 turn 内只覆盖到某个 event 前缀

构建 working set 时：

- `covered_until_turn_id` 之前的 whole turns 不再进入 planner
- 若当前 turn 命中 `covered_until_turn_id` 且存在 `covered_until_event_id`，只读取该 turn 的后缀事件

## 压缩触发

压缩的主触发器是 `totalInputTokens >= autoCompactTriggerTokens`，而不是固定消息数或固定 turn 数。

执行顺序：

1. 估算 system prompt、runtime user context、snapshot、recent working set、当前 turn transcript 的 token
2. 与 `effectiveInputBudget` / `autoCompactTriggerTokens` 比较
3. 若历史轮次压缩已足够缓解压力，则先滚动 summary 压缩历史
4. 若压力仍然来自当前 active turn，则把“snapshot 后的历史轮次 + 当前 turn 到边界 event 为止的 planner-visible 前缀”压成新的 summary
5. 旧 turn 以 `completed + stopReason=auto_compacted_continue` 收口，并立即创建 summary-only continuation turn 自动续跑
6. 对应的接续轮在摘要后加入运行时提示，说明摘要尚未交付，应依据最新要求继续完成任务。原始请求超过 1024 个 UTF-16 单元时，提示会保留首尾各 256 个 Unicode 码点并标注中间省略。提示计入输入预算，不写入快照、事件和聊天消息，后续独立提问不会继承。

如果历史摘要失败，且原本选中的上下文仍低于有效输入上限，本次决策使用原窗口继续，快照边界保持不变。输入已达到上限时，当前轮压缩仍需覆盖快照后全部尚未压缩的历史，不能跳过旧轮次推进边界。

## 为什么删除旧 context strategy

旧的 `context_strategies.dart` / `MessageContextStrategy` 只适用于“从单一历史消息列表中裁剪消息”的旧模型。

它已经无法正确表达当前架构的关键问题：

- UI 消息与模型输入分离
- tool / interaction 事件需要投影而不是原样回填
- 压缩边界应按 turn/交互闭环保护
- 压缩必须由 token 预算驱动
- 历史摘要需要独立持久化，不应混入 UI 时间线

因此旧策略已退役，不应重新引入。

## 实施约束

- 新增上下文逻辑时，优先扩展 `SessionContext*` 服务，而不是把逻辑塞回 `ChatService`
- 若需要新的上下文事件投影规则，先改 `SessionContextProjector`
- 若需要新的压缩判断，先改 `SessionTokenBudgetService`
- 若引入新等待态或 resumable interaction，必须同时考虑其是否进入 Session 上下文

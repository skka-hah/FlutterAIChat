# Flutter AI Chat

一个基于 Flutter 的 AI Chat 应用原型，聚焦多会话聊天、流式回复、工具调用、结构化交互，以及面向长对话与多步任务的 Agent 体验。

示例 APK 位于 [FlutterAIChat-public-release.apk](./FlutterAIChat-public-release.apk)。

适合关注这些方向的读者快速了解：

- Flutter 多端 AI 应用怎么做出不止于“聊天壳”的交互体验
- Tool Calling、结构化追问、恢复执行如何落到移动端 UI
- 长对话上下文、模型接入兼容和自动化验证如何一起演进

## Screenshots

- 可直接下载示例安装包：[FlutterAIChat-public-release.apk](./FlutterAIChat-public-release.apk)
- 当前界面示例覆盖了联网搜索、工具工作流和 artifact 可视化回答

| 联网搜索与答案整理 | 工具卡片与结构化工作流 | Artifact 可视化回答 |
| --- | --- | --- |
| ![联网搜索示例](./assets/readme/web-search.jpg) | ![工具工作流示例](./assets/readme/tool-workflow.jpg) | ![Artifact 可视化回答示例](./assets/readme/artifact-visual-answer.jpg) |

## 功能特点

- 多会话聊天：支持创建、切换、删除会话，并保留本地聊天记录
- Session 级运行时配置：provider / model 选择按 session 持久化；切换会话时会同步恢复该会话的运行时绑定
- 图片输入支持在手机上拍照、系统选图和授权后预览最近照片。可长按缩略图排序，发送纯图片或图文消息。支持 JPEG、PNG 与 WebP。图片理解取决于所选聊天模型。
- 多图在消息中成组排版，点开后可翻页、缩放。长按或右键点击生成图，或在全屏预览中点右上角的「…」，即可保存、分享或查看生成详情。生图使用独立的模型配置。原生端由 `ChatAttachmentStorageService` 在工具返回前保存生成图，事件和消息只记录附件信息。发送请求时 `ChatAttachmentHostFileResolver` 临时读取工作区用户图片，按草稿顺序交给协议适配器。
- 流式回复体验：支持流式生成、手动中断、生成中自动跟随与历史回看
- 回答正文可直接显示原生图表、指标、进度、时间轴和流程图。模型可以把 Markdown、滑块、分段选择和标签页组合起来，读数在设备上联动。「复制当前结果」导出当前组件可见的选项和读数。「复制全文」与引用使用可读文字，和历史回放一样采用初始值。
- 长对话上下文管理：不是简单拼接全部历史，而是按上下文预算保留近期内容并压缩较早历史
- 长期记忆：`/memories` 作为全局 file-based memory 目录，已完成存储层；运行时会自动加载 `MEMORY.md` 索引，并通过 `side` 辅助选择少量相关 topic files 注入 runtime user context，后台自动抽取作为后续环节补齐
- 对话过程可在设置中或长按过程标题切换。智能模式预览最近三步，回答完成后自动收起。详细模式默认展开，方便排查工具调用。两种模式都能点击标题单独展开或收起。
- 工具调用工作流：支持搜索、网页读取、文件类工具和结果展示，并可在执行前确认高风险操作
- 结构化追问与恢复：当模型需要补充信息时，可以在同一轮对话中发起问题卡片，等待用户回答后继续执行
- 可视化回答支持内联 HTML、SVG、Canvas 和 JavaScript。HTML 中已闭合的内容和带 viewBox 的 SVG 直属图形可在生成中逐步显示。同一组内的图形和文字等该组闭合后一起显示。列表滑动时暂存最新 HTML 片段，停下后继续绘制。完整页面接管时才运行交互脚本，依赖脚本的 Canvas 在此时绘制。Android 内联 WebView 使用原生混合合成，文档增长时按实际高度布局，避免拉伸旧帧。图内可点按或横拖，纵向滑动继续阅读聊天。点击标题旁的「展开」可放大查看或切换到源码。
- 可配置模型接入：支持 provider-first 的多提供方、多模型配置，并可在设置页测试模型连通性
- 可扩展 skills：支持安装、启用和停用本地 skills，为运行时 Agent 增加额外能力

## Engineering Highlights

- 分层式 Flutter 架构：将 UI、状态装配、聊天编排、工具执行、上下文管理和持久化解耦，便于持续扩展
- 冷启动 bootstrap 分层：`main.dart` 仅保留最小入口设置，重量级运行时装配延后到首帧之后执行，先渲染真实聊天页骨架和输入区启动态
- 面向 Agent 的执行基础设施：围绕 turn / step / event 建模，支持工具确认、结构化追问、挂起恢复和过程可视化
- 长对话上下文基础设施：内建 summary snapshot、token budget 控制和 recent-turn working set，兼顾连续性与成本
- 面向真实接入的验证链路：提供多 provider 兼容、live contract tests、Web 固定 origin 回归和 Android 真机 smoke 脚本

## 界面设计系统

- `lib/theme/app_theme_spec.dart` 定义 Claude 和 Olive Paper 的纸面、文字、操作、状态与图表色。两套都是浅色主题，主题 ID 和用户选择由 `AppThemeController` 管理。
- `AppTheme.fromSpec` 在应用根部通过 `AppComponentTheme` 统一按钮、输入、选择、列表、弹窗、进度与路由过渡。`app_control_style.dart` 提供排版和减少动态效果的入口。
- `lib/widgets/shared/` 提供跨页面的表面、导航按钮、状态徽标、分段选择、紧凑开关、表单、按压反馈和底部面板。调用方提供数据和回调，控件不持有业务状态。
- 回答里的图表和图解复用上述主题与控件。只有数据解析、图形绘制和局部联动属于轻组件层。

## 启动流程

- `runApp()` 前只做最小化系统初始化，避免把数据库、设置、LLM 运行时和工具装配都堆在冷启动首屏前
- 根节点通过 `AppBootstrapScope` 在首帧后异步装配 `AppRuntime`
- 启动期间直接渲染同一套真实聊天页 UI：
  - 消息区显示 skeleton，而不是单独的假启动页
  - 输入框可立即聚焦和编辑
  - 发送按钮在 bootstrap 完成前保持禁用
- bootstrap 完成后再接通运行时依赖，并触发会话列表加载

## 在手机上接着聊

- 新对话提供解释、润色、比较和规划入口。点选后只填写空白输入框，调试用例仍从开发工具打开。
- 已保存的会话在当前进程内独立保留文字、光标、命令和图片草稿。切换会话会结束临时录音，删除会话时释放对应草稿。侧栏可筛选会话标题，并显示各个会话已知的运行、待处理或失败状态。
- 本地 Agent 执行时，在输入框填写补充内容后点「追加」。选择「补充本轮」后，模型下次规划前会收到补充。如果本轮已来不及接收，则进入下一轮。「排到下一轮」会等待当前轮结束。待处理输入保存在内存中，实际接收后才写入聊天记录。
- 长按自己发过的消息可重新编辑，已完成的回答可引用追问。请求失败或中断时，可把对应问题放回输入框，检查内容、附件和模型后再发送。重新编辑不会覆盖已有草稿，也不会替用户重做外部操作。

## 正文轻组件

助手在 Markdown 正文中使用顶层 `component` 围栏，每块描述一棵 JSON 组件树。`lib/models/inline_components/inline_document.dart` 定义类型目录、数据校验、局部四则运算和文本导出。`lib/services/prompt/inline_component_prompt.dart` 从同一目录生成模型使用说明。`lib/widgets/inline_components/` 在完整块到达后调用 Flutter 原生渲染器，流式预览、最终消息和历史回放共用正文入口。

每棵树可用 row、column、grid、group 和 tabs 组织内容。输入的 id 只在树内有效，metric 和 progress 可以引用输入值。点选和拖动保存在当前界面，单条回答中的多个组件块互相独立。自定义绘图和复杂模拟由 `create_artifact` 承载。再次创建同名作品时会保存在独立文件中，历史卡片读取各自创建时记录的路径。直接编辑或删除已有文件仍然影响引用该文件的卡片。

## Agent Loop 架构

```mermaid
flowchart TD
    A["User Input"] --> B["ChatSendCoordinator"]
    B --> C["SessionContextService"]
    C --> D["TurnHarness"]

    subgraph Planner["Planner Layer"]
        D --> E["AgentPlannerService"]
        E --> F["LLM Provider Adapter"]
        F --> G{"Decision"}
    end

    subgraph Execution["Execution Paths"]
        G -->|Final answer| H["Assistant response"]
        G -->|Tool calls| I["Tool Policy"]
        G -->|Ask user| J["AskUserQuestion checkpoint"]
        I --> K["Tool Runtime / Executor"]
        K --> L["Tool result + transcript"]
        J --> M["User structured answer"]
    end

    subgraph Loop["Loop Control"]
        L --> N["TurnVerifier"]
        M --> D
        N -->|Continue| D
        N -->|Complete| O["Turn closed"]
        H --> O
    end
```

想看更完整的全局架构说明，可以从
[docs/architecture/project-architecture-overview.md](./docs/architecture/project-architecture-overview.md)
开始。

多会话运行由 [AgentRunManager](./lib/services/agent_run_manager.dart) 调度，默认执行额度为两个。在聊天抽屉切换会话时，生成与工具执行继续推进。等待确认或回答的 turn 保留会话占用并释放执行额度，恢复时获得新的 `runId`。启动时恢复审批和回答入口，并将上次进程遗留的运行标记为中断。详见[实施计划](./docs/superpowers/plans/2026-11-22-concurrent-agent-runtime-implementation-plan.md)。

每次运行独立创建 Harness、模型客户端与工具编排。跟进请求、文件读取记录、流式诊断和摘要计时器归属于各自会话。数据库、全局设置和实际文件写入在资源层协调。

聊天命令按会话固定的 backend ID 路由。本地 Agent 继续使用自己的 `TurnHarness`、运行池与 turn/event transcript；其他 backend 通过统一的 history、presentation 和 interaction 契约接入，不需要伪造本地 turn。既有会话升级后默认使用本地 Agent，当前不支持会话间迁移。详见[会话后端边界](./docs/architecture/chat-session-backend-boundary.md)和[双 Agent 后端改造计划](./docs/superpowers/plans/2026-11-22-dual-agent-backend-implementation-plan.md)。

原生调试版可在「设置 → 远端后端 → DSH 调试连接」输入电脑端 `dsh web --no-open` 输出的启动 URL，然后勾选「新对话使用 DSH」。从 DSH 源码启动时，在其仓库运行 `pnpm run dsh web --no-open`。没有手机时，在同一台电脑运行 `flutter run -d macos`，使用 DSH 默认的回环地址即可调试聊天页。手机调试时使用可从手机访问的宿主地址。启动凭证留在当前 App 进程内，重开 App 后重新连接即可访问已有的 DSH 会话。远程会话的消息与运行记录由 DSH 保存。详见 [DSH 远程后端首版计划](./docs/superpowers/plans/2026-11-24-dsh-remote-backend-v1-plan.md)。

带端内载荷的 Android arm64 调试构建会在「设置 → DSH 后端」显示「端内 DSH」。App 启动回环 Gateway，聊天仍通过同一 DSH 后端处理。新对话通过全局开关选择 DSH，已有会话按宿主身份绑定。端内数据存放在 App 私有目录，重启宿主后可继续读取。载荷构建与调试步骤见 [Android 端内 DSH 调试接入计划](docs/superpowers/plans/2026-11-28-dsh-android-host-plan.md)。

工具执行结果通过 [ToolResultContextProjector](lib/services/tool_result_context_projector.dart) 进入下一次规划。`Read` 保留行号、正文和分页边界，目录和搜索工具保留命中或空结果。提醒、日历和分享使用宿主实际确认的状态，区分打开应用、已复制、发起分享、用户取消和已创建。作品和生成图可供展示时，提示模型结合图文完成交付，是否已成功渲染需要单独验证。

## 文件沙盒

- Agent 看到的是以 `/` 为根的 file-native 沙盒路径
- 常用根目录包括 `/artifacts`、`/skills`、`/attachments`、`/memories`、`/tmp`
- `/memories` 是全局长期记忆存储目录，不属于当前 workspace；索引与 topic files 通过通用文件工具维护，运行时会按需注入 runtime user context
- 宿主真实路径只在内部使用，不会暴露给 Agent
- 多端物理存储位置不同，但 Agent 路径语义保持一致
- 详细约束见 [docs/architecture/file-sandbox-architecture.md](./docs/architecture/file-sandbox-architecture.md)

## Supported Tools

| Tool | Category | Purpose |
| --- | --- | --- |
| `ask_user_question` | Interaction | 发起结构化问题卡片，在同一轮对话中等待用户补充信息后继续执行 |
| `create_artifact__guideline` | Visualization | 提供当前主题变量、可用绘图能力和手机触控约束。构图与交互方式由模型按内容决定，[手势测试样例](integration_test/fixtures/artifact_mobile_examples.dart)仅用于测试 |
| `create_artifact` | Visualization | 生成自包含的 HTML 或 SVG。按 HTML 节点清理外部依赖、回填本轮工具提供的照片，保存前检查宿主 ID 冲突、重复 ID 及 UTF-8 字节数。脚本由 WebView 执行和诊断 |
| `skill` | Extension | 调用已安装并启用的 skill，扩展 Agent 的运行时能力 |
| `search_chat_history` | Context | 按关键词检索当前会话已保存的消息，返回命中处附近的文字和来源。排除当前提问、同轮补充和压缩后的续轮 |
| `web_search` | Web | 搜索网页与摘要，普通检索不请求图片描述 |
| `image_search` | Web | 按画面主体查找现有照片，复用 Tavily 搜索配置，按需获取最多三张带说明的候选图 |
| `fetch_webpage` | Web | 读取并处理指定网页，同时提取有说明的页面图片 |
| `ls` | File | 列出目录内容 |
| `glob` | File | 按模式匹配文件路径 |
| `grep` | File | 在工作区内搜索文本内容 |
| `read` | File | 读取文件内容 |
| `Delete` | File | 删除当前 workspace 内的单个文件或递归删除目录，执行前需要确认 |
| `write` | File | 写入文件内容 |
| `edit` | File | 对已有文件执行定向编辑 |
| `create_reminder` | Action | 创建提醒事项 |
| `create_calendar_event` | Action | 创建日历事件 |
| `share_result` | Action | 分享文本结果到系统分享面板 |

## 技术栈

- Flutter
- Riverpod
- SQLite / shared_preferences
- 可配置 LLM provider adapters
- 自定义 Tool Runtime 与 Agent Loop 编排

## 快速开始

本仓库优先使用 Flutter `3.35.7`（Dart `3.9.2`）。如果本机 `flutter` 版本不是 `3.35.7`，请改用 `fvm flutter`。

```bash
fvm flutter pub get
fvm flutter run
```

常用命令：

```bash
fvm flutter analyze
fvm flutter test
```

## 在图文回答中引用搜索图片

模型根据用户目标选择正文、原生组件或自定义图文。独立的 `image_search` 复用现有 Tavily 凭据，开启图片描述与安全搜索，不依赖生图模型。未配置该服务或禁用网页搜索时不提供主动搜图。读取网页时，`fetch_webpage` 从本次获取的 HTML 中提取有说明的 Open Graph 图片和正文配图，无需额外访问页面。

每次最多保留三张候选图。工具结果保存图片地址和描述，上下文提供来源域名、简短说明与 `photoId`。HTML 通过 `<img data-photo-id="…" alt="…">` 引用匹配的图片。流式预览和保存都从当前轮次成功的结果解析引用，忽略未知 ID。设备联网加载选中的照片，失败时隐藏图片并保留文字和绘图。保存的 HTML 依赖原站图片可访问，候选说明无法保证内容准确或已获使用授权。

项目技能 [通用聊天能力优化](.agents/skills/improve-ai-chat/SKILL.md) 记录了如何从真实聊天定位问题、确定负责的模块和检查跨场景退化。

## 文档排版调试页

- 仓库内提供独立的文档排版调试页，用于稳定回归大模型文档回复中的 Markdown 排版效果
- 页面入口路由为 `RouteConstant.layoutDebugPage`
- 固定案例库位于 [lib/debug/layout_debug_cases.dart](./lib/debug/layout_debug_cases.dart)
- 调试页直接复用真实 `AssistantDocBlock` 和现有 Markdown 渲染链，不依赖真实 LLM 回复

## 模型与运行时配置

- 设置域现在采用分层结构：
  - 一级设置页负责分组式总览，优先展示当前 Provider / Model、工具与安全状态、扩展能力与外观兼容摘要
  - 二级页负责管理型变更，例如 Provider 列表维护、增删改、测试与探测
  - 三级页只保留复杂对象编辑；离散选择优先用当前页控件、下拉或共享 bottom sheet
- 聊天、抽屉和设置通过 `AppToolbarButton` 共用导航按钮与按压反馈。设置列表使用分组底色和行间分隔线，数量与状态使用行内文字。
- 设置域轻量交互统一走共享 `showAppBottomSheet` 和 `AppMotion` token，避免后续新增配置时出现不同页各自发明的动效和弹层样式
- 模型配置按 Provider 分组。点列表行编辑连接与模型目录，点行末更多菜单可编辑或删除，删除前需要确认。
- 当前运行时选择已从“全局当前模型”改为“session runtime profile”：
  - `primary` slot 用于主对话发送、planner 和主 turn loop
  - `side` slot 用于 summary、`fetch_webpage` 等 side-task
  - 当前如果 `side` 未单独配置，则默认回退到当前 session 的 `primary`
- 新建 session 会从全局默认 provider / model 初始化 `primary`；在已有 session 中切换 provider / model 只影响当前 session
- `ConfigurableHttpLLM` 现在只负责高层编排；协议语义映射由 `ApiStyleAdapter` 负责，请求执行由 `ProtocolExecutionRuntime` 负责，流式事件转换由 runtime 内部的 stream adapter 负责
- 当前统一 runtime registry 已支持根据 Base URL 适配不同 API 风格，包括 OpenAI `responses`、OpenAI `chat/completions` 和 Anthropic `messages`
- OpenAI `chat/completions`、`responses` 与 Anthropic `messages` 已进入统一 runtime registry；其中 OpenAI 两条协议与 Anthropic 非流请求都走 SDK-first 执行
- planner streaming 已统一收敛到 preview-event 主链路：provider runtime / stream adapter 直接产出 `StreamingMessageEvent`，再由 accumulator 组装最终 `ModelTurnDecision`
- `StreamingMessageEvent` 同时作为运行中 preview 的唯一正式出口，供 runtime preview projector / timeline projection 消费
- 运行中 assistant 正文 / thinking / tool_use / artifact 现在统一由 `runtimeStreamingPreviewState` 投影到 timeline；旧的 generating assistant message 只保留最小兼容兜底，不再作为常规正文流式显示主路径
- 时间线投影完成后，`TurnPresentationPolicy` 按原顺序归组相邻的思考和工具步骤。显示偏好与单次展开状态由 Riverpod 管理，保留原始消息、工具记录和模型上下文。
- `finalAnswer` 只负责最终 truth takeover：在落盘 completed assistant message 前清空对应 runtime preview，避免运行中 preview 与最终回答双轨并存
- provider adapter / runtime / live capability matrix 的详细边界见 [docs/architecture/provider-adapter-runtime-and-live-matrix.md](./docs/architecture/provider-adapter-runtime-and-live-matrix.md)
- 本地默认配置位于 [config/local_defaults.json](./config/local_defaults.json)

## 测试与自动化

- Web 回归推荐固定 origin 运行，避免本地存储因 host / port 变化而失效
- Android 提供覆盖安装脚本，真机回归默认使用手动验证
- LLM 接入改动除了本地测试外，也支持 opt-in 的 live contract tests
- 本机测试可将与默认配置同格式的凭据保存在 `.local/openai.json`，通过 `LIVE_LLM_LOCAL_DEFAULTS_PATH=.local/openai.json` 指定。该目录已被 Git 忽略，且不属于 Flutter 资源目录。请勿将测试密钥复制到会打包的 `config/`。

常用脚本：

```bash
bash scripts/android_install_debug.sh
bash scripts/run_live_llm_contract_tests.sh minimax-openai
# 在独立测试工作区写入动态编号，验证模型可以通过 Read 提取并原样回答
HEADLESS_LIVE_PROVIDER_CHAT_COMPLETIONS=my-chat-provider flutter test --tags live-headless-agent test/integration/chat_send_live/chat_send_live_read_test.dart
HEADLESS_LIVE_PROVIDER_RESPONSES=my-responses-provider flutter test --tags live-headless-agent test/integration/chat_send_live/chat_send_live_responses_test.dart
```

## 文档导航

- 全局架构总览：[docs/architecture/project-architecture-overview.md](./docs/architecture/project-architecture-overview.md)
- 会话后端边界：[docs/architecture/chat-session-backend-boundary.md](./docs/architecture/chat-session-backend-boundary.md)
- 架构基线：[docs/architecture/2026-04-13-agent-loop-architecture-baseline.md](./docs/architecture/2026-04-13-agent-loop-architecture-baseline.md)
- Agent Loop 边界：[docs/architecture/agent-loop-boundaries-and-decoupling.md](./docs/architecture/agent-loop-boundaries-and-decoupling.md)
- Session Context 管理：[docs/architecture/session-context-management.md](./docs/architecture/session-context-management.md)
- Tool 展示边界：[docs/architecture/tool-presentation-event-boundary.md](./docs/architecture/tool-presentation-event-boundary.md)
- 日志与排障：[docs/architecture/logging.md](./docs/architecture/logging.md)
- 功能待办：[docs/feature_todo.md](./docs/feature_todo.md)

## 当前项目定位

这是一个仍在持续演进中的 Flutter AI 应用实验项目。它不仅关注聊天界面本身，也在持续探索：

- 多步 Agent 交互在移动端 / 多端 UI 中的呈现方式
- 工具调用与结构化用户交互的产品体验
- 长对话上下文管理与模型接入兼容性
- 更可维护的 AI 应用架构与测试基础设施

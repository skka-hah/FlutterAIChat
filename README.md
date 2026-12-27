# Flutter AI Chat

一个基于 Flutter 的 AI Chat 应用原型，聚焦多会话聊天、流式回复、工具调用、结构化交互，以及面向长对话与多步任务的 Agent 体验。

**Android 下载** · [正式版本](https://github.com/skka-hah/FlutterAIChat/releases) · [分支验收包](https://github.com/skka-hah/FlutterAIChat/actions?query=workflow%3A%22Regression+checks%22+event%3Apush+is%3Asuccess) · [签名与校验说明](./docs/ci/README.md#android-交付)

正式版本由维护者审核后发布。临时体验请登录 GitHub，选择目标分支上通过检查的提交，在 Artifacts 下载带 `preview` 的压缩包。验收包保留 14 天，应用名带 `(CI)`。

适合关注这些方向的读者快速了解：

- Flutter 多端 AI 应用怎么做出不止于“聊天壳”的交互体验
- Tool Calling、结构化追问、恢复执行如何落到移动端 UI
- 长对话上下文、模型接入兼容和自动化验证如何一起演进

## Screenshots

- 当前界面示例覆盖了联网搜索、工具工作流和 artifact 可视化回答

| 联网搜索与答案整理 | 工具卡片与结构化工作流 | Artifact 可视化回答 |
| --- | --- | --- |
| ![联网搜索示例](./assets/readme/web-search.jpg) | ![工具工作流示例](./assets/readme/tool-workflow.jpg) | ![Artifact 可视化回答示例](./assets/readme/artifact-visual-answer.jpg) |

## 功能特点

- 多会话聊天：支持创建、切换、删除会话，并保留本地聊天记录
- 在本地对话的侧栏点「对话文件」，可重新打开生成的页面、图片和文本，查看已发送的图片与文档提取文字。图片支持保存到相册。生成的页面和文件可通过系统分享，Android 还支持「另存为」。文档条目只提供实际保留的文字，节选会单独标注。
- Session 级运行时配置：provider / model 选择按 session 持久化；切换会话时会同步恢复该会话的运行时绑定
- 图片输入支持在手机上拍照、系统选图和授权后预览最近照片。可长按缩略图排序，发送纯图片或图文消息。支持 JPEG、PNG 与 WebP。图片理解取决于所选聊天模型。
- 多图在消息中成组排版，点开后可翻页、缩放。长按或右键点击生成图，或在全屏预览中点右上角的「…」，即可保存、分享或查看生成详情。生图使用独立的模型配置。原生端由 `ChatAttachmentStorageService` 在工具返回前保存生成图，事件和消息只记录附件信息。发送请求时 `ChatAttachmentHostFileResolver` 临时读取工作区用户图片，按草稿顺序交给协议适配器。
- 流式回复体验：支持流式生成、手动中断、生成中自动跟随与历史回看
- 回答正文可直接显示原生图表、指标、进度、时间轴和流程图。模型可以把 Markdown、滑块、分段选择和标签页组合起来，读数在设备上联动。「复制当前结果」导出当前组件可见的选项和读数。「复制全文」与引用使用可读文字，和历史回放一样采用初始值。
- 长对话按预算保留连续的近期原文。较早的内容可由摘要覆盖，必要时模型可从本对话开头或指定轮次之前回查问答。
- 长期记忆默认关闭。自动召回和自动整理分别授权，辅助模型只选择少量相关主题。暂停本对话的自动记忆后，已发出的请求无法撤回，仍在等待的结果会被丢弃。恢复后从下一次执行生效。
- 对话过程可在设置中或长按过程标题切换。智能模式显示当前进度和最近三次工具调用，回答完成后自动收起。读取创作指南后的临时文字先放在过程里，确认为正文后正常展示。详细模式默认展开思考、计划和工具调用。两种模式都能点击标题单独展开或收起。
- 工具调用工作流：支持搜索、网页读取、文件类工具和结果展示，并可在执行前确认高风险操作
- 结构化追问与恢复。同批相邻的提问可合并处理。已获准且独立的本地读取可先完成，提交或明确跳过后继续下一轮模型请求。
- 可视化回答支持内联 HTML、SVG、Canvas 和 JavaScript。HTML 中已闭合的内容和带 viewBox 的 SVG 直属图形可在生成中逐步显示。同一组内的图形和文字等该组闭合后一起显示。列表滑动时暂存最新 HTML 片段，停下后继续绘制。完整页面接管时才运行交互脚本，依赖脚本的 Canvas 在此时绘制。Android 内联 WebView 使用原生混合合成，文档增长时按实际高度布局，避免拉伸旧帧。图内可点按或横拖，纵向滑动继续阅读聊天。点击标题旁的「展开」可放大查看或切换到源码。
- 可配置模型接入：支持 provider-first 的多提供方、多模型配置，并可在设置页测试模型连通性
- 可扩展 skills：支持安装、启用和停用本地 skills，为运行时 Agent 增加额外能力

## Engineering Highlights

- 文件容器由应用在后台管理。对话文件清单按需读取该对话的持久化消息、附件和成功的文件操作，按操作顺序处理编辑与删除。即使旧对话共用存储目录，也不会直接枚举目录内容。展示层使用相对路径，工具执行和授权仍使用真实目标。

- 分层式 Flutter 架构：将 UI、状态装配、聊天编排、工具执行、上下文管理和持久化解耦，便于持续扩展
- 冷启动 bootstrap 分层：`main.dart` 仅保留最小入口设置，重量级运行时装配延后到首帧之后执行，先渲染真实聊天页骨架和输入区启动态
- 面向 Agent 的执行基础设施：围绕 turn / step / event 建模，支持工具确认、结构化追问、挂起恢复和过程可视化
- 长对话上下文基础设施：内建 summary snapshot、token budget 控制和 recent-turn working set，兼顾连续性与成本
- 面向真实接入的验证链路：提供多 provider 兼容、live contract tests、Web 固定 origin 回归和 Android 真机 smoke 脚本

## 界面设计系统

本仓库的 [flutter-ui-design](.agents/skills/flutter-ui-design/SKILL.md) 是界面开发与评审的统一入口。新增功能、修复和重构涉及用户可见界面或交互时，按项目指令自动使用。规范变更在该技能及其参考文件中维护。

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

- [聊天界面与交互规范](.agents/skills/flutter-ui-design/references/chat-interaction-standard.md)覆盖按钮、图标、阅读、语音、队列和面板。顶部选择模型并查看上下文用量，iOS 26 使用系统玻璃导航，宽屏支持收合侧栏。新对话的解释、润色、比较和计划只填入草稿。点输入区后文字占满上排，按钮留在下排。窄屏长按会话按钮可打开调试工具。
- 已保存会话分别保存草稿、选区、命令、已准备好的附件和阅读位置。切换会话会结束临时录音。侧栏支持标题检索，也会在本地对话的用户问题与回答正文中查找最近 30 条匹配。点正文片段可进入原会话并定位到该条消息。查阅较早的消息时，列表按完整问答向前或向后翻页，并保留屏幕中的阅读位置。远处的阅读窗口与最新消息分别维护，后台回复不会打断回看。点击回到底部或发出新问题可直接回到最新内容。参见[长历史定位和 iPhone 回放](docs/investigations/2026-12-27-mobile-history.md)。
- 长按侧栏里的已保存对话，或点右侧「…」可重命名、置顶和归档。归档后从默认列表收起，可从「已归档」或搜索结果找回。置顶与归档在本机生效，当前草稿和执行中的任务保留。外部会话的重命名与移除只影响本机。
- 开启自动记忆功能后，可从同一菜单暂停一条本地对话的自动召回和保存。对话历史和已有记忆照常保留，手动文件操作沿用原权限。恢复后从下一次提问起沿用全局设置。
- 进程重启后，上次未收到回执的追加内容会留给用户核对。被中断的任务保留最近保存的可见正文和已有结果。失败回复下方可切换模型，如果已有执行进度、已提交的补充或待核实的操作，可以生成接续草稿。草稿保留已提交的答复和附件，需用户检查后主动发送。
- 「设置」中的「后台任务提醒」默认关闭。开启后，应用在后台仍能运行时可发送本地完成、待确认和待回答提醒。通知不含对话正文。系统挂起或回收应用后，无法保证任务继续运行。
- 本地回答生成中继续输入，点上箭头即按「设置 → 对话 → 回答中发送」的选择排队或立即引导，默认排队。引导可以中断未完成的模型请求。已启动的工具先收尾，后续尚未开始的调用暂不执行，模型结合已有结果和新要求重新判断。如本轮来不及接收则转入下一轮。输入框上方逐行显示最新三条，点数量可展开较早消息。未领取的消息可撤回或改为引导，已有草稿不会被覆盖。
- 空草稿时点方块可停止回答。有草稿时打开「＋」可只停止回答、保留草稿，或临时改变这次的发送方式。停止后不自动重发。已接收内容才进入聊天记录。
- 点输入区的琥珀色问号查看问题与授权。一次显示一项，左右滑动或按箭头切换，下滑收起。收起保留答案草稿，不会默认授权。侧栏区分执行、待处理和失败。
- 同批工具因失败、取消或等待确认而中断时，保留已完成的结果，为剩余调用记录未执行原因。恢复时先核对原等待步骤。读取文件、检索和网页结果向模型说明数据的范围、截断和来源，界面摘要不参与工具证据回放。
- 长按自己发过的消息可重新编辑。长按回答选取片段后点「引用追问」，也可点回答下方的引号图标选取片段。引用只把选中的部分放到当前草稿前面，全选时仍可复制全文。请求失败或中断时，可把对应问题放回输入框，检查内容、附件和模型后再发送。重新编辑不会覆盖已有草稿，也不会替用户重做外部操作。
- 执行过程、当前状态和工具详情共用 `ActionMark`。展示层按工具标识选图，执行时局部动效，收到结果或等待确认时显示静态图。开启系统的减少动态效果后全程显示静态图。
- 加载中的操作遵循[统一动效规范](.agents/skills/flutter-ui-design/references/motion-design-system.md)。长任务显示当前步骤和已用时间。HTML 页面在首段可读内容出现前显示书写动效，生成期间可继续阅读和滑动，完成后停止计时。

## 交付、记忆与多模态输入

- 图片、可视化和应用工具可由模型在同批最后一次调用声明 `final_delivery`。只有所有成果均具备可用的结果数据、没有未完成步骤且没有等待加入本轮的补充要求，才使用仅含成果的终止事件。正文、单独说明和来源仍由模型根据请求组织。
- 网页查证按实际执行 `web_search` 或 `fetch_webpage` 的决策轮数计，同轮并行调用只算一轮。普通请求默认最多 4 轮。用户明确要求深入调查或全面搜集来源时，模型可用 `extendedResearch: true` 将上限提高到 12 轮。已有依据即可提前回答。达到上限后，用已有来源作答并说明未核实项，仍可继续其他任务。恢复和压缩不会重置计数，接受新的用户追问后重新计数。
- 同一工具以相同参数连续调用 3、5、8 次时，模型会收到逐级提醒，必要的重试和轮询仍可继续。压缩当前任务时，优先保留用户补充要求，在剩余空间内为摘要补充至多 6 条来源链接，区分搜索摘要和已取回的网页。
- 回答的来源默认收起。点回答下方的站点图标组打开来源面板，手机从底部展开，宽屏从侧面展开，查看正文中的 Markdown 链接和本轮成功读取的网页。任务执行中追加要求会显示为独立气泡，回答仍可关联同轮追加前已读取的网页。面板按网址去重，区分仅引用、已读取和已读并引用。仅搜索到的候选项留在搜索卡片。默认引导模型在相关论断旁引用网页，无需重复附上列表。正文展示、复制和朗读均保留模型写出的内容，包括用户要求的完整书目和注释，不按标题或格式裁剪。原生应用优先展示原站图标，复用同源网页声明或默认 favicon，失败时显示网页图形。显示来源时可能直接请求站点图标，不使用第三方图标服务。Web 端只使用缓存和本地标识。
- 「长期记忆」允许查看、编辑和删除主题。「跨对话使用」和「自动整理」独立控制，默认关闭。开启后需配置辅助模型，辅助模型会收到本轮用户文字和记忆索引。每轮最多召回两条，自动整理只在正常结束后尝试新增或更新一条。带附件的轮次、已直接操作记忆的轮次和要求忽略记忆的轮次跳过自动整理。关闭开关会保留原有文件。
- 在手机附件菜单中选择文档或从剪贴板添加。Android 支持系统分享，iOS 可用系统「打开方式」导入支持的文件。导入后先进入草稿。支持 PDF、DOCX、XLSX、TXT、CSV 和 Markdown。单文件最多 12 MB，PDF 最多检查前 100 页，每份文档最多保留 24,000 个 UTF-16 码元。点开附件可核对将发送的文字。表格读取已保存的单元格值，不运行公式和宏。图片扫描件需要另发图片。
- 听写停止时会等待识别服务确认最后一句。断线或超时会保留可见的待核对文字，已经手动编辑的草稿优先。重新听写会新建识别会话。
- 点回答下方的扬声器可朗读正文。iPhone 使用系统本地语音和媒体音量，静音模式下也可朗读。听写时请先停止听写再朗读。
- 点麦克风开始听写，再点同一按钮，文字留在草稿。iOS 听写默认自动识别，优先将音频发给阿里云。连接超时、中途断开或收尾失败时，使用已就绪的 Apple 中文离线模型接续，界面保持「正在聆听」。云端配置不可用时直接在本机识别。其他平台沿用原配置。
- 在「设置 → 对话 → 语音识别」可下载中文模型或开启「仅在本机识别」以禁止上传录音。切到本机后，本次录音不再尝试联网。下一次收音才重新按设置选择。发送文字给远程聊天模型仍需联网。
- 自动识别只在内存里暂存最近最多 60 秒的未确认音频。切换时按云端已确认的句末时间接续。如果缺少可靠时间或未确认音频超过缓存范围，保留草稿供核对。详见[同机对照与切换验证](docs/investigations/2026-12-27-offline-speech.md)。
- 停顿不会发送。点转写文字立即结束收音并编辑。打开待处理面板也会结束收音并保留草稿。再次点麦克风可从插入点续说。录音中点上箭头会等待末句确认，异常时保留草稿。朗读控制始终在回答下方，切换会话停止本地音频，原会话的回答继续生成。
- 开发调试的流式时间线列出首个结果、模型等待、工具执行、步骤间等待、等待确认和回答的时间。工具并行执行的重叠时间仅计算一次。单次网页搜索最多等待 15 秒，带图片说明的搜索最多等待 30 秒。超时只取消对应请求，已返回的其他结果仍可用。单页下载最多等待 15 秒。辅助模型处理网页超过 20 秒时，改用已提取的可读正文并标明来源。首个结果指正文可见或成果数据就绪，不代表 WebView 已绘制完成。

## 正文轻组件

助手在 Markdown 正文中使用顶层 `component` 围栏，每块描述一棵 JSON 组件树。`lib/models/inline_components/inline_document.dart` 定义类型目录、数据校验、局部四则运算和文本导出。`lib/services/prompt/inline_component_prompt.dart` 从同一目录生成模型使用说明。`lib/widgets/inline_components/` 在完整块到达后调用 Flutter 原生渲染器，流式预览、最终消息和历史回放共用正文入口。

每棵树可用 row、column、grid、group 和 tabs 组织内容。输入的 id 只在树内有效，metric 和 progress 可以引用输入值。点选和拖动保存在当前界面，单条回答中的多个组件块互相独立。自定义绘图和复杂模拟由 `create_visualization` 承载。再次创建同名作品时会保存在独立文件中，历史卡片读取各自创建时记录的路径。历史卡片会复用未变化的本地 HTML 内容。编辑、替换或删除文件后，下次生成列表时按文件状态更新。

## 在手机上创建小应用

在 iOS 或 Android 的本地对话中，可以让助手做一个能反复打开的小工具。例如「做一个摘录本，拍一页书识别文字，我修改后可以把摘录带回这段对话」。从消息卡片或「对话文件」打开应用。创建、浏览历史和生成过程中均不运行应用脚本。只想阅读图解时，助手可以直接在正文中展示交互式可视化。

- 两类成果各有独立的创建工具和创作指南，共享构图原则、HTML 文件发布、主题、按压反馈和减弱动态设置。HTML 按钮可通过 `data-variant` 选用主操作、轻量文字或图标样式。[应用设计指南](lib/services/application/application_ui_guide.dart)按主流手机上的实际任务组织首屏、交互和重开状态。页面可自由布局，按需复用分组、数值、输入、列表、折叠详情和对话框样式。应用使用 HTML、CSS 和 JavaScript，打开时由宿主提供 `window.artifact`。业务布局和操作流程由生成的页面决定。详见[架构设计](docs/superpowers/specs/2026-12-27-html-applications.md)。
- HTML 可视化与应用共用[离线 Lucide 图标及许可](lib/services/artifact/artifact_icon_data.dart)。两份创作指南均可选传 `icon_queries`，每次最多 8 个英文名称或关键词，每项最多返回 3 个规范名。已知名称可直接写成 `<i data-lucide="camera">拍照</i>`。图标继承文字颜色和字号，支持动态更新和官方别名。纯图标按钮应有可读的无障碍名称及短文字后备。用 `python3 scripts/generate_lucide.py --check` 校验固定版本的全量图形、别名和索引。
- 应用通过宿主读写每个实例最多 256 KiB 的本地 JSON 数据。编辑原文件会保留原实例及其能力范围。同名新建会从空数据开始。删除会话时清理该会话的应用数据。应用数据独立于 Agent 的文件目录。
- 选图、拍照、单次扫码、复制、分享和带回草稿都由用户发起并在宿主界面确认。声明 `clipboard` 的应用可调用 `artifact.clipboard.writeText(text)`，仅写入成功时返回 `true`，取消返回 `null`，无法读取剪贴板。`share.text` 仅打开系统分享面板。带回的文字只追加到原对话草稿，按发送后才会提交。应用页只收到临时图片引用，识别接口返回文字或条码内容。iOS 使用 Vision，Android 使用随包提供的 ML Kit 模型。Android SDK 会收集设备信息和使用、性能指标，见 [Google 的数据说明](https://developers.google.com/ml-kit/android-data-disclosure)。
- 应用的生成代码在受限的独立页面运行，限制外部请求和导航。宿主在每次调用时核对前台状态、原对话、能力声明和禁用设置。编辑源码不能增加权限。需要新增模块时另建应用。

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

手动停止或应用意外退出后，在原会话里可以直接追问。最近的中断记录会随原问题、已提交的补充和工具结果节选一起进入上下文。模型可以据此作答，未确认的操作不会被当成已成功，应用不会自动重跑旧任务。停止尚未结束时，新的输入保留在草稿里。

进程中断后，可以从原会话生成可编辑的接续草稿，核对已提交的补充、追问答复、附件及步骤状态。即使中间有过自动压缩，也会沿同一任务的明确关联回查。草稿由用户确认发送，重启不会自动重做操作。

每次运行独立创建 Harness、模型客户端与工具编排。跟进请求、文件读取记录、流式诊断和摘要计时器归属于各自会话。数据库、全局设置和实际文件写入在资源层协调。

### Standard 与 Labs

| Android 产品 | 安装身份 | 可用能力 |
| --- | --- | --- |
| Standard | `com.skka.ai_chat` | 本地 App Agent，可使用 DeepSeek 等模型。 |
| Labs | `com.skka.ai_chat.labs` | 同一套 App Agent，另有远端 DSH 和可选的 Android arm64 端内宿主。 |

两版都支持拍照和系统选图。在附件面板点击「开启照片预览」后，系统会请求相册权限。允许访问部分照片时只展示授权范围内的最近照片，拒绝后仍能使用系统选图。两版当前都没有无障碍控制服务、悬浮窗或全盘访问权限。

两版可以并装，数据和授权各自独立。Android 预览包使用 `com.skka.ai_chat.ci`。换用 `com.skka` 前缀后，Android 会将新包作为独立应用安装。原安装中的会话、密钥、授权和端内宿主数据不会自动迁移，请保留原应用。后续同包名、同签名升级时，Standard 保留已有外部会话的绑定，提示当前版本不可用，可以另开本地对话。

在 Labs 打开「设置 → Agent 后端」。远端连接使用自己控制的 `dsh web --no-open` 生成的启动地址。端内启动需[先准备 Android 载荷](docs/superpowers/plans/2026-11-28-dsh-android-host-plan.md)。验证成功后才能开启「新对话使用 DSH」。此开关只影响后续新建的对话。重新启动后需连接原宿主才能读回其历史。远端启动令牌仅存于进程内，端内 API Key 仍使用 Labs 私有偏好。请只在受控环境中测试。

两版共享启动、聊天与展示契约。Standard 入口没有 DSH 依赖，Labs 在启动时注册扩展。现有端内宿主运行 Node，Linux 环境和手机操作仍在后续阶段。详见[会话后端边界](docs/architecture/chat-session-backend-boundary.md)、[双产品架构](docs/superpowers/specs/2026-12-27-standard-labs-architecture.md)与[分阶段计划](docs/superpowers/plans/2026-12-27-standard-labs-implementation-plan.md)。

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
| `ask_user_question` | Interaction | 在待处理面板按题收集补充信息，按原调用分别回传结果并继续同一轮对话 |
| `create_application__guideline` | Application | 读取当前手机可用的 SDK 方法、返回值、取消和错误约定及全屏布局指南 |
| `create_application` | Application | 保存可独立打开的 HTML 应用及其能力声明，返回聊天入口 |
| `create_visualization__guideline` | Visualization | 提供当前主题变量、可用绘图能力和手机触控约束。构图与交互方式由模型按内容决定，[手势测试样例](integration_test/fixtures/artifact_mobile_examples.dart)仅用于测试 |
| `create_visualization` | Visualization | 生成自包含的 HTML 或 SVG。按 HTML 节点清理外部依赖、回填本轮工具提供的照片，保存前检查宿主 ID 冲突、重复 ID 及 UTF-8 字节数。脚本由 WebView 执行和诊断 |
| `skill` | Extension | 调用已安装并启用的 skill，扩展 Agent 的运行时能力 |
| `search_chat_history` | Context | 在本对话中按关键词检索，或按时间回查最早及指定轮次之前的已完成问答。时间回查每次最多三组首问和最终回答的节选，可能省略轮内修订。排除当前任务、工具过程和失败草稿 |
| `web_search` | Web | 用 `query` 单次检索，或用 `queries` 并行检索 1 至 4 项。批内按网址去重，默认共返回 5 条，可设 1 至 10 条。保留各项查询的成功、空结果和失败信息，普通检索不请求图片描述 |
| `image_search` | Web | 按画面主体查找现有照片，复用 Tavily 搜索配置，按需获取最多三张带说明的候选图 |
| `fetch_webpage` | Web | 直接返回最多 3000 个 Unicode 码点的可读正文，标明截断并保留有说明的页面图片。仅当长页带有定向提取要求 `prompt` 时才调用辅助模型 |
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
# Android，按需任选一个。覆盖安装前均会重建 Debug。
bash scripts/android_install_debug.sh "$ANDROID_SERIAL"
ANDROID_PRODUCT=labs bash scripts/android_install_debug.sh "$ANDROID_SERIAL"
ANDROID_PRODUCT=labs DSH_ANDROID_BUNDLE_DIR="$PWD/build/dsh-android" \
  bash scripts/android_install_debug.sh "$ANDROID_SERIAL"
# iOS、桌面或 Web 默认启动 Standard
fvm flutter run -d macos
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

## 验收手机应用

离线测试覆盖应用注册、会话隔离、额度、创建与重开、授权和迟到回调。实际 WebView 和系统识别能力可在 iOS 模拟器上分别运行以下测试。

```bash
flutter test -d "$IOS_SIMULATOR_ID" integration_test/application_runtime_test.dart
flutter test -d "$IOS_SIMULATOR_ID" integration_test/application_vision_test.dart
```

真实模型用例从 `assets/debug/test_cases.json` 读取原始提问。分别传入 `application-plant-log`、`application-book-excerpt` 和 `application-reading` 检查保存型应用、设备能力和纯阅读反例。每次使用全新对话。此检查止于创建和文件读取，设备交互另行验证。

```bash
HEADLESS_APPLICATION_CASE=application-book-excerpt \
HEADLESS_LIVE_PROVIDER_CHAT_COMPLETIONS="$PROVIDER_ID" \
flutter test --tags live-headless-agent test/integration/chat_send_live/chat_send_live_application_test.dart
```

## 验收可视化回答

交互图使用 HTML 片段。模型应尽早输出首层图形，先在标记里画出初始状态，再补细节、图注和控件，最后写脚本。直接放在根节点下、带 `viewBox` 的 SVG 已自适应宽度。预览按闭合的内容和图层推进，跳过脚本及事件处理器，保留后续可展示的内容。首帧的位置、数值和变换由作品标记提供。Android 内联 HTML 在同一 WebView 内切换到完整文档。

Android 聊天内的 WebView 从挂载到接管始终使用 Hybrid Composition。原生层 `InlineWebViewTouches` 按控制器标识绑定内联视图，在每次触摸时用当前事件的屏幕坐标和 Flutter 视图原点计算偏移，避免视图随列表移动时沿用上一帧的位置。Flutter 继续处理手势竞争，纵向拖动由聊天列表处理，点击和横向拖动交给作品。视图卸载时移除监听，重新挂载时重新绑定。展开页保留独立滚动和缩放。

预览和交互阶段都按 WebView 实测边界调整带 `viewBox` 的 SVG 普通文字。边缘标签向内收，重叠标签在附近找空位，移动时尽量避开原本没有覆盖的填充图形。校正只改变显示位置，保留原始坐标、变换和事件。绘图者可在文字或分组上设置 `data-label-layout="fixed"` 保持原位。固定文字保留占位。沿路径或有独立动画的文字、蒙版、嵌套 SVG 和 Canvas 不参与自动移动。超过 120 个可见标签时仅校正边界，超过 120 个填充图形时跳过图形避让。空间不足时不保证消除全部遮挡。

分析生成耗时可运行 `bash scripts/analyze_create_artifact_incident.sh latest "$device"`。`firstSuccessfulRenderAtMs` 记录预览会话开始至首次非空 DOM 提交的间隔。背景或装饰也可能先提交，请用录屏核对主体何时可辨认。

默认让读者直接看到要讲的内容。观看动图无需先执行操作。确实需要用户改变状态时，优先考虑直接操作相应对象。模型按需求选择交互方式，宿主提供控件默认样式，具体控件示例不进入通用生成规范。

图内的按钮、分段选择和滑块使用当前主题的控件颜色、圆角与动效。触控区域应至少为 44 × 44 CSS 像素，彼此不重叠。较小的图形在控件内部独立设置尺寸。宿主提供默认尺寸，作者显式设置的尺寸遵循 CSS 层叠规则。回放测试检查可见且可用的按钮是否达到触控尺寸要求。模型可以用 `data-variant="primary"` 或 `data-variant="quiet"` 表明按钮主次，用 `role="radiogroup"` 与 `aria-checked` 表明互斥选择。画面布局和绘制方式由模型决定。需要分步动效时，`window.artifactMotion(durationMs, paint, onFinish)` 按帧提供缓动进度和线性进度，返回取消函数。取消后不调用完成回调，开启减少动态效果时直接绘制终态。作者自行编写的动画需自行处理这一偏好。

在 Android 调试版聊天页打开测试用例，选跷跷板、抛物线或圆面积。入口只把 [自然问题](assets/debug/test_cases.json) 填入输入框。发送后观察生成中的首帧，完成后横拖至两端，点按预设，再回到初值。核对读数、方向和说明是否一致，以及滑块会不会上下跳动。用不同新对话重复同一问题，分别保留成功和失败的结果。

也可在本机使用已配置的模型跑完整聊天测试。下例会调用真实服务并把本轮生成的源码导出到 `build/visual-debug/` 下的独立目录。默认测试不联网。

```bash
HEADLESS_VISUAL_CASE=artifact-mobile-parabola HEADLESS_VISUAL_EXPORT=1 \
  HEADLESS_LIVE_PROVIDER_ANTHROPIC=deepseek-anthropic \
  fvm flutter test --tags live-headless-agent test/integration/chat_send_live/chat_send_live_artifact_test.dart
```

历史、科普与日常规划验收都使用调试库中的自然问题。把下一条命令中的 `explain-tang` 换成 `explain-volcano`、`explain-bicycle`、`explain-qin`、`explain-moon`、`explain-moon-orbit`、`explain-lock`、`explain-dandelion`、`explain-fridge`、`explain-architecture`、`explain-travel` 或 `explain-outing` 即可切换题目。测试记录模型实际选择的正文、内联组件或可视化文件，导出最终回答和生成的图。验收可对照静态插图、演示动画和需要用户操作的题目。先看画面是否完整、文字是否清楚、主体是否突出，再逐项确认操作能带来什么变化，留意重复的入口和无意义的步骤。回放会检查首屏按钮是否可操作。若按钮全被禁用但画面本身可能支持触摸，会提示人工确认。实机应检查按住时是否已有反馈、松开后物体是否连续运动、能否中途重置再操作，以及从图内上下滑动时聊天是否跟手。

```bash
HEADLESS_VISUAL_CASE=explain-tang HEADLESS_VISUAL_EXPORT=1 \
  HEADLESS_LIVE_PROVIDER_ANTHROPIC=deepseek-anthropic \
  fvm flutter test --tags live-headless-agent test/integration/chat_send_live/chat_send_live_explainer_test.dart
```

若要单独复现动态问题，把 `device` 设为专用 Android 模拟器的序列号，`sample` 设为本轮导出的 `visual.html` 文件路径。以下测试临时替换调试版入口，使用真实 WebView 分段回放同一份源码，无需再次请求模型。

```bash
ANDROID_DEBUG_TARGET=integration_test/artifact_replay_test.dart bash scripts/android_install_debug.sh "$device"
adb -s "$device" shell am force-stop com.skka.ai_chat
adb -s "$device" shell run-as com.skka.ai_chat mkdir -p files
adb -s "$device" shell -T 'run-as com.skka.ai_chat sh -c "cat > files/visual-replay.html"' < "$sample"
bash scripts/android_capture_app_log.sh clear "$device"
adb -s "$device" shell am start -n com.skka.ai_chat/.MainActivity
# 等待测试完成后读取测试进程输出，最后恢复普通调试入口
adb -s "$device" logcat --pid="$(adb -s "$device" shell pidof com.skka.ai_chat)" -d -s flutter
bash scripts/android_install_debug.sh "$device"
```

回放用合成的分段时序和 DOM 事件测试渲染器。它会额外加载不执行脚本的草图，与脚本执行后的高度比较，检查首帧内容复用、滑块两端和中点、复位、单选阶段按钮的选中状态与触控尺寸、普通文字的完整边界越界、控件位移及交互脚本异常。WebView 在作品脚本执行前开启错误监听，在渲染会话的 `script_issue` 事件中只记录首次异常类别和行列。回放也会报告缩放后小于 13 CSS 像素的 SVG 文字，供人工检查。支持 CSS 路径检测的 WebView 还会检查 SVG 路径语法。插图有时会刻意超出画面，需结合实际交互判断。普通聊天会逐步展示已生成的 HTML 和 SVG，不进行额外的回放对照。请在已有聊天里实际操作，生成期间从占位区开始上下滑动，停下后再横拖滑块。用录屏核对控件响应、图形、公式和说明是否一致。

## 文档排版调试页

- 仓库内提供独立的文档排版调试页，用于稳定回归大模型文档回复中的 Markdown 排版效果
- 页面入口路由为 `RouteConstant.layoutDebugPage`
- 固定案例库位于 [lib/debug/layout_debug_cases.dart](./lib/debug/layout_debug_cases.dart)
- 调试页直接复用真实 `AssistantDocBlock` 和现有 Markdown 渲染链，不依赖真实 LLM 回复

## 模型与运行时配置

- 设置首页展示对话偏好、模型与运行时、外观、工具与安全等当前状态。[界面技能](.agents/skills/flutter-ui-design/SKILL.md)规定设置层级与轻量操作方式。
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
- 流式更新复用同一次消息列表投影和已完成的 Markdown 段落。正文进入视口再记首次可见时间。交互组件保留本地输入，摘录和复制始终使用完整回答。
- 首次加载会话时保留骨架，待会话选定并读完历史后显示内容。`ChatMessageList` 是唯一纵向滚动容器。`HistoryViewport` 在绘制前定位到保存的阅读行或末尾，向前翻页按消息标识保持阅读位置。停在末尾时适应输入区与已保存作品的高度变化，用户回滑后优先保持正在阅读的消息。当 WebView 名额已满，新建且尚未测量的缓存行会等布局完成后再参与排序。
- 时间线投影完成后，`TurnPresentationPolicy` 按原顺序归组相邻的思考和工具步骤。显示偏好与单次展开状态由 Riverpod 管理，保留原始消息、工具记录和模型上下文。
- `finalAnswer` 只负责最终 truth takeover：在落盘 completed assistant message 前清空对应 runtime preview，避免运行中 preview 与最终回答双轨并存
- provider adapter / runtime / live capability matrix 的详细边界见 [docs/architecture/provider-adapter-runtime-and-live-matrix.md](./docs/architecture/provider-adapter-runtime-and-live-matrix.md)
- 公共资源只包含 [默认配置示例](config/local_defaults.example.json)。Android 与 Apple 本地 Debug 可加载未跟踪的 `config/local_defaults.json`。缺少配置时在设置中手动添加模型。CI 请勿注入真实密钥。
- 在 macOS 运行 `bash scripts/build_ios_release.sh` 可生成未签名的 Standard 检查包。脚本在独立副本中去掉集成测试插件，并检查依赖、插件和资源。该包仅用于内部验收。
- Web Debug 本地开发可从回环站点加载私有配置。调试用例通过 `--dart-define="DEBUG_CASES_BASE64=$(base64 < assets/debug/test_cases.json | tr -d '\n')"` 注入。Web 发布使用 `bash scripts/build_web_release.sh`，只分发脚本打印的独立目录。普通 Web 构建会复制开发机 `web/` 下的本地文件。

## 测试与自动化

- [回归检查与历史故障清单](./docs/ci/README.md)说明 CI 如何检查依赖、类型、离线测试和 Android 构建，以及更名或移动测试时如何更新对应记录。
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

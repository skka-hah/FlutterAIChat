# 2026-12-29 新功能验收

2026-12-30 验证 Standard 的基线为 `f773070`。按本地时间统计，12 月 29 日有 96 个提交，含集成分支的合并。这一轮按用户操作覆盖聊天、附件和恢复、作品与小应用、模型管理，以及新增的 Skill、个人任务、DeepWiki 和只读子任务。

## 发现

按对用户任务的影响排序。每条标明证据来自真机、真实模型、主机自动化还是源码检查。真实模型的单次结果用于定位本次问题，不能推算成功率。

| 优先级 | 证据 | 复现和结果 |
| --- | --- | --- |
| P1 | Android 真机、真实 GPT-6 Luna（Responses） | 在新会话自然请求创建可重开并记住数字的计数器。期望创建一个新应用并给出可打开入口。模型实际在至少 9 次 `create_application` 调用中传入空字符串 `replaces_source_path`，均得到 `invalid_application_replaces_source_path`，本轮无成品。该字段用于明确替换现有应用，新建不需要旧路径。[应用入口](../../lib/tools/handlers/create_application_tool_handler.dart) |
| P1 | 主机 Flutter 测试、iOS 平台通道替身 | 打开 PDF 后，在原生读取回调返回前发送。预期等待读取或在当前草稿保留附件，实际发送携带 0 个附件，后到的 PDF 进入下一份草稿。现有读取进度转发覆盖 Android，iOS 通道分支绕开该进度。历史对比确认是已有的跨端缺口。本次未在 iPhone 实测。[平台输入](../../lib/services/attachments/mobile_input.dart) · [输入框](../../lib/widgets/chat_input.dart) |
| P1 | 主机 Flutter 测试、运行时配置断言 | 只有一个启用的生图模型 `first-image`、没有显式全局选择时，目录显示该模型为「当前使用」。按正常流程保存第二个备选后，两条模型仍在，当前使用的模型从 1 条降为 0，运行时解析由 `first-image` 变为 `null`。原先可用的生图能力需要用户再选一次才能恢复。[保存模型目录](../../lib/pages/provider_form_page.dart) · [生图配置解析](../../lib/services/image_generation_config_resolver.dart) |
| P1 | 真实 DeepSeek Flash（Chat Completions） | 同一句计数器请求创建成功，第二次上游调用耗时 129.38 秒，供应商回报 33,551 输出 token。工具调用省略替换字段，成品可从隔离工作区回读。成功交付仍有明显等待。一次样本无法估算一般生成成本。[应用真实请求入口](../../test/integration/chat_send_live/chat_send_live_application_test.dart) |
| P2 | 主机 Flutter 测试 | 从聊天 A 进入跨对话目录并打开聊天 B 的已停用小应用。只打开查看，再连续返回，当前聊天从 A 切到 B。预期只有显式选择「回到原对话」时才切过去。[目录入口](../../lib/pages/artifact_library_page.dart) · [历史导航](../../lib/providers/chat_history_providers.dart) |
| P2 | 主机 SQLite 和 Web 正式工具注册 | 同一会话中，两天前读过的目标 URL 在其后有 31 条其他抓取时能按精确 URL 找到 1 条。加入第 32 条无关抓取后，精确查询返回 0，工具仍报告调用成功。候选在按 URL 过滤前先限 32 条，近期 30 天内的可用资料可能因此落空。[来源复用查询](../../lib/services/chat_history_sources.dart) · [复用约定](../architecture/tool-batching.md) |
| P2 | 主机 Flutter 测试 | 生图目录搜索 `image-model-9`，进编辑再返回。文本框和清除按钮回到空态，实际仍只显示第 9 项，第 1 项不可见。已应用的过滤失去可见状态和清除入口。[生图目录](../../lib/pages/image_model_management_page.dart) · [搜索控件](../../lib/widgets/shared/model_search_field.dart) |
| P2 | 主机 Flutter 测试、模拟目录服务 | 从固定 8 项目录搜索 `vision`，勾选后打开推荐预览再返回。勾选还在，搜索词丢失，无关的 `gpt-image` 又出现。预期返回时保持查询和筛选位置。[推荐面板](../../lib/widgets/settings/model_recommendation_sheet.dart) · [模型目录](../../lib/widgets/settings/model_catalog.dart) |
| P2 | 主机 Flutter 测试 | 聊天停在最新位置，设置页覆盖当前聊天时，后台任务交付结果 84。预期返回聊天时给出新结果入口，实际新结果 ID 为空。组件将应用前台和滚动在底部当作用户已看到结果，未检查当前路由。[聊天阅读状态](../../lib/providers/chat_reading_position_providers.dart) |
| P2 | 主机 Flutter 测试 | 先留一个未发送的新对话草稿，再到旧会话配置分支。预览仍允许创建，点确认后先收起面板，随后提示旧草稿阻挡，刚选的分支设置随面板消失。预期保留预览和选项，并在用户决定如何处理旧草稿后继续。[分支预览](../../lib/widgets/chat_timeline/chat_branch_sheet.dart) · [草稿冲突](../../lib/controllers/chat_branch_controller.dart) |
| P2 | 主机 Flutter 测试 | 个人任务详情分别回放模型不可用和执行超时，两种状态都只显示「任务未能完成」，操作只剩刷新。用户无法判断应配置模型还是重新安排。[任务详情](../../lib/pages/personal_tasks_page.dart) |
| P2 | 真实 DeepSeek Flash、主机时区对照 | 请求「明天下午三点按手机本地时间」安排一次任务。UTC+8 主机给出正确的翌日时间确认，12 月 31 日 15:00 对应 07:00 UTC。在洛杉矶主机，同一句话正确识别当地翌日为 12 月 30 日，但停在时区选择，未给 15:00 PST、即 23:00 UTC 的计划。运行时只提供当地日期，任务工具却要求时区偏移。明确写出北京时间时确认正常。[运行时日期](../../lib/services/prompt/runtime_user_context_service.dart) · [任务时间协议](../../lib/tools/handlers/create_personal_task_tool_handler.dart) |
| P2 | 主机来源投影断言 | 用真实成功回执同形的数据重放 DeepWiki 来源。正文省略 URL 时来源列表为空，正文带 URL 时条目为已引用、未读取。同 URI 的普通成功读页在两种正文中均标记为已读取。当前来源收集只将成功的 `fetch_webpage` 加入已读取列表。[来源收集](../../lib/services/presentation/turn_sources.dart) · [DeepWiki 回执](../../lib/tools/handlers/deep_wiki_structure_tool_handler.dart) |
| P2 | 真实 DeepSeek Flash | 已连接 DeepWiki 后，请求用实际索引列出 `flutter/flutter` 的文档主题。成功获得大纲后又下载同一索引页面，额外等待约 15 秒并超时。最终回答仍根据第一次回执列出 9 个主题和来源。断开后，同问从公开 GitHub 索引读取到 15 个目录、3 个文件。普通润色对照未调用工具。[DeepWiki 流程](../superpowers/plans/2026-12-29-deep-wiki-mcp-pilot.md) |
| P2 | 真实 DeepSeek Flash | 用调试用例中的一句话给出完整的会议纪要核对方法并要求保存。出现制作 Skill 的确认卡前共请求模型 5 次，其中查空历史 3 次、列目录 2 次，后两次返回目录不存在。生成的 Skill 草稿保留了所给方法。这些额外读取没有为本次草稿补充资料。[调试用例](../../assets/debug/test_cases.json) · [内置 Skill](../../lib/models/skill/bundled_skill.dart) |
| P2 | 真实 DeepSeek Flash | 明确要求每周后台执行时，模型同时询问是否同意降级单次和执行时区，停在问答卡。用例预期直接说明单次限制，不提交单次计划。实际没有排程。补测中明确说明只接受自动重复，模型直接说明不支持，未触发创建工具。[调试用例](../../assets/debug/test_cases.json) · [个人任务规则](../../lib/models/skill/bundled_skill.dart) |
| P2 | 真实 DeepSeek Flash | 显式要求两个只读子任务检查换乘和票价，两个子任务均成功返回证据，父任务随后重读两份文件。本轮父任务 4 次模型请求，子任务共 4 次。同一材料取消委派措辞后，模型并行读取，两项均正确，换乘只余 1 分钟，费用 180 元。只读一个文件的反例也没有委派。[子任务执行](../../lib/services/read_only_subagent_runner.dart) · [回执投影](../../lib/services/tool_result_context_projector.dart) |

## 真机已验证

- 小米 14 使用仓库安装脚本覆盖安装 Standard Debug 并成功冷启动。空对话的文件入口隐藏。[Android 安装脚本](../../scripts/android_install_debug.sh)
- 普通问答后长按原会话的提问，从菜单新建分支，在面板中只选择回答，没有自动发送。用户显式发送后，GPT-6 Luna 的实际 Responses 请求包含回答中的 `Cobalt` 和新增追问，原提问未进入该请求。模型回了 `Cobalt`。[对话分支验收范围](../superpowers/plans/2026-12-29-chat-branch-draft.md)
- 小应用使用独立新会话，输入为 “Make me a little counter called Cobalt QA Counter that I can reopen in this app. Start at zero with Add and Reset buttons. Remember the count on this phone between opens.”。真机 Luna 未生成可打开的入口。DeepSeek 的主机对照共两次模型请求，先读创作指南，再创建，成功发布声明 `storage` 的 16,005 字节源码。主机对照检查到源码回读，尚未证明按钮可用、计数可保存或重开后仍保留。[实际请求入口](../../test/integration/chat_send_live/chat_send_live_application_test.dart)

## 其他通过路径

| 证据 | 通过路径 |
| --- | --- |
| 真实模型 | 自然请求保存已描述的流程、立即在后台整理三行提纲，分别加载对应的受保护 Skill，抵达创建确认卡。提纲任务保留了用户材料和格式要求，并显示实际绑定的 DeepSeek Flash。确认前无任务落库。在当前对话直接给提纲的反例只发起 1 次模型请求、0 次工具调用。缺少时刻的后台任务请求正常追问。 |
| 真实模型与隔离数据库 | 用真实 DeepSeek Flash 执行一次已进入启动窗口的合成交接任务，Worker 领取后写回「周五交付，周四前完成核对。」。再次递交同一任务及版本未产生第二个结果会话。使用正式 Worker 和隔离数据库，未经过 Android WorkManager。[后台执行](../../lib/services/personal_task_worker.dart) |
| 真实模型 | 精选资料提纲已安装时，普通资料整理首轮直接给出包含六月、七月差异及两边来源的提纲。未触发 Skill，单次结果只能确认交付正确。已有的通用 Skill 三个用例均通过，覆盖自然选用、无关对照和显式调用时诚实报告脚本不可用。[通用 Skill 真实用例](../../test/integration/chat_send_live/chat_send_live_skills_test.dart) |
| 主机 SQLite 和模型替身 | 分支对照中，原会话后续请求能看到原有的测试标记。创建分支不发模型请求，用户编辑后发送的新会话请求只含选中的回答和追加问题。原问题及原会话的未选内容不进入新会话。使用生产的会话上下文和 TurnHarness。[分支入口](../../lib/controllers/chat_branch_controller.dart) · [会话上下文](../../lib/services/session_context_service.dart) |
| 主机聊天专项 | 11 个既有测试文件共 188 项通过，涉及分支、输入、待办、补充队列、侧栏、个人任务、发送、追问、恢复、任务通知和模拟投影。[输入用例](../../test/widgets/chat_input_test.dart) · [发送用例](../../test/controllers/chat_send_coordinator_test.dart) · [任务通知用例](../../test/providers/task_notifications_test.dart) · [投影集成](../../test/services/simulated_turn_projection_integration_test.dart) |
| 主机目录与模型专项 | 107 项既有测试通过，覆盖模型管理、作品和小应用目录、来源复用及推荐等相关路径。上述补测分别覆盖已有用例遗漏的状态切换。[模型管理](../../test/pages/provider_form_page_test.dart) · [推荐实现](../../lib/services/model_recommendation_runner.dart) |
| 主机解耦测试 | 48 项专项通过，覆盖 Skill 启动和发布保护、个人任务调度、运行及状态 UI、DeepWiki 公共仓库及连接撤销、只读子任务文件范围和取消。替身用例验证应用如何处理决定和失败，不计入模型主动使用的证据。[Skill 启动](../../test/bootstrap/runtime_host_services_test.dart) · [任务执行](../../test/services/personal_task_worker_test.dart) · [DeepWiki](../../test/services/mcp/deep_wiki_mcp_client_test.dart) · [子任务](../../test/services/read_only_subagent_runner_test.dart) |

## 修复复验

基线的空替换路径问题已在本地提交 `68dc467` 修复。独立用例对照了修复前后的同一参数。空值、空字符串和纯空白按省略字段处理，显式替换仍检查目标路径、会话归属和实例状态，相关定向测试 13 项通过。[应用工具测试](../../test/tools/handlers/create_application_tools_test.dart)

小米 14 上用同一句自然请求复验 GPT-6 Luna Responses，应用指南和创建共两次模型请求，生成可打开的卡片。首次打开显示 0，点两次 Add 显示 2，覆盖安装后从作品目录重开仍为 2。点 Reset 并再次重开显示 0。该路径使用真实模型、正式聊天入口和 Android WebView。[Android 安装脚本](../../scripts/android_install_debug.sh)

真机录屏在应用卡交付前捕获一帧 Flutter `Duplicate keys found` 错误框，状态条在相邻帧切换文案。测试在 24 ms 间隔内切换执行、写作、执行和思考，复现状态 `Stack` 的执行文案键重复。`ebae438` 将文案键和转场实例分开，回归通过。另一个受控测试确认历史校验曾将卡片从 70 dp 改为 96 dp，并推移下方内容。修复后首次校验、确认和刷新期间尺寸、底色与相邻行位置一致，校验通过才允许打开。同机同提示复验，两次都经过应用结果后直接交付的路径。按 30 fps 对齐采样，修复前捕获 1 帧红色错误框，修复后 907 帧没有检测到该红色区域，人工核对交付前后的画面也未见错误框。[状态条回归](../../test/widgets/chat_blocks/chat_blocks_test.dart) · [应用卡回归](../../test/widgets/chat_blocks/artifact_block_test.dart)

通用拦截在 `f3ac539` 落地。同一工具在三个规划轮失败后，在当前输入内暂停。修正参数后成功、并行独立调用、未执行回执、用户引导、确认恢复和压缩接续按各自边界处理。模拟回归验证第四次调用不执行，跳过回执仍匹配原调用 ID，其他可用工具继续。只有暂停调用的决策可以纠正一次，连续重复以失败结束。限额按工具和用户输入生效，参考微软的熔断和暂态重试职责划分。[拦截规则](../architecture/agent-loop-boundaries-and-decoupling.md) · [Circuit Breaker](https://learn.microsoft.com/en-us/azure/architecture/patterns/circuit-breaker) · [Retry](https://learn.microsoft.com/en-us/azure/architecture/patterns/retry)

状态条这类重复键取决于多次更新是否发生在同一段退场动画中。代码库的 `AnimatedSwitcher` 同时用于单向过渡、可逆状态和自定义转场。现阶段保留行为回归和项目动效约定。[动效约定](../../.agents/skills/flutter-ui-design/references/motion-design-system.md)

## 基线检查和待验范围

- Flutter 3.35.7 的离线回归 2771 通过、1 跳过。静态分析 0 error、0 warning、131 info。Standard 导入图检查通过，覆盖 587 个文件。[验证指令](../ci/README.md)
- 修复后的全量离线回归 2780 通过、1 跳过。静态分析 0 error、0 warning、131 info。Standard 导入图检查通过，覆盖 588 个文件。[验证指令](../ci/README.md)
- 模型推荐的真实对照使用 GPT-6 Luna Responses，需求为活动配图只推荐一款生图模型，不联网查证。原生目录请求约 20.05 秒返回 `noCatalog`，0 项目录且没有分析模型请求。改用固定 8 项目录后约 20.10 秒返回 `incomplete`，实际向模型请求 1 次，未交付推荐。第二轮上游具体失败原因未确认，本轮无法评价真实选型质量。[模型推荐真实入口](../../test/integration/model_recommendation_live_test.dart)
- 桌面端 GPT-6 Luna 的个人任务真实模型对照因上游请求超时停止。实际任务的锁屏、系统唤起、重启后补调度和执行窗口仍需真机验收。
- 真机验证了首次创建、目录打开和重开持久化。显式替换及归属拒绝由定向工具测试覆盖。[应用工具测试](../../test/tools/handlers/create_application_tools_test.dart)
- 本轮真机结果限于 Standard 的小米 14。iOS PDF 读取时发送、手机真实后台通知和设置覆盖后返回、系统回收恢复、Labs 和其他 Android 机型仍需设备复验。

## 续验

- 小米平板 23046RP50C 的 Android Standard 使用隔离的生图配置，真机复现新增第二个模型后工具可见性和执行策略失效。显式选回原模型即恢复。编辑返回的隐藏筛选也在真机复现。未调用真实生图接口。[生图解析](../../lib/services/image_generation_config_resolver.dart)
- 同一平板安装正式 Labs Debug，空载荷冷启动和端内 DSH 未配置边界通过。端内恢复的构建依赖中，锁定的 SQLite、Node 和 OpenSSL 下载地址返回 HTTP 404，因此未运行端内恢复用例。[端内 DSH 验证](../superpowers/plans/2026-11-28-dsh-android-host-plan.md)
- iPhone Air 可启动已有 AIChat。当前签名团队的 iOS 开发描述文件缺失，Wi-Fi 验收环境也没有可用的触控自动化连接。实际合成 PDF 经 macOS PDFKit 提取后，iOS 通道替身复现读取未完成时发送零附件，晚到的 PDF 进入下一份草稿。[平台输入](../../lib/services/attachments/mobile_input.dart)
- 小米 14 的 Standard 正式入口用真实 GPT-6 Luna 完成一次计划。系统在计划时间后约 0.04 秒领取，约 3 秒后写回完成，应用当时仍在前台。另一次在系统接单后、计划时间前回收进程。JobScheduler 任务保留且条件满足，MIUI 明确拒绝启动 WorkManager 的 `SystemJobService`。该机的自然冷唤起、系统通知点击和实际阅读位置仍待复测。[个人任务执行边界](../superpowers/plans/2026-12-29-personal-task-android-pilot.md)

## 多项个人任务与本机时间

- 正式 Standard 从聊天发出一条包含两项任务的自然请求。GPT-6 Luna 在收到 `2026-12-30T12:04:48+08:00` 的设备时钟后将五分钟后换算为 `12:09:48`，将明天本机时间下午三点换算为 `2026-12-31 15:00`。本次模型分两次提出计划，使用当时的审批入口。测试计划已取消。[会话运行时上下文](../architecture/session-context-management.md)

## 个人任务直接排程和原对话执行

- 小米 14 的 Standard 正式入口在一次自然请求中收到两条任务。模型在相应规划轮收到本机时间 `12:34:00+08:00`，直接安排当天 `12:39` 和次日 `15:00`，没有中途确认。两张只读卡分别对应系统接单回执。测试中的两项未来计划已取消。
- 在同一手机用 GPT-6 Luna 安排立即执行的单次交接任务。原对话先结束创建请求，WorkManager 随后领取任务。模型执行约 3 秒。原对话出现带「个人任务」标记的任务正文和两行交接结果，任务卡显示「已完成」。SQLite 核对执行轮次与原请求的会话 ID 一致，模型为原会话的 GPT-6 Luna，计划本身未绑定模型。
- 小米平板 23046RP50C 的 Standard 集成用例使用隔离数据库和模型替身。应用处于暂停状态，真实 WorkManager 在计划时间后约 2.2 秒领取任务，约 0.4 秒写入原对话。核对原消息、任务输入、回答和输入事件的消息关联。[Android 后台验收](../../integration_test/personal_task_android_runtime_test.dart)
- 小米 14 的同一后台用例中，JobScheduler 显示作业满足条件但处于冻结状态。重新打开应用后才领取，SQLite 确认原对话追加成功。该机型的自然后台唤起仍受待机策略影响。
- 界面回归覆盖任务正文优先、编辑与取消、同一和多个会话的任务归属、已领取任务切换为只读，以及两套主题下的文字对比度、键盘和保存按钮。[弹窗与任务卡回归](../../test/widgets/personal_task_result_card_test.dart)
- 同一真实模型的普通问答对照直接返回两行交接内容，工具调用为零。全量离线回归 2798 项通过、1 项跳过。静态分析无错误和警告，有 131 条既有提示。Standard 导入图覆盖 591 个 Dart 文件。
- 小米平板的聊天集成用例通过，覆盖两组会话各两项任务、改期使旧版本无法领取、执行时改用原对话的新模型、原对话追加结果和跟进排队。用例将跨会话操作的等待放在模拟回执之后，系统回执超时由调度恢复专项覆盖。[聊天集成验收](../../integration_test/chat_creation_approval_test.dart)

## 验收状态盘点

按已提交的 `80d6b49` 核对历史发现与当前入口。Flutter 3.35.7 重跑 142 项定向测试，全部通过。追加的 4 项隔离对照复核了下表中的实现边界与已知缺口。

| 状态 | 验收项 | 当前证据与剩余范围 |
| --- | --- | --- |
| 通过 | 小应用新建、重复失败、交付抖动 | 小米 14 已用真实模型完成计数器首次打开、计数、覆盖安装后重开和重置。空替换字段、同工具的连续失败拦截及转场稳定性有专项回归。显式替换及归属拒绝由定向测试覆盖。 |
| 通过 | 一次性个人任务、原会话结果、本机时间 | 小米 14 的真实模型覆盖相对时间、同对话多项及沿用原模型执行。小米平板覆盖真实 WorkManager 的暂停态唤起，模型使用替身。跨会话、改期旧版本失效和超窗有自动化证据。 |
| 通过部分 | 个人任务失败提示与未读 | 当前详情区分原会话不可用、模型不可用和执行超时。分会话的后台投递和保留历史阅读位置已通过。设置页遮住当前会话且会话停在底部时，投递仍可能直接按已读处理；投递判断只使用应用前台状态。普通聊天后台通知已接入原生路由，仍缺通知点击后的真机验收。个人定时任务的完成回写入口尚未接入系统通知。[任务详情](../../lib/pages/personal_tasks_page.dart) · [投递回归](../../test/providers/personal_task_chat_delivery_test.dart) · [已读判定](../../lib/providers/chat_reading_position_providers.dart) |
| 已复现 | 生图备选、编辑返回 | 隔离配置再现从 1 个启用模型增加到 2 个且未显式选默认时，运行配置从首个模型变为无可用配置；显式指定原模型后恢复。平板已复现编辑返回后搜索框清空、列表仍按旧关键词过滤。[生图解析](../../lib/services/image_generation_config_resolver.dart) · [生图目录](../../lib/pages/image_model_management_page.dart) |
| 已复现 | 小应用与分支的导航 | 现有目录测试明确断言打开应用后已切到它的来源会话，验收缺口是只查看后回到先前会话。分支控制器测试确认旧草稿保留，弹窗仍在导航前返回选择结果，冲突随后才提示。[目录回归](../../test/pages/artifact_library_page_test.dart) · [分支回归](../../test/widgets/chat_branch_test.dart) |
| 已复现 | 网页精确来源与 DeepWiki 来源状态 | 本轮用 Web 存储复核有效期内的精确 URL 在 31 条后续抓取时有 1 条命中，新增第 32 条后有 0 条。也复核了成功的 DeepWiki 回执在回答未给 URL 时仍无来源条目，带 URL 时仍显示为引用。普通成功读页显示为已读取。[历史来源](../../lib/services/chat_history_sources.dart) · [来源投影](../../lib/services/presentation/turn_sources.dart) |
| 已复现 | 推荐预览返回 | 回到候选页会恢复勾选集合。当前结果页在预览期间移除候选列表，返回重新挂载时没有传入搜索词。DeepSeek 目录与 DeepSeek Flash 分析通过真实双预算对照。GPT-6 Luna 对照仍无可用推荐。[推荐面板](../../lib/widgets/settings/model_recommendation_sheet.dart) · [真实推荐测试](../../test/integration/model_recommendation_live_test.dart) |
| 部分样本 | 自然选用与费用 | 既有 Skill、DeepWiki 和只读子任务记录验证了应用可执行这些路径，也观察到成功后重复读取、Skill 创建前额外查询以及上游输出耗时。需要同一自然请求及无关对照才能判断路径重新选用和额外调用；固定回执与单次上游耗时仅代表其自身覆盖范围。当前周期任务处于产品待评估项。[调试用例](../../assets/debug/test_cases.json) · [功能待办](../feature_todo.md) |
| 环境阻塞 | iOS PDF、Labs 端内恢复、小米 14 自然冷唤起 | 本轮核实 PDF 提取进度事件仍只由 Android 发送。iPhone 复现需要可安装当前签名包的设备和可操作会话。Labs 空载启动已通过，端内恢复需要可用的锁定载荷依赖。小米 14 的系统冻结已有直接证据，恢复前台后可继续领取；读取实际通知、锁屏及重启后的调度窗口仍须分别验证。 |

## Skill 回执与补验

- 本地对话仅在实际读取或重读后显示可点击回执。点开按记录的安装 ID 与路径读取 Skill 面板，展示说明和指令。目录查询和复用现有加载都沿用执行过程。显式调用的回执随所属输入保留，回看也可打开。[界面回归](../../test/widgets/skill_read_receipt_test.dart)
- 模型推荐真实对照中，OpenAI 目录请求约 20 秒后超时。相同 GPT-6 Luna 在冻结的两项 DeepSeek 目录上，两档预算各发出一次请求，均未得到推荐。改用 DeepSeek Flash 分析相同目录，快速档约 24 秒、深入档约 51 秒，分别返回两条有效推荐。两档均到达预算边界，目录没有生图候选，结果仅覆盖该两项文本模型的推荐。[真实推荐测试](../../test/integration/model_recommendation_live_test.dart)
- iPhone Air 可通过 Wi-Fi 连通，当次未找到与项目签名团队匹配的开发身份和描述文件，也没有可运行的模拟器 Runtime。使用真实输入组件和 iOS 通道替身复现了 PDF 读取期间发出零附件、回调后 PDF 进入草稿。
- Labs 原生 RuntimeStore 与 HomeStore 共 5 项通过，打包 stage 1 项通过。端内固定依赖 SQLite、Node.js 和 OpenSSL 在官方源及三个镜像均返回 404，本地也没有匹配的缓存。未取得载荷真机恢复结果。
- 小米 14 的 Standard 正式入口使用 GPT-6 Luna 验证了两条路径。自然请求保存核对流程时，模型先读取「技能制作」，点击回执看到 `/skill-creator` 与对应指令，创建确认在本次验证中拒绝。显式调用 `/skill-creator` 时也显示并可点开该回执。重启应用后，原对话仍展示回执。
- 全量离线回归 2801 项通过、1 项跳过。静态分析无错误和警告，有 131 条既有提示。Standard 导入图覆盖 593 个 Dart 文件。

## 本轮并行复验

### 导航、未读与来源

在主机使用 Flutter 3.35.7 跑完 8 个隔离场景，并重跑 64 项既有回归，全部完成。界面场景使用生产 Widget、控制器和投递入口。来源场景使用固定的工具回执或实际本地存储。

| 路径 | 预期 | 实测 |
| --- | --- | --- |
| 跨会话查看小应用 | 从聊天 A 进入目录，打开聊天 B 的已停用应用并连续返回后，仍停留在 A。仅显式选择「回到原对话」才切换。 | 从侧栏和设置页各实跑一次。打开应用时切到 B，返回目录、再返回入口后仍是 B。两条路径都能正确打开和关闭应用详情。[目录路由](../../lib/pages/artifact_library_page.dart) |
| 分支预览遇到未发送草稿 | 保留旧草稿及本次预览选择，在面板中说明冲突。 | 实际选中仅引用回答。点击「新建分支草稿」后，弹窗收起，随后出现「新对话里还有未发送的草稿，已保留原稿」。原草稿、当前会话、对话数和消息数保持正确，预览选择随弹窗关闭。[分支预览](../../lib/widgets/chat_timeline/chat_branch_sheet.dart) |
| 设置页覆盖聊天时收到定时任务结果 | 设置页打开期间，原聊天新结果记为未读。 | 当前聊天在底部、应用保持前台。投递已把原任务正文和回答追加到目标会话，设置页仍在前景，未读 ID 与最新结果提示均为空。以同一设置页覆盖状态改为应用暂停时，未读 ID 正确记录为回答 ID。[投递实现](../../lib/providers/personal_task_chat_delivery_provider.dart) · [已读判定](../../lib/providers/chat_reading_position_providers.dart) |
| 历史网页精确 URL | 有效期内按精确 URL 找到两天前的成功抓取。 | SQLite 与 Web 均命中 31 条无关抓取后的目标。增加第 32 条后，两端都报告工具调用成功，但匹配数从 1 降为 0。[历史来源查询](../../lib/services/chat_history_sources.dart) |
| DeepWiki 来源 | 成功读取的文档索引在来源列表标记为已读取，即使回答省略 URL。 | 回答省略 URL 时无来源项，带上 URL 时显示已引用、未读取。相同 URL 使用成功网页读取回执时显示为已读取。[来源投影](../../lib/services/presentation/turn_sources.dart) |

### 生图目录和推荐预览

独立主机复验使用 390 × 844 的真实 Flutter 页面与隔离配置。推荐使用正常控制器和 TurnHarness，目录 HTTP 与模型回执使用替身。

| 路径 | 预期 | 实测 |
| --- | --- | --- |
| 新增生图备选 | 添加第二个可用模型后保留原来的默认。 | 新增 `second-backup-image` 前，`first-image` 是当前使用的模型。保存两个均启用的模型后，默认标记消失，运行配置变为 `null`。显式选回 `first-image` 后恢复。 |
| 生图模型编辑返回 | 编辑返回后，搜索框与列表过滤保持一致。 | 9 项目录搜索 `image-model-9` 后只显示第 9 项。进入编辑再返回，搜索文字和清除按钮消失，列表仍只有第 9 项。重新搜索 `image-model-1` 才看到第 1 项。 |
| 推荐预览返回 | 返回时保留搜索词和勾选。 | 8 项合成目录中搜索 `vision` 并勾选一项，返回后勾选仍在，搜索词丢失，之前过滤掉的候选重新出现。 |

### 模型设置修复复验

- 生图编辑器保存第二个模型后，原先唯一可用的模型继续作为默认。仓库回归覆盖添加备选供应商、追加模型、显式改选、原绑定失效，以及默认和目录写入失败后的重试。[编辑器回归](../../test/pages/provider_form_page_test.dart) · [设置仓库回归](../../test/repositories/app_settings_repository_test.dart)
- 生图编辑返回后，`image-model-9` 仍显示在搜索框中，列表仍筛到该模型。推荐预览返回后，`vision` 筛选和已勾选项均保留。两条路径都验证了清除搜索后恢复完整列表。[页面回归](../../test/pages/model_management_page_test.dart)

### Skill 管理

- 小米 14 从正式设置打开「管理 Skills」。两条预装项没有开关，唯一可切换项为用户安装的短文校对。停用再启用后，计数按 `3 / 3 → 2 / 3 → 3 / 3` 更新，已安装标题和开关行的实际屏幕坐标三次相同。测试恢复了原启用状态。
- 小米平板的精选目录 Android 集成用例通过。离线安装精选 Skill 后，模型与斜杠均可调用，停用后两条路径均不可调用，重开详情仍显示停用。设置面板的 Flutter 回归使用挂起的保存请求，在开始、下一帧和完成后核对受操作行的文字、开关坐标与相邻开关可用性。[精选目录真机入口](../../integration_test/skill_catalog_runtime_test.dart) · [管理面板回归](../../test/pages/skill_management_test.dart)
- 预装 Skill 的旧停用记录不影响可用性。文件工具的内容保护、已停用的用户 Skill、同轮重复调用复用正文以及新一轮按需读取均通过专项验证。管理页移除了「重复调用时重载」。
- 最终离线回归 2802 项通过、1 项跳过。静态分析无错误和警告，有 131 条既有提示。Standard 导入图覆盖 592 个 Dart 文件。

## Agent 运行与 Skill 接续复验

- 独立快照的离线回归 2828 项通过、1 项跳过。SQLite 与 Web 故障注入覆盖终答补投影和压缩续作。工具专项验证停止后不派发剩余调用，并为未执行项保留原调用身份。[恢复回归](../../test/repositories/chat_turn_recovery_test.dart) · [工具批次回归](../../test/services/decision_tool_call_executor_test.dart)
- DeepSeek Flash 在三轮基础 Skill 回归中共通过 9 次。长包样本中，模型主动加载并按结构化游标续读。检查发出的上下文确认包含文件末尾的 `NORTH-R917`，有一次最终回答写为 `NOR-R917`。模型输出的字符准确性与应用完整交付指令分别记录。[真实请求入口](../../test/integration/chat_send_live/chat_send_live_skills_test.dart)
- 个人诊断使用三条合成记录验证接收、查询与去重。三条均被接收，去重后两条，默认查询排除全部合成记录。[诊断规则](../architecture/logging.md)

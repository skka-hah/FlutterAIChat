# 小伴交办与任务接续

2026-12-30 · Standard 个人助手

## 用户路径

用户从会话抽屉点小熊猫头像打开小伴，在同一个输入框里提问、交办工作和补充要求。简短问题直接回答。需要独立执行的工作由模型按意图交办，用户可以继续聊天。可从会话内的交办回执或设置中的任务入口进入对应任务，看进度、读结果和继续补充。

小伴会话顶部中央显示同一个头像。右上角可编辑名字和性格、选择模型及查看任务。名字保存后同步到抽屉、欢迎页和小伴后续对话，也可清空恢复默认名「小伴」。静态画面只显示头部。点按轮换招手、歪头眨眼和举爪庆祝。顶部头像也会在开始处理问题、需要用户补充信息或回复成功完成时播放一次对应的短动作。重新打开会话或恢复历史时保持静态。动作使用固定触区，开启系统减少动态效果时保持静态头像。普通会话保留顶部模型选择。

每项任务有独立的本地执行会话。结果和待回应事项复用应用内通知。打开结果定位原消息，打开待回应回到原会话的处理面板。切换到其他会话、查看历史或继续编辑草稿时，通知只更新入口。打开通知与同意执行是两个动作。

小伴支持文本和公开网页调研。Android、iOS 和 macOS 的执行会话可以搜索、读取网页和向用户提问，沿用已有工具配置和访问策略。macOS 的 Release 沙盒允许模型请求和网页调研所需的出站网络连接。交办依赖 App 进程继续运行。已有 Android 一次性个人任务由系统调度，在「个人任务」管理，继续使用其独立的执行窗口和回执。

## 竞品流程与设计取舍

下表依据厂商公开说明与演示，套餐、地区和功能灰度按各产品说明。竞品如何为同时进行的任务解析模糊追问，仍需同用例实测。

| 产品 | 公开流程 | 首版采用的原则 |
| --- | --- | --- |
| ChatGPT dot / Scheduled | 从 dot 主会话交办，头像进入 Activity 看任务时间线，去对应任务补充要求或取回文件。每项任务有自己的会话，主会话内容按任务传递。Scheduled 可配置定时、受支持的应用事件和通知。 [dot 指南](https://help.openai.com/en/articles/20001530-getting-started-with-your-dot) · [Scheduled](https://help.openai.com/en/articles/10291617-scheduled-tasks-in-chatgpt) | 统一交办入口，保留任务归属和原结果入口。 |
| Claude Cowork | 新版统一 Claude 在任意会话接收简短问题或复杂交办，云端可同时运行多项工作，结果回对应会话。手机可以查看进度、改方向、回答问题，并接收完成或需要输入的通知。旧界面仍可能显示 Cowork 选项。 [统一 Claude](https://support.claude.com/en/articles/16761823-claude-cowork-and-chat-are-one-claude) · [跨设备 Cowork](https://support.claude.com/en/articles/15520349-use-claude-cowork-on-web-desktop-and-mobile) | 简短问答保持直接。交办后的输入和结果互相独立，待回应能回到原任务。 |
| Gemini Agent / Live | Agent 有一个连续会话，用户可随手提问并同时交办数项工作。Activity 查看进度，重要更新可主动提醒。Live 可在用户挂断或锁屏后继续并通知，产物可直接从 Live 界面打开。 [Agent 演示](https://gemini.google/overview/agent/) · [Gemini Live](https://blog.google/innovation-and-ai/products/gemini-app/new-gemini-live-agent/) | 用户交办后立即可以继续输入。普通进度留在任务目录，结果和待回应进入原有通知入口。 |
| OpenClaw | 子任务在独立会话执行，默认不带用户聊天历史，结果回发起 Agent。需要由用户接续时可以创建可见的会话。Gateway 的 Automations 单独负责定时、事件和交付。 [子任务](https://docs.openclaw.ai/tools/subagents) · [Automations](https://docs.openclaw.ai/automation/cron-jobs) | 每项任务有稳定会话和独立的上下文。按需交办与系统定时使用各自的执行契约。 |

OpenClaw 用工作区内的 Markdown 文件保存性格、语气和身份。ChatGPT dot 在对话和 Customize 中提供行为编辑，工具权限由独立规则管理。FlutterAIChat 的手动编辑和已获权限的模型编辑写入同一份私有性格文件。 [OpenClaw 工作区](https://docs.openclaw.ai/concepts/agent-workspace) · [ChatGPT dot 行为设置](https://help.openai.com/en/articles/20001530-getting-started-with-your-dot) · [dot 权限机制](https://openai.com/index/how-we-build-safety-security-and-privacy-into-dots/)

## 执行与数据边界

- Standard 在具备事务化任务与性格存储的宿主提供小伴，包括 Android、iOS、macOS 和 Web。原生端使用 SQLite 事务与私有文件存储，Web 端使用串行化事务快照与偏好性格存储。交办使用应用内 Agent 调度，不依赖 Android 系统定时服务。
- 只有小伴所属的本地助手会话可调用 `delegate_assistant_task`、`continue_assistant_task` 和 `list_assistant_tasks`。模型依据意图使用工具。创建传标题和独立任务文本，接续传已确认的任务 ID 和补充文本。回执无法定位时先查最近任务，仍存在多个合理目标时请用户选定。查询只返回当前助手下的任务标题、ID 和状态。
- 助手只传交办文本给执行会话。执行会话使用独立历史，新任务绑定交办时的主模型标识。模型密钥继续由现有配置提供。附件、文件操作、外部应用写操作和再次交办均在任务工具范围之外。
- 每个原始本地轮次及工具步骤最多保存一条交办。确认源轮次仍拥有执行权后写入，接收回执以持久化成功为准。执行会话经现有发送入口、`AgentRunManager` 和 `TurnHarness` 运行。同一任务的后续输入按其会话排队，其他任务遵守现有并发上限。
- 回执确认接收。任务目录从已保存的交办和执行记录读取排队、运行、待回应、完成、失败和中断。启动时把上一进程遗留且尚未启动的交办标记为中断，由用户决定是否重新提交。已保存结果和待处理交互沿用既有恢复语义。
- 性格配置在原生宿主以 `PERSONALITY.md` 存于应用私有助手目录、在 Web 宿主存于偏好性格存储，作为助手会话的附加提示进入模型。Android、iOS、macOS 和 Web 的小伴会话均提供 `update_assistant_personality`。用户要求调整日常语气或协作方式时，模型可更新性格配置。单次答复或交付物的风格只用于该输出，范围不清楚时询问是否应用于后续对话。模型写入沿用普通文件编辑的权限策略，按现有权限直接编辑，需要授权时在待办中请求「仅本次允许」或「始终允许」。持续授权可在设置中撤销。手动保存、直接编辑和授权后恢复均校验版本与所属会话。性格配置不参与工作会话的上下文或工具授权。

代码入口见 [助手服务](../../../lib/services/assistant_task_service.dart)、[交办工具](../../../lib/tools/handlers/assistant_task_tool_handlers.dart)和[本地执行边界](../../architecture/agent-loop-boundaries-and-decoupling.md)。

## 验收方案

分别记录离线断言、实际模型首次选择和真机操作结果。自然请求保持相同的模型、配置和初始上下文，首发用例直接描述目标。改写、追问和重试另记。

| 场景 | 预期结果 |
| --- | --- |
| 普通问答与反例 | 在小伴会话中发“交办是什么意思”“帮我把这句话改得自然一点”，直接完成，助手任务列表和执行槽无变化。普通会话保留原有问答与工具行为。 |
| 明确交办与并发 | 发“你继续查三张周末交通票的官方价格和适用范围，我接着聊”，收到接收回执。另交办同类独立任务后继续提问，两项任务各自推进，输入草稿与结果归属保持正确。 |
| 接续与歧义 | 两项调研在运行时，用标题明确要求其中一项补充退款规则，仅该任务收到补充，另一项照常运行。发送“给那个也加退款规则”且无法唯一辨认时，询问目标再接续。 |
| 待回应与结果 | 任务缺少必要条件时，原会话有待回应。切到别的会话后从铃铛进入，定位到对应任务和交互。完成时同样定位原结果，当前草稿和其他未读项保留。验证既有普通会话的审批仍需明确确认。 |
| 停止与重启 | 在持久化前撤销原执行，未登记任务。对同一工具步骤重复提交，只保留一条请求。进程退出前有已登记的未启动任务时，重启后显示中断，核对没有新增模型调用或工具动作。分别检查已完成结果和已有待回应仍可打开。 |
| 产品与能力 | Android 和 iOS 真机复核入口、回执、任务列表、原会话与通知。用[启动装配测试](../../../test/bootstrap/assistant_runtime_test.dart)覆盖 Android、iOS、macOS、产品关闭与存储不支持的情况。验证独立一次性定时任务仍走原入口，交办工具之外的宿主动作不进入执行会话。 |
| 小伴身份与设置 | 从抽屉头像打开小伴，验证点按和实时处理状态的短动作，以及系统减少动态效果。右上角打开设置，确认名字、模型和性格修改各自保存。修改名字后核对抽屉与欢迎页，普通会话仍显示自己的模型入口。 |
| 性格变更 | 按[调试用例](../../../assets/debug/test_cases.json)验证有权限时直接保存日常偏好、缺少权限时申请编辑、单次回答不改文件。分别允许一次、持续授权、拒绝、撤销和在授权前手动另存，核对文件版本、后续回复和可见回执。 |

重点验证入口与用例见 [交办工具测试](../../../test/tools/handlers/assistant_task_tool_handlers_test.dart)、[持久化测试](../../../test/repositories/assistant_task_repository_test.dart)、[导航测试](../../../test/widgets/assistant_task_navigation_test.dart)和[现有通知测试](../../../test/providers/task_notifications_test.dart)。真机使用 [Android Debug 安装流程](../../ci/README.md)。

## 首版验证记录

- 小米 14 的 Standard 入口以 GPT-6 Luna 发起自然请求。早期版本同一个工具携带可选的创建与续办字段，真实模型首次选中交办工具后遇到参数校验失败。拆分两个动作后，新主题的自然请求成功交办 Kotlin 空安全调研，独立执行会话实际调用网页搜索并完成。助手接着直接回答算术问题，再把补充示例交给同一个 Kotlin 任务会话。 [模拟执行与精确投递](../../../test/services/assistant_task_projection_integration_test.dart)
- 模拟集成覆盖执行中的快问、原任务续办、取消待回应时核销已排队续办，以及性格文件只进入助手提示。确认组件测试覆盖三种工具模式、长内容、清空和审批期间的版本变化。 [存储](../../../test/services/assistant_profile_store_test.dart) · [修改工具](../../../test/tools/handlers/update_assistant_personality_tool_handler_test.dart)
- 界面回归覆盖普通会话与助手入口分开、助手模型隔离、性格编辑冲突、低宽度大字号、头像命中、探身中间帧与系统减动。Android Standard 的最新 Debug 已使用锁定依赖覆盖安装在小米 14。探身动作的帧行为通过 Flutter 测试检查。 [头像测试](../../../test/widgets/assistant_avatar_test.dart) · [聊天页回归](../../../test/pages/chat_page_test.dart)

## 头像素材

五段动作由 GPT Image 分别生成原生 GIF。去除绿幕后转成透明 WebP，首尾沿用同一张静态头像。顶部头像使用 144 × 144 素材，欢迎页使用 352 × 352 素材。点按前准备下一段动作的首张活动帧，播放时按素材时序解码后续帧。 [头像](../../../assets/images/assistant/avatar.webp) · [招手](../../../assets/images/assistant/greeting-animation.webp) · [工作](../../../assets/images/assistant/working-animation.webp) · [犯难](../../../assets/images/assistant/puzzled-animation.webp)

Flutter 3.35.7 本机解码测量先预热 3 次，再取 30 次中位数。旧版起播前解码 12 帧用时 20.3 毫秒。新版解码到首张活动帧在 144 像素素材约 1.4 毫秒，在 352 像素素材约 2.6 毫秒。测量只记录内存素材解码，屏幕呈现另用小米 14 的 Standard Debug 录屏检查。顶部头像实测轮播三种点按动作，改名后抽屉即时更新，清空后恢复「小伴」。

生成提示词

> 参考图一是静态头像，参考图二是探身挥手的姿态。保留温暖立体的橙色毛发、圆眼镜、棕色爪子和青绿色背心。固定正面机位和光照，以纯绿色背景生成 12 帧 GIF，每帧 100 毫秒。先显示头部，小熊猫向镜头探出上半身，抬起一只爪子挥手一次，再收回到原来的头部构图。所有帧都保留耳朵和爪子，无道具、文字或声音。

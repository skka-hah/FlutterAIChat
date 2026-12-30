# 个人助手交办与任务接续

2026-12-30 · Android Standard 首版

## 用户路径

用户从会话抽屉打开固定的「个人助手」，在同一个输入框里提问、交办工作和补充要求。简短问题直接回答。需要独立执行的工作由模型按意图交办，用户可以继续聊天。可从会话内的交办回执或助手设置的「助手任务」进入对应任务，看进度、读结果和继续补充。

助手会话顶部中央显示小熊猫头像。右上角进入助手设置，集中选择模型、编辑性格文件和查看任务。静态画面只显示头部。头像进入时播放一次短动作，之后点按轮换探身招手、歪头与轻跳。招手时上半身短暂出现，动作结束收回，聊天布局保持稳定。开启减少动态效果时直接显示静态头像。助手模型选择只更新此助手会话。普通会话保留顶部模型选择。

每项任务有独立的本地执行会话。结果和待回应事项复用应用内通知。打开结果定位原消息，打开待回应回到原会话的处理面板。切换到其他会话、查看历史或继续编辑草稿时，通知只更新入口。打开通知与同意执行是两个动作。

首版支持文本和公开网页调研。执行会话可以搜索、读取网页和向用户提问，沿用已有工具配置和访问策略。交办依赖 App 进程继续运行。已有 Android 一次性个人任务由系统调度，在「个人任务」管理，继续使用其独立的执行窗口和回执。

## 竞品流程与设计取舍

下表依据厂商公开说明与演示，套餐、地区和功能灰度按各产品说明。竞品如何为同时进行的任务解析模糊追问，仍需同用例实测。

| 产品 | 公开流程 | 首版采用的原则 |
| --- | --- | --- |
| ChatGPT dot / Scheduled | 从 dot 主会话交办，头像进入 Activity 看任务时间线，去对应任务补充要求或取回文件。每项任务有自己的会话，主会话内容按任务传递。Scheduled 可配置定时、受支持的应用事件和通知。 [dot 指南](https://help.openai.com/en/articles/20001530-getting-started-with-your-dot) · [Scheduled](https://help.openai.com/en/articles/10291617-scheduled-tasks-in-chatgpt) | 统一交办入口，保留任务归属和原结果入口。 |
| Claude Cowork | 新版统一 Claude 在任意会话接收简短问题或复杂交办，云端可同时运行多项工作，结果回对应会话。手机可以查看进度、改方向、回答问题，并接收完成或需要输入的通知。旧界面仍可能显示 Cowork 选项。 [统一 Claude](https://support.claude.com/en/articles/16761823-claude-cowork-and-chat-are-one-claude) · [跨设备 Cowork](https://support.claude.com/en/articles/15520349-use-claude-cowork-on-web-desktop-and-mobile) | 简短问答保持直接。交办后的输入和结果互相独立，待回应能回到原任务。 |
| Gemini Agent / Live | Agent 有一个连续会话，用户可随手提问并同时交办数项工作。Activity 查看进度，重要更新可主动提醒。Live 可在用户挂断或锁屏后继续并通知，产物可直接从 Live 界面打开。 [Agent 演示](https://gemini.google/overview/agent/) · [Gemini Live](https://blog.google/innovation-and-ai/products/gemini-app/new-gemini-live-agent/) | 用户交办后立即可以继续输入。普通进度留在任务目录，结果和待回应进入原有通知入口。 |
| OpenClaw | 子任务在独立会话执行，默认不带用户聊天历史，结果回发起 Agent。需要由用户接续时可以创建可见的会话。Gateway 的 Automations 单独负责定时、事件和交付。 [子任务](https://docs.openclaw.ai/tools/subagents) · [Automations](https://docs.openclaw.ai/automation/cron-jobs) | 每项任务有稳定会话和独立的上下文。按需交办与系统定时使用各自的执行契约。 |

OpenClaw 用工作区内的 Markdown 文件保存性格、语气和身份。ChatGPT dot 在对话和 Customize 中提供行为编辑，工具权限由独立规则管理。FlutterAIChat 用同一份私有性格文件接收手动编辑和确认后的模型提案。 [OpenClaw 工作区](https://docs.openclaw.ai/concepts/agent-workspace) · [ChatGPT dot 行为设置](https://help.openai.com/en/articles/20001530-getting-started-with-your-dot) · [dot 权限机制](https://openai.com/index/how-we-build-safety-security-and-privacy-into-dots/)

## 执行与数据边界

- 只有 Android Standard 的本地助手会话可调用 `delegate_assistant_task`、`continue_assistant_task` 和 `list_assistant_tasks`。模型依据意图使用工具。创建传标题和独立任务文本，接续传已确认的任务 ID 和补充文本。回执无法定位时先查最近任务，仍存在多个合理目标时请用户选定。查询只返回当前助手下的任务标题、ID 和状态。
- 助手只传交办文本给执行会话。执行会话使用独立历史，新任务绑定交办时的主模型标识。模型密钥继续由现有配置提供。附件、文件操作、外部应用写操作和再次交办均在任务工具范围之外。
- 每个原始本地轮次及工具步骤最多保存一条交办。确认源轮次仍拥有执行权后写入，接收回执以持久化成功为准。执行会话经现有发送入口、`AgentRunManager` 和 `TurnHarness` 运行。同一任务的后续输入按其会话排队，其他任务遵守现有并发上限。
- 回执确认接收。任务目录从已保存的交办和执行记录读取排队、运行、待回应、完成、失败和中断。启动时把上一进程遗留且尚未启动的交办标记为中断，由用户决定是否重新提交。已保存结果和待处理交互沿用既有恢复语义。
- 性格文件 `PERSONALITY.md` 存于应用私有助手目录，作为助手会话的附加提示进入模型。手动保存和 `update_assistant_personality` 都校验文件版本。模型提案展示完整正文并逐次确认。确认前发生手动编辑时，保留较新的版本。性格配置不参与工作会话的上下文或工具授权。

代码入口见 [助手服务](../../../lib/services/assistant_task_service.dart)、[交办工具](../../../lib/tools/handlers/assistant_task_tool_handlers.dart)和[本地执行边界](../../architecture/agent-loop-boundaries-and-decoupling.md)。

## 验收方案

分别记录离线断言、实际模型首次选择和真机操作结果。自然请求保持相同的模型、配置和初始上下文，首发用例直接描述目标。改写、追问和重试另记。

| 场景 | 预期结果 |
| --- | --- |
| 普通问答与反例 | 在个人助手中发“交办是什么意思”“帮我把这句话改得自然一点”，直接完成，助手任务列表和执行槽无变化。普通会话保留原有问答与工具行为。 |
| 明确交办与并发 | 发“你继续查三张周末交通票的官方价格和适用范围，我接着聊”，收到接收回执。另交办同类独立任务后继续提问，两项任务各自推进，输入草稿与结果归属保持正确。 |
| 接续与歧义 | 两项调研在运行时，用标题明确要求其中一项补充退款规则，仅该任务收到补充，另一项照常运行。发送“给那个也加退款规则”且无法唯一辨认时，询问目标再接续。 |
| 待回应与结果 | 任务缺少必要条件时，原会话有待回应。切到别的会话后从铃铛进入，定位到对应任务和交互。完成时同样定位原结果，当前草稿和其他未读项保留。验证既有普通会话的审批仍需明确确认。 |
| 停止与重启 | 在持久化前撤销原执行，未登记任务。对同一工具步骤重复提交，只保留一条请求。进程退出前有已登记的未启动任务时，重启后显示中断，核对没有新增模型调用或工具动作。分别检查已完成结果和已有待回应仍可打开。 |
| 产品与能力 | 真机 Android Standard 覆盖查看回执、任务列表、原会话与通知。验证 Labs 和其他平台的产品装配边界。验证独立一次性定时任务仍走原入口，交办工具之外的宿主动作不进入执行会话。 |
| 助手身份与设置 | 在空态和有历史的助手会话识别顶部头像，验证点按轮换短动作与减少动态效果。右上角打开设置，确认模型和性格修改各自保存，普通会话的模型入口与设置保持一致。 |
| 性格变更 | 手动保存后下一轮模型可读到新性格，普通会话与工作会话沿用各自配置。在聊天提出性格变更，分别确认、取消、和确认前手动另存，核对实际文件版本和用户可见回执。 |

重点验证入口与用例见 [交办工具测试](../../../test/tools/handlers/assistant_task_tool_handlers_test.dart)、[持久化测试](../../../test/repositories/assistant_task_repository_test.dart)、[导航测试](../../../test/widgets/assistant_task_navigation_test.dart)和[现有通知测试](../../../test/providers/task_notifications_test.dart)。真机使用 [Android Debug 安装流程](../../ci/README.md)。

## 首版验证记录

- 小米 14 的 Standard 入口以 GPT-6 Luna 发起自然请求。早期版本同一个工具携带可选的创建与续办字段，真实模型首次选中交办工具后遇到参数校验失败。拆分两个动作后，新主题的自然请求成功交办 Kotlin 空安全调研，独立执行会话实际调用网页搜索并完成。助手接着直接回答算术问题，再把补充示例交给同一个 Kotlin 任务会话。 [模拟执行与精确投递](../../../test/services/assistant_task_projection_integration_test.dart)
- 模拟集成覆盖执行中的快问、原任务续办、取消待回应时核销已排队续办，以及性格文件只进入助手提示。确认组件测试覆盖三种工具模式、长内容、清空和审批期间的版本变化。 [存储](../../../test/services/assistant_profile_store_test.dart) · [修改工具](../../../test/tools/handlers/update_assistant_personality_tool_handler_test.dart)
- 界面回归覆盖普通会话与助手入口分开、助手模型隔离、性格编辑冲突、低宽度大字号、头像命中、探身中间帧与系统减动。Android Standard 的最新 Debug 已使用锁定依赖覆盖安装在小米 14。探身动作的帧行为通过 Flutter 测试检查。 [头像测试](../../../test/widgets/assistant_avatar_test.dart) · [聊天页回归](../../../test/pages/chat_page_test.dart)

## 头像素材

头像和招手姿态使用内置 ImageGen 生成，保存为 512 × 512 透明 WebP。圆耳、浅色脸颊和圆眼镜用于顶部小尺寸辨识。探身时保留同一张脸，短暂露出身体和抬起的爪子。 [头像](../../../assets/images/assistant/avatar.webp) · [招手](../../../assets/images/assistant/greeting.webp)

> Redesign the referenced head-only red-panda personal assistant avatar into an original, dramatically more abstract and adorable character icon for a 40-pixel mobile chat toolbar. Reduce it to a single soft, slightly asymmetrical squishy terracotta bean-shaped head with two tiny rounded ears and a very simple cream pair of cheek shapes. Keep the recognizable thick round chocolate glasses, two tiny dot eyes and one small cheerful curved mouth. Express friendliness through proportion, not detail: broad pillowy cheeks, tiny ears, tiny face. Flat modern 2D cutout style, solid warm terracotta, cream and dark chocolate tones, at most four simple color masses, crisp smooth silhouette. No drawn fur, gradient, grain, shiny highlights, outline around the outer body, decorative sparkle, prop, badge, text, body, clothing, paws, background or shadow. Front-facing with a barely perceptible tilt, all content centered and filling about 76 percent of the square width. Output one isolated head only with real transparent background. This is a wholly original mascot, not a logo or a recognizable franchise character.

> Create the peek-and-wave animation pose of exactly the tiny abstract red panda icon in the reference. Reuse the same simple orange bean head silhouette, undersized cream ears, creme cheeks, bold round dark brown glasses, dot eyes, and little smiling arc. Change as little as possible about its head and face. Under the head add only a compact round orange torso with a small cream chest patch, and at viewer right one small casually lifted round paw with two simple cream pads, clearly separated from the glasses and cheek, as if the character has just popped up out of the chat toolbar to greet the user. The head remains the visual focus and should occupy about 61 percent of the square canvas width, sitting in the upper-middle, with nearly matching face proportions to the supplied avatar. The entire visible half body, ears and waving paw fit in one square with transparent margins. Keep the exact same bold flat color cutout look, small number of solid warm color shapes and crisp rounded outline, readable at 50 pixels. No clothing, shading, fur detail, structural contours, sparkles, outlines around the silhouette, scenery, text, logo, badge, floor or shadows. One original character only. Genuine transparency, and tightly aligned to the facial scale of the source avatar when this image is shown at 1.24 times the avatar display size.

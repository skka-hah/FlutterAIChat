# 设计评审与验证

以[界面规范入口](../SKILL.md)和本次需求为依据。先弄清用户想完成什么，找出出现问题的具体状态，沿触发、反馈、完成、取消和返回路径检查。对已有页面先诊断层级、阅读节奏和交互步骤，再决定修改布局、控件、状态管理还是主题。一次改造保持同一套组件语言。

## 先看整页，再逐项检查

新增或重排页面、面板时，先看常用手机宽度下的完整首屏，再看局部。对照[白底总览与编辑示例](page-design.md)，先判断实际渲染能否回答以下问题。

1. **第一眼落在哪里？** 暂时缩小整页，看最大的色面、最重的文字和最醒目的图形是否共同指向当前任务。若先看到大片空框、计数或无关装饰，重新分配空间。
2. **哪些内容属于一组？** 不逐字阅读也能看出同类项和跨组边界。若整页显得散乱，先减少常驻信息，调整字阶、对齐和疏密。去掉装饰底色或重复图标后仍能轻松扫读时，优先更简洁的版本。
3. **什么可以点？** 暂时遮住尾部箭头，看关键入口能否与说明文字区分。恢复原图后核对名称、图形、点击区与动作是否相符。
4. **文字实际对齐了吗？** 恢复原尺寸，沿同级标题、摘要和尾部控件画参考线。找出每次偏移的布局原因。分别检查字形层次与背景对比度，避免拿其中一项替代另一项。

上述问题有明显缺陷时，即使单个控件和自动测试通过，仍需给出整页改进意见。实施改版时用相同数据、字号和窗口复看，说明用户第一眼更容易发现了什么。不要只汇报换了组件或调整了间距。

## 按影响范围选择证据

- 整页结构。确认首屏能辨认对象、当前值和提交范围。换成长值、大字号和打开键盘的状态，复核原值、光标和主要操作是否可达。
- 混合设置。按场景验证「单项保存 → 外层关闭 → 重开」「输入未保存内容 → 查看子页 → 返回」「带草稿 → 选择记录跳转 → 返回」。对照原值、草稿、最终生效值和所属对象，检查取消、返回、遮罩及下拉是否符合承诺。区分截图观察、源码推断和实测结果。
- 组件选型与视觉。按[全产品设计基准](../SKILL.md#全产品设计基准)核对组件角色和实际操作。用 shadcn/ui 的对应组件检查状态、焦点与取消路径，再看整页是否保留 Claude 风格的阅读层次。复用已有组件时重点检查使用场景。新增或调整共享控件时，说明移动端取舍并复核其他调用处。
- 新页面与组件。检查主次、控件角色与点击范围，核对紧凑布局、长内容、中文混排、空态、禁用、错误、重试、权限和键盘。菜单要能区分当前对象、动作、选项和后果。保留安静的阅读空间，不为增加装饰强行改版。
- 长目录与批量探测。用 30 项真实长度的样本记录同一屏宽下首屏可辨认、可点的条数和找到末项所需的操作。390 × 844、默认字号、单行名称的模型探测面板以约 10 项为参考。不要靠缩小触区或截掉关键差异达标。复核同名不同 ID、重复返回、跨筛选勾选、全选结果、取消后原目录与未保存编辑、零结果清空恢复，以及键盘弹出和收起时的焦点与文本。
- 异步操作。加载指示只在请求实际进行时出现，结束后不留占位。翻页、收起再打开不得重复提交同一授权。检查失败后原处重试、返回旧会话和请求替换。涉及删除时，在确认前说明作用范围，执行时再次核对对象。
- 涉及聊天。按[聊天交互](chat-interaction-standard.md)末尾清单走受影响的完整流程，关注历史、草稿、滚动、异步任务的归属，以及切换会话后的旧回调。界面状态与实际执行一致。
- 回答阅读。对照中文标点前后的实际字重，检查代码和表格的显示与复制。关闭长代码换行、横滑宽表格，再追加正文、结束生成和追加下一条消息。比较同一单元格的屏幕坐标和换行选择。增减列宽时不触摸表格也要看到边缘提示更新。系统字号放大后量相邻代码行的基线距离。
- 阶段与过程。逐帧看思考、连续工具调用、生成回复和等待确认，插入短于一帧的连续更新。检查最新文案、读屏名称、主动画数量和悬浮计时位置。预览连续增高、快速反向开合详情、切换减动和阅读屏幕下方答案时，核对实际绘制行数、当前高度、点击和焦点。
- 首发与待办。延迟保存会话和消息，比较回填 ID 前后的气泡位置、透明度和欢迎区点击。长题选「其他」后逐帧开合键盘，检查可用高度跨过 450 时没有跳变。输入中轻拉回位、切换减动、跳过再答，核对光标、组合区和实际提交内容。问答紧接审批时用记录器验证原位连点不会授权。
- 设备选择。优先使用用户实际机型，或选一台有代表性的主流手机，以默认字号走完高频操作。常用基线可选 390 × 844 逻辑像素。检查首屏信息量、单手可达、安全区、滚动和键盘开合。布局确有差异时补一台常见尺寸。保留已有自动回归，极窄屏与超大字号等组合只在相关改动、已知缺陷或用户反馈时专项复核，无需逐一出图。
- 共用控件与主题。根据改动抽查内置配色和减少动态效果，主题目录逻辑验证额外测试主题。实底按钮双向切换可用状态时，从首帧开始核对[文字与背景的实际绘制颜色](../../../../test/theme/primary_button_transition_test.dart)。涉及桌面布局时检查限宽、侧栏、键盘与悬停。保持读屏语义、文字缩放和触区要求。
- 弹层与提示。确认框打开后按回车应取消，切换焦点后才能用回车确认。检查退出期间重复点按和返回后的焦点。面板分别试短内容、长说明、横屏安全区和键盘，确认操作仍可达，点遮罩或拖动不会提交。短提示出现和消失时保持输入焦点，长按图标查看提示不会触发点击。
- 结果回执。确认一条操作只对应一个可辨认的回执，多条结果可分别打开。检查关闭时是否保持原值，保存后是否更新原回执，以及结果已经执行或会话已切换时的编辑限制。使用两套内置主题、常用手机宽度和键盘打开状态核对正文层级、对比度及保存按钮。
- 审批首屏。打开后先确认主体能直接读到，再核对时间、模型、范围和后果能否扫读。将等权纵列、难以辨认的灰色文案和为查看正文多走一步视为评审问题。用两套内置主题和较大字号复核正文、字段值及说明相对实际背景的对比度，以及编辑后提交是否采用当前值。短正文直接展示，长正文能滚动阅读，不能靠缩小文字或隐藏必要信息换取紧凑。
- 交互变化。检查正常、按下或拖动、完成或撤销、快速重复操作。对照[动效与加载](motion-design-system.md)检查真实帧、结束后停动与读屏。键盘、焦点、权限、原生材质和媒体行为按平台复核。
- 原生 Liquid Glass（iOS 26+）。不能只凭静止截图验收，须在真机上对每个原生玻璃按钮执行**按住/长按不松手**检查：确认放大后的圆形/胶囊轮廓与外阴影完整无方形裁切边、背景无方底露馅；点按相邻按钮边缘确认透明溢出区不吞点击；横竖屏及窄屏截断时确认胶囊文字与溢出画布保持对齐。
- 按钮逐项检查按下时是否立即出现可见的局部反馈，松开、移出或取消后是否恢复。覆盖图标按钮、文字按钮和可点击行，并检查禁用、键盘焦点和减少动态效果时的状态。在滚动列表、抽屉和面板中做 60 毫秒左右的快速点按，确认着色未被延迟吞掉。检查着色是否被控件内的圆底、图片或上层不透明背景遮住，按住较久时不叠加两层。[按压反馈测试助手](../../../../test/support/press_feedback.dart)按这些条件断言实际像素。
- 可打断动效。用同一对象记录起始、中间与结束帧。在中间帧刷新、反向、改为减动再恢复，检查没有倒退、重播或过期回调。拖动时比较手指和手柄的实际位移，覆盖轻拉回位、快速反向、取消和双指按住确认后下拉。不能出现授权或提交。循环反馈至少对比两个不同时刻的真实帧，终态、等待和减动时确认停动。
- 先运行与变更相关的格式化、分析和行为测试。尽可能提供真实 Flutter 渲染或操作证据。说明设备、样例数据、模拟状态和未验证路径。不要用静态图证明交互正确。
- 正式界面从产品入口复核首屏、关键操作和返回。用于注入样例和验证运行时的临时界面可以简化，正式入口的视觉验收使用实际产品构建。

## 评审输出

按实际影响排序，给出复现路径、观察到的现象、违反的规则、最小有效修正和复测方法。P0 为功能不可用或存在误发、错误授权等重大风险，P1 为主流程明显受阻，P2 为局部不一致，P3 为细节打磨。没有证据的问题不凑数。用户要求实现时，在授权范围内修正并复查。

## 可复用的测试入口

- 图标、原生玻璃、面板、确认框与提示见 [app_chat_icons_test.dart](../../../../test/widgets/shared/app_chat_icons_test.dart)、[app_native_glass_test.dart](../../../../test/widgets/shared/app_native_glass_test.dart)、[ui_foundations_boundary_test.dart](../../../../test/scripts/ui_foundations_boundary_test.dart)、[app_bottom_sheet_test.dart](../../../../test/widgets/shared/app_bottom_sheet_test.dart)、[app_overlay_feedback_test.dart](../../../../test/widgets/shared/app_overlay_feedback_test.dart)。
- 输入、键盘逐帧位置与队列见 [chat_input_test.dart](../../../../test/widgets/chat_input_test.dart)、[chat_input_insets_test.dart](../../../../test/widgets/chat_input_insets_test.dart)、[chat_follow_up_strip_test.dart](../../../../test/widgets/chat_follow_up_strip_test.dart)。
- 待办见[输入与跳过](../../../../test/widgets/interaction/ask_user_question_card_test.dart)、[面板高度、焦点与失败恢复](../../../../test/widgets/interaction/pending_decision_transitions_test.dart)、[浏览和授权防误触](../../../../test/widgets/interaction/pending_decisions_test.dart)。
- 对话通知见[横幅展示与关闭](../../../../test/widgets/task_notification_banner_test.dart)、[长答阅读与切换会话](../../../../test/widgets/task_notification_banner_scope_test.dart)。
- 回答阅读见[中文加粗](../../../../test/widgets/markdown/cjk_strong_rendering_test.dart)、[代码缩放](../../../../test/widgets/shared/highlighted_code_content_test.dart)、[表格边缘](../../../../test/widgets/markdown/rich_table_rendering_test.dart)、[流式追加](../../../../test/widgets/markdown/streamed_markdown_test.dart)与[定稿时的阅读位置](../../../../test/widgets/chat_timeline_reading_test.dart)。
- 生成反馈见[阶段切换与对比度](../../../../test/widgets/chat_blocks/chat_blocks_test.dart)和[过程展开、反向与滚动](../../../../test/widgets/turn_presentation_test.dart)。
- [调试页与重播](../../../../test/pages/component_motion_debug_page_test.dart)、[跟手与接管](../../../../test/widgets/shared/app_drag_to_collapse_test.dart)、[折叠与反向](../../../../test/widgets/shared/app_collapsible_test.dart)、[图标切换](../../../../test/widgets/shared/app_animated_icon_test.dart)、[运行与完成帧](../../../../test/widgets/shared/app_status_indicator_test.dart)。
- [问候与草稿](../../../../test/widgets/chat_empty_state_test.dart)、[消息入场](../../../../test/widgets/chat_message_list_test.dart)、[助手回执](../../../../test/widgets/assistant_task_navigation_test.dart)、[图片预览](../../../../test/widgets/chat_media_test.dart)。
- [目录行](../../../../test/widgets/shared/app_item_test.dart)、[多行输入](../../../../test/widgets/shared/app_text_area_test.dart)、[异步操作](../../../../test/widgets/shared/app_async_button_test.dart)、[空态与重试](../../../../test/widgets/shared/app_empty_alert_test.dart)、[骨架占位](../../../../test/widgets/shared/app_skeleton_test.dart)。
- [设置行的对齐和大字号](../../../../test/widgets/shared/app_settings_row_test.dart)、[小伴的改名、草稿与任务跳转](../../../../test/pages/chat_page_test.dart)、[性格保存重试与模型生效范围](../../../../test/widgets/chat_top_navigation_test.dart)。
- 动效与设置见 [action_mark_test.dart](../../../../test/widgets/action_mark_test.dart)、[settings_page_test.dart](../../../../test/pages/settings_page_test.dart)。
- 模型目录与选择见 [provider_form_page_test.dart](../../../../test/pages/provider_form_page_test.dart)、[model_search_field_test.dart](../../../../test/widgets/shared/model_search_field_test.dart)、[chat_top_navigation_test.dart](../../../../test/widgets/chat_top_navigation_test.dart)。
- 消息删除与分页见 [chat_message_actions_test.dart](../../../../test/widgets/chat_message_actions_test.dart)、[chat_page_test.dart](../../../../test/pages/chat_page_test.dart)。

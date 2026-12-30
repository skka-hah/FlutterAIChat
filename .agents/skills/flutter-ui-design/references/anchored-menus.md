# 锚定菜单

用户打开菜单时要能看出菜单属于谁、当前是什么值、点下一项会发生什么。参考 shadcn/ui 的组件分工、留白、局部反馈与入场方向。在 Flutter 客户端沿用项目主题、移动触区和系统字号。页面提供数据与行为，[共享菜单](../../../../lib/widgets/shared/app_menu.dart)负责定位、呈现与输入。

## 根据操作选组件

| 用户意图 | shadcn/ui 参考 | 项目用法 |
| --- | --- | --- |
| 点「更多」对一个对象执行操作 | [Dropdown Menu](https://ui.shadcn.com/docs/components/base/dropdown-menu) | `AppMenuButton` 搭配 `AppMenuItem`。以动词命名，图标帮助扫读，动作行不显示勾选。见[模型管理](../../../../lib/pages/model_management_page.dart)。 |
| 查看或切换唯一当前值 | [Dropdown Menu Radio Group](https://ui.shadcn.com/docs/components/base/dropdown-menu) 与 [Select](https://ui.shadcn.com/docs/components/base/select) | 触发器显示当前值和下拉符号，传 `selectedValue`。沿用 shadcn/ui 的 Base UI 版两者共有的尾部勾选，前方可放辨识图标。见[抽屉筛选](../../../../lib/widgets/chat_drawer.dart)和[对话偏好](../../../../lib/widgets/settings/chat_preferences_panel.dart)。 |
| 在消息或图片上长按 | [Context Menu](https://ui.shadcn.com/docs/components/base/context-menu) | `showAppMenu` 传 `globalPosition`，以手指或指针位置为锚点。已有整行点击区域的设置项可直接传行的上下文，避免嵌套点击。 |
| 输入时浏览补全建议 | [Command](https://ui.shadcn.com/docs/components/command) 与 [Combobox](https://ui.shadcn.com/docs/components/combobox) | [输入框](../../../../lib/widgets/chat_input.dart)用 [AppCommand](../../../../lib/widgets/shared/app_command.dart) 展示锚定建议，复用 `AppMenuPanel` 和 `AppMenuRow`。选择只更新当前草稿，按 Esc 收起建议时保留编辑焦点和光标。 |
| 阅读详情、编辑字段、搜索长目录或多步确认 | [Popover](https://ui.shadcn.com/docs/components/popover) 或 [Sheet](https://ui.shadcn.com/docs/components/sheet) | 根据内容和屏幕使用专用面板、`showAppBottomSheet`、确认框或页面。系统文本选择工具栏保留平台交互。 |

新增业务短菜单应复用以上入口，避免自行组合 `showMenu`、`PopupMenuButton` 和独立阴影。共享控件缺少必要能力时，先补齐对应交互和回归。

## 实例

下图为 Flutter 在 390 × 844、默认字号下渲染的实际控件，使用示例会话。重点看菜单与触发器的关系、信息层次和当前值。

| 抽屉筛选 | 设置单选 | 消息长按 |
| --- | --- | --- |
| ![图标区分状态，右侧标出当前筛选](../assets/menus/drawer.png) | ![选项下方解释实际行为](../assets/menus/choices.png) | ![删除置底并分组，普通动作没有勾选](../assets/menus/message.png) |

## 外观和反馈

- 菜单紧邻触发器，默认间距 4，屏幕安全边距 12。向可用空间更大的一侧展开，避开系统边缘和键盘。短菜单宽度随内容在 196 到 300 之间调整，空间不足时收窄，输入补全可使用更宽的阅读列。高度不足时只滚动菜单内容。
- 使用 [AppSurfaceRole.menu](../../../../lib/widgets/shared/app_surface.dart) 的实色纸面、细边与柔和投影，不叠加全屏暗幕。外圆角 16，内收 6，行圆角 10。选中背景四周保留纸面，避免铺满菜单的灰色方块。数值为当前主题的逻辑像素基线，调用方不重复指定。
- 整行可点，最小高 44，水平内距 12。主标签 15，必要说明 13，图标约 19。任务筛选用不同图形区分状态，简单数值直接排文字，无图标时收回左侧留白。说明只补充决策所需的后果，例如「排队」下的「答完后再处理」。字号增大时允许换行增高。
- 互斥项只在当前值显示尾勾、浅色圆角底和加重文字。普通项的焦点、悬停和按压只改变局部反馈，移动焦点不能改变选择。禁用项不可触发。删除等危险动作置底，用分隔与危险色标出，禁用时仍按禁用色呈现。确认和对象校验由业务持有。
- 打开时从靠近锚点的角淡入，缩放从 95% 到 100%，沿展开方向移动 4。进出分别使用 `quick` 和 `instant`，通过 `context.motionDuration` 跟随减少动态效果。收起时不改变底层页面的阅读位置。

## 交互验收

1. 用真实组件看整页、展开中间帧和收起结果。核对常用手机、两套内置配色、实际合成底色上正文对比度至少 4.5∶1，以及减少动态效果。补测靠边、键盘展开、320 宽和两倍字号。图形、尾勾和标签不能相撞，末项可达。
2. 读屏能识别触发器、菜单用途、当前值和禁用项。打开时当前可选项可见，转屏后仍贴近触发器。方向键跳过禁用项，回车只执行一次。点外部、系统返回和 Esc 均取消，不触发下层按钮或写入设置。关闭后再次打开，勾选与实际值一致。
3. 打开时固定操作对象。菜单关闭后和异步确认前复核页面、会话、对象和权限，目标变化时放弃旧操作。浏览、取消、重复点按不得授权、删除或发送。补全另测继续输入、选择和取消。
4. 回归入口包括[共享菜单](../../../../test/widgets/shared/app_menu_test.dart)、[抽屉](../../../../test/widgets/chat_drawer_test.dart)、[偏好保存](../../../../test/widgets/chat_preferences_menu_test.dart)、[消息操作](../../../../test/widgets/chat_message_actions_test.dart)、[命令建议](../../../../test/widgets/shared/app_command_test.dart)和[输入补全](../../../../test/widgets/chat_input_test.dart)。评审时分别说明 Flutter 渲染、自动交互和平台实测的覆盖范围。

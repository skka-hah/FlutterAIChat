# 视觉基础与组件收口规范

本参考汇总 FlutterAIChat 的视觉基础 Token、图标光学尺寸、字阶、色彩分工、页面外壳、断点与表单反馈规则。所有新增与改造页面优先直接查表复用，禁止凭感觉手写非标字号、圆角、硬编码色或混排图标家族。

## 图标与光学可见尺寸

### 图标家族统一
- **Flutter 界面统一使用 `LucideIcons`（`lucide_icons_flutter`）。** 与 shadcn/ui 及自绘 `ActionMark` 共用同一套 24×24 网格、约 2px 线性笔画语言，保证全局视觉重量一致。
- **原生与专用例外：** 仅 iOS 26 浮动导航（Liquid Glass）使用系统 SF Symbols（通过 `AppChatIcon.sfSymbol` / `sfSize` 映射）；站点图标保留原站 favicon（`SiteIcon`），过程加载与专用动作动效使用 `ActionMark`。
- **禁止混排：** 生产页面与共享控件禁止再使用 `CupertinoIcons` 或 Material `Icons`（除系统组件内部默认图标外），更不得在同一工具栏、菜单、设置组或操作栏中混排不同图标家族。

### 槽位尺寸与光学可见尺寸
`Icon.size` 控制的是字形外框（em-box），不是渲染后的墨迹包围盒。不同几何形状在相同 `size` 下可见体量差异明显，必须区分**可点触区**、**图标槽位**与**光学可见尺寸**：

- **可点触区：** 所有可交互图标按钮至少 `44 × 44` 逻辑像素，与图标本身大小解耦。
- **五档标准图标槽位（`AppIconSize`）：**

| Token | 逻辑像素 | 适用场景 |
| --- | --- | --- |
| `xs` | `14` | 紧凑内联状态图标、徽标附带图标、小折叠箭头 |
| `sm` | `16` | 状态指示器、队列行操作、搜索框前后缀、次级下拉箭头 |
| `md` | `18` | 常规默认：顶栏按钮、输入框辅助操作、回答底部操作、列表导航箭头 |
| `lg` | `20` | 行动卡片（`AppActionTile`）、空态/提示主图标 |
| `xl` | `24` | 大空态或独立强调图标 |

- **光学可见尺寸校准（`AppIcon` / `AppIconOptical`）：** 统一通过共享控件 [AppIcon](../../../../lib/widgets/shared/app_icon.dart) 在固定槽位中按几何轮廓微调缩放，确保相邻图标视觉等重、对齐中线：
  - `regular`（`1.0`）：常规开放线性图形（搜索、笔、文档、文件夹、话筒、齿轮等）。
  - `compact`（`0.90`）：实心填充或高面积占比方形/圆盘图形（如停止实心方块、实心勾选），防止比相邻线性图标显得“胀大”。
  - `narrow`（`1.08`）：低墨迹占比或窄小图形（如细小方向箭头 `chevronDown`/`chevronRight`、省略号、加号），防止比相邻圆形/方形图标显得“缩水”。
- **验收方式：** 评审图标大小时检查**同排相邻图标的可见墨迹高度与视觉重心**，不能只看代码里 `size` 数值相同。

## 字体与字阶

### 字体族与字重
- 排版统一走 `AppTypography` 或 `BuildContext` 语义扩展（`context.uiText(...)`），使用打包的 `AnthropicSans` + `NotoSansCJKSC` 回退链、代码 `JetBrainsMono`、首页问候 `AIChatWelcomeSerif`，尊重系统字号缩放。
- `HarmonyOSSansSC`、`OPPOSans`、`MiSans`、`AlibabaPuHuiTi` 仅用于 `DocumentFontPreviewScope` 调试对比预览，不得作为默认业务字体写死。
- 打包的 `NotoSansCJKSC` 包含 `w400` 与 `w500`：常规正文用 `w400`，行标题与轻强调优先 `w500`，页面/分组大标题使用 `w600` 时需在实机核对中英字重平衡。
- 计时、计数、进度百分比、滑块读数和上下文用量统一启用等宽数字（`FontFeature.tabularFigures()`）。

### UI 命名宇阶（`AppTextRole`）
禁止在 UI 层随意使用非标小数（如 `10.5 / 11.5 / 12.2 / 14.8`）或裸 `TextStyle(...)`。所有界面文字收敛到以下命名角色：

| 角色 (`AppTextRole`) | 字号 / 行高 | 默认字重 | 用途 |
| --- | --- | --- | --- |
| `pageTitle` | `22 / 1.25` | `w600` | 一级页面标题、抽屉标题 |
| `heroTitle` | `19 / 1.25` | `w600` | 详情主体名称、身份名称 |
| `sheetTitle` | `17 / 1.30` | `w600` | 底部面板标题、对话框标题 |
| `sectionTitle` | `16 / 1.35` | `w600` | 区块标题、输入正文（输入正文 `w400`） |
| `rowTitle` | `15 / 1.40` | `w500` | 设置行、菜单行、目录条目标题（强层级项可用 `w600`） |
| `body` | `14 / 1.40` | `w400` | 常规界面正文、表单输入、设置当前值、说明正文、按钮标签（按钮 `w500`） |
| `caption` | `13 / 1.40` | `w400` | 行内摘要、帮助说明、次级元信息、轻量操作标签 |
| `micro` | `12 / 1.35` | `w500` | 顶部模型名、徽标、时间戳、角标、极紧凑标签 |
| `welcome` | `30 / 1.30` | `w600` | 仅首页新对话问候（`AIChatWelcomeSerif`） |

### 文档阅读字阶（`FlutterMarkdownReaderTokens`）
聊天长文与历史回答保持独立阅读字阶：正文 `16/25`、辅助正文 `15/23`、H1 `22/30`、H2 `19/27`、H3 `17/25`、代码 `13/20`、表格 `14/21`。

## 色彩语义与特殊表面

- **交互色与状态色解耦：**
  - `actionInk`：主提交实底按钮与强交互主色。
  - `semantic.interaction.focus`：焦点边框、当前选中态（单选菜单、选中卡片、选中选项）。
  - `semantic.state.{running, success, warning, error, info}`：仅表达真实的任务或系统状态，禁止借用 `running` 当普通设置行装饰色或一般选中高亮色。
- **透明度基线：** 按压叠层固定前景色 `12%`；选中/状态浅底 `9%`；禁用态文字与图标 `38%`；模态遮罩 `21%`。
- **媒体叠层控件：** 图片、视频预览上的浮层按钮与角标统一使用 `colorScheme.scrim`（55%–65%）底板配 `semantic.text.inverse` 前景，禁止在 `lib/theme/` 之外硬编码 `Color(0x...)` 或 `Colors.white` / `Colors.black*`。
- **主题扩展性：** 当前内置主题（Claude、Olive Paper）均为浅色，所有业务页面和共享控件必须只消费 `AppThemeSpec` 语义色，保证未来接入深色主题时无需逐页返工。

## 间距、圆角、描边与表面层级

### 间距（`AppSpacing`）
| Token | 值 | 适用场景 |
| --- | --- | --- |
| `xxs` | `4` | 同组紧凑图文、标题与紧邻副标题间距 |
| `xs` | `8` | 图标与文字间距、按钮内紧凑垂直距、标签间距 |
| `sm` | `10` | 列表行内垂距、相邻小块间距 |
| `md` | `12` | 面板内距、表单字段间距、菜单内边距基准 |
| `lg` | `16` | 标准页面左右安全边距、区块间距、分组内边距 |
| `xl` | `20` | 宽松对话框边距、独立总览页大边距 |

### 圆角（`AppRadius`）
- `sm (8)`：徽标、Tooltip、内联代码块。
- `md (10)`：按钮、输入框、菜单行、嵌套在分组卡片内部的交互行。
- `lg (16)`：分组纸面、卡片、菜单外框、对话框、底部面板顶部圆角。
- `pill (999)`：胶囊按钮、圆形主键、进度轨道。
- **嵌套规则：** `lg (16)` 容器内的可点行或子块统一用 `md (10)`；禁止手写不在 `AppRadius` 内的非标数值（如 `12`、`14`、`18`）。

### 表面层级（`AppSurfaceRole`）
1. **阅读画布（`pageBackground`）**：最底层温暖纸面，不叠多余背景色块。
2. **分组纸面（`AppSurfaceRole.group`）**：`paper` 实底 + `1px divider` 细描边，无阴影，承载同类设置行和表单组。
3. **独立内容块（`AppSurfaceRole.figure`）**：`structuredSurface` 柔和底面 + `1px divider` 细描边，用于预览块、示意块、摘要容器，与白底分组区分。
4. **浮层（`AppSurfaceRole.menu`）**：`paper` 实底 + 柔和双层投影，仅用于锚定菜单、输入补全和悬浮指示卡片。

## 页面外壳与跨端断点

### 页面外壳（`AppPageScaffold`）
- 除聊天主页外，所有常规一/二级页面与详情页统一使用共享 [AppPageScaffold](../../../../lib/widgets/shared/app_page_scaffold.dart)：56px 顶部浮动标题区、柔和顶罩、统一返回按钮与居中限宽。
- 仅全屏画布、WebView 运行器或代码查看器（如独立应用运行页）允许紧凑实底工具顶栏，且按钮触区、图标家族与字号仍须遵循本规范。

### 响应式断点与内容列宽（`AppLayout`）
| 档位 | 视口宽度 | 布局行为 |
| --- | --- | --- |
| `compact` | `< 600` | 手机单栏，左右边距 `lg (16)` |
| `medium` | `600 – 1039` | 平板/窄窗，内容居中限宽 |
| `expanded` | `>= 1040` | 宽屏，支持可收合常驻侧栏与右侧来源面板 |

- **标准内容最大宽度：** 聊天阅读列 `720`（Web 宽屏 `860`）；设置/列表/表单页 `760`；底部面板与对话框 `440–560`。
- **桌面与 Web 交互：** 所有可点控件支持清晰的悬停态与键盘焦点环，弹窗与菜单支持 `Esc` 关闭和方向键/回车导航。

## iOS 26+ 原生 Liquid Glass 规范

在支持 Liquid Glass 的 iOS 26 及以上系统，**优先且尽可能在符合苹果设计定位的悬浮导航与控件层采用原生 Liquid Glass 和 SF Symbols**（通过 `#available(iOS 26, *)` 与运行时能力探测开启，旧系统及其他平台无缝降级为统一 Flutter 控件 + `LucideIcons`）。凡使用 Liquid Glass，必须遵循 Apple [Liquid Glass / Materials](https://developer.apple.com/design/human-interface-guidelines/materials)、[Buttons](https://developer.apple.com/design/human-interface-guidelines/buttons)、[Icons](https://developer.apple.com/design/human-interface-guidelines/icons) 与 [Toolbars](https://developer.apple.com/design/human-interface-guidelines/toolbars) 开发指南：

- **只用于悬浮控件层，绝不用于内容层：** 适用范围包括顶部浮动导航栏（首页与二级页返回/动作按钮）、悬浮回底按钮、独立悬浮工具栏及符合系统行为的浮层控件；**严禁**对正文阅读面、列表行、设置组、表单、卡片或弹窗正文套用玻璃材质。
- **禁止玻璃叠玻璃，相邻控件留足间距或成组：** 不得在玻璃表面之上再叠一层玻璃控件；同一工具栏内相邻的独立原生玻璃胶囊之间至少保留 `AppSpacing.xs`（`8pt`）间距，或放入同一 `UIGlassContainerEffect` / 原生胶囊组，避免按压放大碰撞或透明溢出区抢占相邻点击。
- **三层尺寸分离（布局槽位 / 命中热区 / 渲染画布）：** Flutter 的 iOS `UiKitView` 宿主默认按矩形紧裁原生视图；原生 Liquid Glass 的外阴影、折射边缘和按压/长按放大均会超出 `44×44` 槽位。禁止把 `UIButton` 直接铺满 `44×44` 的 `UiKitView`：Flutter 侧必须用外层 `SizedBox` 锁定布局与点击热区，内部通过 `OverflowBox` 为 `UiKitView` 四周预留透明溢出区（`bleed >= 16–18pt`）；UIKit 侧把按钮内缩回中心槽位，并通过 `point(inside:with:)` 仅响应按钮本体区域点击。
- **UIKit 透明底板与 Transform-Safe 布局：** 承载原生玻璃或圆角浮层的 `FlutterPlatformView` 容器与按钮必须显式声明 `backgroundColor = .clear`、`isOpaque = false`、`clipsToBounds = false`，按钮使用 `UIButton(type: .system)` 而非裸 `UIButton(frame:)`。在 `layoutSubviews` 中定位带系统缩放动效的子视图时统一使用 `bounds` + `center`（或 AutoLayout 约束），禁止直接覆写 `frame` 以免与按压缩放 `transform` 冲突。
- **浮动祖先容器显式 `Clip.none`：** 顶栏、悬浮按钮行等高度贴近控件尺寸的容器（如 `56px` 顶栏包 `44px` 按钮），凡包含 `Stack`、`Transform` 或动效壳层必须显式设置 `clipBehavior: Clip.none`，禁止因默认 `Clip.hardEdge` 切平按压放大后的圆弧或阴影。
- **交由系统处理自适应、按压与无障碍：** 滚动内容经过玻璃下方时的明暗自适应、按压高光与弹性形变、以及系统「降低透明度」「增强对比度」「减弱动态效果」均由 UIKit / SwiftUI 原生接管。禁止在原生玻璃视图外再叠 Flutter 模糊、外阴影、缩放或额外按压蒙层。
- **SF Symbols 光学对齐：** 原生玻璃按钮使用同义 SF Symbols（`UIImage.SymbolConfiguration`），与相邻文字保持视觉重量平衡；非 iOS 26 降级路径使用同语义 `LucideIcons` + `AppIcon` 光学尺寸对齐。
- **覆盖即退让：** 抽屉、全屏页面或遮挡型弹层覆盖时，及时收起或隐藏底层原生玻璃浮层，防止穿透、残影或手势争抢。

## 表单、反馈与文案格式

- **表单校验：** 默认字段必填，仅对可选字段标「可选」。提交时校验，错误就地替换帮助文字并在用户修改后及时清除。表单级或网络失败用 `AppAlert`，短暂结果用 `SnackBar`。
- **底部操作区：** 整页/整面板编辑提交时，单一主提交按钮置底或置于明确提交区；双操作时取消在左、主操作在右，保持 `44` 高实底主按钮与描边/文字次按钮的区分。
- **SnackBar：** 文案简明（优先单行、最多两行），触发新提示前先清理旧队列（`clearSnackBars()`）防止积压；不承载授权、危险确认或必须阅读的长说明。
- **文案与数值：** 按钮优先「具体动词 + 对象」（如「保存性格」「删除会话」）；空值用语义文案（「未配置」「暂无」）；超长模型 ID、标题、路径明确最大行数并保证可在详情或选择器中查看完整值。

## 组件唯一入口（禁止双轨共存）

| 场景 | 唯一共享入口 | 禁止再使用 |
| --- | --- | --- |
| 图标 | `AppIcon` + `LucideIcons` / `AppChatIcon` | 裸 `Icons.*`、`CupertinoIcons.*` 混排 |
| 设置行 / 开关行 | `AppSettingsRow` / `AppSettingsRow.toggle` | 历史 `SettingsRow`、原生 `ListTile` |
| 分组容器 | `AppSectionGroup` + `AppSurface` | 历史 `SettingsSummaryGroup`、`SettingsGroupSection` |
| 目录条目 | `AppItem` | 原生 `ListTile` |
| 徽标与紧凑标签 | `AppBadge` | 历史 `SettingsValueBadge`、`ChoiceChip`/`FilterChip` |
| 单选切换 / 标签页 | `AppChoiceGroup` | 历史 `SettingsSegmentedControl` |
| 确认弹窗 | `ConfirmDialog` | 手写危险确认 `AlertDialog` |
| 底部面板 | `showAppBottomSheet` | 直接调用 `showModalBottomSheet` |
| 锚定短菜单 | `AppMenuButton` / `showAppMenu` | `PopupMenuButton`、`showMenu` |
| 页面骨架 | `AppPageScaffold` | 普通业务页手写原生 `AppBar` |
| iOS 26+ 原生玻璃控件 | `AppNativeGlassButton`（或经 `AppFloatingGlassScope` + `AppToolbarButton` / `AppSheetCloseButton` 自动升级） | 业务页/组件直接手写 `UiKitView` 承载玻璃按钮 |

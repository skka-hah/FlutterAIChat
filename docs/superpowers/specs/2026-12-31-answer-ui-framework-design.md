# 可拆卸原生 Answer UI 框架设计规范

## 1. 目标与非目标

### 目标

构建一套高表现力、流式渐进、原生渲染、架构可整体拆卸的 **Answer UI 框架**（仓内独立包 `packages/answer_ui/`），直接替代现有的 `inline_components`，系统性解决当前回答呈现与 ChatGPT Intelligent UI 的 5 个体感差距：

1. **流式等待断层**：从“JSON 围栏完全闭合后整块弹出 + Markdown 退化为整篇重解析”，升级为“逐行流式渐进渲染 + 稳定块挂载 + 交互状态保活”。
2. **默认视觉单薄**：以成熟设计系统为依据，补齐图文卡片、横向画廊、多方案对比、可排序数据表、可勾选清单、折叠详情、测验翻卡与增强图表等高频组件。
3. **图文割裂**：通过受控媒体端口打通本轮工具已校验的 `photoId` / `artifactId`，支持真正的图文混排卡片与画廊。
4. **表达僵硬与易报废**：采用低 token、容错的流式声明式语言与节点级温和降级，并提供“语义组件 + 受控原语”双轨能力，兼顾开箱即美与自由组合灵活度。
5. **交互缺少闭环与密度控制**：支持本地响应式状态与安全公式计算，提供显式“填入草稿 / 复制结果”回流，并在聊天偏好中提供“自动图文 / 简洁纯文”呈现密度开关。

### 非目标

- **不引入端侧任意 JS 虚拟机或任意 CSS**：模型不得执行任意脚本、加载未校验外部网络图片、或绕过主题输出任意低对比度配色。
- **不替代重度自由创作能力**：空间结构图、几何/物理仿真与自由矢量画布仍由 `create_visualization` 负责；独立可长期使用的工具仍由 `create_application` 负责。
- **不保留旧 `inline_components` 双轨兼容**：应用尚未正式上线，无历史协议包袱；新框架接入后直接下线旧 `inline_components`。

---

## 2. 成熟方案参考与设计依据

每一层设计均对应经过验证的成熟参考，避免凭空臆测：

| 架构层次 | 参考标杆 | 吸收的核心机制 | 取舍与本地化原因 |
| --- | --- | --- | --- |
| **生成语言** | **OpenUI Lang 1.1/1.2**（Thesys） | 行式赋值（`id = Expr`）、`root` 入口、前向引用、`$state` 本地状态、三元条件、`@Each` 迭代、行级错误隔离。 | 相比嵌套 JSON 显著降低 token 与括号转义错误；是否混合可选命名参数由阶段 1 真实多模型实验裁决。 |
| **状态与解耦** | **Google A2UI v1.0**（`a2ui_core`） | Surface 生命周期与 DataModel 状态容器解耦；Catalog Schema 作为单一事实源。 | `a2ui_flutter` v1.0 要求 Flutter 3.47+（高于当前 `.fvmrc` 锁定的 `3.35.7`），且 JSONL 偏重表单向导；吸收其分层架构，纯 Dart 自研适配 Flutter 3.35.7。 |
| **双轨表达与保活** | **OpenAI Intelligent UI** | 高级语义组件 + 低级原语（`Box`/`Text`）双轨；流式 Reconciler 保活用户交互状态；`Visual answers` 呈现密度控制。 | 我们面向多模型客户端（无 GPT-6 专属后训练），用更低心智负担的声明式语法 + 客户端容错拉平跨模型稳定度。 |
| **视觉与交互基准** | **shadcn/ui** + **Claude** + **Apple HIG** | 暖纸面克制层级、字阶与留白优先、无套娃卡片和厚描边、44×44 触区、即时按压反馈、直接操控与减动兼容。 | 严格对齐仓库 [界面与交互规范](../../../.agents/skills/flutter-ui-design/SKILL.md) 与主题系统。 |

---

## 3. 物理隔离与整体可拆卸架构

### 3.1 独立包边界（`packages/answer_ui/`）

框架作为仓内独立 Flutter package 放在 `packages/answer_ui/`，主应用通过 `pubspec.yaml` path 依赖接入：

- **强制零反向依赖**：`packages/answer_ui` 不得导入 `package:ai_chat/...`，不依赖 `flutter_riverpod`、`sqflite`、`webview_flutter` 或任何业务模型；只依赖 `flutter` SDK 与极少基础 Dart 工具（如 `markdown`）。
- **独立抽离可行性**：未来若抽成独立开源/内源 UI 框架，只需将 `packages/answer_ui/` 目录迁出即可，内置一套基于 shadcn 风格的默认 `AnswerUiTheme`，脱离宿主即可独立编译、单测和运行组件画廊。
- **主应用可整体替换**：宿主只面向 `AnswerUiEngine` 抽象契约编程。未来更换引擎或并行做 A/B 对照，只需替换依赖注入中的引擎实现，不改动 `TurnHarness`、`ChatTimelineProjectionService` 或消息存储。

### 3.2 宿主与引擎的 6 个窄端口（Host Contract）

```text
FlutterAIChat 宿主（薄适配层：lib/services/answer_ui/ + lib/widgets/answer_ui/）
  ├── PromptPort          ：读取 locale 与呈现密度偏好，获取系统提示词片段
  ├── FencePort           ：提供 Markdown 顶层围栏语法识别（默认 ```ui）
  ├── SessionRenderPort   ：按稳定块身份承载流式/完成态渲染与状态保活
  ├── MediaPort           ：仅按本轮已校验的 photoId / artifactId 解析受控媒体与内嵌图解
  ├── ActionPort          ：处理显式用户动作（复制结果、写入输入框草稿、查看原图、打开受控链接；禁止隐式发消息）
  └── TextProjectionPort  ：将组件块投影为可读纯文本（供全文复制、摘录、朗读、分支引用使用）
```

主应用接入收敛在极薄的宿主适配层，替换现有 7 处 `inline_components` 耦合点，并彻底移除：
- `lib/models/inline_components/`
- `lib/models/chat/answer_component_syntax.dart`
- `lib/services/prompt/inline_component_prompt.dart`
- `lib/widgets/inline_components/`

### 3.3 包内 5 层目录结构

```text
packages/answer_ui/
├── pubspec.yaml
├── lib/
│   ├── answer_ui.dart                 # 唯一对外导出入口（Engine 契约 + 默认实现）
│   ├── src/
│   │   ├── contract/                  # AnswerUiEngine 及 6 个 Host Port 抽象定义
│   │   ├── language/                  # L1：词法、流式行式解析器、AST、前向引用解析、行级恢复
│   │   ├── runtime/                   # L2：AnswerUiSession、$state 响应式容器、安全纯函数与 @Each 求值
│   │   ├── registry/                  # L3：ComponentSpec 单一事实源（Schema、校验、自动提示词生成、纯文本投影）
│   │   ├── theme/                     # L4：AnswerUiTheme 语义 Token（默认 shadcn 风格 + 宿主桥接适配器）
│   │   └── widgets/                   # L5：原生 Flutter 渲染器（primitives/、semantic/、charts/、controls/）
├── example/                           # 独立组件画廊（Visual Showcase：双主题、320px 窄屏、大字号、减动对照）
└── test/                              # 词法/流式解析、表达式求值、状态保活、组件黄金/交互测试
```

---

## 4. 生成语言与流式保活运行时

### 4.1 声明式行式语言（参考 OpenUI Lang）

在 Markdown 正文中以顶层 ` ```ui ` 围栏穿插（单篇回答允许多个独立 `ui` 块，块间状态隔离）：

```text
$days = 5
$people = 2
root = Stack([summary, options, budget])
summary = Callout("核心建议", "预算 3000 元内优先控制住宿与交通占比。", tone: "tip")
options = Carousel([c1, c2])
c1 = MediaCard("松林 23L", photo: "p1", subtitle: "360g · 轻量日行", badge: "最轻", specs: [["容量", "23L"], ["重量", "360g"]])
c2 = MediaCard("云谷 18L", photo: "p2", subtitle: "295g · 通勤便携", specs: [["容量", "18L"], ["重量", "295g"]])
budget = Card("预算分摊试算", [
  Slider($days, "天数", min: 1, max: 14, step: 1, unit: "天"),
  Slider($people, "人数", min: 1, max: 8, step: 1, unit: "人"),
  Metric("人均日预算", round(3000 / ($days * $people)), unit: "元/天")
])
```

#### 核心语言特性

- **行式声明 + 前向引用**：每行一条 `name = Expr` 或 `$state = Literal` 赋值；`root` 为入口，允许引用后续行才定义的符号，天然适配“先出结构骨架、逐行填充卡片内容”的流式输出。
- **局部响应式状态（`$var`）**：控件绑定 `$var` 实现双向更新，只触发依赖该变量的局部子树重建，零 LLM 往返。
- **安全纯函数与表达式白名单**：
  - 运算符：`+ - * / % == != < <= > >= && || !`、三元 `cond ? a : b`、字符串拼接。
  - 内置纯函数：`round`、`floor`、`ceil`、`abs`、`min`、`max`、`pow`、`clamp`、`sum`、`avg`、`count`、`len`、`fixed`、`percent`。
  - 集合迭代：`@Each(items, "item", TemplateExpr)`，仅在有界列表长度内同步展开，杜绝死循环。
  - 内置显式动作：`@Set($var, expr)`、`@Toggle($var)`、`@Copy(expr)`、`@Draft(text)`（仅写入宿主输入框草稿，绝不自动发送）。
- **硬性安全与资源上限**：单块字节上限（32 KB）、最大节点数（120）、最大嵌套深度（10）、单次表达式求值步数上限、禁止任意属性反射与网络请求。

#### 阶段 1 语法参数风格实验结论（已实测裁决）

已在 `openai`（`gpt-6-luna`）与 `deepseek`（`deepseek-flash`）上对 10 道自然中文题（8 道富交互题 + 2 道纯文字反例）完成 40 次真实请求 A/B 对照（工具入口 `packages/answer_ui/tool/ab_benchmark.dart`）：

| 模型 | 风格 | 正例触发 | 反例克制 | 零语法错 | 零运行时告警 | 交互公式可用 | 平均 UI 字符 | 平均耗时 |
| --- | --- | --- | --- | --- | --- | --- | --- | --- |
| `openai` (`gpt-6-luna`) | `positional` | 8/8 | 2/2 | 8/8 | 8/8 | 3/3 | 653 | 6.06 s |
| `openai` (`gpt-6-luna`) | `mixedNamed` | 8/8 | 2/2 | 8/8 | 8/8 | 3/3 | 671 | 6.14 s |
| `deepseek` (`deepseek-flash`) | `positional` | 8/8 | 2/2 | 8/8 | 8/8 | 3/3 | 1603 | 11.32 s |
| `deepseek` (`deepseek-flash`) | `mixedNamed` | 8/8 | 2/2 | 8/8 | 7/8 | 3/3 | 1848 | 17.42 s |

**裁决**：提示词默认主推 **方案 A（`positional`，对齐 OpenUI Lang 原版）**——双模型均达到 **16/16 零解析错、16/16 零运行时告警、4/4 反例克制、6/6 交互公式完整可用**，且字符数更短、DeepSeek 耗时快约 35%。同时解析器与求值器**保留对命名参数（`k: v` / `k=v`）、无引号语义枚举和 `nil`/`None` 的宽容解析**，兼得极速与跨模型鲁棒性。

### 4.2 流式渐进解析、容错与状态保活

1. **增量行编译**：每次流式 delta 到达时，完整已换行语句立即解析入表；尚未收到换行符的最后一行若完整则预览、若残缺则静默等待下一片增量，不闪烁、不报错。
2. **前向引用占位**：若 `root` 已引用尚未到达的 `c2`，渲染器对已就绪的 `summary`、`c1` 立即呈现，未到达槽位仅在流式期间以轻量克制的骨架/占位提示；流式结束后仍未定义的符号静默忽略。
3. **节点级温和降级**：单行语法非法、未知组件名、或某字段越界时，仅降级该节点（提取可读文案或省略无效可选属性），严禁因单个属性瑕疵导致整块卡片报废。
4. **交互状态保活（Identity-Preserving Session）**：
   - `AnswerUiSession` 按稳定块标识（消息级 key + 块序号）持有 `$state`、Tab 索引、折叠开合、表格排序列与勾选记录；不以 `source` 全文作为 Widget Key。
   - 流式输出进行中，用户已拖动滑块、切换 Tab 或勾选清单后，后续 token 追加以及“流式预览 → 正式消息接管”均**完整保留用户交互状态**。
5. **修复流式 Markdown 退化**：升级 [FlutterMarkdownImpl](../../../lib/widgets/markdown/flutter_markdown_impl.dart) 的 `_AnswerMarkdown` 切片策略，使已闭合的前置段落与已闭合的 `ui` 块稳定缓存挂载，仅对末尾活跃区间重解析。

---

## 5. UI 表现力与灵活度的权衡：三层组件体系

### 5.1 设计系统底线（有依据、可量化）

所有内置组件必须同时满足以下参考基准，而非自由发挥：
- **表面与层级（Claude + shadcn/ui）**：沿用宿主 `AppThemeSpec` 的暖中性纸面与语义色；用信息取舍、字阶、对齐与留白建立阅读顺序，禁止逐项铺色、多层套娃卡片、厚描边或重阴影。
- **排版与数字**：标题/UI 标签用 `uiStyle`，长段说明用 `documentStyle`，数值指标与表格数值启用等宽数字（tabular figures）避免拖动跳动。
- **移动端交互与触区（Apple HIG + 项目规范）**：所有可点击控件最小 44×44 逻辑像素；所有可点元素接入统一即时按压反馈；横向滑动（`Carousel`、`DataTable`）与图表手势明确区分主轴，绝不抢夺或卡死聊天列表纵向滚动。
- **动效与无障碍**：遵循 `AppMotion` 时长曲线，新增节点温和进场，相同状态重建不重播动效；系统减动时保留清晰静态反馈；所有文本对比度 ≥ 4.5:1；读屏语义完整；320px 窄屏与系统大字号下无溢出、不把操作控件推走。

### 5.2 三层表现力梯度

#### Layer A：高表现力语义组件（覆盖 ~75% 场景，开箱即美）

| 类别 | 组件 | 关键能力与视觉依据 |
| --- | --- | --- |
| **图文展示** | `MediaCard`、`Carousel`、`PhotoGallery`、`Callout`、`KeyValue`、`Metric`、`Progress` | `MediaCard` 支持受控 `photoId` 配图（16:9 / 4:3 / 1:1 自适应比例、失败温和降级）、徽章、副标题、规格行与来源注记；`Carousel` 支持横滑对齐与指示。 |
| **对比决策** | `CompareView`、`DataTable` | `CompareView` 针对手机窄屏优化（横向卡片或指标行对照，支持差异/最优项高亮）；`DataTable` 支持点表头升降序、标签筛选、首列锚定或边缘渐隐横滑。 |
| **行动学习** | `Checklist`、`Accordion`、`Tabs`、`Quiz`、`Flashcard` | `Checklist` 自带完成进度并与 `$state` 联动小计；`Quiz` 支持单选作答与即时解析；`Flashcard` 支持轻触翻转查看背面要点。 |
| **图表关系** | `BarChart`、`LineChart`、`DonutChart`、`Timeline`、`Flowchart` | 在现有原生绘制基础上增强多系列对比、参考基准线、触控拖动实时读数与稳定预留高度，无 WebView 开销。 |
| **微工具闭环** | `Slider`、`Segmented`、`Toggle`、`NumberInput`、`Select`、`ActionButton` | 双向绑定 `$state`；数值变动即时驱动 `Metric`/`Progress`/条件文案；`ActionButton` 支持显式“填入输入框继续聊”或“复制当前结果”。 |

#### Layer B：受控可组合原语 + 语义 Token（覆盖 ~20% 场景，保留布局灵活度）

当默认语义组件不足以表达更丰富的信息层级时，模型可组合以下原子原语搭建自定义现代版面：
- **布局原语**：`Box`、`Stack`、`Row`、`Grid`、`Divider`、`Spacer`
- **原子内容**：`Title`、`Text`、`Caption`、`Badge`、`Icon`（离线 Lucide 图标子集）、`Photo`（受控 `photoId` + 比例与裁切）、`Sparkline`、`Markdown`
- **受控样式 Token**（仅允许以下语义枚举，禁止任意色值/字号/绝对定位）：
  - `surface`: `plain | subtle | tinted | outlined`
  - `tone`: `default | muted | accent | positive | warning | danger`
  - `padding` / `gap`: `none | xs | sm | md | lg`
  - `radius`: `none | sm | md | lg`
  - `align`: `start | center | end | stretch`
  - `flex` / `span`: 网格与行内比例权重

通过“原语可自由组合 + 样式锁在主题语义 Token”，既允许模型搭出超越固定模板的丰富版面（例如左图右指标、分段总结卡、可筛选方案墙），又由代码层面保证配色、对比度、双主题与响应式换行绝不失控。

#### Layer C：自由创作逃生舱（覆盖 ~5% 极限场景）

- `EmbedVisualization(artifactId, caption?)`：在原生版面中引用本轮 `create_visualization` 生成的交互图解，使自由 SVG/Canvas/动画与原生排版统一呈现。
- 独立可长期运行的完整小应用继续由 `create_application` 交付。

---

## 6. 提示词治理、用户偏好与评测闭环

1. **Registry 自动派生提示词**：组件签名与精炼用法由 `ComponentRegistry` 自动组装为中英文对齐的系统提示词片段，只在提示词中给出高信噪比的语法规则、场景选择指南与 2–3 个代表性范例，避免把冗长边界校验塞进提示词增加模型认知负荷。
2. **呈现密度偏好（Visual Answers）**：在聊天偏好设置中新增单行设置项「回答呈现风格」，按 [界面规范](../../../.agents/skills/flutter-ui-design/SKILL.md) 点行就地展开二选一：
   - **自动图文（默认）**：对比、推荐、行程、步骤清单、数据趋势、参数试算与学习讲解主动采用合适原生组件；简单事实与纯文本问答直接文字作答。
   - **简洁纯文**：关闭主动富组件建议，仅在用户明确要求图表或交互时使用。
3. **跨模型客观评测集**：扩充 `assets/debug/test_cases.json` 与自动化 headless 评测套件，覆盖 6 类自然提问 + 反例：
   - 多对象图文比选（酒店/装备/目的地，联动 `image_search` → `MediaCard`/`Carousel`）
   - 多维数据对比与趋势（`DataTable` 排序 / `BarChart` / `LineChart`）
   - 可执行清单与行程规划（`Checklist` + `Timeline` + `Accordion`）
   - 参数试算微工具（房贷/预算/换算，`Slider` + `Segmented` + `$state` 公式）
   - 互动学习（`Quiz` / `Flashcard` + 原语自定义要点卡）
   - **反例集**（简单常识问答、纯代码排查、用户明确要求纯文本）：验证不会误触发花哨卡片，且不增加多余工具轮次。

---

## 7. 分阶段实施路线与验收门禁

每一阶段独立验收并形成可评审的局部提交，上一阶段通过门禁再进入下一阶段：

### 阶段 1：独立包骨架 + 解析器原型 + 真实多模型语法实验（POC）
- 建立 `packages/answer_ui/` 最小可运行包（`contract/` + `language/` + `runtime/` 基础实现与单测）。
- 运行真实多模型对照实验（方案 A 纯位置参数 vs 方案 B 主参位置+可选参命名），实测 20+ 自然题集的一次合法率、触发率、Token 耗时与视觉结构合理度，**以实验数据锁定最终 DSL 语法**。

### 阶段 2：流式保活引擎 + 宿主 6 端口对接 + 下线旧 `inline_components`
- 完成完整流式增量解析、节点级温和降级、安全表达式求值、`@Each`、`AnswerUiSession` 状态保活与纯文本投影。
- 升级 [FlutterMarkdownImpl](../../../lib/widgets/markdown/flutter_markdown_impl.dart) 消除含组件回答的整篇重解析抖动。
- 在宿主建立 `lib/services/answer_ui/` 与 `lib/widgets/answer_ui/` 适配层，打通 6 个 Host Port（含 `photoId` / `artifactId`、草稿回流、复制/朗读），下线旧 `inline_components` 并更新相关测试与文档。

### 阶段 3：现代原生组件库 + 独立 Showcase 视觉评审
- 按成熟参考标准分批实现 Layer B 原语与 Layer A 全套核心语义组件，并提供包内 `example/` 独立组件画廊。
- 在真机/模拟器逐项核对 320px 窄屏、大字号、Claude / Olive Paper 双主题、4.5:1 对比度、减动、按压反馈、横滑与聊天列表纵滑手势冲突。
- 接入聊天偏好中的「回答呈现风格」单行设置。

### 阶段 4：多模型端到端验收与体验精调
- 使用真实模型跑通全部自然题与反例集，在 Android / iOS 真机核对流式首帧、边流式边交互不重置、完成接管、历史重开、复制与朗读效果。
- 根据实测日志与录屏精调提示词与组件细节，沉淀最终架构文档至 `docs/architecture/` 并挂接总览索引。

---

## 8. 实施结论与图文融合演进记录

四个阶段的核心实现与 Android 模拟器实机验收已完成，关键落地结论如下：

1. **独立可拆卸架构落地**：独立 Flutter 包 [packages/answer_ui](../../../packages/answer_ui/pubspec.yaml) 保持零 `ai_chat` 反向依赖，并拆分为纯 Dart 核心入口（`answer_ui_core.dart`）与 Flutter 渲染入口（`answer_ui.dart`），通过 6 个 Host Port 与宿主 [host_answer_ui_engine.dart](../../../lib/services/answer_ui/host_answer_ui_engine.dart) / [answer_ui_markdown_bridge.dart](../../../lib/widgets/answer_ui/answer_ui_markdown_bridge.dart) 对接；旧版 `inline_components` 已彻底下线。
2. **穿插式图文融合（Interleaved Editorial）**：基于 `gpt-6-luna` 与 `deepseek-flash` 真实未改输出的实测反馈，将提示词升级为“Markdown 负责章节标题、结论与过渡正文，在对应位置穿插多个小而聚焦的 `ui` 块”，并明确禁止把正文结论重复写进 `Callout` 或给时间线/清单/流程图/图表外再套 `Card`。
3. **去盒化原生阅读排版**：
   - `Timeline`、`Flowchart`、`Checklist`、`Accordion` 取消外层圆角卡片边框，直接落在阅读纸面上，与上下文 Markdown 左齐平并仅以细发丝线分隔；
   - `BarChart`、`LineChart`、`DonutChart` 使用无描边柔底画布（`surface: 'subtle'`），在 `Card` 内自动退去外边距与底色；
   - `UiSurfaceBox` 在 `UiSurfaceScope` 内自动消除双层卡片描边，`Callout` 仅保留左侧强调条与轻底色。
4. **真实多模型解析与运行容错**：根据真实模型自然输出补齐三类零侵入容错——控件绑定未声明 `$state` 时自动推断初值、`Flowchart` 兼容 `[阶段标题, [分支...]]` 嵌套元组、词法阶段容错数字后偶发尾引号（如 `40.3"]`）。
5. **实机验收固化**：[answer_ui_android_test.dart](../../../integration_test/answer_ui_android_test.dart) 已纳入 `scripts/android_targets.json`，覆盖组件交互、双主题、设置切换以及 `gpt-6-luna` / `deepseek-flash` 真实未改输出的端到端渲染与交互断言。

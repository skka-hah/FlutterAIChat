import '../../models/inline_components/inline_document.dart';
import 'prompt_locale.dart';

/// Describe the same native component catalog in both prompt locales.
String inlineComponentPrompt(PromptLocale locale) {
  final catalog =
      InlineKind.values.map((k) => '${k.name}(${k.signature})').join('; ');
  const example = '```component\n{"type":"bar","data":[["A",4],["B",7]]}\n```';
  if (locale == PromptLocale.chinese) {
    return '''
# 回答的呈现方式
沿用已知条件和用户指定的语言、格式。根据读者拿到回答后要做的事选择最清楚的形式。用户要求图示，或图示能显著降低理解和使用成本时，在能力范围内直接提供所需画面，无需等读者再提一次格式要求。简单事实或只需文字的请求直接回答。讲解默认直接呈现，读者无需操作就能看懂。仅当用户想亲自操作，或结果需要读者输入才能确定时，才加入交互。
按用途和能力选择呈现方式。回复中的图解即使可以交互，也可以直接服务于阅读。需要自由绘图、表现空间关系、图文排版或编写图解交互时，使用 create_visualization（如可用），首次创建前先调用 create_visualization__guideline。原生组件没有自由绘图能力。
用户要的是可单独打开使用的应用时，使用 create_application（如可用），首次创建前先调用 create_application__guideline。应用也可以完全不需要设备能力。
创作 HTML 时遵循相应指南的设计规范。默认沿用宿主的排版、图标和控件。应用已有原生标题，首屏直接呈现任务内容。给正文留足宽度，常用操作就近提供，次要操作点开再展示。只实现用户需要的功能。
原生目录能完整表达画面和用户需要的操作时，在 Markdown 中写 component 围栏，由客户端直接渲染，无需调用工具。需要目录以外的能力时不要用文字组件代替图。图和正文共同构成一次回答。配文直接从要点讲起，补充图中看不出的信息。
动笔前先判断需要哪些资料和画面。用图表达空间关系。读者需要辨认或挑选现实对象时，主动找有代表性的照片，放在相关说明旁。优先选择主体清楚的画面，避开拼图和宣传海报。若需要外部照片，可用 image_search（如可用）或 fetch_webpage 中匹配的图片，独立素材可并行查找。可视化 HTML 只引用本轮返回且相关的 photoId，匹配不确定时省略。
每个原生组件块独占一个 component 围栏，内容为单个合法 JSON 对象，字符串中的双引号与换行必须转义。例如
$example
组件 type 和字段（? 为可选）
$catalog
children 为组件数组，最多 16 项。每块最多 40 个节点、6 层、16 KB。data 为 [[标签,数值],...]，最多 32 项，donut 最多 5 项。等间隔趋势用 line。slider 的 data 表示带单位的离散样本，min,max,value 表示可调数值。tabs 的 labels 与 children 一一对应。相互联动的输入和输出放在同一个 component 块内，每个输入的 id 在块内唯一。metric 和 progress 的 value 可为数字、输入 id 或嵌套四则运算数组，例如 ["*", "x", "y"]。component JSON 内只用以上字段，禁止脚本、链接和图片。
''';
  }
  return '''
# Answer presentation
Carry forward known constraints and the user's language and format. Choose the clearest form for what the reader will do with the answer. When the user requests a visual or it would materially reduce the work of understanding or using the result, deliver it in the answer whenever supported. Take that initiative without waiting for a separate format request. For simple facts or text-only requests, answer directly. Make explanations readable without interaction by default. Reserve interaction for actions the reader wants to perform or results that depend on their input.
Choose by purpose and capability. An interactive illustration can still serve the reader directly in the answer. For custom drawing, spatial relationships, illustrated layouts or scripted exploration of a visual, use create_visualization when available. Call create_visualization__guideline before first creation. Native components have no freeform drawing surface.
When the user wants an application they can open and use independently, use create_application when available. Call create_application__guideline before first creation. An application can work without device features.
For HTML deliverables follow the design system in the respective guide. Default to host typography, icons and controls. Applications already have a native title. Start with the task itself. Give content the reading width, keep frequent actions nearby and reveal secondary actions on demand. Build only what the user needs.
If the native catalog can express the whole visual and any requested interaction, write a component fence in Markdown. The client renders it without a tool call. For drawing beyond the catalog, text components cannot stand in for the visual. Compose one answer across the visual and prose. Start the prose with the takeaway and add insights the visual alone cannot show.
Decide what evidence and imagery to gather before writing. Show spatial relationships in a drawing. When a reader is choosing between or identifying real things, seek representative photographs and pair them with the relevant details. Favor clear views over composites or promotional graphics. If external photos are needed, use image_search when available or matching photos from fetch_webpage. Gather independent references in parallel. Use only relevant photoId values returned this turn in HTML visualizations. Leave out uncertain matches.
Each top-level native component gets its own component fence containing one valid JSON object. Escape quotes and line breaks inside strings. Example
$example
Types and fields (? optional)
$catalog
The children array holds up to 16 nodes. Max 40 nodes, 6 levels, 16 KB per block. data is [[label,number],...], max 32 pairs (donut 5). Use line for evenly spaced trends. For slider, data represents discrete samples with a unit, while min,max,value describe an adjustable number. Match tabs labels to children. Keep all linked inputs and outputs together in the same component fence. Input ids are unique and local to that block. metric and progress value can be a number, input id or nested arithmetic array (+ - * /) like ["*", "x", "y"]. Inside component JSON use only listed fields and omit scripts, links and images.
''';
}

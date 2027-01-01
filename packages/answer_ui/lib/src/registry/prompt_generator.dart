import '../contract/answer_ui_core_types.dart';
import 'component_spec.dart';

/// Generates bilingual system prompt fragments directly from a [UiComponentCatalog]
/// so prompt guidance never drifts from runtime validation.
class UiPromptGenerator {
  const UiPromptGenerator({
    required this.catalog,
    this.fenceTag = 'ui',
    this.syntaxStyle = UiSyntaxStyle.positional,
  });

  final UiComponentCatalog catalog;
  final String fenceTag;
  final UiSyntaxStyle syntaxStyle;

  String generate({
    required AnswerUiLocale locale,
    required AnswerUiDensity density,
  }) {
    final signatures = _buildCatalogBlock(locale);
    final example = _buildExample(locale);
    if (locale == AnswerUiLocale.chinese) {
      return _chinesePrompt(
        density: density,
        signatures: signatures,
        example: example,
      );
    }
    return _englishPrompt(
      density: density,
      signatures: signatures,
      example: example,
    );
  }

  String _buildCatalogBlock(AnswerUiLocale locale) {
    final byCategory = <String, List<UiComponentSpec>>{};
    for (final spec in catalog.specs) {
      byCategory.putIfAbsent(spec.category, () => []).add(spec);
    }
    final labels = locale == AnswerUiLocale.chinese
        ? const {
            'display': '图文与展示',
            'comparison': '对比与表格',
            'action': '行动与学习',
            'charts': '图表与关系',
            'geo': '地图与地点',
            'controls': '交互控件',
            'layout': '可组合原语（布局）',
            'content': '可组合原语（内容）',
            'escape': '内嵌可视化',
          }
        : const {
            'display': 'Display & Media',
            'comparison': 'Comparison & Tables',
            'action': 'Action & Learning',
            'charts': 'Charts & Diagrams',
            'geo': 'Maps & Places',
            'controls': 'Interactive Controls',
            'layout': 'Composable Primitives (Layout)',
            'content': 'Composable Primitives (Content)',
            'escape': 'Embedded Visuals',
          };

    final order = [
      'display',
      'comparison',
      'action',
      'charts',
      'geo',
      'controls',
      'layout',
      'content',
      'escape',
    ];
    final buf = StringBuffer();
    for (final cat in order) {
      final list = byCategory[cat];
      if (list == null || list.isEmpty) continue;
      final heading = labels[cat] ?? cat;
      final sigs = list
          .map((s) => syntaxStyle == UiSyntaxStyle.positional
              ? s.positionalSignature()
              : s.mixedNamedSignature())
          .join('; ');
      buf.writeln('- $heading: $sigs');
    }
    return buf.toString().trimRight();
  }

  String _buildExample(AnswerUiLocale locale) {
    if (syntaxStyle == UiSyntaxStyle.positional) {
      if (locale == AnswerUiLocale.chinese) {
        return '''
正文与组件自然穿插示例（勿把整篇回答塞进单个大卡片）：

优先选 **方案 A**：5 天节奏最均衡，交通和住宿成本也最容易控在预算内。

```$fenceTag
root = CompareView([{title:"方案 A",badge:"推荐",specs:[["天数","5天"],["预估","2800元"]],pros:["节奏轻松"],cons:["小众点较少"]},{title:"方案 B",specs:[["天数","5天"],["预估","3400元"]],pros:["深度体验"],cons:["路程略赶"]}], "方案 A")
```

### 按人数试算人均花销

```$fenceTag
\$days = 5
\$people = 2
root = Card("预算分摊", [s1, s2, m1])
s1 = Slider(\$days, "天数", 1, 14, 1, "天")
s2 = Slider(\$people, "人数", 1, 8, 1, "人")
m1 = Metric("人均日预算", round(3000 / (\$days * \$people)), "元/天")
```''';
      }
      return '''
Interleaved prose + focused UI example (weave small blocks into Markdown instead of one giant card):

**Option A** is the cleanest fit for a first trip: balanced daily pace and easier lodging budget.

```$fenceTag
root = CompareView([{title:"Option A",badge:"Top pick",specs:[["Days","5d"],["Est.","\$900"]],pros:["Relaxed pace"],cons:["Fewer side stops"]},{title:"Option B",specs:[["Days","5d"],["Est.","\$1150"]],pros:["Deeper coverage"],cons:["Longer transit"]}], "Option A")
```

### Split the budget by group size

```$fenceTag
\$days = 5
\$people = 2
root = Card("Budget split", [s1, s2, m1])
s1 = Slider(\$days, "Days", 1, 14, 1, "d")
s2 = Slider(\$people, "People", 1, 8, 1, "")
m1 = Metric("Per person/day", round(1000 / (\$days * \$people)), "USD")
```''';
    }

    // Scheme B: mixedNamed
    if (locale == AnswerUiLocale.chinese) {
      return '''
优先选 **方案 A**：5 天节奏最均衡。

```$fenceTag
root = CompareView([{title:"方案 A",badge:"推荐",specs:[["天数","5天"],["预估","2800元"]]},{title:"方案 B",specs:[["天数","5天"],["预估","3400元"]]}], highlight: "方案 A")
```

### 按人数试算人均花销

```$fenceTag
\$days = 5
\$people = 2
root = Card("预算分摊", [s1, s2, m1])
s1 = Slider(\$days, "天数", min: 1, max: 14, step: 1, unit: "天")
s2 = Slider(\$people, "人数", min: 1, max: 8, step: 1, unit: "人")
m1 = Metric("人均日预算", round(3000 / (\$days * \$people)), unit: "元/天")
```''';
    }
    return '''
**Option A** is the cleanest fit for a first trip.

```$fenceTag
root = CompareView([{title:"Option A",badge:"Top pick",specs:[["Days","5d"],["Est.","\$900"]]},{title:"Option B",specs:[["Days","5d"],["Est.","\$1150"]]}], highlight: "Option A")
```

### Split the budget by group size

```$fenceTag
\$days = 5
\$people = 2
root = Card("Budget split", [s1, s2, m1])
s1 = Slider(\$days, "Days", min: 1, max: 14, step: 1, unit: "d")
s2 = Slider(\$people, "People", min: 1, max: 8, step: 1)
m1 = Metric("Per person/day", round(1000 / (\$days * \$people)), unit: "USD")
```''';
  }

  String _chinesePrompt({
    required AnswerUiDensity density,
    required String signatures,
    required String example,
  }) {
    final policy = density == AnswerUiDensity.autoRich
        ? '把 Markdown 正文与原生 `$fenceTag` 块融合成一篇连贯阅读的文章：用普通 Markdown 写标题（`##`/`###`）、结论和过渡解释，在讲到对比、时间线、清单、图表、测验或交互试算的位置就地穿插轻量 `$fenceTag` 块（一篇回答可自然穿插多个小块，不要把整篇回答塞进一个大 `Stack` 或大 `Card`，也不要用 `Callout` 重复正文刚说过的结论）。简单事实、闲聊、纯代码排查或用户明确要求纯文字时，直接用简洁 Markdown 回答。'
        : '默认以简洁 Markdown 文字直接回答。仅当用户明确要求图表、交互计算、清单、测验或可视化卡片时，再在正文对应位置穿插 `$fenceTag` 原生组件块。';
    final argRule = syntaxStyle == UiSyntaxStyle.positional
        ? '按组件签名顺序传入位置参数；跳过的中间可选参数写 `null`，末尾可选参数可省略。'
        : '必填主参数按位置传入，可选参数用 `name: value` 命名传入（无需写 `null` 占位）。';
    return '''
# 原生交互 UI（`$fenceTag` 围栏）
$policy
如需超出原生组件目录的自定义矢量绘图、物理/几何仿真或自由画布，再使用 `create_visualization`；独立可长期使用的完整工具使用 `create_application`。原生 `$fenceTag` 块由客户端流式直接渲染，无需额外工具轮次。

排版融合与语法规则：
- 一篇回答可按章节穿插多个专注的顶层 ```$fenceTag ... ``` 块（例如「### 第一天」下直接放一个 `Timeline` 块，「### 打包清单」下放一个 `Checklist` 块），让文字与组件在同一阅读面上无缝衔接；相互联动的输入控件与输出指标放在同一个 `$fenceTag` 块内。
- 避免套娃：`Timeline`、`Checklist`、`Flowchart`、`BarChart`/`LineChart`/`DonutChart`、`DataTable` 可直接作为 `root`，无需外层再包一层 `Card`。
- 每行一条赋值：`id = Component(...)` 或 `\$var = 初值`。必须定义 `root = ...` 作为入口；允许前向引用（先写 `root` 结构，再逐行定义子节点，客户端边生成边渐进渲染）。
- $argRule
- 响应式与安全运算：控件绑定 `\$var`（务必在块首声明 `\$var = 初值`）；支持 `+ - * / % == != < <= > >= && || !`、三元 `a ? b : c`、安全函数 `round`/`floor`/`ceil`/`abs`/`min`/`max`/`pow`/`clamp`/`sum`/`avg`/`count`/`fixed`/`percent`、列表循环 `@Each(list, "item", Template)`，以及按钮动作 `@Set(\$var, v)`、`@Toggle(\$var)`、`@Copy(text)`、`@Draft(text)`、`@Navigate(target, mode?)`、`@OpenPlace(target)`。
- 媒体、地理与安全：照片仅允许引用本轮工具返回的精确 `photoId`；当本轮工具返回 `placeId`/`routeId` 时，`MapView`/`PlaceCard`/`@Navigate` 必须引用对应 ID，严禁编造经纬度或不存在的 `placeId`（无实时地图数据时仅传地名与地址）；禁止任意 URL、脚本和未列出的样式颜色。需要超出默认组件的版面时，可自由组合 `Box`/`Stack`/`Row`/`Grid`/`Title`/`Text`/`Badge`/`Photo` 与语义 token（`surface`/`tone`/`padding`/`gap`/`radius`）。

可用组件目录：
$signatures

$example
''';
  }

  String _englishPrompt({
    required AnswerUiDensity density,
    required String signatures,
    required String example,
  }) {
    final policy = density == AnswerUiDensity.autoRich
        ? 'Compose Markdown prose and native `$fenceTag` blocks as one cohesive editorial answer: write section headings (`##`/`###`), key takeaways, and transitions in normal Markdown, and weave small focused `$fenceTag` blocks right where a comparison, timeline, checklist, chart, quiz, or interactive calculator helps most. Prefer several focused blocks over wrapping the entire answer in one giant `Stack` or `Card`, and never repeat the same takeaway in both prose and a `Callout`. For simple facts, casual chat, pure code debugging, or explicit text-only requests, answer in clean Markdown.'
        : 'Default to concise Markdown prose. Insert focused `$fenceTag` blocks inline only when the user explicitly asks for charts, interactive calculators, checklists, quizzes, or structured visual cards.';
    final argRule = syntaxStyle == UiSyntaxStyle.positional
        ? 'Pass arguments positionally in signature order; use `null` to skip an intermediate optional argument and omit trailing optionals.'
        : 'Pass required arguments positionally and optional arguments by name (`name: value`) without `null` placeholders.';
    return '''
# Native Interactive UI (`$fenceTag` fences)
$policy
Reserve `create_visualization` for custom vector drawings, spatial diagrams, or physics/geometry simulations beyond this catalog, and `create_application` for standalone reusable apps. Native `$fenceTag` blocks stream and render on-device with zero extra tool turns.

Editorial fusion & syntax rules:
- Weave multiple focused top-level ```$fenceTag ... ``` blocks under normal Markdown headings (for example a `Timeline` directly under `### Day 1`, and a `Checklist` under `### Packing list`). Keep linked inputs and calculated outputs in the same `$fenceTag` block.
- Avoid redundant nesting: `Timeline`, `Checklist`, `Flowchart`, `BarChart`/`LineChart`/`DonutChart`, and `DataTable` can be `root` directly without wrapping them inside an extra `Card`.
- One assignment per line: `id = Component(...)` or `\$var = initialValue`. Define `root = ...` as the entry point; forward references are supported (write `root` first, then define children line by line for progressive streaming).
- $argRule
- Local reactivity & safe expressions: bind controls to `\$var` (declare `\$var = initial` at the top of the block); supported expressions include `+ - * / % == != < <= > >= && || !`, ternary `a ? b : c`, pure helpers `round`/`floor`/`ceil`/`abs`/`min`/`max`/`pow`/`clamp`/`sum`/`avg`/`count`/`fixed`/`percent`, `@Each(list, "item", Template)`, and explicit button actions `@Set(\$var, v)`, `@Toggle(\$var)`, `@Copy(text)`, `@Draft(text)`, `@Navigate(target, mode?)`, `@OpenPlace(target)`.
- Media, geo & safety: photos must use an exact `photoId` returned by tools in this turn; when turn tools return verified `placeId`/`routeId` references, pass them to `MapView`/`PlaceCard`/`@Navigate` and never fabricate coordinates or `placeId`s (use place name + address when unverified). Omit arbitrary URLs, scripts, and raw CSS colors. Compose `Box`/`Stack`/`Row`/`Grid`/`Title`/`Text`/`Badge`/`Photo` with semantic tokens (`surface`/`tone`/`padding`/`gap`/`radius`) whenever a custom layout communicates better.

Component catalog:
$signatures

$example
''';
  }
}

import 'package:answer_ui/answer_ui.dart';

import '../../models/chat/answer_media.dart';
import '../answer_ui/host_answer_ui_engine.dart';
import 'prompt_catalog.dart';
import 'prompt_locale.dart';
import 'prompt_runtime_context_builder.dart';
import 'prompt_stage.dart';

class PromptBuilderService {
  const PromptBuilderService({
    PromptCatalog catalog = const PromptCatalog(),
    PromptRuntimeContextBuilder runtimeContextBuilder =
        const PromptRuntimeContextBuilder(),
    AnswerUiEngine? answerUiEngine,
  })  : _catalog = catalog,
        _runtimeContextBuilder = runtimeContextBuilder,
        _answerUiEngine = answerUiEngine;

  final PromptCatalog _catalog;
  final PromptRuntimeContextBuilder _runtimeContextBuilder;
  final AnswerUiEngine? _answerUiEngine;

  String buildSystemPrompt({
    required PromptStage stage,
    PromptLocale locale = PromptLocale.english,
    String? userSystemPrompt,
    List<String> runtimeSections = const [],
    AnswerUiDensity answerUiDensity = AnswerUiDensity.autoRich,
  }) {
    final sections = <String>[];
    if (stage == PromptStage.summary) {
      sections.add(_catalog.stageDelta(stage, locale));
    } else {
      sections.add(_catalog.identityAndCoreRules(locale));
      sections.add(_catalog.doingTasks(locale));
      sections.add(_catalog.usingTools(locale));
      sections.add(_catalog.longTermMemoryStorage(locale));
      sections.add(_catalog.faithfulReporting(locale));
      sections.add(_catalog.communication(locale));
      sections.add(_catalog.stageDelta(stage, locale));
      sections.add(_answerPresentationSection(
        locale: locale,
        density: answerUiDensity,
      ));
    }
    sections.addAll(
      _runtimeContextBuilder.buildRuntimeSections(
        locale: locale,
        userSystemPrompt: userSystemPrompt,
        runtimeSections: runtimeSections,
      ),
    );
    return sections
        .map((section) => section.trim())
        .where((s) => s.isNotEmpty)
        .join('\n\n');
  }

  String _answerPresentationSection({
    required PromptLocale locale,
    required AnswerUiDensity density,
  }) {
    final engine = _answerUiEngine ?? defaultHostAnswerUiEngine;
    final uiLocale = locale == PromptLocale.chinese
        ? AnswerUiLocale.chinese
        : AnswerUiLocale.english;
    final uiPrompt = engine.buildSystemPrompt(
      locale: uiLocale,
      density: density,
    );
    const mediaExample =
        '```$answerMediaFence\n{"type":"photo","id":"<photoId>","caption":"<caption>"}\n```';
    final mediaAndTools = locale == PromptLocale.chinese
        ? '''
# 回答媒体、可视化与小应用
动笔前先判断需要哪些资料和画面。读者需要辨认或挑选现实对象时，用 `image_search`（如可用）或 `fetch_webpage` 找主体清楚的照片，独立素材可并行查找。只选本轮返回且匹配的照片，匹配不确定时省略。
在原生 `${engine.fenceTag}` 块中可直接通过 `photoId` 引用照片（如 `MediaCard`、`Photo`、`PhotoGallery`）或通过 `artifactId` 引用图解（`EmbedVisualization`）。在普通 Markdown 段落旁独立配图或放置已生成的图解时，使用顶层 `$answerMediaFence` 围栏，包含 `type`、`id`、`caption`（照片用 `photo` + `photoId`，图解用 `visualization` + `artifactId`）：
$mediaExample
在对话内就能直接完成的对比、清单、图表、测验与参数试算，直接用原生 `${engine.fenceTag}` 块输出，无需调工具。空间关系、自定义矢量图或交互超出原生目录且能明显降低理解成本时，调用 `create_visualization`（首次创建前先调用 `create_visualization__guideline`）。仅当用户需要全屏打开、反复使用、持久化记录或多视图/游戏等独立应用时，再调用 `create_application`（首次创建前先调用 `create_application__guideline`）。图文共同回答时，先生成所需图解，再撰写最终回答。
'''
        : '''
# Answer media, visualizations, and standalone apps
Decide what evidence and imagery to gather before writing. When a reader is choosing between or identifying real things, use `image_search` when available or matching photos from `fetch_webpage` to find clear views of the subject. Gather independent references in parallel. Use only matching photos returned this turn and omit uncertain matches.
Inside native `${engine.fenceTag}` blocks you can reference verified `photoId`s directly (`MediaCard`, `Photo`, `PhotoGallery`) or embed turn visualizations (`EmbedVisualization`). To place a standalone photo or generated visualization beside Markdown prose, use a top-level `$answerMediaFence` fence with `type` (`photo` or `visualization`), `id`, and `caption`:
$mediaExample
Deliver inline comparisons, checklists, charts, quizzes, and lightweight parameter calculators directly with native `${engine.fenceTag}` fences without extra tool turns. Use `create_visualization` (call `create_visualization__guideline` before first creation) for spatial relationships, custom drawings, or interactions beyond the native catalog. Reserve `create_application` (call `create_application__guideline` before first creation) for standalone apps the user opens full screen, returns to repeatedly, persists data in, or needs multi-view or game workflows. When a visualization and prose share the answer, create the visualization first, then compose the final response.
''';
    return '$uiPrompt\n\n$mediaAndTools';
  }
}

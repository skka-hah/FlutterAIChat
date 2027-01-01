import 'package:flutter/widgets.dart';

import 'contract/answer_ui_ports.dart';
import 'registry/component_spec.dart';
import 'registry/prompt_generator.dart';
import 'registry/standard_catalog.dart';
import 'registry/text_projector.dart';
import 'widgets/answer_ui_block_view.dart';
import 'widgets/renderer_context.dart';
import 'widgets/standard_renderer_registry.dart';

/// Default self-contained [AnswerUiEngine] powered by the line-oriented DSL
/// and native Flutter component renderers.
class DefaultAnswerUiEngine implements AnswerUiEngine {
  DefaultAnswerUiEngine({
    UiComponentCatalog? catalog,
    AnswerUiRendererRegistry? registry,
    this.fenceTag = 'ui',
    this.syntaxStyle = UiSyntaxStyle.positional,
    this.engineId = 'answer_ui.native_dsl.v1',
  })  : catalog = catalog ?? standardAnswerUiCatalog,
        _registry = registry ?? buildStandardRendererRegistry(),
        _promptGenerator = UiPromptGenerator(
          catalog: catalog ?? standardAnswerUiCatalog,
          fenceTag: fenceTag,
          syntaxStyle: syntaxStyle,
        ),
        _textProjector = UiTextProjector(
          catalog: catalog ?? standardAnswerUiCatalog,
        );

  final UiComponentCatalog catalog;
  final AnswerUiRendererRegistry _registry;
  final UiPromptGenerator _promptGenerator;
  final UiTextProjector _textProjector;
  final UiSyntaxStyle syntaxStyle;

  @override
  final String engineId;

  @override
  final String fenceTag;

  @override
  bool mayContainBlock(String markdown) =>
      markdown.contains('```$fenceTag') || markdown.contains('~~~$fenceTag');

  @override
  String buildSystemPrompt({
    required AnswerUiLocale locale,
    required AnswerUiDensity density,
  }) =>
      _promptGenerator.generate(locale: locale, density: density);

  @override
  String projectReadableText(
    String source, {
    AnswerUiPhotoResolver? media,
    AnswerUiGeoResolver? geo,
  }) =>
      _textProjector.projectSource(source, media: media, geo: geo);

  @override
  Widget buildBlock({
    required String blockKey,
    required String source,
    required bool streaming,
    required AnswerUiHostServices host,
  }) =>
      AnswerUiBlockView(
        key: ValueKey('answer_ui:$blockKey'),
        blockKey: blockKey,
        source: source,
        streaming: streaming,
        catalog: catalog,
        registry: _registry,
        host: host,
      );
}

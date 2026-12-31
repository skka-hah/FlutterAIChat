import 'package:ai_chat/models/tool/tool_result.dart';
import 'package:ai_chat/services/prompt/prompt_locale.dart';
import 'package:ai_chat/services/tool_result_context_projector.dart';
import 'package:ai_chat/services/web_search_images.dart';
import 'package:ai_chat/tools/core/tool_execution_context.dart';
import 'package:ai_chat/tools/handlers/image_search_tool_handler.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final now = DateTime(2026);
  const photo = {
    'url': 'https://cdn.example.com/detail.jpg',
    'description': 'Timber joint'
  };
  ImageSearchToolHandler handler(
          ToolExecutionStatus status, List<Object> images) =>
      ImageSearchToolHandler(webSearcher: ({
        required query,
        maxResults,
        includeImages = false,
        options,
      }) async {
        expect(includeImages, isTrue);
        return ToolResult(
            toolName: 'web_search',
            status: status,
            data: {
              'provider': 'tavily',
              'images': images,
              'results': [
                {'snippet': 'separate page text'}
              ]
            },
            errorMessage:
                status == ToolExecutionStatus.failure ? 'network_error' : null);
      });
  final context = ToolExecutionContext(
      groupId: 1,
      toolName: 'image_search',
      arguments: const {'query': 'joinery'},
      history: const [],
      now: now);
  const projector = ToolResultContextProjector();

  test('both locales expose a single visual query and reject invalid inputs',
      () async {
    final h = handler(ToolExecutionStatus.success, []);
    for (final locale in PromptLocale.values) {
      expect(
          h.definition.resolveDescriptionForModel(locale), contains('photoId'));
      expect(h.definition.toPlannerJsonSchema(locale: locale)['required'],
          ['query']);
    }
    for (final invalid in [null, 3, '   ']) {
      final result = await h.normalizeArguments(
          rawArguments: {'query': invalid},
          userMessage: '',
          history: const [],
          now: now);
      expect(result.errorCode, 'invalid_query');
    }
  });
  test('only described photo references go into the planner context', () async {
    final result = await handler(ToolExecutionStatus.success, [
      photo,
      photo,
      {'url': 'https://localhost/tracker.png', 'description': 'bad'}
    ]).execute(context);
    expect(result.toolName, 'image_search');
    expect(result.data['images'], [photo]);
    expect(result.data, isNot(contains('results')));
    final text = projector.projectToContextText(result)!;
    expect(text, contains('joinery'));
    expect(text, contains(webSearchPhotoId(photo['url']!)));
    expect(text, contains('cdn.example.com'));
    expect(text, contains(photo['description']!));
    expect(text, isNot(contains('detail.jpg')));
    expect(text, isNot(contains('separate page text')));
  });
  test('empty and failed image searches never expose invalid photos', () async {
    final empty =
        await handler(ToolExecutionStatus.success, []).execute(context);
    expect(empty.status, ToolExecutionStatus.success);
    expect(empty.data['images'], isEmpty);
    final emptyText = projector.projectToContextText(empty);
    expect(emptyText, contains('joinery'));
    expect(emptyText, isNot(contains(webSearchPhotoId(photo['url']!))));
    final failed =
        await handler(ToolExecutionStatus.failure, [photo]).execute(context);
    expect(failed.data, isNot(contains('images')));
    expect(failed.data['query'], 'joinery');
    expect(failed.status, ToolExecutionStatus.failure);
    final failedText = projector.projectToContextText(failed);
    expect(failedText, contains('network_error'));
    expect(failedText, isNot(contains(webSearchPhotoId(photo['url']!))));
    expect(failedText, isNot(emptyText));
  });
}

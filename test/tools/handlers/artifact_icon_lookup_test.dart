import 'dart:convert';

import 'package:ai_chat/models/chat_event.dart';
import 'package:ai_chat/models/tool/tool_result.dart';
import 'package:ai_chat/services/artifact/artifact_icon_data.dart';
import 'package:ai_chat/services/tool_result_context_projector.dart';
import 'package:ai_chat/theme/app_theme_spec.dart';
import 'package:ai_chat/tools/core/tool_execution_context.dart';
import 'package:ai_chat/tools/core/tool_handler.dart';
import 'package:ai_chat/tools/handlers/create_application_guideline_tool_handler.dart';
import 'package:ai_chat/tools/handlers/create_artifact_guideline_tool_handler.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final now = DateTime(2026);
  final catalog = jsonDecode(lucideGeometry) as Map;
  const projector = ToolResultContextProjector();
  var theme = AppThemeSpec.claude();
  final visual =
      CreateArtifactGuidelineToolHandler(activeThemeSpecProvider: () => theme);
  final modules = {'clipboard', 'share'};
  final app = CreateApplicationGuidelineToolHandler(
      availableModules: () async => modules);

  Future<ToolResult> guide(
    ToolHandler handler, {
    List<String>? queries,
    List<ChatEvent> after = const [],
  }) =>
      handler.execute(ToolExecutionContext(
        groupId: 1,
        toolName: handler.definition.name,
        arguments: {if (queries != null) 'icon_queries': queries},
        history: const [],
        currentTurnEvents: after,
        now: now,
      ));

  ChatEvent resultEvent(ToolResult result) => ChatEvent(
        groupId: 1,
        turnId: 2,
        sequence: 1,
        eventType: ChatEventType.toolResult,
        payloadJson:
            jsonDecode(jsonEncode(result.toJson())) as Map<String, dynamic>,
      );

  test('all canonical names and official aliases resolve to renderable icons',
      () async {
    final aliases = jsonDecode(lucideAliases) as Map;
    final lookup = {for (final name in catalog.keys) name: name, ...aliases};
    final names = lookup.keys.cast<String>().toList();
    for (var i = 0; i < names.length; i += 8) {
      final batch = names.skip(i).take(8).toList();
      final result = await guide(app, queries: batch);
      final matches = result.data['icon_matches'] as Map;
      for (final q in batch) {
        expect(matches[q], [lookup[q]], reason: q);
      }
    }
  });

  test('official keywords yield bounded names and preserve empty results',
      () async {
    const queries = ['rudder nautical', 'nature', 'unfindable-zzzz'];
    for (final handler in [visual, app]) {
      final base = await guide(handler);
      expect(base.data, isNot(contains('icon_matches')));
      final result = await guide(handler, queries: queries);
      final matches = result.data['icon_matches'] as Map;
      expect(matches['rudder nautical'], contains('ship-wheel'));
      expect(matches['unfindable-zzzz'], isEmpty);
      expect(matches['nature'], isNotEmpty);
      final projected = projector.projectToContextText(result)!;
      for (final names in matches.values.cast<List>()) {
        expect(names.length, lessThanOrEqualTo(3));
        for (final name in names) {
          expect(catalog, contains(name));
          expect(projected, contains(name));
        }
      }
      expect(projected, contains('unfindable-zzzz'));
      expect(projected, isNot(contains(lucideLicense)));
      expect(projected, isNot(contains(lucideKeywords)));
      expect(projected, isNot(contains(lucideGeometry)));
    }
  });

  test('compact lookups reuse only the current, visible guide for this tool',
      () async {
    final original = await guide(visual);
    final first = resultEvent(original);
    final follow = await guide(visual, queries: ['lens'], after: [first]);
    expect(follow.data, isNot(contains('host_markup_contract')));
    expect(follow.data['icon_matches']['lens'], isNotEmpty);
    final other = await guide(app, queries: ['lens'], after: [first]);
    expect(other.data['sdk'], contains('artifact.share.text'));
    final boundary = ChatEvent(
        groupId: 1,
        turnId: 2,
        sequence: 2,
        eventType: ChatEventType.contextCompacted);
    final reset =
        await guide(visual, queries: ['camera'], after: [first, boundary]);
    expect(reset.data['host_markup_contract'],
        original.data['host_markup_contract']);
    theme = AppThemeSpec.olivePaper();
    addTearDown(() => theme = AppThemeSpec.claude());
    final changed = await guide(visual,
        queries: ['camera'], after: [first, resultEvent(follow)]);
    expect(changed.data['host_markup_contract'], isNotNull);
    expect(changed.data['host_markup_contract'],
        isNot(original.data['host_markup_contract']));
    modules.remove('share');
    addTearDown(() => modules.add('share'));
    final reduced =
        await guide(app, queries: ['copy'], after: [resultEvent(other)]);
    expect(reduced.data['sdk'], contains('artifact.clipboard.writeText'));
    expect(reduced.data['sdk'], isNot(contains('artifact.share.text')));
  });

  test('malformed and oversized requests cannot ask for a catalog dump',
      () async {
    for (final bad in [
      'camera',
      [true],
      ['  '],
      ['x' * 49],
      List.filled(17, 'x')
    ]) {
      final input = await app.normalizeArguments(
          rawArguments: {'icon_queries': bad},
          userMessage: '',
          history: const [],
          now: now);
      expect(input.isValid, isFalse);
    }
  });
}

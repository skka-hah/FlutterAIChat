import 'dart:convert';
import 'dart:io';

import 'package:ai_chat/constants/route_constant.dart';
import 'package:ai_chat/models/chat_group.dart';
import 'package:ai_chat/models/chat_message.dart';
import 'package:ai_chat/models/session/context_window_snapshot.dart';
import 'package:ai_chat/providers/chat_providers.dart';
import 'package:ai_chat/services/chat_service.dart';
import 'package:ai_chat/services/session_context_inspector_service.dart';
import 'package:ai_chat/theme/app_theme.dart';
import 'package:ai_chat/widgets/chat_drawer.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('Apple icon catalogs resolve every declared image with exact case', () {
    for (final platform in ['ios', 'macos']) {
      final root = Directory('$platform/Runner/Assets.xcassets');
      final catalogs = root.listSync().whereType<Directory>().where(
            (dir) => dir.path.endsWith('.appiconset'),
          );
      expect(catalogs, isNotEmpty, reason: platform);
      for (final catalog in catalogs) {
        final manifest = File('${catalog.path}/Contents.json');
        final data = jsonDecode(manifest.readAsStringSync()) as Map;
        final images = (data['images'] as List).cast<Map>();
        final files = {
          for (final file in catalog.listSync().whereType<File>())
            if (file.lengthSync() > 0) file.uri.pathSegments.last,
        };
        final names =
            images.map((entry) => entry['filename']).whereType<String>();
        expect(names, isNotEmpty, reason: manifest.path);
        for (final name in names) {
          expect(files, contains(name), reason: manifest.path);
        }
      }
    }
  });

  testWidgets('drawer settings exits the drawer and opens the settings route',
      (tester) async {
    await tester.pumpWidget(ProviderScope(
      child: MaterialApp(
        theme: AppTheme.light(),
        routes: {
          RouteConstant.settingsPage: (_) =>
              const Scaffold(body: Text('destination')),
        },
        home: const Scaffold(drawer: ChatDrawer(), body: Text('conversation')),
      ),
    ));
    tester.state<ScaffoldState>(find.byType(Scaffold)).openDrawer();
    await tester.pumpAndSettle();
    final settings = find.byTooltip('设置');
    expect(tester.getCenter(settings).dx,
        greaterThan(tester.getCenter(find.byType(Drawer)).dx));
    expect(tester.getSize(settings).shortestSide, greaterThanOrEqualTo(44));
    await tester.tap(settings);
    await tester.pumpAndSettle();
    expect(find.text('destination'), findsOneWidget);
    Navigator.pop(tester.element(find.text('destination')));
    await tester.pumpAndSettle();
    expect(find.text('conversation'), findsOneWidget);
    expect(tester.state<ScaffoldState>(find.byType(Scaffold)).isDrawerOpen,
        isFalse);
  });

  test('context usage refreshes a null snapshot after the first saved turn',
      () async {
    final inspector = _Inspector();
    final container = ProviderContainer(overrides: [
      sessionContextInspectorServiceProvider.overrideWithValue(inspector),
    ]);
    addTearDown(container.dispose);
    container.read(currentGroupProvider.notifier).state =
        ChatGroup(id: 7, title: 'First request');
    final usage =
        contextWindowSnapshotProvider((groupId: 7, runtimeConfig: null));
    final subscription = container.listen(usage, (_, __) {});
    addTearDown(subscription.close);
    expect(await container.read(usage.future), isNull);

    inspector.saved = true;
    container.read(selectedMessagesNotifierProvider).setMessages([
      ChatMessage(id: 1, text: 'Hello', role: MessageRole.user),
    ]);
    final current = await container.read(usage.future);
    expect(current?.totalEstimatedInputTokens, 120);
  });
}

class _Inspector extends Fake implements SessionContextInspectorService {
  bool saved = false;

  @override
  Future<ContextWindowSnapshot?> buildLatestWindowSnapshotForGroup({
    required int groupId,
    required ChatConfig config,
  }) async {
    if (!saved || groupId != 7) return null;
    return const ContextWindowSnapshot(
      modelName: 'local',
      maxContextTokens: 2000,
      effectiveInputBudget: 1500,
      autoCompactTriggerTokens: 1200,
      totalEstimatedInputTokens: 120,
      plannerInputUsageRatio: 0.1,
      totalWindowUsageRatio: 0.06,
      effectiveInputUsageRatio: 0.08,
      didCompactHistory: false,
      recentCompletedTurnCount: 0,
      segments: [],
    );
  }
}

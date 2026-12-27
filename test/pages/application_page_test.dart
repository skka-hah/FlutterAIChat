import 'package:ai_chat/models/artifact/artifact_turn_projection.dart';
import 'package:ai_chat/models/artifact/artifact_type.dart';
import 'package:ai_chat/pages/application_page.dart';
import 'package:ai_chat/providers/chat_dependency_providers.dart';
import 'package:ai_chat/theme/app_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets(
      'unavailable application offers retry and back in a short viewport',
      (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 208);
    addTearDown(tester.view.reset);
    final projection = ArtifactTurnProjection(
      artifactId: 'artifact-1',
      turnId: 'turn-1',
      instanceId: 'offline-example',
      title: '本月销售趋势与产品增长率分析',
      type: ArtifactType.html,
      sourcePath: '/workspaces/auto/applications/sales.html',
      source: null,
      createdAt: DateTime(2026, 4),
      updatedAt: DateTime(2026, 4),
    );
    await tester.pumpWidget(ProviderScope(
      overrides: [
        databaseProvider.overrideWith((ref) => throw StateError('unavailable')),
      ],
      child: MaterialApp(
        theme: AppTheme.light(),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(
            disableAnimations: true,
            textScaler: const TextScaler.linear(2),
          ),
          child: child!,
        ),
        home: Scaffold(
            body: Builder(
                builder: (context) => TextButton(
                      onPressed: () =>
                          Navigator.of(context).push(MaterialPageRoute<void>(
                        builder: (_) => ApplicationPage(projection: projection),
                      )),
                      child: const Text('打开'),
                    ))),
      ),
    ));
    await tester.tap(find.text('打开'));
    await tester.pumpAndSettle();
    expect(find.byTooltip('查看源码'), findsNothing);
    expect(find.textContaining('暂时无法打开'), findsOneWidget);
    final retry = find.text('重试');
    await tester.ensureVisible(retry);
    await tester.pumpAndSettle();
    await tester.tap(retry);
    await tester.pumpAndSettle();
    expect(find.textContaining('暂时无法打开'), findsOneWidget);
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.text('打开'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}

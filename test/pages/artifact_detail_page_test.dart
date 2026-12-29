import 'package:ai_chat/models/artifact/artifact_turn_projection.dart';
import 'package:ai_chat/models/artifact/artifact_type.dart';
import 'package:ai_chat/pages/artifact_detail_page.dart';
import 'package:ai_chat/theme/app_theme.dart';
import 'package:ai_chat/widgets/chat_blocks/artifact_preview_surface.dart';
import 'package:ai_chat/theme/app_typography.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  ArtifactTurnProjection buildProjection({String? source}) {
    return ArtifactTurnProjection(
      artifactId: 'artifact-1',
      turnId: 'turn-1',
      title: '销售图表',
      type: ArtifactType.html,
      sourcePath: '/workspaces/auto/artifacts/group/sales.html',
      source: source,
      createdAt: DateTime(2026, 4, 30, 10),
      updatedAt: DateTime(2026, 4, 30, 10, 1),
    );
  }

  testWidgets('switches between preview and source modes', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: ArtifactDetailPage(
          projection: buildProjection(source: '<div>Sales</div>'),
        ),
      ),
    );

    final preview = tester.state(find.byType(ArtifactPreviewSurface));
    expect(find.text('artifacts/group/sales.html'), findsNothing);
    expect(find.byTooltip('查看源码'), findsOneWidget);
    expect(find.text('源码'), findsNothing);
    expect(tester.getSize(find.byTooltip('查看源码')).shortestSide,
        greaterThanOrEqualTo(44));
    expect(find.text('<div>Sales</div>'), findsNothing);

    await tester.tap(find.byTooltip('查看源码'));
    await tester.pumpAndSettle();

    expect(find.text('<div>Sales</div>'), findsOneWidget);
    expect(find.text('artifacts/group/sales.html'), findsOneWidget);
    expect(find.textContaining('/workspaces/'), findsNothing);
    expect(
      tester
          .widget<ArtifactPreviewSurface>(
              find.byType(ArtifactPreviewSurface, skipOffstage: false))
          .sourcePath,
      '/workspaces/auto/artifacts/group/sales.html',
    );
    expect(find.byTooltip('复制源码'), findsOneWidget);

    await tester.tap(find.byTooltip('返回预览'));
    await tester.pumpAndSettle();
    expect(tester.state(find.byType(ArtifactPreviewSurface)), same(preview));
    expect(find.text('<div>Sales</div>'), findsNothing);
  });

  testWidgets('shows empty state when source mode has no content',
      (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: ArtifactDetailPage(
          projection: buildProjection(),
        ),
      ),
    );

    await tester.tap(find.byTooltip('查看源码'));
    await tester.pumpAndSettle();

    expect(find.text('暂无可查看的源码'), findsOneWidget);
  });

  testWidgets(
      'source inspection preserves the selected content and scroll position on narrow screens',
      (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 530);
    addTearDown(tester.view.reset);
    final source = '<section>占用情况详情</section>\n' * 52;
    String? copied;
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        copied = call.arguments['text'] as String?;
      }
      return null;
    });
    addTearDown(() =>
        messenger.setMockMethodCallHandler(SystemChannels.platform, null));
    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.light(),
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(
          disableAnimations: true,
          textScaler: const TextScaler.linear(2),
        ),
        child: child!,
      ),
      home: ArtifactDetailPage(projection: buildProjection(source: source)),
    ));
    await tester.tap(find.byTooltip('查看源码'));
    await tester.pumpAndSettle();
    for (final tooltip in ['返回预览', '复制源码']) {
      expect(tester.getSize(find.byTooltip(tooltip)).shortestSide,
          greaterThanOrEqualTo(44));
    }
    final text = tester.widget<SelectableText>(find.byType(SelectableText));
    expect(text.style?.fontFamily, AppTypography.codeFontFamily);
    expect(text.style?.fontSize, 13);
    await tester.tap(find.byTooltip('复制源码'));
    await tester.pumpAndSettle();
    expect(copied, source);
    expect(find.text('已复制源码'), findsOneWidget);
    final panel = find.byKey(const PageStorageKey('document-source'));
    final fileName = find.text('artifacts/group/sales.html');
    final start = tester.getTopLeft(fileName).dy;
    await tester.drag(panel, const Offset(0, -170));
    await tester.pumpAndSettle();
    final after = tester.getTopLeft(fileName).dy;
    expect(after, lessThan(start));
    await tester.tap(find.byTooltip('返回预览'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('查看源码'));
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(fileName).dy, closeTo(after, 1));
    expect(tester.takeException(), isNull);
  });
}

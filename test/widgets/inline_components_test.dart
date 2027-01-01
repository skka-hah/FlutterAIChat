import 'package:ai_chat/models/artifact/artifact_turn_projection.dart';
import 'package:ai_chat/models/artifact/artifact_type.dart';
import 'package:ai_chat/models/chat/answer_media.dart';
import 'package:ai_chat/theme/app_theme.dart';
import 'package:ai_chat/widgets/answer_ui/answer_ui_markdown_bridge.dart';
import 'package:ai_chat/widgets/chat_blocks/answer_media_block.dart';
import 'package:ai_chat/widgets/markdown/flutter_markdown_impl.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  Widget wrapAnswer(
    String markdown, {
    bool streaming = false,
    String answerId = 'answer-1',
    ValueChanged<String>? onInsertDraft,
    Map<String, ResolvedAnswerMedia> mediaById = const {},
  }) {
    return MaterialApp(
      theme: AppTheme.light(),
      home: Scaffold(
        body: SingleChildScrollView(
          child: AnswerUiPhase(
            streaming: streaming,
            answerId: answerId,
            onInsertDraft: onInsertDraft,
            child: AnswerMediaScope(
              byLine: const {},
              byId: mediaById,
              child: FlutterMarkdownImpl(
                data: markdown,
                components: true,
              ),
            ),
          ),
        ),
      ),
    );
  }

  group('Host Answer UI integration', () {
    testWidgets(
      'preserves interactive state in Markdown across streaming growth and final takeover',
      (tester) async {
        String? drafted;
        const prefix = '先看实时预算试算：\n\n';
        const streamingMd = '''$prefix```ui
\$days = 3
root = Stack([s1, m1, btn])
s1 = NumberInput(\$days, "天数", 1, 10, 1, "天")
m1 = Metric("预计花销", \$days * 400, "元")''';

        const finalMd = '''$streamingMd
btn = ActionButton("带入草稿", @Draft("按 " + \$days + " 天继续规划"), "primary")
```

以上预算不含机票。''';

        await tester.pumpWidget(wrapAnswer(
          streamingMd,
          streaming: true,
          onInsertDraft: (text) => drafted = text,
        ));
        await tester.pumpAndSettle();

        expect(find.textContaining('1200', findRichText: true), findsOneWidget);

        // User interacts while stream is still open.
        await tester.tap(find.byIcon(Icons.add_rounded));
        await tester.pumpAndSettle();
        expect(find.textContaining('1600', findRichText: true), findsOneWidget);

        // Final closed fence + trailing prose arrives.
        await tester.pumpWidget(wrapAnswer(
          finalMd,
          streaming: false,
          onInsertDraft: (text) => drafted = text,
        ));
        await tester.pumpAndSettle();

        expect(find.textContaining('1600', findRichText: true), findsOneWidget);
        expect(find.text('以上预算不含机票。'), findsOneWidget);

        await tester.tap(find.text('带入草稿'));
        await tester.pumpAndSettle();
        expect(drafted, '按 4 天继续规划');
      },
    );

    test('readableAnswer projects ui blocks cleanly and leaves code examples inert', () {
      const answer = '''
结论如下：

```ui
root = Stack([
  Callout("推荐", "选云谷 18L", "tip"),
  BarChart([["南店", 128], ["西店", 173]], "销量", "件")
])
```

示例代码不应被替换：

~~~~markdown
```ui
root = Title("仅示例")
```
~~~~
''';
      final readable = readableAnswer(answer);
      expect(readable, contains('推荐：选云谷 18L'));
      expect(readable, contains('南店 · 128 件'));
      expect(readable, contains('西店 · 173 件'));
      expect(readable, contains('root = Title("仅示例")'));
    });

    testWidgets('bridges Claude and Olive Paper themes cleanly without exceptions',
        (tester) async {
      const md = '''
```ui
root = Stack([
  Callout("要点", "测试双主题桥接", "tip"),
  Checklist([["护照", "核对有效期", true], ["雨具"]], "清单")
])
```''';

      for (final theme in [AppTheme.light(), AppTheme.dark()]) {
        await tester.pumpWidget(MaterialApp(
          theme: theme,
          home: Scaffold(
            body: SingleChildScrollView(
              child: AnswerUiPhase(
                streaming: false,
                answerId: 'theme-${theme.brightness}',
                child: const FlutterMarkdownImpl(data: md, components: true),
              ),
            ),
          ),
        ));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(find.text('测试双主题桥接'), findsOneWidget);
        expect(find.text('清单'), findsOneWidget);
      }
    });

    test('HostAnswerUiMediaPort keeps owning visualization slot across rebuilds and blocks duplicates', () {
      final claims = <String, String>{};
      final now = DateTime(2026, 12, 31);
      final mediaById = <String, ResolvedAnswerMedia>{
        'chart-1': ResolvedAnswerVisualization(
          logicalId: 'viz:chart-1',
          projection: ArtifactTurnProjection(
            turnId: 't1',
            artifactId: 'chart-1',
            sourcePath: '/workspaces/.default/artifacts/chart-1.html',
            title: '波形图',
            type: ArtifactType.html,
            source: '<div>wave</div>',
            createdAt: now,
            updatedAt: now,
          ),
        ),
      };

      final port1 = HostAnswerUiMediaPort(
        mediaById,
        claimedVisualizations: claims,
      );
      // Initial claim by block 1 slot 0 succeeds
      expect(port1.resolveVisualization('chart-1', slotKey: 'ans:1:root.0'), isNotNull);
      // Interactive rebuild of the SAME slot still resolves the visualization
      expect(port1.resolveVisualization('chart-1', slotKey: 'ans:1:root.0'), isNotNull);
      // A different node in the same block is rejected (prevents duplicate GlobalKey)
      expect(port1.resolveVisualization('chart-1', slotKey: 'ans:1:root.1'), isNull);

      // A second `ui` block in the same answer shares `claims` and is also rejected
      final port2 = HostAnswerUiMediaPort(
        mediaById,
        claimedVisualizations: claims,
      );
      expect(port2.resolveVisualization('chart-1', slotKey: 'ans:12:root.0'), isNull);
    });

    test(
        'AnswerUiVisualizationClaimRegistry blocks duplicates while allowing re-claim after line shift',
        () {
      final registry = AnswerUiVisualizationClaimRegistry();
      addTearDown(registry.dispose);
      final now = DateTime(2026, 12, 31);
      final mediaById = <String, ResolvedAnswerMedia>{
        'chart-1': ResolvedAnswerVisualization(
          logicalId: 'viz:chart-1',
          projection: ArtifactTurnProjection(
            turnId: 't1',
            artifactId: 'chart-1',
            sourcePath: '/workspaces/.default/artifacts/chart-1.html',
            title: '波形图',
            type: ArtifactType.html,
            source: '<div>wave</div>',
            createdAt: now,
            updatedAt: now,
          ),
        ),
      };

      // Block at line 4 claims chart-1; duplicate in same build is rejected.
      registry.attachBlock('ans:4');
      final build4 = <String>{};
      final port4 = HostAnswerUiMediaPort(
        mediaById,
        claimRegistry: registry,
        ownerBlockKey: 'ans:4',
        claimedInCurrentBuild: build4,
      );
      expect(port4.resolveVisualization('chart-1', slotKey: 'ans:4:root.0'),
          isNotNull);
      expect(port4.resolveVisualization('chart-1', slotKey: 'ans:4:root.1'),
          isNull);

      // Another mounted block at line 12 cannot steal chart-1 while ans:4 is live.
      registry.attachBlock('ans:12');
      var blocked = false;
      final port12 = HostAnswerUiMediaPort(
        mediaById,
        claimRegistry: registry,
        ownerBlockKey: 'ans:12',
        claimedInCurrentBuild: <String>{},
        onVisualizationBlocked: () => blocked = true,
      );
      expect(port12.resolveVisualization('chart-1', slotKey: 'ans:12:root.0'),
          isNull);
      expect(blocked, isTrue);

      // When ans:4 unmounts after a streaming line shift, ans:12 can re-claim.
      registry.releaseBlock('ans:4', notify: false);
      final port12Retry = HostAnswerUiMediaPort(
        mediaById,
        claimRegistry: registry,
        ownerBlockKey: 'ans:12',
        claimedInCurrentBuild: <String>{},
      );
      expect(
        port12Retry.resolveVisualization('chart-1', slotKey: 'ans:12:root.0'),
        isNotNull,
      );
    });

    testWidgets('sealed streaming chunks pick up onOpenLocalLink once streaming ends',
        (tester) async {
      final openedLinks = <String>[];
      final longPadding = List.filled(40, '这是一段用来触发流式分片封存的长正文内容。').join();
      final markdown =
          '先看这个[本地应用](sandbox:///workspaces/.default/apps/demo/index.html)。\n\n$longPadding\n\n结尾段落。';

      Widget buildApp({required bool streaming, ValueChanged<String>? onOpen}) {
        return MaterialApp(
          theme: AppTheme.light(),
          home: Scaffold(
            body: SingleChildScrollView(
              child: AnswerUiPhase(
                streaming: streaming,
                answerId: 'link-test',
                child: FlutterMarkdownImpl(
                  data: markdown,
                  components: true,
                  onOpenLocalLink: onOpen,
                ),
              ),
            ),
          ),
        );
      }

      // 1. Stream with >768 chars so the first paragraph with the link is sealed while onOpenLocalLink == null
      await tester.pumpWidget(buildApp(streaming: true, onOpen: null));
      await tester.pumpAndSettle();

      // 2. Streaming finishes and ChatTimelineRow attaches onOpenLocalLink
      await tester.pumpWidget(
        buildApp(streaming: false, onOpen: openedLinks.add),
      );
      await tester.pumpAndSettle();

      // Tap the link inside the earlier sealed chunk
      await tester.tap(find.textContaining('本地应用', findRichText: true));
      await tester.pumpAndSettle();
      expect(openedLinks, ['sandbox:///workspaces/.default/apps/demo/index.html']);
    });
  });
}

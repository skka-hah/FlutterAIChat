import 'package:answer_ui/answer_ui.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

class _RecordingActionPort implements AnswerUiActionPort {
  final List<AnswerUiHostAction> actions = [];

  @override
  void handleAction(BuildContext context, AnswerUiHostAction action) {
    actions.add(action);
  }
}

class _FakeMediaPort implements AnswerUiMediaPort {
  @override
  AnswerUiPhotoAsset? resolvePhoto(String photoId) {
    if (photoId == 'p1') {
      return const AnswerUiPhotoAsset(
        id: 'p1',
        url: 'https://example.com/photo.jpg',
        description: 'Sample photo',
        sourceLabel: 'example.com',
      );
    }
    return null;
  }

  @override
  AnswerUiVisualizationAsset? resolveVisualization(
    String artifactId, {
    String? slotKey,
  }) {
    if (artifactId == 'art-1') {
      return AnswerUiVisualizationAsset(
        id: 'art-1',
        title: 'Demo Viz',
        builder: (_) => const SizedBox(
          height: 80,
          child: Center(child: Text('EMBEDDED_VIZ_OK')),
        ),
      );
    }
    return null;
  }
}

Widget _wrap(Widget child, {double width = 390, double textScale = 1.0}) {
  return MaterialApp(
    home: MediaQuery(
      data: MediaQueryData(
        size: Size(width, 900),
        textScaler: TextScaler.linear(textScale),
      ),
      child: Scaffold(
        body: SingleChildScrollView(
          child: SizedBox(width: width, child: child),
        ),
      ),
    ),
  );
}

void main() {
  group('Answer UI full widget integration', () {
    test('every catalog component has a registered native renderer', () {
      final registry = buildStandardRendererRegistry();
      for (final spec in standardAnswerUiCatalog.specs) {
        expect(
          registry.hasRenderer(spec.name),
          isTrue,
          reason: 'Missing renderer for ${spec.name}',
        );
      }
    });

    testWidgets(
      'preserves interactive state across streaming appends and dispatches explicit host actions',
      (tester) async {
        final engine = DefaultAnswerUiEngine();
        final actions = _RecordingActionPort();
        final host = AnswerUiHostServices(
          media: _FakeMediaPort(),
          actions: actions,
        );

        const partialSource = r'''
$count = 2
root = Stack([step, metric, btn])
step = NumberInput($count, "份数", 1, 10, 1, "份")
metric = Metric("总价", $count * 50, "元")
''';

        const finalSource = r'''
$count = 2
root = Stack([step, metric, btn])
step = NumberInput($count, "份数", 1, 10, 1, "份")
metric = Metric("总价", $count * 50, "元")
btn = ActionButton("带入草稿", @Draft("需要 " + $count + " 份"), "primary")
''';

        await tester.pumpWidget(_wrap(engine.buildBlock(
          blockKey: 'msg-1-block-0',
          source: partialSource,
          streaming: true,
          host: host,
        )));
        await tester.pumpAndSettle();

        expect(find.textContaining('100', findRichText: true), findsOneWidget);

        // User taps "+" mid-stream!
        await tester.tap(find.byIcon(Icons.add_rounded));
        await tester.pumpAndSettle();
        expect(find.textContaining('150', findRichText: true), findsOneWidget);

        // Now stream completes with final takeover and new trailing button.
        await tester.pumpWidget(_wrap(engine.buildBlock(
          blockKey: 'msg-1-block-0',
          source: finalSource,
          streaming: false,
          host: host,
        )));
        await tester.pumpAndSettle();

        // User's state MUST remain 3 (total 150), NOT reset to 2 (100)!
        expect(find.textContaining('150', findRichText: true), findsOneWidget);
        expect(find.text('带入草稿'), findsOneWidget);

        await tester.tap(find.text('带入草稿'));
        await tester.pumpAndSettle();
        expect(actions.actions, hasLength(1));
        expect(actions.actions.first, isA<AnswerUiInsertDraftAction>());
        expect(
          (actions.actions.first as AnswerUiInsertDraftAction).text,
          '需要 3 份',
        );
      },
    );

    testWidgets(
      'renders composite layout cleanly at 320px narrow width and 1.4x text scale without overflow',
      (tester) async {
        final engine = DefaultAnswerUiEngine();
        final host = AnswerUiHostServices(media: _FakeMediaPort());

        const richSource = r'''
$done = 0
root = Stack([
  Callout("要点", "窄屏与大字号下应自然换行不溢出。", "tip"),
  Box([
    Title("原语组合卡片", 2),
    Row([Badge("新品", "accent"), Badge("推荐", "positive")]),
    Sparkline([10, 14, 12, 18, 22]),
    Caption("次级说明")
  ], "subtle", "default", "md", "sm", "md"),
  DataTable(["名称", "重量", "价格"], [["松林", "360g", "499元"], ["云谷", "295g", "389元"]], true, "参数表"),
  Checklist([["护照", "核对有效期", true], ["雨具", "便携折伞"]], "打包清单", $done),
  Quiz("测试题", ["选项 A", "选项 B"], 1, "B 是正确答案"),
  Flashcard("正面", "背面解析", "提示"),
  BarChart([["南店", 128], ["西店", 173]], "销量", "件"),
  LineChart([["周一", 22], ["周二", 27], ["周三", 24]], "气温", "°C", 25),
  DonutChart([["住宿", 1400], ["交通", 1200]], "预算", "元"),
  Timeline([["09:00", "清水寺", "早起避开人流"], ["13:00", "锦市场"]]),
  Flowchart(["准备", ["步骤 A", "步骤 B"], "完成"]),
  EmbedVisualization("art-1", "内嵌图解")
])
''';

        await tester.pumpWidget(_wrap(
          engine.buildBlock(
            blockKey: 'narrow-check',
            source: richSource,
            streaming: false,
            host: host,
          ),
          width: 320,
          textScale: 1.4,
        ));
        await tester.pumpAndSettle();

        expect(tester.takeException(), isNull);
        expect(find.text('EMBEDDED_VIZ_OK'), findsOneWidget);
        expect(find.text('原语组合卡片'), findsOneWidget);
        expect(find.text('打包清单'), findsOneWidget);

        // Interact with Quiz & Flashcard & Checklist
        await tester.ensureVisible(find.text('选项 B'));
        await tester.tap(find.text('选项 B'));
        await tester.pumpAndSettle();
        expect(find.text('B 是正确答案'), findsOneWidget);

        await tester.ensureVisible(find.text('正面'));
        await tester.tap(find.text('正面'));
        await tester.pumpAndSettle();
        expect(find.text('背面解析'), findsOneWidget);
      },
    );

    testWidgets('supports English AnswerUiStrings preset without Chinese copy leaks',
        (tester) async {
      final engine = DefaultAnswerUiEngine();
      const source = r'''
root = Stack([
  Checklist([["Passport", "Check expiry", true], ["Umbrella"]], "Packing"),
  Flashcard("Front term", "Back answer", "Short hint")
])
''';
      final enTheme = AnswerUiThemeData(
        brightness: Brightness.light,
        paper: AnswerUiThemeData.light().paper,
        surfaceSubtle: AnswerUiThemeData.light().surfaceSubtle,
        surfaceMuted: AnswerUiThemeData.light().surfaceMuted,
        textPrimary: AnswerUiThemeData.light().textPrimary,
        textSecondary: AnswerUiThemeData.light().textSecondary,
        textTertiary: AnswerUiThemeData.light().textTertiary,
        textInverse: AnswerUiThemeData.light().textInverse,
        border: AnswerUiThemeData.light().border,
        subtleBorder: AnswerUiThemeData.light().subtleBorder,
        accent: AnswerUiThemeData.light().accent,
        positive: AnswerUiThemeData.light().positive,
        warning: AnswerUiThemeData.light().warning,
        danger: AnswerUiThemeData.light().danger,
        info: AnswerUiThemeData.light().info,
        chartPalette: AnswerUiThemeData.light().chartPalette,
        chartGrid: AnswerUiThemeData.light().chartGrid,
        chartAxis: AnswerUiThemeData.light().chartAxis,
        strings: const AnswerUiStrings.en(),
      );

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: AnswerUiTheme(
                data: enTheme,
                child: engine.buildBlock(
                  blockKey: 'en-strings',
                  source: source,
                  streaming: false,
                  host: const AnswerUiHostServices(),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('1 / 2 done'), findsOneWidget);
      expect(find.text('Prompt'), findsOneWidget);
      expect(find.text('Hint: Short hint'), findsOneWidget);
      expect(find.text('Tap to reveal answer'), findsOneWidget);
    });
  });
}

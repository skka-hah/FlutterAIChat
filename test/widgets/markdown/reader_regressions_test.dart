import 'dart:async';
import 'dart:convert';

import 'package:ai_chat/models/debug/layout_debug_font_option.dart';
import 'package:ai_chat/theme/app_theme.dart';
import 'package:ai_chat/theme/app_theme_spec.dart';
import 'package:ai_chat/theme/app_typography.dart';
import 'package:ai_chat/theme/document_font_preview_scope.dart';
import 'package:ai_chat/widgets/markdown/code_widget.dart';
import 'package:ai_chat/widgets/markdown/flutter_markdown_impl.dart';
import 'package:ai_chat/widgets/markdown/markdown_math_widgets.dart';
import 'package:ai_chat/widgets/markdown/markdown_widget_impl.dart';
import 'package:ai_chat/widgets/technical_content_surface.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_highlight/flutter_highlight.dart';
import 'package:flutter_test/flutter_test.dart';

Widget _document(Widget body, {ThemeData? theme}) => MaterialApp(
      theme: theme ?? AppTheme.light(),
      themeAnimationDuration: Duration.zero,
      home: Scaffold(
        body: SizedBox(width: 320, child: SingleChildScrollView(child: body)),
      ),
    );

void main() {
  for (final reader in [
    const FlutterMarkdownImpl(data: '[来源](https://example.org/article)'),
    const MarkdownWidgetImpl(data: '[来源](https://example.org/article)'),
  ]) {
    testWidgets('${reader.runtimeType} reports browser errors without raw URLs',
        (tester) async {
      final opened = <String>[];
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('plugins.flutter.io/url_launcher'),
        (call) async {
          opened.add(call.arguments['url'] as String);
          throw PlatformException(code: 'no_handler', message: opened.last);
        },
      );
      await tester.pumpWidget(_document(reader));
      final link = find.textContaining('来源', findRichText: true);
      await tester.tapAt(tester.getTopLeft(link) + const Offset(6, 8));
      await tester.pumpAndSettle();
      expect(opened, ['https://example.org/article']);
      expect(find.text('无法打开此来源，请检查浏览器设置。'), findsOneWidget);
      expect(find.textContaining('example.org'), findsNothing);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('the bundled reader font registers every requested weight',
      (tester) async {
    final manifest =
        jsonDecode(await rootBundle.loadString('FontManifest.json')) as List;
    final reader = manifest
        .singleWhere((entry) => entry['family'] == AppTypography.uiFontFamily);
    final variants = (reader['fonts'] as List).cast<Map<String, dynamic>>();
    expect(variants.map((entry) => entry['weight']),
        containsAll([400, 500, 600, 700]));
    for (final asset
        in variants.map((entry) => entry['asset'] as String).toSet()) {
      expect((await rootBundle.load(asset)).lengthInBytes, greaterThan(0));
    }
  });

  testWidgets('unlabelled fences use text without changing explicit languages',
      (tester) async {
    await tester.pumpWidget(_document(const FlutterMarkdownImpl(data: '''
~~~
  value < 10
~~~

~~~dart
final n = 10;
~~~
''')));
    final blocks =
        tester.widgetList<CodeBlockWidget>(find.byType(CodeBlockWidget));
    expect(blocks.map((block) => block.language), ['text', 'dart']);
    expect(blocks.first.code, startsWith('  value < 10'));
    expect(find.text('TEXT'), findsOneWidget);
    expect(find.text('DART'), findsOneWidget);
  });

  testWidgets('clipboard can complete after the code block was removed',
      (tester) async {
    final messenger = tester.binding.defaultBinaryMessenger;
    final clipboard = Completer<void>();
    String? copied;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        copied = (call.arguments as Map)['text'] as String;
        await clipboard.future;
      }
      return null;
    });
    addTearDown(() =>
        messenger.setMockMethodCallHandler(SystemChannels.platform, null));

    const code = 'final n = 10;';
    await tester.pumpWidget(
        _document(const CodeBlockWidget(code: code, language: 'dart')));
    await tester.tap(find.byTooltip('复制代码'));
    await tester.pump();
    expect(copied, code);
    await tester.pumpWidget(const SizedBox.shrink());
    clipboard.complete();
    await tester.pump();
    expect(tester.takeException(), isNull);
  });

  testWidgets('code canvas spans the panel with readable palette colors',
      (tester) async {
    for (final spec in AppThemeSpec.builtInThemes()) {
      await tester.pumpWidget(_document(
        const FlutterMarkdownImpl(data: '~~~dart\nint x;\n~~~'),
        theme: AppTheme.fromSpec(spec),
      ));
      final panel = find.byType(TechnicalContentSurface);
      final canvas = find.descendant(
        of: panel,
        matching: find.byWidgetPredicate((w) =>
            w is Container && w.color == spec.markdown.codeBlockBackground),
      );
      expect(tester.widget<TechnicalContentSurface>(panel).backgroundColor,
          spec.markdown.codePanelBackground);
      expect(tester.getSize(canvas).width, tester.getSize(panel).width);
      final code = tester.widget<HighlightView>(find.byType(HighlightView));
      expect(code.textStyle?.fontFamily, AppTypography.codeFontFamily);
      expect(code.textStyle?.fontSize, 13);
      expect(code.textStyle?.height, 20 / 13);
      for (final tooltip in ['复制代码', '关闭自动换行']) {
        expect(tester.getSize(find.byTooltip(tooltip)).shortestSide,
            greaterThanOrEqualTo(44));
      }
      final ink = code.textStyle!.color!.computeLuminance();
      final paper = spec.markdown.codeBlockBackground.computeLuminance();
      final contrast = ink > paper
          ? (ink + .05) / (paper + .05)
          : (paper + .05) / (ink + .05);
      expect(contrast, greaterThanOrEqualTo(4.5));
    }
  });

  testWidgets('math inside a table cell survives markdown nesting',
      (tester) async {
    await tester.pumpWidget(_document(const FlutterMarkdownImpl(data: r'''
| Kind | Value |
| ---- | ----- |
| **ratio** | $\frac{a}{b}$ |
| price | $12.50 |
''')));
    final cell = find.descendant(
      of: find.byType(Table),
      matching: find.byType(MarkdownInlineMath),
    );
    expect(tester.widget<MarkdownInlineMath>(cell).tex, r'\frac{a}{b}');
    expect(find.textContaining(r'$12.50', findRichText: true), findsWidgets);
  });

  TextStyle firstCharacterStyle(WidgetTester tester, String value) {
    final paragraph = tester.widget<RichText>(find.byWidgetPredicate(
        (w) => w is RichText && w.text.toPlainText() == value));
    return paragraph.text
        .getSpanForPosition(const TextPosition(offset: 0))!
        .style!;
  }

  testWidgets('headings retain their hierarchy and tables use readable cells',
      (tester) async {
    await tester.pumpWidget(_document(const FlutterMarkdownImpl(data: '''
## **Title**

| Name | Age |
| --- | --- |
| Alice | 30 |
''')));
    expect(firstCharacterStyle(tester, 'Title').fontSize, 19);
    expect(tester.getSize(find.byType(Table)).width,
        closeTo(tester.getSize(find.byType(FlutterMarkdownImpl)).width, 4));
    for (final cell in ['Name', 'Alice']) {
      final style = firstCharacterStyle(tester, cell);
      expect(style.fontSize, 14);
      expect(style.height, 21 / 14);
    }
  });

  testWidgets('the active reader keeps list text at paragraph size',
      (tester) async {
    await tester.pumpWidget(_document(const FlutterMarkdownImpl(
        data: 'Paragraph\n\n- Bullet\n\n1. Numbered')));
    final body = firstCharacterStyle(tester, 'Paragraph').fontSize;
    expect(body, isNotNull);
    expect(firstCharacterStyle(tester, 'Bullet').fontSize, body);
    expect(firstCharacterStyle(tester, 'Numbered').fontSize, body);
  });

  testWidgets('font preview changes existing reading text only in scope',
      (tester) async {
    const outside = FlutterMarkdownImpl(data: '外部正文');
    const inside = FlutterMarkdownImpl(data: '预览正文');
    for (final option in kLayoutDebugFontOptions) {
      await tester.pumpWidget(_document(Column(children: [
        outside,
        DocumentFontPreviewScope(config: option.previewConfig, child: inside),
      ])));
      final selected = firstCharacterStyle(tester, '预览正文');
      final normal = firstCharacterStyle(tester, '外部正文');
      expect(selected.fontFamily, option.previewConfig.documentFontFamily);
      expect(selected.fontFamilyFallback,
          option.previewConfig.documentFontFallback);
      expect(normal.fontFamily, AppTypography.uiFontFamily);
      expect(normal.fontFamilyFallback, AppTypography.documentFontFallback);
    }
  });
}

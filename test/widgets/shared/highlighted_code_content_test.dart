import 'package:ai_chat/theme/app_theme.dart';
import 'package:ai_chat/theme/app_typography.dart';
import 'package:ai_chat/widgets/markdown/code_widget.dart';
import 'package:ai_chat/widgets/shared/highlighted_code_content.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    final loader = FontLoader(AppTypography.codeFontFamily)
      ..addFont(rootBundle.load('fonts/JetBrainsMono-Regular.ttf'));
    await loader.load();
  });

  Future<void> show(WidgetTester tester, Widget code, double scale) async {
    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.light(),
      home: MediaQuery(
        data: MediaQueryData(textScaler: TextScaler.linear(scale)),
        child: Scaffold(
          body: SizedBox(width: 350, child: SingleChildScrollView(child: code)),
        ),
      ),
    ));
    await tester.pumpAndSettle();
  }

  final content = find.byType(HighlightedCodeContent);
  final text = find.descendant(of: content, matching: find.byType(RichText));
  const source = 'int a = 1;\nint b = 2;';

  testWidgets('code and file previews scale their rendered lines exactly once',
      (tester) async {
    for (final scale in [1.0, 1.4, 2.0]) {
      for (final (size, height) in [(13.0, 20.0), (12.0, 18.0)]) {
        await show(
          tester,
          HighlightedCodeContent(
            code: source,
            language: 'dart',
            fontSize: size,
            lineHeight: height / size,
          ),
          scale,
        );
        final paragraph = tester.renderObject<RenderParagraph>(text);
        final fontSize = paragraph.text.style!.fontSize!;
        expect(
            paragraph.textScaler.scale(fontSize), closeTo(size * scale, .01));
        expect(paragraph.size.height, closeTo(2 * height * scale, 1));
      }
    }
  });

  testWidgets('unwrapped scaled code stays scrollable and copies the source',
      (tester) async {
    final messenger = tester.binding.defaultBinaryMessenger;
    String? copied;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        copied = (call.arguments as Map)['text'] as String;
      }
      return null;
    });
    addTearDown(() =>
        messenger.setMockMethodCallHandler(SystemChannels.platform, null));
    const code = 'final destination = "Airport City, Platform 12345";\n$source';
    const widget = CodeBlockWidget(code: code, language: 'dart');
    await show(tester, widget, 1.4);
    expect(tester.getSize(text).height, greaterThan(3 * 28));
    await tester.tap(find.byTooltip('关闭自动换行'));
    await tester.pumpAndSettle();
    expect(tester.getSize(text).height, 3 * 28);
    final scroll =
        find.descendant(of: content, matching: find.byType(Scrollable));
    final position = tester.state<ScrollableState>(scroll).position;
    expect(position.axis, Axis.horizontal);
    await tester.drag(content, const Offset(-90, 0));
    await tester.pumpAndSettle();
    final offset = position.pixels;
    expect(offset, greaterThan(0));
    await show(tester, widget, 2);
    expect(tester.getSize(text).height, 3 * 40);
    expect(position.pixels, offset);
    await tester.tap(find.byTooltip('复制代码'));
    await tester.pump(const Duration(seconds: 3));
    expect(copied, code);
    await tester.tap(find.byTooltip('开启自动换行'));
    await tester.pumpAndSettle();
    expect(scroll, findsNothing);
    expect(tester.getSize(text).height, greaterThan(3 * 40));
  });
}

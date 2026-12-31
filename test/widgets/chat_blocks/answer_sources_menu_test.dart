import 'dart:ui' as ui;

import 'package:ai_chat/services/presentation/turn_sources.dart';
import 'package:ai_chat/theme/app_theme.dart';
import 'package:ai_chat/widgets/chat_blocks/answer_sources_menu.dart';
import 'package:ai_chat/widgets/chat_blocks/final_response_block.dart';
import 'package:ai_chat/widgets/chat_blocks/read_answer_button.dart';
import 'package:ai_chat/widgets/markdown/flutter_markdown_impl.dart';
import 'package:ai_chat/widgets/shared/app_bottom_sheet.dart';
import 'package:ai_chat/widgets/shared/app_chat_icons.dart';
import 'package:ai_chat/widgets/shared/site_icon.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

void main() {
  const text = '正文。';
  final button = find.byTooltip(RegExp(r'^查看来源'));

  final loadedIcons = find.byWidgetPredicate(
      (widget) => widget is RawImage && widget.image != null);

  Future<void> pumpAnswer(WidgetTester tester,
      {int count = 4,
      double scale = 1,
      bool streaming = false,
      String answer = text,
      AnswerReferences? references}) async {
    tester.view.physicalSize = const Size(320, 580);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    const hosts = ['docs', 'www', 'developer', 'docs'];
    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          theme: scale == 1 ? AppTheme.light() : AppTheme.dark(),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(
              textScaler: TextScaler.linear(scale),
              disableAnimations: scale != 1,
            ),
            child: child!,
          ),
          home: Scaffold(
            body: SingleChildScrollView(
              padding: const EdgeInsets.symmetric(horizontal: 10),
              child: FinalResponseBlock(
                title: '',
                text: answer,
                isStreaming: streaming,
                onQuote: (_) {},
                references: references ??
                    AnswerReferences(
                      sources: List.generate(
                        count,
                        (i) => AnswerSource(
                          uri: Uri.https(
                              '${hosts[i % hosts.length]}.example.org', '/$i'),
                          title: i == 3 ? 'docs.example.org' : '网页 $i',
                          iconUri: i == 3
                              ? Uri.https('docs.example.org', '/logo.png')
                              : null,
                          cited: i != 2,
                          retrieved: i < 3 && i > 0,
                        ),
                      ),
                    ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets(
      'one bottom sheet lists every page and launches only the selected link',
      (tester) async {
    final launched = <String>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/url_launcher'),
      (call) async {
        launched.add(call.arguments['url'] as String);
        return true;
      },
    );
    await pumpAnswer(tester);
    expect(find.byType(AppBottomSheetScaffold), findsNothing);
    expect(find.text('网页 0'), findsNothing);
    expect(find.byIcon(Icons.public_rounded), findsNothing);
    for (final action in [
      AppChatIcon.copy,
      AppChatIcon.read,
      AppChatIcon.quote
    ]) {
      final icon = find.byIcon(action.icon);
      expect(tester.widget<Icon>(icon).size, action.size);
      expect(tester.getSize(find.byTooltip(action.label)).shortestSide,
          greaterThanOrEqualTo(44));
    }
    expect(find.byTooltip('查看来源（4 个）'), findsOneWidget);
    expect(find.textContaining('来源'), findsNothing);
    expect(find.byIcon(LucideIcons.chevronDown), findsNothing);
    expect(tester.getSize(button).height, greaterThanOrEqualTo(44));
    expect(find.descendant(of: button, matching: find.byType(ClipOval)),
        findsNWidgets(2));
    expect(loadedIcons, findsNothing);
    expect(tester.widgetList<SiteIcon>(find.byType(SiteIcon)).first.iconUri,
        Uri.https('docs.example.org', '/logo.png'));
    expect(find.text('D'), findsNothing);
    expect(find.byIcon(LucideIcons.globe), findsNWidgets(2));
    expect(
        find.descendant(of: button, matching: find.text('4')), findsOneWidget);
    await tester.tap(button);
    await tester.pumpAndSettle();
    expect(launched, isEmpty);
    expect(loadedIcons, findsNothing);
    expect(find.byType(AppBottomSheetScaffold), findsOneWidget);
    expect(find.text('来源（4）'), findsOneWidget);
    expect(find.text('docs.example.org/3'), findsOneWidget);
    expect(find.textContaining('仅引用'), findsNWidgets(2));
    expect(find.textContaining('已读并引用'), findsOneWidget);
    expect(find.textContaining('已读取'), findsOneWidget);
    await tester.tap(find.text('网页 2'));
    await tester.pumpAndSettle();
    expect(launched, ['https://developer.example.org/2']);
    expect(find.byType(AppBottomSheetScaffold), findsNothing);
  });

  testWidgets(
      'wide screens place sources at the right and Escape restores focus',
      (tester) async {
    await pumpAnswer(tester);
    tester.view.physicalSize = const Size(1200, 720);
    await tester.pumpAndSettle();
    final before = tester.getRect(button);
    await tester.tap(button);
    await tester.pumpAndSettle();

    final panel = find.byKey(const ValueKey('answer-sources-side-panel'));
    expect(find.byType(AppBottomSheetScaffold), findsNothing);
    expect(tester.getRect(panel).left, greaterThan(800));
    expect(find.text('来源（4）'), findsOneWidget);
    expect(find.text('网页 2').hitTestable(), findsOneWidget);
    expect(tester.getRect(button), before);

    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(panel, findsNothing);
    expect(tester.getRect(button), before);
    final trigger =
        find.ancestor(of: button, matching: find.byType(IconButton));
    expect(tester.widget<IconButton>(trigger).focusNode!.hasFocus, isTrue);
  });

  testWidgets('a reused source presents the date it was originally read',
      (tester) async {
    await pumpAnswer(tester,
        references: AnswerReferences(sources: [
          AnswerSource(
            uri: Uri.https('docs.example.org', '/reference'),
            title: '资料',
            cited: true,
            retrieved: false,
            reusedAt: DateTime(2026, 12, 28, 12),
          ),
          AnswerSource(
            uri: Uri.https('docs.example.org', '/archive'),
            title: '历史资料',
            cited: false,
            retrieved: false,
            reusedAt: DateTime(2026, 12, 28, 12),
          ),
        ]));
    await tester.tap(button);
    await tester.pumpAndSettle();
    expect(find.text('复用 · 2026年12月28日读取'), findsOneWidget);
    expect(find.text('历史摘录 · 2026年12月28日读取'), findsOneWidget);
    expect(find.text('仅引用'), findsNothing);
  });

  testWidgets('source launch failures are visible', (tester) async {
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/url_launcher'),
      (call) async => false,
    );
    await pumpAnswer(tester, count: 1);
    expect(find.byTooltip('查看来源（1 个）'), findsOneWidget);
    expect(tester.getSize(button).shortestSide, greaterThanOrEqualTo(44));
    await tester.tap(button);
    await tester.pumpAndSettle();
    await tester.tap(find.text('网页 0'));
    await tester.pumpAndSettle();
    expect(find.textContaining('无法打开此来源'), findsOneWidget);
  });

  testWidgets('long press and semantics expose the page count', (tester) async {
    await pumpAnswer(tester);
    const tooltip = '查看来源（4 个）';
    expect(tester.getSemantics(button).tooltip, tooltip);
    await tester.longPress(button);
    await tester.pumpAndSettle();
    expect(find.text(tooltip, findRichText: true), findsOneWidget);
    expect(find.byType(AppBottomSheetScaffold), findsNothing);
  });

  testWidgets('opening sources never replaces an authored reading list',
      (tester) async {
    for (final answer in [
      '先读入门篇。\n\n## Sources\n\n- [入门篇](https://docs.example.org/0)',
      '两套资料。\n\n参考资料：\n- [规范](https://docs.example.org/1)（含附录）',
      '对照[海图](https://docs.example.org/2)上的标记。',
    ]) {
      final refs = referencesForTurn(answer: answer, messages: const []);
      await pumpAnswer(tester, answer: answer, references: refs);
      String displayed() => tester
          .widget<FlutterMarkdownImpl>(find.byType(FlutterMarkdownImpl))
          .data;
      expect(displayed(), answer);
      expect(find.byType(AppBottomSheetScaffold), findsNothing);
      await tester.tap(button);
      await tester.pumpAndSettle();
      expect(find.byType(AppBottomSheetScaffold), findsOneWidget);
      expect(find.text('仅引用'), findsOneWidget);
      await tester.tapAt(const Offset(4, 4));
      await tester.pumpAndSettle();
      expect(find.byType(AppBottomSheetScaffold), findsNothing);
      expect(displayed(), answer);
    }
  });

  testWidgets('copy and voice preserve an explicitly authored bibliography',
      (tester) async {
    String? copied;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          copied = call.arguments['text'] as String;
        }
        return null;
      },
    );
    const answer = '推荐如下。\n\n## Sources\n\n- [书目](https://docs.example.org/0)';
    await pumpAnswer(tester,
        answer: answer,
        references: referencesForTurn(answer: answer, messages: const []));
    expect(
        tester.widget<ReadAnswerButton>(find.byType(ReadAnswerButton)).text(),
        answer);
    await tester.tap(find.byTooltip('复制全文'));
    await tester.pumpAndSettle();
    expect(copied, answer);
    expect(find.byIcon(AppChatIcon.copied.icon), findsOneWidget);
    await tester.pump(const Duration(seconds: 3));
  });

  testWidgets('a cached root icon is reused across the menu and same-host rows',
      (tester) async {
    const key = NetworkImage('https://docs.example.org/favicon.ico');
    final recorder = ui.PictureRecorder();
    ui.Canvas(recorder);
    final picture = recorder.endRecording();
    final image = picture.toImageSync(2, 2);
    picture.dispose();
    imageCache.putIfAbsent(
        key,
        () => OneFrameImageStreamCompleter(
            SynchronousFuture(ImageInfo(image: image))));
    addTearDown(() => imageCache.evict(key));
    await pumpAnswer(tester);
    expect(loadedIcons, findsOneWidget);
    await tester.tap(button);
    await tester.pumpAndSettle();
    expect(loadedIcons, findsNWidgets(3));
    expect(tester.takeException(), isNull);
  });

  testWidgets('long lists scroll with large text and reduced motion',
      (tester) async {
    await pumpAnswer(tester, count: 30, scale: 2);
    await tester.tap(button);
    await tester.pumpAndSettle();
    final last = find.text('网页 29');
    expect(last.hitTestable(), findsNothing);
    await tester.scrollUntilVisible(
      last,
      300,
      scrollable: find.descendant(
        of: find.byType(AppBottomSheetScaffold),
        matching: find.byType(Scrollable),
      ),
    );
    await tester.pumpAndSettle();
    expect(last.hitTestable(), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.tapAt(const Offset(4, 4));
    await tester.pumpAndSettle();
    expect(last, findsNothing);
  });

  testWidgets('no menu while streaming or when there are no sources',
      (tester) async {
    await pumpAnswer(tester, streaming: true);
    expect(find.byType(AnswerSourcesMenu), findsNothing);
    await pumpAnswer(tester, count: 0);
    expect(find.byType(AnswerSourcesMenu), findsNothing);
  });
}

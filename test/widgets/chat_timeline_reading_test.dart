import 'package:ai_chat/models/chat/runtime_streaming_preview_state.dart';
import 'package:ai_chat/models/chat_message.dart';
import 'package:ai_chat/models/llm/streaming_message_event.dart';
import 'package:ai_chat/providers/chat_providers.dart';
import 'package:ai_chat/theme/app_theme.dart';
import 'package:ai_chat/widgets/chat_blocks/final_response_block.dart';
import 'package:ai_chat/widgets/chat_message_list.dart';
import 'package:ai_chat/widgets/markdown/table_edge_fade_scroll_shell.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    final loader = FontLoader('JetBrainsMono')
      ..addFont(rootBundle.load('fonts/JetBrainsMono-Regular.ttf'));
    await loader.load();
  });

  final time = DateTime(2026, 1, 1);
  final question = ChatMessage(
    id: 30,
    role: MessageRole.user,
    text: 'Show the train schedule.',
    timestamp: time,
    status: MessageStatus.completed,
  );
  final code = List.generate(
          18,
          (i) =>
              'final station$i = RouteRecord(origin: "North Square Station, Platform $i", destination: "Airport City");')
      .join('\n');
  final body = '''An example:

~~~dart
$code
~~~

| Origin | Destination | Service | Platform | Status |
| --- | --- | --- | --- | --- |
| North Square Station | International Airport | Airport Express | 15 | On time |

${'More details about the schedule.\n\n' * 40}''';

  for (final mode in [
    'live',
    'reopened',
    'reduced motion',
    'motion changed while streaming',
    'motion changed after completion',
  ]) {
    testWidgets('reading $mode preserves code wrapping and the visible table',
        (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(390, 844);
      addTearDown(tester.view.reset);
      final scope = ProviderContainer(overrides: [
        hasMoreMessagesProvider.overrideWith((ref) => false),
      ]);
      addTearDown(() async {
        await tester.pumpWidget(const SizedBox.shrink());
        scope.dispose();
      });
      final messages = scope.read(selectedMessagesNotifierProvider);
      final preview =
          scope.read(selectedRuntimeStreamingPreviewNotifierProvider);
      final send = scope.read(selectedChatSendNotifierProvider);
      messages.setMessages([question]);
      void stream(String text) {
        send.update(phase: ChatSendPhase.streamingResponse, isGenerating: true);
        preview.state = RuntimeStreamingPreviewState(messages: [
          RuntimeStreamingPreviewMessage(
            messageId: 'preview',
            createdAt: time,
            updatedAt: time,
            blocks: [
              RuntimeStreamingPreviewBlock(
                contentBlockId: 'preview:text',
                blockType: StreamingContentBlockType.text,
                createdAt: time,
                updatedAt: time,
                text: text,
              ),
            ],
          ),
        ]);
      }

      if (mode == 'reopened') stream(body);
      final dispatcher = tester.platformDispatcher;
      addTearDown(dispatcher.clearAccessibilityFeaturesTestValue);
      const reduced = FakeAccessibilityFeatures(disableAnimations: true);
      if (mode == 'reduced motion') {
        dispatcher.accessibilityFeaturesTestValue = reduced;
      }
      await tester.pumpWidget(UncontrolledProviderScope(
        container: scope,
        child: MaterialApp(
          theme: AppTheme.light(),
          home: const Scaffold(body: ChatMessageList()),
        ),
      ));
      if (mode != 'reopened') {
        // Seal the code before the table arrives, so reparenting the whole
        // Markdown renderer would also lose the table's independent scroll.
        stream(body.substring(0, body.indexOf('| Destination')));
        await tester.pump();
        stream(body);
      }
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      final answer = find.byType(FinalResponseBlock);
      expect(tester.widget<FinalResponseBlock>(answer).isStreaming, isTrue);
      await tester.tap(find.byTooltip('关闭自动换行'));
      await tester.pump();
      final table = find.byType(TableEdgeFadeScrollShell);
      final scroll = scope.read(scrollControllerProvider);
      scroll.jumpTo(tester.getTopLeft(table).dy - 220);
      await tester.pump();
      await tester.timedDragFrom(
          tester.getTopLeft(table) + const Offset(230, 25),
          const Offset(-150, 0),
          const Duration(milliseconds: 450));
      await tester.pump(const Duration(milliseconds: 500));
      final cell = find.text('North Square Station', findRichText: true);
      final point = tester.getTopLeft(cell);
      expect(point.dx, lessThan(0));
      final offset = scroll.offset;
      void expectSamePosition() {
        expect(scroll.offset, closeTo(offset, .01));
        expect(tester.getTopLeft(cell).dy, closeTo(point.dy, .01));
        expect(tester.getTopLeft(cell).dx, closeTo(point.dx, .01));
        expect(find.byTooltip('开启自动换行'), findsOneWidget);
      }

      Future<void> toggleMotion() async {
        dispatcher.accessibilityFeaturesTestValue = reduced;
        await tester.pump();
        expectSamePosition();
        dispatcher.clearAccessibilityFeaturesTestValue();
        await tester.pump();
        expectSamePosition();
        await tester.pump(const Duration(milliseconds: 40));
        expectSamePosition();
      }

      if (mode == 'motion changed while streaming') await toggleMotion();
      messages.addMessage(ChatMessage(
        id: 31,
        role: MessageRole.assistant,
        text: body,
        timestamp: time.add(const Duration(seconds: 1)),
        status: MessageStatus.completed,
        payloadJson: const {
          'isFinalAnswer': true,
          'previewMessageId': 'preview',
          'previewContentBlockId': 'preview:text',
        },
      ));
      preview.state = const RuntimeStreamingPreviewState();
      send.update(phase: ChatSendPhase.idle, isGenerating: false);
      await tester.pump();
      expect(tester.widget<FinalResponseBlock>(answer).isStreaming, isFalse);
      expectSamePosition();
      if (mode == 'motion changed after completion') await toggleMotion();

      // Appending a row moves the tail anchor away from the previous answer.
      messages.addMessage(ChatMessage(
        id: 32,
        role: MessageRole.user,
        text: 'Thanks!',
        timestamp: time.add(const Duration(seconds: 2)),
        status: MessageStatus.completed,
      ));
      await tester.pumpAndSettle();
      expectSamePosition();
    });
  }
}

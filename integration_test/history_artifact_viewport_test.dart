import 'package:ai_chat/models/chat_group.dart';
import 'package:ai_chat/models/chat_message.dart';
import 'package:ai_chat/models/response/message_content_type.dart';
import 'package:ai_chat/providers/chat_providers.dart';
import 'package:ai_chat/services/artifact/artifact_file_storage_service.dart';
import 'package:ai_chat/theme/app_theme.dart';
import 'package:ai_chat/widgets/chat_blocks/artifact_preview_surface.dart';
import 'package:ai_chat/widgets/chat_blocks/final_response_block.dart';
import 'package:ai_chat/widgets/chat_message_list.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:webview_flutter/webview_flutter.dart';

// Only the saved file is supplied in memory. The native WebView measures the
// document and reports each change through the normal host bridge.
class _OfflinePlan extends Fake implements ArtifactFileStorageService {
  @override
  ArtifactSourceVersion? sourceVersionSync(String relativePath) => null;

  @override
  String readArtifactSourceSync(String relativePath) => '''
<section id="plan" style="height:300px">本周安排 · 周一整理资料</section>
<script>
window.extendPlan = (height) => {
  setTimeout(() => {
    const plan = document.getElementById('plan');
    plan.appendChild(document.createElement('p')).textContent = '补充行程';
    plan.style.height = height + 'px';
  }, 240);
};
</script>
''';
}

List<ChatMessage> _history() => [
      for (var i = 0; i < 12; i++) ...[
        ChatMessage(
          id: 3 * i + 1,
          role: MessageRole.user,
          text: '问题 $i',
          timestamp: DateTime.utc(2026, 1, 1, 0, i),
          status: MessageStatus.completed,
        ),
        if (i == 11)
          ChatMessage(
            id: 3 * i + 2,
            role: MessageRole.assistant,
            text: '已生成计划',
            timestamp: DateTime.utc(2026, 1, 1, 0, i, 10),
            status: MessageStatus.completed,
            contentType: MessageContentType.toolResult,
            payloadJson: const {
              'toolName': 'create_visualization',
              'providerCallId': 'plan-1',
              'status': 'success',
              'data': {
                'artifactId': 'plan',
                'title': '本周安排',
                'type': 'html',
                'sourcePath': '/workspaces/.default/artifacts/plan.html',
              },
            },
          ),
        ChatMessage(
          id: 3 * i + 3,
          role: MessageRole.assistant,
          text: '回复 $i',
          timestamp: DateTime.utc(2026, 1, 1, 0, i, 20),
          status: MessageStatus.completed,
          payloadJson: {'isFinalAnswer': true, 'agentTurnId': i + 1},
        ),
      ],
    ];

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('restored HTML follows the tail until the reader scrolls away',
      (tester) async {
    final scope = ProviderContainer(overrides: [
      artifactFileStorageServiceProvider.overrideWithValue(_OfflinePlan()),
    ]);
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      scope.dispose();
    });
    const overlay = 92.0;
    scope.read(currentGroupProvider.notifier).state =
        ChatGroup(id: 7, title: '笔记');
    scope.read(hasMoreMessagesProvider.notifier).state = false;
    scope.read(chatBottomOverlayHeightProvider.notifier).state = overlay;
    await tester.pumpWidget(UncontrolledProviderScope(
      container: scope,
      child: MaterialApp(
        theme: AppTheme.light(),
        home: const Scaffold(body: ChatMessageList()),
      ),
    ));
    scope.read(selectedMessagesNotifierProvider).setMessages(_history());
    scope.read(isInitializingProvider.notifier).state = false;
    await tester.pump();

    final preview = find.byType(ArtifactPreviewSurface);
    final reply = find
        .byWidgetPredicate((w) => w is FinalResponseBlock && w.text == '回复 11');
    final bottom =
        tester.getRect(find.byType(ChatMessageList)).bottom - overlay;
    final initial = tester.getRect(reply).bottom;
    expect(initial, inInclusiveRange(bottom - 55, bottom));

    Future<void> waitForHeight(double target, Finder anchor, double y) async {
      var stable = 0;
      for (var i = 0; i < 200; i++) {
        await tester.pump(const Duration(milliseconds: 50));
        final height = tester.getSize(preview).height;
        expect(tester.getRect(anchor).bottom, closeTo(y, 1),
            reason: 'Preview height $height while waiting for $target');
        stable = height >= target - 1 ? stable + 1 : 0;
        if (stable >= 4) return;
      }
      fail(
          'Expected height $target, measured ${tester.getSize(preview).height}');
    }

    // The initial placeholder can be taller than the actual HTML. Wait for
    // the document itself before using its script or comparing its height.
    for (var i = 0;
        i < 100 && find.byType(WebViewWidget).evaluate().isEmpty;
        i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    final controller = tester
        .widget<WebViewWidget>(find.byType(WebViewWidget))
        .platform
        .params
        .controller;
    var ready = false;
    for (var i = 0; i < 150; i++) {
      await tester.pump(const Duration(milliseconds: 60));
      expect(tester.getRect(reply).bottom, closeTo(initial, 1));
      if (await controller.runJavaScriptReturningResult(
              "document.readyState === 'complete' && typeof window.extendPlan === 'function'") ==
          true) {
        ready = true;
        break;
      }
    }
    expect(ready, isTrue, reason: 'The saved HTML never became ready');
    await waitForHeight(300, reply, initial);
    final firstHeight = tester.getSize(preview).height;
    await controller.runJavaScript('window.extendPlan(420)');
    await waitForHeight(420, reply, initial);
    expect(tester.getSize(preview).height, greaterThan(firstHeight));

    await tester.dragFrom(const Offset(8, 100), const Offset(0, 220));
    await tester.pumpAndSettle();
    final question = find.text('问题 11');
    final reading = tester.getRect(question).bottom;
    expect(reading, inInclusiveRange(50, bottom));
    // An offscreen reply can already have left the sliver cache.
    expect(scope.read(scrollControllerProvider).position.extentAfter,
        greaterThan(100));
    await controller.runJavaScript('window.extendPlan(850)');
    await waitForHeight(850, question, reading);
  });
}

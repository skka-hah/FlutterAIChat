import 'dart:async';

import 'package:ai_chat/controllers/chat_controller.dart';
import 'package:ai_chat/models/chat/send_message_request.dart';
import 'package:ai_chat/models/chat_group.dart';
import 'package:ai_chat/providers/chat_providers.dart';
import 'package:ai_chat/theme/app_theme.dart';
import 'package:ai_chat/widgets/chat_input.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

class _RecordingChatController extends Fake implements ChatController {
  final List<SendMessageRequest> sentRequests = <SendMessageRequest>[];

  @override
  Future<void> sendMessageRequest(SendMessageRequest request) async {
    sentRequests.add(request);
  }
}

void main() {
  testWidgets(
      'ACTION_PROCESS_TEXT fills empty draft, appends to existing draft, notifies truncation, and never auto-sends',
      (tester) async {
    const inputChannel = MethodChannel('ai_chat/mobile_input');
    final messenger = tester.binding.defaultBinaryMessenger;
    var pendingPayload = <Object?>[
      {'draftText': '划词选中的段落', 'truncated': false},
    ];
    messenger.setMockMethodCallHandler(inputChannel, (call) async {
      if (call.method == 'hasShared') return pendingPayload.isNotEmpty;
      if (call.method == 'takeShared') {
        final payload = List<Object?>.from(pendingPayload);
        pendingPayload = <Object?>[];
        return payload;
      }
      return const <Object?>[];
    });
    addTearDown(() => messenger.setMockMethodCallHandler(inputChannel, null));

    final scope = ProviderContainer(overrides: [
      chatControllerProvider.overrideWith((_) => _RecordingChatController()),
    ]);
    addTearDown(scope.dispose);
    scope.read(currentGroupProvider.notifier).state =
        ChatGroup(id: 1, title: 'A');
    scope.read(isInitializingProvider.notifier).state = false;

    await tester.pumpWidget(UncontrolledProviderScope(
      container: scope,
      child: MaterialApp(
        theme: AppTheme.light(),
        home: const Scaffold(body: ChatInput()),
      ),
    ));
    await tester.pumpAndSettle();

    expect(scope.read(textControllerProvider).text, '划词选中的段落');
    expect(
      scope.read(composerDocumentControllerProvider).exportPlainText(),
      '划词选中的段落',
    );
    expect(
      (scope.read(chatControllerProvider) as _RecordingChatController)
          .sentRequests,
      isEmpty,
    );

    // Hot incoming ACTION_PROCESS_TEXT appends to existing draft and shows truncation snackbar.
    pendingPayload = <Object?>[
      {'draftText': '第二段超长划词', 'truncated': true},
    ];
    await messenger.handlePlatformMessage(
      inputChannel.name,
      const StandardMethodCodec()
          .encodeMethodCall(const MethodCall('incoming')),
      (_) {},
    );
    await tester.pumpAndSettle();

    expect(scope.read(textControllerProvider).text, '划词选中的段落\n\n第二段超长划词');
    expect(find.text('选中文本较长，已截取前 24000 字填入草稿'), findsOneWidget);
    expect(
      (scope.read(chatControllerProvider) as _RecordingChatController)
          .sentRequests,
      isEmpty,
    );
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  testWidgets(
      'ACTION_PROCESS_TEXT is discarded when active conversation switches mid-read',
      (tester) async {
    const inputChannel = MethodChannel('ai_chat/mobile_input');
    final messenger = tester.binding.defaultBinaryMessenger;
    final pendingRead = Completer<List<Object?>>();
    var hasPending = false;
    messenger.setMockMethodCallHandler(inputChannel, (call) async {
      if (call.method == 'hasShared') return hasPending;
      if (call.method == 'takeShared') return pendingRead.future;
      return const <Object?>[];
    });
    addTearDown(() => messenger.setMockMethodCallHandler(inputChannel, null));

    final scope = ProviderContainer(overrides: [
      chatControllerProvider.overrideWith((_) => _RecordingChatController()),
    ]);
    addTearDown(scope.dispose);
    scope.read(currentGroupProvider.notifier).state =
        ChatGroup(id: 1, title: 'A');
    scope.read(isInitializingProvider.notifier).state = false;

    await tester.pumpWidget(UncontrolledProviderScope(
      container: scope,
      child: MaterialApp(
        theme: AppTheme.light(),
        home: const Scaffold(body: ChatInput()),
      ),
    ));
    await tester.pump();

    hasPending = true;
    final incoming = messenger.handlePlatformMessage(
      inputChannel.name,
      const StandardMethodCodec()
          .encodeMethodCall(const MethodCall('incoming')),
      (_) {},
    );
    await tester.pump();

    // Switch conversation before takeShared resolves.
    scope.read(currentGroupProvider.notifier).state =
        ChatGroup(id: 2, title: 'B');
    await tester.pump();

    pendingRead.complete([
      {'draftText': '不应串入新会话的划词', 'truncated': false},
    ]);
    await incoming;
    await tester.pumpAndSettle();

    expect(scope.read(textControllerProvider).text, isEmpty);
    expect(
      (scope.read(chatControllerProvider) as _RecordingChatController)
          .sentRequests,
      isEmpty,
    );
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));
}

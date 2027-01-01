import 'dart:convert';

import 'package:ai_chat/models/chat_group.dart';
import 'package:ai_chat/providers/chat_providers.dart';
import 'package:ai_chat/services/attachments/mobile_input.dart';
import 'package:ai_chat/theme/app_theme.dart';
import 'package:ai_chat/widgets/chat_input.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('ai_chat/mobile_input');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  test(
      'native imports retain readable items, report omitted ones and preserve draft order',
      () async {
    messenger.setMockMethodCallHandler(
        channel,
        (call) async => [
              {'name': '1.txt', 'bytes': utf8.encode('first')},
              {'name': '2.docx', 'bytes': utf8.encode('corrupt')},
              {'name': '3.pdf', 'pdfText': 'last'},
              {'skipped': 2},
            ]);
    int? omitted;
    final docs = await MobileInput.read('takeShared',
        onSkipped: (count) => omitted = count);
    expect(docs.map((item) => item.documentText), ['first', 'last']);
    expect(omitted, 3);
  });

  testWidgets(
      'a cold share waits for an initialized conversation before taking input',
      (tester) async {
    var takes = 0;
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'hasShared') return takes == 0;
      if (call.method == 'takeShared') takes++;
      return [];
    });
    final scope = ProviderContainer();
    addTearDown(scope.dispose);
    await tester.pumpWidget(UncontrolledProviderScope(
        container: scope,
        child: MaterialApp(
          theme: AppTheme.light(),
          home: const Scaffold(body: ChatInput()),
        )));
    await tester.pump();
    expect(takes, 0);
    scope.read(currentGroupProvider.notifier).state =
        ChatGroup(id: 1, title: 'Current');
    await tester.pump();
    expect(takes, 0);
    scope.read(isInitializingProvider.notifier).state = false;
    await tester.pump();
    expect(takes, 1);
    expect(scope.read(composerAttachmentsProvider), isEmpty);
  });

  test('readWithDraft parses ACTION_PROCESS_TEXT entries alongside attachments',
      () async {
    messenger.setMockMethodCallHandler(
        channel,
        (call) async => [
              {'draftText': '  外部划词内容  ', 'truncated': true},
              {'name': 'note.txt', 'bytes': utf8.encode('hello')},
            ]);

    final result = await MobileInput.readWithDraft('takeShared');
    expect(result.draftTexts, ['外部划词内容']);
    expect(result.draftTextTruncated, isTrue);
    expect(result.attachments.map((item) => item.documentText), ['hello']);
  });
}

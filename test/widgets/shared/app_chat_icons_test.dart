import 'package:ai_chat/bootstrap/app_bootstrap_state.dart';
import 'package:ai_chat/models/chat/send_message_request.dart';
import 'package:ai_chat/models/chat_group.dart';
import 'package:ai_chat/models/speech/speech_input_state.dart';
import 'package:ai_chat/providers/chat_providers.dart';
import 'package:ai_chat/providers/pending_decision_providers.dart';
import 'package:ai_chat/repositories/app_settings_repository.dart';
import 'package:ai_chat/services/attachments/chat_attachment_picker_service.dart';
import 'package:ai_chat/theme/app_theme.dart';
import 'package:ai_chat/widgets/chat_blocks/final_response_block.dart';
import 'package:ai_chat/widgets/chat_input.dart';
import 'package:ai_chat/widgets/chat_top_navigation.dart';
import 'package:ai_chat/widgets/composer_voice_button.dart';
import 'package:ai_chat/widgets/shared/app_chat_icons.dart';
import 'package:ai_chat/widgets/shared/app_icon.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Picker extends Fake implements ChatAttachmentPickerService {}

/// Match rendered controls to their accessible actions, not source strings.
void _expectAction(WidgetTester tester, AppChatIcon action,
    {String? tooltip, bool interactive = true}) {
  final target = find.byTooltip(tooltip ?? action.label);
  expect(target, findsOneWidget, reason: action.name);
  final icon = find.descendant(of: target, matching: find.byIcon(action.icon));
  expect(icon, findsOneWidget, reason: action.name);
  expect(tester.widget<Icon>(icon).size, closeTo(action.opticalSize, 0.01),
      reason: action.name);
  if (interactive) {
    expect(tester.getSize(target).shortestSide, greaterThanOrEqualTo(44),
        reason: action.name);
  }
}

void main() {
  test('chat catalog has one distinct symbol, name and optical size per action',
      () {
    final icons = <IconData>{};
    final labels = <String>{};
    for (final action in AppChatIcon.values) {
      expect(icons.add(action.icon), isTrue, reason: action.name);
      expect(action.label.trim(), isNotEmpty);
      expect(labels.add(action.label), isTrue, reason: action.name);
      expect(action.icon.fontFamily, LucideIcons.plus.fontFamily,
          reason: action.name);
      expect(action.icon.fontPackage, LucideIcons.plus.fontPackage,
          reason: action.name);
      expect(
          action.size,
          action == AppChatIcon.model
              ? equals(AppIconSize.xs)
              : inInclusiveRange(AppIconSize.sm, AppIconSize.md));
    }
    expect({
      for (final action in AppChatIcon.values)
        if (action.sfSymbol != null || action.sfSize != null)
          action: (action.sfSymbol, action.sfSize),
    }, {
      AppChatIcon.menu: ('line.3.horizontal', 16.0),
      AppChatIcon.newChat: ('square.and.pencil', 16.0),
      AppChatIcon.assistantSettings: ('slider.horizontal.3', 16.0),
      AppChatIcon.assistantTasks: ('checklist', 16.0),
      AppChatIcon.model: ('chevron.down', 10.0),
      AppChatIcon.conversationFiles: ('folder', 16.0),
      AppChatIcon.latest: ('arrow.down', 16.0),
    });
  });

  testWidgets('navigation and answer footer use the shared action glyphs',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    final repository = AppSettingsRepository(
        await SharedPreferences.getInstance(),
        localDefaultsLoader: () async => null);
    await tester.pumpWidget(ProviderScope(
      overrides: [appSettingsRepositoryProvider.overrideWithValue(repository)],
      child: MaterialApp(
        theme: AppTheme.light(),
        home: Scaffold(
            body: Consumer(
                builder: (context, ref, _) => Column(children: [
                      ChatTopNavigation(
                        scrollController: ref.watch(scrollControllerProvider),
                        onMenuPressed: () {},
                        onNewChatPressed: () {},
                      ),
                      FinalResponseBlock(
                          title: '', text: '回答', onQuote: (_) {}),
                    ]))),
      ),
    ));
    await tester.pumpAndSettle();
    for (final action in [
      AppChatIcon.menu,
      AppChatIcon.model,
      AppChatIcon.newChat,
      AppChatIcon.copy,
      AppChatIcon.quote,
      AppChatIcon.read,
    ]) {
      _expectAction(tester, action);
    }
  });

  testWidgets('composer separates send, stop, pending count and queue controls',
      (tester) async {
    final scope = ProviderContainer(overrides: [
      chatAttachmentPickerServiceProvider.overrideWithValue(_Picker()),
      voiceInputControllerProvider.overrideWithValue(null),
      pendingDecisionCountProvider.overrideWithValue(3),
    ]);
    addTearDown(scope.dispose);
    scope
        .read(appBootstrapStateNotifierProvider.notifier)
        .update(const AppBootstrapState<Object?>.ready(null));
    scope.read(currentGroupProvider.notifier).state =
        ChatGroup(id: 1, title: '测试');
    await tester.pumpWidget(UncontrolledProviderScope(
      container: scope,
      child: MaterialApp(
          theme: AppTheme.dark(), home: const Scaffold(body: ChatInput())),
    ));
    await tester.pumpAndSettle();
    _expectAction(tester, AppChatIcon.attach);
    _expectAction(tester, AppChatIcon.pending, tooltip: '待处理 3 项');
    scope
        .read(selectedChatSendNotifierProvider)
        .setPhase(ChatSendPhase.streamingResponse);
    scope.read(followUpDispatchQueueProvider(1)).enqueue(
          groupId: 1,
          request: const SendMessageRequest(
              text: '继续', dispatchMode: SendMessageDispatchMode.queue),
        );
    await tester.pumpAndSettle();
    _expectAction(tester, AppChatIcon.queued, interactive: false);
    _expectAction(tester, AppChatIcon.promote);
    _expectAction(tester, AppChatIcon.undo);
    _expectAction(tester, AppChatIcon.stop);
    await tester.enterText(
        find.byKey(const ValueKey('chat-input-field')), '补充');
    await tester.pumpAndSettle();
    _expectAction(tester, AppChatIcon.send);
    expect(find.byIcon(AppChatIcon.stop.icon), findsNothing);
  });

  testWidgets('one microphone changes glyph during reduced-motion dictation',
      (tester) async {
    final level = ValueNotifier<double>(0);
    addTearDown(level.dispose);
    for (final phase in [SpeechInputPhase.idle, SpeechInputPhase.listening]) {
      await tester.pumpWidget(MaterialApp(
        theme: AppTheme.light(),
        home: Scaffold(
            body: MediaQuery(
          data: const MediaQueryData(disableAnimations: true),
          child: Center(
              child: ComposerVoiceButton(
            phase: phase,
            level: level,
            quiet: false,
            onPressed: () {},
          )),
        )),
      ));
      await tester.pumpAndSettle();
      _expectAction(
          tester,
          phase == SpeechInputPhase.idle
              ? AppChatIcon.mic
              : AppChatIcon.waveform);
    }
  });
}

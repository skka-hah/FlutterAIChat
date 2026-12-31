import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:ai_chat/controllers/voice_input_controller.dart';
import 'package:ai_chat/bootstrap/bootstrap_startup_probe.dart';
import 'package:ai_chat/controllers/composer_text_editing_controller.dart';
import 'package:ai_chat/models/composer/composer_node.dart';
import 'package:ai_chat/models/chat/chat_attachment.dart';
import 'package:ai_chat/models/chat_group.dart';
import 'package:ai_chat/models/chat/send_message_request.dart';
import 'package:ai_chat/models/chat_message.dart';
import 'package:ai_chat/models/chat_turn.dart';
import 'package:ai_chat/models/interaction/ask_user_question_response.dart';
import 'package:ai_chat/models/llm/llm_provider_config.dart';
import 'package:ai_chat/models/llm/llm_provider_model.dart';
import 'package:ai_chat/models/llm/model_capability_override.dart';
import 'package:ai_chat/models/llm/model_features.dart';
import 'package:ai_chat/models/session/session_runtime_config.dart';
import 'package:ai_chat/models/skill/skill_catalog_entry.dart';
import 'package:ai_chat/models/speech/speech_input_config.dart';
import 'package:ai_chat/models/session/context_window_segment.dart';
import 'package:ai_chat/models/session/context_window_snapshot.dart';
import 'package:ai_chat/bootstrap/app_bootstrap_state.dart';
import 'package:ai_chat/providers/chat_providers.dart';
import 'package:ai_chat/providers/pending_decision_providers.dart';
import 'package:ai_chat/repositories/app_settings_repository.dart';
import 'package:ai_chat/repositories/llm_local_defaults.dart';
import 'package:ai_chat/services/agent_run_manager.dart';
import 'package:ai_chat/services/follow_up_dispatch_queue.dart';
import 'package:ai_chat/services/session_runtime_config_service.dart';
import 'package:ai_chat/services/attachments/chat_attachment_picker_service.dart';
import 'package:ai_chat/services/attachments/chat_attachment_storage_service.dart';
import 'package:ai_chat/services/attachments/image_picker_chat_attachment_picker_service.dart';
import 'package:ai_chat/services/attachments/mobile_input.dart';
import 'package:ai_chat/services/audio/audio_capture_service.dart';
import 'package:ai_chat/services/speech/speech_to_text_service.dart';
import 'package:ai_chat/services/session_context_service.dart';
import 'package:ai_chat/theme/app_theme_spec.dart';
import 'package:ai_chat/theme/app_theme.dart';
import 'package:ai_chat/widgets/animations/action_mark.dart';
import 'package:ai_chat/widgets/chat_input.dart';
import 'package:ai_chat/widgets/shared/app_animated_icon.dart';
import 'package:ai_chat/widgets/shared/app_chat_icons.dart';
import 'package:ai_chat/widgets/shared/app_menu.dart';
import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart'
    show LogicalKeyboardKey, MethodCall, MethodChannel, StandardMethodCodec;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:photo_manager/photo_manager.dart' show PermissionState;
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  testWidgets('chat input shows compact reply tray when idle', (
    tester,
  ) async {
    final container = ProviderContainer();
    addTearDown(container.dispose);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: AppTheme.light(),
          home: const Scaffold(body: ChatInput()),
        ),
      ),
    );

    expect(find.byKey(const ValueKey('chat-input-dock')), findsOneWidget);
    expect(find.byKey(const ValueKey('chat-input-panel')), findsOneWidget);
    expect(find.byKey(const ValueKey('chat-input-bottom-bar')), findsOneWidget);
    expect(find.text('Balanced · 可追溯输出'), findsNothing);
    expect(find.text('深度'), findsNothing);
    expect(find.text('简洁'), findsNothing);
    expect(find.byKey(const ValueKey('chat-input-idle-note')), findsNothing);
    expect(find.byIcon(AppChatIcon.send.icon), findsNothing);

    final textField = tester
        .widget<TextField>(find.byKey(const ValueKey('chat-input-field')));
    expect(textField.minLines, 1);
    expect(textField.maxLines, 4);
    expect(textField.textAlignVertical, TextAlignVertical.center);
    expect(find.byKey(const ValueKey('chat-input-voice-button')), findsNothing);

    final composerShell = tester.widget<Container>(
      find.byKey(const ValueKey('chat-input-composer-shell')),
    );
    expect(composerShell.decoration, isNull);

    final dock = tester.widget<DecoratedBox>(
      find.byKey(const ValueKey('chat-input-dock')),
    );
    final decoration = dock.decoration as BoxDecoration;
    expect(decoration.color, AppTheme.light().extension<AppThemeSpec>()!.paper);
    expect(decoration.boxShadow, isNotEmpty);
    expect(tester.getSize(find.byKey(const ValueKey('chat-input-dock'))).height,
        lessThanOrEqualTo(58));
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('chat-input-dock')),
        matching: find.byType(BackdropFilter),
      ),
      findsNothing,
    );
  });

  testWidgets('chat input stays editable but disables send while booting',
      (tester) async {
    final startupEvents = <String>[];
    final startupProbe = BootstrapStartupProbe(
      emit: ({required name, required elapsedMsSinceStart, Object? error}) {
        startupEvents.add(name);
      },
    )..attachLogger();
    final container = ProviderContainer(
      overrides: [
        appBootstrapStateProvider.overrideWithValue(
          const AppBootstrapState<Object?>.booting(),
        ),
        bootstrapStartupProbeProvider.overrideWithValue(startupProbe),
      ],
    );
    addTearDown(container.dispose);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: AppTheme.light(),
          home: const Scaffold(body: ChatInput()),
        ),
      ),
    );

    final textField = tester.widget<TextField>(
      find.byKey(const ValueKey('chat-input-field')),
    );
    expect(textField.enabled, isTrue);
    await tester.enterText(find.byType(TextField), '启动时也能编辑');
    await tester.pump();
    expect(
      tester
          .widget<FilledButton>(
            find.byKey(const ValueKey('chat-input-send-button')),
          )
          .onPressed,
      isNull,
    );
    expect(
      startupEvents.where((event) => event == 'bootstrap.composer_editable'),
      hasLength(1),
    );

    await tester.pump();
    expect(
      startupEvents.where((event) => event == 'bootstrap.composer_editable'),
      hasLength(1),
    );
  });

  testWidgets('chat input dock exposes a unified focus surface',
      (tester) async {
    final container = ProviderContainer();
    addTearDown(container.dispose);
    final focusNode = container.read(focusNodeProvider);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: AppTheme.light(),
          home: const Scaffold(body: ChatInput()),
        ),
      ),
    );

    expect(focusNode.hasFocus, isFalse);
    final focusSurface = find.byKey(const ValueKey('chat-input-focus-surface'));
    expect(focusSurface, findsOneWidget);

    await tester.tapAt(tester.getRect(focusSurface).center);
    await tester.pump();

    expect(focusNode.hasFocus, isTrue);
  });

  testWidgets(
      'chat input shows voice button when voice input controller is available',
      (
    tester,
  ) async {
    final harness = _VoiceControllerHarness.create();
    final container = ProviderContainer(
      overrides: [
        textControllerProvider.overrideWithValue(
          harness.controller.textController,
        ),
        voiceInputControllerProvider.overrideWithValue(
          harness.controller,
        ),
      ],
    );
    addTearDown(() async {
      container.dispose();
      harness.controller.dispose();
      await harness.controller.close();
    });

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: AppTheme.light(),
          home: const Scaffold(body: ChatInput()),
        ),
      ),
    );

    expect(
        find.byKey(const ValueKey('chat-input-voice-button')), findsOneWidget);
  });

  testWidgets(
      'startup exposes one microphone with no recording or duplicate model',
      (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    SharedPreferences.setMockInitialValues({});
    final repository = AppSettingsRepository(
      await SharedPreferences.getInstance(),
      localDefaultsLoader: () async => const LlmLocalDefaults(
        speechInput: SpeechInputConfig(
          enabled: true,
          provider: 'aliyun',
          endpoint: 'wss://speech.example/ws',
          apiKey: 'test',
          sampleRate: 16000,
          languageHints: ['zh'],
        ),
      ),
    );
    final speech = _FakeSpeechToTextService();
    final frames = StreamController<Uint8List>(onCancel: () async {});
    addTearDown(() => unawaited(frames.close()));
    final audio = _FakeAudioCaptureService()..audioFrames = frames.stream;
    final scope = ProviderContainer(overrides: [
      appSettingsRepositoryProvider.overrideWithValue(repository),
      chatAttachmentPickerServiceProvider
          .overrideWithValue(_FakeAttachmentPickerService(attachments: [])),
      contextWindowSnapshotProvider
          .overrideWith((_) async => _contextSnapshot(.54)),
      speechToTextServiceProvider.overrideWithValue(speech),
      audioCaptureServiceProvider.overrideWithValue(audio),
    ]);
    addTearDown(scope.dispose);
    final bootstrap = scope.read(appBootstrapStateNotifierProvider.notifier);
    bootstrap.update(const AppBootstrapState<Object?>.booting());
    await tester.pumpWidget(UncontrolledProviderScope(
      container: scope,
      child: MaterialApp(
        theme: AppTheme.light(),
        home: const Scaffold(
          body: ChatInput(),
        ),
      ),
    ));
    await tester.pumpAndSettle();
    expect(find.byTooltip('开始听写'), findsNothing);
    expect(find.byTooltip('连续语音对话'), findsNothing);

    bootstrap.update(const AppBootstrapState<Object?>.ready(null));
    await tester.pumpAndSettle();
    expect(find.byTooltip('开始听写'), findsOneWidget);
    expect(find.byTooltip('连续语音对话'), findsNothing);
    expect(speech.startCallCount, 0);
    expect(find.text('听写'), findsNothing);
    expect(find.text('语音对话'), findsNothing);
    final mic = find.byKey(const ValueKey('chat-input-voice-button'));
    expect(tester.getRect(mic).height, greaterThanOrEqualTo(44));
    expect(find.byIcon(AppChatIcon.mic.icon), findsOneWidget);
    expect(find.byKey(const ValueKey('chat-input-model-chip')), findsNothing);
    expect(find.text('54%'), findsNothing);
    tester.view.physicalSize = const Size(320, 640);
    await tester.pumpAndSettle();
    expect(find.text('对话'), findsNothing);

    expect(tester.takeException(), isNull);

    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await tester.pumpAndSettle();
    expect(tester.getRect(mic).width, greaterThanOrEqualTo(44));
    expect(tester.takeException(), isNull);
    tester.platformDispatcher.clearTextScaleFactorTestValue();
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('开始听写'));
    await tester.pumpAndSettle();
    expect(speech.startCallCount, 1);
    expect(find.byTooltip('停止听写'), findsOneWidget);
    expect(find.byIcon(AppChatIcon.stop.icon), findsNothing);
    expect(find.byTooltip('连续语音对话'), findsNothing);
    speech.emitFinal('测试听写');
    await tester.pump();
    await tester.tap(find.byTooltip('停止听写'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 1));
    await tester.pump();
    expect(speech.finishCallCount, 1);
    expect(find.byTooltip('开始听写'), findsOneWidget);
    expect(scope.read(textControllerProvider).text, '测试听写');
    expect(find.byTooltip('连续语音对话'), findsNothing);
  });

  for (final confirmed in [true, false]) {
    testWidgets(
        'one mic waits for final words before explicit send (confirmed=$confirmed)',
        (tester) async {
      final speech = _FakeSpeechToTextService();
      final end = Completer<void>();
      speech.transcript = end.future;
      final frames = StreamController<Uint8List>(onCancel: () async {});
      late _RecordingCompactChatController recorder;
      final scope = ProviderContainer(overrides: [
        speechInputConfigProvider
            .overrideWith((_) async => const SpeechInputConfig.apple()),
        speechToTextServiceProvider.overrideWithValue(speech),
        audioCaptureServiceProvider.overrideWithValue(
            _FakeAudioCaptureService()..audioFrames = frames.stream),
        chatControllerProvider.overrideWith(
            (ref) => recorder = _RecordingCompactChatController(ref)),
      ]);
      addTearDown(scope.dispose);
      addTearDown(() => unawaited(frames.close()));
      await tester.pumpWidget(UncontrolledProviderScope(
          container: scope,
          child: MaterialApp(
              theme: AppTheme.light(),
              home: const Scaffold(body: ChatInput()))));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('开始听写'));
      await tester.pumpAndSettle();
      speech.emitPartial('去书店');
      await tester.pump();
      await tester.pump(const Duration(seconds: 6));
      expect(speech.finishCallCount, 0);
      expect(recorder.sentRequests, isEmpty);
      expect(find.text('去书店'), findsOneWidget);
      final send = find.byKey(const ValueKey('chat-input-send-button'));
      await tester.tap(send);
      await tester.pump();
      expect(speech.finishCallCount, 1);
      await tester.tap(send);
      expect(recorder.sentRequests, isEmpty);
      if (confirmed) speech.emitFinal('去书店看看');
      end.complete();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 1));
      await tester.pumpAndSettle();
      if (confirmed) {
        expect(recorder.sentRequests.single.text, '去书店看看');
        expect(scope.read(textControllerProvider).text, isEmpty);
      } else {
        expect(recorder.sentRequests, isEmpty);
        expect(scope.read(textControllerProvider).text, '去书店');
      }
    });
  }

  testWidgets(
      'tapping the transcript stops dictation without losing an edit to late finals',
      (tester) async {
    final harness = _VoiceControllerHarness.create();
    final container = ProviderContainer(
      overrides: [
        textControllerProvider.overrideWithValue(
          harness.controller.textController,
        ),
        voiceInputControllerProvider.overrideWithValue(
          harness.controller,
        ),
      ],
    );
    addTearDown(() async {
      container.dispose();
      harness.controller.dispose();
      await harness.controller.close();
    });

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: AppTheme.light(),
          home: const Scaffold(body: ChatInput()),
        ),
      ),
    );

    await tester.tap(find.byKey(const ValueKey('chat-input-voice-button')));
    await tester.pumpAndSettle();

    expect(harness.speech.startCallCount, 1);
    harness.speech.emitPartial('书店');
    await tester.pumpAndSettle();
    await tester.tap(find.byType(TextField));
    await tester.pump();
    expect(harness.controller.state.isListening, isFalse);
    await tester.enterText(find.byType(TextField), '二手书店');
    harness.speech.emitFinal('迟到的末句');
    await tester.pump();
    expect(harness.controller.textController.text, '二手书店');
    expect(
      tester
          .widget<TextField>(find.byKey(const ValueKey('chat-input-field')))
          .enabled,
      isTrue,
    );
  });

  testWidgets(
      'opening decisions ends capture, arriving questions keep it active',
      (tester) async {
    final harness = _VoiceControllerHarness.create();
    final frames = StreamController<Uint8List>(onCancel: () async {});
    harness.audio.audioFrames = frames.stream;
    final editor = harness.controller.textController
      ..text = '改成三点出发'
      ..selection = const TextSelection(baseOffset: 2, extentOffset: 4);
    final container = ProviderContainer(overrides: [
      textControllerProvider.overrideWithValue(editor),
      voiceInputControllerProvider.overrideWithValue(harness.controller),
      pendingDecisionCountProvider.overrideWithValue(2),
    ]);
    addTearDown(() async {
      container.dispose();
      harness.controller.dispose();
      await harness.controller.close();
      await frames.close();
    });
    await tester.pumpWidget(UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        theme: AppTheme.light(),
        home: const Scaffold(body: ChatInput()),
      ),
    ));
    final send = find.byKey(const ValueKey('chat-input-send-button'));
    expect(tester.widget<FilledButton>(send).onPressed, isNotNull);
    await harness.controller.pressStart();
    harness.speech.emitPartial('五点');
    await tester.pump();
    expect(tester.widget<FilledButton>(send).onPressed, isNotNull);
    expect(harness.controller.state.isListening, isTrue);
    await tester.tap(find.byKey(const ValueKey('pending-decision-button')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 20));
    expect(harness.speech.finishCallCount, 1);
    expect(harness.controller.state.isSessionActive, isFalse);
    expect(editor.text, '改成五点出发');
  });

  testWidgets('backgrounding stops dictation and preserves the visible draft',
      (tester) async {
    final harness = _VoiceControllerHarness.create();
    final frames = StreamController<Uint8List>(onCancel: () async {});
    harness.audio.audioFrames = frames.stream;
    final editor = harness.controller.textController
      ..text = '改成三点出发'
      ..selection = const TextSelection(baseOffset: 2, extentOffset: 4);
    final container = ProviderContainer(overrides: [
      textControllerProvider.overrideWithValue(editor),
      voiceInputControllerProvider.overrideWithValue(harness.controller),
    ]);
    addTearDown(() async {
      container.dispose();
      harness.controller.dispose();
      await harness.controller.close();
      await frames.close();
    });
    await tester.pumpWidget(UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        theme: AppTheme.light(),
        home: const Scaffold(body: ChatInput()),
      ),
    ));
    final send = find.byKey(const ValueKey('chat-input-send-button'));
    expect(tester.widget<FilledButton>(send).onPressed, isNotNull);
    await harness.controller.pressStart();
    harness.speech.emitPartial('五点');
    await tester.pump();
    expect(tester.widget<FilledButton>(send).onPressed, isNotNull);
    for (final state in const [
      AppLifecycleState.inactive,
      AppLifecycleState.hidden,
      AppLifecycleState.paused,
      AppLifecycleState.hidden,
      AppLifecycleState.inactive,
      AppLifecycleState.resumed,
    ]) {
      tester.binding.handleAppLifecycleStateChanged(state);
      await tester.pump();
    }
    await tester.pump(const Duration(milliseconds: 1));
    await tester.pump();
    expect(harness.speech.finishCallCount, 1);
    expect(harness.controller.state.isSessionActive, isFalse);
    expect(tester.widget<FilledButton>(send).onPressed, isNotNull);
    expect(editor.text, '改成五点出发');
    expect(container.read(composerDocumentControllerProvider).exportPlainText(),
        editor.text);
    expect(find.text('已保留听写草稿，请核对后再发送'), findsOneWidget);
  });

  testWidgets('chat input updates the shared text field while listening', (
    tester,
  ) async {
    final harness = _VoiceControllerHarness.create();
    final container = ProviderContainer(
      overrides: [
        textControllerProvider.overrideWithValue(
          harness.controller.textController,
        ),
        voiceInputControllerProvider.overrideWithValue(
          harness.controller,
        ),
      ],
    );
    addTearDown(() async {
      container.dispose();
      harness.controller.dispose();
      await harness.controller.close();
    });

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: AppTheme.light(),
          home: const Scaffold(body: ChatInput()),
        ),
      ),
    );
    await harness.controller.pressStart();
    harness.speech.emitPartial('明天上午十点');
    await tester.pump();

    final textField = tester.widget<TextField>(
      find.byKey(const ValueKey('chat-input-field')),
    );
    expect(textField.controller!.text, '明天上午十点');
    expect(find.byKey(const ValueKey('chat-input-voice-draft')), findsNothing);
  });

  testWidgets('chat input underlines the active speech draft range inline', (
    tester,
  ) async {
    final harness = _VoiceControllerHarness.create();
    final textController = ComposerTextEditingController();
    final container = ProviderContainer(
      overrides: [
        textControllerProvider.overrideWithValue(textController),
        voiceInputControllerProvider.overrideWithValue(
          harness.controller,
        ),
      ],
    );
    addTearDown(() async {
      container.dispose();
      textController.dispose();
      harness.controller.dispose();
      await harness.controller.close();
    });

    textController.text = '帮我安排一下今天';
    textController.selection = const TextSelection.collapsed(offset: 6);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: AppTheme.light(),
          home: const Scaffold(body: ChatInput()),
        ),
      ),
    );

    await harness.controller.pressStart();
    harness.speech.emitPartial('明天下午三点');
    await tester.pump();

    final widget = tester.widget<TextField>(
      find.byKey(const ValueKey('chat-input-field')),
    );
    final controller = widget.controller! as ComposerTextEditingController;
    final voiceState = harness.controller.state;
    late TextSpan span;
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) {
            span = controller.buildTextSpan(
              context: context,
              style: widget.style,
              withComposing: false,
            );
            return const SizedBox.shrink();
          },
        ),
      ),
    );

    expect(span.children, isNotNull);
    final underlinedSpans = span.children!
        .whereType<TextSpan>()
        .where((item) => item.style?.decoration == TextDecoration.underline)
        .toList(growable: false);
    expect(underlinedSpans, hasLength(1));
    expect(voiceState.draftRangeStart, isNotNull);
    expect(voiceState.draftRangeEnd, isNotNull);
    final expectedDraft = controller.text.substring(
      voiceState.draftRangeStart!,
      voiceState.draftRangeEnd!,
    );
    expect(underlinedSpans.single.text, expectedDraft);
  });

  testWidgets('chat input syncs active speech node into composer document',
      (tester) async {
    final harness = _VoiceControllerHarness.create();
    final textController = ComposerTextEditingController()..text = '帮我安排一下今天';
    textController.selection = const TextSelection.collapsed(offset: 6);
    final container = ProviderContainer(
      overrides: [
        textControllerProvider.overrideWithValue(textController),
        voiceInputControllerProvider.overrideWithValue(
          harness.controller,
        ),
      ],
    );
    addTearDown(() async {
      container.dispose();
      textController.dispose();
      harness.controller.dispose();
      await harness.controller.close();
    });

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: AppTheme.light(),
          home: const Scaffold(body: ChatInput()),
        ),
      ),
    );

    await harness.controller.pressStart();
    harness.speech.emitPartial('明天下午三点');
    await tester.pump();

    final duringSpeech = container.read(composerDocumentControllerProvider);
    expect(duringSpeech.nodes.whereType<SpeechComposerNode>(), hasLength(1));
    expect(duringSpeech.plainText, '帮我安排一下今天');
  });

  testWidgets('chat input promotes selected slash command into a command chip',
      (tester) async {
    final container = ProviderContainer();
    addTearDown(container.dispose);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: AppTheme.light(),
          home: const Scaffold(body: ChatInput()),
        ),
      ),
    );
    await tester.pump();

    await tester.tap(find.byKey(const ValueKey('chat-input-field')));
    await tester.pump();
    await tester.enterText(
      find.byKey(const ValueKey('chat-input-field')),
      '/comp',
    );
    await tester.pump();
    await tester.pump();

    await tester.tap(find.text('/compact'));
    await tester.pump();

    expect(find.byKey(const ValueKey('chat-input-command-chip-/compact')),
        findsOneWidget);
    final textField = tester.widget<TextField>(
      find.byKey(const ValueKey('chat-input-field')),
    );
    expect(textField.controller?.text, isEmpty);
  });

  testWidgets('voice input only animates while connecting and finalizing', (
    tester,
  ) async {
    final harness = _VoiceControllerHarness.create();
    final container = ProviderContainer(
      overrides: [
        textControllerProvider.overrideWithValue(
          harness.controller.textController,
        ),
        voiceInputControllerProvider.overrideWithValue(
          harness.controller,
        ),
      ],
    );
    addTearDown(() async {
      container.dispose();
      harness.controller.dispose();
      await harness.controller.close();
    });

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: AppTheme.light(),
          home: const Scaffold(body: ChatInput()),
        ),
      ),
    );

    final permission = Completer<bool>();
    final connection = Completer<void>();
    final transcript = Completer<void>();
    harness.audio.permission = permission.future;
    // Keep the microphone stream open until releaseStop cancels it. An
    // already-closed stream can resume outside the widget test clock.
    final frames = StreamController<Uint8List>(onCancel: () async {});
    harness.audio.audioFrames = frames.stream;
    harness.speech.connection = connection.future;
    harness.speech.transcript = transcript.future;
    final status = find.byKey(const ValueKey('chat-input-voice-status'));
    final mark = find.descendant(of: status, matching: find.byType(ActionMark));

    final starting = harness.controller.pressStart();
    await tester.pump();
    expect(find.text('等待麦克风授权'), findsOneWidget);
    expect(mark, findsNothing);
    permission.complete(true);
    await tester.pump();
    await tester.pump();
    expect(find.text('正在连接'), findsOneWidget);
    expect(tester.widget<ActionMark>(mark).running, isTrue);

    connection.complete();
    await tester.pump();
    await starting;
    await tester.pump();

    expect(find.text('正在聆听'), findsOneWidget);
    expect(mark, findsNothing);

    final colors = Theme.of(
      tester.element(find.byType(ChatInput)),
    ).extension<AppThemeSpec>()!;
    final micContainer = tester.widget<Container>(
      find.byKey(const ValueKey('chat-input-voice-button-shell')),
    );
    final micDecoration = micContainer.decoration! as BoxDecoration;
    expect(micDecoration.color, colors.workflowRunning.withValues(alpha: 0.10));

    final stopping = harness.controller.releaseStop();
    await tester.pump();
    expect(find.text('正在整理文字'), findsOneWidget);
    expect(tester.widget<ActionMark>(mark).glyph, ActionGlyph.writing);
    expect(harness.speech.finishCallCount, 1);
    transcript.complete();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 1));
    expect(harness.controller.state.isSessionActive, isFalse);
    await stopping;
    unawaited(frames.close());
    expect(status, findsNothing);
  });

  testWidgets(
      'chat input does not show pending label while awaiting confirmation', (
    tester,
  ) async {
    final container = ProviderContainer(
      overrides: [
        chatSendStateForGroupProvider.overrideWith(
          (ref, groupId) => ChatSendStateNotifier()
            ..update(
              phase: ChatSendPhase.awaitingConfirmation,
              isGenerating: false,
            ),
        ),
      ],
    );
    addTearDown(container.dispose);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: AppTheme.light(),
          home: const Scaffold(body: ChatInput()),
        ),
      ),
    );

    expect(find.text('等待工具确认'), findsNothing);
  });

  testWidgets('chat input does not show planner hint while preparing',
      (tester) async {
    final container = ProviderContainer(
      overrides: [
        chatSendStateForGroupProvider.overrideWith(
          (ref, groupId) => ChatSendStateNotifier()
            ..update(
              phase: ChatSendPhase.preparing,
              isGenerating: false,
            ),
        ),
      ],
    );
    addTearDown(container.dispose);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: AppTheme.light(),
          home: const Scaffold(body: ChatInput()),
        ),
      ),
    );

    expect(find.text('正在规划下一步'), findsNothing);
  });

  testWidgets('chat input shows stop icon and cancels while preparing', (
    tester,
  ) async {
    var cancelCount = 0;
    final container = ProviderContainer(
      overrides: [
        chatSendStateForGroupProvider.overrideWith(
          (ref, groupId) => ChatSendStateNotifier()
            ..update(
              phase: ChatSendPhase.preparing,
              isGenerating: false,
            ),
        ),
        chatControllerProvider.overrideWith(
          (ref) => _SpyChatController(ref, onCancel: () => cancelCount += 1),
        ),
      ],
    );
    addTearDown(container.dispose);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: AppTheme.light(),
          home: const Scaffold(body: ChatInput()),
        ),
      ),
    );

    expect(find.byIcon(AppChatIcon.stop.icon), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsNothing);

    await tester.tap(find.byType(FilledButton));
    expect(cancelCount, 1);
  });

  testWidgets('chat input does not show tool running helper text',
      (tester) async {
    final container = ProviderContainer(
      overrides: [
        chatSendStateForGroupProvider.overrideWith(
          (ref, groupId) => ChatSendStateNotifier()
            ..update(
              phase: ChatSendPhase.executingTool,
              isGenerating: false,
            ),
        ),
      ],
    );
    addTearDown(container.dispose);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: AppTheme.light(),
          home: const Scaffold(body: ChatInput()),
        ),
      ),
    );

    expect(find.text('工具执行中'), findsNothing);
  });

  testWidgets('chat input shows stop icon and cancels while executing tool', (
    tester,
  ) async {
    var cancelCount = 0;
    final container = ProviderContainer(
      overrides: [
        chatSendStateForGroupProvider.overrideWith(
          (ref, groupId) => ChatSendStateNotifier()
            ..update(
              phase: ChatSendPhase.executingTool,
              isGenerating: false,
            ),
        ),
        chatControllerProvider.overrideWith(
          (ref) => _SpyChatController(ref, onCancel: () => cancelCount += 1),
        ),
      ],
    );
    addTearDown(container.dispose);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: AppTheme.light(),
          home: const Scaffold(body: ChatInput()),
        ),
      ),
    );

    expect(find.byIcon(AppChatIcon.stop.icon), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsNothing);

    await tester.tap(find.byType(FilledButton));
    expect(cancelCount, 1);
  });

  testWidgets('chat input shows stop icon instead of spinner while streaming', (
    tester,
  ) async {
    var cancelCount = 0;
    final container = ProviderContainer(
      overrides: [
        chatSendStateForGroupProvider.overrideWith(
          (ref, groupId) => ChatSendStateNotifier()
            ..update(
              phase: ChatSendPhase.streamingResponse,
              isGenerating: true,
            ),
        ),
        chatControllerProvider.overrideWith(
          (ref) => _SpyChatController(ref, onCancel: () => cancelCount += 1),
        ),
      ],
    );
    addTearDown(container.dispose);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: AppTheme.light(),
          home: const Scaffold(body: ChatInput()),
        ),
      ),
    );

    expect(find.byIcon(AppChatIcon.stop.icon), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsNothing);

    await tester.tap(find.byType(FilledButton));
    expect(cancelCount, 1);
  });

  group('local input while the owning turn is running', () {
    final field = find.byKey(const ValueKey('chat-input-field'));
    final send = find.byKey(const ValueKey('chat-input-send-button'));
    const groupId = 42;
    late ProviderContainer scope;
    late AgentRun run;
    late FollowUpDispatchQueue queue;
    late Completer<AgentRunOutcome> finish;

    Future<void> pumpBusyInput(WidgetTester tester, ChatSendPhase phase) async {
      scope = ProviderContainer();
      addTearDown(scope.dispose);
      scope.read(currentGroupProvider.notifier).state =
          ChatGroup(id: groupId, title: '本地长任务');
      queue = scope.read(followUpDispatchQueueProvider(groupId));
      // Hold just the active work. Send, backend dispatch, cancellation and
      // queue ownership all use the production providers.
      finish = Completer<AgentRunOutcome>();
      run = scope.read(agentRunManagerProvider).start(
            groupId: groupId,
            execute: (owner) {
              owner.bindTurn(91);
              scope.read(selectedChatSendNotifierProvider).update(
                    phase: phase,
                    isGenerating: phase == ChatSendPhase.streamingResponse,
                  );
              return finish.future;
            },
          )!;
      addTearDown(() {
        if (!finish.isCompleted) finish.complete(AgentRunOutcome.completed);
      });
      await tester.pumpWidget(UncontrolledProviderScope(
        container: scope,
        child: MaterialApp(
          theme: AppTheme.light(),
          home: const Scaffold(body: ChatInput()),
        ),
      ));
      await tester.pumpAndSettle();
      await tester.pump(const Duration(minutes: 2));
      expect(run.phase, AgentRunPhase.running);
      expect(scope.read(sendPhaseProvider), phase);
      expect(scope.read(followUpModeProvider), SendMessageDispatchMode.queue);
    }

    for (final phase in [
      ChatSendPhase.streamingResponse,
      ChatSendPhase.executingTool,
    ]) {
      testWidgets(
          'tap, keyboard, promotion and one-time steer during ${phase.name}',
          (tester) async {
        await pumpBusyInput(tester, phase);
        await tester.enterText(field, '保留到下一轮');
        await tester.pumpAndSettle();
        await tester.tap(send);
        await tester.pumpAndSettle();
        final first = queue.entriesForGroup(groupId).single;
        expect(first.request.text, '保留到下一轮');
        expect(first.stage, FollowUpStage.queued);

        await tester.enterText(field, '优先核对');
        await tester.pumpAndSettle();
        await tester.testTextInput.receiveAction(TextInputAction.newline);
        await tester.pump();
        expect(queue.entriesForGroup(groupId), [first]);
        expect(scope.read(textControllerProvider).text, '优先核对');
        await tester.testTextInput.receiveAction(TextInputAction.send);
        await tester.pumpAndSettle();
        final second = queue.entriesForGroup(groupId).last;
        expect(second.request.text, '优先核对');
        expect(second.stage, FollowUpStage.queued);
        expect(scope.read(textControllerProvider).text, isEmpty);

        await tester.enterText(field, '先看第二段');
        await tester.pumpAndSettle();
        await tester.tap(find.byTooltip('立即引导').last);
        await tester.pumpAndSettle();
        expect(second.stage, FollowUpStage.waiting);
        expect(scope.read(textControllerProvider).text, '先看第二段');
        await tester.tap(find.byTooltip('更多操作'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('这次立即引导'));
        await tester.pumpAndSettle();

        expect(scope.read(textControllerProvider).text, isEmpty);
        expect(scope.read(followUpModeProvider), SendMessageDispatchMode.queue);
        expect(queue.entriesForGroup(groupId).length, 3);
        final claimed = queue.takeSteerForPlanner(groupId);
        expect(claimed.map((item) => item.request.text), ['优先核对', '先看第二段']);
        expect(first.stage, FollowUpStage.queued);
        expect(run.isCancellationRequested, isFalse);
        expect(scope.read(agentRunManagerProvider).mainTurnForGroup(groupId),
            same(run));
      });
    }

    testWidgets('a confirmation arriving under the menu blocks every send path',
        (tester) async {
      await pumpBusyInput(tester, ChatSendPhase.executingTool);
      await tester.enterText(field, '仍在排队');
      await tester.pumpAndSettle();
      await tester.tap(send);
      await tester.pumpAndSettle();
      await tester.enterText(field, '需要确认');
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('更多操作'));
      await tester.pumpAndSettle();
      scope
          .read(selectedChatSendNotifierProvider)
          .setPhase(ChatSendPhase.awaitingConfirmation);
      await tester.pump();
      await tester.tap(find.text('这次立即引导'));
      await tester.pumpAndSettle();
      await tester.tap(field);
      await tester.pumpAndSettle();
      await tester.testTextInput.receiveAction(TextInputAction.send);
      await tester.pumpAndSettle();
      await tester.tap(send);
      await tester.pumpAndSettle();
      expect(queue.entriesForGroup(groupId).single.stage, FollowUpStage.queued);
      expect(find.byTooltip('立即引导'), findsNothing);
      expect(scope.read(textControllerProvider).text, '需要确认');
      expect(run.isCancellationRequested, isFalse);
    });

    testWidgets('stop during the action menu blocks both ways to steer',
        (tester) async {
      await pumpBusyInput(tester, ChatSendPhase.executingTool);
      await tester.enterText(field, '之前排队的输入');
      await tester.pumpAndSettle();
      await tester.tap(send);
      await tester.pumpAndSettle();
      await tester.enterText(field, '正在编辑的输入');
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('更多操作'));
      await tester.pumpAndSettle();
      scope.read(agentRunManagerProvider).cancel(run.runId);
      await tester.tap(find.text('这次立即引导'));
      await tester.pumpAndSettle();
      expect(find.textContaining('草稿已保留'), findsOneWidget);
      expect(scope.read(textControllerProvider).text, '正在编辑的输入');
      await tester.tap(find.byTooltip('立即引导'));
      await tester.pumpAndSettle();
      expect(queue.entriesForGroup(groupId).single.stage, FollowUpStage.queued);
      expect(queue.takeSteerForPlanner(groupId), isEmpty);
    });

    testWidgets('a slow stop does not block another conversation',
        (tester) async {
      await pumpBusyInput(tester, ChatSendPhase.executingTool);
      final manager = scope.read(agentRunManagerProvider);
      final other =
          manager.start(groupId: groupId + 1, execute: (_) => finish.future)!;
      await tester.pump();
      manager.cancel(other.runId);
      expect(other.phase, AgentRunPhase.cancelling);
      await tester.enterText(field, '仅发送到当前对话');
      await tester.pumpAndSettle();
      await tester.tap(send);
      await tester.pumpAndSettle();
      expect(queue.entriesForGroup(groupId).single.request.text, '仅发送到当前对话');
      expect(find.textContaining('正在停止'), findsNothing);
    });

    testWidgets('a slow stop keeps new text out of the retiring queue',
        (tester) async {
      await pumpBusyInput(tester, ChatSendPhase.streamingResponse);
      await tester.tap(send);
      await tester.pump(const Duration(seconds: 15));
      expect(run.phase, AgentRunPhase.cancelling);
      await tester.tap(send);
      await tester.pumpAndSettle();
      expect(find.textContaining('正在停止'), findsOneWidget);
      await tester.enterText(field, '停止后再发送');
      await tester.pumpAndSettle();
      await tester.tap(send);
      await tester.pumpAndSettle();
      expect(queue.entriesForGroup(groupId), isEmpty);
      expect(scope.read(textControllerProvider).text, '停止后再发送');
      expect(find.textContaining('草稿已保留'), findsOneWidget);
      await tester.testTextInput.receiveAction(TextInputAction.send);
      await tester.pumpAndSettle();
      expect(queue.entriesForGroup(groupId), isEmpty);
      expect(scope.read(textControllerProvider).text, '停止后再发送');
      finish.complete(AgentRunOutcome.completed);
      await tester.pump();
      expect(await run.done, AgentRunOutcome.cancelled);
      scope.read(selectedChatSendNotifierProvider).update(
            phase: ChatSendPhase.idle,
            isGenerating: false,
          );
      await tester.pumpAndSettle();
      expect(tester.widget<FilledButton>(send).onPressed, isNotNull);
      expect(scope.read(textControllerProvider).text, '停止后再发送');
      expect(queue.entriesForGroup(groupId), isEmpty);
    });
  });

  group('in-flight messages and failed drafts', () {
    final field = find.byKey(const ValueKey('chat-input-field'));
    final followUp = find.byKey(const ValueKey('chat-input-follow-up'));
    final send = find.byKey(const ValueKey('chat-input-send-button'));
    late _RecordingCompactChatController recorder;

    Future<ProviderContainer> pumpInput(
      WidgetTester tester, {
      ChatSendPhase phase = ChatSendPhase.idle,
      ChatBackendCapabilities? capabilities,
      bool remote = false,
      bool reducedMotion = false,
    }) async {
      final scope = ProviderContainer(overrides: [
        if (capabilities != null)
          chatBackendCapabilitiesProvider.overrideWithValue(capabilities),
        chatControllerProvider.overrideWith(
          (ref) => recorder = _RecordingCompactChatController(ref),
        ),
      ]);
      addTearDown(scope.dispose);
      scope.read(currentGroupProvider.notifier).state = ChatGroup(
          id: 1, title: 'A', backendId: remote ? 'dsh' : localAgentBackendId);
      scope.read(selectedChatSendNotifierProvider).setPhase(phase);
      await tester.pumpWidget(UncontrolledProviderScope(
        container: scope,
        child: MaterialApp(
          theme: reducedMotion ? AppTheme.dark() : AppTheme.light(),
          home: MediaQuery(
            data: MediaQueryData.fromView(tester.view)
                .copyWith(disableAnimations: reducedMotion),
            child: const Scaffold(body: ChatInput()),
          ),
        ),
      ));
      return scope;
    }

    testWidgets('submitting a Chinese candidate never sends or stops',
        (tester) async {
      final scope =
          await pumpInput(tester, phase: ChatSendPhase.streamingResponse);
      final text = scope.read(textControllerProvider);
      await tester.tap(field);
      await tester.pumpAndSettle();
      text.value = const TextEditingValue(
          text: 'shu',
          selection: TextSelection.collapsed(offset: 3),
          composing: TextRange(start: 0, end: 3));
      await tester.pump();
      tester.widget<TextField>(field).onSubmitted!('shu');
      await tester.pump();
      expect(recorder.sentRequests, isEmpty);
      expect(text.text, 'shu');
      expect(recorder.stops, 0);
      text.clear();
      await tester.pump();
      tester.widget<TextField>(field).onSubmitted!('');
      await tester.pump();
      expect(recorder.stops, 0);
    });

    testWidgets('double tap cannot turn a queued message into stop',
        (tester) async {
      await pumpInput(tester, phase: ChatSendPhase.streamingResponse);
      await tester.enterText(field, '发一条');
      await tester.pumpAndSettle();
      final slot =
          find.descendant(of: send, matching: find.byType(AppAnimatedIcon));
      final size = tester.getSize(send);
      final iconState = tester.state(slot);
      expect(find.byTooltip(AppChatIcon.send.label), findsOneWidget);
      await tester.tap(send);
      await tester.pump();
      expect(tester.state(slot), same(iconState));
      expect(tester.getSize(send), size);
      expect(tester.getCenter(slot), tester.getCenter(send));
      expect(find.byTooltip(AppChatIcon.stop.label), findsOneWidget);
      expect(find.byIcon(AppChatIcon.send.icon), findsNothing);
      expect(find.byIcon(AppChatIcon.stop.icon), findsOneWidget);
      await tester.tap(send);
      await tester.pump();
      expect(recorder.sentRequests.single.text, '发一条');
      expect(recorder.stops, 0);
    });

    for (final keyboard in [true, false]) {
      testWidgets(
          'dismissing the action sheet restores the prior caret and keyboard=$keyboard',
          (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = const Size(390, 844);
        tester.view.viewInsets = FakeViewPadding(bottom: keyboard ? 260 : 0);
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        addTearDown(tester.view.resetViewInsets);
        final scope =
            await pumpInput(tester, phase: ChatSendPhase.streamingResponse);
        final text = scope.read(textControllerProvider);
        await tester.enterText(field, '13');
        text.selection = const TextSelection.collapsed(offset: 1);
        await tester.pumpAndSettle();
        await tester.tap(find.byTooltip('更多操作'));
        await tester.pumpAndSettle();
        await tester.tap(find.byTooltip('关闭'));
        await tester.pumpAndSettle();
        expect(scope.read(focusNodeProvider).hasFocus, keyboard);
        expect(text.selection.extentOffset, 1);
        text.value = text.value.replaced(text.selection, '2');
        expect(text.text, '123');
        expect(recorder.sentRequests, isEmpty);
      });
    }

    testWidgets('stop from more actions leaves the existing draft intact',
        (tester) async {
      final scope = await pumpInput(tester, phase: ChatSendPhase.executingTool);
      await tester.enterText(field, '再想一下');
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('更多操作'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('停止回答，保留草稿'));
      await tester.pumpAndSettle();
      expect(recorder.stops, 1);
      expect(recorder.sentRequests, isEmpty);
      expect(scope.read(textControllerProvider).text, '再想一下');
    });

    for (final mode in SendMessageDispatchMode.values) {
      testWidgets('default ${mode.name} uses the one arrow on narrow screens',
          (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = const Size(320, 640);
        addTearDown(tester.view.resetDevicePixelRatio);
        addTearDown(tester.view.resetPhysicalSize);
        final steer = mode == SendMessageDispatchMode.steer;
        final scope = await pumpInput(tester,
            phase: steer
                ? ChatSendPhase.executingTool
                : ChatSendPhase.streamingResponse,
            reducedMotion: !steer);
        await scope.read(followUpModeProvider.notifier).setMode(mode);
        expect(followUp, findsNothing);
        await tester.enterText(field, '补充资料');
        await tester.pumpAndSettle();
        expect(
            find.byKey(const ValueKey('chat-input-model-chip')), findsNothing);
        expect(find.byIcon(AppChatIcon.stop.icon), findsNothing);
        expect(find.byIcon(AppChatIcon.send.icon), findsOneWidget);
        expect(find.text('排队'), findsNothing);
        expect(find.text('引导'), findsNothing);
        expect(tester.getRect(field).width, greaterThan(250));
        expect(tester.getRect(field).bottom,
            lessThanOrEqualTo(tester.getRect(send).top));
        await tester.tap(send);
        await tester.pumpAndSettle();
        expect(recorder.sentRequests.single.dispatchMode, mode);
        expect(recorder.sentRequests.single.text, '补充资料');
        expect(scope.read(textControllerProvider).text, isEmpty);
        // The recording controller only records inputs. A receipt must be
        // driven by the queue, not by sendMessageRequest returning.
        expect(find.byTooltip('撤回追加'), findsNothing);
        final queue = scope.read(followUpDispatchQueueProvider(1));
        queue.enqueue(groupId: 1, request: recorder.sentRequests.single);
        await tester.pumpAndSettle();
        expect(find.byTooltip(steer ? '补充待处理' : '已排到下一轮'), findsOneWidget);
        expect(find.byTooltip('撤回追加'), findsOneWidget);
        final claimed =
            steer ? queue.takeSteerForPlanner(1) : queue.takeNextTurn(1);
        await tester.pump();
        final delivering = find.byWidgetPredicate((w) =>
            w is ActionMark &&
            w.running &&
            w.glyph == (steer ? ActionGlyph.write : ActionGlyph.share));
        expect(delivering, findsOneWidget);
        expect(find.byTooltip('撤回追加'), findsNothing);
        expect(find.byTooltip(steer ? '正在加入本轮' : '下一轮待发送'), findsOneWidget);
        queue.acknowledge(claimed);
        await tester.pumpAndSettle();
        expect(delivering, findsNothing);
        expect(find.byTooltip(steer ? '已加入本轮' : '下一轮已发送'), findsOneWidget);
        await tester.pump(const Duration(seconds: 5));
        await tester.pumpAndSettle();
        expect(queue.entriesForGroup(1), isEmpty);
        expect(followUp, findsNothing);
        expect(find.byIcon(AppChatIcon.stop.icon), findsOneWidget);
      });
    }

    for (final withdrawn in [false, true]) {
      testWidgets(
          'recover ${withdrawn ? "withdrawn" : "failed"} input only in '
          'its original empty composer', (tester) async {
        final scope =
            await pumpInput(tester, phase: ChatSendPhase.executingTool);
        final queue = scope.read(followUpDispatchQueueProvider(1));
        final photo = ChatAttachment.image(
            localId: 'photo',
            fileName: 'photo.png',
            mimeType: 'image/png',
            status: ChatAttachmentStatus.ready);
        queue.enqueue(
          groupId: 1,
          request: SendMessageRequest(text: '  补充内容 ', attachments: [photo]),
        );
        await tester.pumpAndSettle();
        if (withdrawn) {
          await tester.enterText(field, '新草稿');
          await tester.pumpAndSettle();
          await tester.tap(find.byTooltip('撤回追加'));
        } else {
          queue.reject(queue.takeNextTurn(1));
        }
        await tester.pumpAndSettle();
        expect(find.byTooltip(withdrawn ? '追加已取消' : '追加发送失败'), findsOneWidget);
        expect(queue.takeNextTurn(1), isEmpty);
        final original = scope.read(currentGroupProvider);
        scope.read(currentGroupProvider.notifier).state =
            ChatGroup(id: 2, title: 'B');
        await tester.pumpAndSettle();
        expect(find.byTooltip('放回输入框'), findsNothing);
        expect(find.textContaining('补充内容'), findsNothing);
        scope.read(currentGroupProvider.notifier).state = original;
        await tester.pumpAndSettle();
        await tester.enterText(field, '新草稿');
        await tester.tap(find.byTooltip('放回输入框'));
        await tester.pumpAndSettle();
        expect(scope.read(textControllerProvider).text, '新草稿');
        expect(scope.read(composerAttachmentsProvider), isEmpty);
        await tester.enterText(field, '');
        await tester.tap(find.byTooltip('放回输入框'));
        await tester.pumpAndSettle();
        expect(scope.read(textControllerProvider).text, '  补充内容 ');
        expect(scope.read(composerAttachmentsProvider), [photo]);
        expect(queue.entriesForGroup(1), isEmpty);
        expect(recorder.sentRequests, isEmpty);
      });
    }

    testWidgets('alternate action cannot send if confirmation intervenes',
        (tester) async {
      final scope = await pumpInput(tester, phase: ChatSendPhase.preparing);
      await tester.enterText(field, '稍后再发');
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('更多操作'));
      await tester.pumpAndSettle();
      scope
          .read(selectedChatSendNotifierProvider)
          .setPhase(ChatSendPhase.awaitingConfirmation);
      await tester.pump();
      await tester.tap(find.text('这次立即引导'));
      await tester.pumpAndSettle();
      tester.widget<TextField>(field).onSubmitted!('稍后再发');
      await tester.pump();
      expect(recorder.sentRequests, isEmpty);
      expect(scope.read(textControllerProvider).text, '稍后再发');
    });

    testWidgets('one-time steering never changes the default queue',
        (tester) async {
      final scope =
          await pumpInput(tester, phase: ChatSendPhase.streamingResponse);
      await tester.enterText(field, '先看第二段');
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('更多操作'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('这次立即引导'));
      await tester.pumpAndSettle();
      expect(scope.read(followUpModeProvider), SendMessageDispatchMode.queue);
      expect(recorder.sentRequests.single.dispatchMode,
          SendMessageDispatchMode.steer);
      expect(find.byIcon(AppChatIcon.stop.icon), findsOneWidget);
      await tester.enterText(field, '下一轮');
      await tester.pumpAndSettle();
      tester.widget<TextField>(field).onSubmitted!('下一轮');
      await tester.pumpAndSettle();
      expect(recorder.sentRequests.last.dispatchMode,
          SendMessageDispatchMode.queue);
    });

    testWidgets('remote streaming blocks keyboard submissions and follow-ups',
        (tester) async {
      final scope = await pumpInput(tester,
          remote: true,
          phase: ChatSendPhase.streamingResponse,
          capabilities: const ChatBackendCapabilities(canStop: true));
      await tester.enterText(field, '不要误发');
      await tester.pump();
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pump();
      expect(followUp, findsNothing);
      expect(recorder.sentRequests, isEmpty);
      expect(scope.read(textControllerProvider).text, '不要误发');
    });

    testWidgets('failed send restores the exact text, selection and photos',
        (tester) async {
      final scope = await pumpInput(tester);
      final photo = ChatAttachment.image(
          localId: 'photo',
          fileName: 'photo.png',
          mimeType: 'image/png',
          status: ChatAttachmentStatus.ready);
      scope.read(composerAttachmentsProvider.notifier).state = [photo];
      await tester.enterText(field, '  看图片  ');
      await tester.pump();
      final original = scope.read(textControllerProvider).value;
      recorder.pending = Completer<void>();
      await tester.tap(send);
      await tester.pump();
      expect(scope.read(composerAttachmentsProvider), isEmpty);
      recorder.pending!.completeError(StateError('offline'));
      await tester.pump();
      expect(scope.read(textControllerProvider).value, original);
      expect(scope.read(composerAttachmentsProvider), [photo]);
    });

    for (final switchGroup in [true, false]) {
      testWidgets(
          'late failure protects ${switchGroup ? "another chat" : "a new draft"}',
          (tester) async {
        final scope = await pumpInput(tester);
        recorder.pending = Completer<void>();
        await tester.enterText(field, '旧消息');
        await tester.pumpAndSettle();
        await tester.tap(send);
        await tester.pump();
        if (switchGroup) {
          scope.read(currentGroupProvider.notifier).state =
              ChatGroup(id: 2, title: 'B');
          await tester.pump();
        } else {
          await tester.enterText(field, '新草稿');
        }
        recorder.pending!.completeError(StateError('offline'));
        await tester.pump();
        expect(
            scope.read(textControllerProvider).text, switchGroup ? '' : '新草稿');
        await tester.enterText(field, '新内容');
        await tester.pump();
        expect(scope.read(composerDocumentControllerProvider).exportPlainText(),
            '新内容');
        if (switchGroup) {
          scope.read(currentGroupProvider.notifier).state =
              ChatGroup(id: 1, title: 'A');
          await tester.pump();
          expect(scope.read(textControllerProvider).text, '旧消息');
          expect(
              scope.read(composerDocumentControllerProvider).exportPlainText(),
              '旧消息');
        }
      });
    }

    testWidgets(
        'leaving a recording discards interim edits and detaches the old stream',
        (tester) async {
      final speech = _FakeSpeechToTextService();
      final scope = ProviderContainer(overrides: [
        speechInputConfigProvider.overrideWith((_) async =>
            const SpeechInputConfig(
                enabled: true,
                provider: 'aliyun',
                endpoint: 'wss://speech.example/ws',
                apiKey: 'test',
                sampleRate: 16000,
                languageHints: ['zh', 'en'])),
        speechToTextServiceProvider.overrideWithValue(speech),
        audioCaptureServiceProvider
            .overrideWithValue(_FakeAudioCaptureService()),
      ]);
      addTearDown(scope.dispose);
      final session = scope.read(currentGroupProvider.notifier);
      final group = ChatGroup(id: 1, title: 'A');
      session.state = group;
      await scope.read(speechInputConfigProvider.future);
      await tester.pumpWidget(UncontrolledProviderScope(
        container: scope,
        child: MaterialApp(
            theme: AppTheme.light(), home: const Scaffold(body: ChatInput())),
      ));
      await tester.enterText(field, '保留');
      await tester.tap(find.byKey(const ValueKey('chat-input-voice-button')));
      await tester.pump();
      speech.emitPartial('临时文字');
      await tester.pump();
      expect(scope.read(textControllerProvider).text, '保留临时文字');
      final first = scope.read(voiceInputControllerProvider);
      session.state = ChatGroup(id: 2, title: 'B');
      await tester.pump();
      expect(scope.read(voiceInputControllerProvider), isNot(same(first)));
      speech.emitFinal('迟到的结果');
      await tester.pump();
      expect(scope.read(textControllerProvider).text, isEmpty);
      session.state = group;
      await tester.pump();
      expect(scope.read(textControllerProvider).text, '保留');
      expect(scope.read(composerDocumentControllerProvider).nodes, isEmpty);
      expect(scope.read(composerDocumentControllerProvider).exportPlainText(),
          '保留');
      expect(scope.read(voiceInputControllerProvider)!.state.isSessionActive,
          isFalse);
    });
  });

  testWidgets(
      'chat input shows slash skill suggestions and inserts selected skill token',
      (
    tester,
  ) async {
    final container = ProviderContainer(
      overrides: [
        enabledSkillCatalogProvider.overrideWith(
          (ref) async => const [
            SkillCatalogEntry(
              id: 'verify',
              name: 'verify',
              description: 'Run project verification after code changes.',
              qualifiedPath: '/skills/installed/verify',
              isEnabled: true,
            ),
          ],
        ),
      ],
    );
    addTearDown(container.dispose);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: AppTheme.light(),
          home: const Scaffold(body: ChatInput()),
        ),
      ),
    );
    await tester.pump();

    final field = find.byKey(const ValueKey('chat-input-field'));
    for (final kind in [PointerDeviceKind.touch, PointerDeviceKind.mouse]) {
      await tester.enterText(field, '/ver');
      await tester.pump();
      expect(find.byKey(const ValueKey('chat-input-skill-suggestions')),
          findsOneWidget);
      expect(find.text('verify'), findsOneWidget);

      await tester.tap(find.text('verify'), kind: kind);
      await tester.pump();
      final textField = tester.widget<TextField>(field);
      expect(textField.controller?.text, '/verify ');
      expect(textField.focusNode?.hasFocus, isTrue);
      expect(textField.controller?.selection,
          const TextSelection.collapsed(offset: 8));
    }

    const draft = '/verify\nReview the changes\nKeep the summary short';
    await tester.enterText(field, draft);
    await tester.pump();
    expect(find.byKey(const ValueKey('chat-input-skill-suggestions')),
        findsNothing);
    expect(tester.widget<TextField>(field).controller?.text, draft);
  });

  testWidgets(
      'escape keeps the command draft focused and a stale selection is inert',
      (tester) async {
    final container = ProviderContainer(overrides: [
      chatControllerProvider.overrideWith(_RecordingCompactChatController.new),
    ]);
    addTearDown(container.dispose);
    final session = container.read(currentGroupProvider.notifier);
    session.state = ChatGroup(id: 1, title: '原会话');
    await tester.pumpWidget(UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
            theme: AppTheme.light(), home: const Scaffold(body: ChatInput()))));
    final field = find.byKey(const ValueKey('chat-input-field'));
    await tester.enterText(field, '/co');
    await tester.pumpAndSettle();
    expect(find.text('/compact'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.text('/compact'), findsNothing);
    expect(container.read(textControllerProvider).text, '/co');
    expect(container.read(focusNodeProvider).hasFocus, isTrue);
    await tester.enterText(field, '/com');
    await tester.pumpAndSettle();
    final stale = tester.widget<AppMenuRow>(find.byType(AppMenuRow)).onTap!;
    session.state = ChatGroup(id: 2, title: '新会话');
    await tester.pumpAndSettle();
    await tester.enterText(field, '保留这段草稿');
    stale();
    await tester.pump();
    expect(container.read(textControllerProvider).text, '保留这段草稿');
    expect(
        container
            .read(composerDocumentControllerProvider)
            .nodes
            .whereType<CommandComposerNode>(),
        isEmpty);
    await tester.enterText(field, '/comp');
    await tester.pumpAndSettle();
    await tester.tap(find.text('/compact'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('chat-input-command-chip-/compact')),
        findsOneWidget);
    expect(container.read(focusNodeProvider).hasFocus, isTrue);
    final controller = container.read(chatControllerProvider)
        as _RecordingCompactChatController;
    expect(controller.sentRequests, isEmpty);
    expect(controller.compactCount, 0);
  });

  testWidgets('chat input shows compact slash command suggestions', (
    tester,
  ) async {
    final container = ProviderContainer();
    addTearDown(container.dispose);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: AppTheme.light(),
          home: const Scaffold(body: ChatInput()),
        ),
      ),
    );
    await tester.pump();

    await tester.tap(find.byKey(const ValueKey('chat-input-field')));
    await tester.pump();
    await tester.enterText(
      find.byKey(const ValueKey('chat-input-field')),
      '/comp',
    );
    await tester.pump();
    await tester.pump();

    expect(find.byKey(const ValueKey('chat-input-composer-shell')),
        findsOneWidget);
    expect(
      find.byKey(const ValueKey('chat-input-skill-suggestions')),
      findsOneWidget,
    );
    expect(find.text('/compact'), findsOneWidget);
  });

  testWidgets('chat input closes slash suggestion overlay on outside tap', (
    tester,
  ) async {
    final container = ProviderContainer();
    addTearDown(container.dispose);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: AppTheme.light(),
          home: const Scaffold(body: ChatInput()),
        ),
      ),
    );
    await tester.pump();

    await tester.tap(find.byKey(const ValueKey('chat-input-field')));
    await tester.pump();
    await tester.enterText(
      find.byKey(const ValueKey('chat-input-field')),
      '/comp',
    );
    await tester.pump();
    await tester.pump();

    expect(
      find.byKey(const ValueKey('chat-input-skill-suggestions')),
      findsOneWidget,
    );

    await tester.tapAt(const Offset(8, 8));
    await tester.pumpAndSettle();

    expect(
      find.byKey(const ValueKey('chat-input-skill-suggestions')),
      findsNothing,
    );
  });

  testWidgets('chat input submits compact command without sending message', (
    tester,
  ) async {
    final container = ProviderContainer(
      overrides: [
        chatControllerProvider.overrideWith(
          (ref) => _RecordingCompactChatController(ref),
        ),
      ],
    );
    addTearDown(container.dispose);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: AppTheme.light(),
          home: const Scaffold(body: ChatInput()),
        ),
      ),
    );

    await tester.enterText(
      find.byKey(const ValueKey('chat-input-field')),
      '/compact',
    );
    await tester.pump();
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pump();

    final controller = container.read(chatControllerProvider)
        as _RecordingCompactChatController;
    expect(controller.compactCount, 1);
    expect(controller.sentRequests, isEmpty);
  });

  testWidgets('chat input rejects compact command when attachments exist', (
    tester,
  ) async {
    final container = ProviderContainer(
      overrides: [
        chatControllerProvider.overrideWith(
          (ref) => _RecordingCompactChatController(ref),
        ),
        chatAttachmentPickerServiceProvider.overrideWithValue(
          _FakeAttachmentPickerService(
            attachments: [
              ChatAttachment.image(
                localId: 'att-1',
                fileName: 'demo.png',
                mimeType: 'image/png',
                byteSize: 128,
                status: ChatAttachmentStatus.selected,
              ),
            ],
          ),
        ),
      ],
    );
    addTearDown(container.dispose);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: AppTheme.light(),
          home: const Scaffold(body: ChatInput()),
        ),
      ),
    );

    await tester.tap(find.byKey(const ValueKey('chat-input-add-image')));
    await tester.pump();
    await tester.enterText(
      find.byKey(const ValueKey('chat-input-field')),
      '/compact',
    );
    await tester.tap(find.byType(FilledButton));
    await tester.pump();

    final controller = container.read(chatControllerProvider)
        as _RecordingCompactChatController;
    expect(controller.compactCount, 0);
    expect(controller.sentRequests, isEmpty);
    expect(find.text('压缩历史上下文前请先移除附件。'), findsOneWidget);
  });

  testWidgets('chat input opens picker and renders selected image', (
    tester,
  ) async {
    final container = ProviderContainer(
      overrides: [
        chatAttachmentPickerServiceProvider.overrideWithValue(
          _FakeAttachmentPickerService(
            attachments: [
              ChatAttachment.image(
                localId: 'att-1',
                fileName: 'demo.png',
                mimeType: 'image/png',
                byteSize: 128,
                status: ChatAttachmentStatus.selected,
              ),
            ],
          ),
        ),
      ],
    );
    addTearDown(container.dispose);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: AppTheme.light(),
          home: const Scaffold(body: ChatInput()),
        ),
      ),
    );

    await tester.tap(find.byKey(const ValueKey('chat-input-add-image')));
    await tester.pump();

    expect(find.byKey(const ValueKey('chat-input-attachment-strip')),
        findsOneWidget);
    expect(find.text('demo.png'), findsNothing);
  });

  testWidgets(
      'chat input persists picked images before rendering composer attachments',
      (
    tester,
  ) async {
    final container = ProviderContainer(
      overrides: [
        chatAttachmentPickerServiceProvider.overrideWithValue(
          _FakeAttachmentPickerService(
            attachments: [
              ChatAttachment.image(
                localId: 'att-1',
                fileName: 'demo.png',
                mimeType: 'image/png',
                byteSize: 128,
                localPath: '/tmp/picked-demo.png',
                status: ChatAttachmentStatus.selected,
              ),
            ],
          ),
        ),
        chatAttachmentStorageServiceProvider.overrideWithValue(
          _RecordingAttachmentStorageService(),
        ),
      ],
    );
    addTearDown(container.dispose);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: AppTheme.light(),
          home: const Scaffold(body: ChatInput()),
        ),
      ),
    );

    await tester.tap(find.byKey(const ValueKey('chat-input-add-image')));
    await tester.pump();

    final storage = container.read(chatAttachmentStorageServiceProvider)
        as _RecordingAttachmentStorageService;
    expect(storage.receivedAttachments, hasLength(1));
    expect(
        storage.receivedAttachments.single.localPath, '/tmp/picked-demo.png');
    expect(
      find.byKey(const ValueKey('chat-input-attachment-strip')),
      findsOneWidget,
    );
  });

  testWidgets('switch during import keeps the temporary source until removal',
      (tester) async {
    const channel = MethodChannel('ai_chat/mobile_input');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final root = Directory.systemTemp.createTempSync('import-switch-');
    addTearDown(() => root.delete(recursive: true));
    final source = File('${root.path}/image.png')..writeAsBytesSync([1, 2]);
    messenger.setMockMethodCallHandler(
        channel,
        (call) async => call.method == 'paste'
            ? [
                {'imagePath': source.path}
              ]
            : []);
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final items = await tester.runAsync(() => MobileInput.read('paste'));
    final gate = Completer<void>();
    final storage = _RecordingAttachmentStorageService(gate: gate);
    final scope = ProviderContainer(overrides: [
      chatAttachmentPickerServiceProvider
          .overrideWithValue(_FakeAttachmentPickerService(attachments: items!)),
      chatAttachmentStorageServiceProvider.overrideWithValue(storage),
    ]);
    addTearDown(scope.dispose);
    final groups = scope.read(currentGroupProvider.notifier);
    final first = ChatGroup(id: 1, title: 'A');
    groups.state = first;
    await tester.pumpWidget(UncontrolledProviderScope(
        container: scope,
        child: MaterialApp(
          theme: AppTheme.light(),
          home: const Scaffold(body: ChatInput()),
        )));
    await tester.tap(find.byKey(const ValueKey('chat-input-add-image')));
    await tester.pump();
    expect(storage.receivedAttachments, items);
    groups.state = ChatGroup(id: 2, title: 'B');
    await tester.pump();
    gate.complete();
    await tester.pump();
    expect(scope.read(composerAttachmentsProvider), isEmpty);
    groups.state = first;
    await tester.pump();
    expect(scope.read(composerAttachmentsProvider).single.status,
        ChatAttachmentStatus.failed);
    expect(source.existsSync(), isTrue);
    await tester.tap(find.byTooltip('移除第 1 张图片'));
    await tester.pump();
    expect(scope.read(composerAttachmentsProvider), isEmpty);
    expect(await tester.runAsync(() => source.exists()), isFalse);
  });

  testWidgets('selected documents report extraction only for the owning draft',
      (tester) async {
    const input = MethodChannel('ai_chat/mobile_input');
    const photos = MethodChannel('com.fluttercandies/photo_manager');
    final messenger = tester.binding.defaultBinaryMessenger;
    final requestIds = <String>[];
    late Completer<List<Object?>> selected;
    messenger.setMockMethodCallHandler(input, (call) async {
      if (call.method == 'pick') {
        requestIds.add(call.arguments['requestId'] as String);
        return selected.future;
      }
      return [];
    });
    messenger.setMockMethodCallHandler(photos, (call) async {
      expect(call.method, 'getPermissionState');
      return PermissionState.denied.index;
    });
    addTearDown(() {
      messenger.setMockMethodCallHandler(input, null);
      messenger.setMockMethodCallHandler(photos, null);
    });
    final scope = ProviderContainer(overrides: [
      chatControllerProvider.overrideWith(_RecordingCompactChatController.new),
      chatAttachmentPickerServiceProvider
          .overrideWithValue(ImagePickerChatAttachmentPickerService()),
    ]);
    addTearDown(scope.dispose);
    final groups = scope.read(currentGroupProvider.notifier);
    final first = ChatGroup(id: 1, title: 'A');
    groups.state = first;
    await tester.pumpWidget(UncontrolledProviderScope(
        container: scope,
        child: MaterialApp(
          theme: AppTheme.light(),
          home: const Scaffold(body: ChatInput()),
        )));
    await tester.enterText(
        find.byKey(const ValueKey('chat-input-field')), '保留此草稿');
    final feedback = find.text('正在读取文档');

    Future<void> chooseDocument() async {
      selected = Completer<List<Object?>>();
      await tester.tap(find.byKey(const ValueKey('chat-input-add-image')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('文档'));
      await tester.pumpAndSettle();
    }

    Future<void> readingStarted(String requestId) async {
      await messenger.handlePlatformMessage(
        input.name,
        const StandardMethodCodec()
            .encodeMethodCall(MethodCall('documentReadStarted', requestId)),
        (_) {},
      );
      await tester.pump();
    }

    Future<void> finishScanWhen(bool Function() isFinished) async {
      selected.complete([
        {
          'name': 'scan.pdf',
          'size': 512,
          'pdfText': '可检查的识别文字',
          'truncated': true,
        },
      ]);
      await tester.pump();
      await tester.runAsync(() async {
        final deadline = DateTime.now().add(const Duration(seconds: 3));
        while (!isFinished() && DateTime.now().isBefore(deadline)) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
          await tester.pump();
        }
      });
      await tester.pumpAndSettle();
    }

    await chooseDocument();
    expect(feedback, findsNothing);
    selected.complete([]);
    await tester.pumpAndSettle();
    expect(feedback, findsNothing);
    expect(scope.read(composerAttachmentsProvider), isEmpty);
    expect(scope.read(textControllerProvider).text, '保留此草稿');

    await chooseDocument();
    expect(requestIds.toSet(), hasLength(2));
    final sendButton = find.byKey(const ValueKey('chat-input-send-button'));
    expect(tester.widget<FilledButton>(sendButton).onPressed, isNotNull);
    await readingStarted(requestIds.first);
    expect(feedback, findsNothing);
    await readingStarted(requestIds.last);
    expect(feedback, findsOneWidget);
    expect(tester.widget<FilledButton>(sendButton).onPressed, isNull);
    groups.state = ChatGroup(id: 2, title: 'B');
    await tester.pump();
    expect(feedback, findsNothing);
    await tester.tap(find.byKey(const ValueKey('chat-input-add-image')));
    await tester.pumpAndSettle();
    expect(find.text('文档'), findsOneWidget);
    await tester.tap(find.byTooltip('关闭'));
    await tester.pumpAndSettle();
    selected.complete([
      {'skipped': 1}
    ]);
    await tester.pumpAndSettle();
    expect(find.textContaining('无法读取文件'), findsNothing);
    expect(scope.read(composerAttachmentsProvider), isEmpty);
    groups.state = first;
    await tester.pumpAndSettle();
    expect(feedback, findsNothing);
    expect(scope.read(textControllerProvider).text, '保留此草稿');
    expect(scope.read(composerAttachmentsProvider), isEmpty);

    await chooseDocument();
    await readingStarted(requestIds.last);
    groups.state = ChatGroup(id: 2, title: 'B');
    await tester.pump();
    final retry = find.text('会话已切换，请在目标会话重新添加文件');
    await finishScanWhen(() => retry.evaluate().isNotEmpty);
    expect(retry, findsOneWidget);
    expect(scope.read(composerAttachmentsProvider), isEmpty);
    groups.state = first;
    await tester.pumpAndSettle();
    expect(feedback, findsNothing);
    expect(scope.read(composerAttachmentsProvider), isEmpty);

    await chooseDocument();
    await readingStarted(requestIds.last);
    expect(feedback, findsOneWidget);
    await finishScanWhen(
        () => scope.read(composerAttachmentsProvider).isNotEmpty);
    expect(feedback, findsNothing);
    expect(tester.widget<FilledButton>(sendButton).onPressed, isNotNull);
    final document = scope.read(composerAttachmentsProvider).single;
    expect(document.documentText, '可检查的识别文字');
    expect(document.documentTruncated, isTrue);
    await tester.tap(find.text('scan.pdf'));
    await tester.pumpAndSettle();
    expect(find.text('仅发送以下文字节选'), findsOneWidget);
    expect(find.widgetWithText(SelectableText, '可检查的识别文字'), findsOneWidget);
    expect(
        (scope.read(chatControllerProvider) as _RecordingCompactChatController)
            .sentRequests,
        isEmpty);
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  testWidgets(
      'paste and system share each keep document extraction in the draft',
      (tester) async {
    const input = MethodChannel('ai_chat/mobile_input');
    const photos = MethodChannel('com.fluttercandies/photo_manager');
    final messenger = tester.binding.defaultBinaryMessenger;
    final paste = Completer<List<Object?>>();
    final share = Completer<List<Object?>>();
    final staging = Completer<void>();
    final storage = _RecordingAttachmentStorageService(gate: staging);
    final directory = Directory.systemTemp.createTempSync('document-share-');
    addTearDown(() => directory.delete(recursive: true));
    final image = File('${directory.path}/page.png')..writeAsBytesSync([1, 2]);
    final requests = <String, String>{};
    var hasIncomingShare = false;
    messenger.setMockMethodCallHandler(input, (call) async {
      if (call.method == 'hasShared') return hasIncomingShare;
      if (call.method == 'paste' ||
          (call.method == 'takeShared' && hasIncomingShare)) {
        requests[call.method] = call.arguments['requestId'] as String;
        return call.method == 'paste' ? paste.future : share.future;
      }
      return [];
    });
    messenger.setMockMethodCallHandler(
        photos, (_) async => PermissionState.denied.index);
    addTearDown(() {
      messenger.setMockMethodCallHandler(input, null);
      messenger.setMockMethodCallHandler(photos, null);
    });
    final scope = ProviderContainer(overrides: [
      chatControllerProvider.overrideWith(_RecordingCompactChatController.new),
      chatAttachmentPickerServiceProvider
          .overrideWithValue(ImagePickerChatAttachmentPickerService()),
      chatAttachmentStorageServiceProvider.overrideWithValue(storage),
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
    await tester.enterText(
        find.byKey(const ValueKey('chat-input-field')), '和文档一起发送');
    await tester.pumpAndSettle();
    final waiting = find.text('等待添加附件');
    final feedback = find.text('正在读取文档');
    final sendButton = find.byKey(const ValueKey('chat-input-send-button'));
    expect(waiting, findsNothing);
    expect(tester.widget<FilledButton>(sendButton).onPressed, isNotNull);
    expect(requests, isEmpty);
    await tester.tap(find.byKey(const ValueKey('chat-input-add-image')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('粘贴'));
    await tester.pumpAndSettle();
    expect(waiting, findsOneWidget);
    expect(feedback, findsNothing);
    expect(tester.widget<FilledButton>(sendButton).onPressed, isNull);

    Future<void> nativeMessage(String method, [Object? arguments]) =>
        messenger.handlePlatformMessage(
          input.name,
          const StandardMethodCodec()
              .encodeMethodCall(MethodCall(method, arguments)),
          (_) {},
        );

    hasIncomingShare = true;
    final incoming = nativeMessage('incoming');
    await tester.pump();
    expect(requests.keys, ['paste', 'takeShared']);
    expect(requests.values.toSet(), hasLength(2));
    await nativeMessage('documentReadStarted', requests['paste']);
    await tester.pump();
    expect(feedback, findsOneWidget);
    expect(tester.widget<FilledButton>(sendButton).onPressed, isNull);

    Future<void> finish(
        Completer<List<Object?>> operation, String file, int count,
        {File? image}) async {
      operation.complete([
        {'name': file, 'size': 512, 'pdfText': '可检查的识别文字'},
        if (image != null) {'imagePath': image.path},
      ]);
      await tester.pump();
      await tester.runAsync(() async {
        final deadline = DateTime.now().add(const Duration(seconds: 3));
        while (scope.read(composerAttachmentsProvider).length < count &&
            DateTime.now().isBefore(deadline)) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
          await tester.pump();
        }
      });
      await tester.pump();
    }

    await finish(paste, 'paste.pdf', 1);
    expect(feedback, findsNothing);
    expect(waiting, findsOneWidget);
    expect(tester.widget<FilledButton>(sendButton).onPressed, isNull);
    await nativeMessage('documentReadStarted', requests['takeShared']);
    await tester.pump();
    await finish(share, 'share.pdf', 3, image: image);
    expect(storage.receivedAttachments, hasLength(1));
    expect(feedback, findsOneWidget);
    expect(tester.widget<FilledButton>(sendButton).onPressed, isNull);
    staging.complete();
    await tester.pump();
    await tester.runAsync(() async {
      final deadline = DateTime.now().add(const Duration(seconds: 3));
      while (
          feedback.evaluate().isNotEmpty && DateTime.now().isBefore(deadline)) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
        await tester.pump();
      }
    });
    await tester.pumpAndSettle();
    expect(feedback, findsNothing);
    await incoming;
    expect(tester.widget<FilledButton>(sendButton).onPressed, isNotNull);
    expect(scope.read(composerAttachmentsProvider).map((item) => item.fileName),
        ['paste.pdf', 'share.pdf', 'persisted-page.png']);
    expect(scope.read(textControllerProvider).text, '和文档一起发送');
    expect(
        (scope.read(chatControllerProvider) as _RecordingCompactChatController)
            .sentRequests,
        isEmpty);
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  testWidgets('chat input sends request with selected image attachments', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    final preferences = await SharedPreferences.getInstance();
    final settingsRepository = AppSettingsRepository(
      preferences,
      localDefaultsLoader: () async => const LlmLocalDefaults(
        defaultProviderId: 'vision',
        defaultModelId: 'vision-model',
        providers: [
          LlmProviderConfig(
            id: 'vision',
            name: 'Vision Provider',
            apiKey: 'key',
            baseUrl: 'https://vision.example/v1',
            models: [
              LlmProviderModel(
                id: 'vision-model',
                name: 'Vision Model',
                supportsImageInput: true,
              ),
            ],
          ),
        ],
      ),
    );
    final sendCoordinator = _CompletingChatSendCoordinator();
    final container = ProviderContainer(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(preferences),
        appSettingsRepositoryProvider.overrideWithValue(settingsRepository),
        chatAttachmentPickerServiceProvider.overrideWithValue(
          _FakeAttachmentPickerService(
            attachments: [
              ChatAttachment.image(
                localId: 'att-1',
                fileName: 'demo.png',
                mimeType: 'image/png',
                byteSize: 128,
                status: ChatAttachmentStatus.selected,
              ),
            ],
          ),
        ),
        chatControllerProvider.overrideWith(
          (ref) => ChatController(
            ref,
            sendCoordinator: sendCoordinator,
            sessionCoordinator: _NoopChatSessionCoordinator(),
            summaryController: _NoopChatSummaryController(),
            preferencesController: _NoopChatPreferencesController(),
          ),
        ),
      ],
    );
    addTearDown(container.dispose);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: AppTheme.light(),
          home: const Scaffold(body: ChatInput()),
        ),
      ),
    );

    await tester.tap(find.byKey(const ValueKey('chat-input-add-image')));
    await tester.pump();
    await tester.enterText(
      find.byKey(const ValueKey('chat-input-field')),
      '看下这张图',
    );
    await tester.tap(find.byType(FilledButton));
    await tester.pump();

    expect(sendCoordinator.lastRequest?.attachments, hasLength(1));
    expect(sendCoordinator.lastRequest?.text, '看下这张图');
    expect(
      find.byKey(const ValueKey('chat-input-attachment-strip')),
      findsNothing,
    );

    sendCoordinator.complete();
    await tester.pump();
    expect(
      find.byKey(const ValueKey('chat-input-attachment-strip')),
      findsNothing,
    );
  });

  testWidgets(
      'chat input asks for confirmation before sending image on unsupported model',
      (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    final preferences = await SharedPreferences.getInstance();
    final settingsRepository = AppSettingsRepository(
      preferences,
      localDefaultsLoader: () async => const LlmLocalDefaults(
        defaultProviderId: 'beehears-responses',
        defaultModelId: 'gpt-5.4',
        providers: [
          LlmProviderConfig(
            id: 'beehears-responses',
            name: 'BeeHears Responses',
            apiKey: 'key',
            baseUrl: 'https://ai.beehears.com/v1',
            models: [
              LlmProviderModel(
                id: 'gpt-5.4',
                name: 'gpt-5.4',
                capabilityOverride: ModelCapabilityOverride(
                  features: ModelFeatures(inputModalities: ['text']),
                ),
              ),
            ],
          ),
        ],
      ),
    );
    final sendCoordinator = _CompletingChatSendCoordinator();
    final container = ProviderContainer(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(preferences),
        appSettingsRepositoryProvider.overrideWithValue(settingsRepository),
        chatAttachmentPickerServiceProvider.overrideWithValue(
          _FakeAttachmentPickerService(
            attachments: [
              ChatAttachment.image(
                localId: 'att-1',
                fileName: 'demo.png',
                mimeType: 'image/png',
                byteSize: 128,
                status: ChatAttachmentStatus.selected,
              ),
            ],
          ),
        ),
        chatControllerProvider.overrideWith(
          (ref) => ChatController(
            ref,
            sendCoordinator: sendCoordinator,
            sessionCoordinator: _NoopChatSessionCoordinator(),
            summaryController: _NoopChatSummaryController(),
            preferencesController: _NoopChatPreferencesController(),
          ),
        ),
      ],
    );
    addTearDown(container.dispose);
    container.read(currentSessionRuntimeConfigProvider.notifier).state =
        SessionRuntimeConfig(
      groupId: SessionRuntimeConfigService.draftGroupId,
      providerId: 'beehears-responses',
      modelId: 'gpt-5.4',
      providerStyle: ChatTurnProviderStyle.openaiResponses,
    );

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: AppTheme.light(),
          home: const Scaffold(body: ChatInput()),
        ),
      ),
    );

    await tester.tap(find.byKey(const ValueKey('chat-input-add-image')));
    await tester.pump();
    await tester.tap(find.byType(FilledButton));
    await tester.pumpAndSettle();

    expect(find.text('当前模型可能不支持图片输入，仍然尝试发送？'), findsOneWidget);
    expect(sendCoordinator.lastRequest, isNull);

    await tester.tap(find.text('仍然发送'));
    await tester.pump();

    expect(sendCoordinator.lastRequest?.attachments, hasLength(1));
    expect(
      sendCoordinator.lastRequest?.allowUnsupportedImageInputAttempt,
      isTrue,
    );
    expect(
      sendCoordinator.lastRequest?.dispatchMode,
      SendMessageDispatchMode.steer,
    );
  });
}

class _SpyChatController extends ChatController {
  _SpyChatController(
    super.ref, {
    required this.onCancel,
  }) : super(
          sendCoordinator: _NoopChatSendCoordinator(),
          sessionCoordinator: _NoopChatSessionCoordinator(),
          summaryController: _NoopChatSummaryController(),
          preferencesController: _NoopChatPreferencesController(),
        );

  final VoidCallback onCancel;

  @override
  void cancelStreamSubscription() {
    onCancel();
  }
}

class _RecordingCompactChatController extends ChatController {
  _RecordingCompactChatController(
    super.ref,
  ) : super(
          sendCoordinator: _NoopChatSendCoordinator(),
          sessionCoordinator: _NoopChatSessionCoordinator(),
          summaryController: _NoopChatSummaryController(),
          preferencesController: _NoopChatPreferencesController(),
        );

  final List<SendMessageRequest> sentRequests = <SendMessageRequest>[];
  Completer<void>? pending;
  int compactCount = 0;
  int stops = 0;

  @override
  void cancelStreamSubscription() => stops++;

  @override
  Future<void> sendMessageRequest(SendMessageRequest request) async {
    sentRequests.add(request);
    await pending?.future;
  }

  @override
  Future<ManualSessionCompactionResult> compactCurrentSession() async {
    compactCount += 1;
    return const ManualSessionCompactionResult(
      snapshot: null,
      didCompactHistory: true,
    );
  }
}

class _NoopChatSendCoordinator implements ChatSendCoordinator {
  @override
  Future<void> sendMessageRequest(
    SendMessageRequest request, {
    required void Function() scheduleAutoSummary,
    required void Function() cancelActiveStream,
  }) async {}

  @override
  Future<void> cancelToolInvocation(ChatMessage message) async {}

  @override
  Future<void> confirmToolInvocation(
    ChatMessage message, {
    bool trustTool = false,
  }) async {}

  @override
  Future<void> sendMessage(
    String text, {
    required void Function() scheduleAutoSummary,
    required void Function() cancelActiveStream,
  }) async {}

  @override
  Future<void> submitQuestionAnswers(
    ChatMessage message, {
    required AskUserQuestionResponse response,
  }) async {}
}

class _RecordingChatSendCoordinator extends _NoopChatSendCoordinator {
  SendMessageRequest? lastRequest;

  @override
  Future<void> sendMessageRequest(
    SendMessageRequest request, {
    required void Function() scheduleAutoSummary,
    required void Function() cancelActiveStream,
  }) async {
    lastRequest = request;
  }
}

class _CompletingChatSendCoordinator extends _RecordingChatSendCoordinator {
  final Completer<void> _completer = Completer<void>();

  @override
  Future<void> sendMessageRequest(
    SendMessageRequest request, {
    required void Function() scheduleAutoSummary,
    required void Function() cancelActiveStream,
  }) async {
    await super.sendMessageRequest(
      request,
      scheduleAutoSummary: scheduleAutoSummary,
      cancelActiveStream: cancelActiveStream,
    );
    return _completer.future;
  }

  void complete() {
    if (!_completer.isCompleted) {
      _completer.complete();
    }
  }
}

class _NoopChatSessionCoordinator implements ChatSessionCoordinator {
  @override
  Future<void> createNewGroup() async {}

  @override
  Future<void> deleteGroup(int id) async {}

  @override
  Future<void> loadCurrentGroup() async {}

  @override
  Future<void> loadGroups() async {}

  @override
  Future<void> loadMessages() async {}

  @override
  Future<void> loadMoreMessages({bool newer = false}) async {}

  @override
  Future<void> selectGroup(ChatGroup group) async {}

  @override
  Future<void> updateCurrentGroupWorkspace(String? workspaceId) async {}
}

class _NoopChatSummaryController implements ChatSummaryController {
  @override
  void cancelAutoSummaryTimer({int? groupId}) {}

  @override
  void scheduleAutoSummary({int? groupId}) {}

  @override
  Future<String?> summarizeAndUpdateTitle() async => null;
}

class _FakeAttachmentPickerService implements ChatAttachmentPickerService {
  _FakeAttachmentPickerService({
    required this.attachments,
  });

  final List<ChatAttachment> attachments;

  @override
  Future<List<ChatAttachment>> pickImages() async => attachments;
}

class _RecordingAttachmentStorageService extends ChatAttachmentStorageService {
  _RecordingAttachmentStorageService({this.gate})
      : super(
          resolveRootDirectory: () async => Directory.systemTemp,
        );

  final Completer<void>? gate;
  final List<ChatAttachment> receivedAttachments = [];

  @override
  Future<ChatAttachment> persistSelectedImage({
    required ChatAttachment attachment,
  }) async {
    receivedAttachments.add(attachment);
    if (gate != null) await gate!.future;
    return attachment.copyWith(
      fileName: 'persisted-${attachment.fileName}',
      localPath: '/managed/${attachment.fileName}',
      thumbnailPath: '/managed/thumbs/${attachment.fileName}',
      status: ChatAttachmentStatus.ready,
    );
  }
}

class _NoopChatPreferencesController implements ChatPreferencesController {
  @override
  Future<void> setSystemPrompt(String? prompt) async {}
}

ContextWindowSnapshot _contextSnapshot(double ratio) {
  return ContextWindowSnapshot(
    modelName: 'GPT-5.4',
    maxContextTokens: 128000,
    effectiveInputBudget: 104000,
    autoCompactTriggerTokens: 91000,
    totalEstimatedInputTokens: 70000,
    plannerInputUsageRatio: 0.0,
    totalWindowUsageRatio: ratio,
    effectiveInputUsageRatio: 0.0,
    didCompactHistory: false,
    recentCompletedTurnCount: 0,
    segments: const <ContextWindowSegment>[],
  );
}

class _VoiceControllerHarness {
  final VoiceInputController controller;
  final _FakeSpeechToTextService speech;
  final _FakeAudioCaptureService audio;

  _VoiceControllerHarness._({
    required this.controller,
    required this.speech,
    required this.audio,
  });

  factory _VoiceControllerHarness.create() {
    final speech = _FakeSpeechToTextService();
    final audio = _FakeAudioCaptureService();
    final controller = VoiceInputController(
      textController: ComposerTextEditingController(),
      speechInputConfig: const SpeechInputConfig(
        enabled: true,
        provider: 'aliyun',
        endpoint: 'wss://speech.example/ws',
        apiKey: 'speech-key',
        sampleRate: 16000,
        languageHints: ['zh', 'en'],
      ),
      speechToTextService: speech,
      audioCaptureService: audio,
    );
    return _VoiceControllerHarness._(
      controller: controller,
      speech: speech,
      audio: audio,
    );
  }
}

class _FakeSpeechToTextService implements SpeechToTextService {
  final StreamController<String> _partialController =
      StreamController<String>.broadcast();
  final StreamController<String> _finalController =
      StreamController<String>.broadcast();
  final StreamController<Object> _errorController =
      StreamController<Object>.broadcast();

  int startCallCount = 0;
  int finishCallCount = 0;
  Future<void>? connection;
  Future<void>? transcript;

  @override
  Stream<Object> get errors => _errorController.stream;

  @override
  Stream<String> get finalResults => _finalController.stream;

  @override
  Stream<String> get partialResults => _partialController.stream;

  @override
  Future<void> close() async {}

  void emitPartial(String text) {
    _partialController.add(text);
  }

  void emitFinal(String text) {
    _finalController.add(text);
  }

  @override
  Future<void> finishSession() async {
    finishCallCount += 1;
    if (transcript != null) await transcript;
  }

  @override
  Future<void> sendAudioFrame(Uint8List frame) async {}

  @override
  Future<void> startSession() async {
    startCallCount += 1;
    if (connection != null) await connection;
  }
}

class _FakeAudioCaptureService implements AudioCaptureService {
  Future<bool>? permission;

  @override
  Stream<Uint8List> audioFrames = const Stream<Uint8List>.empty();

  @override
  Future<void> dispose() async {}

  @override
  Future<bool> requestPermission() => permission ?? Future.value(true);

  @override
  Future<void> start({required int sampleRate}) async {}

  @override
  Future<void> stop() async {}
}

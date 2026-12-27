import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:ai_chat/widgets/shared/app_surface.dart';
import 'package:ai_chat/providers/speech_output_provider.dart';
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
import 'package:ai_chat/models/session/session_runtime_config.dart';
import 'package:ai_chat/models/skill/skill_catalog_entry.dart';
import 'package:ai_chat/models/speech/speech_input_config.dart';
import 'package:ai_chat/models/session/context_window_segment.dart';
import 'package:ai_chat/models/session/context_window_snapshot.dart';
import 'package:ai_chat/bootstrap/app_bootstrap_state.dart';
import 'package:ai_chat/providers/chat_providers.dart';
import 'package:ai_chat/repositories/app_settings_repository.dart';
import 'package:ai_chat/repositories/llm_local_defaults.dart';
import 'package:ai_chat/services/session_runtime_config_service.dart';
import 'package:ai_chat/services/attachments/chat_attachment_picker_service.dart';
import 'package:ai_chat/services/attachments/chat_attachment_storage_service.dart';
import 'package:ai_chat/services/audio/audio_capture_service.dart';
import 'package:ai_chat/services/speech/speech_to_text_service.dart';
import 'package:ai_chat/services/session_context_service.dart';
import 'package:ai_chat/theme/app_theme_spec.dart';
import 'package:ai_chat/theme/app_theme.dart';
import 'package:ai_chat/widgets/animations/action_mark.dart';
import 'package:ai_chat/widgets/chat_input.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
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
    expect(find.byIcon(Icons.arrow_upward_rounded), findsOneWidget);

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
    final gradient = decoration.gradient as LinearGradient?;
    final boxShadow = decoration.boxShadow;
    expect(gradient, isNotNull);
    expect(gradient!.colors, hasLength(3));
    expect(
      (gradient.colors.first.a * 255.0).round(),
      lessThan((gradient.colors.last.a * 255.0).round()),
    );
    expect(
      (gradient.colors.last.a * 255.0).round(),
      lessThan(255),
    );
    expect(boxShadow, isNotNull);
    expect(boxShadow, hasLength(3));
    expect(boxShadow!.first.blurRadius, greaterThanOrEqualTo(30));
    expect(boxShadow.first.spreadRadius, greaterThan(0));
    expect(boxShadow[1].color.a, greaterThan(boxShadow.first.color.a));
    expect(gradient.colors.first.a, greaterThan(.9));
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
      'startup exposes dictation and hands-free controls without recording',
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
    var contextTaps = 0;
    final scope = ProviderContainer(overrides: [
      appSettingsRepositoryProvider.overrideWithValue(repository),
      chatAttachmentPickerServiceProvider.overrideWithValue(
          _FakeAttachmentPickerService(attachments: [])),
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
        home: Scaffold(
          body: ChatInput(onContextWindowPressed: () => contextTaps++),
        ),
      ),
    ));
    await tester.pumpAndSettle();
    expect(find.byTooltip('开始听写'), findsNothing);
    expect(find.byTooltip('连续语音对话'), findsNothing);

    bootstrap.update(const AppBootstrapState<Object?>.ready(null));
    await tester.pumpAndSettle();
    expect(find.byTooltip('开始听写'), findsOneWidget);
    expect(find.byTooltip('连续语音对话'), findsOneWidget);
    expect(speech.startCallCount, 0);
    expect(find.text('听写'), findsNothing);
    expect(find.text('语音对话'), findsNothing);
    expect(find.byIcon(Icons.mic_rounded), findsOneWidget);
    final handsFree = find.byIcon(Icons.graphic_eq_rounded);
    expect(handsFree, findsOneWidget);
    final wave = tester.widget<Icon>(handsFree);
    expect(wave.color,
        AppTheme.light().extension<AppThemeSpec>()!.semantic.text.inverse);
    expect(tester.getSize(find.byTooltip('连续语音对话')).width,
        greaterThanOrEqualTo(44));
    final model = find.byKey(const ValueKey('chat-input-model-chip'));
    final mic = find.byKey(const ValueKey('chat-input-voice-button'));
    expect(tester.getRect(model).right, lessThan(tester.getRect(mic).left));
    expect(tester.getRect(mic).height, greaterThanOrEqualTo(44));
    expect(tester.getCenter(find.text('54%')).dy,
        lessThan(tester.getRect(mic).top));
    await tester.tap(find.text('54%'));
    await tester.pumpAndSettle();
    expect(contextTaps, 1);

    tester.view.physicalSize = const Size(320, 640);
    await tester.pumpAndSettle();
    expect(find.text('对话'), findsNothing);
    expect(tester.getRect(model).width, greaterThan(90));
    expect(tester.takeException(), isNull);

    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await tester.pumpAndSettle();
    expect(tester.getRect(model).width, greaterThanOrEqualTo(44));
    expect(tester.takeException(), isNull);
    tester.platformDispatcher.clearTextScaleFactorTestValue();
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('开始听写'));
    await tester.pumpAndSettle();
    expect(speech.startCallCount, 1);
    expect(find.byTooltip('停止听写'), findsOneWidget);
    expect(find.byIcon(Icons.stop_rounded), findsOneWidget);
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

  testWidgets('the waveform opens an inline Apple session and restores the draft',
      (tester) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    final voice = _VoiceControllerHarness.create();
    final frames = StreamController<Uint8List>(onCancel: () async {});
    addTearDown(() => unawaited(frames.close()));
    voice.audio.audioFrames = frames.stream;
    final scope = ProviderContainer(overrides: [
      speechInputConfigProvider.overrideWith((ref) async =>
          const SpeechInputConfig.apple()),
      speechToTextServiceProvider.overrideWithValue(_FakeSpeechToTextService()),
      audioCaptureServiceProvider.overrideWithValue(_FakeAudioCaptureService()),
      conversationCaptureProvider.overrideWithValue((config) {
        expect(config.provider, 'apple');
        return voice.controller;
      }),
    ]);
    addTearDown(scope.dispose);
    await tester.pumpWidget(UncontrolledProviderScope(
      container: scope,
      child: MaterialApp(
        theme: AppTheme.light(),
        home: const Scaffold(body: ChatInput()),
      ),
    ));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('连续语音对话'));
    await tester.pump();
    await tester.pump();
    expect(find.byType(BottomSheet), findsNothing);
    expect(find.byTooltip('开始听写'), findsNothing);
    voice.speech.emitFinal('请等我想一想');
    await tester.pump();
    await tester.pump(const Duration(seconds: 6));
    expect(find.text('请等我想一想'), findsOneWidget);
    expect(find.byTooltip('完成并发送'), findsOneWidget);
    expect(voice.speech.finishCallCount, 0);
    await tester.tap(find.byTooltip('退出语音对话'));
    for (var i = 0; i < 4; i++) {
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(scope.read(textControllerProvider).text, '请等我想一想');
    expect(find.byTooltip('开始听写'), findsOneWidget);
  });

  testWidgets('chat input starts voice capture on tap and locks text editing',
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
    expect(
      tester
          .widget<TextField>(find.byKey(const ValueKey('chat-input-field')))
          .enabled,
      isFalse,
    );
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
    expect(tester.widget<FilledButton>(send).onPressed, isNull);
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
    expect(micDecoration.color, colors.workflowRunning.withValues(alpha: 0.16));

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

  testWidgets('chat input keeps second row reserved for context usage info', (
    tester,
  ) async {
    final container = ProviderContainer(
      overrides: [
        contextWindowSnapshotProvider.overrideWith(
          (ref) async => _contextSnapshot(0.54),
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

    expect(find.byKey(const ValueKey('chat-input-bottom-bar')), findsOneWidget);
    expect(find.text('54%'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('context-window-usage-indicator')),
      findsOneWidget,
    );
  });

  testWidgets('chat input shows current model chip before token usage', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    final preferences = await SharedPreferences.getInstance();
    final settingsRepository = AppSettingsRepository(
      preferences,
      localDefaultsLoader: () async => const LlmLocalDefaults(
        defaultProviderId: 'aigocode',
        defaultModelId: 'gpt-4o-mini',
        providers: [
          LlmProviderConfig(
            id: 'aigocode',
            name: 'AIGoCode',
            apiKey: 'key',
            baseUrl: 'https://api.aigocode.com/v1',
            models: [
              LlmProviderModel(id: 'gpt-4o-mini', name: ''),
            ],
          ),
        ],
      ),
    );
    final container = ProviderContainer(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(preferences),
        appSettingsRepositoryProvider.overrideWithValue(settingsRepository),
        contextWindowSnapshotProvider.overrideWith(
          (ref) async => _contextSnapshot(0.54),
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

    expect(find.byKey(const ValueKey('chat-input-model-chip')), findsOneWidget);
    expect(find.text('gpt-4o-mini'), findsOneWidget);
    expect(find.text('54%'), findsOneWidget);
  });

  testWidgets('chat input shows unconfigured model chip when no model selected',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    final preferences = await SharedPreferences.getInstance();
    final settingsRepository = AppSettingsRepository(
      preferences,
      localDefaultsLoader: () async => null,
    );
    final container = ProviderContainer(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(preferences),
        appSettingsRepositoryProvider.overrideWithValue(settingsRepository),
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

    expect(find.byKey(const ValueKey('chat-input-model-chip')), findsOneWidget);
    expect(find.text('未配置模型'), findsOneWidget);
  });

  testWidgets(
      'chat input model menu closes on outside tap without opening provider submenu',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    final preferences = await SharedPreferences.getInstance();
    final settingsRepository = AppSettingsRepository(
      preferences,
      localDefaultsLoader: () async => const LlmLocalDefaults(
        defaultProviderId: 'aigocode',
        defaultModelId: 'gpt-4o-mini',
        providers: [
          LlmProviderConfig(
            id: 'aigocode',
            name: 'AIGoCode',
            apiKey: 'key',
            baseUrl: 'https://api.aigocode.com/v1',
            models: [
              LlmProviderModel(id: 'gpt-4o-mini', name: ''),
              LlmProviderModel(id: 'gpt-5.4', name: ''),
            ],
          ),
          LlmProviderConfig(
            id: 'openai',
            name: 'OpenAI',
            apiKey: 'key',
            baseUrl: 'https://api.openai.com/v1',
            models: [
              LlmProviderModel(id: 'gpt-4.1', name: ''),
            ],
          ),
        ],
      ),
    );
    final container = ProviderContainer(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(preferences),
        appSettingsRepositoryProvider.overrideWithValue(settingsRepository),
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

    final editor = container.read(focusNodeProvider);
    editor.requestFocus();
    await tester.pump();
    expect(editor.hasFocus, isTrue);
    await tester.tap(find.byKey(const ValueKey('chat-input-model-chip')));
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('chat-input-model-menu')), findsOneWidget);
    expect(find.text('AIGoCode'), findsOneWidget);

    await tester.tapAt(const Offset(8, 8));
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('chat-input-model-menu')), findsNothing);
    expect(editor.hasFocus, isFalse);
    expect(find.text('AIGoCode'), findsNothing);
    final groupId = container.read(currentGroupProvider)?.id;
    container.read(modelPickerRequestProvider(groupId).notifier).state++;
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('chat-input-model-menu')), findsOneWidget);
    await tester.tapAt(const Offset(8, 8));
    await tester.pumpAndSettle();
    expect(container.read(messagesProvider), isEmpty);
  });

  testWidgets('chat input model chip updates immediately after selecting model',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    final preferences = await SharedPreferences.getInstance();
    final settingsRepository = AppSettingsRepository(
      preferences,
      localDefaultsLoader: () async => const LlmLocalDefaults(
        defaultProviderId: 'aigocode',
        defaultModelId: 'gpt-4o-mini',
        providers: [
          LlmProviderConfig(
            id: 'aigocode',
            name: 'AIGoCode',
            apiKey: 'key',
            baseUrl: 'https://api.aigocode.com/v1',
            models: [
              LlmProviderModel(id: 'gpt-4o-mini', name: ''),
              LlmProviderModel(id: 'gpt-5.4', name: ''),
            ],
          ),
          LlmProviderConfig(
            id: 'openai',
            name: 'OpenAI',
            apiKey: 'key',
            baseUrl: 'https://api.openai.com/v1',
            models: [
              LlmProviderModel(id: 'gpt-4.1', name: ''),
            ],
          ),
        ],
      ),
    );
    final container = ProviderContainer(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(preferences),
        appSettingsRepositoryProvider.overrideWithValue(settingsRepository),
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

    expect(find.text('gpt-4o-mini'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('chat-input-model-chip')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('gpt-5.4').last);
    await tester.pumpAndSettle();

    expect(find.text('gpt-5.4'), findsOneWidget);
    expect(find.text('gpt-4o-mini'), findsNothing);
    container.read(currentSessionRuntimeConfigProvider.notifier).state =
        SessionRuntimeConfig(
          groupId: 7,
          providerId: 'aigocode',
          modelId: 'retired-model',
          providerStyle: ChatTurnProviderStyle.openaiChatCompletions,
        );
    await tester.pumpAndSettle();
    expect(find.text('retired-model · 不可用'), findsOneWidget);
    expect(find.text('gpt-4o-mini'), findsNothing);
  });

  testWidgets(
      'chat input model chip updates immediately after switching provider and selecting model',
      (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 640);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    SharedPreferences.setMockInitialValues({});
    final preferences = await SharedPreferences.getInstance();
    final settingsRepository = AppSettingsRepository(
      preferences,
      localDefaultsLoader: () async => const LlmLocalDefaults(
        defaultProviderId: 'aigocode',
        defaultModelId: 'gpt-4o-mini',
        providers: [
          LlmProviderConfig(
            id: 'aigocode',
            name: 'AIGoCode',
            apiKey: 'key',
            baseUrl: 'https://api.aigocode.com/v1',
            models: [
              LlmProviderModel(id: 'gpt-4o-mini', name: ''),
            ],
          ),
          LlmProviderConfig(
            id: 'openai',
            name: 'OpenAI',
            apiKey: 'key',
            baseUrl: 'https://api.openai.com/v1',
            models: [
              LlmProviderModel(id: 'gpt-4o-mini', name: '同名模型'),
              LlmProviderModel(id: 'gpt-4.1', name: ''),
            ],
          ),
        ],
      ),
    );
    final container = ProviderContainer(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(preferences),
        appSettingsRepositoryProvider.overrideWithValue(settingsRepository),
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

    expect(find.text('gpt-4o-mini'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('chat-input-model-chip')));
    await tester.pumpAndSettle();
    final panel = find.descendant(
      of: find.byKey(const ValueKey('chat-input-model-menu')),
      matching: find.byType(AppSurface),
    );
    final width = tester.getSize(panel).width;
    expect(width, lessThanOrEqualTo(320));
    expect(find.byIcon(Icons.check_rounded), findsOneWidget);
    await tester.tap(find.text('AIGoCode').last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('OpenAI'));
    await tester.pumpAndSettle();
    expect(find.text('同名模型'), findsOneWidget);
    expect(find.byIcon(Icons.check_rounded), findsNothing);
    expect(tester.getSize(panel).width, width);
    await tester.tap(find.text('gpt-4.1').last);
    await tester.pumpAndSettle();

    expect(find.text('gpt-4.1'), findsOneWidget);
    expect(find.text('gpt-4o-mini'), findsNothing);
  });

  testWidgets(
      'chat input model menu opens on selected provider when it differs from default',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    final preferences = await SharedPreferences.getInstance();
    final settingsRepository = AppSettingsRepository(
      preferences,
      localDefaultsLoader: () async => const LlmLocalDefaults(
        defaultProviderId: 'aigocode',
        defaultModelId: 'gpt-4o-mini',
        providers: [
          LlmProviderConfig(
            id: 'aigocode',
            name: 'AIGoCode',
            apiKey: 'key',
            baseUrl: 'https://api.aigocode.com/v1',
            models: [
              LlmProviderModel(id: 'gpt-4o-mini', name: ''),
              LlmProviderModel(id: 'gpt-5.4', name: ''),
            ],
          ),
          LlmProviderConfig(
            id: 'openai',
            name: 'OpenAI',
            apiKey: 'key',
            baseUrl: 'https://api.openai.com/v1',
            models: [
              LlmProviderModel(id: 'gpt-4.1', name: ''),
            ],
          ),
        ],
      ),
    );
    final container = ProviderContainer(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(preferences),
        appSettingsRepositoryProvider.overrideWithValue(settingsRepository),
      ],
    );
    addTearDown(container.dispose);
    container.read(currentSessionRuntimeConfigProvider.notifier).state =
        SessionRuntimeConfig(
      groupId: SessionRuntimeConfigService.draftGroupId,
      providerId: 'openai',
      modelId: 'gpt-4.1',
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
    await tester.pump();

    expect(find.text('gpt-4.1'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('chat-input-model-chip')));
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('chat-input-model-menu')), findsOneWidget);
    expect(find.text('OpenAI'), findsOneWidget);
    expect(find.text('gpt-4.1'), findsNWidgets(2));
    expect(find.text('gpt-4o-mini'), findsNothing);
  });

  testWidgets(
      'chat input syncs draft session provider style after switching model provider',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    final preferences = await SharedPreferences.getInstance();
    final settingsRepository = AppSettingsRepository(
      preferences,
      localDefaultsLoader: () async => const LlmLocalDefaults(
        defaultProviderId: 'claude',
        defaultModelId: 'claude-sonnet',
        providers: [
          LlmProviderConfig(
            id: 'claude',
            name: 'Claude',
            apiKey: 'key',
            baseUrl: 'https://example.com/v1/messages',
            models: [
              LlmProviderModel(id: 'claude-sonnet', name: ''),
            ],
          ),
          LlmProviderConfig(
            id: 'openai',
            name: 'OpenAI',
            apiKey: 'key',
            baseUrl: 'https://api.openai.com/v1',
            models: [
              LlmProviderModel(id: 'gpt-4.1', name: ''),
            ],
          ),
        ],
      ),
    );
    final container = ProviderContainer(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(preferences),
        appSettingsRepositoryProvider.overrideWithValue(settingsRepository),
      ],
    );
    addTearDown(container.dispose);
    container.read(currentGroupProvider.notifier).state = ChatGroup(
      title: '新对话 1',
    );
    container.read(currentSessionRuntimeConfigProvider.notifier).state =
        SessionRuntimeConfig(
      groupId: SessionRuntimeConfigService.draftGroupId,
      providerId: 'claude',
      modelId: 'claude-sonnet',
      providerStyle: ChatTurnProviderStyle.anthropicMessages,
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
    await tester.pump();

    await tester.tap(find.byKey(const ValueKey('chat-input-model-chip')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Claude'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('OpenAI'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('gpt-4.1').last);
    await tester.pumpAndSettle();

    expect(
      container.read(currentSessionRuntimeConfigProvider)?.providerStyle,
      ChatTurnProviderStyle.openaiResponses,
    );
  });

  testWidgets(
      'chat input syncs persisted session runtime after switching model provider',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    final preferences = await SharedPreferences.getInstance();
    final settingsRepository = AppSettingsRepository(
      preferences,
      localDefaultsLoader: () async => const LlmLocalDefaults(
        defaultProviderId: 'claude',
        defaultModelId: 'claude-sonnet',
        providers: [
          LlmProviderConfig(
            id: 'claude',
            name: 'Claude',
            apiKey: 'key',
            baseUrl: 'https://example.com/v1/messages',
            models: [
              LlmProviderModel(id: 'claude-sonnet', name: ''),
            ],
          ),
          LlmProviderConfig(
            id: 'openai',
            name: 'OpenAI',
            apiKey: 'key',
            baseUrl: 'https://api.openai.com/v1',
            models: [
              LlmProviderModel(id: 'gpt-4.1', name: ''),
            ],
          ),
        ],
      ),
    );
    final container = ProviderContainer(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(preferences),
        appSettingsRepositoryProvider.overrideWithValue(settingsRepository),
      ],
    );
    addTearDown(container.dispose);
    container.read(currentGroupProvider.notifier).state = ChatGroup(
      id: 1,
      title: '已有对话',
    );
    container.read(currentSessionRuntimeConfigProvider.notifier).state =
        SessionRuntimeConfig(
      id: 1,
      groupId: 1,
      providerId: 'claude',
      modelId: 'claude-sonnet',
      providerStyle: ChatTurnProviderStyle.anthropicMessages,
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
    await tester.pump();

    await tester.tap(find.byKey(const ValueKey('chat-input-model-chip')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Claude'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('OpenAI'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('gpt-4.1').last);
    await tester.pumpAndSettle();

    expect(
      container.read(currentSessionRuntimeConfigProvider)?.providerStyle,
      ChatTurnProviderStyle.openaiResponses,
    );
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

    expect(find.byIcon(Icons.stop_rounded), findsOneWidget);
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

    expect(find.byIcon(Icons.stop_rounded), findsOneWidget);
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

    expect(find.byIcon(Icons.stop_rounded), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsNothing);

    await tester.tap(find.byType(FilledButton));
    expect(cancelCount, 1);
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

    for (final mode in SendMessageDispatchMode.values) {
      testWidgets(
          'explicit ${mode.name} preserves stop and model on narrow screens',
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
        expect(followUp, findsNothing);
        await tester.enterText(field, '补充资料');
        await tester.pump();
        expect(find.byKey(const ValueKey('chat-input-model-chip')),
            findsOneWidget);
        expect(find.byIcon(Icons.stop_rounded), findsOneWidget);
        expect(find.text('追加'), findsNothing);
        expect(find.byTooltip('追加要求'), findsOneWidget);
        await tester.tap(followUp);
        await tester.pumpAndSettle();
        expect(find.text('补充本轮'), findsOneWidget);
        expect(find.text('排到下一轮'), findsOneWidget);
        await tester.tap(find.text(steer ? '补充本轮' : '排到下一轮'));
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
        expect(find.textContaining(steer ? '补充待处理' : '已排到下一轮'),
            findsOneWidget);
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
        expect(find.textContaining(steer ? '正在加入本轮' : '下一轮待发送'),
            findsOneWidget);
        queue.acknowledge(claimed);
        await tester.pumpAndSettle();
        expect(delivering, findsNothing);
        expect(find.textContaining(steer ? '已加入本轮' : '下一轮已发送'),
            findsOneWidget);
        await tester.pump(const Duration(seconds: 5));
        await tester.pumpAndSettle();
        expect(queue.entriesForGroup(1), isEmpty);
        expect(followUp, findsNothing);
        expect(find.byIcon(Icons.stop_rounded), findsOneWidget);
      });
    }

    for (final withdrawn in [false, true]) {
      testWidgets(
          'recover ${withdrawn ? "withdrawn" : "failed"} input only in '
          'its original empty composer', (tester) async {
        final scope = await pumpInput(tester, phase: ChatSendPhase.executingTool);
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
          await tester.tap(find.byTooltip('撤回追加'));
        } else {
          queue.reject(queue.takeNextTurn(1));
        }
        await tester.pumpAndSettle();
        expect(find.textContaining(withdrawn ? '追加已取消' : '追加发送失败'),
            findsOneWidget);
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

    testWidgets('queue-only menu does not send if confirmation intervenes',
        (tester) async {
      final scope = await pumpInput(tester,
          phase: ChatSendPhase.preparing,
          capabilities: const ChatBackendCapabilities(
              canStop: true, canQueueInput: true));
      await tester.enterText(field, '稍后再发');
      await tester.pump();
      await tester.tap(followUp);
      await tester.pumpAndSettle();
      expect(find.text('补充本轮'), findsNothing);
      scope
          .read(selectedChatSendNotifierProvider)
          .setPhase(ChatSendPhase.awaitingConfirmation);
      await tester.pump();
      await tester.tap(find.text('排到下一轮'));
      await tester.pumpAndSettle();
      expect(followUp, findsNothing);
      tester.widget<TextField>(field).onSubmitted!('稍后再发');
      await tester.pump();
      expect(recorder.sentRequests, isEmpty);
      expect(scope.read(textControllerProvider).text, '稍后再发');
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

    await tester.enterText(
        find.byKey(const ValueKey('chat-input-field')), '/ver');
    await tester.pump();

    expect(find.byKey(const ValueKey('chat-input-skill-suggestions')),
        findsOneWidget);
    expect(find.text('verify'), findsOneWidget);

    await tester.tap(find.text('verify'));
    await tester.pump();

    final textField = tester.widget<TextField>(
      find.byKey(const ValueKey('chat-input-field')),
    );
    expect(textField.controller?.text, '/verify ');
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
                supportsImageInput: false,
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
  _RecordingAttachmentStorageService()
      : super(
          resolveRootDirectory: () async => Directory.systemTemp,
        );

  final List<ChatAttachment> receivedAttachments = [];

  @override
  Future<ChatAttachment> persistSelectedImage({
    required ChatAttachment attachment,
  }) async {
    receivedAttachments.add(attachment);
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

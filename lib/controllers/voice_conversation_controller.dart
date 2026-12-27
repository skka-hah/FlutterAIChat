import 'dart:async';

import 'package:flutter/widgets.dart';

import '../models/speech/speech_input_state.dart';
import '../services/speech/speech_output.dart';
import 'voice_input_controller.dart';

/// Microphone and loudspeaker are never active at the same time.
enum VoiceConversationPhase { ready, connecting, listening, waiting, speaking }

/// Explicitly started, half-duplex conversation. Each utterance owns a fresh
/// recognition session. Closing or interrupting invalidates all late callbacks.
class VoiceConversationController extends ChangeNotifier {
  VoiceConversationController({
    required this.capture,
    required this.send,
    required this.cancelTurn,
    required this.output,
    this.endOfSpeech = const Duration(milliseconds: 1200),
    this.listenLimit = const Duration(seconds: 40),
  });

  /// Creates an isolated recognizer and a scratch composer for one utterance.
  final VoiceInputController Function() capture;

  /// Returns only the completed answer to this utterance.
  final Future<String?> Function(String text) send;

  /// Cancels only the active execution started by this conversation.
  final VoidCallback cancelTurn;

  /// Playback shared with the read-aloud button.
  final SpeechOutput output;

  /// Delay after a confirmed segment to allow another sentence.
  final Duration endOfSpeech;

  /// Maximum duration of one open microphone attempt.
  final Duration listenLimit;

  VoiceInputController? _input;
  Timer? _deadline;
  Timer? _silence;
  int _epoch = 0;
  bool _disposed = false;

  /// Current microphone, generation or playback state.
  VoiceConversationPhase get phase => _phase;
  VoiceConversationPhase _phase = VoiceConversationPhase.ready;

  /// Visible transcript or a short explanation of why the session stopped.
  String get caption => _caption;
  String _caption = '';

  void _show(VoiceConversationPhase phase, String caption) {
    _phase = phase;
    _caption = caption;
    if (!_disposed) notifyListeners();
  }

  /// Begin listening after explicit consent or completed playback.
  Future<void> start() async {
    if (_disposed || _phase != VoiceConversationPhase.ready) return;
    final epoch = ++_epoch;
    _show(VoiceConversationPhase.connecting, '');
    try {
      await output.stop();
      if (epoch != _epoch) return;
      final input = _input = capture();
      input.addListener(_onTranscript);
      _deadline = Timer(listenLimit, () {
        unawaited(pause('已暂停收音，请重新开始。'));
      });
      await input.pressStart();
    } catch (_) {
      if (epoch == _epoch) await pause('无法开始收音，请检查语音服务。');
    }
  }

  void _onTranscript() {
    final input = _input;
    if (input == null) return;
    final state = input.state;
    if (state.phase == SpeechInputPhase.error) {
      unawaited(pause(state.errorMessage == 'microphone_permission_denied'
          ? '未获得麦克风权限。'
          : '识别中断，请重新开始。'));
      return;
    }
    if (!state.isListening) {
      _silence?.cancel();
      return;
    }
    _show(VoiceConversationPhase.listening, state.draftText);
    _silence?.cancel();
    // Partial text is preview-only. A later partial cancels the send timer.
    final finalText = input.confirmedTranscript;
    if (finalText.isEmpty || state.draftText.trim() != finalText) return;
    _silence = Timer(endOfSpeech, () => unawaited(_answer(finalText, _epoch)));
  }

  Future<void> _answer(String text, int epoch) async {
    _show(VoiceConversationPhase.waiting, text);
    try {
      await _releaseInput();
      if (_epoch != epoch) return;
      final response = await send(text);
      if (_epoch != epoch) return;
      if (response == null || response.trim().isEmpty) {
        await pause('请回到聊天查看结果或继续确认。');
        return;
      }
      _show(VoiceConversationPhase.speaking, response);
      final completed = await output.play(this, response);
      if (_epoch != epoch) return;
      if (!completed) {
        await pause('朗读已停止。');
        return;
      }
      _show(VoiceConversationPhase.ready, '');
      await start();
    } catch (_) {
      if (_epoch == epoch) await pause('语音对话已暂停，请回到聊天查看。');
    }
  }

  Future<void> _releaseInput() async {
    _silence?.cancel();
    _deadline?.cancel();
    final input = _input;
    _input = null;
    if (input == null) return;
    input.removeListener(_onTranscript);
    // close() synchronously invalidates recognition callbacks, including any
    // permission prompt still open. The scratch text never enters a draft.
    try {
      await input.close();
    } finally {
      input.textController.dispose();
      input.dispose();
    }
  }

  /// Cut off playback and return directly to listening.
  Future<void> interrupt() async {
    if (_phase != VoiceConversationPhase.speaking) return;
    final epoch = _epoch + 1;
    await pause();
    if (_epoch == epoch) await start();
  }

  /// Halt all audio. Restarting after a pause requires another explicit tap.
  Future<void> pause([String reason = '']) async {
    _epoch++;
    if (_phase == VoiceConversationPhase.waiting) cancelTurn();
    _show(VoiceConversationPhase.ready, reason);
    await Future.wait([_releaseInput(), output.stop(owner: this)]);
  }

  @override
  void dispose() {
    _disposed = true;
    unawaited(pause());
    super.dispose();
  }
}

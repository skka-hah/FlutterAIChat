import 'dart:async';

import 'package:flutter/foundation.dart';

import '../models/speech/speech_input_state.dart';
import '../services/speech/speech_output.dart';
import 'voice_input_controller.dart';

/// A pause never doubles as permission to send a turn.
enum VoiceConversationPhase {
  ready,
  connecting,
  listening,
  finalizing,
  waiting,
  speaking,
}

/// Half-duplex conversation. Only an explicit submit can cross from microphone
/// input to a chat turn, after recognition has flushed its final sentence.
class VoiceConversationController extends ChangeNotifier {
  VoiceConversationController({
    required this.capture,
    required this.send,
    required this.cancelTurn,
    required this.output,
    this.listenLimit = const Duration(minutes: 2),
  });

  /// Creates a fresh recognizer and a scratch editor for each capture.
  final VoiceInputController Function() capture;

  /// A null result means the turn was accepted but has no playable answer.
  /// Throw if the request could not be submitted.
  final Future<String?> Function(String text) send;

  /// Cancels only the active execution started by this conversation.
  final VoidCallback cancelTurn;

  /// Playback shared with the read-aloud button.
  final SpeechOutput output;

  /// Inactivity conserves microphone time without submitting any speech.
  final Duration listenLimit;

  VoiceInputController? _input;
  Future<void>? _finishing;
  Timer? _deadline;
  int _epoch = 0;
  bool _disposed = false;
  String _saved = '';
  bool _needsReview = false;

  /// Current microphone, generation or playback state.
  VoiceConversationPhase get phase => _phase;
  VoiceConversationPhase _phase = VoiceConversationPhase.ready;

  /// Live level of the current capture, normalized to the range [0, 1].
  ValueListenable<double>? get inputLevel => _input?.inputLevel;

  /// Saved phrases plus the current recognition preview, never the answer.
  String get pendingText => '$_saved${_input?.textController.text ?? ''}';

  /// Optional feedback about an interruption or a required transcript review.
  String? get notice => _notice;
  String? _notice;

  /// Return to the editable composer when a phrase could not be confirmed.
  bool get needsReview => _needsReview;

  /// A spoken phrase can be finalized or a confirmed paused draft submitted.
  bool get canSubmit =>
      !_needsReview &&
      (_phase == VoiceConversationPhase.listening ||
          (_phase == VoiceConversationPhase.ready && _saved.isNotEmpty));

  void _show(VoiceConversationPhase phase, [String? notice]) {
    if (_disposed) return;
    _phase = phase;
    _notice = notice;
    notifyListeners();
  }

  /// Start on entering voice mode, resuming, or completing a spoken answer.
  Future<void> start() async {
    if (_disposed || _needsReview || _phase != VoiceConversationPhase.ready) {
      return;
    }
    final epoch = ++_epoch;
    _show(VoiceConversationPhase.connecting);
    try {
      await output.stop();
      if (epoch != _epoch) return;
      final input = _input = capture();
      input.addListener(_onTranscript);
      _resetDeadline();
      await input.pressStart();
    } catch (_) {
      if (epoch == _epoch) await pause('无法开始收音，请重试。');
    }
  }

  void _resetDeadline() {
    _deadline?.cancel();
    _deadline = Timer(listenLimit, () => unawaited(pause('已暂停收音')));
  }

  void _onTranscript() {
    final state = _input?.state;
    if (state == null || _disposed) return;
    if (state.phase == SpeechInputPhase.error ||
        state.phase == SpeechInputPhase.idle) {
      unawaited(pause(voiceInputFailureMessage(state.errorMessage)));
    } else if (state.isListening) {
      _resetDeadline();
      _show(VoiceConversationPhase.listening);
    } else if (state.phase == SpeechInputPhase.finalizing) {
      _show(VoiceConversationPhase.finalizing);
    }
  }

  /// Stop accepting audio, then collect any text delivered by finishSession.
  /// A pause or exit can invalidate a submit while sharing its pending flush.
  Future<void> _finishCapture() {
    _deadline?.cancel();
    final pending = _finishing;
    if (pending != null) return pending;
    final input = _input;
    if (input == null) return Future.value();
    input.removeListener(_onTranscript);
    return _finishing = _collect(input).whenComplete(() => _finishing = null);
  }

  Future<void> _collect(VoiceInputController input) async {
    try {
      if (input.state.isListening) await input.releaseStop();
    } catch (_) {
      _needsReview = true;
      _notice = '收音中断，请核对草稿。';
    } finally {
      final segment = input.textController.text.trim();
      _saved += segment;
      _input = null;
      if (segment != input.state.committedText ||
          input.state.phase == SpeechInputPhase.error && _saved.isNotEmpty) {
        _needsReview = true;
      }
      if (_saved.isEmpty) _needsReview = false;
      _notice ??= voiceInputFailureMessage(input.state.errorMessage);
      try {
        await input.close();
      } catch (_) {
        _needsReview = _saved.isNotEmpty;
        _notice = '收音中断，请核对草稿。';
      } finally {
        input.textController.dispose();
        input.dispose();
      }
    }
  }

  String? get _pauseNotice => _needsReview ? '识别未完成，请核对草稿后再发送。' : _notice;

  /// Send exactly once, including finals delivered after the button was tapped.
  Future<void> submit() async {
    if (_disposed || !canSubmit) return;
    final epoch = ++_epoch;
    _show(VoiceConversationPhase.finalizing);
    await _finishCapture();
    if (epoch != _epoch) return;
    if (_saved.isEmpty || _needsReview) {
      _show(VoiceConversationPhase.ready, _pauseNotice ?? '没听清，请再说一次。');
      return;
    }

    final text = _saved;
    _saved = '';
    _show(VoiceConversationPhase.waiting);
    try {
      final response = await send(text);
      if (_epoch != epoch) return;
      if (response == null || response.trim().isEmpty) {
        _show(VoiceConversationPhase.ready, '请查看对话或继续确认。');
        return;
      }
      _show(VoiceConversationPhase.speaking);
      final completed = await output.play(this, response);
      if (_epoch != epoch) return;
      if (!completed) {
        _show(VoiceConversationPhase.ready, '朗读已停止');
        return;
      }
      _show(VoiceConversationPhase.ready);
      await start();
    } catch (_) {
      if (_epoch != epoch) return;
      if (_phase == VoiceConversationPhase.waiting) {
        _saved = text;
        _show(VoiceConversationPhase.ready, '未能发送，已保留文字。');
      } else {
        _show(VoiceConversationPhase.ready, '朗读中断，请查看回答。');
      }
    }
  }

  /// Cut off playback and return directly to listening.
  Future<void> interrupt() async {
    if (_phase != VoiceConversationPhase.speaking) return;
    final epoch = _epoch + 1;
    await pause();
    if (_epoch == epoch) await start();
  }

  /// Preserve unsent words. Restarting after a pause needs an explicit tap.
  Future<void> pause([String? reason]) async {
    if (_disposed) return;
    final epoch = ++_epoch;
    if (_phase == VoiceConversationPhase.waiting) {
      cancelTurn();
      _phase = VoiceConversationPhase.ready;
    }
    if (_input != null) _show(VoiceConversationPhase.finalizing);
    await Future.wait([_finishCapture(), output.stop(owner: this)]);
    if (_epoch == epoch) {
      _show(VoiceConversationPhase.ready, _pauseNotice ?? reason);
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _epoch++;
    _deadline?.cancel();
    if (_phase == VoiceConversationPhase.waiting) cancelTurn();
    unawaited(_finishCapture());
    unawaited(output.stop(owner: this));
    super.dispose();
  }
}

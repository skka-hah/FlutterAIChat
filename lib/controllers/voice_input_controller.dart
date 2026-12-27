import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/widgets.dart';

import '../models/speech/speech_input_config.dart';
import '../models/speech/speech_input_state.dart';
import '../services/audio/audio_capture_service.dart';
import '../services/speech/speech_to_text_service.dart';

class VoiceInputController extends ChangeNotifier {
  final TextEditingController textController;
  final SpeechInputConfig? _speechInputConfig;
  final SpeechToTextService _speechToTextService;
  final AudioCaptureService _audioCaptureService;

  StreamSubscription<String>? _partialSubscription;
  StreamSubscription<String>? _finalSubscription;
  StreamSubscription<Object>? _errorSubscription;
  StreamSubscription<Uint8List>? _audioFrameSubscription;

  SpeechInputState _state;
  String _pendingFinalText = '';
  final List<String> _finalizedSegments = <String>[];
  TextSelection? _speechInsertionSelection;
  TextEditingValue _original = TextEditingValue.empty;
  String _lastPreview = '';
  int _attempt = 0;
  Future<void>? _starting;
  bool _capturing = false;
  bool _failed = false;
  bool _isClosed = false;
  bool _resourcesReleased = false;

  VoiceInputController({
    required this.textController,
    required SpeechInputConfig? speechInputConfig,
    required SpeechToTextService speechToTextService,
    required AudioCaptureService audioCaptureService,
  })  : _speechInputConfig = speechInputConfig,
        _speechToTextService = speechToTextService,
        _audioCaptureService = audioCaptureService,
        _state = SpeechInputState(
          isConfigured: speechInputConfig?.isValid ?? false,
        );

  SpeechInputState get state => _state;

  /// Recognition segments confirmed by the provider, excluding live drafts.
  String get confirmedTranscript => _pendingFinalText.trim();

  /// Restore this edit if the owning conversation changes during recognition.
  TextEditingValue? get inputBeforeRecording {
    if (_speechInsertionSelection == null || !_state.isSessionActive) {
      return null;
    }
    return textController.text == _lastPreview
        ? _original
        : textController.value;
  }

  @override
  void notifyListeners() {
    if (!_isClosed && hasListeners) {
      super.notifyListeners();
    }
  }

  @override
  void dispose() {
    _isClosed = true;
    super.dispose();
  }

  /// Releases async speech/audio resources owned by this controller.
  Future<void> close({bool closeServices = true}) async {
    if (_resourcesReleased) {
      return;
    }
    _isClosed = true;
    await _disposeResources(closeServices: closeServices);
  }

  Future<void> pressStart() async {
    if (_isClosed) {
      throw StateError('voice_input_controller_closed');
    }
    if (_state.isSessionActive) return;
    final attempt = ++_attempt;
    _failed = false;
    final starting = _starting = _startRecording(attempt);
    try {
      await starting;
    } catch (_) {
      if (!_isClosed && attempt == _attempt) {
        _failed = true;
        _starting = null;
        await releaseStop();
      }
    } finally {
      if (_starting == starting) _starting = null;
    }
  }

  Future<void> _startRecording(int attempt) async {
    final config = _speechInputConfig;
    if (config == null || !config.isValid) {
      _state = _state.copyWith(
        phase: SpeechInputPhase.error,
        errorMessage: 'speech_input_unavailable',
        isConfigured: false,
      );
      notifyListeners();
      return;
    }

    _original = textController.value;
    _lastPreview = _original.text;
    _speechInsertionSelection = _original.selection.isValid
        ? _original.selection
        : TextSelection.collapsed(offset: _original.text.length);
    _state = _state.copyWith(
      phase: SpeechInputPhase.requestingPermission,
      clearErrorMessage: true,
      clearDraftRange: true,
      draftText: '',
      committedText: '',
      isConfigured: true,
    );
    notifyListeners();
    _pendingFinalText = '';
    _finalizedSegments.clear();
    final granted = await _audioCaptureService.requestPermission();
    if (_isClosed || attempt != _attempt) return;
    if (!granted) {
      _state = _state.copyWith(
        phase: SpeechInputPhase.error,
        errorMessage: 'microphone_permission_denied',
        hasPermission: false,
      );
      notifyListeners();
      return;
    }

    _state = _state.copyWith(
      phase: SpeechInputPhase.connecting,
      hasPermission: true,
      clearErrorMessage: true,
    );
    notifyListeners();

    await _partialSubscription?.cancel();
    await _finalSubscription?.cancel();
    await _errorSubscription?.cancel();
    await _audioFrameSubscription?.cancel();
    if (_isClosed || _state.phase != SpeechInputPhase.connecting) return;

    _partialSubscription = _speechToTextService.partialResults.listen((text) {
      if (_isClosed || attempt != _attempt) return;
      _showPreview(_composeDraftText(partialText: text));
    });
    _finalSubscription = _speechToTextService.finalResults.listen((text) {
      if (_isClosed || attempt != _attempt) return;
      final normalized = text.trim();
      if (normalized.isEmpty) return;
      _finalizedSegments.add(normalized);
      _pendingFinalText = _finalizedSegments.join();
      _showPreview(_pendingFinalText);
    });
    _errorSubscription = _speechToTextService.errors.listen((_) {
      _interrupt(attempt);
    });

    await _speechToTextService.startSession();
    if (_isClosed || _state.phase != SpeechInputPhase.connecting) return;
    _audioFrameSubscription = _audioCaptureService.audioFrames.listen((frame) {
      if (_isClosed || attempt != _attempt) return;
      unawaited(_speechToTextService.sendAudioFrame(frame).catchError(
            (Object error) => _interrupt(attempt),
          ));
    }, onError: (Object error) => _interrupt(attempt));
    _capturing = true;
    await _audioCaptureService.start(sampleRate: config.sampleRate);
    if (_isClosed || _state.phase != SpeechInputPhase.connecting) return;
    _state = _state.copyWith(
      phase: SpeechInputPhase.listening,
      clearErrorMessage: true,
    );
    notifyListeners();
  }

  void _interrupt(int attempt) {
    if (_isClosed || attempt != _attempt) return;
    _failed = true;
    unawaited(releaseStop());
  }

  void _showPreview(String text) {
    // Ignore callbacks after another action has replaced this draft.
    if (textController.text != _lastPreview) return;
    _state = _state.copyWith(draftText: text);
    _applySpeechTextToComposer(text);
    notifyListeners();
  }

  Future<void> releaseStop() async {
    if (_isClosed ||
        !_state.isSessionActive ||
        _state.phase == SpeechInputPhase.finalizing) {
      return;
    }
    if (_state.phase == SpeechInputPhase.requestingPermission) {
      _commitFinalTranscript();
      return;
    }

    _state = _state.copyWith(phase: SpeechInputPhase.finalizing);
    notifyListeners();
    try {
      // A stop during connection must not open the microphone afterwards.
      await _starting;
    } catch (_) {
      _failed = true;
    }
    if (_isClosed) return;
    if (_capturing) {
      _capturing = false;
      try {
        await _audioCaptureService.stop();
      } catch (_) {
        _failed = true;
      }
    }
    await _audioFrameSubscription?.cancel();
    _audioFrameSubscription = null;
    if (_isClosed) return;
    try {
      await _speechToTextService.finishSession();
    } catch (_) {
      _failed = true;
    }
    // Flush any confirmed sentence already queued on the service streams.
    await Future<void>.delayed(Duration.zero);
    if (!_isClosed) _commitFinalTranscript();
  }

  void _commitFinalTranscript() {
    _attempt++;
    final unchanged = textController.text == _lastPreview;
    final finalText = unchanged ? _pendingFinalText.trim() : '';
    final needsReview = unchanged && _state.draftText != finalText;
    if (unchanged && _state.draftText.isEmpty) {
      textController.value = _original;
    }

    _pendingFinalText = '';
    _finalizedSegments.clear();
    _original = TextEditingValue.empty;
    _lastPreview = '';
    _speechInsertionSelection = null;
    _state = _state.copyWith(
      phase: _failed ? SpeechInputPhase.error : SpeechInputPhase.idle,
      draftText: '',
      committedText: finalText,
      clearDraftRange: true,
      errorMessage: needsReview
          ? 'speech_input_incomplete'
          : _failed
              ? 'speech_input_failed'
              : null,
      clearErrorMessage: !_failed && !needsReview,
    );
    notifyListeners();
  }

  Future<void> _disposeResources({required bool closeServices}) async {
    if (_resourcesReleased) {
      return;
    }
    _resourcesReleased = true;
    await _audioFrameSubscription?.cancel();
    _audioFrameSubscription = null;
    await _partialSubscription?.cancel();
    _partialSubscription = null;
    await _finalSubscription?.cancel();
    _finalSubscription = null;
    await _errorSubscription?.cancel();
    _errorSubscription = null;
    if (closeServices) {
      await Future.wait(
          [_audioCaptureService.dispose(), _speechToTextService.close()]);
    }
  }

  String _composeDraftText({required String partialText}) {
    final normalized = partialText.trim();
    if (_finalizedSegments.isEmpty) {
      return normalized;
    }
    if (normalized.isEmpty) {
      return _finalizedSegments.join();
    }
    return '${_finalizedSegments.join()}$normalized';
  }

  void _applySpeechTextToComposer(String speechText) {
    final selection = _speechInsertionSelection;
    if (selection == null) {
      return;
    }

    final start = selection.start.clamp(0, _original.text.length);
    final end = selection.end.clamp(0, _original.text.length);
    final normalizedStart = start <= end ? start : end;
    final normalizedEnd = start <= end ? end : start;
    final nextText =
        _original.text.replaceRange(normalizedStart, normalizedEnd, speechText);
    final caretOffset = normalizedStart + speechText.length;
    _state = _state.copyWith(
      draftRangeStart: normalizedStart,
      draftRangeEnd: normalizedStart + speechText.length,
    );
    _lastPreview = nextText;
    textController.value = TextEditingValue(
      text: nextText,
      selection: TextSelection.collapsed(offset: caretOffset),
    );
  }
}

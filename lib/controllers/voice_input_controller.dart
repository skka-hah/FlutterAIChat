import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/widgets.dart';
import 'package:flutter/services.dart';
import 'package:flutter/foundation.dart';

import '../models/speech/speech_input_config.dart';
import '../models/speech/speech_input_state.dart';
import '../services/audio/audio_capture_service.dart';
import '../services/speech/speech_to_text_service.dart';
import '../utils/logger.dart';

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
  bool _editing = false;
  bool get _failed => _failureStage != null;
  int _frames = 0;
  int _bytes = 0;
  int _partials = 0;
  int _peak = 0;
  final _level = ValueNotifier<double>(0);

  /// Latest normalized PCM level. Updating this never rebuilds the text field.
  ValueListenable<double> get inputLevel => _level;
  String? _deviceNotice;
  String? _failureStage;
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

  /// Restore this edit if the owning conversation changes during recognition.
  TextEditingValue? get inputBeforeRecording {
    if (_speechInsertionSelection == null || !_state.isSessionActive) {
      return null;
    }
    return !_editing && textController.text == _lastPreview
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
    _level.dispose();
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
    _frames = _bytes = _partials = _peak = 0;
    _editing = false;
    _failureStage = null;
    _deviceNotice = null;
    _level.value = 0;
    Logger.i('SpeechInput', 'speech.input.requested');
    final starting = _starting = _startRecording(attempt);
    try {
      await starting;
    } catch (error) {
      if (!_isClosed && attempt == _attempt) {
        _recordFailure(_capturing ? 'recorder' : _state.phase.name, error);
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
      Logger.w('SpeechInput', 'speech.input.permission_denied');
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
      _partials++;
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
    _errorSubscription = _speechToTextService.errors.listen((error) {
      _interrupt(attempt, 'recognition', error);
    });

    await _speechToTextService.startSession();
    if (_isClosed || _state.phase != SpeechInputPhase.connecting) return;
    _audioFrameSubscription = _audioCaptureService.audioFrames.listen((frame) {
      if (_isClosed || attempt != _attempt || frame.isEmpty) return;
      _frames++;
      _bytes += frame.length;
      // Measure level without retaining or logging any samples.
      var peak = 0;
      final pcm = ByteData.sublistView(frame);
      for (var offset = 0; offset + 1 < frame.length; offset += 2) {
        final level = pcm.getInt16(offset, Endian.little).abs();
        if (level > peak) peak = level;
      }
      if (peak > _peak) _peak = peak;
      _level.value = math.sqrt(peak / 32768);
      if (_frames == 1) Logger.i('SpeechInput', 'speech.input.first_frame');
      unawaited(_speechToTextService.sendAudioFrame(frame).catchError(
            (Object error) => _interrupt(attempt, 'send', error),
          ));
    }, onError: (Object error) => _interrupt(attempt, 'recorder', error));
    _capturing = true;
    await _audioCaptureService.start(sampleRate: config.sampleRate);
    if (_isClosed || _state.phase != SpeechInputPhase.connecting) return;
    Logger.i('SpeechInput', 'speech.input.listening');
    _state = _state.copyWith(
      phase: SpeechInputPhase.listening,
      clearErrorMessage: true,
    );
    notifyListeners();
  }

  void _recordFailure(String stage, Object error) {
    if (_failed) return;
    _failureStage = stage;
    final service = _speechToTextService;
    final onDevice = _speechInputConfig?.provider == 'apple' ||
        service is RoutedSpeechService && service.isOnDevice;
    if (error is IncompleteSpeechHandoff) {
      _deviceNotice = 'speech_input_incomplete';
    } else if (onDevice && stage != 'recorder') {
      final code = error is PlatformException ? error.code : null;
      _deviceNotice = switch (code) {
        'downloadable' ||
        'downloading' ||
        'denied' ||
        'unsupported' =>
          'apple_$code',
        'no_speech' => 'speech_no_match',
        _ => 'apple_failed',
      };
    }
    // Raw errors may include provider responses, URLs or credentials.
    Logger.runtime('SpeechInput', 'speech.input.failed',
        level: LogLevel.warning,
        data: {'stage': stage, 'type': error.runtimeType.toString()});
  }

  void _interrupt(int attempt, String stage, Object error) {
    if (_isClosed || attempt != _attempt) return;
    _recordFailure(stage, error);
    unawaited(releaseStop());
  }

  void _showPreview(String text) {
    // Ignore callbacks after another action has replaced this draft.
    if (_editing || textController.text != _lastPreview) return;
    _state = _state.copyWith(draftText: text);
    _applySpeechTextToComposer(text);
    notifyListeners();
  }

  /// Hand the visible draft and caret to the editor immediately. A final
  /// transcript delivered while audio drains must not replace a manual edit.
  Future<void> stopForEditing() {
    _editing = true;
    return releaseStop();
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

    final wasListening = _state.isListening;
    _state = _state.copyWith(phase: SpeechInputPhase.finalizing);
    notifyListeners();
    try {
      // A stop during connection must not open the microphone afterwards.
      await _starting;
    } catch (error) {
      _recordFailure(_capturing ? 'recorder' : 'connecting', error);
    }
    if (_isClosed) return;
    if (_capturing) {
      _capturing = false;
      try {
        await _audioCaptureService.stop();
      } catch (error) {
        _recordFailure('recorder', error);
      }
    }
    await _audioFrameSubscription?.cancel();
    _audioFrameSubscription = null;
    if (_isClosed) return;
    try {
      await _speechToTextService.finishSession();
    } catch (error) {
      _recordFailure('finish', error);
    }
    // Flush any confirmed sentence already queued on the service streams.
    await Future<void>.delayed(Duration.zero);
    if (!_isClosed) _commitFinalTranscript(wasListening: wasListening);
  }

  void _commitFinalTranscript({bool wasListening = false}) {
    _attempt++;
    _level.value = 0;
    final unchanged = !_editing && textController.text == _lastPreview;
    final finalText = unchanged ? _pendingFinalText.trim() : '';
    final needsReview = unchanged && _state.draftText != finalText;
    final notice = switch (_failureStage) {
      _ when needsReview => 'speech_input_incomplete',
      'recorder' => 'speech_capture_failed',
      _ when _deviceNotice != null => _deviceNotice,
      'connecting' => 'speech_connection_failed',
      _ when _failed => 'speech_input_failed',
      _ when wasListening && unchanged && _state.draftText.isEmpty =>
        _peak > 0 ? 'speech_no_match' : 'speech_no_audio',
      _ => null,
    };
    Logger.runtime('SpeechInput', 'speech.input.stopped', data: {
      'frames': _frames,
      'bytes': _bytes,
      'peak': _peak,
      'partials': _partials,
      'finals': _finalizedSegments.length,
      'editorChanged': !unchanged,
      if (notice != null) 'notice': notice,
    });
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
      errorMessage: notice,
      clearErrorMessage: notice == null,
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

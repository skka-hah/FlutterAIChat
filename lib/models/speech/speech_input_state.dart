enum SpeechInputPhase {
  idle,
  requestingPermission,
  connecting,
  listening,
  finalizing,
  error,
}

class SpeechInputState {
  /// Current lifecycle phase for one voice input attempt.
  final SpeechInputPhase phase;

  /// Realtime speech draft text shown before the final transcript is committed.
  final String draftText;

  /// Final transcript committed by the latest completed speech session.
  final String committedText;

  /// Start offset of the current inline speech draft range inside the composer.
  final int? draftRangeStart;

  /// End offset of the current inline speech draft range inside the composer.
  final int? draftRangeEnd;

  /// User-visible error message for the latest failed attempt, if any.
  final String? errorMessage;

  /// Whether the current runtime instance exposes a usable speech config.
  final bool isConfigured;

  /// Whether microphone permission is currently granted for the session.
  final bool hasPermission;

  const SpeechInputState({
    this.phase = SpeechInputPhase.idle,
    this.draftText = '',
    this.committedText = '',
    this.draftRangeStart,
    this.draftRangeEnd,
    this.errorMessage,
    this.isConfigured = false,
    this.hasPermission = false,
  });

  bool get isListening => phase == SpeechInputPhase.listening;
  bool get isSessionActive =>
      phase == SpeechInputPhase.requestingPermission ||
      phase == SpeechInputPhase.connecting ||
      phase == SpeechInputPhase.listening ||
      phase == SpeechInputPhase.finalizing;
  bool get hasDraftRange =>
      draftRangeStart != null &&
      draftRangeEnd != null &&
      draftRangeEnd! >= draftRangeStart!;

  SpeechInputState copyWith({
    SpeechInputPhase? phase,
    String? draftText,
    String? committedText,
    int? draftRangeStart,
    int? draftRangeEnd,
    String? errorMessage,
    bool clearErrorMessage = false,
    bool clearDraftRange = false,
    bool? isConfigured,
    bool? hasPermission,
  }) {
    return SpeechInputState(
      phase: phase ?? this.phase,
      draftText: draftText ?? this.draftText,
      committedText: committedText ?? this.committedText,
      draftRangeStart:
          clearDraftRange ? null : draftRangeStart ?? this.draftRangeStart,
      draftRangeEnd:
          clearDraftRange ? null : draftRangeEnd ?? this.draftRangeEnd,
      errorMessage:
          clearErrorMessage ? null : errorMessage ?? this.errorMessage,
      isConfigured: isConfigured ?? this.isConfigured,
      hasPermission: hasPermission ?? this.hasPermission,
    );
  }
}

/// Shared actionable feedback for dictation and conversation.
String? voiceInputFailureMessage(String? code) => switch (code) {
      'microphone_permission_denied' => '未获得麦克风权限，请检查系统设置',
      'speech_connection_failed' => '连接语音识别服务失败，请检查网络后重试',
      'speech_capture_failed' => '录音中断，请检查麦克风或耳机后重试',
      'speech_no_audio' => '没有收到声音，请检查麦克风或耳机后重试',
      'speech_no_match' => '未识别出文字，请等显示「正在聆听」后再说话',
      'speech_input_failed' => '听写中断，请检查草稿后重试',
      'speech_input_incomplete' => '已保留听写草稿，请核对后再发送',
      'apple_downloadable' || 'apple_downloading' => '请在设置的「语音识别」中完成中文语音模型下载',
      'apple_denied' => '请在系统设置中允许语音识别',
      'apple_unsupported' => '此设备无法离线识别中文，可在设置中选择阿里云',
      'apple_failed' => '设备端识别中断，请重试或在设置中切换语音识别方式',
      _ => null,
    };

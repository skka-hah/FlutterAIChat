import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../controllers/voice_input_controller.dart';
import '../models/speech/speech_input_config.dart';
import '../services/audio/record_audio_capture_service.dart';
import '../services/speech/aliyun_realtime_asr_client.dart';
import '../services/speech/aliyun_speech_to_text_service.dart';

import '../services/speech/speech_output.dart';
import 'chat_collection_providers.dart';

/// Playback is shared by answer controls and the hands-free session.
final speechOutputProvider = ChangeNotifierProvider<SpeechOutput>((ref) {
  final output = SpeechOutput(PlatformSpeechEngine());
  ref.listen(currentGroupProvider.select((group) => group?.id), (_, __) {
    unawaited(output.stop());
  });
  return output;
});

/// Every hands-free utterance gets a fresh ASR task and an isolated scratch
/// composer. No microphone or connection is opened by reading this provider.
final conversationCaptureProvider =
    Provider<VoiceInputController Function(SpeechInputConfig)>((ref) {
  return (config) => VoiceInputController(
        textController: TextEditingController(),
        speechInputConfig: config,
        speechToTextService: AliyunSpeechToTextService(
          client: DashScopeAliyunRealtimeAsrClient(config: config),
        ),
        audioCaptureService: RecordAudioCaptureService(),
      );
});

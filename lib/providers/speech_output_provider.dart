import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../controllers/voice_input_controller.dart';
import '../models/speech/speech_input_config.dart';
import '../services/audio/record_audio_capture_service.dart';
import '../services/speech/speech_recognition_factory.dart';
import '../services/speech/speech_output.dart';
import 'chat_collection_providers.dart';
import 'chat_dependency_providers.dart';
import 'speech_recognition_providers.dart';

/// Bound to this composer. Changing recognition engines ends voice mode before
/// the next recording can use a different audio destination.
final voiceConversationActiveProvider = StateProvider.autoDispose<bool>((ref) {
  ref.watch(speechInputConfigProvider);
  return false;
});

/// Platform adapter. Initializing it alone never starts audio playback.
final speechEngineProvider =
    Provider<SpeechEngine>((_) => PlatformSpeechEngine());

/// Playback is shared by answer controls and the hands-free session.
final speechOutputProvider = ChangeNotifierProvider<SpeechOutput>((ref) {
  final output = SpeechOutput(ref.watch(speechEngineProvider));
  ref.listen(currentGroupProvider.select((group) => group?.id), (_, __) {
    unawaited(output.stop());
  });
  return output;
});

/// Every hands-free utterance gets a fresh ASR task and an isolated scratch
/// composer. No microphone or connection is opened by reading this provider.
final conversationCaptureProvider =
    Provider<VoiceInputController Function(SpeechInputConfig)>((ref) {
  final supportsApple = ref.watch(appleSpeechSupportedPlatformProvider);
  return (config) => VoiceInputController(
        textController: TextEditingController(),
        speechInputConfig: config,
        speechToTextService: createSpeechRecognizer(
          config,
          supportsApple: supportsApple,
        ),
        audioCaptureService: RecordAudioCaptureService(),
      );
});

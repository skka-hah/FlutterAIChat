import '../../models/speech/speech_input_config.dart';
import 'aliyun_realtime_asr_client.dart';
import 'aliyun_speech_to_text_service.dart';
import 'apple_speech_to_text_service.dart';
import 'cloud_first_speech_to_text_service.dart';
import 'speech_to_text_service.dart';

/// Both dictation and conversation must use the same destination policy.
/// Only the iOS cloud-first path needs a fresh socket after a failed attempt.
SpeechToTextService createSpeechRecognizer(
  SpeechInputConfig config, {
  required bool supportsApple,
  AliyunRealtimeAsrClient? cloudClient,
}) {
  if (config.provider == 'apple') return AppleSpeechToTextService();
  if (supportsApple) {
    return CloudFirstSpeechToTextService(
      createCloud: () => AliyunSpeechToTextService(
        client: DashScopeAliyunRealtimeAsrClient(
          config: config,
          pingInterval: const Duration(seconds: 2),
        ),
      ),
      createLocal: AppleSpeechToTextService.new,
    );
  }
  return AliyunSpeechToTextService(
    client: cloudClient ?? DashScopeAliyunRealtimeAsrClient(config: config),
  );
}

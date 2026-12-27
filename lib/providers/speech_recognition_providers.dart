import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/speech/speech_input_config.dart';
import '../services/speech/apple_speech_to_text_service.dart';
import 'chat_dependency_providers.dart';

const _preference = 'speech.useAppleOnDevice';

/// Apple recognition is native to iOS. Safari uses the web app's own settings.
final appleSpeechSupportedPlatformProvider = Provider<bool>(
  (ref) => !kIsWeb && defaultTargetPlatform == TargetPlatform.iOS,
);

/// Only an explicit device-only choice prevents iOS from trying Aliyun first.
final useAppleSpeechProvider = Provider<bool>((ref) {
  if (!ref.watch(appleSpeechSupportedPlatformProvider)) return false;
  return ref.watch(sharedPreferencesProvider).getBool(_preference) ?? false;
});

// Both engines consume the same PCM stream. Never send credentials or audio
// over a plaintext socket when enabling cloud recognition by default.
bool _canUseCloudFirst(SpeechInputConfig? config) {
  if (config == null ||
      config.provider != 'aliyun' ||
      !config.isValid ||
      config.sampleRate != const SpeechInputConfig.apple().sampleRate) {
    return false;
  }
  final endpoint = Uri.tryParse(config.endpoint);
  return endpoint != null &&
      endpoint.scheme == 'wss' &&
      endpoint.host.isNotEmpty;
}

/// Resolve the recording format and primary engine once bootstrap is ready.
/// The iOS device-only path never needs to read cloud settings.
final resolvedSpeechInputConfigProvider =
    FutureProvider<SpeechInputConfig?>((ref) async {
  if (ref.watch(useAppleSpeechProvider)) return const SpeechInputConfig.apple();
  final ios = ref.watch(appleSpeechSupportedPlatformProvider);
  try {
    final config =
        await ref.watch(appSettingsRepositoryProvider).getSpeechInputConfig();
    if (!ios) return config?.provider == 'aliyun' ? config : null;
    if (_canUseCloudFirst(config)) return config;
  } catch (_) {
    if (!ios) rethrow;
  }
  return const SpeechInputConfig.apple();
});

/// Use the recording path's checks when offering cloud-first mode on iOS.
final aliyunSpeechConfiguredProvider = FutureProvider<bool>((ref) async {
  final config =
      await ref.watch(appSettingsRepositoryProvider).getSpeechInputConfig();
  return _canUseCloudFirst(config);
});

/// Reflect installed system resources each time settings opens.
final appleSpeechAvailabilityProvider = FutureProvider.autoDispose<String>(
  (ref) => AppleSpeechPlatform.instance.availability(),
);

/// Persist an explicit choice. Never upload audio as an automatic fallback.
Future<void> selectAppleSpeech(WidgetRef ref, bool useApple) async {
  final container = ProviderScope.containerOf(ref.context, listen: false);
  final saved =
      await ref.read(sharedPreferencesProvider).setBool(_preference, useApple);
  if (!saved) throw StateError('speech_preference_not_saved');
  container.invalidate(useAppleSpeechProvider);
}

/// Ask the system to prepare the offline model after the user's download tap.
Future<String> prepareAppleSpeech(WidgetRef ref) async {
  final container = ProviderScope.containerOf(ref.context, listen: false);
  try {
    return await AppleSpeechPlatform.instance.prepare();
  } finally {
    container.invalidate(appleSpeechAvailabilityProvider);
  }
}

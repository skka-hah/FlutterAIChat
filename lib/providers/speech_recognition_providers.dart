import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../services/speech/apple_speech_to_text_service.dart';
import 'chat_dependency_providers.dart';

const _preference = 'speech.useAppleOnDevice';

/// Apple recognition is native to iOS. Safari uses the web app's own settings.
final appleSpeechSupportedPlatformProvider = Provider<bool>(
  (ref) => !kIsWeb && defaultTargetPlatform == TargetPlatform.iOS,
);

/// The local path is independent of cloud connectivity and API credentials.
final useAppleSpeechProvider = Provider<bool>((ref) {
  if (!ref.watch(appleSpeechSupportedPlatformProvider)) return false;
  return ref.watch(sharedPreferencesProvider).getBool(_preference) ?? true;
});

/// Only a usable cloud configuration can be selected in settings.
final aliyunSpeechConfiguredProvider = FutureProvider<bool>((ref) async {
  final config =
      await ref.watch(appSettingsRepositoryProvider).getSpeechInputConfig();
  return config?.provider == 'aliyun' && config!.isValid;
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

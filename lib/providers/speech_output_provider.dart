import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../services/speech/speech_output.dart';
import 'chat_collection_providers.dart';

/// Platform adapter. Initializing it alone never starts audio playback.
final speechEngineProvider =
    Provider<SpeechEngine>((_) => PlatformSpeechEngine());

/// Playback is shared by the answer controls in the selected conversation.
final speechOutputProvider = ChangeNotifierProvider<SpeechOutput>((ref) {
  final output = SpeechOutput(ref.watch(speechEngineProvider));
  ref.listen(currentGroupProvider.select((group) => group?.id), (_, __) {
    unawaited(output.stop());
  });
  return output;
});

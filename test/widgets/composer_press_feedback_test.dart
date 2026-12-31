import 'package:ai_chat/models/speech/speech_input_state.dart';
import 'package:ai_chat/theme/app_theme.dart';
import 'package:ai_chat/widgets/composer_primary_button.dart';
import 'package:ai_chat/widgets/composer_voice_button.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/press_feedback.dart';

/// Composer controls draw solid discs inside their touch targets. The press
/// tint must stay visible above the disc, including with reduced motion.
void main() {
  const target = ValueKey('target');
  final level = ValueNotifier<double>(0);
  tearDownAll(level.dispose);

  final controls = <String, Widget>{
    'send': ComposerPrimaryButton(showStop: false, onPressed: () {}),
    'stop': ComposerPrimaryButton(showStop: true, onPressed: () {}),
    'voice': ComposerVoiceButton(
        phase: SpeechInputPhase.idle,
        level: level,
        quiet: false,
        onPressed: () {}),
    'quiet voice': ComposerVoiceButton(
        phase: SpeechInputPhase.idle,
        level: level,
        quiet: true,
        onPressed: () {}),
  };

  for (final reduced in [false, true]) {
    for (final MapEntry(key: name, value: control) in controls.entries) {
      testWidgets('$name${reduced ? ' with reduced motion' : ''}',
          (tester) async {
        await tester.pumpWidget(MaterialApp(
          theme: AppTheme.light(),
          home: MediaQuery(
            data: MediaQueryData(disableAnimations: reduced),
            child: Scaffold(
              body: Center(child: KeyedSubtree(key: target, child: control)),
            ),
          ),
        ));
        await expectVisiblePressFeedback(tester, find.byKey(target));
      });
    }
  }

  testWidgets('a disabled send button stays still', (tester) async {
    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.light(),
      home: const Scaffold(
        body: Center(
            child: KeyedSubtree(
                key: target,
                child:
                    ComposerPrimaryButton(showStop: false, onPressed: null))),
      ),
    ));
    await expectNoPressFeedback(tester, find.byKey(target));
  });
}

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../models/speech/speech_input_state.dart';
import '../theme/app_theme_context.dart';
import 'shared/app_icon.dart';
import 'shared/app_press_feedback.dart';
import 'shared/app_chat_icons.dart';

/// One dictation control, with a live input meter while recording.
class ComposerVoiceButton extends StatelessWidget {
  const ComposerVoiceButton({
    super.key,
    required this.phase,
    required this.level,
    required this.onPressed,
    required this.quiet,
  });

  final SpeechInputPhase phase;
  final ValueListenable<double> level;
  final VoidCallback onPressed;
  final bool quiet;

  @override
  Widget build(BuildContext context) {
    final spec = context.appThemeSpec;
    final active =
        phase != SpeechInputPhase.idle && phase != SpeechInputPhase.error;
    final glyph = active ? AppChatIcon.waveform : AppChatIcon.mic;
    final listening = phase == SpeechInputPhase.listening;
    final color = active ? spec.workflowRunning : spec.primaryText;
    final reduceMotion = MediaQuery.disableAnimationsOf(context);
    final enabled = phase != SpeechInputPhase.finalizing;
    return AppPressFeedback(
      enabled: enabled,
      shape: const CircleBorder(),
      tintSize: const Size.square(36),
      tintColor: color,
      child: IconButton(
        tooltip: glyph.label,
        onPressed: enabled ? onPressed : null,
        style: ButtonStyle(
            overlayColor: AppPressFeedback.inklessOverlay(spec.primaryText)),
        padding: EdgeInsets.zero,
        constraints: const BoxConstraints.tightFor(width: 44, height: 44),
        icon: Container(
          key: const ValueKey('chat-input-voice-button-shell'),
          width: 36,
          height: 36,
          alignment: Alignment.center,
          decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: active
                  ? color.withValues(alpha: .10)
                  : quiet
                      ? null
                      : spec.userBubbleSurface),
          child: listening && !reduceMotion
              ? ValueListenableBuilder<double>(
                  valueListenable: level,
                  builder: (context, amplitude, _) =>
                      Row(mainAxisSize: MainAxisSize.min, children: [
                    for (final height in const [7.0, 12.0, 16.0, 10.0, 6.0])
                      Container(
                          width: 2,
                          margin: const EdgeInsets.symmetric(horizontal: 1),
                          height: 3 + height * (.28 + amplitude * .72),
                          decoration: BoxDecoration(
                              color: color,
                              borderRadius: BorderRadius.circular(
                                  spec.core.radius.pill))),
                  ]),
                )
              : AppIcon(glyph.icon,
                  size: glyph.size, optical: glyph.optical, color: color),
        ),
      ),
    );
  }
}

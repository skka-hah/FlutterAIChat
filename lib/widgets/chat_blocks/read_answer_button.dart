import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../providers/chat_ui_providers.dart';
import '../../providers/speech_output_provider.dart';
import '../../services/speech/speech_output.dart';
import '../animations/action_mark.dart';
import '../shared/app_chat_icons.dart';
import 'answer_action_button.dart';

/// Read only the final, exportable answer. Reasoning never enters speech.
class ReadAnswerButton extends ConsumerStatefulWidget {
  const ReadAnswerButton({super.key, this.answerId, required this.text});

  /// Stable row identity within the selected conversation. Standalone
  /// previews without an ID own their playback only while mounted.
  final String? answerId;

  /// Returns the readable export lazily, only when playback starts.
  final String Function() text;

  @override
  ConsumerState<ReadAnswerButton> createState() => _ReadAnswerButtonState();
}

class _ReadAnswerButtonState extends ConsumerState<ReadAnswerButton> {
  SpeechOutput? _previewOutput;

  @override
  void dispose() {
    final output = _previewOutput;
    if (output != null) scheduleMicrotask(() => output.stop(owner: this));
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final owner = widget.answerId ?? this;
    final playing = widget.answerId == null
        ? _previewOutput != null
        : ref.watch(
            speechOutputProvider.select((output) => output.isSpeaking(owner)));
    return AnswerActionButton.action(
      action: AppChatIcon.read,
      tooltip: playing ? '停止朗读' : null,
      activeGlyph: playing ? ActionGlyph.playback : null,
      onPressed: () async {
        final output = ref.read(speechOutputProvider);
        if (playing) {
          await output.stop(owner: owner);
          return;
        }
        if (ref.read(voiceInputControllerProvider)?.state.isSessionActive ??
            false) {
          ScaffoldMessenger.of(context)
              .showSnackBar(const SnackBar(content: Text('请先停止听写，再朗读回答。')));
          return;
        }
        if (widget.answerId == null) setState(() => _previewOutput = output);
        try {
          await output.play(owner, widget.text());
        } catch (_) {
          if (context.mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
                const SnackBar(content: Text('当前设备无法朗读，请检查系统语音设置。')));
          }
        } finally {
          if (mounted && _previewOutput != null) {
            setState(() => _previewOutput = null);
          }
        }
      },
    );
  }
}

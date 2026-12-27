import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../providers/chat_ui_providers.dart';
import '../../providers/speech_output_provider.dart';
import '../../services/speech/speech_output.dart';
import 'answer_action_button.dart';

/// Read only the final, exportable answer. Reasoning never enters speech.
class ReadAnswerButton extends ConsumerStatefulWidget {
  const ReadAnswerButton({super.key, required this.text});

  /// Returns the readable export lazily, only when playback starts.
  final String Function() text;

  @override
  ConsumerState<ReadAnswerButton> createState() => _ReadAnswerButtonState();
}

class _ReadAnswerButtonState extends ConsumerState<ReadAnswerButton> {
  SpeechOutput? _active;

  @override
  void dispose() {
    final output = _active;
    if (output != null) scheduleMicrotask(() => output.stop(owner: this));
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final playing = _active != null;
    return AnswerActionButton(
      tooltip: playing ? '停止朗读' : '朗读回答',
      icon: playing ? Icons.stop_circle_outlined : Icons.volume_up_outlined,
      onPressed: () async {
        final output = ref.read(speechOutputProvider);
        if (playing) {
          await output.stop(owner: this);
          return;
        }
        if (ref.read(voiceConversationActiveProvider)) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('请先退出语音对话，再单独朗读回答。')),
          );
          return;
        }
        if (ref.read(voiceInputControllerProvider)?.state.isSessionActive ??
            false) {
          ScaffoldMessenger.of(context)
              .showSnackBar(const SnackBar(content: Text('请先停止听写，再朗读回答。')));
          return;
        }
        setState(() => _active = output);
        try {
          await output.play(this, widget.text());
        } catch (_) {
          if (context.mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
                const SnackBar(content: Text('当前设备无法朗读，请检查系统语音设置。')));
          }
        } finally {
          if (mounted) setState(() => _active = null);
        }
      },
    );
  }
}

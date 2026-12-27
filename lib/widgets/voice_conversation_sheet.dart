import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../controllers/voice_conversation_controller.dart';
import '../models/chat_group.dart';
import '../models/chat_turn.dart';
import '../models/speech/speech_input_config.dart';
import '../providers/chat_providers.dart';
import '../providers/speech_output_provider.dart';
import '../services/agent_run_manager.dart';
import '../services/presentation/turn_sources.dart';
import '../theme/app_control_style.dart';
import '../theme/app_theme_context.dart';
import 'animations/action_mark.dart';
import 'composer_voice_button.dart';
import 'inline_components/component_markdown.dart';
import 'shared/app_bottom_sheet.dart';

/// A separate hands-free entry leaves the microphone's dictation action intact.
class VoiceConversationButton extends StatelessWidget {
  const VoiceConversationButton({super.key, required this.config});

  /// An explicitly configured input service is required to offer this action.
  final SpeechInputConfig config;

  @override
  Widget build(BuildContext context) {
    return ComposerVoiceButton(
      tooltip: '连续语音对话',
      icon: Icons.graphic_eq_rounded,
      primary: true,
      onPressed: () {
        FocusScope.of(context).unfocus();
        showAppBottomSheet<void>(
          context: context,
          title: '连续语音对话',
          subtitle: '开始后，音频会交给阿里云识别。停顿后自动发送，回答读完会继续收音。可随时暂停。',
          mode: AppBottomSheetMode.adaptive,
          body: _Conversation(config),
        );
      },
    );
  }
}

class _Conversation extends ConsumerStatefulWidget {
  const _Conversation(this.config);
  final SpeechInputConfig config;
  @override
  ConsumerState<_Conversation> createState() => _ConversationState();
}

class _ConversationState extends ConsumerState<_Conversation>
    with WidgetsBindingObserver {
  late final VoiceConversationController _voice;
  late final AgentRunManager _manager;
  AgentRun? _owner;
  bool _sending = false;
  ChatGroup? _group;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _manager = ref.read(agentRunManagerProvider);
    _group = ref.read(currentGroupProvider);
    _voice = VoiceConversationController(
      output: ref.read(speechOutputProvider),
      capture: () => ref.read(conversationCaptureProvider)(widget.config),
      send: _send,
      cancelTurn: () {
        final run = _owner;
        if (run != null &&
            _manager.mainTurnForGroup(run.groupId) == run &&
            run.phase != AgentRunPhase.suspended) {
          _manager.cancel(run.runId);
        }
      },
    );
  }

  Future<String?> _send(String text) async {
    if (!mounted ||
        _sending ||
        ref.read(sendPhaseProvider) != ChatSendPhase.idle) {
      return null;
    }
    final current = ref.read(currentGroupProvider);
    final groupId = current?.id;
    if ((current != null && current.backendId != localAgentBackendId) ||
        (groupId != null && _manager.mainTurnForGroup(groupId) != null)) {
      return null;
    }
    _sending = true;
    final turns = ref.read(chatTurnRepositoryProvider);
    try {
      await ref.read(chatControllerProvider).sendMessage(text);
      final run = _owner;
      if (!mounted ||
          run == null ||
          run.turnId == null ||
          run.isCancellationRequested ||
          run.groupId != ref.read(currentGroupProvider)?.id) {
        return null;
      }
      final turn = await turns.getTurn(run.turnId!);
      if (turn?.groupId != run.groupId ||
          turn?.status != ChatTurnStatus.completed) {
        return null;
      }
      return readableAnswer(answerBodyForSpeech(turn!.finalResponseText ?? ''));
    } finally {
      _sending = false;
      _owner = null;
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed ||
        (state == AppLifecycleState.inactive &&
            _voice.phase == VoiceConversationPhase.connecting)) {
      return;
    }
    unawaited(_voice.pause('已暂停，请点开始继续。'));
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _voice.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(currentGroupProvider, (previous, next) {
      final group = _group;
      if (_sending &&
          group?.id == null &&
          (group == null || group.createdAt == next?.createdAt)) {
        _group = next;
      } else if (group?.id != next?.id ||
          (group?.id == null && group?.createdAt != next?.createdAt)) {
        unawaited(_voice.pause());
        Navigator.of(context).maybePop();
      }
    });
    ref.listen(sendPhaseProvider, (_, phase) {
      final id = _group?.id;
      if (_sending && id != null && phase == ChatSendPhase.queued) {
        _owner ??= _manager.mainTurnForGroup(id);
      }
    });
    final spec = context.appThemeSpec;
    final spacing = spec.core.spacing;
    return ListenableBuilder(
      listenable: _voice,
      builder: (context, _) {
        final phase = _voice.phase;
        final ready = phase == VoiceConversationPhase.ready;
        final speaking = phase == VoiceConversationPhase.speaking;
        final label = switch (phase) {
          VoiceConversationPhase.ready => '麦克风已关闭',
          VoiceConversationPhase.connecting => '正在连接',
          VoiceConversationPhase.listening => '正在听',
          VoiceConversationPhase.waiting => '正在回答',
          VoiceConversationPhase.speaking => '正在朗读',
        };
        return SingleChildScrollView(
          padding: EdgeInsets.all(spacing.lg),
          child: Column(children: [
            AnimatedSwitcher(
              duration: context.motionDuration(spec.core.motion.standard),
              child: phase == VoiceConversationPhase.waiting ||
                      phase == VoiceConversationPhase.connecting
                  ? ActionMark(
                      key: ValueKey(phase),
                      glyph: ActionGlyph.thinking,
                      running: true,
                      size: 36)
                  : Icon(
                      key: ValueKey(phase),
                      speaking
                          ? Icons.volume_up_outlined
                          : ready
                              ? Icons.mic_off_outlined
                              : Icons.graphic_eq_rounded,
                      color: ready ? spec.secondaryText : spec.actionInk,
                      size: 36),
            ),
            SizedBox(height: spacing.sm),
            Text(label, style: context.uiType(18, weight: FontWeight.w600)),
            SizedBox(height: spacing.md),
            Text(_voice.caption,
                textAlign: TextAlign.center,
                maxLines: 5,
                overflow: TextOverflow.ellipsis,
                style: context.uiType(14, color: spec.secondaryText)),
            SizedBox(height: spacing.lg),
            Row(mainAxisAlignment: MainAxisAlignment.center, children: [
              TextButton(
                onPressed: () {
                  unawaited(_voice.pause());
                  Navigator.of(context).pop();
                },
                child: const Text('结束'),
              ),
              SizedBox(width: spacing.lg),
              if (speaking)
                TextButton(onPressed: _voice.pause, child: const Text('暂停')),
              FilledButton(
                onPressed: ready
                    ? _voice.start
                    : speaking
                        ? _voice.interrupt
                        : _voice.pause,
                child: Text(ready
                    ? '开始'
                    : speaking
                        ? '打断并说话'
                        : '暂停'),
              ),
            ]),
          ]),
        );
      },
    );
  }
}

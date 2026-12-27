import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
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
import 'shared/app_surface.dart';

/// Switch the existing composer to conversation mode, leaving history visible.
class VoiceConversationButton extends StatelessWidget {
  const VoiceConversationButton({super.key, required this.onPressed});

  /// Explicit entry authorizes the bar to begin listening.
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) => ComposerVoiceButton(
        tooltip: '连续语音对话',
        icon: Icons.graphic_eq_rounded,
        primary: true,
        onPressed: onPressed,
      );
}

/// An inline voice composer. Closing restores unsent text to its own draft.
class VoiceConversationBar extends ConsumerStatefulWidget {
  const VoiceConversationBar({
    super.key,
    required this.config,
    required this.onExit,
  });

  /// Recognition configuration selected when entering voice mode.
  final SpeechInputConfig config;

  /// Return to the normal composer when the microphone has stopped.
  final VoidCallback onExit;

  @override
  ConsumerState<VoiceConversationBar> createState() =>
      _VoiceConversationBarState();
}

class _VoiceConversationBarState extends ConsumerState<VoiceConversationBar>
    with WidgetsBindingObserver {
  late final VoiceConversationController _voice;
  late final AgentRunManager _manager;
  late ComposerDraft _draft;
  AgentRun? _owner;
  ProviderSubscription<ChatSendState>? _sendState;
  bool _sending = false;
  bool _leaving = false;
  ChatGroup? _group;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _manager = ref.read(agentRunManagerProvider);
    _group = ref.read(currentGroupProvider);
    _draft = ref.read(activeComposerDraftProvider);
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
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _leaving) return;
      FocusScope.of(context).unfocus();
      if (WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed) {
        unawaited(_voice.start());
      }
    });
  }

  // The derived sendPhaseProvider can skip a short queued phase between
  // frames. Bind to this group's synchronous reservation before dispatch.
  void _bindRun(int? groupId) {
    if (groupId == null || _sendState != null) return;
    _sendState =
        ref.listenManual(chatSendStateForGroupProvider(groupId), (_, state) {
      if (state.phase == ChatSendPhase.queued) {
        _owner ??= _manager.mainTurnForGroup(groupId);
      }
    });
  }

  Future<String?> _send(String text) async {
    if (!mounted ||
        _leaving ||
        _sending ||
        ref.read(sendPhaseProvider) != ChatSendPhase.idle ||
        !identical(_draft, ref.read(activeComposerDraftProvider))) {
      throw StateError('voice_send_unavailable');
    }
    final current = ref.read(currentGroupProvider);
    final groupId = current?.id;
    if ((current != null && current.backendId != localAgentBackendId) ||
        (groupId != null && _manager.mainTurnForGroup(groupId) != null)) {
      throw StateError('voice_send_busy');
    }
    _sending = true;
    try {
      _bindRun(groupId);
      final turns = ref.read(chatTurnRepositoryProvider);
      await ref.read(chatControllerProvider).sendMessage(text);
      final run = _owner;
      if (!mounted ||
          _leaving ||
          run == null ||
          run.isCancellationRequested ||
          run.groupId != ref.read(currentGroupProvider)?.id) {
        return null;
      }
      if (run.turnId == null) throw StateError('voice_send_not_started');
      final turn = await turns.getTurn(run.turnId!);
      if (turn?.groupId != run.groupId ||
          turn?.status != ChatTurnStatus.completed) {
        return null;
      }
      return readableAnswer(answerBodyForSpeech(turn!.finalResponseText ?? ''));
    } finally {
      _sending = false;
      _sendState?.close();
      _sendState = null;
      _owner = null;
    }
  }

  Future<void> _leave({bool groupChanged = false}) async {
    if (_leaving) return;
    _leaving = true;
    final draft = _draft;
    // Do not leave a previous transcript visible in a newly selected chat
    // while waiting for the recognizer to send its final correction.
    if (groupChanged) widget.onExit();
    await _voice.pause();
    draft.restoreVoice(_voice.pendingText);
    if (mounted && !groupChanged) widget.onExit();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed ||
        _leaving ||
        (state == AppLifecycleState.inactive &&
            _voice.phase == VoiceConversationPhase.connecting)) {
      return;
    }
    unawaited(_voice.pause());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    unawaited(_leave());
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
        _draft = ref.read(activeComposerDraftProvider);
        _bindRun(next?.id);
      } else if (group?.id != next?.id ||
          (group?.id == null && group?.createdAt != next?.createdAt)) {
        unawaited(_leave(groupChanged: true));
      }
    });
    final spec = context.appThemeSpec;
    final gap = spec.core.spacing;
    return SafeArea(
      top: false,
      child: Padding(
        padding: EdgeInsets.fromLTRB(gap.sm, gap.xxs, gap.sm, gap.xs),
        child: AppSurface(
          role: AppSurfaceRole.menu,
          padding: EdgeInsets.all(gap.xs),
          child: ListenableBuilder(
            listenable: _voice,
            builder: (context, _) {
              final phase = _voice.phase;
              final ready = phase == VoiceConversationPhase.ready;
              final speaking = phase == VoiceConversationPhase.speaking;
              final waiting = phase == VoiceConversationPhase.waiting;
              final finishing = phase == VoiceConversationPhase.finalizing;
              final transcript = _voice.pendingText;
              return Column(mainAxisSize: MainAxisSize.min, children: [
                if (transcript.isNotEmpty)
                  ConstrainedBox(
                    constraints: BoxConstraints(
                      maxHeight: math.min(
                          116, MediaQuery.sizeOf(context).height * .18),
                    ),
                    child: SingleChildScrollView(
                      key: const ValueKey('voice-conversation-caption'),
                      primary: false,
                      reverse: true,
                      padding: EdgeInsets.all(gap.xs),
                      child: SizedBox(
                        width: double.infinity,
                        child: Text(transcript, style: context.uiType(16)),
                      ),
                    ),
                  ),
                if (_voice.notice case final notice?)
                  Padding(
                    padding: EdgeInsets.all(gap.xs),
                    child: Text(notice,
                        style: context.uiType(14, color: spec.secondaryText)),
                  ),
                Row(children: [
                  ComposerVoiceButton(
                    tooltip: '退出语音对话',
                    icon: Icons.close_rounded,
                    onPressed: _leave,
                  ),
                  Expanded(child: _VoiceStatus(phase, _voice.inputLevel)),
                  if (_voice.needsReview)
                    ComposerVoiceButton(
                      tooltip: '核对草稿',
                      icon: Icons.edit_outlined,
                      primary: true,
                      onPressed: _leave,
                    )
                  else if (!finishing)
                    ComposerVoiceButton(
                      tooltip: ready
                          ? '继续收音'
                          : waiting
                              ? '停止回答'
                              : '暂停语音对话',
                      icon: ready
                          ? Icons.mic_none_rounded
                          : waiting
                              ? Icons.stop_rounded
                              : Icons.pause_rounded,
                      onPressed: ready ? _voice.start : _voice.pause,
                    ),
                  if (speaking || _voice.canSubmit) ...[
                    SizedBox(width: gap.xxs),
                    ComposerVoiceButton(
                      tooltip: speaking ? '打断并说话' : '完成并发送',
                      icon: speaking
                          ? Icons.mic_rounded
                          : Icons.arrow_upward_rounded,
                      primary: true,
                      onPressed: speaking ? _voice.interrupt : _voice.submit,
                    ),
                  ],
                ]),
              ]);
            },
          ),
        ),
      ),
    );
  }
}

class _VoiceStatus extends StatelessWidget {
  const _VoiceStatus(this.phase, this.level);

  final VoiceConversationPhase phase;
  final ValueListenable<double>? level;

  @override
  Widget build(BuildContext context) {
    final spec = context.appThemeSpec;
    final label = switch (phase) {
      VoiceConversationPhase.ready => '已暂停',
      VoiceConversationPhase.connecting => '准备收音',
      VoiceConversationPhase.listening => '正在聆听',
      VoiceConversationPhase.finalizing => '整理文字',
      VoiceConversationPhase.waiting => '正在回答',
      VoiceConversationPhase.speaking => '正在朗读',
    };
    final glyph = switch (phase) {
      VoiceConversationPhase.ready => null,
      VoiceConversationPhase.connecting => ActionGlyph.process,
      VoiceConversationPhase.listening => null,
      VoiceConversationPhase.finalizing => ActionGlyph.writing,
      VoiceConversationPhase.waiting => ActionGlyph.thinking,
      VoiceConversationPhase.speaking => null,
    };
    return Semantics(
      label: label,
      liveRegion: true,
      excludeSemantics: true,
      child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
        if (glyph != null)
          ActionMark(glyph: glyph, running: true)
        else if (phase != VoiceConversationPhase.ready)
          _VoiceMeter(level: level),
        SizedBox(width: spec.core.spacing.xs),
        Flexible(
            child: Text(label,
                style: context.uiType(14, weight: FontWeight.w500))),
      ]),
    );
  }
}

/// The level changes with real input. A slow sweep shows that recording is
/// still active during silence without fabricating microphone amplitude.
class _VoiceMeter extends StatefulWidget {
  const _VoiceMeter({required this.level});
  final ValueListenable<double>? level;

  @override
  State<_VoiceMeter> createState() => _VoiceMeterState();
}

class _VoiceMeterState extends State<_VoiceMeter>
    with SingleTickerProviderStateMixin {
  late final _cycle = AnimationController(vsync: this);

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final duration =
        context.motionDuration(context.appThemeSpec.core.motion.ambient);
    if (duration == Duration.zero) {
      _cycle.stop();
    } else if (!_cycle.isAnimating || _cycle.duration != duration) {
      _cycle.duration = duration;
      _cycle.repeat();
    }
  }

  @override
  void dispose() {
    _cycle.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final spec = context.appThemeSpec;
    if (MediaQuery.disableAnimationsOf(context)) {
      return Icon(
          widget.level == null ? Icons.volume_up_rounded : Icons.mic_rounded,
          color: spec.workflowRunning,
          size: 20);
    }
    return RepaintBoundary(
      child: CustomPaint(
        size: const Size(26, 24),
        painter: _MeterPainter(_cycle, widget.level, spec.workflowRunning),
      ),
    );
  }
}

class _MeterPainter extends CustomPainter {
  _MeterPainter(this.cycle, this.level, this.color)
      : super(repaint: Listenable.merge([cycle, level]));

  final Animation<double> cycle;
  final ValueListenable<double>? level;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final pen = Paint()
      ..strokeWidth = 3
      ..strokeCap = StrokeCap.round;
    final center = size.height / 2;
    for (var i = 0; i < 5; i++) {
      final wave = .5 + .5 * math.sin(2 * math.pi * cycle.value - i);
      final scale = 1 - (i - 2).abs() * .26;
      final height = 1.5 + scale * (1.4 + 7.5 * (level?.value ?? wave));
      final x = size.width * (i + .5) / 5;
      pen.color = color.withValues(alpha: .5 + .5 * wave);
      canvas.drawLine(
          Offset(x, center - height), Offset(x, center + height), pen);
    }
  }

  @override
  bool shouldRepaint(_MeterPainter oldDelegate) =>
      oldDelegate.cycle != cycle ||
      oldDelegate.level != level ||
      oldDelegate.color != color;
}

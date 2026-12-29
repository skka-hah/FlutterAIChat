import 'dart:convert';

import 'package:flutter/material.dart';

import '../../controllers/chat_branch_controller.dart';
import '../../theme/app_control_style.dart';
import '../../theme/app_theme_context.dart';
import '../animations/action_mark.dart';
import '../inline_components/component_markdown.dart';
import '../shared/app_bottom_sheet.dart';
import '../shared/app_choice_tile.dart';

/// Review the exact quote before starting a separate, editable conversation.
Future<void> showChatBranchSheet(
  BuildContext context,
  ChatBranchController controller,
  ChatBranchSource source,
) async {
  final draft = await showAppBottomSheet<ChatBranchDraft>(
    context: context,
    mode: AppBottomSheetMode.adaptive,
    title: '新建对话分支',
    subtitle: '来自「${source.title}」',
    body: _BranchPreview(controller: controller, source: source),
  );
  if (draft == null || !context.mounted) return;
  final messenger = ScaffoldMessenger.of(context);
  final error = await draft.open();
  if (error != null && messenger.mounted) {
    messenger.showSnackBar(SnackBar(content: Text(error)));
  }
}

class _BranchPreview extends StatefulWidget {
  const _BranchPreview({required this.controller, required this.source});
  final ChatBranchController controller;
  final ChatBranchSource source;

  @override
  State<_BranchPreview> createState() => _BranchPreviewState();
}

class _BranchPreviewState extends State<_BranchPreview> {
  bool _question = true;
  bool _answer = true;
  bool _checking = false;
  bool _failed = false;

  // Prefix every line so quoted slash commands remain ordinary text.
  String _quote(String role, String body) =>
      '> $role\n${const LineSplitter().convert(body.trim()).map((line) => '> $line').join('\n')}';

  late final _questionText = _quote('提问', widget.source.question);
  late final _answerText = _quote('回答', readableAnswer(widget.source.answer));

  Future<void> _create(String preview) async {
    if (_checking || preview.isEmpty) return;
    setState(() {
      _checking = true;
      _failed = false;
    });
    final draft =
        await widget.controller.prepare(widget.source, '$preview\n\n');
    if (!mounted) return;
    if (draft != null && ModalRoute.isCurrentOf(context) == true) {
      Navigator.pop(context, draft);
      return;
    }
    setState(() {
      _checking = false;
      _failed = true;
    });
  }

  @override
  Widget build(BuildContext context) {
    final spec = context.appThemeSpec;
    final gap = spec.core.spacing;
    final preview = [
      if (_question) _questionText,
      if (_answer) _answerText,
    ].join('\n\n');
    return Padding(
      padding: EdgeInsets.fromLTRB(gap.lg, gap.xs, gap.lg, gap.lg),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Flexible(
            child: AnimatedSize(
              alignment: AlignmentDirectional.topStart,
              duration: context.motionDuration(spec.core.motion.quick),
              curve: spec.core.motion.easeOut,
              child: SingleChildScrollView(
                child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Text('只把所选文字引用到新的本地对话。附件、其他消息和授权不会带入，编辑后由你发送。',
                          style: context.uiType(14, color: spec.secondaryText)),
                      SizedBox(height: gap.md),
                      Row(children: [
                        Expanded(
                            child: AppChoiceTile(
                          title: '提问',
                          compact: true,
                          multiSelect: true,
                          selected: _question,
                          onSelect: _checking
                              ? null
                              : () => setState(() => _question = !_question),
                        )),
                        SizedBox(width: gap.xs),
                        Expanded(
                            child: AppChoiceTile(
                          title: '回答',
                          compact: true,
                          multiSelect: true,
                          selected: _answer,
                          onSelect: _checking
                              ? null
                              : () => setState(() => _answer = !_answer),
                        )),
                      ]),
                      SizedBox(height: gap.lg),
                      Text('草稿预览', style: context.captionStyle),
                      SizedBox(height: gap.xs),
                      Text(preview.isEmpty ? '请至少选择一项' : preview,
                          key: const ValueKey('branch-preview'),
                          style: context.uiType(15)),
                    ]),
              ),
            ),
          ),
          if (_failed)
            Semantics(
              liveRegion: true,
              child: Text('无法核实这组问答，请重试或改选其他提问。',
                  style: context.uiType(13, color: spec.semantic.state.error)),
            ),
          SizedBox(height: gap.lg),
          FilledButton(
            onPressed:
                _checking || preview.isEmpty ? null : () => _create(preview),
            child: _checking
                ? const Row(mainAxisSize: MainAxisSize.min, children: [
                    ActionMark(glyph: ActionGlyph.history, running: true),
                    SizedBox(width: 8),
                    Flexible(child: Text('正在核对问答')),
                  ])
                : const Text('新建分支草稿'),
          ),
        ],
      ),
    );
  }
}

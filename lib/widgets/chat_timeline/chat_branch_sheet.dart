import 'dart:convert';

import 'package:answer_ui/answer_ui.dart';
import 'package:flutter/material.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:markdown/markdown.dart' as md;

import '../../controllers/chat_branch_controller.dart';
import '../../services/answer_ui/host_answer_ui_engine.dart';
import '../../theme/app_control_style.dart';
import '../../theme/app_theme_context.dart';
import '../animations/action_mark.dart';
import '../answer_ui/answer_ui_markdown_bridge.dart';
import '../markdown/flutter_markdown_reader_tokens.dart';
import '../shared/app_bottom_sheet.dart';
import '../shared/app_choice_tile.dart';
import '../shared/app_surface.dart';

/// Review the exact quote before starting a separate, editable conversation.
Future<void> showChatBranchSheet(
  BuildContext context,
  ChatBranchController controller,
  ChatBranchSource source,
) async {
  final scope =
      context.findAncestorWidgetOfExactType<UncontrolledProviderScope>();
  final engine = scope != null
      ? scope.container.read(answerUiEngineProvider)
      : defaultHostAnswerUiEngine;
  final draft = await showAppBottomSheet<ChatBranchDraft>(
    context: context,
    mode: AppBottomSheetMode.adaptive,
    title: '新建对话分支',
    subtitle: '来自「${source.title}」',
    body: _BranchPreview(
      controller: controller,
      source: source,
      engine: engine,
    ),
  );
  if (draft == null || !context.mounted) return;
  final messenger = ScaffoldMessenger.of(context);
  final error = await draft.open();
  if (error != null && messenger.mounted) {
    messenger.showSnackBar(SnackBar(content: Text(error)));
  }
}

class _BranchPreview extends StatefulWidget {
  const _BranchPreview({
    required this.controller,
    required this.source,
    required this.engine,
  });
  final ChatBranchController controller;
  final ChatBranchSource source;
  final AnswerUiEngine engine;

  @override
  State<_BranchPreview> createState() => _BranchPreviewState();
}

class _BranchPreviewState extends State<_BranchPreview> {
  bool _question = true;
  bool _answer = true;
  bool _checking = true;
  ChatBranchIssue? _issue;

  // Prefix every line so quoted slash commands remain ordinary text.
  String _quote(String role, String body) =>
      '> $role\n${const LineSplitter().convert(body).map((line) => '> $line').join('\n')}';

  late final _questionBody = widget.source.question.trim();
  late final _answerBody = readableAnswer(
    widget.source.answer,
    mediaByLine: const {},
    engine: widget.engine,
  ).trim();

  @override
  void initState() {
    super.initState();
    _checkSource();
  }

  Future<void> _checkSource() async {
    final issue = await widget.controller.checkSource(widget.source);
    if (!mounted) return;
    setState(() {
      _checking = false;
      _issue = issue;
    });
  }

  Future<void> _create(String preview) async {
    if (_checking || preview.isEmpty) return;
    setState(() {
      _checking = true;
      _issue = null;
    });
    final (draft: draft, issue: issue) =
        await widget.controller.prepare(widget.source, '$preview\n\n');
    if (!mounted) return;
    if (draft != null && ModalRoute.isCurrentOf(context) == true) {
      Navigator.pop(context, draft);
      return;
    }
    setState(() {
      _checking = false;
      _issue = issue ?? ChatBranchIssue.changed;
    });
  }

  @override
  Widget build(BuildContext context) {
    final spec = context.appThemeSpec;
    final gap = spec.core.spacing;
    final preview = [
      if (_question) _quote('提问', _questionBody),
      if (_answer) _quote('回答', _answerBody),
    ].join('\n\n');
    final canCreate = !_checking &&
        preview.isNotEmpty &&
        (_issue == null || _issue == ChatBranchIssue.readFailed);
    final selection = _selection(context);
    final content = preview.isEmpty
        ? Text('请至少选择一项', style: context.captionStyle)
        : _preview(context);
    return Padding(
      padding: EdgeInsets.fromLTRB(gap.lg, gap.xs, gap.lg, gap.lg),
      child: LayoutBuilder(builder: (context, limits) {
        final scrollSelection = limits.maxHeight < 240;
        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (!scrollSelection) selection,
            Flexible(
              child: AnimatedSize(
                alignment: AlignmentDirectional.topStart,
                duration: context.motionDuration(spec.core.motion.quick),
                curve: spec.core.motion.easeOut,
                child: SingleChildScrollView(
                  key: const ValueKey('branch-preview-scroll'),
                  child: scrollSelection
                      ? Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [selection, content],
                        )
                      : content,
                ),
              ),
            ),
            if (_issue case final issue?) ...[
              SizedBox(height: gap.sm),
              Semantics(
                liveRegion: true,
                child: Text(issue.message,
                    style:
                        context.uiType(13, color: spec.semantic.state.error)),
              ),
            ],
            SizedBox(height: gap.md),
            FilledButton(
              onPressed: canCreate ? () => _create(preview) : null,
              child: _checking
                  ? Row(mainAxisSize: MainAxisSize.min, children: [
                      const ActionMark(
                          glyph: ActionGlyph.history, running: true),
                      SizedBox(width: gap.xs),
                      const Flexible(child: Text('正在核对问答')),
                    ])
                  : const Text('新建分支草稿'),
            ),
          ],
        );
      }),
    );
  }

  Widget _selection(BuildContext context) {
    final spec = context.appThemeSpec;
    final gap = spec.core.spacing;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text('选中的问答文字将填入新对话的草稿，可编辑后发送。',
            style: context.uiType(14, color: spec.secondaryText)),
        SizedBox(height: gap.md),
        Row(children: [
          Expanded(
              child: AppChoiceTile(
            title: '提问',
            compact: true,
            multiSelect: true,
            selected: _question,
            onSelect:
                _checking ? null : () => setState(() => _question = !_question),
          )),
          SizedBox(width: gap.xs),
          Expanded(
              child: AppChoiceTile(
            title: '回答',
            compact: true,
            multiSelect: true,
            selected: _answer,
            onSelect:
                _checking ? null : () => setState(() => _answer = !_answer),
          )),
        ]),
        SizedBox(height: gap.md),
      ],
    );
  }

  Widget _preview(BuildContext context) {
    final spec = context.appThemeSpec;
    final gap = spec.core.spacing;
    final reader = FlutterMarkdownReaderTokens.build(context);
    return AppSurface(
      key: const ValueKey('branch-preview'),
      padding: EdgeInsets.all(gap.md),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (_question) ...[
            Text('引用的提问', style: context.captionStyle),
            SizedBox(height: gap.xxs),
            Text(_questionBody, style: context.uiType(15)),
          ],
          if (_question && _answer)
            Padding(
              padding: EdgeInsets.symmetric(vertical: gap.sm),
              child: Divider(height: 1, color: spec.divider),
            ),
          if (_answer) ...[
            Text('引用的回答', style: context.captionStyle),
            SizedBox(height: gap.xxs),
            // Render quotes without the answer's tool, link or code actions.
            MarkdownBody(
              data: _answerBody,
              extensionSet: md.ExtensionSet.gitHubFlavored,
              imageBuilder: (_, __, alt) => Text(alt ?? ''),
              styleSheet: MarkdownStyleSheet.fromTheme(Theme.of(context))
                  .copyWith(
                      p: reader.body,
                      h1: reader.h1,
                      h2: reader.h2,
                      h3: reader.h3,
                      listBullet: reader.secondaryBody),
            ),
          ],
        ],
      ),
    );
  }
}

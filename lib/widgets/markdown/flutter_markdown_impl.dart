import 'dart:convert';

import 'package:ai_chat/models/chat/answer_math_block_syntax.dart';
import 'package:ai_chat/models/chat/answer_media.dart';
import 'package:flutter/material.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:markdown/markdown.dart' as md;

import '../chat_blocks/answer_media_block.dart';
import '../inline_components/component_markdown.dart';
import 'callout_block_syntax.dart';
import 'cjk_strong_syntax.dart';
import 'reader_link.dart';
import 'code_block_builder.dart';
import 'flutter_markdown_reader_tokens.dart';
import 'markdown_callout_builder.dart';
import 'markdown_math_builder.dart';
import 'math_inline_syntax.dart';
import 'rich_table_block_syntax.dart';
import 'rich_table_element_builder.dart';

class FlutterMarkdownImpl extends StatelessWidget {
  final String data;
  final bool selectable;

  /// Only enabled by the assistant answer host.
  final bool components;

  /// Render host-scoped media fences within this local assistant answer.
  final bool answerMedia;

  /// Embedded copy cannot open links or load external media.
  final bool embedded;

  /// Local answer host action for the unmodified Markdown sandbox target.
  final ValueChanged<String>? onOpenLocalLink;

  const FlutterMarkdownImpl({
    super.key,
    required this.data,
    this.selectable = false,
    this.components = false,
    this.answerMedia = false,
    this.embedded = false,
    this.onOpenLocalLink,
  });

  @override
  Widget build(BuildContext context) {
    final phase = embedded
        ? null
        : context.dependOnInheritedWidgetOfExactType<ComponentPhase>();
    if (phase == null) {
      return _body(context, data,
          shrinkWrap: !_hasAnswerBlockFence(data, components, answerMedia));
    }
    return _AnswerMarkdown(
      source: data,
      streaming: phase.streaming,
      components: components,
      answerMedia: answerMedia,
      selectable: selectable,
      buildBody: _body,
    );
  }

  Widget _body(BuildContext context, String data, {bool shrinkWrap = false}) {
    final selectable = this.selectable;
    final theme = Theme.of(context);
    final reader = FlutterMarkdownReaderTokens.build(context);

    return RepaintBoundary(
      child: MarkdownBody(
        data: data,
        selectable: selectable,
        fitContent: false,
        // The answer column already sizes to its children. Keep MarkdownBody's
        // column around a lone block so appending text preserves its state.
        shrinkWrap: shrinkWrap,
        onTapLink: embedded
            ? null
            : (text, href, _) {
                final uri = Uri.tryParse(href ?? text);
                final openLocal = onOpenLocalLink;
                if (href != null &&
                    uri?.scheme == sandboxLinkScheme &&
                    openLocal != null) {
                  openLocal(href);
                } else {
                  openReaderLink(context, uri);
                }
              },
        imageBuilder: embedded ? (uri, title, alt) => Text(alt ?? '') : null,
        extensionSet: _extensions,
        blockSyntaxes: _blocks(components, answerMedia),
        inlineSyntaxes: [
          MathInlineSyntax(),
          CjkStrongSyntax(),
        ],
        styleSheet: MarkdownStyleSheet(
          p: reader.body,
          h1: reader.h1,
          h2: reader.h2,
          h3: reader.h3,
          listBullet: reader.secondaryBody,
          blockquote: reader.secondaryBody,
          blockquotePadding: const EdgeInsets.fromLTRB(13, 8, 9, 8),
          blockquoteDecoration: BoxDecoration(
            color: reader.quoteBackgroundColor,
            border: Border(
              left: BorderSide(
                color: reader.quoteBorderColor,
                width: 1.4,
              ),
            ),
            borderRadius: BorderRadius.circular(8),
          ),
          strong: const TextStyle(fontWeight: FontWeight.w600),
          em: const TextStyle(fontStyle: FontStyle.italic),
          textAlign: WrapAlignment.start,
          blockSpacing: _spacing,
          listIndent: 17,
          // Markdown adds blockSpacing above and below every heading.
          h1Padding: const EdgeInsets.only(top: _spacing),
          h2Padding: const EdgeInsets.only(top: _spacing),
          h3Padding: const EdgeInsets.only(top: _spacing),
          horizontalRuleDecoration: BoxDecoration(
            color: theme.dividerColor.withValues(alpha: 0.16),
            borderRadius: BorderRadius.circular(999),
          ),
          codeblockDecoration: BoxDecoration(
            color: reader.codePanelBackgroundColor,
            borderRadius: BorderRadius.circular(10),
          ),
        ),
        builders: {
          if (components)
            'inline-component': ComponentBuilder((text) => FlutterMarkdownImpl(
                  data: text,
                  selectable: selectable,
                  embedded: true,
                )),
          if (answerMedia) answerMediaFence: AnswerMediaBuilder(),
          'math-inline': MarkdownInlineMathBuilder(),
          'math-block': MarkdownBlockMathBuilder(),
          'callout': MarkdownCalloutBuilder(),
          'code': CodeElementBuilder(),
          'pre': CodeBlockBuilder(),
          'rich-table': RichTableElementBuilder(selectable: selectable),
        },
      ),
    );
  }
}

// Keep positioned assets and controls in one MarkdownBody from the opening
// fence. Their line numbers and mounted state belong to the whole answer.
final _componentOpening =
    RegExp(const ComponentSyntax().pattern.pattern, multiLine: true);
final _mediaOpening =
    RegExp(const AnswerMediaSyntax().pattern.pattern, multiLine: true);
bool _hasAnswerBlockFence(String text, bool components, bool answerMedia) =>
    (components &&
        text.contains('component') &&
        _componentOpening.hasMatch(text)) ||
    (answerMedia &&
        text.contains(answerMediaFence) &&
        _mediaOpening.hasMatch(text));

const double _spacing = 10;
final _extensions = md.ExtensionSet(
  [
    const RichTableBlockSyntax(),
    for (final s in md.ExtensionSet.gitHubFlavored.blockSyntaxes)
      if (s is! md.TableSyntax) s,
  ],
  md.ExtensionSet.gitHubFlavored.inlineSyntaxes,
);

List<md.BlockSyntax> _blocks(bool components, bool answerMedia) => [
      if (components) const ComponentSyntax(),
      if (answerMedia) const AnswerMediaSyntax(),
      const MathBlockSyntax(),
      const CalloutBlockSyntax(),
    ];

/// A stream keeps its completed Markdown subtrees mounted. The tail uses
/// the same renderer and spacing, including during final answer takeover.
class _AnswerMarkdown extends StatefulWidget {
  const _AnswerMarkdown({
    required this.source,
    required this.streaming,
    required this.components,
    required this.answerMedia,
    required this.selectable,
    required this.buildBody,
  });

  final String source;
  final bool streaming;
  final bool components;
  final bool answerMedia;
  final bool selectable;
  final Widget Function(BuildContext, String) buildBody;

  @override
  State<_AnswerMarkdown> createState() => _AnswerMarkdownState();
}

class _AnswerMarkdownState extends State<_AnswerMarkdown> {
  // Amortize the block scan across many short deltas. Never split a block
  // to meet this target. The entire source stays available for selection.
  static const _target = 768;
  final _stable = <Widget>[];
  int _offset = 0;
  int _nextScan = _target;

  // Reference definitions can change prior inline nodes. An unclosed math
  // delimiter can consume earlier blank lines once its closing line arrives.
  static final _wholeDocument =
      RegExp(r'\r|\]:|^[ \t]*(?:\$\$|\\\[)[ \t]*$', multiLine: true);

  void _reset() {
    _stable.clear();
    _offset = 0;
    _nextScan = _target;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _reset();
  }

  @override
  void didUpdateWidget(_AnswerMarkdown oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.components != widget.components ||
        oldWidget.answerMedia != widget.answerMedia ||
        oldWidget.selectable != widget.selectable ||
        !widget.source.startsWith(oldWidget.source)) {
      _reset();
    }
  }

  @override
  Widget build(BuildContext context) {
    final data = widget.source;
    if ((_offset > 0 || widget.streaming && data.length >= _nextScan) &&
        (_wholeDocument.hasMatch(data) ||
            _hasAnswerBlockFence(
                data, widget.components, widget.answerMedia))) {
      _reset();
    } else if (widget.streaming && data.length >= _nextScan) {
      final tail = data.substring(_offset);
      final cut = _breakBeforeTail(tail, widget.components, widget.answerMedia);
      if (cut >= _target ~/ 2) {
        _stable.add(widget.buildBody(context, tail.substring(0, cut)));
        _offset += cut;
      }
      _nextScan = data.length + (cut == 0 ? _target ~/ 2 : _target);
    }
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: _spacing,
      children: [
        ..._stable,
        widget.buildBody(context, data.substring(_offset)),
      ],
    );
  }
}

/// Ask the same block parser that renders the answer where it consumed a
/// top-level blank line. A fenced example, list, quote or component owns
/// its internal newlines, regardless of their spelling or indentation.
int _breakBeforeTail(String source, bool components, bool answerMedia) {
  if (!source.contains('\n\n')) return 0;
  final lines = const LineSplitter().convert(source).map(md.Line.new).toList();
  final gap = _TopLevelGap(lines);
  final parser = md.BlockParser(
    lines,
    md.Document(
      blockSyntaxes: [gap, ..._blocks(components, answerMedia)],
      extensionSet: _extensions,
      encodeHtml: false,
    ),
  );
  parser.parseLines();
  if (gap.last == null) return 0;
  var offset = 0;
  for (final line in lines) {
    offset += line.content.length + 1;
    if (identical(line, gap.last)) return offset;
  }
  return 0;
}

class _TopLevelGap extends md.EmptyBlockSyntax {
  _TopLevelGap(this.lines);
  final List<md.Line> lines;
  md.Line? last;

  @override
  md.Node? parse(md.BlockParser parser) {
    if (identical(parser.lines, lines) &&
        parser.parentSyntax == null &&
        parser.next?.isBlankLine == false) {
      last = parser.current;
    }
    return super.parse(parser);
  }
}

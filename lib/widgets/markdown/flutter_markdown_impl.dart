import 'dart:convert';

import 'package:ai_chat/models/chat/answer_math_block_syntax.dart';
import 'package:ai_chat/models/chat/answer_media.dart';
import 'package:ai_chat/services/answer_ui/host_answer_ui_engine.dart';
import 'package:answer_ui/answer_ui.dart';
import 'package:flutter/material.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:markdown/markdown.dart' as md;

import '../answer_ui/answer_ui_markdown_bridge.dart';
import '../chat_blocks/answer_media_block.dart';
import 'callout_block_syntax.dart';
import 'cjk_strong_syntax.dart';
import 'code_block_builder.dart';
import 'flutter_markdown_reader_tokens.dart';
import 'markdown_callout_builder.dart';
import 'markdown_math_builder.dart';
import 'math_inline_syntax.dart';
import 'reader_link.dart';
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
        : context.dependOnInheritedWidgetOfExactType<AnswerUiPhase>();
    final engine = phase?.engine ?? defaultHostAnswerUiEngine;
    if (phase == null) {
      return _body(
        context,
        data,
        engine: engine,
        lineOffset: 0,
        shrinkWrap: !_hasAnswerBlockFence(data, components, answerMedia, engine),
      );
    }
    return _AnswerMarkdown(
      source: data,
      streaming: phase.streaming,
      components: components,
      answerMedia: answerMedia,
      selectable: selectable,
      hasLocalLinkHandler: onOpenLocalLink != null,
      engine: engine,
      buildBody: (ctx, chunk, lineOffset) =>
          _body(ctx, chunk, engine: engine, lineOffset: lineOffset),
    );
  }

  Widget _body(
    BuildContext context,
    String data, {
    required AnswerUiEngine engine,
    int lineOffset = 0,
    bool shrinkWrap = false,
  }) {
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
        blockSyntaxes: _blocks(components, answerMedia, engine),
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
            'answer-ui': AnswerUiMarkdownBuilder(
              lineOffset: lineOffset,
              engine: engine,
              markdown: (_, text) => FlutterMarkdownImpl(
                data: text,
                selectable: selectable,
                embedded: true,
              ),
            ),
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

final _mediaOpening =
    RegExp(const AnswerMediaSyntax().pattern.pattern, multiLine: true);

bool _hasAnswerBlockFence(
  String text,
  bool components,
  bool answerMedia,
  AnswerUiEngine engine,
) =>
    (components && engine.mayContainBlock(text)) ||
    (answerMedia &&
        text.contains(answerMediaFence) &&
        _mediaOpening.hasMatch(text));

bool _hasMediaBlockFence(String text, bool answerMedia) =>
    answerMedia &&
    text.contains(answerMediaFence) &&
    _mediaOpening.hasMatch(text);

const double _spacing = 10;
final _extensions = md.ExtensionSet(
  [
    const RichTableBlockSyntax(),
    for (final s in md.ExtensionSet.gitHubFlavored.blockSyntaxes)
      if (s is! md.TableSyntax) s,
  ],
  md.ExtensionSet.gitHubFlavored.inlineSyntaxes,
);

List<md.BlockSyntax> _blocks(
  bool components,
  bool answerMedia,
  AnswerUiEngine engine,
) =>
    [
      if (components) AnswerUiFenceSyntax(fenceTag: engine.fenceTag),
      if (answerMedia) const AnswerMediaSyntax(),
      const MathBlockSyntax(),
      const CalloutBlockSyntax(),
    ];

/// A stream keeps its completed Markdown subtrees (including completed Answer
/// UI blocks!) mounted by tracking exact [_lineOffset] alongside byte [_offset].
/// Storing raw chunk ranges (not built widgets) keeps element identity intact
/// across theme or dependency changes without discarding chunks.
class _AnswerMarkdown extends StatefulWidget {
  const _AnswerMarkdown({
    required this.source,
    required this.streaming,
    required this.components,
    required this.answerMedia,
    required this.selectable,
    required this.hasLocalLinkHandler,
    required this.engine,
    required this.buildBody,
  });

  final String source;
  final bool streaming;
  final bool components;
  final bool answerMedia;
  final bool selectable;
  final bool hasLocalLinkHandler;
  final AnswerUiEngine engine;
  final Widget Function(BuildContext, String, int lineOffset) buildBody;

  @override
  State<_AnswerMarkdown> createState() => _AnswerMarkdownState();
}

class _AnswerMarkdownState extends State<_AnswerMarkdown> {
  static const _target = 768;
  final _stableChunks = <({String text, int lineOffset})>[];
  final _stableWidgets = <Widget>[];
  int _offset = 0;
  int _lineOffset = 0;
  int _nextScan = _target;

  static final _wholeDocument =
      RegExp(r'\r|\]:|^[ \t]*(?:\$\$|\\\[)[ \t]*$', multiLine: true);

  void _reset() {
    _stableChunks.clear();
    _stableWidgets.clear();
    _offset = 0;
    _lineOffset = 0;
    _nextScan = _target;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // Rebuild cached widget wrappers on theme/locale changes without dropping
    // chunk boundaries or discarding AnswerUiSession state.
    _stableWidgets.clear();
  }

  @override
  void didUpdateWidget(_AnswerMarkdown oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.components != widget.components ||
        oldWidget.answerMedia != widget.answerMedia ||
        oldWidget.selectable != widget.selectable ||
        oldWidget.engine != widget.engine ||
        !widget.source.startsWith(oldWidget.source)) {
      _reset();
    } else if (oldWidget.streaming != widget.streaming ||
        oldWidget.hasLocalLinkHandler != widget.hasLocalLinkHandler) {
      // Rebuild sealed widget wrappers so post-stream callbacks (such as
      // onOpenLocalLink) replace null streaming closures while preserving
      // chunk boundaries and AnswerUiSession state.
      _stableWidgets.clear();
    }
  }

  @override
  Widget build(BuildContext context) {
    final data = widget.source;
    if ((_offset > 0 || widget.streaming && data.length >= _nextScan) &&
        (_wholeDocument.hasMatch(data) ||
            _hasMediaBlockFence(data, widget.answerMedia))) {
      _reset();
    } else if (widget.streaming && data.length >= _nextScan) {
      final tail = data.substring(_offset);
      final cut = _breakBeforeTail(
        tail,
        widget.components,
        widget.answerMedia,
        widget.engine,
      );
      if (cut.charOffset >= _target ~/ 2) {
        final chunk = tail.substring(0, cut.charOffset);
        _stableChunks.add((text: chunk, lineOffset: _lineOffset));
        _stableWidgets.add(widget.buildBody(context, chunk, _lineOffset));
        _offset += cut.charOffset;
        _lineOffset += cut.lineCount;
      }
      _nextScan =
          data.length + (cut.charOffset == 0 ? _target ~/ 2 : _target);
    }
    if (_stableWidgets.length != _stableChunks.length) {
      _stableWidgets
        ..clear()
        ..addAll([
          for (final c in _stableChunks)
            widget.buildBody(context, c.text, c.lineOffset),
        ]);
    }
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: _spacing,
      children: [
        ..._stableWidgets,
        widget.buildBody(context, data.substring(_offset), _lineOffset),
      ],
    );
  }
}

/// Ask the same block parser that renders the answer where it consumed a
/// top-level blank line. A fenced example, list, quote or `ui` block owns
/// its internal newlines, regardless of their spelling or indentation.
({int charOffset, int lineCount}) _breakBeforeTail(
  String source,
  bool components,
  bool answerMedia,
  AnswerUiEngine engine,
) {
  if (!source.contains('\n\n')) return (charOffset: 0, lineCount: 0);
  final lines = const LineSplitter().convert(source).map(md.Line.new).toList();
  final gap = _TopLevelGap(lines);
  final parser = md.BlockParser(
    lines,
    md.Document(
      blockSyntaxes: [gap, ..._blocks(components, answerMedia, engine)],
      extensionSet: _extensions,
      encodeHtml: false,
    ),
  );
  parser.parseLines();
  if (gap.last == null) return (charOffset: 0, lineCount: 0);
  var offset = 0;
  var lineCount = 0;
  for (final line in lines) {
    offset += line.content.length + 1;
    lineCount++;
    if (identical(line, gap.last)) {
      return (charOffset: offset, lineCount: lineCount);
    }
  }
  return (charOffset: 0, lineCount: 0);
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

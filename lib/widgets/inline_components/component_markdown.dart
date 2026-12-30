import 'dart:convert';

import 'package:ai_chat/models/chat/answer_component_syntax.dart';
import 'package:ai_chat/models/chat/answer_math_block_syntax.dart';
import 'package:ai_chat/models/chat/answer_media.dart';
import 'package:ai_chat/models/inline_components/inline_document.dart';
import 'package:flutter/material.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:markdown/markdown.dart' as md;

import '../animations/action_mark.dart';
import '../markdown/callout_block_syntax.dart';
import 'inline_view.dart';

export 'package:ai_chat/models/chat/answer_component_syntax.dart';

/// Keep identical neighboring blocks independent across streamed text appends.
class ComponentBuilder extends MarkdownElementBuilder {
  /// The host supplies the existing Markdown renderer for nested text.
  ComponentBuilder(this.markdown);
  final Widget Function(String) markdown;

  @override
  bool isBlockElement() => true;

  @override
  Widget visitElementAfter(md.Element element, TextStyle? preferredStyle) {
    final source = element.attributes['source']!;
    if (element.attributes['closed'] != 'true') {
      return const PendingAnswerBlock();
    }
    return InlineView(
        key: ValueKey((element.attributes['line'], source)),
        source: source,
        markdown: markdown);
  }
}

/// Inherited because MarkdownBody caches children while the text is unchanged.
class ComponentPhase extends InheritedWidget {
  const ComponentPhase(
      {super.key, required this.streaming, required super.child});

  /// Whether another delta can still complete an open fence.
  final bool streaming;
  @override
  bool updateShouldNotify(ComponentPhase oldWidget) =>
      streaming != oldWidget.streaming;
}

/// Indicates a streamed fence that has not received its closing delimiter.
class PendingAnswerBlock extends StatelessWidget {
  const PendingAnswerBlock({super.key});
  @override
  Widget build(BuildContext context) {
    final phase = context.dependOnInheritedWidgetOfExactType<ComponentPhase>();
    if (phase?.streaming != true) return const Text('内容未生成完整');
    return const Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        ActionMark(glyph: ActionGlyph.write, running: true),
        SizedBox(width: 8),
        Flexible(child: Text('正在生成…')),
      ],
    );
  }
}

/// Preserve prose and examples, replacing rendered blocks with readable text.
String readableAnswer(String text,
    {bool components = true, Map<int, ResolvedAnswerMedia>? mediaByLine}) {
  final hasComponent = components && text.contains('component');
  final hasMedia = mediaByLine != null && text.contains(answerMediaFence);
  if (!hasComponent && !hasMedia) {
    return text;
  }
  final lines = const LineSplitter().convert(text);
  final document = md.Document(
    extensionSet: md.ExtensionSet.gitHubFlavored,
    blockSyntaxes: [
      if (components) const ComponentSyntax(),
      if (hasMedia) const AnswerMediaSyntax(),
      const MathBlockSyntax(),
      const CalloutBlockSyntax(),
    ],
  );
  final nodes = document.parseLines(lines);
  var changed = false;
  for (final node in nodes.reversed.whereType<md.Element>()) {
    if (node.tag != 'inline-component' && node.tag != answerMediaFence) {
      continue;
    }
    final start = int.parse(node.attributes['line']!);
    final length = int.parse(node.attributes['length']!);
    final source = node.attributes['source']!;
    final closed = node.attributes['closed'] == 'true';
    final description = node.tag == answerMediaFence
        ? _readableMedia(closed ? AnswerMediaReference.parse(source) : null,
            closed ? (mediaByLine?[start]) : null)
        : (closed ? InlineDocument.parse(source)?.text : null) ??
            InlineDocument.fallback(source);
    lines.replaceRange(start, start + length, [description]);
    changed = true;
  }
  return changed ? lines.join('\n') : text;
}

String _readableMedia(
    AnswerMediaReference? reference, ResolvedAnswerMedia? media) {
  if (reference == null) return '媒体内容不可用';
  final caption = reference.caption;
  return switch (media) {
    ResolvedAnswerPhoto(:final url) =>
      '$caption\n图片来源：[${Uri.parse(url).host}](<$url>)',
    _ => caption,
  };
}

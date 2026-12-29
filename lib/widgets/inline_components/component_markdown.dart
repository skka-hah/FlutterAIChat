import 'dart:convert';

import 'package:ai_chat/models/inline_components/inline_document.dart';
import 'package:flutter/material.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:markdown/markdown.dart' as md;

import '../animations/action_mark.dart';
import '../markdown/callout_block_syntax.dart';
import '../markdown/math_block_syntax.dart';
import 'inline_view.dart';

/// Recognize dedicated top-level fences. Markdown owns code, quotes and lists.
class ComponentSyntax extends md.BlockSyntax {
  const ComponentSyntax();
  static final _opening = RegExp(r'^ {0,3}(```|~~~)[ \t]*component[ \t]*$');

  @override
  RegExp get pattern => _opening;

  @override
  bool canParse(md.BlockParser parser) =>
      parser.parentSyntax == null && super.canParse(parser);

  @override
  md.Node parse(md.BlockParser parser) {
    final marker = pattern.firstMatch(parser.current.content)![1]!;
    final start = parser.lines.indexOf(parser.current);
    final block = md.Element.empty('inline-component');
    block.attributes['line'] = start.toString();
    parser.advance();
    final lines = <String>[];
    while (!parser.isDone) {
      final line = parser.current.content;
      parser.advance();
      if (line.trim() == marker) {
        block.attributes['closed'] = 'true';
        break;
      }
      lines.add(line);
    }
    block.attributes['source'] = lines.join('\n');
    block.attributes['length'] =
        (lines.length + (block.attributes.containsKey('closed') ? 2 : 1))
            .toString();
    return block;
  }
}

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
      return const _UnfinishedComponent();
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

class _UnfinishedComponent extends StatelessWidget {
  const _UnfinishedComponent();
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

/// Preserve prose and example fences exactly, replacing only real components.
String readableAnswer(String text) {
  if (!text.contains('component')) return text;
  final lines = const LineSplitter().convert(text);
  final document = md.Document(
    extensionSet: md.ExtensionSet.gitHubFlavored,
    blockSyntaxes: const [
      ComponentSyntax(),
      MathBlockSyntax(),
      CalloutBlockSyntax()
    ],
  );
  final nodes = document.parseLines(lines);
  var changed = false;
  for (final node in nodes.reversed.whereType<md.Element>()) {
    if (node.tag != 'inline-component') continue;
    final start = int.parse(node.attributes['line']!);
    final length = int.parse(node.attributes['length']!);
    final source = node.attributes['source']!;
    final description = node.attributes['closed'] == 'true'
        ? InlineDocument.parse(source)?.text
        : null;
    lines.replaceRange(start, start + length, [
      description ?? InlineDocument.fallback(source),
    ]);
    changed = true;
  }
  return changed ? lines.join('\n') : text;
}

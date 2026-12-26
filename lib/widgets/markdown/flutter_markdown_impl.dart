import 'package:flutter/material.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:markdown/markdown.dart' as md;
import 'package:url_launcher/url_launcher.dart';

import '../inline_components/component_markdown.dart';
import 'callout_block_syntax.dart';
import 'code_block_builder.dart';
import 'flutter_markdown_reader_tokens.dart';
import 'markdown_callout_builder.dart';
import 'markdown_math_builder.dart';
import 'math_block_syntax.dart';
import 'math_inline_syntax.dart';
import 'rich_table_block_syntax.dart';
import 'rich_table_element_builder.dart';

class FlutterMarkdownImpl extends StatelessWidget {
  final String data;
  final bool selectable;

  /// Only enabled by the assistant answer host.
  final bool components;

  /// Embedded copy cannot open links or load external media.
  final bool embedded;
  const FlutterMarkdownImpl({
    super.key,
    required this.data,
    this.selectable = false,
    this.components = false,
    this.embedded = false,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final reader = FlutterMarkdownReaderTokens.build(context);

    return RepaintBoundary(
      child: MarkdownBody(
        data: data,
        selectable: selectable,
        fitContent: false,
        onTapLink:
            embedded ? null : (text, href, title) => _launchUrl(text, href),
        imageBuilder: embedded ? (uri, title, alt) => Text(alt ?? '') : null,
        extensionSet: md.ExtensionSet(
          [
            const RichTableBlockSyntax(),
            for (final s in md.ExtensionSet.gitHubFlavored.blockSyntaxes)
              if (s is! md.TableSyntax) s,
          ],
          md.ExtensionSet.gitHubFlavored.inlineSyntaxes,
        ),
        blockSyntaxes: [
          if (components) const ComponentSyntax(),
          const MathBlockSyntax(),
          const CalloutBlockSyntax(),
        ],
        inlineSyntaxes: [
          MathInlineSyntax(),
        ],
        styleSheet: MarkdownStyleSheet(
          p: reader.body,
          h1: reader.h1,
          h2: reader.h2,
          h3: reader.h3,
          listBullet: reader.secondaryBody.copyWith(height: 1.46),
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
          strong: reader.body.copyWith(fontWeight: FontWeight.w500),
          em: reader.body.copyWith(fontStyle: FontStyle.italic),
          textAlign: WrapAlignment.start,
          blockSpacing: 10,
          listIndent: 17,
          h1Padding: const EdgeInsets.only(top: 5, bottom: 6),
          h2Padding: const EdgeInsets.only(top: 15, bottom: 6),
          h3Padding: const EdgeInsets.only(top: 12, bottom: 5),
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

  Future<void> _launchUrl(String text, String? href) async {
    String url = href ?? text;
    final Uri uri = Uri.parse(url);
    if (!await launchUrl(uri, mode: LaunchMode.platformDefault)) {
      throw Exception('无法打开链接: $url');
    }
  }
}

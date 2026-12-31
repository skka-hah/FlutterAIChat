import 'package:ai_chat/theme/app_theme_spec.dart';
import 'package:ai_chat/theme/app_typography.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../chat_blocks/answer_action_button.dart';
import '../shared/app_chat_icons.dart';
import '../shared/highlighted_code_content.dart';
import '../technical_content_surface.dart';
import 'flutter_markdown_reader_tokens.dart';

class CodeBlockWidget extends StatefulWidget {
  final String code;
  final String language;

  const CodeBlockWidget({
    super.key,
    required this.code,
    required this.language,
  });

  @override
  State<CodeBlockWidget> createState() => _CodeBlockWidgetState();
}

class _CodeBlockWidgetState extends State<CodeBlockWidget> {
  bool _autoLineBreak = true;

  @override
  Widget build(BuildContext context) {
    final reader = FlutterMarkdownReaderTokens.build(context);
    final content = Container(
      width: double.infinity,
      color: reader.codeBlockBackgroundColor,
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
      child: HighlightedCodeContent(
        code: widget.code,
        language: widget.language,
        autoLineBreak: _autoLineBreak,
        fontSize: FlutterMarkdownReaderTokens.codeSize,
        lineHeight: FlutterMarkdownReaderTokens.codeHeight,
      ),
    );

    return TechnicalContentSurface(
      backgroundColor: reader.codePanelBackgroundColor,
      headerBackgroundColor: reader.codeBlockBackgroundColor.withValues(
        alpha: 0.78,
      ),
      header: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Expanded(
            child: TechnicalContentLabel(text: widget.language.toUpperCase()),
          ),
          AnswerActionButton(
            icon: _autoLineBreak ? LucideIcons.wrapText : LucideIcons.wrapText,
            tooltip: _autoLineBreak ? '关闭自动换行' : '开启自动换行',
            selected: _autoLineBreak,
            onPressed: () => setState(() => _autoLineBreak = !_autoLineBreak),
          ),
          _CopyButton(code: widget.code),
        ],
      ),
      contentPadding: EdgeInsets.zero,
      child: content,
    );
  }
}

// 复制按钮组件
class _CopyButton extends StatefulWidget {
  final String code;

  const _CopyButton({required this.code});

  @override
  State<_CopyButton> createState() => _CopyButtonState();
}

class _CopyButtonState extends State<_CopyButton> {
  bool _isCopied = false;

  Future<void> _copyCode() async {
    await Clipboard.setData(ClipboardData(text: widget.code));
    if (!mounted) return;
    setState(() => _isCopied = true);
    await Future.delayed(const Duration(seconds: 2));
    if (mounted) {
      setState(() => _isCopied = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return AnswerActionButton.action(
      action: _isCopied ? AppChatIcon.copied : AppChatIcon.copy,
      tooltip: _isCopied ? '已复制' : '复制代码',
      onPressed: _copyCode,
    );
  }
}

class CodeSegmentWidget extends StatelessWidget {
  final String code;

  const CodeSegmentWidget({super.key, required this.code});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2.5),
      decoration: BoxDecoration(
        color: Theme.of(context)
            .extension<AppThemeSpec>()!
            .toolWorkflowSurface
            .withValues(alpha: 0.42),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Text(
        code,
        style: AppTypography.codeStyle(
          color: Theme.of(context)
              .extension<AppThemeSpec>()!
              .primaryText
              .withValues(alpha: 0.9),
          fontSize: FlutterMarkdownReaderTokens.codeSize,
          height: FlutterMarkdownReaderTokens.codeHeight,
        ),
      ),
    );
  }
}

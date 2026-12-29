import 'package:ai_chat/theme/app_theme_context.dart';
import 'package:ai_chat/theme/app_typography.dart';
import 'package:ai_chat/widgets/markdown/flutter_markdown_impl.dart';
import 'package:ai_chat/widgets/shared/app_bottom_sheet.dart';
import 'package:ai_chat/widgets/shared/app_chat_icons.dart';
import 'package:flutter/cupertino.dart'
    show CupertinoColors, CupertinoTextSelectionToolbarButton;
import 'package:flutter/material.dart';

import 'answer_action_button.dart';

/// One selection across an answer's rendered paragraphs. The footer and
/// reasoning are outside the selectable content, including for Select All.
class AnswerSelection extends StatefulWidget {
  const AnswerSelection({
    super.key,
    required this.child,
    required this.onQuote,
    required this.footer,
    this.scrollable = false,
  });

  /// Markdown uses Text.rich here so a paragraph doesn't own a second menu.
  final Widget child;

  /// Only completed answers accept excerpts.
  final ValueChanged<String>? onQuote;

  /// Only the picker scrolls. The chat timeline owns scrolling in the answer.
  final bool scrollable;

  /// Distinguish an empty selection (open the picker) from Select All (copy only).
  final Widget Function(bool hasSelection, VoidCallback? quoteSelection) footer;

  @override
  State<AnswerSelection> createState() => _AnswerSelectionState();
}

class _AnswerContent extends StaticSelectionContainerDelegate {
  // Check the rendered selection range, not the Markdown source. Bold text,
  // links and inline results can differ substantially from their source.
  bool get isExcerpt {
    final range = getSelection();
    if (range == null) return false;
    final length = (range.endOffset - range.startOffset).abs();
    return length > 0 && length < contentLength;
  }

  // Flutter concatenates selectable fragments without a separator. Preserve
  // paragraph breaks while keeping adjacent spans on the same line together.
  String get excerpt {
    final text = StringBuffer();
    double? previousBottom;
    for (final child in selectables) {
      final fragment = child.getSelectedContent()?.plainText;
      if (fragment == null || fragment.isEmpty) continue;
      final boxes = child.boundingBoxes;
      if (boxes.isNotEmpty) {
        final transform = getTransformFrom(child);
        final top = MatrixUtils.transformRect(transform, boxes.first).top;
        if (previousBottom != null && top >= previousBottom) text.writeln();
        previousBottom =
            MatrixUtils.transformRect(transform, boxes.last).bottom;
      }
      text.write(fragment);
    }
    return text.toString().trim();
  }
}

class _AnswerSelectionState extends State<AnswerSelection> {
  final _area = GlobalKey<SelectionAreaState>();
  final _content = _AnswerContent();
  bool _hasSelection = false;
  bool _canQuote = false;

  void _select(String text) {
    final hasSelection = text.isNotEmpty;
    final canQuote =
        hasSelection && text.trim().isNotEmpty && _content.isExcerpt;
    if (hasSelection == _hasSelection && canQuote == _canQuote) return;
    setState(() {
      _hasSelection = hasSelection;
      _canQuote = canQuote;
    });
  }

  void _quote() {
    final onQuote = widget.onQuote;
    if (onQuote == null || !_content.isExcerpt) return;
    final excerpt = _content.excerpt;
    if (excerpt.isEmpty) return;
    final region = _area.currentState!.selectableRegion;
    region.hideToolbar();
    region.clearSelection();
    onQuote(excerpt);
  }

  @override
  void dispose() {
    _content.dispose();
    super.dispose();
  }

  Widget _menu(BuildContext context, SelectableRegionState region) {
    final items = [
      if (widget.onQuote != null && _canQuote)
        ContextMenuButtonItem(label: '引用追问', onPressed: _quote),
      for (final item in region.contextMenuButtonItems)
        item.copyWith(
            label: switch (item.type) {
          ContextMenuButtonType.copy => '复制',
          ContextMenuButtonType.selectAll => '全选',
          ContextMenuButtonType.share => '分享',
          _ => item.label,
        }),
    ];
    if (Theme.of(context).platform != TargetPlatform.iOS) {
      return AdaptiveTextSelectionToolbar.buttonItems(
        anchors: region.contextMenuAnchors,
        buttonItems: items,
      );
    }
    // Keep Cupertino's placement and touch feedback with our CJK reading font.
    final style = AppTypography.uiStyle(
        context: context,
        color: CupertinoColors.label.resolveFrom(context),
        fontSize: 15,
        height: 1.2);
    return AdaptiveTextSelectionToolbar(
      anchors: region.contextMenuAnchors,
      children: [
        for (final item in items)
          CupertinoTextSelectionToolbarButton(
            onPressed: item.onPressed,
            child: Text(
              AdaptiveTextSelectionToolbar.getButtonLabel(context, item),
              style: style,
            ),
          ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final selection = SelectionArea(
      key: _area,
      onSelectionChanged: (content) => _select(content?.plainText ?? ''),
      contextMenuBuilder: _menu,
      child: SelectionContainer(delegate: _content, child: widget.child),
    );
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (widget.scrollable)
          Flexible(child: SingleChildScrollView(child: selection))
        else
          selection,
        widget.footer(_hasSelection, _canQuote ? _quote : null),
      ],
    );
  }
}

/// A second entry point for readers who reach the end without selecting text.
/// The text-only export makes chart values selectable without cloning controls.
Future<String?> pickAnswerExcerpt(BuildContext context, String text) {
  final spacing = context.appThemeSpec.core.spacing;
  return showAppBottomSheet<String>(
    context: context,
    mode: AppBottomSheetMode.adaptive,
    title: '选取引用片段',
    subtitle: '长按选中文字，拖动手柄调整范围',
    bodyPadding: EdgeInsets.symmetric(horizontal: spacing.lg),
    body: Builder(
      builder: (sheetContext) => AnswerSelection(
        scrollable: true,
        onQuote: (excerpt) => Navigator.pop(sheetContext, excerpt),
        footer: (_, quote) => Align(
          alignment: Alignment.centerRight,
          child: AnswerActionButton.action(
            action: AppChatIcon.quote,
            onPressed: quote,
          ),
        ),
        child: FlutterMarkdownImpl(data: text, embedded: true),
      ),
    ),
  );
}

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../runtime/evaluator.dart';
import '../theme/answer_ui_theme.dart';
import 'renderer_context.dart';
import 'shared_ui_primitives.dart';

/// Builds renderers for Layer A Action, Learning, and Interactive Controls.
///
/// Every interactive component persists its state in `ctx.session` via `$state`
/// bindings or `readLocal`/`writeLocal(element.path)` so streaming updates never
/// reset user choices.
Map<String, AnswerUiNodeRenderer> buildActionControlRenderers() =>
    <String, AnswerUiNodeRenderer>{
      // Action & Learning
      'Checklist': _renderChecklist,
      'Accordion': _renderAccordion,
      'Tabs': _renderTabs,
      'Quiz': _renderQuiz,
      'Flashcard': _renderFlashcard,

      // Interactive Controls
      'Slider': _renderSlider,
      'Segmented': _renderSegmented,
      'Toggle': _renderToggle,
      'NumberInput': _renderNumberInput,
      'Select': _renderSelect,
      'ActionButton': _renderActionButton,
    };

// ─────────────────────────────────────────────────────────────────────────────
// 1. Checklist
// ─────────────────────────────────────────────────────────────────────────────

class _ChecklistItem {
  const _ChecklistItem({
    required this.label,
    this.detail,
    this.initialDone = false,
  });

  final String label;
  final String? detail;
  final bool initialDone;
}

Widget _renderChecklist(
  BuildContext context,
  UiResolvedElement element,
  AnswerUiRenderContext ctx,
) {
  final theme = ctx.theme;
  final title = _optionalString(element.props['title']);
  final binding = _asStateBinding(element.props['state']);
  final items = _parseChecklistItems(element.props['items']);

  if (items.isEmpty && title == null) {
    return const SizedBox.shrink();
  }

  final overrides =
      ctx.session.readLocal<Map<int, bool>>(element.path) ?? const <int, bool>{};
  final Set<int> checked = <int>{
    for (var i = 0; i < items.length; i++)
      if (overrides[i] ?? items[i].initialDone) i,
  };

  final completedCount =
      checked.where((idx) => idx >= 0 && idx < items.length).length;
  final total = items.length;
  final progress = total > 0 ? (completedCount / total).clamp(0.0, 1.0) : 0.0;
  final allDone = total > 0 && completedCount == total;
  final motionQuick = theme.motion(context, theme.motionQuick);

  void toggleItem(int index) {
    final nextOverrides = Map<int, bool>.of(overrides);
    final wasChecked = checked.contains(index);
    nextOverrides[index] = !wasChecked;
    ctx.session.writeLocal(element.path, Map<int, bool>.unmodifiable(nextOverrides));
    if (binding != null) {
      final nextCount = [
        for (var i = 0; i < items.length; i++)
          if (nextOverrides[i] ?? items[i].initialDone) i,
      ].length;
      ctx.session.setState(binding.name, nextCount);
    }
  }

  return Padding(
    padding: EdgeInsets.symmetric(vertical: theme.spacingXs),
    child: Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: EdgeInsets.only(bottom: theme.spacingSm + 2),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  if (title != null)
                    Expanded(
                      child: Text(
                        title,
                        style: theme.uiStyle(
                          15,
                          weight: FontWeight.w600,
                          color: theme.textPrimary,
                        ),
                      ),
                    )
                  else
                    const Spacer(),
                  if (title != null) SizedBox(width: theme.spacingSm),
                  DecoratedBox(
                    decoration: BoxDecoration(
                      color: allDone
                          ? theme.toneTintSurface('positive')
                          : theme.surfaceSubtle,
                      borderRadius: BorderRadius.circular(999),
                      border: allDone
                          ? Border.all(color: theme.toneBorder('positive'))
                          : null,
                    ),
                    child: Padding(
                      padding: EdgeInsets.symmetric(
                        horizontal: theme.spacingSm + 2,
                        vertical: 3,
                      ),
                      child: Text(
                        theme.strings.checklistProgress(completedCount, total),
                        style: theme.uiStyle(
                          12,
                          weight: FontWeight.w500,
                          color: allDone ? theme.positive : theme.textSecondary,
                          tabular: true,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
              SizedBox(height: theme.spacingSm),
              ClipRRect(
                borderRadius: BorderRadius.circular(2),
                child: SizedBox(
                  height: 4,
                  child: DecoratedBox(
                    decoration: BoxDecoration(color: theme.surfaceMuted),
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: AnimatedFractionallySizedBox(
                        duration: motionQuick,
                        curve: Curves.easeOut,
                        widthFactor: progress,
                        heightFactor: 1,
                        child: AnimatedContainer(
                          duration: motionQuick,
                          color: allDone ? theme.positive : theme.accent,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
        if (items.isNotEmpty)
          Divider(height: 1, thickness: 1, color: theme.subtleBorder),
        for (var i = 0; i < items.length; i++) ...[
          if (i > 0)
            Divider(
              height: 1,
              thickness: 1,
              color: theme.subtleBorder,
            ),
          _ChecklistRow(
            item: items[i],
            done: checked.contains(i),
            theme: theme,
            onTap: () => toggleItem(i),
          ),
        ],
        if (items.isNotEmpty)
          Divider(height: 1, thickness: 1, color: theme.subtleBorder),
      ],
    ),
  );
}

class _ChecklistRow extends StatelessWidget {
  const _ChecklistRow({
    required this.item,
    required this.done,
    required this.theme,
    required this.onTap,
  });

  final _ChecklistItem item;
  final bool done;
  final AnswerUiThemeData theme;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final duration = theme.motion(context, theme.motionQuick);
    return UiPressable(
      borderRadius: BorderRadius.circular(theme.radiusSm),
      selected: done,
      semanticLabel: theme.strings.checklistItemSemantic(item.label, done),
      onTap: onTap,
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 46),
        child: Padding(
          padding: EdgeInsets.symmetric(
            horizontal: theme.spacingXs,
            vertical: theme.spacingSm + 2,
          ),
          child: Row(
            crossAxisAlignment: item.detail != null
                ? CrossAxisAlignment.start
                : CrossAxisAlignment.center,
            children: [
              Padding(
                padding: EdgeInsets.only(top: item.detail != null ? 2 : 0),
                child: AnimatedContainer(
                  duration: duration,
                  curve: Curves.easeOut,
                  width: 20,
                  height: 20,
                  decoration: BoxDecoration(
                    color: done ? theme.accent : Colors.transparent,
                    borderRadius: BorderRadius.circular(6),
                    border: Border.all(
                      color: done ? theme.accent : theme.border,
                      width: 1.5,
                    ),
                  ),
                  alignment: Alignment.center,
                  child: AnimatedOpacity(
                    duration: duration,
                    opacity: done ? 1 : 0,
                    child: Icon(
                      Icons.check_rounded,
                      size: 14,
                      color: theme.textInverse,
                    ),
                  ),
                ),
              ),
              SizedBox(width: theme.spacingMd),
              Expanded(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      item.label,
                      style: theme
                          .uiStyle(
                            14.5,
                            weight: FontWeight.w500,
                            color: done ? theme.textTertiary : theme.textPrimary,
                          )
                          .copyWith(
                            decoration: done
                                ? TextDecoration.lineThrough
                                : TextDecoration.none,
                            decorationColor: theme.textTertiary,
                          ),
                    ),
                    if (item.detail != null) ...[
                      const SizedBox(height: 2),
                      Text(
                        item.detail!,
                        style: theme.uiStyle(
                          13,
                          color: done ? theme.textTertiary : theme.textSecondary,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

List<_ChecklistItem> _parseChecklistItems(Object? raw) {
  if (raw is! List<Object?>) return const <_ChecklistItem>[];
  final items = <_ChecklistItem>[];
  for (final entry in raw) {
    if (entry == null) continue;
    if (entry is String) {
      final label = entry.trim();
      if (label.isNotEmpty) {
        items.add(_ChecklistItem(label: label));
      }
      continue;
    }
    if (entry is List<Object?>) {
      if (entry.isEmpty) continue;
      final label = entry[0]?.toString().trim() ?? '';
      if (label.isEmpty) continue;
      String? detail;
      var done = false;
      if (entry.length == 2) {
        if (entry[1] is bool) {
          done = entry[1] as bool;
        } else {
          detail = _optionalString(entry[1]);
        }
      } else if (entry.length >= 3) {
        detail = _optionalString(entry[1]);
        done = _toBool(entry[2]);
      }
      items.add(_ChecklistItem(label: label, detail: detail, initialDone: done));
      continue;
    }
    if (entry is Map<Object?, Object?>) {
      final label = _optionalString(entry['label'] ?? entry['title']);
      if (label == null) continue;
      final detail = _optionalString(entry['detail'] ?? entry['subtitle']);
      final done = _toBool(entry['done'] ?? entry['checked']);
      items.add(_ChecklistItem(label: label, detail: detail, initialDone: done));
      continue;
    }
    final fallback = entry.toString().trim();
    if (fallback.isNotEmpty) {
      items.add(_ChecklistItem(label: fallback));
    }
  }
  return items;
}

// ─────────────────────────────────────────────────────────────────────────────
// 2. Accordion
// ─────────────────────────────────────────────────────────────────────────────

class _AccordionEntry {
  const _AccordionEntry({
    required this.title,
    required this.body,
  });

  final String title;
  final Object? body;
}

Widget _renderAccordion(
  BuildContext context,
  UiResolvedElement element,
  AnswerUiRenderContext ctx,
) {
  final theme = ctx.theme;
  final entries = _parseAccordionEntries(element.props['items']);
  if (entries.isEmpty) return const SizedBox.shrink();

  final expanded =
      ctx.session.readLocal<Set<int>>(element.path) ?? const <int>{};
  final duration = theme.motion(context, theme.motionStandard);

  void toggleSection(int index) {
    final next = Set<int>.of(expanded);
    if (!next.add(index)) {
      next.remove(index);
    }
    ctx.session.writeLocal(element.path, Set<int>.unmodifiable(next));
  }

  return Padding(
    padding: EdgeInsets.symmetric(vertical: theme.spacingXs),
    child: Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Divider(height: 1, thickness: 1, color: theme.subtleBorder),
        for (var i = 0; i < entries.length; i++) ...[
          if (i > 0)
            Divider(height: 1, thickness: 1, color: theme.subtleBorder),
          _AccordionSection(
            entry: entries[i],
            expanded: expanded.contains(i),
            duration: duration,
            ctx: ctx,
            onToggle: () => toggleSection(i),
          ),
        ],
        Divider(height: 1, thickness: 1, color: theme.subtleBorder),
      ],
    ),
  );
}

class _AccordionSection extends StatelessWidget {
  const _AccordionSection({
    required this.entry,
    required this.expanded,
    required this.duration,
    required this.ctx,
    required this.onToggle,
  });

  final _AccordionEntry entry;
  final bool expanded;
  final Duration duration;
  final AnswerUiRenderContext ctx;
  final VoidCallback onToggle;

  @override
  Widget build(BuildContext context) {
    final theme = ctx.theme;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        UiPressable(
          borderRadius: BorderRadius.circular(theme.radiusSm),
          semanticLabel: theme.strings.accordionSemantic(entry.title, expanded),
          onTap: onToggle,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 46),
            child: Padding(
              padding: EdgeInsets.symmetric(
                horizontal: theme.spacingXs,
                vertical: theme.spacingSm + 2,
              ),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      entry.title,
                      style: theme.uiStyle(
                        15,
                        weight: FontWeight.w500,
                        color: theme.textPrimary,
                      ),
                    ),
                  ),
                  SizedBox(width: theme.spacingSm),
                  AnimatedRotation(
                    turns: expanded ? 0.5 : 0.0,
                    duration: duration,
                    curve: Curves.easeOut,
                    child: Icon(
                      Icons.keyboard_arrow_down_rounded,
                      size: 20,
                      color: theme.textSecondary,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
        ClipRect(
          child: AnimatedSize(
            duration: duration,
            curve: Curves.easeOut,
            alignment: Alignment.topCenter,
            child: expanded
                ? Padding(
                    padding: EdgeInsets.fromLTRB(
                      theme.spacingXs,
                      0,
                      theme.spacingXs,
                      theme.spacingMd,
                    ),
                    child: _buildAccordionBody(entry.body, ctx),
                  )
                : const SizedBox(width: double.infinity, height: 0),
          ),
        ),
      ],
    );
  }

  Widget _buildAccordionBody(Object? body, AnswerUiRenderContext ctx) {
    final theme = ctx.theme;
    if (body is UiResolvedNode) {
      return ctx.renderNode(body);
    }
    if (body is List<Object?>) {
      final nodes = body.whereType<UiResolvedNode>().toList(growable: false);
      if (nodes.isNotEmpty) {
        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (var i = 0; i < nodes.length; i++) ...[
              if (i > 0) SizedBox(height: theme.spacingSm),
              ctx.renderNode(nodes[i]),
            ],
          ],
        );
      }
      final joined = body
          .where((e) => e != null)
          .map((e) => e.toString().trim())
          .where((s) => s.isNotEmpty)
          .join('\n');
      return Text(
        joined,
        style: theme.documentStyle(14, color: theme.textSecondary),
      );
    }
    final text = body?.toString() ?? '';
    return Text(
      text,
      style: theme.documentStyle(14, color: theme.textSecondary),
    );
  }
}

List<_AccordionEntry> _parseAccordionEntries(Object? raw) {
  if (raw is! List<Object?>) return const <_AccordionEntry>[];
  final result = <_AccordionEntry>[];
  for (final item in raw) {
    if (item is List<Object?> && item.isNotEmpty) {
      final title = item[0]?.toString().trim() ?? '';
      if (title.isEmpty) continue;
      final body = item.length > 1 ? item[1] : '';
      result.add(_AccordionEntry(title: title, body: body));
    } else if (item is Map<Object?, Object?>) {
      final title = _optionalString(item['title'] ?? item['label']);
      if (title == null) continue;
      result.add(_AccordionEntry(
        title: title,
        body: item['body'] ?? item['content'] ?? '',
      ));
    } else if (item is String && item.trim().isNotEmpty) {
      result.add(_AccordionEntry(title: item.trim(), body: ''));
    }
  }
  return result;
}

// ─────────────────────────────────────────────────────────────────────────────
// 3. Tabs
// ─────────────────────────────────────────────────────────────────────────────

Widget _renderTabs(
  BuildContext context,
  UiResolvedElement element,
  AnswerUiRenderContext ctx,
) {
  final theme = ctx.theme;
  final labels = _parseStringList(element.props['labels']);
  final children = element.children;
  final tabCount = labels.isNotEmpty ? labels.length : children.length;
  if (tabCount == 0) return const SizedBox.shrink();

  final binding = _asStateBinding(element.props['state']);
  final int rawIndex;
  if (binding != null) {
    final stateVal = ctx.session.readState(binding.name);
    if (stateVal is num && stateVal.isFinite) {
      rawIndex = stateVal.round();
    } else if (stateVal is String) {
      final byLabel = labels.indexOf(stateVal);
      rawIndex = byLabel >= 0 ? byLabel : (int.tryParse(stateVal) ?? 0);
    } else {
      rawIndex = 0;
    }
  } else {
    rawIndex = ctx.session.readLocal<int>(element.path) ?? 0;
  }

  final activeIndex = rawIndex.clamp(0, tabCount - 1);
  final options = <(int, String)>[
    for (var i = 0; i < tabCount; i++)
      (i, i < labels.length && labels[i].isNotEmpty ? labels[i] : 'Tab ${i + 1}'),
  ];

  void selectTab(int nextIndex) {
    final clamped = nextIndex.clamp(0, tabCount - 1);
    if (binding != null) {
      final currentVal = ctx.session.readState(binding.name);
      if (currentVal is String && clamped < labels.length) {
        ctx.session.setState(binding.name, labels[clamped]);
      } else {
        ctx.session.setState(binding.name, clamped);
      }
    } else {
      ctx.session.writeLocal(element.path, clamped);
    }
  }

  final Widget activeChild = activeIndex < children.length
      ? ctx.renderNode(children[activeIndex])
      : const SizedBox.shrink();

  return Column(
    mainAxisSize: MainAxisSize.min,
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      UiChoiceBar<int>(
        value: activeIndex,
        options: options,
        tabs: true,
        onChanged: selectTab,
      ),
      if (activeIndex < children.length) SizedBox(height: theme.spacingMd),
      AnimatedSize(
        duration: theme.motion(context, theme.motionQuick),
        curve: Curves.easeOut,
        alignment: Alignment.topCenter,
        child: KeyedSubtree(
          key: ValueKey('tab:${element.path}:$activeIndex'),
          child: activeChild,
        ),
      ),
    ],
  );
}

// ─────────────────────────────────────────────────────────────────────────────
// 4. Quiz
// ─────────────────────────────────────────────────────────────────────────────

Widget _renderQuiz(
  BuildContext context,
  UiResolvedElement element,
  AnswerUiRenderContext ctx,
) {
  final theme = ctx.theme;
  final question = _optionalString(element.props['question']) ?? '';
  final options = _parseStringList(element.props['options']);
  if (question.isEmpty && options.isEmpty) return const SizedBox.shrink();

  final rawAnswer = _asInt(element.props['answer']) ?? 0;
  final answerIndex =
      options.isEmpty ? 0 : rawAnswer.clamp(0, options.length - 1);
  final explanation = _optionalString(element.props['explanation']);

  final chosen = ctx.session.readLocal<int>(element.path);
  final answered =
      chosen != null && chosen >= 0 && chosen < options.length;
  final isRight = answered && chosen == answerIndex;
  final duration = theme.motion(context, theme.motionQuick);

  String optionLetter(int i) =>
      i < 26 ? String.fromCharCode(65 + i) : '${i + 1}';

  return UiSurfaceBox(
    surface: 'paper',
    padding: EdgeInsets.all(theme.spacingLg),
    child: Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (question.isNotEmpty) ...[
          Text(
            question,
            style: theme.uiStyle(
              15,
              weight: FontWeight.w600,
              color: theme.textPrimary,
            ),
          ),
          SizedBox(height: theme.spacingMd),
        ],
        for (var i = 0; i < options.length; i++) ...[
          if (i > 0) SizedBox(height: theme.spacingSm),
          _QuizOptionRow(
            letter: optionLetter(i),
            text: options[i],
            answered: answered,
            isChosen: chosen == i,
            isCorrect: i == answerIndex,
            theme: theme,
            duration: duration,
            onTap: answered
                ? null
                : () => ctx.session.writeLocal(element.path, i),
          ),
        ],
        AnimatedSize(
          duration: duration,
          curve: Curves.easeOut,
          alignment: Alignment.topCenter,
          child: answered
              ? Padding(
                  padding: EdgeInsets.only(top: theme.spacingMd),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      UiSurfaceBox(
                        surface: 'tinted',
                        tone: isRight ? 'positive' : 'danger',
                        borderRadius: BorderRadius.circular(theme.radiusMd),
                        padding: EdgeInsets.all(theme.spacingMd),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                Icon(
                                  isRight
                                      ? Icons.check_circle_outline_rounded
                                      : Icons.error_outline_rounded,
                                  size: 17,
                                  color: isRight ? theme.positive : theme.danger,
                                ),
                                SizedBox(width: theme.spacingSm - 2),
                                Expanded(
                                  child: Text(
                                    isRight
                                        ? theme.strings.quizCorrect
                                        : theme.strings.quizIncorrect(
                                            optionLetter(answerIndex),
                                          ),
                                    style: theme.uiStyle(
                                      13.5,
                                      weight: FontWeight.w600,
                                      color: isRight
                                          ? theme.positive
                                          : theme.danger,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                            if (explanation != null) ...[
                              SizedBox(height: theme.spacingXs + 2),
                              Text(
                                explanation,
                                style: theme.documentStyle(
                                  13.5,
                                  color: theme.textPrimary,
                                ),
                              ),
                            ],
                          ],
                        ),
                      ),
                      SizedBox(height: theme.spacingSm),
                      Align(
                        alignment: Alignment.centerRight,
                        child: UiPressable(
                          pressedScale: 0.97,
                          borderRadius: BorderRadius.circular(theme.radiusMd),
                          semanticLabel: theme.strings.quizRetrySemantic,
                          onTap: () =>
                              ctx.session.writeLocal(element.path, null),
                          child: ConstrainedBox(
                            constraints: const BoxConstraints(minHeight: 44),
                            child: Padding(
                              padding: EdgeInsets.symmetric(
                                horizontal: theme.spacingMd,
                                vertical: theme.spacingSm,
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(
                                    Icons.refresh_rounded,
                                    size: 16,
                                    color: theme.textSecondary,
                                  ),
                                  SizedBox(width: theme.spacingXs + 2),
                                  Text(
                                    theme.strings.quizRetryLabel,
                                    style: theme.uiStyle(
                                      13.5,
                                      weight: FontWeight.w500,
                                      color: theme.textSecondary,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                )
              : const SizedBox(width: double.infinity, height: 0),
        ),
      ],
    ),
  );
}

class _QuizOptionRow extends StatelessWidget {
  const _QuizOptionRow({
    required this.letter,
    required this.text,
    required this.answered,
    required this.isChosen,
    required this.isCorrect,
    required this.theme,
    required this.duration,
    required this.onTap,
  });

  final String letter;
  final String text;
  final bool answered;
  final bool isChosen;
  final bool isCorrect;
  final AnswerUiThemeData theme;
  final Duration duration;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final radius = BorderRadius.circular(theme.radiusMd);

    Color bg = theme.paper;
    Color borderColor = theme.border;
    Color pillBg = theme.surfaceSubtle;
    Color pillInk = theme.textSecondary;
    Color textColor = theme.textPrimary;
    IconData? trailingIcon;
    Color? trailingColor;

    if (answered) {
      if (isCorrect) {
        bg = theme.toneTintSurface('positive');
        borderColor = theme.positive.withValues(alpha: 0.65);
        pillBg = theme.positive;
        pillInk = theme.textInverse;
        textColor = theme.textPrimary;
        trailingIcon = Icons.check_circle_rounded;
        trailingColor = theme.positive;
      } else if (isChosen) {
        bg = theme.toneTintSurface('danger');
        borderColor = theme.danger.withValues(alpha: 0.65);
        pillBg = theme.danger;
        pillInk = theme.textInverse;
        textColor = theme.textPrimary;
        trailingIcon = Icons.cancel_outlined;
        trailingColor = theme.danger;
      } else {
        bg = theme.surfaceSubtle.withValues(alpha: 0.55);
        borderColor = theme.subtleBorder;
        pillBg = theme.surfaceMuted;
        pillInk = theme.textTertiary;
        textColor = theme.textTertiary;
      }
    }

    return UiPressable(
      enabled: !answered,
      borderRadius: radius,
      selected: isChosen,
      semanticLabel: theme.strings.quizOptionSemantic(letter, text),
      onTap: onTap,
      child: AnimatedContainer(
        duration: duration,
        curve: Curves.easeOut,
        constraints: const BoxConstraints(minHeight: 46),
        padding: EdgeInsets.symmetric(
          horizontal: theme.spacingMd,
          vertical: theme.spacingSm + 2,
        ),
        decoration: BoxDecoration(
          color: bg,
          borderRadius: radius,
          border: Border.all(
            color: borderColor,
            width: answered && (isCorrect || isChosen) ? 1.25 : 1,
          ),
        ),
        child: Row(
          children: [
            AnimatedContainer(
              duration: duration,
              width: 26,
              height: 26,
              decoration: BoxDecoration(
                color: pillBg,
                borderRadius: BorderRadius.circular(7),
              ),
              alignment: Alignment.center,
              child: Text(
                letter,
                style: theme.uiStyle(
                  12.5,
                  weight: FontWeight.w600,
                  color: pillInk,
                  tabular: true,
                ),
              ),
            ),
            SizedBox(width: theme.spacingMd),
            Expanded(
              child: Text(
                text,
                style: theme.uiStyle(
                  14.5,
                  weight: answered && (isCorrect || isChosen)
                      ? FontWeight.w500
                      : FontWeight.w400,
                  color: textColor,
                ),
              ),
            ),
            if (trailingIcon != null) ...[
              SizedBox(width: theme.spacingSm),
              Icon(trailingIcon, size: 18, color: trailingColor),
            ],
          ],
        ),
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// 5. Flashcard
// ─────────────────────────────────────────────────────────────────────────────

Widget _renderFlashcard(
  BuildContext context,
  UiResolvedElement element,
  AnswerUiRenderContext ctx,
) {
  final theme = ctx.theme;
  final front = _optionalString(element.props['front']) ?? '';
  final back = _optionalString(element.props['back']) ?? '';
  final hint = _optionalString(element.props['hint']);
  if (front.isEmpty && back.isEmpty) return const SizedBox.shrink();

  final flipped = ctx.session.readLocal<bool>(element.path) ?? false;
  final duration = theme.motion(context, theme.motionQuick);
  final radius = BorderRadius.circular(theme.radiusLg);

  return UiPressable(
    borderRadius: radius,
    semanticLabel: theme.strings.flashcardSemantic(
      flipped: flipped,
      front: front,
      back: back,
    ),
    onTap: () => ctx.session.writeLocal(element.path, !flipped),
    child: AnimatedContainer(
      duration: duration,
      curve: Curves.easeOut,
      constraints: const BoxConstraints(minHeight: 132),
      width: double.infinity,
      padding: EdgeInsets.all(theme.spacingLg),
      decoration: BoxDecoration(
        color: flipped ? theme.toneTintSurface('positive') : theme.paper,
        borderRadius: radius,
        border: Border.all(
          color: flipped ? theme.toneBorder('positive') : theme.border,
        ),
      ),
      child: AnimatedSwitcher(
        duration: duration,
        switchInCurve: Curves.easeOut,
        switchOutCurve: Curves.easeIn,
        child: flipped
            ? _FlashcardFace(
                key: const ValueKey('back'),
                badgeLabel: theme.strings.flashcardBackBadge,
                badgeBg: theme.positive.withValues(
                  alpha: theme.brightness == Brightness.dark ? 0.22 : 0.12,
                ),
                badgeColor: theme.positive,
                body: Text(
                  back,
                  textAlign: TextAlign.center,
                  style: theme.documentStyle(15, color: theme.textPrimary),
                ),
                caption: theme.strings.flashcardFlipToFront,
                theme: theme,
              )
            : _FlashcardFace(
                key: const ValueKey('front'),
                badgeLabel: theme.strings.flashcardFrontBadge,
                badgeBg: theme.surfaceSubtle,
                badgeColor: theme.textSecondary,
                body: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      front,
                      textAlign: TextAlign.center,
                      style: theme.uiStyle(
                        17,
                        weight: FontWeight.w600,
                        color: theme.textPrimary,
                      ),
                    ),
                    if (hint != null) ...[
                      SizedBox(height: theme.spacingSm),
                      Text(
                        '${theme.strings.flashcardHintPrefix}$hint',
                        textAlign: TextAlign.center,
                        style: theme.uiStyle(
                          13,
                          color: theme.textSecondary,
                        ),
                      ),
                    ],
                  ],
                ),
                caption: theme.strings.flashcardFlipToBack,
                theme: theme,
              ),
      ),
    ),
  );
}

class _FlashcardFace extends StatelessWidget {
  const _FlashcardFace({
    super.key,
    required this.badgeLabel,
    required this.badgeBg,
    required this.badgeColor,
    required this.body,
    required this.caption,
    required this.theme,
  });

  final String badgeLabel;
  final Color badgeBg;
  final Color badgeColor;
  final Widget body;
  final String caption;
  final AnswerUiThemeData theme;

  @override
  Widget build(BuildContext context) {
    return ConstrainedBox(
      constraints: const BoxConstraints(minHeight: 100),
      child: SizedBox(
        width: double.infinity,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            DecoratedBox(
              decoration: BoxDecoration(
                color: badgeBg,
                borderRadius: BorderRadius.circular(999),
              ),
              child: Padding(
                padding: EdgeInsets.symmetric(
                  horizontal: theme.spacingSm + 2,
                  vertical: 3,
                ),
                child: Text(
                  badgeLabel,
                  style: theme.uiStyle(
                    12,
                    weight: FontWeight.w600,
                    color: badgeColor,
                  ),
                ),
              ),
            ),
            Padding(
              padding: EdgeInsets.symmetric(vertical: theme.spacingMd),
              child: body,
            ),
            Text(
              caption,
              style: theme.uiStyle(12, color: theme.textTertiary),
            ),
          ],
        ),
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// 6. Slider
// ─────────────────────────────────────────────────────────────────────────────

class _SliderSample {
  const _SliderSample({
    required this.label,
    required this.value,
  });

  final String label;
  final Object? value;
}

Widget _renderSlider(
  BuildContext context,
  UiResolvedElement element,
  AnswerUiRenderContext ctx,
) {
  final theme = ctx.theme;
  final binding = _asStateBinding(element.props['state']);
  if (binding == null) return const SizedBox.shrink();

  final label = _optionalString(element.props['label']) ?? binding.name;
  final unit = _optionalString(element.props['unit']) ?? '';
  final samples = _parseSliderSamples(element.props['samples'], unit: unit);
  final rawState = ctx.session.readState(binding.name);

  if (samples.isNotEmpty) {
    return _buildSampledSlider(
      context: context,
      theme: theme,
      binding: binding,
      label: label,
      unit: unit,
      samples: samples,
      rawState: rawState,
      ctx: ctx,
    );
  }

  final min = _asDouble(element.props['min']) ?? 0.0;
  final max = _asDouble(element.props['max']) ?? 100.0;
  final step = _asDouble(element.props['step']);
  final validRange = max > min;

  final currentRaw = _asDouble(rawState) ?? min;
  final clamped = validRange ? currentRaw.clamp(min, max).toDouble() : min;

  int? divisions;
  if (validRange && step != null && step > 0) {
    final count = (max - min) / step;
    if (count >= 1 && count <= 500) {
      divisions = count.round();
    }
  }

  return _SliderFrame(
    theme: theme,
    label: label,
    readout: formatUiValue(clamped, unit: unit),
    startCaption: formatUiValue(min, unit: unit),
    endCaption: formatUiValue(max, unit: unit),
    slider: Slider(
      value: validRange ? clamped : min,
      min: min,
      max: validRange ? max : min + 1,
      divisions: divisions,
      onChanged: validRange
          ? (double next) {
              final snapped = _snapToStep(next, min, max, step);
              ctx.session.setState(binding.name, snapped);
            }
          : null,
    ),
  );
}

Widget _buildSampledSlider({
  required BuildContext context,
  required AnswerUiThemeData theme,
  required UiStateBinding binding,
  required String label,
  required String unit,
  required List<_SliderSample> samples,
  required Object? rawState,
  required AnswerUiRenderContext ctx,
}) {
  var activeIndex = 0;
  if (rawState != null) {
    final exactIdx =
        samples.indexWhere((s) => _valuesEqual(s.value, rawState));
    if (exactIdx >= 0) {
      activeIndex = exactIdx;
    } else if (rawState is num && rawState.isFinite) {
      final target = rawState.toDouble();
      var bestDist = double.infinity;
      for (var i = 0; i < samples.length; i++) {
        final v = samples[i].value;
        if (v is num && v.isFinite) {
          final dist = (v.toDouble() - target).abs();
          if (dist < bestDist) {
            bestDist = dist;
            activeIndex = i;
          }
        }
      }
    }
  }

  final activeSample = samples[activeIndex];
  final String readout;
  if (activeSample.value is num && unit.isNotEmpty) {
    final formattedVal = formatUiValue(activeSample.value, unit: unit);
    readout = activeSample.label.contains(formatUiNumber(activeSample.value as num))
        ? activeSample.label
        : '${activeSample.label} · $formattedVal';
  } else {
    readout = activeSample.label;
  }

  final canSlide = samples.length >= 2;
  final maxIdx = canSlide ? (samples.length - 1).toDouble() : 1.0;

  return _SliderFrame(
    theme: theme,
    label: label,
    readout: readout,
    startCaption: samples.first.label,
    endCaption: samples.last.label,
    slider: Slider(
      value: canSlide ? activeIndex.toDouble() : 0.0,
      min: 0.0,
      max: maxIdx,
      divisions: canSlide ? samples.length - 1 : null,
      onChanged: canSlide
          ? (double next) {
              final idx = next.round().clamp(0, samples.length - 1);
              ctx.session.setState(binding.name, samples[idx].value);
            }
          : null,
    ),
  );
}

class _SliderFrame extends StatelessWidget {
  const _SliderFrame({
    required this.theme,
    required this.label,
    required this.readout,
    required this.startCaption,
    required this.endCaption,
    required this.slider,
  });

  final AnswerUiThemeData theme;
  final String label;
  final String readout;
  final String startCaption;
  final String endCaption;
  final Widget slider;

  @override
  Widget build(BuildContext context) {
    final nested = UiSurfaceScope.isInsideCard(context);
    return UiSurfaceBox(
      surface: nested ? 'subtle' : 'paper',
      borderRadius: BorderRadius.circular(theme.radiusMd),
      padding: EdgeInsets.fromLTRB(
        theme.spacingMd,
        theme.spacingMd,
        theme.spacingMd,
        theme.spacingSm + 2,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Fixed single-line header reserves stable height so dragging never
          // shifts the thumb vertically.
          ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 24),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                Expanded(
                  child: Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.uiStyle(
                      14.5,
                      weight: FontWeight.w500,
                      color: theme.textPrimary,
                    ),
                  ),
                ),
                SizedBox(width: theme.spacingSm),
                Flexible(
                  flex: 0,
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 160),
                    child: Text(
                      readout,
                      maxLines: 1,
                      softWrap: false,
                      overflow: TextOverflow.ellipsis,
                      style: theme.uiStyle(
                        15,
                        weight: FontWeight.w600,
                        color: theme.accent,
                        tabular: true,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
          SizedBox(height: theme.spacingXs),
          SliderTheme(
            data: SliderTheme.of(context).copyWith(
              trackHeight: 4,
              activeTrackColor: theme.accent,
              inactiveTrackColor: theme.surfaceMuted,
              disabledActiveTrackColor: theme.surfaceMuted,
              disabledInactiveTrackColor: theme.surfaceMuted,
              thumbColor: theme.accent,
              disabledThumbColor: theme.textTertiary,
              overlayColor: theme.accent.withValues(alpha: 0.14),
              thumbShape: const RoundSliderThumbShape(
                enabledThumbRadius: 9,
                disabledThumbRadius: 8,
                elevation: 1,
              ),
              overlayShape: const RoundSliderOverlayShape(overlayRadius: 22),
              tickMarkShape: SliderTickMarkShape.noTickMark,
            ),
            child: SizedBox(
              height: 44,
              child: slider,
            ),
          ),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Flexible(
                child: Text(
                  startCaption,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.uiStyle(
                    12,
                    color: theme.textTertiary,
                    tabular: true,
                  ),
                ),
              ),
              SizedBox(width: theme.spacingSm),
              Flexible(
                child: Text(
                  endCaption,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  textAlign: TextAlign.end,
                  style: theme.uiStyle(
                    12,
                    color: theme.textTertiary,
                    tabular: true,
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

List<_SliderSample> _parseSliderSamples(
  Object? raw, {
  required String unit,
}) {
  if (raw is! List<Object?>) return const <_SliderSample>[];
  final result = <_SliderSample>[];
  for (final item in raw) {
    if (item == null) continue;
    if (item is List<Object?>) {
      if (item.isEmpty) continue;
      if (item.length == 1) {
        result.add(_SliderSample(
          label: formatUiValue(item[0], unit: unit),
          value: item[0],
        ));
      } else {
        final label = item[0]?.toString().trim() ?? '';
        result.add(_SliderSample(
          label: label.isNotEmpty ? label : formatUiValue(item[1], unit: unit),
          value: item[1],
        ));
      }
      continue;
    }
    if (item is Map<Object?, Object?>) {
      final value = item['value'];
      final label = _optionalString(item['label'] ?? item['title']) ??
          formatUiValue(value, unit: unit);
      result.add(_SliderSample(label: label, value: value ?? label));
      continue;
    }
    result.add(_SliderSample(
      label: formatUiValue(item, unit: unit),
      value: item,
    ));
  }
  return result;
}

// ─────────────────────────────────────────────────────────────────────────────
// 7. Segmented
// ─────────────────────────────────────────────────────────────────────────────

Widget _renderSegmented(
  BuildContext context,
  UiResolvedElement element,
  AnswerUiRenderContext ctx,
) {
  final theme = ctx.theme;
  final binding = _asStateBinding(element.props['state']);
  if (binding == null) return const SizedBox.shrink();

  final label = _optionalString(element.props['label']);
  final options = _parseOptionPairs(element.props['options']);
  if (options.isEmpty) return const SizedBox.shrink();

  final rawState = ctx.session.readState(binding.name);
  final matchedOption = _findMatchingOption(options, rawState);
  final Object? activeValue = matchedOption != null ? matchedOption.$1 : rawState;

  return Column(
    mainAxisSize: MainAxisSize.min,
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      if (label != null) ...[
        Text(
          label,
          style: theme.uiStyle(
            13,
            weight: FontWeight.w500,
            color: theme.textSecondary,
          ),
        ),
        SizedBox(height: theme.spacingXs + 2),
      ],
      UiChoiceBar<Object?>(
        value: activeValue,
        options: options,
        tabs: false,
        onChanged: (Object? next) => ctx.session.setState(binding.name, next),
      ),
    ],
  );
}

// ─────────────────────────────────────────────────────────────────────────────
// 8. Toggle
// ─────────────────────────────────────────────────────────────────────────────

Widget _renderToggle(
  BuildContext context,
  UiResolvedElement element,
  AnswerUiRenderContext ctx,
) {
  final theme = ctx.theme;
  final binding = _asStateBinding(element.props['state']);
  if (binding == null) return const SizedBox.shrink();

  final label = _optionalString(element.props['label']) ?? binding.name;
  final subtitle = _optionalString(element.props['subtitle']);
  final current = _toBool(ctx.session.readState(binding.name));
  final radius = BorderRadius.circular(theme.radiusMd);

  void toggle() => ctx.session.setState(binding.name, !current);

  return Builder(
    builder: (innerContext) {
      final nested = UiSurfaceScope.isInsideCard(innerContext);
      return Semantics(
        toggled: current,
        label: subtitle != null ? '$label，$subtitle' : label,
        excludeSemantics: true,
        onTap: toggle,
        child: UiSurfaceBox(
          surface: nested ? 'subtle' : 'paper',
          borderRadius: radius,
          child: UiPressable(
            borderRadius: radius,
            onTap: toggle,
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 48),
              child: Padding(
                padding: EdgeInsets.symmetric(
                  horizontal: theme.spacingMd,
                  vertical: theme.spacingSm,
                ),
                child: Row(
                  children: [
                    Expanded(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            label,
                            style: theme.uiStyle(
                              15,
                              weight: FontWeight.w500,
                              color: theme.textPrimary,
                            ),
                          ),
                          if (subtitle != null) ...[
                            const SizedBox(height: 2),
                            Text(
                              subtitle,
                              style: theme.uiStyle(
                                13,
                                color: theme.textSecondary,
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                    SizedBox(width: theme.spacingMd),
                    IgnorePointer(
                      child: ExcludeSemantics(
                        child: Switch.adaptive(
                          value: current,
                          activeTrackColor: theme.accent,
                          activeThumbColor: theme.textInverse,
                          inactiveTrackColor: theme.surfaceMuted,
                          onChanged: (_) {},
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
    },
  );
}

// ─────────────────────────────────────────────────────────────────────────────
// 9. NumberInput
// ─────────────────────────────────────────────────────────────────────────────

Widget _renderNumberInput(
  BuildContext context,
  UiResolvedElement element,
  AnswerUiRenderContext ctx,
) {
  final theme = ctx.theme;
  final binding = _asStateBinding(element.props['state']);
  if (binding == null) return const SizedBox.shrink();

  final label = _optionalString(element.props['label']) ?? binding.name;
  final unit = _optionalString(element.props['unit']) ?? '';
  final rawMin = _asDouble(element.props['min']);
  final rawMax = _asDouble(element.props['max']);
  final double? min = rawMin;
  final double? max =
      (rawMin != null && rawMax != null && rawMax < rawMin) ? rawMin : rawMax;
  final rawStep = _asDouble(element.props['step']) ?? 1.0;
  final step = rawStep > 0 ? rawStep : 1.0;

  var current = _asDouble(ctx.session.readState(binding.name)) ?? (min ?? 0.0);
  if (min != null && current < min) current = min;
  if (max != null && current > max) current = max;

  final canDecrement = min == null || current > min + 1e-9;
  final canIncrement = max == null || current < max - 1e-9;

  void applyDelta(double delta) {
    var next = current + delta;
    if (min != null && next < min) next = min;
    if (max != null && next > max) next = max;
    ctx.session.setState(binding.name, _cleanNumber(next, step));
  }

  final labelColumn = Column(
    mainAxisSize: MainAxisSize.min,
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Text(
        label,
        style: theme.uiStyle(
          15,
          weight: FontWeight.w500,
          color: theme.textPrimary,
        ),
      ),
      if (unit.isNotEmpty)
        Text(
          unit,
          style: theme.uiStyle(12.5, color: theme.textTertiary),
        ),
    ],
  );

  Widget buildStepperControl(bool nested) => DecoratedBox(
    decoration: BoxDecoration(
      color: nested ? theme.paper : theme.surfaceSubtle,
      borderRadius: BorderRadius.circular(theme.radiusMd),
      border: Border.all(color: theme.subtleBorder),
    ),
    child: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        _StepperButton(
          icon: Icons.remove_rounded,
          enabled: canDecrement,
          semanticLabel: '${theme.strings.stepDecreasePrefix}$label',
          theme: theme,
          onTap: canDecrement ? () => applyDelta(-step) : null,
        ),
        ConstrainedBox(
          constraints: const BoxConstraints(minWidth: 44),
          child: Padding(
            padding: EdgeInsets.symmetric(horizontal: theme.spacingXs),
            child: Text(
              formatUiNumber(current),
              textAlign: TextAlign.center,
              maxLines: 1,
              style: theme.uiStyle(
                15,
                weight: FontWeight.w600,
                color: theme.textPrimary,
                tabular: true,
              ),
            ),
          ),
        ),
        _StepperButton(
          icon: Icons.add_rounded,
          enabled: canIncrement,
          semanticLabel: '${theme.strings.stepIncreasePrefix}$label',
          theme: theme,
          onTap: canIncrement ? () => applyDelta(step) : null,
        ),
      ],
    ),
  );

  return Builder(
    builder: (innerContext) {
      final nested = UiSurfaceScope.isInsideCard(innerContext);
      final stepperControl = buildStepperControl(nested);
      return UiSurfaceBox(
        surface: nested ? 'subtle' : 'paper',
        borderRadius: BorderRadius.circular(theme.radiusMd),
        padding: EdgeInsets.symmetric(
          horizontal: theme.spacingMd,
          vertical: theme.spacingSm,
        ),
        child: LayoutBuilder(
          builder: (context, constraints) {
            final narrow = !constraints.hasBoundedWidth ||
                constraints.maxWidth < MediaQuery.textScalerOf(context).scale(240);
            if (narrow) {
              return Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  labelColumn,
                  SizedBox(height: theme.spacingSm),
                  Align(alignment: Alignment.centerRight, child: stepperControl),
                ],
              );
            }
            return ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 44),
              child: Row(
                children: [
                  Expanded(child: labelColumn),
                  SizedBox(width: theme.spacingMd),
                  stepperControl,
                ],
              ),
            );
          },
        ),
      );
    },
  );
}

class _StepperButton extends StatelessWidget {
  const _StepperButton({
    required this.icon,
    required this.enabled,
    required this.semanticLabel,
    required this.theme,
    required this.onTap,
  });

  final IconData icon;
  final bool enabled;
  final String semanticLabel;
  final AnswerUiThemeData theme;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    return UiPressable(
      enabled: enabled,
      pressedScale: 0.94,
      borderRadius: BorderRadius.circular(theme.radiusSm),
      semanticLabel: semanticLabel,
      onTap: onTap,
      child: SizedBox(
        width: 44,
        height: 44,
        child: Icon(
          icon,
          size: 18,
          color: enabled
              ? theme.textPrimary
              : theme.textTertiary.withValues(alpha: 0.45),
        ),
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// 10. Select
// ─────────────────────────────────────────────────────────────────────────────

Widget _renderSelect(
  BuildContext context,
  UiResolvedElement element,
  AnswerUiRenderContext ctx,
) {
  final binding = _asStateBinding(element.props['state']);
  if (binding == null) return const SizedBox.shrink();

  final label = _optionalString(element.props['label']) ?? binding.name;
  final options = _parseOptionPairs(element.props['options']);
  final rawState = ctx.session.readState(binding.name);

  return _SelectControl(
    label: label,
    options: options,
    currentValue: rawState,
    theme: ctx.theme,
    onSelected: (Object? next) => ctx.session.setState(binding.name, next),
  );
}

class _SelectControl extends StatelessWidget {
  const _SelectControl({
    required this.label,
    required this.options,
    required this.currentValue,
    required this.theme,
    required this.onSelected,
  });

  final String label;
  final List<(Object?, String)> options;
  final Object? currentValue;
  final AnswerUiThemeData theme;
  final ValueChanged<Object?> onSelected;

  Future<void> _openMenu(BuildContext triggerContext) async {
    if (options.isEmpty) return;
    final renderBox = triggerContext.findRenderObject();
    final overlayBox = Overlay.of(triggerContext).context.findRenderObject();
    if (renderBox is! RenderBox || overlayBox is! RenderBox) return;

    final topLeft =
        renderBox.localToGlobal(Offset.zero, ancestor: overlayBox);
    final bottomRight = renderBox.localToGlobal(
      renderBox.size.bottomRight(Offset.zero),
      ancestor: overlayBox,
    );

    final anchorRect = Rect.fromLTWH(
      topLeft.dx,
      bottomRight.dy + 4,
      renderBox.size.width,
      0,
    );
    final position = RelativeRect.fromRect(
      anchorRect,
      Offset.zero & overlayBox.size,
    );

    final chosenIndex = await showMenu<int>(
      context: triggerContext,
      position: position,
      color: theme.paper,
      surfaceTintColor: Colors.transparent,
      elevation: 4,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(theme.radiusLg),
        side: BorderSide(color: theme.subtleBorder),
      ),
      constraints: BoxConstraints(
        minWidth: math.min(renderBox.size.width, 280),
        maxWidth: math.max(renderBox.size.width, 240),
      ),
      items: [
        for (var i = 0; i < options.length; i++)
          PopupMenuItem<int>(
            value: i,
            height: 44,
            padding: EdgeInsets.symmetric(
              horizontal: theme.spacingMd,
              vertical: theme.spacingXs,
            ),
            child: _SelectMenuRow(
              label: options[i].$2,
              selected: _valuesEqual(options[i].$1, currentValue),
              theme: theme,
            ),
          ),
      ],
    );

    if (!triggerContext.mounted) return;
    if (chosenIndex != null &&
        chosenIndex >= 0 &&
        chosenIndex < options.length) {
      onSelected(options[chosenIndex].$1);
    }
  }

  @override
  Widget build(BuildContext context) {
    final matched = _findMatchingOption(options, currentValue);
    final displayText = matched != null
        ? matched.$2
        : (currentValue != null
            ? currentValue.toString()
            : theme.strings.selectPlaceholder);
    final hasSelection = matched != null || currentValue != null;
    final radius = BorderRadius.circular(theme.radiusMd);

    return Builder(
      builder: (triggerContext) => UiSurfaceBox(
        surface: 'outlined',
        borderRadius: radius,
        child: UiPressable(
          enabled: options.isNotEmpty,
          borderRadius: radius,
          semanticLabel:
              '$label，${theme.strings.selectCurrentPrefix}$displayText',
          onTap: options.isNotEmpty
              ? () => unawaited(_openMenu(triggerContext))
              : null,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 46),
            child: Padding(
              padding: EdgeInsets.symmetric(
                horizontal: theme.spacingMd,
                vertical: theme.spacingSm + 2,
              ),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      label,
                      style: theme.uiStyle(
                        14.5,
                        weight: FontWeight.w500,
                        color: theme.textPrimary,
                      ),
                    ),
                  ),
                  SizedBox(width: theme.spacingSm),
                  Flexible(
                    child: Text(
                      displayText,
                      textAlign: TextAlign.end,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.uiStyle(
                        14,
                        color: hasSelection
                            ? theme.textSecondary
                            : theme.textTertiary,
                      ),
                    ),
                  ),
                  SizedBox(width: theme.spacingXs),
                  Icon(
                    Icons.keyboard_arrow_down_rounded,
                    size: 19,
                    color: theme.textTertiary,
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _SelectMenuRow extends StatelessWidget {
  const _SelectMenuRow({
    required this.label,
    required this.selected,
    required this.theme,
  });

  final String label;
  final bool selected;
  final AnswerUiThemeData theme;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: EdgeInsets.symmetric(
        horizontal: theme.spacingSm,
        vertical: theme.spacingXs + 2,
      ),
      decoration: selected
          ? BoxDecoration(
              color: theme.surfaceSubtle,
              borderRadius: BorderRadius.circular(theme.radiusSm),
            )
          : null,
      child: Row(
        children: [
          Expanded(
            child: Text(
              label,
              style: theme.uiStyle(
                14.5,
                weight: selected ? FontWeight.w600 : FontWeight.w400,
                color: theme.textPrimary,
              ),
            ),
          ),
          if (selected) ...[
            SizedBox(width: theme.spacingSm),
            Icon(
              Icons.check_rounded,
              size: 17,
              color: theme.accent,
            ),
          ],
        ],
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// 11. ActionButton
// ─────────────────────────────────────────────────────────────────────────────

Widget _renderActionButton(
  BuildContext context,
  UiResolvedElement element,
  AnswerUiRenderContext ctx,
) {
  final label = _optionalString(element.props['label']) ?? '';
  if (label.isEmpty) return const SizedBox.shrink();

  final rawAction = element.props['action'];
  final action = rawAction is UiResolvedAction ? rawAction : null;
  final variant = _optionalString(element.props['variant']) ?? 'secondary';
  final iconName = _optionalString(element.props['icon']);

  return _ActionButtonWidget(
    label: label,
    action: action,
    variant: variant,
    iconName: iconName,
    ctx: ctx,
  );
}

class _ActionButtonWidget extends StatefulWidget {
  const _ActionButtonWidget({
    required this.label,
    required this.action,
    required this.variant,
    required this.iconName,
    required this.ctx,
  });

  final String label;
  final UiResolvedAction? action;
  final String variant;
  final String? iconName;
  final AnswerUiRenderContext ctx;

  @override
  State<_ActionButtonWidget> createState() => _ActionButtonWidgetState();
}

class _ActionButtonWidgetState extends State<_ActionButtonWidget> {
  Timer? _confirmTimer;
  bool _copied = false;

  @override
  void dispose() {
    _confirmTimer?.cancel();
    super.dispose();
  }

  void _handleTap() {
    final action = widget.action;
    if (action == null) return;
    widget.ctx.dispatchAction(context, action);
    if (action.name == 'Copy') {
      _confirmTimer?.cancel();
      setState(() => _copied = true);
      _confirmTimer = Timer(const Duration(milliseconds: 1500), () {
        if (mounted) {
          setState(() => _copied = false);
        }
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = widget.ctx.theme;
    final enabled = widget.action != null;
    final radius = BorderRadius.circular(theme.radiusMd);

    final (Color bg, Color fg, BoxBorder? border) = switch (widget.variant) {
      'primary' => (theme.textPrimary, theme.textInverse, null),
      'quiet' => (Colors.transparent, theme.textPrimary, null),
      _ => (theme.paper, theme.textPrimary, Border.all(color: theme.border)),
    };

    final IconData? leadingIcon = _copied
        ? Icons.check_rounded
        : (widget.iconName != null ? resolveUiIcon(widget.iconName!) : null);
    final Color iconColor = _copied && widget.variant != 'primary'
        ? theme.positive
        : fg;

    return Opacity(
      opacity: enabled ? 1.0 : 0.5,
      child: UiPressable(
        enabled: enabled,
        pressedScale: 0.97,
        borderRadius: radius,
        tintColor: fg,
        semanticLabel: widget.label,
        onTap: enabled ? _handleTap : null,
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: bg,
            borderRadius: radius,
            border: border,
          ),
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 44),
            child: Padding(
              padding: EdgeInsets.symmetric(
                horizontal: theme.spacingLg,
                vertical: theme.spacingSm,
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  if (leadingIcon != null) ...[
                    AnimatedSwitcher(
                      duration: theme.motion(context, theme.motionQuick),
                      child: Icon(
                        leadingIcon,
                        key: ValueKey<bool>(_copied),
                        size: 17,
                        color: iconColor,
                      ),
                    ),
                    SizedBox(width: theme.spacingSm - 2),
                  ],
                  Flexible(
                    child: Text(
                      widget.label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.uiStyle(
                        14,
                        weight: FontWeight.w500,
                        color: fg,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// Prop Parsing & Numeric Helpers
// ─────────────────────────────────────────────────────────────────────────────

UiStateBinding? _asStateBinding(Object? value) =>
    value is UiStateBinding ? value : null;

String? _optionalString(Object? value) {
  if (value == null) return null;
  final s = value.toString().trim();
  return s.isEmpty ? null : s;
}

double? _asDouble(Object? value) {
  if (value is num) return value.isFinite ? value.toDouble() : null;
  if (value is String) {
    final parsed = double.tryParse(value.trim());
    return parsed != null && parsed.isFinite ? parsed : null;
  }
  return null;
}

int? _asInt(Object? value) {
  if (value is num) return value.isFinite ? value.round() : null;
  if (value is String) return int.tryParse(value.trim());
  return null;
}

bool _toBool(Object? value) => switch (value) {
      final bool b => b,
      final num n => n != 0,
      final String s => switch (s.trim().toLowerCase()) {
          'true' || '1' || 'yes' => true,
          _ => false,
        },
      _ => false,
    };

List<String> _parseStringList(Object? raw) {
  if (raw is! List<Object?>) return const <String>[];
  return <String>[
    for (final item in raw)
      if (item != null) item.toString().trim(),
  ];
}

List<(Object?, String)> _parseOptionPairs(Object? raw) {
  if (raw is! List<Object?>) return const <(Object?, String)>[];
  final result = <(Object?, String)>[];
  for (final item in raw) {
    if (item == null) continue;
    if (item is List<Object?>) {
      if (item.isEmpty) continue;
      final label = item[0]?.toString().trim() ?? '';
      final value = item.length > 1 ? item[1] : item[0];
      result.add((value, label.isNotEmpty ? label : (value?.toString() ?? '')));
      continue;
    }
    if (item is Map<Object?, Object?>) {
      final value = item['value'];
      final label = _optionalString(item['label'] ?? item['title']) ??
          value?.toString() ??
          '';
      if (label.isNotEmpty) {
        result.add((value ?? label, label));
      }
      continue;
    }
    final text = item.toString().trim();
    if (text.isNotEmpty) {
      result.add((item, text));
    }
  }
  return result;
}

bool _valuesEqual(Object? a, Object? b) {
  if (a == b) return true;
  if (a is num && b is num) {
    return (a.toDouble() - b.toDouble()).abs() < 1e-9;
  }
  return false;
}

(Object?, String)? _findMatchingOption(
  List<(Object?, String)> options,
  Object? currentValue,
) {
  for (final option in options) {
    if (_valuesEqual(option.$1, currentValue)) {
      return option;
    }
  }
  return null;
}

num _snapToStep(double value, double min, double max, double? step) {
  if (step == null || step <= 0) {
    final clamped = value.clamp(min, max).toDouble();
    final span = (max - min).abs();
    final double syntheticStep;
    if (span <= 0) {
      syntheticStep = 0.01;
    } else if (span >= 10) {
      syntheticStep = 0.01;
    } else {
      final decimals =
          ((-math.log(span) / math.ln10).ceil() + 2).clamp(2, 6);
      syntheticStep = math.pow(10, -decimals).toDouble();
    }
    return _cleanNumber(clamped, syntheticStep);
  }
  final steps = ((value - min) / step).round();
  final snapped = (min + steps * step).clamp(min, max).toDouble();
  return _cleanNumber(snapped, step);
}

num _cleanNumber(double value, double step) {
  // Determine sensible decimal places from step to remove binary float tails.
  final stepStr = step.toString();
  final dotIdx = stepStr.indexOf('.');
  var decimals = 0;
  if (dotIdx >= 0 && !stepStr.contains('e') && !stepStr.contains('E')) {
    final frac = stepStr.substring(dotIdx + 1).replaceFirst(RegExp(r'0+$'), '');
    decimals = frac.length.clamp(0, 6);
  } else if (step < 1 && step > 0) {
    decimals = 6;
  }
  final factor = math.pow(10, decimals).toDouble();
  final rounded = (value * factor).roundToDouble() / factor;
  if (decimals == 0 && rounded == rounded.roundToDouble()) {
    return rounded.round();
  }
  return rounded;
}

import 'package:ai_chat/models/chat_message.dart';
import 'package:ai_chat/models/interaction/ask_user_question_item.dart';
import 'package:ai_chat/models/interaction/ask_user_question_option.dart';
import 'package:ai_chat/models/interaction/ask_user_question_request.dart';
import 'package:ai_chat/providers/chat_providers.dart';
import 'package:ai_chat/theme/app_control_style.dart';
import 'package:ai_chat/theme/app_theme_context.dart';
import 'package:ai_chat/widgets/animations/action_mark.dart';
import 'package:ai_chat/widgets/shared/app_choice_tile.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'decision_submission.dart';

/// One structured decision, with a request-scoped answer draft.
class AskUserQuestionCard extends ConsumerStatefulWidget {
  const AskUserQuestionCard({
    super.key,
    this.submission,
    required ChatMessage message,
  })  : _message = message,
        _interaction = null;

  const AskUserQuestionCard.backend({
    super.key,
    this.submission,
    required ChatBackendPendingInteraction interaction,
  })  : _interaction = interaction,
        _message = null;

  /// Retain progress when the enclosing panel changes page or closes.
  final DecisionSubmission? submission;

  final ChatMessage? _message;
  final ChatBackendPendingInteraction? _interaction;

  @override
  ConsumerState<AskUserQuestionCard> createState() =>
      _AskUserQuestionCardState();
}

class _AskUserQuestionCardState extends ConsumerState<AskUserQuestionCard> {
  static const _externalOther = '\u0000custom';
  // Skipping the last question leaves its ID unchanged. End that editor once,
  // without remounting on the first IME composition that replaces the skip.
  int _editSession = 0;

  late final _local = DecisionSubmission((_) {
    if (mounted) setState(() {});
  });
  DecisionSubmission get _submission => widget.submission ?? _local;
  String? get _pendingAction => _submission.action;
  bool get _submitting => _pendingAction != null;

  @override
  Widget build(BuildContext context) {
    final interaction = widget._interaction;
    final message = widget._message;
    final Object? messageId =
        interaction?.reference.presentationKey ?? message?.id;
    final payload = message?.payloadJson;
    if (messageId == null || (interaction == null && payload == null)) {
      return const SizedBox.shrink();
    }
    final questions = interaction == null
        ? AskUserQuestionRequest.fromJson(payload!).questions
        : interaction.questions.map(_questionForCard).toList(growable: false);
    if (questions.isEmpty) return const SizedBox.shrink();
    final otherOption = interaction == null ? 'Other' : _externalOther;
    final allowSkip = interaction == null;
    final draft = ref.watch(
            questionCardDraftsProvider.select((values) => values[messageId])) ??
        const QuestionCardDraft();
    final questionIndex = draft.currentQuestionIndex.clamp(
      0,
      questions.length - 1,
    );
    final question = questions[questionIndex];
    final detail = interaction?.questions[questionIndex].detail;
    final allowCustom =
        interaction?.questions[questionIndex].allowCustom ?? true;
    final selected =
        draft.selectedOptionLabelsByQuestionId[question.id] ?? const [];
    final isSkipped =
        draft.selectedOptionLabelsByQuestionId.containsKey(question.id) &&
            selected.isEmpty;
    final isCurrentQuestionAnswered = isQuestionAnswered(
      draft: draft,
      question: question,
      otherOptionKey: otherOption,
      allowSkip: allowSkip,
    );
    final hasOther = allowCustom && selected.contains(otherOption);
    final colors = context.appThemeSpec;
    final spacing = colors.core.spacing;
    final last = questionIndex == questions.length - 1;
    final header = question.header.trim();
    final firstIncomplete = questions.indexWhere((item) => !isQuestionAnswered(
          draft: draft,
          question: item,
          otherOptionKey: otherOption,
          allowSkip: allowSkip,
        ));
    final canSubmit = firstIncomplete < 0;
    void advance() {
      if (_submitting) return;
      ref.read(questionCardDraftsProvider.notifier).setCurrentQuestionIndex(
            messageId: messageId,
            index: last ? firstIncomplete : questionIndex + 1,
          );
    }

    Future<void> submit() async {
      if (_submitting) return;
      if (interaction != null) {
        await _submitBackend(interaction, 'answer', draft);
        return;
      }
      await _submission.run(
        context,
        'answer',
        () => ref
            .read(chatInteractionCoordinatorProvider)
            .submitQuestionAnswers(message!),
        failure: '无法提交回答，请重试',
      );
    }

    void select(String label) {
      if (_submitting) return;
      ref.read(questionCardDraftsProvider.notifier).selectOption(
            messageId: messageId,
            questionId: question.id,
            label: label,
            multiSelect: question.multiSelect,
          );
    }

    final canCancel = interaction?.actions.contains('cancel') ?? false;
    final canEndLocalTurn = message != null && _submission.modelUnavailable;
    final showText = allowCustom && (hasOther || question.options.isEmpty);
    final editSession = _editSession;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if ((header.isNotEmpty && header != question.question) ||
            question.multiSelect)
          Padding(
            padding: EdgeInsets.only(bottom: spacing.xxs),
            child: Text(
                [
                  if (header.isNotEmpty && header != question.question) header,
                  if (question.multiSelect) '可多选',
                ].join(' · '),
                style: context.uiType(13, color: colors.secondaryText)),
          ),
        Semantics(
          header: true,
          child: Text(question.question,
              style: context.uiType(19, weight: FontWeight.w600)),
        ),
        if (detail != null && detail.trim().isNotEmpty) ...[
          SizedBox(height: spacing.xs),
          Text(detail, style: context.uiType(14, color: colors.secondaryText)),
        ],
        SizedBox(height: spacing.lg),
        if (question.options.isNotEmpty) ...[
          Material(
            color: colors.structuredSurface.withValues(alpha: .7),
            borderRadius: BorderRadius.circular(colors.core.radius.lg),
            clipBehavior: Clip.antiAlias,
            child: Column(children: [
              for (final option in question.options)
                AppChoiceTile(
                  title: option.label,
                  detail: option.description,
                  selected: selected.contains(option.label),
                  recommended: option.isRecommended,
                  compact: true,
                  multiSelect: question.multiSelect,
                  onSelect: _submitting ? null : () => select(option.label),
                ),
              if (allowCustom)
                AppChoiceTile(
                  title: '其他',
                  compact: true,
                  multiSelect: question.multiSelect,
                  selected: hasOther,
                  onSelect: _submitting ? null : () => select(otherOption),
                ),
            ]),
          ),
          if (showText) SizedBox(height: spacing.xs),
        ],
        if (showText)
          TextFormField(
            key: ValueKey((messageId, question.id, editSession)),
            initialValue: draft.otherTextByQuestionId[question.id],
            minLines: 1,
            maxLines: 4,
            // When the keyboard rises, reveal the action row with the caret.
            scrollPadding: EdgeInsets.all(spacing.xl).copyWith(
              bottom: spacing.xl + spacing.sm + kMinInteractiveDimension,
            ),
            enabled: !_submitting,
            style: context.uiType(15),
            onChanged: (value) {
              if (_submitting || editSession != _editSession) return;
              final notifier = ref.read(questionCardDraftsProvider.notifier);
              if (!hasOther && question.options.isEmpty) {
                notifier.selectOption(
                  messageId: messageId,
                  questionId: question.id,
                  label: otherOption,
                  multiSelect: false,
                );
              }
              notifier.setOtherText(
                messageId: messageId,
                questionId: question.id,
                value: value,
              );
            },
            decoration: const InputDecoration(hintText: '输入你的回答'),
          ),
        SizedBox(height: spacing.sm),
        if (_submission.error case final error?) DecisionError(error),
        OverflowBar(
          spacing: spacing.xs,
          overflowSpacing: spacing.xs,
          overflowAlignment: OverflowBarAlignment.end,
          alignment: message != null || canCancel
              ? MainAxisAlignment.spaceBetween
              : MainAxisAlignment.end,
          children: [
            if (message != null)
              TextButton(
                onPressed: _submitting
                    ? null
                    : () {
                        if (_submitting) return;
                        setState(() => _editSession++);
                        ref
                            .read(chatInteractionCoordinatorProvider)
                            .skipCurrentQuestion(message);
                      },
                child: Text(isSkipped ? '已跳过' : '跳过'),
              ),
            if (canCancel)
              TextButton(
                onPressed: _submitting
                    ? null
                    : () => _submitBackend(interaction!, 'cancel'),
                child: _pendingAction == 'cancel'
                    ? const _SubmittingLabel('取消中')
                    : const Text('取消问答'),
              ),
            if (canEndLocalTurn)
              TextButton(
                onPressed: _submitting
                    ? null
                    : () => _submission.run(
                          context,
                          'cancel',
                          () => ref
                              .read(chatControllerProvider)
                              .cancelToolInvocation(message),
                          failure: '无法结束本轮，请重试',
                        ),
                child: _pendingAction == 'cancel'
                    ? const _SubmittingLabel('结束中')
                    : const Text('结束本轮'),
              ),
            FilledButton(
              onPressed: _submitting || !isCurrentQuestionAnswered
                  ? null
                  : last && canSubmit
                      ? submit
                      : advance,
              child: _pendingAction == 'answer'
                  ? const _SubmittingLabel('提交中')
                  : Text(!last
                      ? '下一题'
                      : isCurrentQuestionAnswered && !canSubmit
                          ? '继续补充'
                          : '提交并继续'),
            ),
          ],
        ),
      ],
    );
  }

  Future<void> _submitBackend(
    ChatBackendPendingInteraction interaction,
    String action, [
    QuestionCardDraft? draft,
  ]) =>
      _submission.run(
        context,
        action,
        () => ref.read(chatControllerProvider).resolveBackendPendingInteraction(
              interaction,
              action: action,
              payload: draft == null
                  ? const {}
                  : {
                      'answers': [
                        for (final question in interaction.questions)
                          {
                            'id': question.id,
                            'selected': (draft.selectedOptionLabelsByQuestionId[
                                        question.id] ??
                                    const <String>[])
                                .where((label) => label != _externalOther)
                                .toList(growable: false),
                            if (draft.selectedOptionLabelsByQuestionId[
                                        question.id]
                                    ?.contains(_externalOther) ==
                                true)
                              'custom': draft.otherTextByQuestionId[question.id]
                                  ?.trim(),
                          },
                      ],
                    },
            ),
        failure: '无法提交远端问答',
      );

  AskUserQuestionItem _questionForCard(ChatBackendQuestion question) =>
      AskUserQuestionItem(
        id: question.id,
        header: question.header ?? '',
        question: question.prompt,
        multiSelect: question.multiSelect,
        options: [
          for (final option in question.options)
            AskUserQuestionOption(
                label: option.label,
                description: option.description ?? '',
                isRecommended: false),
        ],
      );
}

class _SubmittingLabel extends StatelessWidget {
  const _SubmittingLabel(this.text);

  final String text;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      liveRegion: true,
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        const ActionMark(glyph: ActionGlyph.process, running: true),
        SizedBox(width: context.appThemeSpec.core.spacing.xs),
        Flexible(child: Text(text)),
      ]),
    );
  }
}

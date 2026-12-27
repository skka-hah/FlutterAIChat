import 'package:ai_chat/models/chat_message.dart';
import 'package:ai_chat/models/interaction/ask_user_question_item.dart';
import 'package:ai_chat/models/interaction/ask_user_question_option.dart';
import 'package:ai_chat/models/interaction/ask_user_question_request.dart';
import 'package:ai_chat/providers/chat_providers.dart';
import 'package:ai_chat/theme/app_theme_spec.dart';
import 'package:ai_chat/theme/app_control_style.dart';
import 'package:ai_chat/widgets/animations/action_mark.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// One structured decision, with a request-scoped answer draft.
class AskUserQuestionCard extends ConsumerStatefulWidget {
  const AskUserQuestionCard({
    super.key,
    required ChatMessage message,
  })  : _message = message,
        _interaction = null;

  const AskUserQuestionCard.backend({
    super.key,
    required ChatBackendPendingInteraction interaction,
  })  : _interaction = interaction,
        _message = null;

  final ChatMessage? _message;
  final ChatBackendPendingInteraction? _interaction;

  @override
  ConsumerState<AskUserQuestionCard> createState() =>
      _AskUserQuestionCardState();
}

class _AskUserQuestionCardState extends ConsumerState<AskUserQuestionCard> {
  static const _externalOther = '\u0000custom';
  bool _submitting = false;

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
    final colors =
        Theme.of(context).extension<AppThemeSpec>() ?? AppThemeSpec.light();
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
      setState(() => _submitting = true);
      try {
        await ref
            .read(chatInteractionCoordinatorProvider)
            .submitQuestionAnswers(message!);
      } catch (_) {
        if (context.mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('无法提交回答，请重试')),
          );
        }
      } finally {
        if (mounted) setState(() => _submitting = false);
      }
    }

    final showText = allowCustom && (hasOther || question.options.isEmpty);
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
                style: TextStyle(color: colors.secondaryText, fontSize: 13)),
          ),
        Semantics(
          header: true,
          child: Text(question.question,
              style: TextStyle(
                fontSize: 19,
                height: 1.42,
                fontWeight: FontWeight.w600,
                color: colors.primaryText,
              )),
        ),
        if (detail != null && detail.trim().isNotEmpty) ...[
          SizedBox(height: spacing.xs),
          Text(detail,
              style: TextStyle(
                  fontSize: 14, height: 1.5, color: colors.secondaryText)),
        ],
        SizedBox(height: spacing.lg),
        for (final option in question.options)
          _QuestionOptionTile(
            label: option.label,
            description: option.description,
            selected: selected.contains(option.label),
            isRecommended: option.isRecommended,
            onTap: () {
              ref.read(questionCardDraftsProvider.notifier).selectOption(
                    messageId: messageId,
                    questionId: question.id,
                    label: option.label,
                    multiSelect: question.multiSelect,
                  );
            },
          ),
        if (allowCustom && question.options.isNotEmpty)
          _QuestionOptionTile(
            label: '其他',
            description: '',
            selected: hasOther,
            isRecommended: false,
            onTap: () {
              ref.read(questionCardDraftsProvider.notifier).selectOption(
                    messageId: messageId,
                    questionId: question.id,
                    label: otherOption,
                    multiSelect: question.multiSelect,
                  );
            },
          ),
        if (showText)
          TextFormField(
            key: ValueKey((messageId, question.id)),
            initialValue: draft.otherTextByQuestionId[question.id],
            minLines: 1,
            maxLines: 4,
            enabled: !_submitting,
            onChanged: (value) {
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
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            if (message != null)
              Flexible(
                child: TextButton(
                  onPressed: _submitting
                      ? null
                      : () => ref
                          .read(chatInteractionCoordinatorProvider)
                          .skipCurrentQuestion(message),
                  child: Text(isSkipped ? '已跳过' : '跳过'),
                ),
              ),
            if (interaction?.actions.contains('cancel') == true)
              Flexible(
                child: TextButton(
                  onPressed: _submitting
                      ? null
                      : () => _submitBackend(interaction!, 'cancel'),
                  child: const Text('取消问答'),
                ),
              ),
            if (message == null &&
                interaction?.actions.contains('cancel') != true)
              const SizedBox.shrink(),
            Flexible(
              flex: 2,
              child: FilledButton(
                onPressed: _submitting || !isCurrentQuestionAnswered
                    ? null
                    : last && canSubmit
                        ? submit
                        : advance,
                child: _submitting
                    ? const Row(mainAxisSize: MainAxisSize.min, children: [
                        ActionMark(glyph: ActionGlyph.process, running: true),
                        Flexible(child: Text('提交中')),
                      ])
                    : Text(!last
                        ? '下一题'
                        : isCurrentQuestionAnswered && !canSubmit
                            ? '继续补充'
                            : '提交并继续'),
              ),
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
  ]) async {
    if (_submitting) return;
    setState(() => _submitting = true);
    try {
      await ref.read(chatControllerProvider).resolveBackendPendingInteraction(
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
                          if (draft
                                  .selectedOptionLabelsByQuestionId[question.id]
                                  ?.contains(_externalOther) ==
                              true)
                            'custom': draft.otherTextByQuestionId[question.id]
                                ?.trim(),
                        },
                    ],
                  },
          );
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('无法提交远端问答')),
        );
      }
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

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

class _QuestionOptionTile extends StatelessWidget {
  final String label;
  final String description;
  final bool selected;
  final bool isRecommended;
  final VoidCallback onTap;

  const _QuestionOptionTile({
    required this.label,
    required this.description,
    required this.selected,
    required this.isRecommended,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final spec =
        Theme.of(context).extension<AppThemeSpec>() ?? AppThemeSpec.light();
    final gap = spec.core.spacing;
    final radius = BorderRadius.circular(spec.core.radius.lg);
    final tint = spec.workflowWarning;
    return Padding(
      padding: EdgeInsets.only(bottom: gap.xs),
      child: Semantics(
        button: true,
        selected: selected,
        child: Material(
          animationDuration: context.motionDuration(spec.core.motion.quick),
          color: selected
              ? Color.alphaBlend(tint.withValues(alpha: .12), spec.paper)
              : spec.structuredSurface,
          borderRadius: radius,
          child: InkWell(
            onTap: onTap,
            borderRadius: radius,
            child: Container(
              constraints: const BoxConstraints(minHeight: 46),
              padding:
                  EdgeInsets.symmetric(horizontal: gap.lg, vertical: gap.md),
              child: Row(children: [
                Expanded(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Wrap(
                          spacing: gap.xs,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            Text(label,
                                style: TextStyle(
                                  color: selected ? tint : spec.primaryText,
                                  fontSize: 15,
                                  fontWeight: FontWeight.w500,
                                  height: 1.45,
                                )),
                            if (isRecommended)
                              Text('推荐',
                                  style: TextStyle(
                                      fontSize: 12,
                                      color: spec.workflowSuccess)),
                          ]),
                      if (description.isNotEmpty) ...[
                        SizedBox(height: gap.xxs),
                        Text(description,
                            style: TextStyle(
                              color: spec.secondaryText,
                              fontSize: 13,
                              height: 1.45,
                            )),
                      ],
                    ],
                  ),
                ),
                if (selected) Icon(Icons.check_rounded, color: tint, size: 18),
              ]),
            ),
          ),
        ),
      ),
    );
  }
}

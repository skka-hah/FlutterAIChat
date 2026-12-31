import 'dart:async';

import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/llm/llm_provider_config.dart';
import '../pages/model_management_page.dart';
import '../providers/chat_model_selection_provider.dart';
import '../providers/chat_providers.dart';
import '../providers/model_recommendation_provider.dart';
import '../theme/app_control_style.dart';
import '../theme/app_theme_context.dart';
import 'animations/action_mark.dart';
import 'chat_top_bar_button.dart';
import 'context_window/context_window_bottom_sheet.dart';
import 'context_window/context_window_usage_indicator.dart';
import 'shared/app_bottom_sheet.dart';
import 'shared/app_chat_icons.dart';
import 'shared/app_choice_tile.dart';
import 'shared/app_settings_row.dart';
import 'shared/model_search_field.dart';
import 'shared/app_press_feedback.dart';

/// The same selector serves both direct navigation and model recovery actions.
class ChatTopModelPicker extends ConsumerStatefulWidget {
  const ChatTopModelPicker({
    super.key,
    this.nativeGlass = false,
    this.inAssistantSettings = false,
  });

  final bool nativeGlass;

  /// A settings row with changes scoped to the assistant's current session.
  final bool inAssistantSettings;

  @override
  ConsumerState<ChatTopModelPicker> createState() => _ChatTopModelPickerState();
}

class _ChatTopModelPickerState extends ConsumerState<ChatTopModelPicker> {
  bool _presenting = false;

  Future<void> _open() async {
    if (_presenting) return;
    final current = ref.read(chatModelSelectionProvider).asData?.value;
    if (current == null) return;
    final controller = ref.read(textControllerProvider);
    bool isCurrent() =>
        mounted && identical(ref.read(textControllerProvider), controller);
    final focus = ref.read(focusNodeProvider);
    final value = controller.value;
    final platform = Theme.of(context).platform;
    final mobile =
        platform == TargetPlatform.android || platform == TargetPlatform.iOS;
    // Android can keep logical focus after Back has dismissed the keyboard.
    final restore =
        focus.hasFocus && (!mobile || View.of(context).viewInsets.bottom > 0);
    if (focus.hasFocus) focus.unfocus();
    _presenting = true;
    try {
      if (current.providers.isEmpty) {
        final repository = ref.read(appSettingsRepositoryProvider);
        await Navigator.of(context).push(MaterialPageRoute<void>(
          builder: (_) => ModelManagementPage(
            repository: repository,
            recommendations: ref.read(modelRecommendationControllerProvider),
          ),
        ));
        if (mounted) ref.invalidate(chatModelSelectionProvider);
        return;
      }

      final result = await showAppBottomSheet<_Choice>(
        context: context,
        mode: AppBottomSheetMode.adaptive,
        body: _ModelSheet(
          key: const ValueKey('chat-top-model-menu'),
          selection: current,
          isCurrent: isCurrent,
        ),
      );
      if (result == null || !isCurrent()) return;
      final latest = await ref.read(chatModelSelectionProvider.future);
      if (latest == null || !isCurrent()) return;
      if (result.providerId != latest.provider?.id ||
          result.modelId != latest.model?.id) {
        final select = widget.inAssistantSettings
            ? latest.selectForSession
            : latest.select;
        await select(result.providerId, result.modelId);
      }
    } catch (_) {
      if (!mounted) return;
      ref.invalidate(chatModelSelectionProvider);
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('暂时无法更新模型设置，请检查模型配置。')),
      );
    } finally {
      _presenting = false;
      if (restore &&
          mounted &&
          ModalRoute.of(context)?.isCurrent == true &&
          identical(ref.read(textControllerProvider), controller) &&
          controller.text == value.text) {
        if (value.selection.isValid) controller.selection = value.selection;
        focus.requestFocus();
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final group = ref.watch(currentGroupProvider);
    final remote = group != null && !group.isLocal;
    final current = ref.watch(chatModelSelectionProvider);
    if (!widget.inAssistantSettings) {
      ref.listen(modelPickerRequestProvider(group?.id), (_, __) {
        if (!remote) unawaited(_open());
      });
    }
    final failed = !remote && current.hasError && !current.isLoading;
    final title = failed
        ? '重试加载模型'
        : remote
            ? group.backendId.toUpperCase()
            : current.valueOrNull?.label ?? '选择模型';
    final onPressed = failed
        ? () => ref.invalidate(chatModelSelectionProvider)
        : remote || current.asData?.value == null
            ? null
            : _open;
    if (widget.inAssistantSettings) {
      return AppSettingsRow(
        key: const ValueKey('assistant-settings-model'),
        title: '模型',
        value: title,
        onTap: onPressed,
      );
    }
    return TextFieldTapRegion(
      child: ChatTopBarButton(
        buttonKey: const ValueKey('chat-top-model-chip'),
        tooltip: failed
            ? title
            : remote
                ? '会话后端'
                : AppChatIcon.model.label,
        label: title,
        width: 300,
        nativeGlass: widget.nativeGlass,
        action: remote ? null : AppChatIcon.model,
        onPressed: onPressed,
      ),
    );
  }
}

typedef _Choice = ({String providerId, String modelId});

String _effortLabel(String value) => switch (value) {
      'auto' => '自动',
      'none' => '关',
      'minimal' => '极低',
      'low' => '低',
      'medium' => '中',
      'high' => '高',
      'xhigh' => '很高',
      'max' => '最高',
      _ => value,
    };

class _ModelSheet extends ConsumerStatefulWidget {
  const _ModelSheet({
    super.key,
    required this.selection,
    required this.isCurrent,
  });
  final ChatModelSelection selection;
  final bool Function() isCurrent;

  @override
  ConsumerState<_ModelSheet> createState() => _ModelSheetState();
}

class _ModelSheetState extends ConsumerState<_ModelSheet> {
  late LlmProviderConfig _provider = widget.selection.provider!;
  bool _choosingProvider = false;
  bool _savingEffort = false;
  bool _effortError = false;
  int? _previewLevel;
  final _effortPointers = <int>{};
  String _query = '';

  Future<void> _setEffort(ChatModelSelection displayed, String effort) async {
    if (_savingEffort ||
        !widget.isCurrent() ||
        ModalRoute.isCurrentOf(context) != true ||
        displayed.provider?.id != _provider.id) {
      return;
    }
    final selection = ref.read(chatModelSelectionProvider).valueOrNull;
    if (selection == null ||
        selection.provider?.id != displayed.provider?.id ||
        selection.model?.id != displayed.model?.id ||
        effort == selection.effectiveReasoningEffort) {
      setState(() => _previewLevel = null);
      return;
    }
    setState(() {
      _savingEffort = true;
      _effortError = false;
    });
    try {
      await selection.setReasoningEffort(effort);
      if (mounted && widget.isCurrent()) {
        await ref.read(chatModelSelectionProvider.future);
      }
    } catch (_) {
      if (mounted && widget.isCurrent()) setState(() => _effortError = true);
    } finally {
      if (mounted) {
        setState(() {
          _savingEffort = false;
          _previewLevel = null;
        });
      }
    }
  }

  Widget _reasoningSlider(ChatModelSelection selection, List<String> levels,
      {required bool enabled}) {
    final styles = context.appThemeSpec;
    final savedIndex = levels.indexOf(selection.effectiveReasoningEffort);
    final index = (_previewLevel ?? savedIndex).clamp(0, levels.length - 1);
    final label = _effortLabel(levels[index]);

    return Padding(
      padding: EdgeInsets.symmetric(horizontal: styles.core.spacing.xs),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ExcludeSemantics(
            child: Row(
              children: [
                Expanded(child: Text('推理强度', style: context.uiType(13))),
                if (_savingEffort) ...[
                  const ActionMark(
                      glyph: ActionGlyph.process, running: true, size: 14),
                  SizedBox(width: styles.core.spacing.xs),
                ],
                Text(label, style: context.uiType(13, weight: FontWeight.w600)),
              ],
            ),
          ),
          Listener(
            onPointerDown: (event) => _effortPointers.add(event.pointer),
            onPointerUp: (event) => _effortPointers.remove(event.pointer),
            onPointerCancel: (event) {
              // Slider reports cancellation through onChangeEnd. Keep this
              // pointer present until the recognizer has handled the event.
              scheduleMicrotask(() => _effortPointers.remove(event.pointer));
              if (mounted && _previewLevel != null) {
                setState(() => _previewLevel = null);
              }
            },
            child: Semantics(
              label: '推理强度',
              child: Slider(
                key: const ValueKey('chat-model-reasoning-slider'),
                value: index.toDouble(),
                max: (levels.length - 1).toDouble(),
                divisions: levels.length - 1,
                semanticFormatterCallback: (value) =>
                    _effortLabel(levels[value.round()]),
                onChanged: enabled
                    ? (value) => setState(() => _previewLevel = value.round())
                    : null,
                onChangeEnd: enabled
                    ? (value) {
                        if (_effortPointers.isNotEmpty) {
                          setState(() => _previewLevel = null);
                          return;
                        }
                        unawaited(_setEffort(selection, levels[value.round()]));
                      }
                    : null,
              ),
            ),
          ),
          if (_effortError)
            Semantics(
              liveRegion: true,
              child: Text('推理强度保存失败，请重试', style: context.captionStyle),
            ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final current = ref.watch(chatModelSelectionProvider);
    final selection =
        (widget.isCurrent() ? current.valueOrNull : null) ?? widget.selection;
    final colors = context.appThemeSpec;
    final gap = colors.core.spacing;
    final radius = BorderRadius.circular(colors.core.radius.pill);
    final usage = ref.watch(contextWindowSnapshotProvider).asData?.value;
    final canSwitch = selection.providers.length > 1;
    final showModels = !_choosingProvider;
    final levels = selection.reasoningChoices;
    final showEffort = showModels &&
        _provider.id == selection.provider?.id &&
        selection.model != null &&
        levels.length > 1;
    final eligible = selection.modelsByProvider[_provider.id] ?? const [];
    final searchable = showModels && eligible.length >= modelSearchThreshold;
    final models =
        eligible.where((model) => matchesModel(model, _query)).toList();
    final items = showModels ? models.length : selection.providers.length;
    final names = <String>{};
    final ambiguous = <String>{
      for (final model in eligible)
        if (!names.add(model.displayName)) model.displayName,
    };
    final providerControls = Wrap(
      alignment: WrapAlignment.spaceBetween,
      crossAxisAlignment: WrapCrossAlignment.center,
      spacing: gap.xs,
      children: [
        if (!canSwitch)
          Text(_provider.name, style: context.captionStyle)
        else
          Semantics(
            button: true,
            child: Material(
              color: colors.structuredSurface,
              borderRadius: radius,
              child: AppPressFeedback(
                  pressedScale: 1,
                  enabled: !_savingEffort,
                  shape: RoundedRectangleBorder(borderRadius: radius),
                  child: InkWell(
                    highlightColor: Colors.transparent,
                    borderRadius: radius,
                    onTap: _savingEffort
                        ? null
                        : () => setState(() {
                              _query = '';
                              _previewLevel = null;
                              _effortError = false;
                              _choosingProvider = !_choosingProvider;
                            }),
                    child: Container(
                      constraints: const BoxConstraints(minHeight: 44),
                      padding: EdgeInsets.symmetric(horizontal: gap.md),
                      child: Row(mainAxisSize: MainAxisSize.min, children: [
                        Flexible(
                            child: Text(showModels ? _provider.name : '返回模型',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: context.uiType(14,
                                    weight: FontWeight.w500))),
                        SizedBox(width: gap.xs),
                        Icon(
                            showModels
                                ? LucideIcons.chevronDown
                                : LucideIcons.chevronUp,
                            size: 16,
                            color: colors.secondaryText),
                      ]),
                    ),
                  )),
            ),
          ),
        if (usage != null)
          ContextWindowUsageIndicator(
            snapshot: usage,
            onTap: () => showAppBottomSheet<void>(
              context: context,
              mode: AppBottomSheetMode.fixed80,
              title: '上下文用量',
              body: ContextWindowBottomSheet(snapshot: usage),
            ),
          ),
      ],
    );
    final controls = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        providerControls,
        if (showEffort)
          _reasoningSlider(selection, levels,
              enabled: !_savingEffort && widget.isCurrent()),
      ],
    );
    return LayoutBuilder(builder: (context, constraints) {
      // In landscape or while the keyboard retreats, keep at least one
      // choice reachable. Only the close control must stay pinned then.
      final scrollControls = constraints.maxHeight <
          4 * 44 + MediaQuery.textScalerOf(context).scale(52);
      return Padding(
        padding: EdgeInsets.symmetric(horizontal: gap.lg),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(children: [
              Expanded(
                  child: searchable
                      ? ModelSearchField(
                          onChanged: (text) => setState(() {
                            _query = text;
                          }),
                        )
                      : Semantics(
                          header: true,
                          child: Text(showModels ? '选择模型' : '选择提供方',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: context.uiType(17,
                                  weight: FontWeight.w600)))),
              const AppSheetCloseButton(),
            ]),
            if (searchable) SizedBox(height: gap.xs),
            if (!scrollControls) controls,
            Flexible(
              // Keep long catalogs stable while narrowing down the results.
              fit: searchable && eligible.length >= 12
                  ? FlexFit.tight
                  : FlexFit.loose,
              child: ListView.builder(
                key: ValueKey((_provider.id, _choosingProvider, _query)),
                primary: false,
                shrinkWrap: true,
                padding: EdgeInsets.only(top: gap.xs, bottom: gap.lg),
                itemCount: items + 1,
                itemBuilder: (context, slot) {
                  if (slot == 0) {
                    return Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          if (scrollControls) controls,
                          if (items == 0)
                            Text(
                                _query.trim().isEmpty
                                    ? '这个提供方暂无可用于对话的模型。'
                                    : '没有匹配的模型',
                                style: context.captionStyle),
                        ]);
                  }
                  final index = slot - 1;
                  final provider =
                      showModels ? _provider : selection.providers[index];
                  final model = showModels ? models[index] : null;
                  final selected = model == null
                      ? provider.id == _provider.id
                      : provider.id == selection.provider?.id &&
                          model.id == selection.model?.id;
                  return AppChoiceTile(
                    compact: true,
                    title: model?.displayName ?? provider.name,
                    detail: model == null
                        ? '${provider.models.length} 个模型'
                        : ambiguous.contains(model.displayName)
                            ? model.id
                            : null,
                    selected: selected,
                    onSelect: _savingEffort
                        ? null
                        : () {
                            if (model == null) {
                              setState(() {
                                _provider = provider;
                                _choosingProvider = false;
                              });
                              return;
                            }
                            Navigator.of(context).pop(
                                (providerId: provider.id, modelId: model.id));
                          },
                  );
                },
              ),
            ),
          ],
        ),
      );
    });
  }
}

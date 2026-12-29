import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/llm/llm_provider_config.dart';
import '../models/llm/model_features.dart';
import '../pages/model_management_page.dart';
import '../providers/chat_model_selection_provider.dart';
import '../providers/chat_providers.dart';
import '../providers/model_recommendation_provider.dart';
import '../theme/app_control_style.dart';
import '../theme/app_theme_context.dart';
import 'chat_top_bar_button.dart';
import 'context_window/context_window_bottom_sheet.dart';
import 'context_window/context_window_usage_indicator.dart';
import 'shared/app_bottom_sheet.dart';
import 'shared/app_chat_icons.dart';
import 'shared/app_choice_tile.dart';
import 'shared/model_search_field.dart';
import 'settings/settings_activity.dart';
import 'settings/settings_row.dart';

/// The same selector serves both direct navigation and model recovery actions.
class ChatTopModelPicker extends ConsumerStatefulWidget {
  const ChatTopModelPicker({super.key, this.nativeGlass = false});

  final bool nativeGlass;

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
        await latest.select(result.providerId, result.modelId);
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
    ref.listen(modelPickerRequestProvider(group?.id), (_, __) {
      if (!remote) unawaited(_open());
    });
    final failed = !remote && current.hasError && !current.isLoading;
    final title = failed
        ? '重试加载模型'
        : remote
            ? group.backendId.toUpperCase()
            : current.valueOrNull?.label ?? '选择模型';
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
        onPressed: failed
            ? () => ref.invalidate(chatModelSelectionProvider)
            : remote || current.asData?.value == null
                ? null
                : _open,
      ),
    );
  }
}

typedef _Choice = ({String providerId, String modelId});

String _effortLabel(String value) => switch (value) {
      'auto' => '自动',
      'none' => '关闭 · none',
      'minimal' => '极低 · minimal',
      'low' => '低 · low',
      'medium' => '中 · medium',
      'high' => '高 · high',
      'xhigh' => '很高 · xhigh',
      'max' => '最高 · max',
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
  final _listScroll = ScrollController();
  bool _choosingProvider = false;
  bool _showEffort = false;
  bool _savingEffort = false;
  bool _effortError = false;
  double? _catalogOffset;
  String _query = '';

  void _showEffortChoices(bool expanded) {
    if (expanded && _listScroll.hasClients) {
      _catalogOffset = _listScroll.offset;
    }
    final offset = expanded ? 0.0 : _catalogOffset;
    setState(() {
      _showEffort = expanded;
      _effortError = false;
    });
    if (offset == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _showEffort != expanded || !_listScroll.hasClients) {
        return;
      }
      final position = _listScroll.position;
      _listScroll.jumpTo(offset.clamp(0.0, position.maxScrollExtent));
    });
  }

  Future<void> _setEffort(String? effort) async {
    if (_savingEffort || !widget.isCurrent()) return;
    final selection = ref.read(chatModelSelectionProvider).asData?.value;
    if (selection?.model == null || selection?.provider?.id != _provider.id) {
      return;
    }
    if (effort == selection!.reasoningEffort) {
      _showEffortChoices(false);
      return;
    }
    setState(() {
      _savingEffort = true;
      _effortError = false;
    });
    try {
      await selection.setReasoningEffort(effort);
      if (mounted && widget.isCurrent()) _showEffortChoices(false);
    } catch (_) {
      if (mounted && widget.isCurrent()) setState(() => _effortError = true);
    } finally {
      if (mounted) setState(() => _savingEffort = false);
    }
  }

  @override
  void dispose() {
    _listScroll.dispose();
    super.dispose();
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
    final levels = selection.reasoningLevels;
    final effort = selection.reasoningEffort;
    final showEffortRow = showModels &&
        _provider.id == selection.provider?.id &&
        selection.model != null;
    final choicesVisible = showEffortRow && _showEffort;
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
              child: InkWell(
                borderRadius: radius,
                onTap: _savingEffort
                    ? null
                    : () => setState(() {
                          _query = '';
                          _showEffort = false;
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
                            style:
                                context.uiType(14, weight: FontWeight.w500))),
                    SizedBox(width: gap.xs),
                    Icon(
                        showModels
                            ? Icons.keyboard_arrow_down_rounded
                            : Icons.keyboard_arrow_up_rounded,
                        size: 16,
                        color: colors.secondaryText),
                  ]),
                ),
              ),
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
        if (showEffortRow)
          SettingsRow(
            title: '推理强度',
            subtitle: levels == null ? '当前会话 · 档位支持情况未知' : '当前会话',
            trailing: _savingEffort
                ? const SettingsActivity(label: '正在保存')
                : Text(
                    levels?.isEmpty == true
                        ? '不支持'
                        : effort == null
                            ? '默认 · ${_effortLabel(selection.model?.reasoningEffort ?? 'auto')}'
                            : _effortLabel(effort),
                    style: context.captionStyle,
                  ),
            disclosureIcon: choicesVisible
                ? Icons.keyboard_arrow_up_rounded
                : Icons.keyboard_arrow_down_rounded,
            onTap: levels?.isEmpty == true || _savingEffort
                ? null
                : () => _showEffortChoices(!choicesVisible),
          ),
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
                            _catalogOffset = null;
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
                controller: _listScroll,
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
                          if (choicesVisible) ...[
                            Padding(
                              padding: EdgeInsets.symmetric(
                                  horizontal: gap.md, vertical: gap.xs),
                              child: Text(
                                _effortError
                                    ? '暂时无法更新推理强度，请重试'
                                    : levels == null
                                        ? '供应商尚未声明支持的档位，请选择已确认支持的值。'
                                        : '下次发送生效',
                                style: context.captionStyle,
                              ),
                            ),
                            for (final level in <String?>{
                              null,
                              'auto',
                              ...(levels ??
                                  ModelFeatures.standardReasoningLevels),
                            })
                              AppChoiceTile(
                                compact: true,
                                title: level == null
                                    ? '跟随模型默认'
                                    : _effortLabel(level),
                                detail: level == null
                                    ? _effortLabel(
                                        selection.model?.reasoningEffort ??
                                            'auto')
                                    : null,
                                selected: selection.reasoningEffort == level,
                                onSelect: _savingEffort
                                    ? null
                                    : () => unawaited(_setEffort(level)),
                              ),
                            SizedBox(height: gap.sm),
                          ],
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

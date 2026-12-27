import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/llm/llm_provider_config.dart';
import '../pages/model_management_page.dart';
import '../providers/chat_model_selection_provider.dart';
import '../providers/chat_providers.dart';
import '../theme/app_control_style.dart';
import '../theme/app_theme_context.dart';
import 'chat_top_bar_button.dart';
import 'context_window/context_window_bottom_sheet.dart';
import 'context_window/context_window_usage_indicator.dart';
import 'shared/app_bottom_sheet.dart';
import 'shared/app_chat_icons.dart';
import 'shared/app_choice_tile.dart';
import 'shared/model_search_field.dart';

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
          builder: (_) => ModelManagementPage(repository: repository),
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
        ),
      );
      if (result == null ||
          !mounted ||
          !identical(ref.read(textControllerProvider), controller)) {
        return;
      }
      await current.select(result.providerId, result.modelId);
    } catch (_) {
      if (!mounted) return;
      ref.invalidate(chatModelSelectionProvider);
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('暂时无法切换模型，请检查模型设置。')),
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

class _ModelSheet extends ConsumerStatefulWidget {
  const _ModelSheet({super.key, required this.selection});
  final ChatModelSelection selection;

  @override
  ConsumerState<_ModelSheet> createState() => _ModelSheetState();
}

class _ModelSheetState extends ConsumerState<_ModelSheet> {
  late LlmProviderConfig _provider = widget.selection.provider!;
  bool _choosingProvider = false;
  String _query = '';

  @override
  Widget build(BuildContext context) {
    final selection = widget.selection;
    final colors = context.appThemeSpec;
    final gap = colors.core.spacing;
    final radius = BorderRadius.circular(colors.core.radius.pill);
    final usage = ref.watch(contextWindowSnapshotProvider).asData?.value;
    final canSwitch = selection.providers.length > 1;
    final showModels = !_choosingProvider;
    final searchable =
        showModels && _provider.models.length >= modelSearchThreshold;
    final models =
        _provider.models.where((model) => matchesModel(model, _query)).toList();
    final items = showModels ? models.length : selection.providers.length;
    final names = <String>{};
    final ambiguous = <String>{
      for (final model in _provider.models)
        if (!names.add(model.displayName)) model.displayName,
    };
    final controls = Wrap(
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
                onTap: () => setState(() {
                  _query = '';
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
    return LayoutBuilder(builder: (context, constraints) {
      // In landscape or while the keyboard retreats, keep at least one
      // choice reachable. Only the close control must stay pinned then.
      final scrollControls = constraints.maxHeight <
          3 * 44 + MediaQuery.textScalerOf(context).scale(52);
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
                          onChanged: (text) => setState(() => _query = text),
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
              fit: searchable && _provider.models.length >= 12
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
                                    ? '这个提供方尚未配置模型。'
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
                    onSelect: () {
                      if (model == null) {
                        setState(() {
                          _provider = provider;
                          _choosingProvider = false;
                        });
                        return;
                      }
                      Navigator.of(context)
                          .pop((providerId: provider.id, modelId: model.id));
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

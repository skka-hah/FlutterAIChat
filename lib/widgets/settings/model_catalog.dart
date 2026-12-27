import 'package:flutter/material.dart';

import '../../models/llm/llm_provider_model.dart';
import '../../theme/app_control_style.dart';
import '../../theme/app_theme_context.dart';
import '../shared/model_search_field.dart';

/// Compact catalog entry. Full names and distinct IDs wrap at large type sizes.
class ModelCatalogRow extends StatelessWidget {
  const ModelCatalogRow({
    super.key,
    required this.model,
    required this.onTap,
    this.expanded,
    this.selected,
    this.added = false,
  }) : assert((expanded == null) != (selected == null));

  final LlmProviderModel model;
  final VoidCallback? onTap;

  /// The edit form is visible directly below this entry.
  final bool? expanded;

  /// A pending choice in the discovery picker.
  final bool? selected;

  /// Existing entries stay read-only in discovery.
  final bool added;

  @override
  Widget build(BuildContext context) {
    final spec = context.appThemeSpec;
    final gap = spec.core.spacing;
    final radius = BorderRadius.circular(spec.core.radius.md);
    final name = model.displayName;
    final showId = name.toLowerCase() != model.id.toLowerCase();
    final active = expanded == true || selected == true;
    final icon = added
        ? Icons.done_all_rounded
        : switch (selected) {
            true => Icons.check_box_rounded,
            false => Icons.check_box_outline_blank_rounded,
            null => expanded!
                ? Icons.keyboard_arrow_up_rounded
                : Icons.keyboard_arrow_down_rounded,
          };
    return Semantics(
      enabled: onTap != null,
      checked: added ? true : selected,
      expanded: expanded,
      button: expanded != null,
      label: [name, if (showId) model.id, if (added) '已添加'].join('，'),
      excludeSemantics: true,
      onTap: onTap,
      child: Material(
        borderRadius: radius,
        color: active
            ? spec.workflowRunning.withValues(alpha: .09)
            : Colors.transparent,
        animationDuration: context.motionDuration(spec.core.motion.quick),
        child: InkWell(
          onTap: onTap,
          borderRadius: radius,
          child: Container(
            constraints: const BoxConstraints(minHeight: 44),
            padding: EdgeInsets.symmetric(horizontal: gap.sm, vertical: gap.xs),
            child: Row(children: [
              Expanded(
                  child: Wrap(
                spacing: gap.sm,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Text(name,
                      style: context.uiType(15,
                          weight: FontWeight.w500,
                          color:
                              added ? spec.secondaryText : spec.primaryText)),
                  if (showId)
                    Text(model.id,
                        style: context.uiType(13, color: spec.secondaryText)),
                ],
              )),
              SizedBox(width: gap.sm),
              Icon(icon,
                  size: 19,
                  semanticLabel: added ? '已添加' : null,
                  color: added
                      ? spec.workflowSuccess
                      : active
                          ? spec.workflowRunning
                          : spec.secondaryText),
            ]),
          ),
        ),
      ),
    );
  }
}

/// Select additions locally. No changes to the form until the user confirms.
class ModelDiscoverySheet extends StatefulWidget {
  const ModelDiscoverySheet(
      {super.key, required this.models, required this.existingIds});

  /// Unique models in server order.
  final List<LlmProviderModel> models;

  /// Existing or unsaved rows that should not be overwritten.
  final Set<String> existingIds;

  @override
  State<ModelDiscoverySheet> createState() => _ModelDiscoverySheetState();
}

class _ModelDiscoverySheetState extends State<ModelDiscoverySheet> {
  final _selected = <String>{};
  // Keep text and focus when a small keyboard viewport needs a scrollable footer.
  final _searchKey = GlobalKey();
  String _query = '';

  void _confirm() {
    if (ModalRoute.isCurrentOf(context) != true) return;
    Navigator.of(context).pop([
      for (final model in widget.models)
        if (_selected.contains(model.id)) model,
    ]);
  }

  @override
  Widget build(BuildContext context) {
    final gap = context.appThemeSpec.core.spacing;
    final visible = widget.models
        .where((m) => matchesModel(m, _query))
        .toList(growable: false);
    final available = visible
        .map((m) => m.id)
        .where((id) => !widget.existingIds.contains(id))
        .toSet();
    final all = available.isNotEmpty && _selected.containsAll(available);
    final search = widget.models.length >= modelSearchThreshold;
    final actions = OverflowBar(
      alignment: MainAxisAlignment.spaceBetween,
      spacing: gap.xs,
      children: [
        TextButton(
          onPressed: available.isEmpty
              ? null
              : () => setState(() {
                    if (all) {
                      _selected.removeAll(available);
                    } else {
                      _selected.addAll(available);
                    }
                  }),
          child: Text(all
              ? '取消全选'
              : _query.trim().isEmpty
                  ? '全选'
                  : '全选结果'),
        ),
        FilledButton(
          onPressed: _selected.isEmpty ? null : _confirm,
          child: Text(_selected.isEmpty ? '添加' : '添加 ${_selected.length}'),
        ),
      ],
    );
    Widget entry(BuildContext context, int i) {
      if (visible.isEmpty) {
        return Padding(
            padding: EdgeInsets.all(gap.lg),
            child: Center(child: Text('没有匹配的模型', style: context.captionStyle)));
      }
      final model = visible[i];
      final added = widget.existingIds.contains(model.id);
      final selected = _selected.contains(model.id);
      return ModelCatalogRow(
        key: ValueKey('discovered-${model.id}'),
        model: model,
        added: added,
        selected: selected,
        onTap: added
            ? null
            : () => setState(() {
                  if (selected) {
                    _selected.remove(model.id);
                  } else {
                    _selected.add(model.id);
                  }
                }),
      );
    }

    return Padding(
      padding: EdgeInsets.symmetric(horizontal: gap.lg),
      child: LayoutBuilder(builder: (context, constraints) {
        final short =
            constraints.maxHeight < MediaQuery.textScalerOf(context).scale(112);
        final count = visible.isEmpty ? 1 : visible.length;
        // In landscape with a keyboard, allow every control to scroll into view.
        final header = search
            ? ModelSearchField(
                key: _searchKey,
                onChanged: (value) => setState(() => _query = value))
            : const SizedBox.shrink();
        if (short) {
          return ListView(
            children: [
              header,
              for (var i = 0; i < count; i++) entry(context, i),
              actions
            ],
          );
        }
        return Column(mainAxisSize: MainAxisSize.min, children: [
          header,
          SizedBox(height: gap.xs),
          Flexible(
              child: ListView.builder(
            key: ValueKey(_query),
            shrinkWrap: !search,
            keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
            itemCount: count,
            itemBuilder: entry,
          )),
          Padding(
              padding: EdgeInsets.symmetric(vertical: gap.sm), child: actions),
        ]);
      }),
    );
  }
}

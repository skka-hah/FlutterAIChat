import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../models/llm/llm_provider_model.dart';
import '../../theme/app_control_style.dart';
import '../../theme/app_theme_context.dart';
import '../shared/model_search_field.dart';
import 'settings_activity.dart';
import '../shared/app_press_feedback.dart';

/// Compact catalog entry. Full names and distinct IDs wrap at large type sizes.
class ModelCatalogRow extends StatelessWidget {
  const ModelCatalogRow({
    super.key,
    required this.model,
    required this.onTap,
    this.expanded,
    this.selected,
    this.added = false,
    this.caption,
  }) : assert((expanded == null) != (selected == null));

  final LlmProviderModel model;
  final VoidCallback? onTap;

  /// The edit form is visible directly below this entry.
  final bool? expanded;

  /// A pending choice in the discovery picker.
  final bool? selected;

  /// Existing entries stay read-only in discovery.
  final bool added;

  /// Optional detail describing this model without changing selection behavior.
  final String? caption;

  @override
  Widget build(BuildContext context) {
    final spec = context.appThemeSpec;
    final gap = spec.core.spacing;
    final radius = BorderRadius.circular(spec.core.radius.md);
    final name = model.displayName;
    final showId = name.toLowerCase() != model.id.toLowerCase();
    final detail = caption?.trim();
    final active = expanded == true || selected == true;
    final icon = added
        ? LucideIcons.checkCheck
        : switch (selected) {
            true => LucideIcons.squareCheck,
            false => LucideIcons.square,
            null => expanded!
                ? LucideIcons.chevronUp
                : LucideIcons.chevronDown,
          };
    final identity = Wrap(
      spacing: gap.sm,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        Text(name,
            style: context.uiType(15,
                weight: FontWeight.w500,
                color: added ? spec.secondaryText : spec.primaryText)),
        if (showId)
          Text(model.id, style: context.uiType(13, color: spec.secondaryText)),
      ],
    );
    return Semantics(
      enabled: onTap != null,
      checked: added ? true : selected,
      expanded: expanded,
      button: expanded != null,
      label: [
        name,
        if (showId) model.id,
        if (detail != null && detail.isNotEmpty) detail,
        if (added) '已添加',
      ].join('，'),
      excludeSemantics: true,
      onTap: onTap,
      child: Material(
        borderRadius: radius,
        color: active
            ? spec.workflowRunning.withValues(alpha: .09)
            : Colors.transparent,
        animationDuration: context.motionDuration(spec.core.motion.quick),
        child: AppPressFeedback(
            pressedScale: 1,
            enabled: onTap != null,
            shape: RoundedRectangleBorder(borderRadius: radius),
            child: InkWell(
              highlightColor: Colors.transparent,
              onTap: onTap,
              borderRadius: radius,
              child: Container(
                constraints: const BoxConstraints(minHeight: 44),
                padding:
                    EdgeInsets.symmetric(horizontal: gap.sm, vertical: gap.xs),
                child: Row(children: [
                  Expanded(
                    child: detail == null || detail.isEmpty
                        ? identity
                        : Column(
                            mainAxisSize: MainAxisSize.min,
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              identity,
                              Text(detail,
                                  style: context.uiType(13,
                                      color: spec.secondaryText)),
                            ],
                          ),
                  ),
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
            )),
      ),
    );
  }
}

/// Select additions locally. No changes to the form until the user confirms.
class ModelDiscoverySheet extends StatefulWidget {
  const ModelDiscoverySheet({
    super.key,
    required this.models,
    required this.existingIds,
    this.initialSelection = const {},
    this.initialQuery = '',
    this.onQueryChanged,
    this.notes = const {},
    this.sections = const {},
    this.summary,
    this.onConfirm,
    this.confirmLabel = '添加',
  });

  /// Unique models in server order.
  final List<LlmProviderModel> models;

  /// Existing or unsaved rows that should not be overwritten.
  final Set<String> existingIds;

  /// Previously checked IDs to restore when opening the picker.
  final Set<String> initialSelection;

  /// The previous search text when returning to this catalog.
  final String initialQuery;

  /// Lets a caller remember the filter before replacing this picker.
  final ValueChanged<String>? onQueryChanged;

  /// Visible captions keyed by exact model ID.
  final Map<String, String> notes;

  /// Optional headings keyed by model ID. Members of a section go together.
  final Map<String, String> sections;

  /// Optional information placed above the search field.
  final Widget? summary;

  /// Return true to close the sheet. Return false when the caller keeps
  /// control of the sheet to show a preview or an error.
  final Future<bool> Function(List<LlmProviderModel>)? onConfirm;

  /// Primary action label, displayed with the current selection count.
  final String confirmLabel;

  @override
  State<ModelDiscoverySheet> createState() => _ModelDiscoverySheetState();
}

class _ModelDiscoverySheetState extends State<ModelDiscoverySheet> {
  late final _selected = {
    for (final model in widget.models)
      if (widget.initialSelection.contains(model.id) &&
          !widget.existingIds.contains(model.id))
        model.id,
  };
  // Keep text and focus when a small keyboard viewport needs a scrollable footer.
  final _searchKey = GlobalKey();
  late final _search = TextEditingController(text: widget.initialQuery);
  bool _confirming = false;

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  Future<void> _confirm() async {
    if (_confirming || ModalRoute.isCurrentOf(context) != true) return;
    final selected = [
      for (final model in widget.models)
        if (_selected.contains(model.id)) model,
    ];
    final onConfirm = widget.onConfirm;
    if (onConfirm != null) {
      setState(() => _confirming = true);
      try {
        if (!await onConfirm(List.unmodifiable(selected))) return;
      } finally {
        if (mounted) setState(() => _confirming = false);
      }
    }
    if (mounted && ModalRoute.isCurrentOf(context) == true) {
      Navigator.of(context).pop(selected);
    }
  }

  @override
  Widget build(BuildContext context) {
    final gap = context.appThemeSpec.core.spacing;
    final showSearch = widget.models.length >= modelSearchThreshold;
    final query = showSearch ? _search.text : '';
    final visible = widget.models
        .where((m) => matchesModel(m, query))
        .toList(growable: false);
    final headings = <int, String>{};
    String? previousSection;
    for (final (index, model) in visible.indexed) {
      final section = widget.sections[model.id];
      if (section != null && section != previousSection) {
        headings[index] = section;
      }
      previousSection = section;
    }
    final available = visible
        .map((m) => m.id)
        .where((id) => !widget.existingIds.contains(id))
        .toSet();
    final all = available.isNotEmpty && _selected.containsAll(available);
    final actions = OverflowBar(
      alignment: MainAxisAlignment.spaceBetween,
      spacing: gap.xs,
      children: [
        TextButton(
          onPressed: _confirming || available.isEmpty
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
              : query.trim().isEmpty
                  ? '全选'
                  : '全选结果'),
        ),
        FilledButton(
          onPressed: _confirming || _selected.isEmpty ? null : _confirm,
          child: _confirming
              ? const SettingsActivity(label: '正在保存')
              : Text(_selected.isEmpty
                  ? widget.confirmLabel
                  : '${widget.confirmLabel} ${_selected.length}'),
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
      final row = ModelCatalogRow(
        key: ValueKey('discovered-${model.id}'),
        model: model,
        added: added,
        selected: selected,
        caption: widget.notes[model.id],
        onTap: _confirming || added
            ? null
            : () => setState(() {
                  if (selected) {
                    _selected.remove(model.id);
                  } else {
                    _selected.add(model.id);
                  }
                }),
      );
      final heading = headings[i];
      if (heading == null) return row;
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding:
                EdgeInsetsDirectional.fromSTEB(gap.md, gap.md, gap.md, gap.xs),
            child: Semantics(
              header: true,
              child: Text(heading,
                  style: context.uiType(13, weight: FontWeight.w600)),
            ),
          ),
          row,
        ],
      );
    }

    final sheet = Padding(
      padding: EdgeInsets.symmetric(horizontal: gap.lg),
      child: LayoutBuilder(builder: (context, constraints) {
        final short =
            constraints.maxHeight < MediaQuery.textScalerOf(context).scale(112);
        final count = visible.isEmpty ? 1 : visible.length;
        // In landscape with a keyboard, allow every control to scroll into view.
        final header = showSearch
            ? ModelSearchField(
                key: _searchKey,
                controller: _search,
                onChanged: (value) {
                  setState(() {});
                  widget.onQueryChanged?.call(value);
                },
              )
            : const SizedBox.shrink();
        final summary = widget.summary;
        final summaryHeader = summary == null
            ? null
            : Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  summary,
                  SizedBox(height: gap.sm),
                  header,
                ],
              );
        if (short) {
          return ListView(
            children: [
              summaryHeader ?? header,
              for (var i = 0; i < count; i++) entry(context, i),
              actions
            ],
          );
        }
        // Keep an optional summary scrollable at large type sizes.
        final headerItems = summaryHeader == null ? 0 : 1;
        return Column(mainAxisSize: MainAxisSize.min, children: [
          if (summaryHeader == null) header,
          SizedBox(height: gap.xs),
          Flexible(
              child: ListView.builder(
            key: ValueKey(query),
            shrinkWrap: !showSearch,
            keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
            itemCount: count + headerItems,
            itemBuilder: (context, i) => summaryHeader != null && i == 0
                ? summaryHeader
                : entry(context, i - headerItems),
          )),
          Padding(
              padding: EdgeInsets.symmetric(vertical: gap.sm), child: actions),
        ]);
      }),
    );
    return widget.onConfirm == null
        ? sheet
        : PopScope<Object?>(canPop: !_confirming, child: sheet);
  }
}

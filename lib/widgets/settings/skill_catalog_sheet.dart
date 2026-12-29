import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../models/skill/bundled_skill.dart';
import '../../services/skills/skill_installer_service.dart';
import '../../theme/app_control_style.dart';
import '../../theme/app_theme_context.dart';
import '../animations/action_mark.dart';
import '../shared/app_bottom_sheet.dart';
import '../shared/app_compact_switch.dart';
import 'settings_row.dart';

typedef _CatalogState = ({BundledSkillInstallState install, bool enabled});

enum _CatalogAction { install, enable, disable }

/// Browses the local catalog and owns the active title within the shared sheet.
class SkillCatalogSheet extends StatefulWidget {
  const SkillCatalogSheet({
    super.key,
    this.skills = bundledSkills,
    required this.loadState,
    required this.onInstall,
    this.loadEnabled,
    this.onSetEnabled,
  });

  /// Local packages, shown in their supplied order.
  final List<BundledSkill> skills;

  /// Reads the installation status for one catalog entry without changing it.
  final Future<BundledSkillInstallState> Function(String id) loadState;

  /// Installs the selected entry only after the user confirms from its detail.
  final Future<void> Function(String id) onInstall;

  /// Reads the existing enable preference of an installed bundled skill.
  final Future<bool> Function(String id)? loadEnabled;

  /// Uses the same preference as the installed-skill management surface.
  final Future<void> Function(String id, bool enabled)? onSetEnabled;

  @override
  State<SkillCatalogSheet> createState() => _SkillCatalogSheetState();
}

class _SkillCatalogSheetState extends State<SkillCatalogSheet> {
  final _search = TextEditingController();
  // A missing entry is still loading. Null records an unreadable status.
  final _states = <String, _CatalogState?>{};
  final _pending = <String, _CatalogAction>{};
  final _failedActions = <String, _CatalogAction>{};
  BundledSkill? _selected;

  @override
  void initState() {
    super.initState();
    for (final skill in widget.skills) {
      unawaited(_load(skill.id));
    }
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  Future<_CatalogState?> _read(String id) async {
    try {
      final install = await widget.loadState(id);
      final enabled = install == BundledSkillInstallState.installed
          ? await widget.loadEnabled?.call(id) ?? true
          : false;
      return (install: install, enabled: enabled);
    } catch (_) {
      return null;
    }
  }

  Future<void> _load(String id) async {
    final state = await _read(id);
    if (mounted) setState(() => _updateState(id, state));
  }

  void _retryStatus(String id) {
    if (!_states.containsKey(id)) return;
    setState(() => _states.remove(id));
    unawaited(_load(id));
  }

  void _updateState(String id, _CatalogState? state) {
    _states[id] = state;
    if (_reached(state, _failedActions[id]) ||
        state?.install == BundledSkillInstallState.conflict) {
      _failedActions.remove(id);
    }
  }

  bool _reached(_CatalogState? state, _CatalogAction? action) {
    if (state == null || state.install != BundledSkillInstallState.installed) {
      return false;
    }
    return switch (action) {
      _CatalogAction.install => true,
      _CatalogAction.enable => state.enabled,
      _CatalogAction.disable => !state.enabled,
      null => false,
    };
  }

  Future<void> _change(String id, _CatalogAction action) async {
    if (_pending.containsKey(id)) return;
    setState(() {
      _pending[id] = action;
      _failedActions.remove(id);
    });
    var failed = false;
    try {
      switch (action) {
        case _CatalogAction.install:
          await widget.onInstall(id);
        case _CatalogAction.enable || _CatalogAction.disable:
          await widget.onSetEnabled!(id, action == _CatalogAction.enable);
      }
    } catch (_) {
      failed = true;
    }
    if (!mounted) return;

    // Read what actually changed. A successful write can precede a failed read.
    final state = await _read(id);
    if (!mounted) return;
    setState(() {
      if (failed) _failedActions[id] = action;
      _updateState(id, state);
      _pending.remove(id);
    });
  }

  String _actionLabel(_CatalogAction action) => switch (action) {
        _CatalogAction.install => '正在安装',
        _CatalogAction.enable => '正在启用',
        _CatalogAction.disable => '正在停用',
      };

  String? _rowStatus(String id) {
    final pending = _pending[id];
    if (pending != null) return _actionLabel(pending);
    final state = _states[id];
    return switch (state?.install) {
      BundledSkillInstallState.available => null,
      BundledSkillInstallState.installed => state!.enabled ? '已启用' : '已停用',
      BundledSkillInstallState.conflict => '来源冲突',
      null => _states.containsKey(id) ? '状态未知' : null,
    };
  }

  @override
  Widget build(BuildContext context) {
    final skill = _selected;
    final spacing = context.appThemeSpec.core.spacing;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Padding(
          padding: EdgeInsets.fromLTRB(spacing.sm, 0, spacing.md, spacing.xs),
          child: Row(
            children: [
              if (skill != null)
                IconButton(
                  key: const ValueKey('skill-catalog-back'),
                  tooltip: '返回目录',
                  onPressed: () => setState(() => _selected = null),
                  style: IconButton.styleFrom(
                    fixedSize: const Size.square(44),
                    padding: EdgeInsets.zero,
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                  icon: const Icon(Icons.arrow_back_rounded, size: 19),
                )
              else
                SizedBox(width: spacing.sm),
              Expanded(
                child: Semantics(
                  header: true,
                  child: Text(skill?.title ?? '精选 Skills',
                      style: context.uiType(18, weight: FontWeight.w600)),
                ),
              ),
              const AppSheetCloseButton(),
            ],
          ),
        ),
        if (skill == null)
          Padding(
            padding: EdgeInsets.fromLTRB(spacing.lg, 0, spacing.lg, spacing.xs),
            child: _searchField(context),
          ),
        Flexible(
          child: skill == null ? _directory(context) : _detail(context, skill),
        ),
      ],
    );
  }

  Widget _searchField(BuildContext context) {
    final spec = context.appThemeSpec;
    final border = OutlineInputBorder(
      borderSide: BorderSide.none,
      borderRadius: BorderRadius.circular(spec.core.radius.md),
    );
    return Semantics(
      label: '搜索 Skills',
      child: TextField(
        key: const ValueKey('skill-catalog-search'),
        controller: _search,
        onChanged: (_) => setState(() {}),
        autocorrect: false,
        enableSuggestions: false,
        textInputAction: TextInputAction.search,
        style: context.uiType(14),
        decoration: InputDecoration(
          hintText: '搜索名称、ID 或用途',
          isDense: true,
          filled: true,
          fillColor: spec.structuredSurface,
          enabledBorder: border,
          focusedBorder: border.copyWith(
            borderSide: BorderSide(color: spec.semantic.interaction.focus),
          ),
          contentPadding: EdgeInsets.symmetric(vertical: spec.core.spacing.sm),
          prefixIconConstraints:
              const BoxConstraints.tightFor(width: 44, height: 44),
          prefixIcon:
              Icon(Icons.search_rounded, size: 18, color: spec.secondaryText),
          suffixIconConstraints:
              const BoxConstraints.tightFor(width: 44, height: 44),
          suffixIcon: _search.text.isEmpty
              ? null
              : IconButton(
                  key: const ValueKey('skill-catalog-clear-search'),
                  tooltip: '清除搜索',
                  onPressed: () => setState(_search.clear),
                  icon: const Icon(Icons.close_rounded, size: 17),
                ),
        ),
      ),
    );
  }

  Widget _directory(BuildContext context) {
    final spacing = context.appThemeSpec.core.spacing;
    final words = _search.text.trim().toLowerCase().split(RegExp(r'\s+'));
    final matches = widget.skills.where((skill) {
      final terms =
          '${skill.title} ${skill.id} ${skill.category} ${skill.description}';
      return words.every(terms.toLowerCase().contains);
    }).toList(growable: false);
    return ConstrainedBox(
      constraints:
          BoxConstraints(minHeight: math.min(widget.skills.length, 3) * 56.0),
      child: ListView(
        key: const PageStorageKey('skill-catalog-directory'),
        shrinkWrap: true,
        keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
        padding: EdgeInsets.fromLTRB(spacing.xs, 0, spacing.xs, spacing.md),
        children: [
          if (matches.isEmpty)
            Padding(
              padding: EdgeInsets.all(spacing.lg),
              child: Center(
                  child: Text('没有匹配的 Skill', style: context.captionStyle)),
            ),
          for (final skill in matches)
            SettingsRow(
              key: ValueKey('skill-catalog-entry-${skill.id}'),
              title: skill.title,
              subtitle: skill.description,
              trailing: switch (_rowStatus(skill.id)) {
                final String status =>
                  Text(status, style: context.captionStyle),
                null => const SizedBox.shrink(),
              },
              onTap: () {
                FocusScope.of(context).unfocus();
                setState(() => _selected = skill);
              },
            ),
        ],
      ),
    );
  }

  Widget _detail(BuildContext context, BundledSkill skill) {
    final spec = context.appThemeSpec;
    final spacing = spec.core.spacing;
    final state = _states[skill.id];
    final action = _pending[skill.id];
    final failure = _failedActions[skill.id];
    final installed = state?.install == BundledSkillInstallState.installed;
    final installable = state?.install == BundledSkillInstallState.available;
    final usage = switch (state) {
      (install: BundledSkillInstallState.available, enabled: _) =>
        '安装后可在聊天输入 /${skill.id} 调用。',
      (install: BundledSkillInstallState.installed, enabled: true) =>
        '在聊天输入 /${skill.id} 调用，也可以直接描述任务。',
      (install: BundledSkillInstallState.installed, enabled: false) =>
        '启用后可在聊天输入 /${skill.id} 调用。',
      (install: BundledSkillInstallState.conflict, enabled: _) =>
        '已安装其他来源的同名 Skill。请在管理 Skills 中查看。',
      null => null,
    };
    return ListView(
      key: ValueKey('skill-catalog-detail-${skill.id}'),
      shrinkWrap: true,
      padding: EdgeInsets.fromLTRB(spacing.lg, 0, spacing.lg, spacing.lg),
      children: [
        Text(skill.description, style: context.uiType(15)),
        SizedBox(height: spacing.sm),
        Wrap(
          spacing: spacing.sm,
          runSpacing: spacing.xxs,
          children: [
            Text('应用内置 · 免费安装', style: context.captionStyle),
            Text('版本 ${skill.version}', style: context.captionStyle),
          ],
        ),
        SizedBox(height: spacing.md),
        if (usage != null) Text(usage, style: context.uiType(14)),
        if (state != null && failure != null) ...[
          SizedBox(height: spacing.sm),
          Semantics(
            liveRegion: true,
            child: Text(
              failure == _CatalogAction.install ? '安装失败，请重试。' : '未能更新启停状态，请重试。',
              style: context.uiType(13, color: spec.semantic.state.error),
            ),
          ),
        ],
        if (usage != null) SizedBox(height: spacing.md),
        if (state == null && _states.containsKey(skill.id)) ...[
          Semantics(
            liveRegion: true,
            child: Text('暂时无法读取此 Skill 的状态。', style: context.uiType(14)),
          ),
          Align(
            alignment: Alignment.centerRight,
            child: TextButton(
              key: const ValueKey('skill-catalog-retry-status'),
              onPressed: () => _retryStatus(skill.id),
              child: const Text('重试读取状态'),
            ),
          ),
        ] else if (state == null)
          Semantics(
            label: '正在读取 Skill 状态',
            child: const Align(
              alignment: Alignment.centerLeft,
              child: ActionMark(glyph: ActionGlyph.skill, running: true),
            ),
          ),
        if (installed)
          Semantics(
            key: const ValueKey('skill-catalog-installed-state'),
            liveRegion: true,
            child: widget.onSetEnabled == null
                ? Text(_rowStatus(skill.id)!, style: context.uiType(14))
                : SettingsRow.toggle(
                    title: _rowStatus(skill.id)!,
                    leading: action == null
                        ? null
                        : const ActionMark(
                            glyph: ActionGlyph.skill, running: true),
                    trailing: AppCompactSwitch(
                      key: const ValueKey('skill-catalog-enabled'),
                      value: state!.enabled,
                      onChanged: action == null
                          ? (enabled) => _change(
                              skill.id,
                              enabled
                                  ? _CatalogAction.enable
                                  : _CatalogAction.disable)
                          : null,
                    ),
                  ),
          ),
        if (installable)
          Align(
            alignment: Alignment.centerRight,
            child: FilledButton(
              key: const ValueKey('skill-catalog-install'),
              onPressed: action == null
                  ? () => _change(skill.id, _CatalogAction.install)
                  : null,
              child: action == null
                  ? Text(failure == _CatalogAction.install ? '重试安装' : '安装')
                  : Row(mainAxisSize: MainAxisSize.min, children: [
                      const ActionMark(glyph: ActionGlyph.skill, running: true),
                      SizedBox(width: spacing.xs),
                      Text(_actionLabel(action)),
                    ]),
            ),
          ),
      ],
    );
  }
}

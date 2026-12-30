import 'dart:async';

import 'package:flutter/material.dart';

import '../models/skill/bundled_skill.dart';
import '../services/skills/skill_installer_service.dart';
import '../theme/app_control_style.dart';
import '../theme/app_theme_context.dart';
import '../widgets/settings/immersive_settings_scaffold.dart';
import '../widgets/settings/skill_catalog_emblem.dart';
import '../widgets/shared/app_item.dart';
import '../widgets/shared/app_surface.dart';
import '../widgets/shared/model_search_field.dart';
import 'skill_catalog_detail_page.dart';

typedef _InstalledState = ({BundledSkillInstallState install, bool enabled});

/// Full-screen catalog for finding curated Skills and inspecting one package.
class SkillCatalogPage extends StatefulWidget {
  const SkillCatalogPage({
    super.key,
    this.skills = bundledSkills,
    required this.loadState,
    required this.onInstall,
    this.loadEnabled,
    this.onSetEnabled,
    this.mcpPanel,
  });

  /// Local packages in their display order.
  final List<BundledSkill> skills;

  /// Checks one package's installed source without changing it.
  final Future<BundledSkillInstallState> Function(String id) loadState;

  /// Installs only after confirmation from the package detail.
  final Future<void> Function(String id) onInstall;

  /// Reads the same enable preference as installed Skill management.
  final Future<bool> Function(String id)? loadEnabled;

  /// Updates the enable preference from the package detail.
  final Future<void> Function(String id, bool enabled)? onSetEnabled;

  /// Optional peer view in the component catalog.
  final Widget? mcpPanel;

  @override
  State<SkillCatalogPage> createState() => _SkillCatalogPageState();
}

class _SkillCatalogPageState extends State<SkillCatalogPage> {
  final _search = TextEditingController();
  final _searchFocus = FocusNode();
  // An absent entry is still loading. A null entry could not be read.
  final _states = <String, _InstalledState?>{};
  bool _showMcp = false;

  @override
  void initState() {
    super.initState();
    for (final skill in widget.skills) {
      unawaited(_load(skill));
    }
  }

  @override
  void dispose() {
    _search.dispose();
    _searchFocus.dispose();
    super.dispose();
  }

  Future<void> _load(BundledSkill skill) async {
    final id = skill.id;
    _InstalledState? state;
    try {
      final install = await widget.loadState(id);
      final enabled = install == BundledSkillInstallState.installed
          ? skill.preinstalled || (await widget.loadEnabled?.call(id) ?? true)
          : false;
      state = (install: install, enabled: enabled);
    } catch (_) {
      // One unreadable installation must not block browsing other packages.
    }
    if (mounted) setState(() => _states[id] = state);
  }

  Future<void> _openDetail(BundledSkill skill) async {
    if (ModalRoute.of(context)?.isCurrent != true) return;
    final restoreKeyboard =
        _searchFocus.hasFocus && MediaQuery.viewInsetsOf(context).bottom > 0;
    _searchFocus.unfocus();
    await Navigator.of(context).push<void>(MaterialPageRoute(
      builder: (_) => SkillCatalogDetailPage(
        skill: skill,
        loadState: widget.loadState,
        onInstall: widget.onInstall,
        loadEnabled: widget.loadEnabled,
        onSetEnabled: widget.onSetEnabled,
      ),
    ));
    if (!mounted) return;
    unawaited(_load(skill));
    if (restoreKeyboard) _searchFocus.requestFocus();
  }

  @override
  Widget build(BuildContext context) {
    final mcp = widget.mcpPanel;
    final skills = _skills(context);
    final spacing = context.appThemeSpec.core.spacing;
    const headerStyle = SettingsHeaderStyle.nested;
    return ImmersiveSettingsScaffold(
      title: mcp == null ? '精选 Skills' : '精选组件',
      headerStyle: headerStyle,
      bodyPadding: EdgeInsets.only(
        top: ImmersiveSettingsScaffold.contentStartPadding(
              context,
              headerStyle: headerStyle,
            ) +
            spacing.md,
      ),
      body: SafeArea(
        top: false,
        child: mcp == null
            ? skills
            : Column(
                children: [
                  _tabs(context),
                  Expanded(
                    child: IndexedStack(
                      index: _showMcp ? 1 : 0,
                      sizing: StackFit.expand,
                      children: [
                        skills,
                        TickerMode(enabled: _showMcp, child: mcp)
                      ],
                    ),
                  ),
                ],
              ),
      ),
    );
  }

  Widget _tabs(BuildContext context) {
    final spec = context.appThemeSpec;
    return Align(
      alignment: Alignment.centerLeft,
      child: Padding(
        padding: EdgeInsets.fromLTRB(spec.core.spacing.lg, 0,
            spec.core.spacing.lg, spec.core.spacing.xs),
        child: Wrap(
          spacing: spec.core.spacing.xs,
          children: [
            for (final (mcp, label, key) in const [
              (false, 'Skills', 'skill-catalog-tab-skills'),
              (true, 'MCP', 'skill-catalog-tab-mcp'),
            ])
              Semantics(
                selected: _showMcp == mcp,
                inMutuallyExclusiveGroup: true,
                child: TextButton(
                  key: ValueKey(key),
                  style: TextButton.styleFrom(
                    backgroundColor: _showMcp == mcp ? spec.actionInk : null,
                    foregroundColor: _showMcp == mcp
                        ? spec.semantic.text.inverse
                        : spec.secondaryText,
                  ),
                  onPressed: () {
                    if (_showMcp == mcp) return;
                    _searchFocus.unfocus();
                    setState(() => _showMcp = mcp);
                  },
                  child: Text(label),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _skills(BuildContext context) {
    final spec = context.appThemeSpec;
    final spacing = spec.core.spacing;
    final words = _search.text.trim().toLowerCase().split(RegExp(r'\s+'));
    final matches = widget.skills.where((skill) {
      final terms =
          '${skill.title} ${skill.id} ${skill.category} ${skill.description}';
      return words.every(terms.toLowerCase().contains);
    }).toList(growable: false);
    return Column(
      children: [
        Padding(
          padding: EdgeInsets.fromLTRB(
              spacing.lg, spacing.xs, spacing.lg, spacing.md),
          child: Semantics(
            label: '搜索 Skills',
            child: AppSearchField(
              inputKey: const ValueKey('skill-catalog-search'),
              clearKey: const ValueKey('skill-catalog-clear-search'),
              controller: _search,
              focusNode: _searchFocus,
              hintText: '搜索名称、ID 或用途',
              onChanged: (_) => setState(() {}),
            ),
          ),
        ),
        Expanded(
          child: ListView(
            key: const PageStorageKey('skill-catalog-directory'),
            padding: EdgeInsets.fromLTRB(spacing.lg, 0, spacing.lg, spacing.lg),
            keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
            children: [
              if (matches.isEmpty)
                Padding(
                  padding: EdgeInsets.symmetric(vertical: spacing.xl),
                  child: Center(
                      child: Text('没有匹配的 Skill', style: context.captionStyle)),
                )
              else
                AppSurface(
                  key: const ValueKey('skill-catalog-group'),
                  child: Column(
                    children: [
                      for (final (index, skill) in matches.indexed) ...[
                        if (index > 0)
                          Divider(
                              height: 1,
                              indent: spacing.lg + 44 + spacing.sm,
                              endIndent: spacing.lg),
                        _row(context, skill),
                      ],
                    ],
                  ),
                ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _row(BuildContext context, BundledSkill skill) {
    final spec = context.appThemeSpec;
    final state = _states[skill.id];
    final (status, color) = switch (state?.install) {
      BundledSkillInstallState.available => (null, spec.secondaryText),
      BundledSkillInstallState.installed when skill.preinstalled => (
          '预装',
          spec.secondaryText
        ),
      BundledSkillInstallState.installed when state!.enabled => (
          '已启用',
          spec.workflowSuccess
        ),
      BundledSkillInstallState.installed => ('已停用', spec.secondaryText),
      BundledSkillInstallState.conflict => ('来源冲突', spec.workflowWarning),
      null => (
          _states.containsKey(skill.id) ? '状态未知' : null,
          spec.secondaryText
        ),
    };
    return AppItem(
      key: ValueKey('skill-catalog-entry-${skill.id}'),
      onTap: () => _openDetail(skill),
      leading: SkillCatalogEmblem(skill: skill, size: 44),
      title: skill.title,
      status: status == null
          ? null
          : Text(status, style: context.uiType(12, color: color)),
      description: skill.description,
    );
  }
}

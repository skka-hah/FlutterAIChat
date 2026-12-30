import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../models/skill/bundled_skill.dart';
import '../services/skills/skill_installer_service.dart';
import '../theme/app_control_style.dart';
import '../theme/app_theme_context.dart';
import '../theme/app_typography.dart';
import '../widgets/animations/action_mark.dart';
import '../widgets/settings/immersive_settings_scaffold.dart';
import '../widgets/settings/settings_row.dart';
import '../widgets/settings/skill_catalog_emblem.dart';
import '../widgets/shared/app_compact_switch.dart';
import '../widgets/shared/app_surface.dart';
import '../widgets/shared/app_toolbar_button.dart';

enum _DetailAction { install, changeAvailability }

/// Presents a single package and the action available for its current state.
class SkillCatalogDetailPage extends StatefulWidget {
  const SkillCatalogDetailPage({
    super.key,
    required this.skill,
    required this.loadState,
    required this.onInstall,
    this.loadEnabled,
    this.onSetEnabled,
  });

  final BundledSkill skill;
  final Future<BundledSkillInstallState> Function(String id) loadState;
  final Future<void> Function(String id) onInstall;
  final Future<bool> Function(String id)? loadEnabled;
  final Future<void> Function(String id, bool enabled)? onSetEnabled;

  @override
  State<SkillCatalogDetailPage> createState() => _SkillCatalogDetailPageState();
}

class _SkillCatalogDetailPageState extends State<SkillCatalogDetailPage> {
  BundledSkillInstallState? _installation;
  bool _enabled = false;
  bool _reading = true;
  bool _readFailed = false;
  _DetailAction? _action;
  _DetailAction? _failedAction;

  String get _id => widget.skill.id;
  String get _command => '/$_id';

  @override
  void initState() {
    super.initState();
    _refresh();
  }

  Future<void> _refresh() async {
    try {
      final state = await widget.loadState(_id);
      final enabled = state == BundledSkillInstallState.installed &&
          (widget.skill.preinstalled ||
              (await widget.loadEnabled?.call(_id) ?? true));
      if (!mounted) return;
      setState(() {
        _installation = state;
        _enabled = enabled;
        _readFailed = false;
        _reading = false;
      });
    } catch (_) {
      if (mounted) {
        setState(() {
          _readFailed = true;
          _reading = false;
        });
      }
    }
  }

  Future<void> _change(_DetailAction action, Future<void> Function() work,
      {bool? enabled}) async {
    if (widget.skill.preinstalled ||
        _reading ||
        _action != null ||
        _readFailed) {
      return;
    }
    final previous = _enabled;
    setState(() {
      _action = action;
      _failedAction = null;
      if (enabled != null) _enabled = enabled;
    });
    try {
      await work();
    } catch (_) {
      if (mounted) {
        setState(() {
          _enabled = previous;
          _failedAction = action;
        });
      }
    }
    if (!mounted) return;
    if (action == _DetailAction.install) await _refresh();
    if (mounted) setState(() => _action = null);
  }

  Future<void> _copyCommand() async {
    await Clipboard.setData(ClipboardData(text: _command));
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('已复制调用命令')),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final skill = widget.skill;
    final theme = context.appThemeSpec;
    final spacing = theme.core.spacing;
    final accent = SkillCatalogEmblem.accent(context, skill);
    final conflict = _installation == BundledSkillInstallState.conflict;
    final usage = switch (_installation) {
      BundledSkillInstallState.installed => '在聊天输入命令，接着写下任务。',
      _ when skill.preinstalled => '此 Skill 由应用管理。',
      _ => '安装后，在聊天输入命令并接着写下任务。',
    };
    return ImmersiveSettingsScaffold(
      title: skill.title,
      headerStyle: SettingsHeaderStyle.nested,
      body: SafeArea(
        top: false,
        child: ListView(
          key: ValueKey('skill-catalog-detail-${skill.id}'),
          physics: const ClampingScrollPhysics(),
          padding: EdgeInsets.only(bottom: spacing.lg),
          children: [
            DecoratedBox(
              decoration: BoxDecoration(
                color:
                    Color.alphaBlend(accent.withValues(alpha: .1), theme.paper),
                borderRadius: BorderRadius.circular(theme.core.radius.lg),
              ),
              child: Padding(
                padding: EdgeInsets.all(spacing.lg),
                child: Row(
                  children: [
                    SkillCatalogEmblem(skill: skill, size: 48, prominent: true),
                    SizedBox(width: spacing.md),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(skill.description,
                              style: context
                                  .uiType(19, weight: FontWeight.w600)
                                  .copyWith(height: 1.36)),
                          SizedBox(height: spacing.xs),
                          Wrap(
                            spacing: spacing.sm,
                            runSpacing: spacing.xxs,
                            children: [
                              Text(skill.category, style: context.captionStyle),
                              Text(skill.preinstalled ? '应用预装' : '应用内置 · 免费',
                                  style: context.captionStyle),
                              Text('版本 ${skill.version}',
                                  style: context.captionStyle),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
            SizedBox(height: spacing.lg),
            if (!conflict)
              AppSurface(
                padding: EdgeInsets.all(spacing.md),
                child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Semantics(
                        container: true,
                        header: true,
                        child: Text('调用命令', style: context.sectionTitle),
                      ),
                      SizedBox(height: spacing.xs),
                      Text(usage,
                          style:
                              context.uiType(13, color: theme.secondaryText)),
                      SizedBox(height: spacing.md),
                      DecoratedBox(
                        decoration: BoxDecoration(
                          color: theme.structuredSurface,
                          borderRadius:
                              BorderRadius.circular(theme.core.radius.md),
                        ),
                        child: Padding(
                          padding: EdgeInsets.fromLTRB(
                              spacing.md, spacing.xs, spacing.xs, spacing.xs),
                          child: Row(children: [
                            Expanded(
                                child: SelectableText(_command,
                                    style: AppTypography.codeStyle(
                                        color: theme.primaryText,
                                        fontSize: 14,
                                        height: 1.45))),
                            if (_enabled)
                              AppToolbarButton(
                                  tooltip: '复制调用命令',
                                  icon: Icons.content_copy_rounded,
                                  onPressed: _copyCommand)
                            else if (_installation ==
                                BundledSkillInstallState.installed)
                              const SizedBox.square(
                                  dimension: AppToolbarButton.extent),
                          ]),
                        ),
                      ),
                      SizedBox(height: spacing.md),
                      _usageAction(context),
                    ]),
              )
            else
              AppSurface(
                padding: EdgeInsets.all(spacing.md),
                child: Text('已安装其他来源的同名 Skill。可在管理 Skills 中查看。',
                    style: context.uiType(14)),
              ),
            if (conflict && (_readFailed || _reading)) _usageAction(context),
          ],
        ),
      ),
    );
  }

  Widget _usageAction(BuildContext context) {
    final theme = context.appThemeSpec;
    final spacing = theme.core.spacing;
    if (_reading) {
      return ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 44),
        child: _SkillActivity(label: '正在读取 Skill 状态', gap: spacing.xs),
      );
    }
    if (_readFailed) {
      return Row(children: [
        const Expanded(child: Text('暂时无法读取此 Skill 的状态。')),
        TextButton(
            key: const ValueKey('skill-catalog-retry-status'),
            onPressed: () {
              setState(() {
                _readFailed = false;
                _reading = true;
              });
              _refresh();
            },
            child: const Text('重试')),
      ]);
    }
    final installed = _installation == BundledSkillInstallState.installed;
    final available = _installation == BundledSkillInstallState.available;
    if (!installed && !available) return const SizedBox.shrink();
    if (widget.skill.preinstalled) {
      return installed
          ? Text('已启用 · 由应用管理', style: context.captionStyle)
          : const SizedBox.shrink();
    }
    final action = _action;
    final changeEnabled = widget.onSetEnabled;
    final failure = _failedAction;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      if (available)
        FilledButton(
          key: const ValueKey('skill-catalog-install'),
          onPressed: action == null
              ? () =>
                  _change(_DetailAction.install, () => widget.onInstall(_id))
              : null,
          child: action == null
              ? Text(failure == _DetailAction.install ? '重试安装' : '安装 Skill')
              : _SkillActivity(label: '正在安装', gap: spacing.xs),
        )
      else
        Semantics(
          key: const ValueKey('skill-catalog-installed-state'),
          liveRegion: true,
          hint: action == _DetailAction.changeAvailability ? '正在保存' : null,
          child: changeEnabled == null
              ? Padding(
                  padding: EdgeInsets.all(spacing.md),
                  child: Text(_enabled ? '已启用' : '已停用'))
              : SettingsRow.toggle(
                  title: _enabled ? '已启用' : '已停用',
                  leading: const ActionMark(
                      glyph: ActionGlyph.skill, running: false),
                  trailing: AppCompactSwitch(
                      key: const ValueKey('skill-catalog-enabled'),
                      value: _enabled,
                      onChanged: (enabled) => _change(
                          _DetailAction.changeAvailability,
                          () => changeEnabled(_id, enabled),
                          enabled: enabled)),
                ),
        ),
      if (failure != null)
        Padding(
          padding: EdgeInsets.only(top: spacing.sm),
          child: Semantics(
              liveRegion: true,
              child: Text(
                  failure == _DetailAction.install
                      ? '安装失败，请重试。'
                      : '未能更新启停状态，请重试。',
                  style:
                      context.uiType(13, color: theme.semantic.state.error))),
        ),
    ]);
  }
}

class _SkillActivity extends StatelessWidget {
  const _SkillActivity({required this.label, required this.gap});

  final String label;
  final double gap;

  @override
  Widget build(BuildContext context) => Semantics(
        liveRegion: true,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          spacing: gap,
          children: [
            const ActionMark(glyph: ActionGlyph.skill, running: true, size: 18),
            Flexible(child: Text(label)),
          ],
        ),
      );
}

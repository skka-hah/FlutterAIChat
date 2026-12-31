import 'dart:async';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';

import '../../models/skill/bundled_skill.dart';
import '../../models/skill/skill_catalog_entry.dart';
import '../../services/skills/github_skill_source_resolver.dart';
import '../../theme/app_control_style.dart';
import '../../theme/app_theme_context.dart';
import '../shared/app_compact_switch.dart';
import '../shared/app_fields.dart';
import '../shared/app_settings_row.dart';

/// Manage installed skills and edit a public GitHub address in the same sheet.
/// Only an explicit installation request returns a URL to the owning page.
class SkillInstallSheet extends StatefulWidget {
  const SkillInstallSheet({
    super.key,
    required this.skills,
    required this.onToggle,
    required this.resolver,
    this.initialUrl,
  });

  /// Snapshot to update after each successful preference write.
  final List<SkillCatalogEntry> skills;

  /// Persist a switch and return the refreshed list.
  final Future<List<SkillCatalogEntry>> Function(String id, bool enabled)
      onToggle;

  /// The same source validation used by the installer.
  final GitHubSkillSourceResolver resolver;

  /// Optional source of the most recent successful installation.
  final String? initialUrl;

  @override
  State<SkillInstallSheet> createState() => _SkillInstallSheetState();
}

class _SkillInstallSheetState extends State<SkillInstallSheet> {
  late List<SkillCatalogEntry> _skills = widget.skills;
  final _controller = TextEditingController();
  final _focus = FocusNode();
  final _pending = <String, bool>{};
  bool _saving = false;
  String? _error;
  bool _editing = false;

  @override
  void dispose() {
    _focus.dispose();
    _controller.dispose();
    super.dispose();
  }

  // Never show or persist user info, request parameters or fragments from
  // clipboard contents. Only link to repositories the installer understands.
  String? _publicUrl(String? input) {
    final uri = Uri.tryParse(input?.trim() ?? '');
    if (uri == null || uri.userInfo.isNotEmpty || uri.hasPort) return null;
    try {
      widget.resolver.resolve(uri.toString());
      return '${uri.origin}${uri.path}';
    } on GitHubSkillSourceFormatException {
      return null;
    } on FormatException {
      return null;
    }
  }

  bool _enabled(SkillCatalogEntry skill) =>
      skill.isPreinstalled || (_pending[skill.id] ?? skill.isEnabled);

  void _toggle(SkillCatalogEntry skill, bool enabled) {
    if (skill.isPreinstalled) return;
    setState(() {
      _pending[skill.id] = enabled;
      _error = null;
    });
    unawaited(_saveChanges());
  }

  Future<void> _saveChanges() async {
    if (_saving) return;
    _saving = true;
    final onToggle = widget.onToggle;
    try {
      while (_pending.isNotEmpty) {
        final change = _pending.entries.first;
        List<SkillCatalogEntry>? refreshed;
        try {
          refreshed = await onToggle(change.key, change.value);
        } catch (_) {
          // A failed write restores the last saved value below.
        }
        void settle() {
          if (_pending[change.key] == change.value) {
            _pending.remove(change.key);
          }
          if (refreshed case final saved?) {
            _skills = saved;
          } else {
            _error = '未能更新 Skill，请重试。';
          }
        }

        if (mounted) {
          setState(settle);
        } else {
          settle();
        }
      }
    } finally {
      _saving = false;
    }
  }

  void _edit(bool editing) {
    setState(() {
      _error = null;
      _editing = editing;
    });
    if (editing) {
      _focus.requestFocus();
    } else {
      _controller.clear();
      _focus.unfocus();
    }
  }

  void _submit() {
    // Ignore a second tap while the confirmed sheet is animating away.
    if (ModalRoute.isCurrentOf(context) != true) return;
    final url = _publicUrl(_controller.text);
    if (url == null) {
      setState(() => _error = '请填写公开的 GitHub 仓库或子目录地址');
      _focus.requestFocus();
      return;
    }
    Navigator.of(context).pop(url);
  }

  @override
  Widget build(BuildContext context) {
    final spec = context.appThemeSpec;
    final gap = spec.core.spacing;
    final recent = _publicUrl(widget.initialUrl);
    final enabled = _skills.where(_enabled).length;
    final radius = BorderRadius.circular(spec.core.radius.lg);
    return PopScope<String>(
      canPop: !_editing,
      onPopInvokedWithResult: (popped, _) {
        if (!popped && _editing) _edit(false);
      },
      child: ListView(
        key: ValueKey(_editing),
        shrinkWrap: true,
        padding: EdgeInsets.fromLTRB(gap.lg, gap.xxs, gap.lg, gap.lg),
        children: _editing
            ? [
                AppTextInputField(
                  controller: _controller,
                  focusNode: _focus,
                  label: 'GitHub 地址',
                  hintText: 'https://github.com/owner/repo',
                  keyboardType: TextInputType.url,
                  textInputAction: TextInputAction.done,
                  errorText: _error,
                  onChanged: (_) {
                    if (_error != null) setState(() => _error = null);
                  },
                ),
                if (recent != null)
                  Align(
                    alignment: Alignment.centerLeft,
                    child: TextButton(
                      onPressed: () {
                        _controller.text = recent;
                        setState(() => _error = null);
                      },
                      child: const Text('填入上次安装地址'),
                    ),
                  ),
                SizedBox(height: gap.sm),
                Text('请使用可信的公开仓库或含 SKILL.md 的子目录。从同一来源重装会替换整个 Skill。',
                    style: context.captionStyle),
                SizedBox(height: gap.lg),
                Row(children: [
                  Expanded(
                      child: TextButton(
                          onPressed: () => _edit(false),
                          child: const Text('取消'))),
                  SizedBox(width: gap.sm),
                  Expanded(
                      child: FilledButton(
                          onPressed: _submit, child: const Text('安装'))),
                ]),
              ]
            : [
                if (kIsWeb)
                  Text('网页版暂不支持安装本地 Skill。', style: context.captionStyle)
                else
                  Material(
                    color: spec.semantic.interaction.focus.withValues(alpha: .07),
                    borderRadius: radius,
                    child: AppSettingsRow(
                      title: '从 GitHub 安装',
                      padding: EdgeInsets.symmetric(horizontal: gap.lg),
                      onTap: () => _edit(true),
                    ),
                  ),
                SizedBox(height: gap.lg),
                if (_skills.isEmpty)
                  Center(
                      child: Text('还没有安装 Skill', style: context.captionStyle))
                else ...[
                  Wrap(
                    spacing: gap.sm,
                    runSpacing: gap.xxs,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      Text('已安装', style: context.sectionTitle),
                      Text('已启用 $enabled / ${_skills.length}',
                          style: context.captionStyle),
                    ],
                  ),
                  SizedBox(height: gap.xs),
                  Material(
                    color: spec.structuredSurface.withValues(alpha: .68),
                    borderRadius: radius,
                    clipBehavior: Clip.antiAlias,
                    child: Padding(
                      padding: EdgeInsets.symmetric(
                          horizontal: gap.lg, vertical: gap.xs),
                      child: Column(children: [
                        for (final skill in _skills)
                          KeyedSubtree(
                            key: ValueKey(skill.id),
                            child: _skillRow(context, skill),
                          )
                      ]),
                    ),
                  ),
                  if (_error case final message?) ...[
                    SizedBox(height: gap.xs),
                    Semantics(
                      liveRegion: true,
                      child: Text(message,
                          style: context.uiType(13,
                              color: spec.semantic.state.error)),
                    ),
                  ],
                ],
              ],
      ),
    );
  }

  Widget _skillRow(BuildContext context, SkillCatalogEntry skill) {
    final subtitle = [
      if (skill.userInvocable && !skill.modelInvocable) '仅手动调用',
      skill.description,
    ].join(' · ');
    if (skill.isPreinstalled) {
      final bundled =
          bundledSkills.where((item) => item.id == skill.id).firstOrNull;
      return AppSettingsRow(
        title: bundled?.title ?? skill.name,
        description: subtitle,
        trailing: Text('预装', style: context.captionStyle),
      );
    }
    return AppSettingsRow.toggle(
      title: skill.name,
      description: subtitle,
      trailing: AppCompactSwitch(
        key: ValueKey('skill-toggle-${skill.id}'),
        value: _enabled(skill),
        onChanged: (value) => _toggle(skill, value),
      ),
    );
  }
}

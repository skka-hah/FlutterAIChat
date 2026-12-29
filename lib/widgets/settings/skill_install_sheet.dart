import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';

import '../../models/skill/skill_catalog_entry.dart';
import '../../services/skills/github_skill_source_resolver.dart';
import '../../theme/app_control_style.dart';
import '../../theme/app_theme_context.dart';
import '../animations/action_mark.dart';
import '../shared/app_compact_switch.dart';
import '../shared/app_fields.dart';
import 'settings_row.dart';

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
  String? _changing;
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

  Future<void> _toggle(SkillCatalogEntry skill, bool enabled) async {
    if (_changing != null) return;
    setState(() {
      _changing = skill.id;
      _error = null;
    });
    try {
      final refreshed = await widget.onToggle(skill.id, enabled);
      if (mounted) setState(() => _skills = refreshed);
    } catch (_) {
      if (mounted) setState(() => _error = '未能更新 Skill，请重试。');
    } finally {
      if (mounted) setState(() => _changing = null);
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
    final enabled = _skills.where((s) => s.isEnabled).length;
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
                    color: spec.workflowRunning.withValues(alpha: .07),
                    borderRadius: radius,
                    child: SettingsRow(
                      title: '从 GitHub 安装',
                      leading: const Icon(Icons.add_rounded),
                      trailing: const SizedBox.shrink(),
                      onTap: _changing == null ? () => _edit(true) : null,
                    ),
                  ),
                SizedBox(height: gap.lg),
                if (_skills.isEmpty)
                  Center(
                      child: Text('还没有安装 Skill', style: context.captionStyle))
                else ...[
                  Row(children: [
                    Expanded(child: Text('已安装', style: context.sectionTitle)),
                    Flexible(
                        child: Text('已启用 $enabled / ${_skills.length}',
                            style: context.captionStyle)),
                  ]),
                  SizedBox(height: gap.xs),
                  if (_error != null)
                    Semantics(
                        liveRegion: true,
                        child: Text(_error!,
                            style: context.uiType(13,
                                color: spec.semantic.state.error))),
                  Material(
                    color: spec.structuredSurface.withValues(alpha: .68),
                    borderRadius: radius,
                    clipBehavior: Clip.antiAlias,
                    child: Column(children: [
                      for (final skill in _skills)
                        SettingsRow.toggle(
                          title: skill.name,
                          subtitle: [
                            if (skill.isPreinstalled) '预装',
                            if (skill.userInvocable && !skill.modelInvocable)
                              '仅手动调用',
                            skill.description,
                          ].join(' · '),
                          leading: _changing == skill.id
                              ? const ActionMark(
                                  glyph: ActionGlyph.skill, running: true)
                              : null,
                          trailing: AppCompactSwitch(
                            key: ValueKey('skill-toggle-${skill.id}'),
                            value: skill.isEnabled,
                            onChanged: _changing == null
                                ? (value) => _toggle(skill, value)
                                : null,
                          ),
                        ),
                    ]),
                  ),
                ],
              ],
      ),
    );
  }
}

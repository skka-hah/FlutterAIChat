import 'dart:async';

import 'package:flutter/material.dart';

import '../../models/llm/llm_provider_model.dart';
import '../../services/llm_model_discovery_service.dart';
import '../../services/model_recommendation_controller.dart';
import '../../services/model_recommendation_service.dart';
import '../../services/prompt/prompt_locale.dart';
import '../../theme/app_control_style.dart';
import '../../theme/app_theme_context.dart';
import '../shared/app_choice_tile.dart';
import '../shared/app_fields.dart';
import '../shared/model_search_field.dart';
import 'model_catalog.dart';
import 'model_recommendation_review.dart';
import 'settings_activity.dart';

/// Presents an app-owned recommendation task and its explicit save action.
class ModelRecommendationSheet extends StatefulWidget {
  const ModelRecommendationSheet({
    super.key,
    required this.controller,
    required this.providerId,
    required this.existingIds,
    required this.onApplied,
    this.onEditConnection,
  });

  final ModelRecommendationController controller;
  final String providerId;
  final Set<String> existingIds;
  final Future<void> Function() onApplied;

  /// Opens the saved target connection for editing, without dispatching a task.
  final Future<void> Function()? onEditConnection;

  @override
  State<ModelRecommendationSheet> createState() =>
      _ModelRecommendationSheetState();
}

class _ModelRecommendationSheetState extends State<ModelRecommendationSheet> {
  static const _defaultPurpose = '日常对话，兼顾图片理解和生图';
  final _purpose = TextEditingController(text: _defaultPurpose);
  late Future<ModelRecommendationInputs?> _inputs;
  ModelRecommendationAnalyst? _analyst;
  ModelRecommendationRecoveryDraft? _recovery;
  int _prepareRevision = 0;
  bool _allowWeb = false;
  bool _restarting = false;
  bool _choosingAnalyst = false;
  String _analystQuery = '';
  bool _showReview = false;
  bool _saving = false;
  bool _editingConnection = false;
  String? _reviewRevision;
  ({String revision, String query})? _catalogSearch;
  List<LlmProviderModel> _reviewSelection = const [];
  String? _applyError;

  @override
  void initState() {
    super.initState();
    _inputs = _prepare();
  }

  @override
  void dispose() {
    _purpose.dispose();
    super.dispose();
  }

  void _restart() => setState(() {
        _restarting = true;
        _applyError = null;
        _analyst = null;
        _choosingAnalyst = false;
        _analystQuery = '';
        _allowWeb = false;
        _showReview = false;
        _reviewRevision = null;
        _catalogSearch = null;
        _reviewSelection = const [];
        _inputs = _prepare();
      });

  Future<ModelRecommendationInputs?> _prepare() async {
    final revision = ++_prepareRevision;
    final inputs = await widget.controller.prepare(widget.providerId);
    final recovery = inputs?.recoveredDraft;
    if (mounted &&
        revision == _prepareRevision &&
        recovery != null &&
        recovery.revision != _recovery?.revision) {
      _recovery = recovery;
      _purpose.text = recovery.purpose;
      _analyst = recovery.analyst;
      _allowWeb = false;
    }
    return inputs;
  }

  Future<void> _editConnection() async {
    final edit = widget.onEditConnection;
    if (edit == null ||
        _editingConnection ||
        ModalRoute.isCurrentOf(context) != true) {
      return;
    }
    _editingConnection = true;
    try {
      await edit();
    } finally {
      _editingConnection = false;
      if (mounted) _restart();
    }
  }

  Future<void> _dismissRecovery(ModelRecommendationRecoveryDraft draft) async {
    final cleared = await widget.controller.dismissRecovery(
      providerId: widget.providerId,
      revision: draft.revision,
    );
    if (!mounted || _recovery?.revision != draft.revision || !cleared) return;
    setState(() {
      _recovery = null;
      _purpose.text = _defaultPurpose;
      _analyst = null;
      _allowWeb = false;
    });
  }

  Future<void> _stop() async {
    final providerId = widget.providerId;
    if (!await widget.controller.stop(providerId) ||
        !mounted ||
        widget.providerId != providerId) {
      return;
    }
    final inputs = _prepare();
    setState(() {
      _inputs = inputs;
    });
  }

  List<Widget> _analystChoices(
    List<ModelRecommendationAnalyst> analysts,
    ModelRecommendationAnalyst? selected,
  ) {
    final query = _analystQuery.trim().toLowerCase();
    final matching = analysts.where((option) => [
          option.modelId,
          option.modelName,
          option.providerName
        ].any((field) => field.toLowerCase().contains(query)));
    return [
      if (analysts.length >= modelSearchThreshold)
        ModelSearchField(
            onChanged: (value) => setState(() => _analystQuery = value)),
      if (matching.isEmpty)
        Text('没有匹配的分析模型', style: context.captionStyle)
      else
        Column(
          children: [
            for (final option in matching)
              AppChoiceTile(
                title: option.modelName,
                detail: option.providerName,
                selected: option == selected,
                compact: true,
                onSelect: () => setState(() {
                  _analyst = option;
                  _choosingAnalyst = false;
                  _analystQuery = '';
                }),
              ),
          ],
        ),
    ];
  }

  Widget _setup(bool failed) => FutureBuilder<ModelRecommendationInputs?>(
        future: _inputs,
        builder: (context, snapshot) {
          if (snapshot.connectionState != ConnectionState.done) {
            return const Center(child: SettingsActivity(label: '正在读取模型配置'));
          }
          final inputs = snapshot.data;
          if (inputs == null) {
            return _form([
              const Text('无法读取已保存的 Provider。'),
              OutlinedButton(onPressed: _restart, child: const Text('重试')),
            ]);
          }
          if (inputs.connectionIssue case final issue?) {
            return _form([
              Text(switch (issue) {
                ModelRecommendationConnectionIssue.missingApiKey =>
                  '请先为 ${inputs.providerName} 填写 API Key，才能读取模型目录。',
                ModelRecommendationConnectionIssue.invalidAddress =>
                  '请先核对 ${inputs.providerName} 的服务地址。',
              }),
              if (widget.onEditConnection != null)
                FilledButton(
                    onPressed: _editConnection, child: const Text('编辑连接')),
            ]);
          }
          final selected =
              _analyst ?? inputs.selectedAnalyst ?? inputs.analysts.firstOrNull;
          return _form([
            if (failed) const Text('推荐未完成，请检查模型连接后重试。'),
            if (_recovery case final draft?)
              OverflowBar(
                alignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text('已恢复上次的推荐草稿。', style: context.captionStyle),
                  TextButton(
                    onPressed: () => _dismissRecovery(draft),
                    child: const Text('丢弃草稿'),
                  ),
                ],
              ),
            AppTextInputField(
              label: '用途',
              hintText: '例如处理截图、写代码或生成图片',
              controller: _purpose,
              onChanged: (_) => setState(() {}),
            ),
            AppSelectField(
              label: '分析模型',
              valueText: selected == null
                  ? null
                  : '${selected.modelName} · ${selected.providerName}',
              placeholder: '请先配置可调用的模型',
              enabled: inputs.analysts.length > 1,
              onTap: () => setState(() {
                _choosingAnalyst = !_choosingAnalyst;
                _analystQuery = '';
              }),
            ),
            if (_choosingAnalyst) ..._analystChoices(inputs.analysts, selected),
            if (inputs.searchConfigured)
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('允许查询公开网页'),
                value: _allowWeb,
                onChanged: (value) => setState(() => _allowWeb = value == true),
              ),
            FilledButton(
              onPressed: selected == null || _purpose.text.trim().isEmpty
                  ? null
                  : () {
                      FocusScope.of(context).unfocus();
                      setState(() {
                        _restarting = false;
                        _recovery = null;
                      });
                      unawaited(widget.controller.start(
                        providerId: widget.providerId,
                        analyst: selected,
                        purpose: _purpose.text.trim(),
                        allowWebResearch: inputs.searchConfigured && _allowWeb,
                        promptLocale: PromptLocale.chinese,
                      ));
                    },
              child: Text(failed ? '重试推荐' : '开始推荐'),
            ),
          ]);
        },
      );

  Widget _form(List<Widget> children) {
    final gap = context.appThemeSpec.core.spacing;
    return ListView(
      padding: EdgeInsets.all(gap.lg),
      shrinkWrap: true,
      children: [
        Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: gap.md,
          children: children,
        ),
      ],
    );
  }

  Future<void> _confirmUpdate(ModelRecommendationReport report) async {
    if (_saving || _reviewRevision != report.catalogRevision) return;
    final selected = _reviewSelection;
    final onApplied = widget.onApplied;
    setState(() {
      _saving = true;
      _applyError = null;
    });
    try {
      final result = await widget.controller.apply(
        providerId: widget.providerId,
        catalogRevision: report.catalogRevision,
        selectedModelIds: selected.map((model) => model.id),
      );
      if (result == ModelRecommendationApplyResult.applied) {
        await onApplied();
        if (mounted && ModalRoute.isCurrentOf(context) == true) {
          Navigator.of(context).pop(selected);
        }
      } else if (mounted) {
        setState(() => _applyError = switch (result) {
              ModelRecommendationApplyResult.stale =>
                'Provider 配置已更新，请返回选择并重新分析。',
              ModelRecommendationApplyResult.invalidSelection =>
                '所选模型已失效，请返回重新选择。',
              ModelRecommendationApplyResult.noChanges => '所选模型已添加。',
              _ => '保存失败，请重试。',
            });
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Widget _result(ModelRecommendationReport report, bool isApplying) {
    final byId = {for (final model in report.catalog.models) model.id: model};
    final summaries = <String, String>{};
    final imageIds = <String>{};
    final json = report.toJson();
    final facts = {
      for (final item in (json['models'] as List).whereType<Map>())
        item['modelId']: item,
    };
    for (final choice in (json['recommendations'] as List).whereType<Map>()) {
      final id = choice['modelId'];
      if (id is! String || !byId.containsKey(id)) continue;
      final family = choice['family'];
      final reason = choice['reason'];
      final declared = facts[id];
      final image = (declared?['features'] as Map?)?['image'];
      final rawRoles = choice['roles'] as List;
      if (rawRoles.contains('imageGeneration') ||
          (declared?['chatEligible'] == false &&
              image is Map &&
              image['generation'] == true)) {
        imageIds.add(id);
      }
      final roles = rawRoles.map((role) => switch (role) {
            'primary' => '主模型候选',
            'side' => '辅助模型候选',
            'imageGeneration' => '生图候选',
            _ => '推荐',
          });
      summaries[id] = [
        if (family is String && family.isNotEmpty) family,
        roles.isEmpty ? '用途待核实' : roles.join(' / '),
        if (reason is String && reason.isNotEmpty) reason,
      ].join(' · ');
    }
    for (final id in summaries.keys.toList()) {
      final features = facts[id]?['features'];
      if (features is! Map) continue;
      final input = features['inputModalities'];
      final output = features['outputModalities'];
      final image = features['image'];
      final capabilities = [
        if (input is List && input.contains('image')) '图片输入',
        if (input is List && input.contains('audio')) '音频输入',
        if (input is List && input.contains('video')) '视频输入',
        if (output is List && output.contains('audio')) '音频输出',
        if (image is Map && image['generation'] == true) '生图',
        if (image is Map && image['editing'] == true) '图像编辑',
      ];
      if (capabilities.isNotEmpty) {
        summaries[id] = '${summaries[id]}\n已知能力 · ${capabilities.join('、')}';
      }
    }
    final accessDenied =
        report.catalog.stopReason == LlmModelCatalogStopReason.accessDenied;
    final status = switch (report.status) {
      ModelRecommendationStatus.complete => null,
      ModelRecommendationStatus.budgetReached => '已达预算，以下为当前结果。',
      ModelRecommendationStatus.incomplete =>
        summaries.isEmpty ? '分析模型未提交推荐，可更换分析模型重试。' : '分析未完整结束，已保留可用结果。',
      ModelRecommendationStatus.noCatalog =>
        accessDenied ? '供应商拒绝了目录访问，请核对 API Key 和账号权限。' : '未读取到模型目录，请检查连接后重试。',
    };
    final summary = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (byId.isNotEmpty)
          Text(
            summaries.isEmpty
                ? '暂无推荐 · ${byId.length} 个目录模型'
                : '${summaries.length} 个推荐模型 · ${byId.length} 个目录模型',
            style: context.uiType(14, weight: FontWeight.w500),
          ),
        if (status != null) Text(status, style: context.captionStyle),
        if (byId.isNotEmpty && !report.catalog.isComplete)
          Text('目录只读取了部分模型。', style: context.captionStyle),
        if (summaries.isNotEmpty)
          Text('候选能力与当前连接可用性仍需核验。', style: context.captionStyle),
        if (byId.isEmpty && accessDenied && widget.onEditConnection != null)
          TextButton(onPressed: _editConnection, child: const Text('编辑连接'))
        else
          TextButton(
              onPressed: isApplying ? null : _restart,
              child: const Text('重新分析')),
      ],
    );
    if (byId.isEmpty) return _form([summary]);
    final chatIds = summaries.keys.where((id) => !imageIds.contains(id));
    final otherIds = byId.keys.where((id) => !summaries.containsKey(id));
    final search = _catalogSearch;
    return ModelDiscoverySheet(
      key: ValueKey(report.catalogRevision),
      models: [
        for (final id in [...chatIds, ...imageIds, ...otherIds]) byId[id]!,
      ],
      existingIds: widget.existingIds,
      initialSelection: _reviewRevision == report.catalogRevision
          ? {for (final model in _reviewSelection) model.id}
          : const {},
      initialQuery: search != null && search.revision == report.catalogRevision
          ? search.query
          : '',
      onQueryChanged: (query) =>
          _catalogSearch = (revision: report.catalogRevision, query: query),
      notes: summaries,
      sections: {
        for (final id in chatIds) id: '对话推荐',
        for (final id in imageIds) id: '生图推荐',
        if (summaries.isNotEmpty)
          for (final id in otherIds) id: '目录中的其他模型',
      },
      summary: summary,
      confirmLabel: '预览更新',
      onConfirm: (selected) async {
        setState(() {
          _reviewRevision = report.catalogRevision;
          _reviewSelection = selected;
          _showReview = true;
          _applyError = null;
        });
        return false;
      },
    );
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: widget.controller,
        builder: (context, _) {
          final state = widget.controller.stateFor(widget.providerId);
          final queued = state.phase == ModelRecommendationPhase.queued;
          final running = state.phase == ModelRecommendationPhase.running;
          final stopping = state.phase == ModelRecommendationPhase.stopping;
          if (queued || running || stopping) {
            return _form([
              if (running)
                const SettingsActivity(label: '正在分析模型目录')
              else
                Semantics(
                  liveRegion: true,
                  child: Text(queued ? '等待执行额度' : '正在停止推荐'),
                ),
              if (!stopping) ...[
                Text('可以关闭面板，稍后回来查看结果。', style: context.captionStyle),
                OutlinedButton(
                  onPressed: _stop,
                  child: Text(queued ? '取消排队' : '停止推荐'),
                ),
              ],
            ]);
          }
          if (state.report case final report? when !_restarting) {
            if (_showReview && _reviewRevision == report.catalogRevision) {
              return ModelRecommendationReview(
                models: _reviewSelection,
                report: report,
                isSaving: _saving || state.isApplying,
                error: _applyError,
                onBack: () => setState(() => _showReview = false),
                onConfirm: () => unawaited(_confirmUpdate(report)),
              );
            }
            return _result(report, state.isApplying);
          }
          return _setup(
              !_restarting && state.phase == ModelRecommendationPhase.failure);
        },
      );
}

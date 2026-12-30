import 'dart:async';
import 'dart:convert';

import 'package:ai_chat/models/debug/debug_turn_inspector_context_section.dart';
import 'package:ai_chat/models/debug/debug_turn_inspector_projection.dart';
import 'package:ai_chat/providers/debug_turn_inspector_providers.dart';
import 'package:ai_chat/providers/chat_providers.dart';
import 'package:ai_chat/services/debug/debug_turn_inspector_projection_service.dart';
import 'package:ai_chat/theme/app_control_style.dart';
import 'package:ai_chat/theme/app_theme_context.dart';
import 'package:ai_chat/theme/app_typography.dart';
import 'package:ai_chat/widgets/animations/action_mark.dart';
import 'package:ai_chat/widgets/debug/debug_picker.dart';
import 'package:ai_chat/widgets/debug/model_cache_panel.dart';
import 'package:ai_chat/widgets/shared/app_bottom_sheet.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// Read-only session diagnostics with per-turn selection and manual refresh.
class DebugTurnInspectorSheet extends ConsumerStatefulWidget {
  const DebugTurnInspectorSheet({
    super.key,
    required this.groupId,
    required this.initialProjection,
    this.projectionLoader,
  });

  final int groupId;
  final DebugTurnInspectorProjection initialProjection;
  final Future<DebugTurnInspectorProjection> Function(
    int groupId,
    int? selectedTurnId,
  )? projectionLoader;

  @override
  ConsumerState<DebugTurnInspectorSheet> createState() =>
      _DebugTurnInspectorSheetState();
}

class _DebugTurnInspectorSheetState
    extends ConsumerState<DebugTurnInspectorSheet>
    with SingleTickerProviderStateMixin {
  late DebugTurnInspectorProjection _projection = widget.initialProjection;
  late final TabController _tabController;
  bool _isRefreshing = false;
  bool _loadFailed = false;
  int? _retryTurn;
  final Set<String> _expandedMessageIds = <String>{};

  @override
  void initState() {
    super.initState();
    final savedIndex =
        ref.read(debugTurnInspectorPreferencesProvider).getLastTabIndex();
    _tabController = TabController(
      length: 4,
      vsync: this,
      initialIndex: savedIndex.clamp(0, 3),
    );
    _tabController.addListener(_persistTabIndex);
  }

  @override
  void dispose() {
    _tabController.removeListener(_persistTabIndex);
    _tabController.dispose();
    super.dispose();
  }

  void _persistTabIndex() {
    if (_tabController.indexIsChanging) {
      return;
    }
    unawaited(
      ref
          .read(debugTurnInspectorPreferencesProvider)
          .setLastTabIndex(_tabController.index),
    );
  }

  Future<void> _refresh([int? selectedTurn]) async {
    if (_isRefreshing) {
      return;
    }
    setState(() {
      _isRefreshing = true;
      _loadFailed = false;
    });
    try {
      final refreshed = await _loadProjection(
        groupId: widget.groupId,
        selectedTurnId: selectedTurn,
      );
      if (!mounted) {
        return;
      }
      // Publish the selection and its data together. A failed read must
      // never show the previous turn under a new heading.
      if (_projection.selectedTurnId != refreshed.selectedTurnId) {
        _expandedMessageIds.clear();
      }
      _projection = refreshed;
      unawaited(
        ref
            .read(debugTurnInspectorPreferencesProvider)
            .setLastTabIndex(_tabController.index),
      );
    } catch (_) {
      _retryTurn = selectedTurn;
      _loadFailed = true;
    } finally {
      if (mounted) {
        setState(() {
          _isRefreshing = false;
        });
      }
    }
  }

  Future<DebugTurnInspectorProjection> _loadProjection({
    required int groupId,
    required int? selectedTurnId,
  }) async {
    final loader = widget.projectionLoader;
    if (loader != null) {
      return loader(groupId, selectedTurnId);
    }
    final service = DebugTurnInspectorProjectionService(
      chatTurnRepository: ref.read(chatTurnRepositoryProvider),
      chatEventRepository: ref.read(chatEventRepositoryProvider),
      sessionContextService: ref.read(sessionContextServiceProvider),
      traceRecorder: ref.read(traceRecorderProvider),
      runtimeAssistantDraft: ref.read(runtimeAssistantDraftProvider),
      runtimePreviewState: ref.read(runtimeStreamingPreviewStateProvider),
      toolPresentationEvents:
          ref.read(chatTimelineProjectionProvider).toolPresentationEvents,
      sendPhase: ref.read(chatSendStateProvider).phase,
      activeAskUserQuestionMessage:
          ref.read(activeAskUserQuestionMessageProvider),
      currentGroup: ref.read(currentGroupProvider),
      systemPromptOverride: ref.read(systemPromptProvider),
    );
    return service.build(
      groupId: groupId,
      selectedTurnId: selectedTurnId,
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final overview = _projection.activeTurnOverview;
    final spec = context.appThemeSpec;
    final gap = spec.core.spacing;
    final code = AppTypography.codeStyle(
        color: spec.primaryText, fontSize: 13, height: 20 / 13);
    return Column(
      children: [
        Padding(
          padding: EdgeInsets.symmetric(horizontal: gap.lg),
          child: Row(children: [
            Expanded(
                child: _projection.turnOptions.isEmpty
                    ? Text('轮次详情', style: context.sectionTitle)
                    : DebugPicker<int>(
                        label: '查看轮次',
                        value: _projection.selectedTurnId,
                        options: {
                          for (final turn in _projection.turnOptions)
                            turn.turnId: '#${turn.turnId} · ${turn.status}',
                        },
                        onChanged: _isRefreshing
                            ? null
                            : (turnId) {
                                if (turnId != _projection.selectedTurnId) {
                                  unawaited(_refresh(turnId));
                                }
                              },
                      )),
            SizedBox(width: gap.xs),
            IconButton(
              tooltip: _isRefreshing ? '读取中' : '刷新',
              constraints: const BoxConstraints.tightFor(width: 44, height: 44),
              onPressed: _isRefreshing ? null : () => _refresh(),
              icon: _isRefreshing
                  ? const ActionMark(glyph: ActionGlyph.process, running: true)
                  : const Icon(Icons.refresh, size: 18),
            ),
            const AppSheetCloseButton(),
          ]),
        ),
        if (_loadFailed)
          Padding(
            padding: EdgeInsets.symmetric(horizontal: gap.lg),
            child: Row(children: [
              Expanded(
                  child: Semantics(
                      liveRegion: true,
                      child: Text('未能读取轮次',
                          style: context.uiType(13,
                              color: theme.colorScheme.error)))),
              TextButton(
                  onPressed: () => _refresh(_retryTurn),
                  child: const Text('重试')),
            ]),
          ),
        LayoutBuilder(builder: (context, constraints) {
          final scrollTabs = MediaQuery.textScalerOf(context).scale(14) * 30 >
              constraints.maxWidth;
          return TabBar(
            isScrollable: scrollTabs,
            tabAlignment: scrollTabs ? TabAlignment.start : TabAlignment.fill,
            labelPadding: EdgeInsets.symmetric(horizontal: gap.md),
            labelStyle: context.uiType(14, weight: FontWeight.w600),
            unselectedLabelStyle: context.uiType(14),
            indicatorColor: spec.workflowRunning,
            labelColor: spec.primaryText,
            unselectedLabelColor: spec.secondaryText,
            dividerColor: spec.divider,
            controller: _tabController,
            tabs: const [
              Tab(text: 'Overview'),
              Tab(text: 'Timeline'),
              Tab(text: 'Context'),
              Tab(text: 'Cache'),
            ],
          );
        }),
        Expanded(
          child: TabBarView(
            controller: _tabController,
            children: [
              ListView(
                padding: const EdgeInsets.all(16),
                children: [
                  SelectableText(
                    const JsonEncoder.withIndent('  ').convert({
                      'turnId': overview?.turnId,
                      'groupId': overview?.groupId,
                      'status': overview?.status.name,
                      'sendPhase': overview?.sendPhase,
                      'iterationCount': overview?.iterationCount,
                      'toolCallCount': overview?.toolCallCount,
                      'providerStyle': overview?.providerStyle,
                      'modelName': overview?.modelName,
                      'diagnosticCode': overview?.diagnosticCode,
                      'errorMessage': overview?.errorMessage,
                      'hasRuntimeDraft': overview?.hasRuntimeDraft,
                      'runtimePreviewMessageCount':
                          overview?.runtimePreviewMessageCount,
                      'hasPendingConfirmation':
                          overview?.hasPendingConfirmation,
                      'hasActiveQuestion': overview?.hasActiveQuestion,
                      'durationMs': overview?.durationMs,
                    }),
                    style: code,
                  ),
                ],
              ),
              ListView(
                padding: const EdgeInsets.all(16),
                children: [
                  SelectableText(
                    const JsonEncoder.withIndent('  ').convert(
                      _projection.timelineEntries
                          .map(
                            (item) => {
                              'id': item.id,
                              'timestamp': item.timestamp.toIso8601String(),
                              'kind': item.kind,
                              'title': item.title,
                              'summary': item.summary,
                              'source': item.source.name,
                              'severity': item.severity.name,
                              'payloadJson': item.payloadJson,
                            },
                          )
                          .toList(growable: false),
                    ),
                    style: code,
                  ),
                ],
              ),
              ListView(
                padding: const EdgeInsets.all(16),
                children: _projection.contextSections
                    .map(
                      (section) => Padding(
                        padding: const EdgeInsets.only(bottom: 20),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              section.title,
                              style: theme.textTheme.titleSmall,
                            ),
                            const SizedBox(height: 6),
                            Text(
                              section.summary,
                              style: theme.textTheme.bodySmall,
                            ),
                            const SizedBox(height: 10),
                            _buildContextSectionBody(
                              theme: theme,
                              section: section,
                            ),
                          ],
                        ),
                      ),
                    )
                    .toList(growable: false),
              ),
              ModelCachePanel(
                projection: _projection.cachePanel,
                showCacheStrategy: true,
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildContextSectionBody({
    required ThemeData theme,
    required DebugTurnInspectorContextSection section,
  }) {
    final rawJson = section.rawJson;
    if (rawJson is Map<String, dynamic>) {
      if (section.id == 'runtime-stream') {
        return _buildRuntimePreviewSection(
          theme: theme,
          rawJson: rawJson,
        );
      }
      final messages = rawJson['messages'];
      if (messages is List) {
        return _buildMessagesSection(
          theme: theme,
          messages: messages,
        );
      }
    }

    if (rawJson != null) {
      return _buildStructuredValue(
        theme: theme,
        value: rawJson,
      );
    }

    return _buildDecodedTextBlock(
      theme: theme,
      text: section.rawText ?? 'null',
    );
  }

  Widget _buildRuntimePreviewSection({
    required ThemeData theme,
    required Map<String, dynamic> rawJson,
  }) {
    final messages = rawJson['messages'];
    final previewSummary = rawJson['previewSummary'];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (previewSummary != null) ...[
          _buildLabeledValue(
            theme: theme,
            label: 'previewSummary',
            value: previewSummary,
          ),
          const SizedBox(height: 10),
        ],
        if (messages is List)
          _buildLabeledValue(
            theme: theme,
            label: 'messages',
            value: messages,
          )
        else
          _buildStructuredValue(
            theme: theme,
            value: rawJson,
          ),
      ],
    );
  }

  Widget _buildMessagesSection({
    required ThemeData theme,
    required List<dynamic> messages,
  }) {
    if (messages.isEmpty) {
      return _buildDecodedTextBlock(
        theme: theme,
        text: '[]',
      );
    }

    return Column(
      children: List<Widget>.generate(messages.length, (index) {
        final message = messages[index];
        final item = message is Map ? message.cast<String, dynamic>() : null;
        final messageId = item?['id']?.toString() ?? 'message-$index';
        final role = item?['role']?.toString() ?? 'unknown';
        final status = item?['status']?.toString() ?? 'unknown';
        final timestamp = item?['timestamp']?.toString();
        final preview = _previewMultiline(
          _decodeEscapedText(item?['text']?.toString() ?? ''),
        );
        final title = 'Message ${index + 1}';
        final subtitleParts = <String>[role, status];
        if (timestamp != null && timestamp.isNotEmpty) {
          subtitleParts.add(timestamp);
        }
        final tileKey = '$messageId-$index';
        final isExpanded = _expandedMessageIds.contains(tileKey) || index == 0;

        return Container(
          margin:
              EdgeInsets.only(bottom: index == messages.length - 1 ? 0 : 12),
          decoration: BoxDecoration(
            color: theme.colorScheme.surfaceContainerHighest.withValues(
              alpha: 0.35,
            ),
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
              color: theme.colorScheme.outlineVariant.withValues(alpha: 0.5),
            ),
          ),
          child: ExpansionTile(
            key: PageStorageKey<String>('debug-message-$tileKey'),
            initiallyExpanded: isExpanded,
            onExpansionChanged: (expanded) {
              setState(() {
                if (expanded) {
                  _expandedMessageIds.add(tileKey);
                } else {
                  _expandedMessageIds.remove(tileKey);
                }
              });
            },
            tilePadding:
                const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
            childrenPadding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
            title: Text(
              title,
              style: theme.textTheme.titleSmall,
            ),
            subtitle: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const SizedBox(height: 4),
                Text(
                  subtitleParts.join(' · '),
                  style: theme.textTheme.labelSmall,
                ),
                if (preview.isNotEmpty) ...[
                  const SizedBox(height: 6),
                  Text(
                    preview,
                    maxLines: 3,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodySmall?.copyWith(height: 1.4),
                  ),
                ],
              ],
            ),
            children: [
              _buildMessageDetails(
                theme: theme,
                message: item ?? <String, dynamic>{'value': message},
              ),
            ],
          ),
        );
      }),
    );
  }

  Widget _buildMessageDetails({
    required ThemeData theme,
    required Map<String, dynamic> message,
  }) {
    final detailEntries = <MapEntry<String, dynamic>>[
      if (message['role'] != null) MapEntry('role', message['role']),
      if (message['status'] != null) MapEntry('status', message['status']),
      if (message['timestamp'] != null)
        MapEntry('timestamp', message['timestamp']),
      if (message['text'] != null) MapEntry('text', message['text']),
      if (message['reasoningContent'] != null)
        MapEntry('reasoningContent', message['reasoningContent']),
      if (message['payloadJson'] != null)
        MapEntry('payloadJson', message['payloadJson']),
      if (message['referenceJson'] != null)
        MapEntry('referenceJson', message['referenceJson']),
      ...message.entries.where(
        (entry) => !{
          'id',
          'role',
          'status',
          'timestamp',
          'text',
          'reasoningContent',
          'payloadJson',
          'referenceJson',
        }.contains(entry.key),
      ),
    ];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: detailEntries.map((entry) {
        return Padding(
          padding: const EdgeInsets.only(top: 8),
          child: _buildLabeledValue(
            theme: theme,
            label: entry.key,
            value: entry.value,
          ),
        );
      }).toList(growable: false),
    );
  }

  Widget _buildStructuredValue({
    required ThemeData theme,
    required Object? value,
    int depth = 0,
  }) {
    if (value is Map) {
      final entries = value.entries.toList(growable: false);
      if (entries.isEmpty) {
        return _buildDecodedTextBlock(theme: theme, text: '{}');
      }
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: entries.map((entry) {
          return Padding(
            padding: EdgeInsets.only(bottom: 10, left: depth * 12),
            child: _buildLabeledValue(
              theme: theme,
              label: entry.key.toString(),
              value: entry.value,
              depth: depth,
            ),
          );
        }).toList(growable: false),
      );
    }

    if (value is List) {
      if (value.isEmpty) {
        return _buildDecodedTextBlock(theme: theme, text: '[]');
      }
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: List<Widget>.generate(value.length, (index) {
          return Padding(
            padding: EdgeInsets.only(bottom: 10, left: depth * 12),
            child: _buildLabeledValue(
              theme: theme,
              label: '[$index]',
              value: value[index],
              depth: depth,
            ),
          );
        }),
      );
    }

    if (value is String) {
      return _buildDecodedTextBlock(
        theme: theme,
        text: value,
      );
    }

    return _buildDecodedTextBlock(
      theme: theme,
      text: value == null
          ? 'null'
          : const JsonEncoder.withIndent('  ').convert(value),
    );
  }

  Widget _buildLabeledValue({
    required ThemeData theme,
    required String label,
    required Object? value,
    int depth = 0,
  }) {
    final labelStyle = theme.textTheme.labelMedium?.copyWith(
      fontFamily: AppTypography.codeFontFamily,
      color: theme.colorScheme.primary,
    );

    if (value is Map || value is List) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label, style: labelStyle),
          const SizedBox(height: 6),
          _buildStructuredValue(
            theme: theme,
            value: value,
            depth: depth + 1,
          ),
        ],
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label, style: labelStyle),
        const SizedBox(height: 4),
        _buildDecodedTextBlock(
          theme: theme,
          text: value?.toString() ?? 'null',
        ),
      ],
    );
  }

  Widget _buildDecodedTextBlock({
    required ThemeData theme,
    required String text,
  }) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainerLowest,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Text(
        _decodeEscapedText(text),
        style: theme.textTheme.bodySmall?.copyWith(
          fontFamily: AppTypography.codeFontFamily,
          height: 1.5,
        ),
      ),
    );
  }

  String _decodeEscapedText(String value) {
    if (value.isEmpty) {
      return value;
    }

    final withUnicode = value.replaceAllMapped(
      RegExp(r'\\u([0-9a-fA-F]{4})'),
      (match) {
        final codePoint = int.tryParse(match.group(1)!, radix: 16);
        return codePoint == null
            ? match.group(0)!
            : String.fromCharCode(codePoint);
      },
    );

    return withUnicode
        .replaceAll(r'\r\n', '\n')
        .replaceAll(r'\n', '\n')
        .replaceAll(r'\r', '\r')
        .replaceAll(r'\t', '\t')
        .replaceAll(r'\"', '"')
        .replaceAll(r"\'", "'")
        .replaceAll(r'\\', '\\');
  }

  String _previewMultiline(String value) {
    final normalized =
        value.split('\n').map((line) => line.trimRight()).join('\n').trim();
    if (normalized.length <= 180) {
      return normalized;
    }
    return '${normalized.substring(0, 180)}...';
  }
}

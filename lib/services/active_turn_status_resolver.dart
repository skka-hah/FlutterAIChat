import 'package:ai_chat/models/artifact/application_authoring_progress.dart';
import 'package:ai_chat/models/artifact/artifact_type.dart';
import 'package:ai_chat/models/chat/active_turn_status_presentation.dart';
import 'package:ai_chat/models/chat/chat_timeline_projection.dart';
import 'package:ai_chat/models/chat/tool_presentation_event.dart';
import 'package:ai_chat/models/llm/streaming_message_event.dart';
import 'package:ai_chat/providers/chat_send_state_providers.dart';
import 'package:ai_chat/services/application/application_authoring_progress_parser.dart';
import 'package:ai_chat/services/artifact/runtime_artifact_preview_parser.dart';
import 'package:ai_chat/services/workspace/workspace_display_path.dart';
import 'package:ai_chat/tools/core/tool_display_names.dart';

/// Resolves one unified user-facing active status from timeline projection
/// facts and send-state fallbacks.
class ActiveTurnStatusResolver {
  const ActiveTurnStatusResolver();

  static const int _maxProgressParsers = 4;
  static final Map<String, ApplicationAuthoringProgressParser>
      _applicationProgressParsers =
      <String, ApplicationAuthoringProgressParser>{};

  static ApplicationAuthoringProgress _advanceApplicationProgress(
    String key,
    String rawArguments,
  ) {
    final parser = _applicationProgressParsers.remove(key) ??
        ApplicationAuthoringProgressParser();
    _applicationProgressParsers[key] = parser;
    while (_applicationProgressParsers.length > _maxProgressParsers) {
      _applicationProgressParsers.remove(_applicationProgressParsers.keys.first);
    }
    return parser.advance(rawArguments);
  }

  ActiveTurnStatusPresentation? resolve({
    required ChatTimelineProjection projection,
    required ChatSendState sendState,
  }) {
    final statusTextOverride = _normalizeOverride(sendState.statusText);
    final confirmation = projection.pendingToolConfirmation;
    if (confirmation != null) {
      final summary = displayToolPathReferences(
        confirmation.invocation.summary.trim(),
        confirmation.invocation.arguments,
      );
      return ActiveTurnStatusPresentation(
        phase: ActiveTurnStatusPhase.awaitingConfirmation,
        text: summary.isNotEmpty ? summary : '等待工具确认',
        turnId: _turnIdForMessageId(confirmation.message.id),
        sourceMessageId: confirmation.message.id,
        toolName: confirmation.invocation.toolName,
        sourceKind: ActiveTurnStatusSourceKind.confirmation,
        allowFloating: true,
      );
    }

    // A waiting turn can still contain prior tool results or preview data.
    switch (sendState.phase) {
      case ChatSendPhase.idle:
      case ChatSendPhase.queued:
      case ChatSendPhase.awaitingConfirmation:
        return _fallbackStatus(sendState.phase, statusTextOverride);
      case ChatSendPhase.preparing:
      case ChatSendPhase.executingTool:
      case ChatSendPhase.streamingResponse:
        break;
    }

    final events = projection.interruptedTurns.isEmpty
        ? projection.toolPresentationEvents
        : projection.toolPresentationEvents
            .where(
                (event) => !projection.interruptedTurns.contains(event.turnId))
            .toList(growable: false);
    final latestToolEvent = _latestToolEvent(events);
    final activeRunningEvents = _activeRunningEvents(
      events,
    );
    final latestActiveRunningEvent =
        activeRunningEvents.isEmpty ? null : activeRunningEvents.last;
    final hasLatestProposed =
        latestToolEvent?.phase == ToolPresentationEventPhase.proposed;
    if (latestActiveRunningEvent != null) {
      final name = latestActiveRunningEvent.toolName.trim();
      final sameTool =
          activeRunningEvents.every((event) => event.toolName.trim() == name);
      final runningText = sameTool ? _toolStatusText(name) : null;
      // Running events retain timeline order. Ignore old unfinished turns.
      final firstInTurn = activeRunningEvents.firstWhere(
        (event) => event.turnId == latestActiveRunningEvent.turnId,
      );
      return ActiveTurnStatusPresentation(
        phase: ActiveTurnStatusPhase.executingTool,
        text: statusTextOverride ?? runningText ?? '正在执行工具',
        turnId: latestActiveRunningEvent.turnId,
        startedAt: firstInTurn.timestamp,
        sourceMessageId: latestActiveRunningEvent.sourceMessageId,
        toolName: sameTool ? name : null,
        sourceKind: ActiveTurnStatusSourceKind.toolEvent,
        allowFloating: true,
      );
    }

    if (!projection.runtimePreviewState.isEmpty ||
        sendState.phase == ChatSendPhase.streamingResponse) {
      if (!projection.runtimePreviewState.isEmpty || sendState.isGenerating) {
        final message = projection.runtimePreviewState.messages.lastOrNull;
        final latest = message?.blocks.lastOrNull;
        final live =
            message?.isCompleted == false && latest?.isCompleted == false
                ? latest
                : null;
        final thinking = live?.blockType == StreamingContentBlockType.thinking;
        final application =
            live != null && RuntimeArtifactPreviewParser.isApplication(live);
        final artifact = live != null &&
                (application || RuntimeArtifactPreviewParser.isArtifact(live))
            ? live
            : null;
        final turnId = _turnIdForPreview(projection);
        final appProgress = application
            ? _advanceApplicationProgress(
                '$turnId:${live.contentBlockId}',
                live.text,
              )
            : null;
        return ActiveTurnStatusPresentation(
          phase: thinking
              ? ActiveTurnStatusPhase.thinking
              : ActiveTurnStatusPhase.streamingResponse,
          text: application
              ? '正在创建应用'
              : artifact != null
                  ? _artifactStatusText(projection, artifact.contentBlockId)
                  : thinking
                      ? '正在思考'
                      : '正在生成回复',
          toolName: artifact?.toolName?.trim(),
          startedAt: artifact?.createdAt,
          receivedCharacters: artifact?.text.length,
          lastProgressAt: artifact?.updatedAt,
          applicationProgress: appProgress,
          turnId: turnId,
          sourceKind: projection.runtimePreviewState.isEmpty
              ? ActiveTurnStatusSourceKind.sendPhaseFallback
              : ActiveTurnStatusSourceKind.runtimePreview,
          allowFloating: true,
        );
      }
    }

    final resultEvent = _latestEventForPhase(
      events,
      ToolPresentationEventPhase.result,
    );
    if (resultEvent != null ||
        (sendState.phase == ChatSendPhase.preparing && hasLatestProposed)) {
      final planningEvent = resultEvent ?? latestToolEvent;
      return ActiveTurnStatusPresentation(
        phase: ActiveTurnStatusPhase.planning,
        text: statusTextOverride ?? '正在规划下一步',
        turnId: planningEvent?.turnId ?? 'pending',
        sourceMessageId: planningEvent?.sourceMessageId,
        toolName: planningEvent?.toolName,
        sourceKind: ActiveTurnStatusSourceKind.toolEvent,
        allowFloating: true,
      );
    }

    return _fallbackStatus(sendState.phase, statusTextOverride);
  }

  ActiveTurnStatusPresentation? _fallbackStatus(
      ChatSendPhase phase, String? statusTextOverride) {
    switch (phase) {
      case ChatSendPhase.idle:
        return statusTextOverride == null
            ? null
            : ActiveTurnStatusPresentation(
                phase: ActiveTurnStatusPhase.idle,
                text: statusTextOverride,
                turnId: 'idle_override',
                sourceKind: ActiveTurnStatusSourceKind.sendPhaseFallback,
                allowFloating: true,
              );
      case ChatSendPhase.queued:
        return const ActiveTurnStatusPresentation(
          phase: ActiveTurnStatusPhase.queued,
          text: '等待执行额度',
          turnId: 'pending',
          sourceKind: ActiveTurnStatusSourceKind.sendPhaseFallback,
          allowFloating: true,
        );
      case ChatSendPhase.preparing:
        return ActiveTurnStatusPresentation(
          phase: ActiveTurnStatusPhase.planning,
          text: statusTextOverride ?? '正在请求模型',
          turnId: 'pending',
          sourceKind: ActiveTurnStatusSourceKind.sendPhaseFallback,
          allowFloating: true,
        );
      case ChatSendPhase.awaitingConfirmation:
        return ActiveTurnStatusPresentation(
          phase: ActiveTurnStatusPhase.awaitingConfirmation,
          text: statusTextOverride ?? '等待工具确认',
          turnId: 'pending',
          sourceKind: ActiveTurnStatusSourceKind.sendPhaseFallback,
          allowFloating: true,
        );
      case ChatSendPhase.executingTool:
        return ActiveTurnStatusPresentation(
          phase: ActiveTurnStatusPhase.executingTool,
          text: statusTextOverride ?? '正在执行工具',
          turnId: 'pending',
          sourceKind: ActiveTurnStatusSourceKind.sendPhaseFallback,
          allowFloating: true,
        );
      case ChatSendPhase.streamingResponse:
        return const ActiveTurnStatusPresentation(
          phase: ActiveTurnStatusPhase.streamingResponse,
          text: '正在生成回复',
          turnId: 'pending',
          sourceKind: ActiveTurnStatusSourceKind.sendPhaseFallback,
          allowFloating: true,
        );
    }
  }

  // Reuse the timeline's parsed type without decoding a growing source again.
  String _artifactStatusText(ChatTimelineProjection projection, String id) {
    final preview = projection.assistantBlocks.reversed
        .where((block) => block.id == id)
        .firstOrNull
        ?.artifactProjection;
    return switch (preview?.type) {
      ArtifactType.html => '正在生成页面',
      ArtifactType.svg => '正在绘制图形',
      null => '正在生成可视化',
    };
  }

  ToolPresentationEvent? _latestEventForPhase(
    List<ToolPresentationEvent> events,
    ToolPresentationEventPhase phase,
  ) {
    for (final event in events.reversed) {
      if (event.phase == phase) {
        return event;
      }
    }
    return null;
  }

  ToolPresentationEvent? _latestToolEvent(List<ToolPresentationEvent> events) {
    if (events.isEmpty) {
      return null;
    }
    return events.last;
  }

  List<ToolPresentationEvent> _activeRunningEvents(
    List<ToolPresentationEvent> events,
  ) {
    if (events.isEmpty) {
      return const <ToolPresentationEvent>[];
    }

    final pendingResultCountByKey = <String, int>{};
    final activeRunningEvents = <ToolPresentationEvent>[];

    for (final event in events.reversed) {
      if (event.phase == ToolPresentationEventPhase.result) {
        final key = _eventMatchKey(event);
        pendingResultCountByKey.update(key, (count) => count + 1,
            ifAbsent: () => 1);
        continue;
      }
      if (event.phase != ToolPresentationEventPhase.running) {
        continue;
      }

      final key = _eventMatchKey(event);
      final pendingCount = pendingResultCountByKey[key] ?? 0;
      if (pendingCount > 0) {
        pendingResultCountByKey[key] = pendingCount - 1;
        continue;
      }
      activeRunningEvents.add(event);
    }

    return activeRunningEvents.reversed.toList(growable: false);
  }

  String _eventMatchKey(ToolPresentationEvent event) {
    final providerCallId = event.providerCallId?.trim();
    if (providerCallId != null && providerCallId.isNotEmpty) {
      return 'provider:$providerCallId';
    }
    final stepId = event.stepId?.trim();
    if (stepId != null && stepId.isNotEmpty) {
      return 'step:$stepId';
    }
    return 'tool:${event.toolName.trim()}';
  }

  String? _normalizeOverride(String? text) {
    final normalized = text?.trim();
    if (normalized == null || normalized.isEmpty) {
      return null;
    }
    return normalized;
  }

  String? _toolStatusText(String toolName) {
    switch (toolName.trim()) {
      case 'web_search':
        return '正在联网搜索';
      case 'fetch_webpage':
        return '正在读取网页';
      case 'Read':
        return '正在读取文件';
      case 'LS':
        return '正在列出目录';
      case 'Grep':
        return '正在搜索文件内容';
      case 'Glob':
        return '正在查找文件';
      default:
        final displayName = resolveToolDisplayName(toolName);
        return displayName.trim().isEmpty ? null : '正在$displayName';
    }
  }

  String _turnIdForMessageId(int? messageId) {
    return messageId == null ? 'pending' : 'message_$messageId';
  }

  String _turnIdForPreview(ChatTimelineProjection projection) {
    final previewMessages = projection.runtimePreviewState.messages;
    if (previewMessages.isEmpty) {
      return 'pending';
    }
    return 'preview_${previewMessages.last.messageId}';
  }
}

import 'dart:async';

import 'package:ai_chat/models/artifact/artifact_type.dart';
import 'package:ai_chat/models/chat/active_turn_status_presentation.dart';
import 'package:ai_chat/models/chat/chat_timeline_projection.dart';
import 'package:ai_chat/models/chat/runtime_assistant_draft.dart';
import 'package:ai_chat/models/chat/runtime_streaming_preview_state.dart';
import 'package:ai_chat/models/chat_message.dart';
import 'package:ai_chat/models/session/context_window_snapshot.dart';
import 'package:ai_chat/models/debug/debug_test_case.dart';
import 'package:ai_chat/models/llm/llm_config.dart';
import 'package:ai_chat/models/llm/streaming_message_event.dart';
import 'package:ai_chat/models/tool/tool_invocation.dart';
import 'package:ai_chat/controllers/voice_input_controller.dart';
import 'package:ai_chat/providers/chat_collection_providers.dart';
import 'package:ai_chat/providers/conversation_files_provider.dart';
import 'package:ai_chat/providers/composer_draft_providers.dart';
import 'package:ai_chat/providers/chat_dependency_providers.dart';
import 'package:ai_chat/providers/chat_send_state_providers.dart';
import 'package:ai_chat/services/application/application_lifecycle.dart';
import 'package:ai_chat/services/chat_service.dart';
import 'package:ai_chat/services/chat_timeline_projection_service.dart';
import 'package:ai_chat/services/artifact/runtime_artifact_preview_parser.dart';
import 'package:ai_chat/services/debug_test_case_loader.dart';
import 'package:ai_chat/services/latest_message_running_status_resolver.dart';
import 'package:ai_chat/services/runtime_streaming_preview_projector.dart';
import 'package:ai_chat/services/turn_projection_dispatcher.dart';
import 'package:ai_chat/providers/streaming_trace_providers.dart';
import 'package:ai_chat/models/debug/streaming_trace_snapshot.dart';
import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

export 'composer_draft_providers.dart';

// 加载更多状态提供者
final isLoadingMoreProvider = StateProvider<bool>((ref) => false);

// 是否有更多消息提供者
final hasMoreMessagesProvider = StateProvider<bool>((ref) => true);

/// One navigation request. A fresh object also distinguishes repeated jumps
/// to the same message from an outstanding async lookup.
class ChatHistoryTarget {
  const ChatHistoryTarget(this.groupId, this.messageId,
      {required this.restoring, this.ready = false});

  /// Session that owns the persisted message.
  final int groupId;

  /// Stable message identity, independent of timeline row indices.
  final int messageId;

  /// Restorations do not call attention to the row.
  final bool restoring;

  /// The page containing the requested row is available for layout.
  final bool ready;
}

/// Cleared by the timeline when the requested row has been positioned.
final chatHistoryTargetProvider =
    StateProvider<ChatHistoryTarget?>((ref) => null);

/// A recovery action opens the same top picker as tapping the current model.
/// Only the visible conversation observes its own request.
final modelPickerRequestProvider =
    StateProvider.autoDispose.family<int, int?>((ref, groupId) => 0);

// 初始化状态提供者
final isInitializingProvider = StateProvider<bool>((ref) => true);

// 控制器提供者
final scrollControllerProvider = Provider<ScrollController>((ref) {
  final controller = ScrollController();
  ref.onDispose(() => controller.dispose());
  return controller;
});

/// One-shot navigation signal observed only by the mounted timeline.
final scrollToLatestRequestProvider =
    StateProvider.autoDispose<int>((ref) => 0);

/// Measured height of the bottom overlay host that sits above the timeline.
/// The message list consumes this to keep the latest content clear of the
/// floating composer and any stacked bottom affordances.
final chatBottomOverlayHeightProvider = StateProvider<double>((ref) => 0);

/// Extra bottom inset temporarily injected into the timeline so a freshly sent
/// user message can pin beneath the header before later content growth shrinks
/// the gap back down to the stable minimum safe distance.
final chatMessageListExtraBottomInsetProvider =
    StateProvider<double>((ref) => 0);

/// Stable key of the freshly inserted user row that should be pinned beneath
/// the header exactly once when it becomes renderable.
final pendingPinnedUserMessageStableKeyProvider =
    StateProvider<String?>((ref) => null);

// 焦点提供者
final focusNodeProvider = Provider<FocusNode>((ref) {
  final focusNode = FocusNode();
  ref.onDispose(() => focusNode.dispose());
  return focusNode;
});

final voiceInputControllerProvider = Provider<VoiceInputController?>((ref) {
  final speechInputConfig = ref.watch(speechInputConfigProvider).valueOrNull;
  final speechToTextService = ref.watch(speechToTextServiceProvider);
  final audioCaptureService = ref.watch(audioCaptureServiceProvider);
  if (speechInputConfig == null ||
      speechToTextService == null ||
      audioCaptureService == null) {
    return null;
  }

  final draft = ref.watch(activeComposerDraftProvider);
  final controller = VoiceInputController(
    textController: ref.watch(textControllerProvider),
    speechInputConfig: speechInputConfig,
    speechToTextService: speechToTextService,
    audioCaptureService: audioCaptureService,
  );
  ref.onDispose(() {
    final original = controller.inputBeforeRecording;
    if (original != null) {
      final preview = controller.textController.text;
      // Finish detaching the old field before its listeners see the rollback.
      scheduleMicrotask(() => draft.discardSpeech(original, preview));
    }
    controller.dispose();
    unawaited(controller.close(closeServices: false));
  });
  return controller;
});

final debugTestCaseLoaderProvider = Provider<DebugTestCaseLoader>((ref) {
  return AssetDebugTestCaseLoader();
});

final debugTestCaseLibraryProvider =
    FutureProvider<DebugTestCaseLibrary>((ref) {
  return ref.watch(debugTestCaseLoaderProvider).load();
});

final enabledDebugTestCasesProvider = Provider<List<DebugTestCase>>((ref) {
  return ref.watch(debugTestCaseLibraryProvider).maybeWhen(
        data: (library) => library.allCases,
        orElse: () => const <DebugTestCase>[],
      );
});

final featuredDebugTestCasesProvider = Provider<List<DebugTestCase>>((ref) {
  return ref.watch(debugTestCaseLibraryProvider).maybeWhen(
        data: (library) => library.featuredCases,
        orElse: () => const <DebugTestCase>[],
      );
});

/// The saved conversation and its already resolved, credential-free model.
typedef ContextWindowInspection = ({int groupId, LLMConfig? runtimeConfig});

/// The details route is the only subscriber. Updates stay bound to its owner.
final contextWindowSnapshotProvider = FutureProvider.autoDispose
    .family<ContextWindowSnapshot?, ContextWindowInspection>(
        (ref, inspection) async {
  final groupId = ref.watch(currentGroupProvider.select(
    (group) => group?.isLocal == true ? group?.id : null,
  ));
  if (groupId != inspection.groupId) return null;
  // A detail opened before the first saved turn must refresh when it appears.
  ref.watch(messagesProvider);
  final config = ChatConfig(
    systemPrompt: '',
    userSystemPrompt: ref.watch(systemPromptProvider) ?? '',
    runtimeConfigOverride: inspection.runtimeConfig,
  );
  return ref
      .watch(sessionContextInspectorServiceProvider)
      .buildLatestWindowSnapshotForGroup(
        groupId: inspection.groupId,
        config: config,
      );
});

// 流订阅提供者
final streamSubscriptionProvider =
    StateProvider<StreamSubscription?>((ref) => null);

/// Async cancellation hook for the currently running send transaction.
final activeSendCancellationProvider =
    StateProvider<Future<void> Function()?>((ref) => null);

/// Runtime-only assistant draft that belongs to the active turn/stage.
final runtimeAssistantDraftProvider = Provider<RuntimeAssistantDraft?>((ref) {
  return ref.watch(runtimeAssistantDraftForGroupProvider(
      ref.watch(currentGroupProvider)?.id));
});

/// A reasoning draft follows its conversation while selection changes.
final runtimeAssistantDraftForGroupProvider =
    StateProvider.family<RuntimeAssistantDraft?, int?>((ref, groupId) => null);

/// Runtime-only structured preview state used by projection/UI consumers.
final runtimeStreamingPreviewForGroupProvider = StateNotifierProvider.family<
    RuntimeStreamingPreviewController,
    RuntimeStreamingPreviewState,
    int?>((ref, groupId) {
  return RuntimeStreamingPreviewController(ref, groupId: groupId);
});

final runtimeStreamingPreviewStateProvider =
    Provider<RuntimeStreamingPreviewState>((ref) {
  return ref.watch(runtimeStreamingPreviewForGroupProvider(
      ref.watch(currentGroupProvider)?.id));
});

final selectedRuntimeStreamingPreviewNotifierProvider =
    Provider<RuntimeStreamingPreviewController>((ref) {
  return ref.watch(runtimeStreamingPreviewForGroupProvider(
          ref.watch(currentGroupProvider)?.id)
      .notifier);
});

/// Shared serialized commit pipeline for runtime preview and truth events.
final turnProjectionDispatcherProvider =
    Provider.family<TurnProjectionDispatcher, int?>((ref, groupId) {
  return TurnProjectionDispatcher(ref, groupId);
});

/// Pair of the message that currently owns the confirmation step and the
/// parsed invocation payload used by the bottom confirmation bar.
class PendingToolConfirmation {
  const PendingToolConfirmation({
    required this.message,
    required this.invocation,
  });

  final ChatMessage message;
  final ToolInvocation invocation;
}

// Select only what can change a timeline row. The raw preview still receives
// every event, including source bytes needed by the inspector. Unchanged
// blocks keep their identity when the streaming projector appends a delta.
class _TimelinePreview {
  _TimelinePreview(this.state) {
    const parser = RuntimeArtifactPreviewParser();
    for (final message in state.messages) {
      _visible.add((
        message.messageId,
        message.createdAt,
        message.responseId,
        message.streamTraceId,
        message.streamTurnId,
        message.isCompleted,
      ));
      for (final block in message.blocks) {
        if (RuntimeArtifactPreviewParser.isApplication(block)) {
          // The application has no inline source. Only its lifecycle changes
          // the status row, even when a long script arrives one token at a time.
          _visible.add((
            block.contentBlockId,
            block.toolUseId,
            block.createdAt,
            block.isCompleted
          ));
          continue;
        }
        final preview = block.isCompleted
            ? null
            : parser.parse(
                message: message,
                block: block,
                turnId: message.streamTurnId ?? message.messageId,
                includePartialHtml: false,
              );
        if (preview != null && preview.type == ArtifactType.html) {
          // A backend can replace a snapshot with different markup of the
          // same length. Compare the drawable prefix, excluding script tails.
          final end =
              RuntimeArtifactPreviewParser.htmlPreviewBoundary(block.text);
          _visible.add((
            preview.entryId,
            preview.artifactId,
            preview.providerCallId,
            preview.createdAt,
            preview.title,
            end < 0 ? '' : block.text.substring(0, end),
          ));
        } else {
          _visible.add(block);
        }
      }
    }
  }

  final RuntimeStreamingPreviewState state;
  final _visible = <Object>[];

  @override
  bool operator ==(Object other) =>
      other is _TimelinePreview && listEquals(_visible, other._visible);

  @override
  int get hashCode => Object.hashAll(_visible);
}

// A message edit publishes a fresh list even when an individual message
// object is reused. Preview-only updates should never re-read that history.
final _timelineHistoryProvider = Provider<ProjectTimeline>((ref) {
  final (groupId, isLocal) = ref.watch(
    currentGroupProvider.select((group) => (group?.id, group?.isLocal == true)),
  );
  final messages = ref.watch(messagesProvider);
  final lifecycle =
      groupId == null || !messages.any(ApplicationLifecycle.affectsApplications)
          ? null
          : ref.watch(applicationLifecycleProvider(groupId)).valueOrNull;
  return ref.watch(chatTimelineProjectionServiceProvider).prepareHistory(
        groupId: groupId,
        allowAnswerMedia: isLocal,
        applicationLifecycle: lifecycle,
        messages: messages,
      );
});

/// Single projection snapshot used by timeline widgets and waiting-state
/// providers so they consume one consistent derived view.
final chatTimelineProjectionProvider = Provider<ChatTimelineProjection>((ref) {
  final project = ref.watch(_timelineHistoryProvider);
  final runtimeDraft = ref.watch(runtimeAssistantDraftProvider);
  final runtimePreviewState = ref
      .watch(
        runtimeStreamingPreviewStateProvider.select(_TimelinePreview.new),
      )
      .state;
  return project(
    runtimeDraft: runtimeDraft,
    runtimePreviewState: runtimePreviewState,
  );
});

/// A detached historical page has no live preview. Keep the real latest
/// projection available for confirmations, active status and background work.
final visibleTimelineProjectionProvider =
    Provider.autoDispose<ChatTimelineProjection>((ref) {
  final window = ref.watch(readingWindowProvider);
  if (window == null) return ref.watch(chatTimelineProjectionProvider);
  final (groupId, isLocal) = ref.watch(
    currentGroupProvider.select((group) => (group?.id, group?.isLocal == true)),
  );
  final lifecycle = groupId == null ||
          !window.messages.any(ApplicationLifecycle.affectsApplications)
      ? null
      : ref.watch(applicationLifecycleProvider(groupId)).valueOrNull;
  return ref.watch(savedTimelineServiceProvider).build(
        groupId: groupId,
        allowAnswerMedia: isLocal,
        applicationLifecycle: lifecycle,
        messages: window.messages,
      );
});

/// Latest unresolved question for the independent decision panel.
final activeAskUserQuestionMessageProvider = Provider<ChatMessage?>((ref) {
  return ref.watch(chatTimelineProjectionProvider
      .select((projection) => projection.activeAskUserQuestionMessage));
});

/// Live authorization request for the same panel, independent of history paging.
final activePendingToolConfirmationProvider =
    Provider<PendingToolConfirmation?>((ref) {
  final projected = ref.watch(chatTimelineProjectionProvider
      .select((projection) => projection.pendingToolConfirmation));
  if (projected == null) {
    return null;
  }
  return PendingToolConfirmation(
    message: projected.message,
    invocation: projected.invocation,
  );
});

/// Shared latest-running-tail projection so page-level overlay logic and
/// timeline rows observe the same running-status truth.
final latestMessageRunningStatusProvider =
    Provider<LatestMessageRunningStatusPresentation?>((ref) {
  final messages = ref.watch(messagesProvider);
  final sendState = ref.watch(chatSendStateProvider);
  return ref.read(latestMessageRunningStatusResolverProvider).resolve(
        messages: [...messages]..sort(compareChatMessagesForTimeline),
        sendPhase: sendState.phase,
        statusTextOverride: sendState.statusText,
      );
});

/// Returns the unified active turn status derived from formal projection facts
/// plus send-state fallbacks.
final activeTurnStatusPresentationProvider =
    Provider<ActiveTurnStatusPresentation?>((ref) {
  final projection = ref.watch(chatTimelineProjectionProvider);
  final sendState = ref.watch(chatSendStateProvider);
  return ref
      .watch(activeTurnStatusResolverProvider)
      .resolve(projection: projection, sendState: sendState);
});

/// Viewport-driven state for deciding whether the active inline status should
/// move into the floating host above the composer.
class ActiveTurnStatusFloatingState {
  const ActiveTurnStatusFloatingState({
    this.turnId,
    required this.isFloating,
    this.isInVisibilityGrace = false,
  });

  /// Turn identity of the inline status anchor that produced this state.
  final String? turnId;

  /// Whether the current active status should render in the floating host.
  final bool isFloating;

  /// Whether the floating host should stay mounted during a short
  /// near-threshold viewport handoff.
  final bool isInVisibilityGrace;
}

final activeTurnStatusFloatingStateProvider =
    StateProvider<ActiveTurnStatusFloatingState>((ref) {
  return const ActiveTurnStatusFloatingState(
    turnId: null,
    isFloating: false,
  );
});

/// Page-level visibility switch for the scroll-to-latest affordance when the
/// timeline is no longer anchored to the newest content.
final scrollToBottomButtonVisibleProvider = StateProvider<bool>((ref) => false);

/// Page-level visibility switch for the floating active status host.
final activeTurnStatusFloatingVisibilityProvider = Provider<bool>((ref) {
  final status = ref.watch(activeTurnStatusPresentationProvider);
  final floatingState = ref.watch(activeTurnStatusFloatingStateProvider);
  if (status == null || !status.allowFloating) {
    return false;
  }
  // Keep the floating host stable while a new active status is taking over.
  // Without this handoff tolerance, a fast status turnId swap can briefly
  // evaluate to false before the next viewport sync updates the anchor state,
  // which produces a visible disappear/reappear flash above the composer.
  return floatingState.isFloating || floatingState.isInVisibilityGrace;
});

class RuntimeStreamingPreviewController
    extends StateNotifier<RuntimeStreamingPreviewState> {
  RuntimeStreamingPreviewController(this._ref, {this.groupId})
      : _projector = RuntimeStreamingPreviewProjector(
          onEventConsumed: (message, event, timestamp) {
            final traceId = message.streamTraceId?.trim();
            final turnId = message.streamTurnId?.trim();
            if (traceId == null ||
                traceId.isEmpty ||
                turnId == null ||
                turnId.isEmpty) {
              return;
            }
            _ref
                .read(streamingTraceRecorderForGroupProvider(groupId).notifier)
                .recordStage(
              traceId: traceId,
              turnId: turnId,
              stage: StreamingTraceStage.previewEventConsumed,
              timestamp: timestamp,
              details: {
                'messageId': event.messageId,
                'eventType': event.runtimeType.toString(),
              },
            );
          },
        ),
        super(const RuntimeStreamingPreviewState());

  /// Coalesce preview state mutations to ~30Hz so the downstream Markdown
  /// re-parse cost stays well under one 16ms frame budget per delta burst.
  /// Mirrors the truth-side cadence used by `AssistantStreamOutputBuffer`.
  static const Duration _minPublishInterval = Duration(milliseconds: 33);

  final Ref _ref;
  final int? groupId;
  final RuntimeStreamingPreviewProjector _projector;
  Timer? _flushTimer;
  DateTime? _lastPublishedAt;
  int _pendingPublishedEventCount = 0;

  void publish(StreamingMessageEvent event) {
    if (!mounted) {
      return;
    }

    final now = DateTime.now();
    _recordToolUseTraceStage(event, now: now);
    _projector.consume(event, now: now);
    _pendingPublishedEventCount += 1;
    final lastPublishedAt = _lastPublishedAt;
    if (lastPublishedAt == null ||
        now.difference(lastPublishedAt) >= _minPublishInterval) {
      _publishState(now);
      return;
    }

    _flushTimer ??= Timer(
      _minPublishInterval - now.difference(lastPublishedAt),
      () => _publishState(DateTime.now()),
    );
  }

  void _recordToolUseTraceStage(
    StreamingMessageEvent event, {
    required DateTime now,
  }) {
    final traceId = _readRuntimeMetadataValue(
      event.runtimeMetadata,
      key: 'streamTraceId',
    );
    final turnId = _readRuntimeMetadataValue(
      event.runtimeMetadata,
      key: 'streamTurnId',
    );
    if (traceId == null ||
        traceId.isEmpty ||
        turnId == null ||
        turnId.isEmpty) {
      return;
    }

    final recorder =
        _ref.read(streamingTraceRecorderForGroupProvider(groupId).notifier);
    if (event is StreamingContentBlockStartEvent &&
        event.blockType == StreamingContentBlockType.toolUse) {
      final toolName = event.toolName?.trim();
      if (toolName == null || toolName.isEmpty) {
        return;
      }
      recorder.recordStage(
        traceId: traceId,
        turnId: turnId,
        stage: StreamingTraceStage.toolCallStreamStarted,
        timestamp: now,
        details: {
          'messageId': event.messageId,
          'contentBlockId': event.contentBlockId,
          'toolName': toolName,
        },
      );
      return;
    }

    if (event is! StreamingContentBlockStopEvent) {
      return;
    }

    final currentState = _projector.currentState();
    final message = currentState.messages
        .where((candidate) => candidate.messageId == event.messageId)
        .lastOrNull;
    final block = message?.blocks
        .where((candidate) => candidate.contentBlockId == event.contentBlockId)
        .lastOrNull;
    final toolName = block?.toolName?.trim();
    if (block == null ||
        block.blockType != StreamingContentBlockType.toolUse ||
        toolName == null ||
        toolName.isEmpty) {
      return;
    }
    recorder.recordStage(
      traceId: traceId,
      turnId: turnId,
      stage: StreamingTraceStage.toolCallStreamCompleted,
      timestamp: now,
      details: {
        'messageId': event.messageId,
        'contentBlockId': event.contentBlockId,
        'toolName': toolName,
      },
    );
  }

  String? _readRuntimeMetadataValue(
    Map<String, dynamic>? metadata, {
    required String key,
  }) {
    final value = metadata?[key];
    if (value is! String) {
      return null;
    }
    final trimmed = value.trim();
    return trimmed.isEmpty ? null : trimmed;
  }

  void clear() {
    _flushTimer?.cancel();
    _flushTimer = null;
    _pendingPublishedEventCount = 0;
    _lastPublishedAt = null;
    _projector.clear();
    if (mounted && !state.isEmpty) {
      state = const RuntimeStreamingPreviewState();
    }
  }

  /// Replace the session preview with a backend-projected preview snapshot.
  void replaceSnapshot(RuntimeStreamingPreviewState preview) {
    _flushTimer?.cancel();
    _flushTimer = null;
    _pendingPublishedEventCount = 0;
    _lastPublishedAt = DateTime.now();
    _projector.clear();
    if (!mounted) return;
    state = preview;
  }

  void removeMessage(String messageId) {
    _flushTimer?.cancel();
    _flushTimer = null;
    _projector.removeMessage(messageId);
    _pendingPublishedEventCount = 0;
    _lastPublishedAt = DateTime.now();
    if (!mounted) {
      return;
    }
    final newState = _projector.currentState();
    if (identical(state, newState)) {
      return;
    }
    state = newState;
  }

  void _publishState(DateTime now) {
    _flushTimer?.cancel();
    _flushTimer = null;
    if (!mounted || _pendingPublishedEventCount == 0) {
      return;
    }
    _lastPublishedAt = now;
    final newState = _projector.currentState();
    final eventCount = _pendingPublishedEventCount;
    _pendingPublishedEventCount = 0;

    state = newState;

    final tracedMessage = newState.messages
        .where(
          (message) =>
              (message.streamTraceId ?? '').trim().isNotEmpty &&
              (message.streamTurnId ?? '').trim().isNotEmpty,
        )
        .lastOrNull;
    final traceId = tracedMessage?.streamTraceId?.trim();
    final turnId = tracedMessage?.streamTurnId?.trim();
    if (traceId != null &&
        traceId.isNotEmpty &&
        turnId != null &&
        turnId.isNotEmpty) {
      _ref
          .read(streamingTraceRecorderForGroupProvider(groupId).notifier)
          .recordStage(
        traceId: traceId,
        turnId: turnId,
        stage: StreamingTraceStage.previewStateCommitted,
        timestamp: now,
        details: {
          'eventCount': eventCount,
          'messageCount': newState.messages.length,
          'totalBlocks': newState.messages.fold<int>(
            0,
            (sum, msg) => sum + msg.blocks.length,
          ),
        },
      );
    }
  }

  @override
  void dispose() {
    _flushTimer?.cancel();
    _flushTimer = null;
    _pendingPublishedEventCount = 0;
    super.dispose();
  }
}

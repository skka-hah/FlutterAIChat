import 'package:ai_chat/models/chat/runtime_streaming_preview_state.dart';
import 'package:ai_chat/models/llm/streaming_message_event.dart';

/// Folds streaming preview events into one runtime-only read model.
class RuntimeStreamingPreviewProjector {
  RuntimeStreamingPreviewProjector({
    RuntimeStreamingPreviewState initialState =
        const RuntimeStreamingPreviewState(),
    void Function(
      RuntimeStreamingPreviewMessage message,
      StreamingMessageEvent event,
      DateTime timestamp,
    )? onEventConsumed,
  })  : _state = initialState,
        _onEventConsumed = onEventConsumed {
    for (final message in initialState.messages) {
      final draft = _PreviewMessageDraft.fromSnapshot(message);
      _messageDrafts.add(draft);
      _messageDraftsById[draft.messageId] = draft;
    }
  }

  RuntimeStreamingPreviewState _state;
  bool _dirty = false;
  final List<_PreviewMessageDraft> _messageDrafts = <_PreviewMessageDraft>[];
  final Map<String, _PreviewMessageDraft> _messageDraftsById =
      <String, _PreviewMessageDraft>{};
  final void Function(
    RuntimeStreamingPreviewMessage message,
    StreamingMessageEvent event,
    DateTime timestamp,
  )? _onEventConsumed;

  RuntimeStreamingPreviewState currentState() {
    if (!_dirty) {
      return _state;
    }
    _dirty = false;
    _state = RuntimeStreamingPreviewState(
      messages: _messageDrafts
          .map((draft) => draft.toSnapshot())
          .toList(growable: false),
    );
    return _state;
  }

  void clear() {
    _messageDrafts.clear();
    _messageDraftsById.clear();
    _dirty = false;
    _state = const RuntimeStreamingPreviewState();
  }

  void removeMessage(String messageId) {
    final removed = _messageDraftsById.remove(messageId);
    if (removed == null) {
      return;
    }
    _messageDrafts.remove(removed);
    _dirty = true;
  }

  void consume(
    StreamingMessageEvent event, {
    DateTime? now,
  }) {
    final timestamp = now ?? DateTime.now();
    final responseId = _resolvePreviewResponseId(event);
    final traceId = _readRuntimeMetadataValue(
      event.runtimeMetadata,
      key: 'streamTraceId',
    );
    final turnId = _readRuntimeMetadataValue(
      event.runtimeMetadata,
      key: 'streamTurnId',
    );
    if (event is StreamingMessageStartEvent) {
      final draft = _ensureMessageDraft(event.messageId, timestamp);
      draft.updateMetadata(
        updatedAt: timestamp,
        responseId: responseId,
        streamTraceId: traceId,
        streamTurnId: turnId,
        isCompleted: false,
      );
      _dirty = true;
      _emitConsumedEvent(
        draft: draft,
        event: event,
        timestamp: timestamp,
      );
      return;
    }
    if (event is StreamingMessageStopEvent) {
      final draft = _ensureMessageDraft(event.messageId, timestamp);
      draft.updateMetadata(
        updatedAt: timestamp,
        responseId: responseId,
        streamTraceId: traceId,
        streamTurnId: turnId,
        isCompleted: true,
      );
      _dirty = true;
      _emitConsumedEvent(
        draft: draft,
        event: event,
        timestamp: timestamp,
      );
      return;
    }
    if (event is StreamingContentBlockStartEvent) {
      final draft = _ensureMessageDraft(event.messageId, timestamp);
      final existing = draft.blocksById[event.contentBlockId];
      if (existing == null) {
        final block = _PreviewBlockDraft(
          contentBlockId: event.contentBlockId,
          blockType: event.blockType,
          createdAt: timestamp,
          updatedAt: timestamp,
          isCompleted: false,
          toolUseId: event.toolUseId,
          toolName: event.toolName,
        );
        draft.blocks.add(block);
        draft.blocksById[block.contentBlockId] = block;
      } else {
        existing.blockType = event.blockType;
        existing.isCompleted = false;
        if (event.toolUseId != null) {
          existing.toolUseId = event.toolUseId;
        }
        if (event.toolName != null) {
          existing.toolName = event.toolName;
        }
        existing.invalidate();
      }
      draft.updateMetadata(
        updatedAt: timestamp,
        responseId: responseId,
        streamTraceId: traceId,
        streamTurnId: turnId,
        isCompleted: false,
      );
      _dirty = true;
      _emitConsumedEvent(
        draft: draft,
        event: event,
        timestamp: timestamp,
      );
      return;
    }
    if (event is StreamingContentBlockDeltaEvent) {
      final draft = _ensureMessageDraft(event.messageId, timestamp);
      if (event.deltaType == StreamingContentDeltaType.signature) {
        draft.updateMetadata(
          updatedAt: timestamp,
          responseId: responseId,
          streamTraceId: traceId,
          streamTurnId: turnId,
          isCompleted: false,
        );
        _dirty = true;
        _emitConsumedEvent(
          draft: draft,
          event: event,
          timestamp: timestamp,
        );
        return;
      }
      var block = draft.blocksById[event.contentBlockId];
      if (block == null) {
        block = _PreviewBlockDraft(
          contentBlockId: event.contentBlockId,
          blockType: _inferBlockType(event.deltaType),
          createdAt: timestamp,
          updatedAt: timestamp,
        );
        draft.blocks.add(block);
        draft.blocksById[block.contentBlockId] = block;
      }
      if (event.advancesContent) {
        block.updatedAt = timestamp;
      }
      block.isCompleted = false;
      block.appendText(event.value);
      draft.updateMetadata(
        updatedAt: timestamp,
        responseId: responseId,
        streamTraceId: traceId,
        streamTurnId: turnId,
        isCompleted: false,
      );
      _dirty = true;
      _emitConsumedEvent(
        draft: draft,
        event: event,
        timestamp: timestamp,
      );
      return;
    }
    if (event is StreamingContentBlockStopEvent) {
      final draft = _ensureMessageDraft(event.messageId, timestamp);
      final existing = draft.blocksById[event.contentBlockId];
      if (existing == null) {
        final block = _PreviewBlockDraft(
          contentBlockId: event.contentBlockId,
          blockType: StreamingContentBlockType.text,
          createdAt: timestamp,
          updatedAt: timestamp,
          isCompleted: true,
        );
        draft.blocks.add(block);
        draft.blocksById[block.contentBlockId] = block;
      } else {
        existing.updatedAt = timestamp;
        existing.isCompleted = true;
        existing.invalidate();
      }
      draft.updateMetadata(
        updatedAt: timestamp,
        responseId: responseId,
        streamTraceId: traceId,
        streamTurnId: turnId,
      );
      _dirty = true;
      _emitConsumedEvent(
        draft: draft,
        event: event,
        timestamp: timestamp,
      );
    }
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

  StreamingContentBlockType _inferBlockType(
    StreamingContentDeltaType deltaType,
  ) {
    switch (deltaType) {
      case StreamingContentDeltaType.text:
        return StreamingContentBlockType.text;
      case StreamingContentDeltaType.thinking:
      case StreamingContentDeltaType.signature:
        return StreamingContentBlockType.thinking;
      case StreamingContentDeltaType.inputJson:
        return StreamingContentBlockType.toolUse;
    }
  }

  String? _readProviderResponseId(StreamingMessageEvent event) {
    final value = event.providerMetadata?['response_id'] ??
        event.providerMetadata?['message_id'] ??
        event.providerMetadata?['id'];
    if (value is! String) {
      return null;
    }
    final trimmed = value.trim();
    return trimmed.isEmpty ? null : trimmed;
  }

  String? _resolvePreviewResponseId(StreamingMessageEvent event) {
    final providerResponseId = _readProviderResponseId(event);
    if (providerResponseId != null && providerResponseId.isNotEmpty) {
      return providerResponseId;
    }
    final messageId = event.messageId.trim();
    return messageId.isEmpty ? null : messageId;
  }

  _PreviewMessageDraft _ensureMessageDraft(
    String messageId,
    DateTime timestamp,
  ) {
    final existing = _messageDraftsById[messageId];
    if (existing != null) {
      return existing;
    }
    final created = _PreviewMessageDraft(
      messageId: messageId,
      createdAt: timestamp,
      updatedAt: timestamp,
    );
    _messageDrafts.add(created);
    _messageDraftsById[messageId] = created;
    return created;
  }

  void _emitConsumedEvent({
    required _PreviewMessageDraft draft,
    required StreamingMessageEvent event,
    required DateTime timestamp,
  }) {
    final callback = _onEventConsumed;
    if (callback == null) {
      return;
    }
    callback(draft.toSnapshot(), event, timestamp);
  }
}

class _PreviewMessageDraft {
  _PreviewMessageDraft({
    required this.messageId,
    required this.createdAt,
    required this.updatedAt,
    this.responseId,
    this.streamTraceId,
    this.streamTurnId,
    this.isCompleted = false,
  });

  factory _PreviewMessageDraft.fromSnapshot(
    RuntimeStreamingPreviewMessage snapshot,
  ) {
    final draft = _PreviewMessageDraft(
      messageId: snapshot.messageId,
      createdAt: snapshot.createdAt,
      updatedAt: snapshot.updatedAt,
      responseId: snapshot.responseId,
      streamTraceId: snapshot.streamTraceId,
      streamTurnId: snapshot.streamTurnId,
      isCompleted: snapshot.isCompleted,
    );
    for (final block in snapshot.blocks) {
      final blockDraft = _PreviewBlockDraft.fromSnapshot(block);
      draft.blocks.add(blockDraft);
      draft.blocksById[blockDraft.contentBlockId] = blockDraft;
    }
    draft._cachedSnapshot = snapshot;
    return draft;
  }

  final String messageId;
  final DateTime createdAt;
  DateTime updatedAt;
  String? responseId;
  String? streamTraceId;
  String? streamTurnId;
  bool isCompleted;
  final List<_PreviewBlockDraft> blocks = <_PreviewBlockDraft>[];
  final Map<String, _PreviewBlockDraft> blocksById =
      <String, _PreviewBlockDraft>{};
  RuntimeStreamingPreviewMessage? _cachedSnapshot;

  void updateMetadata({
    required DateTime updatedAt,
    String? responseId,
    String? streamTraceId,
    String? streamTurnId,
    bool? isCompleted,
  }) {
    this.updatedAt = updatedAt;
    if (responseId != null) {
      this.responseId = responseId;
    }
    if (streamTraceId != null) {
      this.streamTraceId = streamTraceId;
    }
    if (streamTurnId != null) {
      this.streamTurnId = streamTurnId;
    }
    if (isCompleted != null) {
      this.isCompleted = isCompleted;
    }
    _cachedSnapshot = null;
  }

  RuntimeStreamingPreviewMessage toSnapshot() {
    final cached = _cachedSnapshot;
    if (cached != null) {
      return cached;
    }
    final snapshot = RuntimeStreamingPreviewMessage(
      messageId: messageId,
      createdAt: createdAt,
      updatedAt: updatedAt,
      responseId: responseId,
      streamTraceId: streamTraceId,
      streamTurnId: streamTurnId,
      isCompleted: isCompleted,
      blocks: blocks.map((block) => block.toSnapshot()).toList(growable: false),
    );
    _cachedSnapshot = snapshot;
    return snapshot;
  }
}

class _PreviewBlockDraft {
  _PreviewBlockDraft({
    required this.contentBlockId,
    required this.blockType,
    required this.createdAt,
    required this.updatedAt,
    this.isCompleted = false,
    this.toolUseId,
    this.toolName,
    String initialText = '',
  }) {
    if (initialText.isNotEmpty) {
      _textBuffer.write(initialText);
    }
  }

  factory _PreviewBlockDraft.fromSnapshot(
    RuntimeStreamingPreviewBlock snapshot,
  ) {
    final draft = _PreviewBlockDraft(
      contentBlockId: snapshot.contentBlockId,
      blockType: snapshot.blockType,
      createdAt: snapshot.createdAt,
      updatedAt: snapshot.updatedAt,
      isCompleted: snapshot.isCompleted,
      toolUseId: snapshot.toolUseId,
      toolName: snapshot.toolName,
      initialText: snapshot.text,
    );
    draft._cachedSnapshot = snapshot;
    return draft;
  }

  final String contentBlockId;
  StreamingContentBlockType blockType;
  final DateTime createdAt;
  DateTime updatedAt;
  bool isCompleted;
  String? toolUseId;
  String? toolName;
  final StringBuffer _textBuffer = StringBuffer();
  RuntimeStreamingPreviewBlock? _cachedSnapshot;

  void appendText(String value) {
    if (value.isNotEmpty) {
      _textBuffer.write(value);
    }
    _cachedSnapshot = null;
  }

  void invalidate() {
    _cachedSnapshot = null;
  }

  RuntimeStreamingPreviewBlock toSnapshot() {
    final cached = _cachedSnapshot;
    if (cached != null) {
      return cached;
    }
    final snapshot = RuntimeStreamingPreviewBlock(
      contentBlockId: contentBlockId,
      blockType: blockType,
      createdAt: createdAt,
      updatedAt: updatedAt,
      isCompleted: isCompleted,
      text: _textBuffer.toString(),
      toolUseId: toolUseId,
      toolName: toolName,
    );
    _cachedSnapshot = snapshot;
    return snapshot;
  }
}

import 'package:openai_dart/openai_dart.dart' as oai;

import '../llm_network_error.dart';
import '../streaming_message_event.dart';

/// Converts `openai_dart` responses stream events into unified preview events.
class ResponsesStreamEventAdapter {
  const ResponsesStreamEventAdapter();

  static LlmNetworkException buildResponseFailedException(
    Map<String, dynamic> data, {
    String? host,
    bool hasReceivedContent = false,
  }) {
    final response = data['response'];
    final errorObj = (response is Map ? response['error'] : null) ?? data['error'];
    String? code;
    String? message;
    if (errorObj is Map) {
      code = _normalizeStaticText(errorObj['code'] ?? errorObj['type']);
      message = _normalizeStaticText(errorObj['message']);
    } else if (errorObj is String) {
      message = _normalizeStaticText(errorObj);
    }
    message ??= _normalizeStaticText(data['message']);
    final lowerCode = (code ?? '').toLowerCase();
    final kind = switch (lowerCode) {
      'rate_limit_exceeded' || 'insufficient_quota' =>
        LlmFailureKind.rateLimited,
      'invalid_api_key' || 'authentication_error' || 'permission_error' =>
        LlmFailureKind.authError,
      'model_not_found' || 'not_found_error' =>
        LlmFailureKind.endpointOrModelNotFound,
      'invalid_request_error' ||
      'context_length_exceeded' ||
      'invalid_prompt' =>
        LlmFailureKind.badRequest,
      _ => LlmFailureKind.serverError,
    };
    final detailParts = <String>[
      'response.failed',
      if (code != null) code,
      if (message != null) message,
    ];
    return LlmNetworkException(
      kind: kind,
      phase: LlmRequestPhase.streaming,
      host: host,
      serverMessage: message ?? code,
      detail: detailParts.join(': '),
      hasReceivedContent: hasReceivedContent,
    );
  }

  static String? _normalizeStaticText(dynamic value) {
    if (value is! String) return null;
    final trimmed = value.trim();
    return trimmed.isEmpty ? null : trimmed;
  }

  Stream<StreamingMessageEvent> adaptPreview(
    Stream<oai.ResponseStreamEvent> events, {
    String? host,
  }) async* {
    String? messageId;
    final startedBlocks = <String>{};
    final stoppedBlocks = <String>{};
    final blocksWithArgumentDelta = <String>{};
    final toolBlockIdsByOutputIndex = <int, String>{};
    final toolUseIdsByBlockId = <String, String?>{};
    final toolNamesByBlockId = <String, String?>{};
    var hasReceivedContent = false;

    await for (final event in events) {
      final data = event.toJson();
      final providerMetadata = _extractProviderMetadata(data);
      final currentMessageId =
          _normalizeText(
            data['response_id'] ??
                (data['response'] is Map<String, dynamic>
                    ? (data['response'] as Map<String, dynamic>)['id']
                    : null),
          ) ??
          messageId ??
          'response_stream';

      if (messageId == null) {
        messageId = currentMessageId;
        yield StreamingMessageStartEvent(
          messageId: currentMessageId,
          providerMetadata: providerMetadata,
        );
      } else if (providerMetadata != null && providerMetadata.isNotEmpty) {
        yield StreamingMessageStartEvent(
          messageId: currentMessageId,
          providerMetadata: providerMetadata,
        );
      }

      final type = data['type'];
      final delta = data['delta'];

      if (type == 'response.failed') {
        throw buildResponseFailedException(
          data,
          host: host,
          hasReceivedContent: hasReceivedContent,
        );
      }

      if (type == 'response.output_text.delta' &&
          delta is String &&
          delta.isNotEmpty) {
        hasReceivedContent = true;
        final blockId =
            '$currentMessageId:item:${data['item_id'] ?? data['output_index'] ?? 'text'}:content:${data['content_index'] ?? 0}';
        if (startedBlocks.add(blockId)) {
          yield StreamingContentBlockStartEvent(
            messageId: currentMessageId,
            contentBlockId: blockId,
            blockType: StreamingContentBlockType.text,
            providerMetadata: providerMetadata,
          );
        }
        yield StreamingContentBlockDeltaEvent(
          messageId: currentMessageId,
          contentBlockId: blockId,
          deltaType: StreamingContentDeltaType.text,
          value: delta,
          providerMetadata: providerMetadata,
        );
        continue;
      }

      if ((type == 'response.reasoning.delta' ||
              type == 'response.reasoning_summary_text.delta') &&
          delta is String &&
          delta.isNotEmpty) {
        hasReceivedContent = true;
        final blockId =
            '$currentMessageId:item:${data['item_id'] ?? data['output_index'] ?? 'reasoning'}:summary:0';
        if (startedBlocks.add(blockId)) {
          yield StreamingContentBlockStartEvent(
            messageId: currentMessageId,
            contentBlockId: blockId,
            blockType: StreamingContentBlockType.thinking,
            providerMetadata: providerMetadata,
          );
        }
        yield StreamingContentBlockDeltaEvent(
          messageId: currentMessageId,
          contentBlockId: blockId,
          deltaType: StreamingContentDeltaType.thinking,
          value: delta,
          providerMetadata: providerMetadata,
        );
        continue;
      }

      if (type == 'response.output_item.added') {
        final item = data['item'];
        if (item is Map<String, dynamic> && item['type'] == 'function_call') {
          hasReceivedContent = true;
          final blockId = _toolBlockId(
            currentMessageId: currentMessageId,
            callId: item['call_id'],
            itemId: item['id'],
            outputIndex: data['output_index'],
          );
          final outputIndex = _normalizeInt(data['output_index']);
          if (outputIndex != null) {
            toolBlockIdsByOutputIndex[outputIndex] = blockId;
          }
          toolUseIdsByBlockId[blockId] =
              _normalizeText(item['call_id'] ?? item['id']);
          toolNamesByBlockId[blockId] = _normalizeText(item['name']);
          if (startedBlocks.add(blockId)) {
            yield StreamingContentBlockStartEvent(
              messageId: currentMessageId,
              contentBlockId: blockId,
              blockType: StreamingContentBlockType.toolUse,
              toolUseId: toolUseIdsByBlockId[blockId],
              toolName: toolNamesByBlockId[blockId],
              providerMetadata: providerMetadata,
            );
          }
        }
        continue;
      }

      if (type == 'response.function_call_arguments.delta' &&
          delta is String &&
          delta.isNotEmpty) {
        hasReceivedContent = true;
        final outputIndex = _normalizeInt(data['output_index']);
        final blockId = (outputIndex != null &&
                toolBlockIdsByOutputIndex.containsKey(outputIndex))
            ? toolBlockIdsByOutputIndex[outputIndex]!
            : _toolBlockId(
                currentMessageId: currentMessageId,
                callId: data['call_id'],
                itemId: data['item_id'] ?? data['id'],
                outputIndex: data['output_index'],
              );
        if (startedBlocks.add(blockId)) {
          yield StreamingContentBlockStartEvent(
            messageId: currentMessageId,
            contentBlockId: blockId,
            blockType: StreamingContentBlockType.toolUse,
            toolUseId: toolUseIdsByBlockId[blockId] ??
                _normalizeText(data['call_id'] ?? data['item_id'] ?? data['id']),
            toolName:
                toolNamesByBlockId[blockId] ?? _normalizeText(data['name']),
            providerMetadata: providerMetadata,
          );
        }
        yield StreamingContentBlockDeltaEvent(
          messageId: currentMessageId,
          contentBlockId: blockId,
          deltaType: StreamingContentDeltaType.inputJson,
          value: delta,
          providerMetadata: providerMetadata,
        );
        blocksWithArgumentDelta.add(blockId);
        continue;
      }

      if (type == 'response.function_call_arguments.done') {
        final outputIndex = _normalizeInt(data['output_index']);
        final blockId = (outputIndex != null &&
                toolBlockIdsByOutputIndex.containsKey(outputIndex))
            ? toolBlockIdsByOutputIndex[outputIndex]!
            : _toolBlockId(
                currentMessageId: currentMessageId,
                callId: data['call_id'],
                itemId: data['item_id'] ?? data['id'],
                outputIndex: data['output_index'],
              );
        final fullArguments = _normalizeText(data['arguments']);
        if (!blocksWithArgumentDelta.contains(blockId) &&
            fullArguments != null &&
            fullArguments.isNotEmpty) {
          if (startedBlocks.add(blockId)) {
            yield StreamingContentBlockStartEvent(
              messageId: currentMessageId,
              contentBlockId: blockId,
              blockType: StreamingContentBlockType.toolUse,
              toolUseId: toolUseIdsByBlockId[blockId] ??
                  _normalizeText(data['call_id'] ?? data['item_id'] ?? data['id']),
              toolName:
                  toolNamesByBlockId[blockId] ?? _normalizeText(data['name']),
              providerMetadata: providerMetadata,
            );
          }
          yield StreamingContentBlockDeltaEvent(
            messageId: currentMessageId,
            contentBlockId: blockId,
            deltaType: StreamingContentDeltaType.inputJson,
            value: fullArguments,
            providerMetadata: providerMetadata,
          );
          blocksWithArgumentDelta.add(blockId);
          hasReceivedContent = true;
        }
        if (stoppedBlocks.add(blockId)) {
          yield StreamingContentBlockStopEvent(
            messageId: currentMessageId,
            contentBlockId: blockId,
            providerMetadata: providerMetadata,
          );
        }
        continue;
      }

      if (type == 'response.output_item.done') {
        final item = data['item'];
        if (item is Map<String, dynamic> && item['type'] == 'function_call') {
          final outputIndex = _normalizeInt(data['output_index']);
          final blockId = (outputIndex != null &&
                  toolBlockIdsByOutputIndex.containsKey(outputIndex))
              ? toolBlockIdsByOutputIndex[outputIndex]!
              : _toolBlockId(
                  currentMessageId: currentMessageId,
                  callId: item['call_id'],
                  itemId: item['id'],
                  outputIndex: data['output_index'],
                );
          if (outputIndex != null) {
            toolBlockIdsByOutputIndex.putIfAbsent(outputIndex, () => blockId);
          }
          toolUseIdsByBlockId[blockId] ??=
              _normalizeText(item['call_id'] ?? item['id']);
          toolNamesByBlockId[blockId] ??= _normalizeText(item['name']);
          if (startedBlocks.add(blockId)) {
            yield StreamingContentBlockStartEvent(
              messageId: currentMessageId,
              contentBlockId: blockId,
              blockType: StreamingContentBlockType.toolUse,
              toolUseId: toolUseIdsByBlockId[blockId],
              toolName: toolNamesByBlockId[blockId],
              providerMetadata: providerMetadata,
            );
          }
          final fullArguments = _normalizeText(item['arguments']);
          if (!blocksWithArgumentDelta.contains(blockId) &&
              fullArguments != null &&
              fullArguments.isNotEmpty) {
            yield StreamingContentBlockDeltaEvent(
              messageId: currentMessageId,
              contentBlockId: blockId,
              deltaType: StreamingContentDeltaType.inputJson,
              value: fullArguments,
              providerMetadata: providerMetadata,
            );
            blocksWithArgumentDelta.add(blockId);
            hasReceivedContent = true;
          }
          if (stoppedBlocks.add(blockId)) {
            yield StreamingContentBlockStopEvent(
              messageId: currentMessageId,
              contentBlockId: blockId,
              providerMetadata: providerMetadata,
            );
          }
        }
      }
    }

    if (messageId != null) {
      yield StreamingMessageStopEvent(messageId: messageId);
    }
  }

  int? _normalizeInt(dynamic value) {
    if (value is int) return value;
    if (value is num) return value.toInt();
    return int.tryParse(value?.toString() ?? '');
  }

  String? _normalizeText(dynamic value) {
    if (value is! String) return null;
    final trimmed = value.trim();
    return trimmed.isEmpty ? null : trimmed;
  }

  Map<String, dynamic>? _extractProviderMetadata(Map<String, dynamic> data) {
    final response = data['response'];
    if (response is Map<String, dynamic>) {
      final responseId = _normalizeText(response['id']);
      if (responseId != null) {
        return <String, dynamic>{'response_id': responseId};
      }
    }
    final responseId = _normalizeText(data['response_id'] ?? data['id']);
    if (responseId == null) {
      return null;
    }
    return <String, dynamic>{'response_id': responseId};
  }

  String _toolBlockId({
    required String currentMessageId,
    dynamic callId,
    dynamic itemId,
    dynamic outputIndex,
  }) {
    final stableId = _normalizeText(callId) ??
        _normalizeText(itemId) ??
        (outputIndex == null ? null : 'index_$outputIndex') ??
        'tool';
    return '$currentMessageId:tool:$stableId';
  }
}

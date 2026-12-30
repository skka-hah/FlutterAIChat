import '../models/agent/chat_turn_step.dart';
import '../models/agent/model_tool_call.dart';
import '../models/artifact/application_runtime.dart';
import '../models/chat_event.dart';
import '../models/tool/localized_tool_text.dart';
import '../models/tool/tool_argument_property.dart';
import '../models/tool/tool_result.dart';
import 'application/application_source_path.dart';
import 'application/capabilities.dart';

/// Explicit planner choice for tools whose output is itself visible in chat.
/// Missing flags always retain the normal planning and verification loop.
const finalDeliveryProperty = ToolArgumentProperty(
  type: 'boolean',
  description: _deliveryRule,
  localizedDescription: LocalizedToolText(
    english: _deliveryRule,
    chinese: '仅当本批展示的成果成功后即可完整满足请求，无需补充文字、来源说明或后续操作时，在最后一个调用设为 true。默认 false。',
  ),
);
const _deliveryRule =
    'Set true on the last call only if the displayed outputs of this batch will fully answer the request on success. Omit if prose, citations or further work are needed. Defaults to false.';

/// Verify actual, displayable outputs before accepting an output-only ending.
class TurnDelivery {
  /// Tools whose visible result can complete a turn without a text answer.
  static bool supportsTool(String name) =>
      name == 'create_visualization' || name == 'generate_image';

  /// Delivery is a planner choice, not an input to the underlying operation.
  /// Keep the provider's original call intact for transcript replay.
  static ModelToolCall withoutDeliveryFlag(ModelToolCall call) {
    final name = call.toolName.trim();
    if ((!supportsTool(name) && name != 'create_application') ||
        !call.arguments.containsKey('final_delivery')) {
      return call;
    }
    return ModelToolCall(
      providerCallId: call.providerCallId,
      toolName: call.toolName,
      arguments: {...call.arguments}..remove('final_delivery'),
      sequence: call.sequence,
    );
  }

  static bool requested(List<ModelToolCall> calls) =>
      calls.isNotEmpty &&
      calls.last.arguments['final_delivery'] == true &&
      calls.every((c) => supportsTool(c.toolName));

  static bool verified({
    required List<ModelToolCall> calls,
    required List<ChatEvent> results,
    required List<ChatTurnStep> steps,
  }) {
    if (!requested(calls) ||
        results.length != calls.length ||
        steps.any((s) =>
            s.status != ChatTurnStepStatus.completed ||
            s.toolName == 'create_application')) {
      return false;
    }
    // Each event must account for exactly one call, even for parallel results.
    final unmatched = calls.toList();
    final ids = <String>{};
    for (final call in calls) {
      final id = call.providerCallId?.trim();
      if (id != null && id.isNotEmpty && !ids.add(id)) return false;
    }
    for (final event in results) {
      if (event.eventType != ChatEventType.toolResult) return false;
      final result = ToolResult.fromJson(event.payloadJson ?? const {});
      if (result.status != ToolExecutionStatus.success) return false;
      final index = unmatched.indexWhere((c) =>
          c.toolName == result.toolName &&
          c.providerCallId == result.providerCallId);
      if (index < 0) return false;
      final call = unmatched.removeAt(index);
      if (!hasDisplayableResult(result)) return false;
      if (call.toolName == 'create_visualization' &&
          result.data['artifactId'] != call.arguments['id']) {
        return false;
      }
    }
    return unmatched.isEmpty;
  }

  /// A locally ready output. This verifies neither rendering nor completion
  /// of the whole request, which may still require more calls or an answer.
  static bool hasDisplayableResult(ToolResult result) {
    if (result.status != ToolExecutionStatus.success) return false;
    final data = result.data;
    if (result.toolName == 'create_application') {
      final uses = data['uses'];
      final runtime = ApplicationRuntime.fromSaved(data['runtime']);
      if (!ApplicationCapabilities.isValidInstanceId(data['instanceId']) ||
          runtime == null ||
          !isApplicationSourcePath(data['sourcePath'], runtime: runtime) ||
          data['type'] != 'html' ||
          !_present(data['title']) ||
          uses is! List ||
          !uses.every(ApplicationCapabilities.modules.contains)) {
        return false;
      }
    }
    if (result.toolName == 'create_visualization' ||
        result.toolName == 'create_application') {
      return _present(data['sourcePath']) &&
          _present(data['artifactId']) &&
          data['bytes'] is int &&
          (data['bytes'] as int) > 0;
    }
    if (result.toolName != 'generate_image') return false;
    final images = data['generatedImages'];
    return images is List &&
        images.isNotEmpty &&
        images.every((item) =>
            item is Map &&
            _present(item['localId']) &&
            item['status'] == 'ready' &&
            (_present(item['localPath']) ||
                (item['providerFileRefJson'] is Map &&
                    _present(item['providerFileRefJson']['data_url']))));
  }

  static bool _present(Object? value) =>
      value is String && value.trim().isNotEmpty;
}

import '../tools/core/tool_handler.dart';
import '../tools/core/tool_runtime_registry.dart';
import '../tools/handlers/assistant_task_tool_handlers.dart';
import '../tools/handlers/remote_mcp_tool_handler.dart';
import '../tools/handlers/update_assistant_personality_tool_handler.dart';

/// Home-only assistant tools that must never run inside a delegated worker.
///
/// Excluding only structural home-owned tools lets delegated worker
/// conversations reuse every normal local chat capability (web/history
/// research, visualizations/apps, image generation, workspace file tools,
/// skills, read-only subagents, calendar/reminders, and enabled remote MCP
/// tools) while preserving `ToolPolicyService` confirmation and approval
/// boundaries.
const Set<String> assistantWorkerExcludedToolNames = <String>{
  DelegateAssistantTaskToolHandler.name,
  ContinueAssistantTaskToolHandler.name,
  ListAssistantTasksToolHandler.name,
  GetAssistantTaskResultToolHandler.name,
  UpdateAssistantPersonalityToolHandler.name,
};

/// Returns whether a tool named [toolName] may be exposed in a delegated
/// XiaoBan worker conversation.
bool isAssistantWorkerAllowedToolName(String toolName) =>
    !assistantWorkerExcludedToolNames.contains(toolName.trim());

/// Builds the tool runtime registry for a delegated XiaoBan worker group by
/// reusing all normal local chat tools from [chatRegistry] (plus any extra
/// [remoteMcpHandlers]) except the structural assistant-home tools in
/// [assistantWorkerExcludedToolNames].
///
/// Every exposed handler remains subject to [ToolPolicyService] enforcement
/// (blocked tools, confirmation/approval checkpoints, and live availability).
ToolRuntimeRegistry buildAssistantWorkerToolRegistry({
  required ToolRuntimeRegistry chatRegistry,
  List<RemoteMcpToolHandler> remoteMcpHandlers = const <RemoteMcpToolHandler>[],
}) {
  final handlers = <ToolHandler>[];
  final seenNames = <String>{};

  for (final definition in chatRegistry.getAllDefinitions()) {
    final name = definition.name;
    if (!isAssistantWorkerAllowedToolName(name)) {
      continue;
    }
    final handler = chatRegistry.findHandler(name);
    if (handler != null && seenNames.add(name)) {
      handlers.add(handler);
    }
  }

  for (final handler in remoteMcpHandlers) {
    final name = handler.definition.name;
    if (!isAssistantWorkerAllowedToolName(name)) {
      continue;
    }
    if (seenNames.add(name)) {
      handlers.add(handler);
    }
  }

  return ToolRuntimeRegistry(handlers: handlers);
}

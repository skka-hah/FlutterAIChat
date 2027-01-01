import '../tools/core/tool_handler.dart';
import '../tools/core/tool_runtime_registry.dart';
import '../tools/handlers/deep_wiki_structure_tool_handler.dart';
import '../tools/handlers/list_calendar_events_tool_handler.dart';
import '../tools/handlers/remote_mcp_tool_handler.dart';

/// Built-in tools allowed in delegated XiaoBan worker conversations.
///
/// Workers use an explicit allowlist rather than a denylist so newly added
/// mutating, host-filesystem, external-write, or recursive delegation tools
/// are never inherited accidentally.
const List<String> assistantWorkerAllowedBuiltInToolNames = <String>[
  // Research & interaction
  'web_search',
  'fetch_webpage',
  'image_search',
  'ask_user_question',
  'search_chat_history',
  // Deliverables (inline visualizations & standalone applications)
  'create_visualization__guideline',
  'create_visualization',
  'create_application__guideline',
  'create_application',
  'inspect_application',
  // Read-only authorized data sources
  ListCalendarEventsToolHandler.toolName,
  DeepWikiStructureToolHandler.name,
];

/// Returns whether a connected remote MCP tool handler is safe to expose to a
/// delegated XiaoBan worker conversation.
///
/// Only tools explicitly annotated read-only and non-destructive under the
/// `mcp__` dynamic namespace are permitted; unknown, mutating, destructive, or
/// confirmation-requiring remote tools remain excluded.
bool isAssistantWorkerAllowedRemoteMcpHandler(RemoteMcpToolHandler handler) {
  final definition = handler.definition;
  return handler.runtimeToolName.startsWith('mcp__') &&
      definition.name == handler.runtimeToolName &&
      handler.isReadOnly &&
      !handler.descriptor.isDestructive &&
      !definition.requiresConfirmation &&
      !definition.requiresExplicitApproval;
}

/// Builds the layered tool runtime registry for a delegated XiaoBan worker
/// group by selecting only safe research, deliverable, and read-only data
/// handlers from [chatRegistry] plus explicitly read-only [remoteMcpHandlers].
///
/// Strictly excluded from worker groups:
/// - Recursive assistant delegation and home-only tools
///   (`delegate_assistant_task`, `continue_assistant_task`,
///   `list_assistant_tasks`, `get_assistant_task_result`,
///   `update_assistant_personality`).
/// - Host filesystem and skill tools (`Read`, `Write`, `Edit`, `Delete`, `LS`,
///   `Glob`, `Grep`, `delegate_readonly`, `skill`, `create_skill`).
/// - External write, scheduling, sharing, and image-generation tools
///   (`create_personal_task`, `create_calendar_event`, `create_reminder`,
///   `share_result`, `generate_image`).
/// - Mutating, destructive, or unannotated remote MCP tools.
///
/// Every exposed handler remains subject to [ToolPolicyService] enforcement
/// (blocked tools, confirmation rules, and live availability checks).
ToolRuntimeRegistry buildAssistantWorkerToolRegistry({
  required ToolRuntimeRegistry chatRegistry,
  List<RemoteMcpToolHandler> remoteMcpHandlers = const <RemoteMcpToolHandler>[],
}) {
  final handlers = <ToolHandler>[];
  final seenNames = <String>{};

  for (final toolName in assistantWorkerAllowedBuiltInToolNames) {
    final handler = chatRegistry.findHandler(toolName);
    if (handler == null || handler is RemoteMcpToolHandler) {
      continue;
    }
    if (seenNames.add(handler.definition.name)) {
      handlers.add(handler);
    }
  }

  for (final handler in remoteMcpHandlers) {
    if (!isAssistantWorkerAllowedRemoteMcpHandler(handler)) {
      continue;
    }
    if (seenNames.add(handler.definition.name)) {
      handlers.add(handler);
    }
  }

  return ToolRuntimeRegistry(handlers: handlers);
}

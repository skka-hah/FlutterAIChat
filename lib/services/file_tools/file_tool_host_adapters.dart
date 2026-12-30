import '../../models/chat_event.dart';
import 'file_tool_path_policy.dart';
import 'file_tool_budget_service.dart';
import 'file_tool_discovery_service.dart';
import 'file_tool_read_formatter.dart';
import 'file_tool_root_service.dart';
import 'file_tool_session_guard.dart';
import 'file_tool_write_service.dart';

class FileToolHostAdapters {
  const FileToolHostAdapters({
    required this.rootService,
    required this.pathPolicy,
    required this.sessionGuard,
    required this.budgetService,
    required this.readFormatter,
    required this.discoveryService,
    this.writeService,
    this.modelReadableSkillDirectories,
  });

  final FileToolRootService rootService;
  final FileToolPathPolicy pathPolicy;
  final FileToolSessionGuard sessionGuard;
  final FileToolBudgetService budgetService;
  final FileToolReadFormatter readFormatter;
  final FileToolDiscoveryService discoveryService;
  final FileToolWriteService? writeService;

  /// Host policy for reading protected Skill packages with model file tools.
  final Future<Set<String>> Function(List<ChatEvent> events)?
      modelReadableSkillDirectories;

  /// Resolves Skill authorization at most once for a file operation.
  Future<bool> Function(String) readAccess(List<ChatEvent> events) {
    Future<Set<String>>? skillDirectories;
    return (path) async {
      final normalized = path.toLowerCase();
      if (!normalized.startsWith('/skills/')) return true;
      final parts = normalized.split('/');
      if (parts.length < 4 ||
          !const {'installed', 'builtin'}.contains(parts[2])) {
        return false;
      }
      final directory = parts.take(4).join('/');
      final readable = await (skillDirectories ??=
          modelReadableSkillDirectories?.call(events) ??
              Future.value(<String>{}));
      return readable.contains(directory);
    };
  }

  FileToolHostAdapters withSkillReadPolicy(
    Future<Set<String>> Function(List<ChatEvent>) policy,
  ) =>
      FileToolHostAdapters(
        rootService: rootService,
        pathPolicy: pathPolicy,
        sessionGuard: sessionGuard,
        budgetService: budgetService,
        readFormatter: readFormatter,
        discoveryService: discoveryService,
        writeService: writeService,
        modelReadableSkillDirectories: policy,
      );

  /// Creates independent read-before-write history for a conversation.
  FileToolHostAdapters forSession() {
    final guard = FileToolSessionGuard();
    return FileToolHostAdapters(
      rootService: rootService,
      pathPolicy: pathPolicy,
      sessionGuard: guard,
      budgetService: budgetService,
      readFormatter: readFormatter,
      discoveryService: discoveryService,
      writeService: writeService?.withSessionGuard(guard),
      modelReadableSkillDirectories: modelReadableSkillDirectories,
    );
  }
}

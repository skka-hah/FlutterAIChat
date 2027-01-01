import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/assistant_display_name.dart';
import '../models/chat_group.dart';
import '../services/assistant_profile_store.dart';
import '../services/assistant_task_service.dart';
import 'chat_providers.dart';
import 'deep_wiki_connection_provider.dart';
import 'remote_mcp_providers.dart';

export '../models/assistant_display_name.dart';

/// Present only on hosts that can run the local assistant.
final assistantTaskServiceProvider =
    ChangeNotifierProvider<AssistantTaskService?>(
  (ref) => ref.watch(appBootstrapRuntimeProvider)?.assistantTaskService,
);

/// Personality file that only the local assistant's settings can edit.
final assistantProfileStoreProvider = Provider<AssistantProfileStore?>(
  (ref) => ref.watch(appBootstrapRuntimeProvider)?.assistantProfileStore,
);

/// Installation-wide display name shared by assistant-only entry points.
final assistantDisplayNameProvider =
    NotifierProvider<AssistantDisplayNameController, String>(
        AssistantDisplayNameController.new);

class AssistantDisplayNameController extends Notifier<String> {
  @override
  String build() {
    try {
      return ref.watch(appSettingsRepositoryProvider).assistantDisplayName;
    } on UnimplementedError {
      return defaultAssistantDisplayName;
    }
  }

  /// Publishes the normalized name after the owning editor has saved it.
  Future<void> save(String raw, {bool Function()? canWrite}) async {
    state = await ref
        .read(appSettingsRepositoryProvider)
        .saveAssistantDisplayName(raw, canWrite: canWrite);
  }
}

final assistantHomeGroupIdProvider = Provider<int?>(
  (ref) => ref.watch(assistantTaskServiceProvider)?.homeGroupId,
);

/// The activity list follows saved requests and their execution receipts.
final assistantTasksProvider = FutureProvider<List<AssistantTaskView>>(
  (ref) async =>
      await ref.watch(assistantTaskServiceProvider)?.list() ?? const [],
);

/// Live counts of active delegated tasks grouped by urgency.
typedef AssistantActiveTaskSummary = ({
  int runningCount,
  int queuedCount,
  int awaitingUserCount,
});

/// Summarizes live `queued`, `running`, and `awaitingUser` delegated tasks.
final assistantActiveTaskSummaryProvider =
    Provider<AssistantActiveTaskSummary>((ref) {
  final tasks = ref.watch(assistantTasksProvider).valueOrNull ?? const [];
  var runningCount = 0;
  var queuedCount = 0;
  var awaitingUserCount = 0;
  for (final view in tasks) {
    switch (view.status) {
      case AssistantTaskViewStatus.running:
        runningCount++;
      case AssistantTaskViewStatus.queued:
        queuedCount++;
      case AssistantTaskViewStatus.awaitingUser:
        awaitingUserCount++;
      case AssistantTaskViewStatus.completed:
      case AssistantTaskViewStatus.failed:
      case AssistantTaskViewStatus.interrupted:
        break;
    }
  }
  return (
    runningCount: runningCount,
    queuedCount: queuedCount,
    awaitingUserCount: awaitingUserCount,
  );
});

/// Total count of delegated tasks currently queued, running, or awaiting user.
final assistantActiveTaskCountProvider = Provider<int>((ref) {
  final summary = ref.watch(assistantActiveTaskSummaryProvider);
  return summary.runningCount + summary.queuedCount + summary.awaitingUserCount;
});

/// Returns the concise durable result preview for [view], when available.
String? assistantTaskResultPreview(AssistantTaskView? view) =>
    view?.resultPreview;

/// Coordinates task-level controls (stop/retry) from the task panel.
final assistantTaskActionControllerProvider =
    Provider<AssistantTaskActionController>(
  AssistantTaskActionController.new,
);

class AssistantTaskActionController {
  AssistantTaskActionController(this._ref);

  final Ref _ref;

  /// Whether [taskView] can currently be stopped from the task panel.
  bool canStopTask(AssistantTaskView taskView) {
    if (!taskView.canCancel) return false;
    final service = _ref.read(assistantTaskServiceProvider);
    if (service != null) return true;
    if (taskView.status != AssistantTaskViewStatus.running &&
        taskView.status != AssistantTaskViewStatus.queued) {
      return false;
    }
    final activeRun = _ref
        .read(agentRunManagerProvider)
        .mainTurnForGroup(taskView.task.groupId);
    return activeRun != null && !activeRun.isCancellationRequested;
  }

  /// Requests cancellation for an active, queued, or awaiting worker task.
  Future<bool> stopTask(AssistantTaskView taskView) async {
    final service = _ref.read(assistantTaskServiceProvider);
    if (service != null) {
      return service.cancelTask(taskView.task.id);
    }
    final runs = _ref.read(agentRunManagerProvider);
    final activeRun = runs.mainTurnForGroup(taskView.task.groupId);
    if (activeRun == null) return false;
    return runs.cancel(activeRun.runId);
  }

  /// Whether [taskView] can be retried from the task panel.
  bool canRetryTask(AssistantTaskView taskView) =>
      taskView.canRetry && _ref.read(assistantTaskServiceProvider) != null;

  /// Retries an interrupted or failed delegated task explicitly.
  Future<bool> retryTask(AssistantTaskView taskView) async {
    final service = _ref.read(assistantTaskServiceProvider);
    if (service == null) return false;
    return service.retryTask(taskView.task.id);
  }
}

/// Snapshot of host capabilities available to the assistant.
typedef AssistantCapabilitiesSummary = ({
  int connectedMcpCount,
  int enabledSkillCount,
  bool calendarAvailable,
});

/// Summarizes live MCP connections, enabled Skills, and Calendar availability.
final assistantCapabilitiesSummaryProvider =
    FutureProvider<AssistantCapabilitiesSummary>((ref) async {
  var connectedMcpCount = 0;
  try {
    final remoteMcp = ref.watch(remoteMcpManagerProvider);
    connectedMcpCount += remoteMcp.connectedServers.length;
  } catch (_) {}
  try {
    final deepWikiConnected =
        await ref.watch(deepWikiConnectionProvider).isConnected();
    if (deepWikiConnected) connectedMcpCount++;
  } catch (_) {}

  var enabledSkillCount = 0;
  try {
    final skills =
        await ref.watch(skillRuntimeServiceProvider).listAvailableSkills();
    enabledSkillCount = skills.length;
  } catch (_) {}

  var calendarAvailable = !kIsWeb &&
      (defaultTargetPlatform == TargetPlatform.android ||
          defaultTargetPlatform == TargetPlatform.iOS);
  try {
    final blocked =
        await ref.watch(appSettingsRepositoryProvider).getBlockedToolNames();
    if (blocked.contains('list_calendar_events') &&
        blocked.contains('create_calendar_event')) {
      calendarAvailable = false;
    }
  } catch (_) {}

  return (
    connectedMcpCount: connectedMcpCount,
    enabledSkillCount: enabledSkillCount,
    calendarAvailable: calendarAvailable,
  );
});

final assistantTaskViewProvider =
    FutureProvider.family<AssistantTaskView?, int>(
  (ref, id) async => ref.watch(assistantTaskServiceProvider)?.find(id),
);

final assistantTaskNavigatorProvider = Provider<AssistantTaskNavigator>(
  AssistantTaskNavigator.new,
);

/// Opens only live local task conversations from an explicit UI action.
class AssistantTaskNavigator {
  AssistantTaskNavigator(this._ref);

  final Ref _ref;
  int _selection = 0;

  Future<bool> openHome() async {
    final service = _ref.read(assistantTaskServiceProvider);
    if (service == null) return false;
    final selection = ++_selection;
    final initial = _ref.read(currentGroupProvider);
    final group = await service.openHome();
    return _open(group.id!, selection, initial);
  }

  Future<bool> openTask(int taskId) async {
    final selection = ++_selection;
    final initial = _ref.read(currentGroupProvider);
    final item = await _ref.read(assistantTaskServiceProvider)?.find(taskId);
    return item != null && await _open(item.task.groupId, selection, initial);
  }

  Future<bool> _open(int id, int selection, ChatGroup? initial) async {
    final ChatGroup? group = await _ref.read(databaseProvider).getGroupById(id);
    final active = _ref.read(currentGroupProvider);
    final sameSource = initial?.id == null
        ? identical(active, initial)
        : active?.id == initial?.id;
    if (selection != _selection || !sameSource || group?.isLocal != true) {
      return false;
    }
    if (_ref.read(currentGroupProvider)?.id != id) {
      await _ref.read(chatControllerProvider).selectGroup(group!);
    }
    return selection == _selection && _ref.read(currentGroupProvider)?.id == id;
  }
}

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/assistant_display_name.dart';
import '../models/chat_group.dart';
import '../services/assistant_profile_store.dart';
import '../services/assistant_task_service.dart';
import 'chat_providers.dart';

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

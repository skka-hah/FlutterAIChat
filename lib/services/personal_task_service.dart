import 'dart:async';

import 'package:flutter/services.dart';

import '../models/llm/api_protocol_resolver.dart';
import '../models/llm/llm_config.dart';
import '../models/personal_task.dart';
import '../models/session/session_runtime_config.dart';
import '../models/session/turn_model_binding.dart';
import '../repositories/app_settings_repository.dart';
import '../repositories/personal_task_repository.dart';
import '../utils/logger.dart';
import 'session_llm_config_resolver.dart';
import 'session_runtime_config_service.dart';

/// Saves task plans and reconciles them with the Android scheduler.
class PersonalTaskService {
  PersonalTaskService({
    required PersonalTaskRepository repository,
    MethodChannel channel = platformChannel,
  })  : _repository = repository,
        _channel = channel;

  static const platformChannel =
      MethodChannel('com.skka.ai_chat/personal_tasks');
  static const int maxTitleLength = 120;
  static const int maxPromptLength = 8000;
  static const executionWindow = Duration(minutes: 30);

  // Chat and the task page have separate service instances but share one
  // Android scheduler. WorkManager also keeps unique work across restarts.
  static final _submissions = <(MethodChannel, int, int), Future<void>>{};

  final PersonalTaskRepository _repository;
  final MethodChannel _channel;

  /// Whether this host provides the one-shot scheduler.
  static Future<bool> supported() async {
    try {
      return await platformChannel.invokeMethod<bool>('supported') == true;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  /// Starts recovery on supported hosts without making chat wait for WorkManager.
  static Future<PersonalTaskService?> startIfSupported({
    required PersonalTaskRepository repository,
  }) async {
    if (!await supported()) return null;
    final service = PersonalTaskService(repository: repository);
    unawaited(service._recoverSchedules());
    return service;
  }

  /// Loads the task backing a card without changing its schedule.
  Future<PersonalTask?> loadChatTask({
    required int groupId,
    required int taskId,
    required int turnId,
    required int stepId,
  }) =>
      _repository.getForChat(
        groupId: groupId,
        taskId: taskId,
        turnId: turnId,
        stepId: stepId,
      );

  /// Saves a new plan for the conversation's current unclaimed revision.
  Future<PersonalTask> editChatTask({
    required int groupId,
    required int taskId,
    required int turnId,
    required int stepId,
    required int revision,
    required PersonalTaskEdit edit,
    required bool Function() ownsConversation,
  }) async {
    final title = edit.title.trim();
    final textFailure = _taskTextFailure(title, edit.prompt);
    if (textFailure != null) throw textFailure;
    final current = await loadChatTask(
      groupId: groupId,
      taskId: taskId,
      turnId: turnId,
      stepId: stepId,
    );
    if (current == null ||
        current.revision != revision ||
        !current.canEdit ||
        !ownsConversation()) {
      throw PersonalTaskEditFailure.stale;
    }
    final task = await _repository.reviseForChat(
      groupId: groupId,
      taskId: taskId,
      turnId: turnId,
      stepId: stepId,
      revision: revision,
      title: title,
      prompt: edit.prompt,
      runAt: edit.runAt,
      expiresAt: edit.runAt.add(executionWindow),
      recurrence: edit.recurrence,
      canEdit: ownsConversation,
    );
    final scheduled = await _ensureScheduled(task);
    if (task.revision != revision) {
      try {
        await _channel
            .invokeMethod<void>('cancel', _identity(current))
            .timeout(const Duration(seconds: 10));
      } catch (_) {
        // The old revision already cannot claim the plan.
        Logger.trace('PersonalTask', 'task.cancel_superseded_failed',
            data: {'taskId': task.id, 'revision': revision});
      }
    }
    return scheduled;
  }

  static PersonalTaskEditFailure? _taskTextFailure(
      String title, String prompt) {
    if (title.isEmpty || title.length > maxTitleLength) {
      return PersonalTaskEditFailure.invalidTitle;
    }
    if (prompt.trim().isEmpty || prompt.length > maxPromptLength) {
      return PersonalTaskEditFailure.invalidPrompt;
    }
    return null;
  }

  /// Advances elapsed recurring tasks and submits any pending plans awaiting
  /// platform scheduler acknowledgement.
  Future<void> recoverPendingSchedules() => _recoverSchedules();

  Future<void> _recoverSchedules() async {
    try {
      await _repository.advanceExpiredRecurring();
      for (final (id, revision) in await _repository.pendingSchedules()) {
        await _enqueue(id, revision);
      }
    } catch (_) {
      // Keep chat usable if the register cannot be read on this launch.
      Logger.w('PersonalTask', 'task.recovery_failed');
    }
  }

  /// Loads current tasks and retries only scheduler submissions awaiting acknowledgement.
  Future<List<PersonalTask>> load() async {
    await _recoverSchedules();
    return _repository.list();
  }

  /// Reads durable task states without submitting or retrying schedules.
  Future<List<PersonalTask>> readStatuses() => _repository.readStatuses();

  /// Reads already-delivered chat results for the app's notification inbox.
  Future<PersonalTaskResultBatch> recentChatResults({
    required int? afterTurnId,
    required DateTime initialCutoff,
  }) =>
      _repository.recentChatResults(
          afterTurnId: afterTurnId, initialCutoff: initialCutoff);

  /// Saves a scheduled plan. The worker resolves its model at execution time.
  Future<PersonalTask> schedule({
    required String title,
    required String prompt,
    required DateTime runAt,
    PersonalTaskRecurrence recurrence = PersonalTaskRecurrence.once,
    TurnModelBinding? model,
    String? requestId,
    bool Function()? canCreate,
  }) async {
    final normalizedTitle = title.trim();
    final textFailure = _taskTextFailure(normalizedTitle, prompt);
    if (textFailure != null) throw FormatException(textFailure.message);
    if (!runAt.add(executionWindow).isAfter(DateTime.now())) {
      throw const FormatException('请选择有效的执行时间');
    }
    final task = await _repository.plan(
      title: normalizedTitle,
      prompt: prompt,
      model: model,
      runAt: runAt,
      expiresAt: runAt.add(executionWindow),
      recurrence: recurrence,
      requestId: requestId,
      canCreate: canCreate,
    );
    return _ensureScheduled(task);
  }

  Future<PersonalTask> _ensureScheduled(PersonalTask task) async {
    if (task.enqueuedAt == null && task.status == PersonalTaskStatus.planned) {
      await _enqueue(task.id, task.revision);
    }
    try {
      return await _repository.get(task.id) ?? task;
    } catch (_) {
      // The plan was already saved. A read failure must not offer a repeat
      // submission under a new ID.
      return task;
    }
  }

  /// Cancels the durable plan before cancelling its scheduled system work.
  Future<void> cancel(PersonalTask task) async {
    if (!await _repository.cancel(task.id, task.revision)) return;
    await _channel.invokeMethod<void>('cancel', _identity(task));
  }

  Future<void> _enqueue(int id, int revision) {
    final key = (_channel, id, revision);
    return _submissions.putIfAbsent(
      key,
      () => _submit(id, revision).whenComplete(() {
        _submissions.remove(key);
      }),
    );
  }

  Future<void> _submit(int id, int revision) async {
    try {
      // A prior submission may have waited on WorkManager while this plan
      // was cancelled, claimed, superseded or aged out of its original window.
      final task = await _repository.get(id);
      if (task == null ||
          task.revision != revision ||
          task.status != PersonalTaskStatus.planned ||
          task.enqueuedAt != null ||
          !task.expiresAt.isAfter(DateTime.now())) {
        return;
      }
      await _channel.invokeMethod<void>('schedule', {
        ..._identity(task),
        'earliestMs': task.runAt.millisecondsSinceEpoch,
      }).timeout(const Duration(seconds: 10));
      await _repository.markEnqueued(task.id, task.revision, DateTime.now());
    } catch (_) {
      // The ID and revision form an idempotent scheduling key. The saved plan
      // remains pending until the next attempt receives an acknowledgement.
      Logger.trace('PersonalTask', 'task.schedule_pending',
          data: {'taskId': id, 'revision': revision});
    }
  }

  Map<String, int> _identity(PersonalTask task) =>
      {'id': task.id, 'revision': task.revision};
}

/// Resolves credentials at use time and rejects a changed model identity.
Future<LLMConfig> resolvePersonalTaskModel(
  AppSettingsRepository settings,
  TurnModelBinding binding,
) async {
  final config = await SessionLlmConfigResolver(settings).resolve(
    SessionRuntimeConfig(
      groupId: SessionRuntimeConfigService.draftGroupId,
      providerId: binding.providerId,
      modelId: binding.modelId,
      providerStyle: binding.style.toChatTurnProviderStyle(),
      reasoningEffort: binding.reasoningEffort,
    ),
  );
  if (!binding.matches(config) || config.apiKey.trim().isEmpty) {
    throw StateError('任务绑定的模型已变更或不可用');
  }
  return config;
}

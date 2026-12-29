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

/// The model shown for confirmation and the matching scheduled binding.
typedef PersonalTaskModelChoice = ({String label, TurnModelBinding binding});

/// Saves confirmed text and reconciles unfinished requests to the Android scheduler.
class PersonalTaskService {
  PersonalTaskService({
    required PersonalTaskRepository repository,
    required AppSettingsRepository settings,
    MethodChannel channel = platformChannel,
  })  : _repository = repository,
        _settings = settings,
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
  final AppSettingsRepository _settings;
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
    required AppSettingsRepository settings,
  }) async {
    if (!await supported()) return null;
    final service =
        PersonalTaskService(repository: repository, settings: settings);
    unawaited(service._recoverSchedules());
    return service;
  }

  /// Resolves the model for the confirmation form before it saves a task.
  Future<PersonalTaskModelChoice?> modelChoice() async {
    final runtime = await SessionRuntimeConfigService(
      settingsRepository: _settings,
      runtimeConfigRepository: null,
    ).createDraftRuntimeIfConfigured();
    if (runtime == null) return null;
    final config = await SessionLlmConfigResolver(_settings).resolve(runtime);
    final binding = TurnModelBinding.capture(config, primary: true);
    if (binding == null || config.apiKey.trim().isEmpty) return null;
    final provider = await _settings.getProviderById(binding.providerId);
    if (provider == null) return null;
    return (
      label:
          '${provider.name} · ${config.modelSettings?.displayName ?? config.model}',
      binding: binding,
    );
  }

  Future<void> _recoverSchedules() async {
    try {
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

  /// Saves a single plan using the exact model shown on its confirmation form.
  Future<PersonalTask> schedule({
    required String title,
    required String prompt,
    required DateTime runAt,
    required TurnModelBinding model,
    String? requestId,
    bool Function()? canCreate,
  }) async {
    final normalizedTitle = title.trim();
    if (normalizedTitle.isEmpty || normalizedTitle.length > maxTitleLength) {
      throw const FormatException('请输入 1–120 个字的任务名称');
    }
    if (prompt.trim().isEmpty || prompt.length > maxPromptLength) {
      throw const FormatException('请输入最多 8000 字的任务文本');
    }
    if (!runAt.add(executionWindow).isAfter(DateTime.now())) {
      throw const FormatException('请选择有效的执行时间');
    }
    await resolvePersonalTaskModel(_settings, model);
    final task = await _repository.plan(
      title: normalizedTitle,
      prompt: prompt,
      model: model,
      runAt: runAt,
      expiresAt: runAt.add(executionWindow),
      requestId: requestId,
      canCreate: canCreate,
    );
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

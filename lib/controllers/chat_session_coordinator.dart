import 'dart:async';
import 'dart:math' as math;

import 'package:ai_chat/models/chat_group.dart';
import 'package:ai_chat/models/chat_message.dart';
import 'package:ai_chat/providers/assistant_task_providers.dart';
import 'package:ai_chat/providers/chat_collection_providers.dart';
import 'package:ai_chat/providers/chat_dependency_providers.dart';
import 'package:ai_chat/services/application/application_store.dart';
import 'package:ai_chat/providers/chat_history_providers.dart';
import 'package:ai_chat/providers/chat_list_placement_provider.dart';
import 'package:ai_chat/providers/memory_providers.dart';
import 'package:ai_chat/providers/chat_reading_position_providers.dart';
import 'package:ai_chat/providers/chat_send_state_providers.dart';
import 'package:ai_chat/providers/chat_ui_providers.dart';
import 'package:ai_chat/providers/task_notifications.dart';
import 'package:ai_chat/services/agent_run_manager.dart';
import 'package:ai_chat/services/session_runtime_config_service.dart';
import 'package:ai_chat/providers/chat_backend_providers.dart';
import 'package:ai_chat/services/chat_backends/chat_backend_contract.dart';
import 'package:ai_chat/services/chat_backends/chat_backend_registry.dart';
import 'package:ai_chat/storage/local_chat_history.dart';
import 'package:ai_chat/utils/logger.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// A draft and a saved session show the same reason when sending is blocked.
extension ChatBackendUnavailableReason on ChatBackendAvailability {
  String? get unavailableReason => switch (this) {
        ChatBackendAvailability.ready => null,
        ChatBackendAvailability.disconnected => '请在设置中重新连接此会话的原宿主',
        ChatBackendAvailability.unsupported => '此版本无法使用该会话的后端',
        ChatBackendAvailability.invalid => '此会话的后端信息无效',
      };
}

abstract class ChatSessionCoordinator {
  Future<void> loadGroups();

  Future<void> loadCurrentGroup();

  Future<void> createNewGroup();

  Future<void> deleteGroup(int id);

  Future<void> loadMessages();

  /// Fetch another complete page on the requested side of the reading window.
  Future<void> loadMoreMessages({bool newer = false});

  Future<void> selectGroup(ChatGroup group);

  Future<void> updateCurrentGroupWorkspace(String? workspaceId);
}

class DefaultChatSessionCoordinator implements ChatSessionCoordinator {
  static const String _tag = 'ChatSessionCoordinator';
  static const int _pageSize = 20;

  final Ref _ref;
  final ChatBackendRegistry _backendRegistry;
  final String Function()? _defaultBackendId;
  final Map<ChatGroup, Future<ChatGroup>> _externalDrafts = {};
  final _deletingGroups = <int>{};
  // Keep an allocated binding for a retry, without retaining abandoned drafts.
  final _createdExternalSessionIds = Expando<String>();
  int _selectionVersion = 0;
  int _historyVersion = 0;
  bool _isRefreshingHistory = false;

  DefaultChatSessionCoordinator(
    this._ref, {
    required ChatBackendRegistry backendRegistry,
    String Function()? defaultBackendId,
  })  : _backendRegistry = backendRegistry,
        _defaultBackendId = defaultBackendId {
    // A navigation to an already resident message does not issue a new read,
    // but it still supersedes any page already in flight.
    _ref.listen(chatHistoryTargetProvider, (_, target) {
      if (target != null && !target.ready) _cancelPage();
    });
    _ref.listen(scrollToLatestRequestProvider, (_, __) => _followLatest());
    _ref.listen(pendingPinnedUserMessageStableKeyProvider, (_, key) {
      if (key != null) _followLatest();
    });
  }

  void _cancelPage() {
    if (!_ref.read(isLoadingMoreProvider)) return;
    _historyVersion++;
    _ref.read(isLoadingMoreProvider.notifier).state = false;
  }

  void _followLatest() {
    _cancelPage();
    _ref.read(chatHistoryTargetProvider.notifier).state = null;
    _ref.read(readingWindowProvider.notifier).state = null;
    final group = _ref.read(currentGroupProvider);
    if (group?.id != null && group?.isLocal == true) {
      _ref.read(chatReadingPositionProvider).save(group!.id!, null);
    }
  }

  @override
  Future<void> loadGroups() async {
    final selection = _selectionVersion;
    try {
      final dbHelper = _ref.read(databaseProvider);
      final groups = await dbHelper.getAllGroups();
      _ref.read(groupsProvider.notifier).setGroups(groups);
      if (selection == _selectionVersion) {
        await loadCurrentGroup();
      }
    } catch (e) {
      Logger.e(_tag, '加载分组失败', e);
    } finally {
      // A failed catalog or latest-group lookup can finish before _showGroup.
      // Once a selection starts it owns the loading flag, including on errors.
      if (selection == _selectionVersion) {
        _ref.read(isInitializingProvider.notifier).state = false;
      }
    }
  }

  // Inactive conversations remain discoverable through the catalog. Opening
  // one explicitly must not silently change the destination of a draft.
  Future<ChatGroup?> _latestVisibleGroup() async {
    final db = _ref.read(databaseProvider);
    final latest = await db.getLatestGroup();
    bool canRestore(ChatGroup group) =>
        _ref.read(chatListPlacementProvider)[group.id] !=
            ChatPlacement.archived &&
        _backendRegistry.availability(group) == ChatBackendAvailability.ready;
    if (latest == null || canRestore(latest)) return latest;
    final groups = await db.getAllGroups();
    return groups.where(canRestore).firstOrNull;
  }

  @override
  Future<void> loadCurrentGroup() async {
    final selection = _selectionVersion;
    try {
      final latestGroup = await _latestVisibleGroup();
      if (selection != _selectionVersion) return;

      final recovery = _ref.read(chatRecoveryRepositoryProvider);
      final opening = recovery.latestOpeningDraft;
      if (opening != null ||
          recovery.read(SessionRuntimeConfigService.draftGroupId, 'draft') !=
              null) {
        await _createDraft(localAgentBackendId, createdAt: opening);
      } else if (latestGroup != null) {
        final now = DateTime.now();
        final lastMessageTime = latestGroup.lastMessageAt;
        final isSameDay = now.year == lastMessageTime.year &&
            now.month == lastMessageTime.month &&
            now.day == lastMessageTime.day;
        final timeDiff = now.difference(lastMessageTime);

        if (!isSameDay && timeDiff.inHours >= 5) {
          await createNewGroup();
        } else {
          await selectGroup(latestGroup);
        }
      } else {
        await createNewGroup();
      }
    } catch (e) {
      Logger.e(_tag, '加载当前分组失败', e);
    }
  }

  @override
  Future<void> createNewGroup() =>
      _createDraft(_defaultBackendId?.call() ?? localAgentBackendId);

  Future<void> _createDraft(String backendId, {DateTime? createdAt}) {
    final groups = _ref.read(groupsProvider);
    final previous = _ref.read(currentGroupProvider);
    final assistantHomeId = _ref.read(assistantHomeGroupIdProvider);
    final fromAssistantHome =
        assistantHomeId != null && previous?.id == assistantHomeId;
    final regularCount = assistantHomeId == null
        ? groups.length
        : groups.where((group) => group.id != assistantHomeId).length;
    final newGroup = ChatGroup(
      createdAt: createdAt,
      title: '新对话 ${regularCount + 1}',
      systemPrompt: (previous == null ||
                  (previous.isLocal && !fromAssistantHome)) &&
              backendId == localAgentBackendId
          ? _ref.read(systemPromptProvider)
          : null,
      backendId: backendId,
      draftHostIdentity: _backendRegistry.hostIdentity(backendId),
    );
    return selectGroup(newGroup);
  }

  Future<void> _selectDraft(ChatGroup newGroup) async {
    final previous = _ref.read(currentGroupProvider);
    final assistantHomeId = _ref.read(assistantHomeGroupIdProvider);
    final fromAssistantHome =
        assistantHomeId != null && previous?.id == assistantHomeId;
    final currentRuntime = fromAssistantHome
        ? null
        : _ref.read(currentSessionRuntimeConfigProvider);
    final selection = _showGroup(newGroup);
    try {
      if (!newGroup.isLocal) return;
      final draftRuntime = await _ref
          .read(sessionRuntimeConfigServiceProvider)
          .createDraftRuntimeIfConfigured(currentRuntime: currentRuntime);
      if (_isSelected(selection, newGroup.id)) {
        _ref.read(currentSessionRuntimeConfigProvider.notifier).state =
            draftRuntime;
      }
    } catch (e) {
      Logger.e(_tag, '创建新分组失败', e);
    } finally {
      if (_isSelected(selection, newGroup.id)) {
        _ref.read(isInitializingProvider.notifier).state = false;
      }
    }
  }

  /// Creates one remote session and stores its binding when its draft is sent.
  Future<ChatGroup> persistExternalDraft(ChatGroup draft, String title) {
    return _externalDrafts[draft] ??= _persistExternalDraft(draft, title);
  }

  Future<ChatGroup> _persistExternalDraft(ChatGroup draft, String title) async {
    try {
      if (draft.id != null || draft.isLocal || !_available(draft)) {
        throw StateError('当前会话不可用');
      }
      final backend = _backendRegistry.resolve(draft.backendId);
      if (backend is! ChatBackendSessionCreator) {
        throw StateError('当前后端不支持创建会话');
      }
      final creator = backend as ChatBackendSessionCreator;
      final backendSessionId =
          _createdExternalSessionIds[draft] ??= await creator.createSession();
      if (!identical(backend, _backendRegistry.lookup(draft.backendId)) ||
          !_available(draft)) {
        throw StateError('原连接已断开');
      }
      final group =
          draft.copyWith(title: title, backendSessionId: backendSessionId);
      if (!_available(group)) throw StateError('无法验证会话归属');
      final id = await _ref.read(databaseProvider).insertGroup(group);
      final persisted = group.copyWith(id: id);
      _ref.read(composerDraftStoreProvider).bindExternalDraft(draft, id);
      _createdExternalSessionIds[draft] = null;
      _ref.read(groupsProvider.notifier).addGroup(persisted);
      if (identical(_ref.read(currentGroupProvider), draft)) {
        _ref.read(currentGroupProvider.notifier).state = persisted;
      }
      return persisted;
    } finally {
      unawaited(_externalDrafts.remove(draft));
    }
  }

  int _showGroup(ChatGroup group) {
    final selection = ++_selectionVersion;
    if (_ref.read(chatHistoryTargetProvider)?.groupId != group.id) {
      _ref.read(chatHistoryTargetProvider.notifier).state = null;
    }
    _isRefreshingHistory = false;
    _ref.read(isInitializingProvider.notifier).state = true;
    _ref.read(isLoadingMoreProvider.notifier).state = false;
    _ref.read(hasMoreMessagesProvider.notifier).state = false;
    if (group.id == null) {
      _ref.read(messagesForGroupProvider(null).notifier).clearMessages();
    }
    _ref.read(currentSessionRuntimeConfigProvider.notifier).state = null;
    _ref.read(systemPromptProvider.notifier).state = group.systemPrompt;
    _ref.read(currentGroupProvider.notifier).state = group;
    return selection;
  }

  bool _isSelected(int selection, int? groupId) =>
      selection == _selectionVersion &&
      _ref.read(currentGroupProvider)?.id == groupId;

  bool _available(ChatGroup group) {
    final reason = _backendRegistry.availability(group).unavailableReason;
    if (reason == null) return true;
    if (group.id != null) {
      _ref.read(chatBackendSessionErrorProvider(group.id!).notifier).state =
          reason;
    }
    return false;
  }

  @override
  Future<void> deleteGroup(int id) async {
    if (!_deletingGroups.add(id)) return;
    var removed = false;
    try {
      final dbHelper = _ref.read(databaseProvider);
      final manager = _ref.read(agentRunManagerProvider);
      final run = manager.mainTurnForGroup(id);
      if (run != null) {
        if (run.phase == AgentRunPhase.suspended) {
          manager.releaseSuspendedTurn(groupId: id, turnId: run.turnId!);
        } else {
          manager.cancel(run.runId);
          await run.done;
        }
      }
      final group = await dbHelper.getGroupById(id);
      await dbHelper.deleteGroup(id);
      removed = true;
      _ref.read(assistantTaskServiceProvider)?.onGroupDeleted(id);
      if (group?.isLocal == true) {
        _ref.read(inAppTaskNoticesProvider.notifier).removeForGroup(id);
      }
      if (group != null && !group.isLocal) {
        final session = chatBackendSessionFor(group);
        final backend = _backendRegistry.availability(group) ==
                ChatBackendAvailability.ready
            ? _backendRegistry.lookup(session.backendId)
            : null;
        _ref
            .read(chatBackendPresentationGenerationProvider(id).notifier)
            .state++;
        if (backend != null && backend is ChatBackendSessionObserver) {
          try {
            await backend.deleteSession(session);
          } catch (_) {
            Logger.w(_tag, 'Remote session observer could not be released');
          }
        }
      }
      final sandbox = _ref.read(fileToolRootServiceProvider);
      if (sandbox != null) {
        try {
          await ApplicationStore.forHost(sandbox).removeGroup(id);
        } catch (_) {
          Logger.w(_tag, 'Could not remove private application data');
        }
      }
      try {
        _ref.read(chatRecoveryRepositoryProvider).remove(id);
        _ref.invalidate(unreadConversationResultIdProvider(id));
        await _ref
            .read(chatListPlacementProvider.notifier)
            .move(id, ChatPlacement.recent);
        await _ref.read(memoryPausedProvider(id).notifier).clear();
      } catch (_) {
        Logger.w(_tag, 'Could not clear saved preferences for removed group');
      }
      _ref.invalidate(followUpDispatchQueueProvider(id));
      _ref.invalidate(fileToolHostAdaptersForGroupProvider(id));
      _ref.invalidate(messagesForGroupProvider(id));
      _ref.invalidate(chatSendStateForGroupProvider(id));
      _ref.invalidate(runtimeAssistantDraftForGroupProvider(id));
      _ref.invalidate(runtimeStreamingPreviewForGroupProvider(id));
      _ref.invalidate(chatBackendHistoryCursorProvider(id));
      _ref.invalidate(chatBackendSessionErrorProvider(id));
      _ref.invalidate(chatBackendPendingInteractionsForSessionProvider(id));
      _ref.read(groupsProvider.notifier).setGroups(
            _ref.read(groupsProvider).where((group) => group.id != id).toList(),
          );

      final currentGroup = _ref.read(currentGroupProvider);
      if (currentGroup?.id != id) {
        _ref.read(composerDraftStoreProvider).remove(id);
        return;
      }

      final selection = _selectionVersion;
      try {
        final latestGroup = await _latestVisibleGroup();
        if (!_isSelected(selection, id)) return;
        if (latestGroup != null) {
          await selectGroup(latestGroup);
        }
      } finally {
        // Keep the editor alive while the replacement session is loading.
        // Never leave a deleted group selected if the lookup itself fails.
        if (_isSelected(selection, id)) {
          await createNewGroup();
        }
        _ref.read(composerDraftStoreProvider).remove(id);
      }
    } catch (e) {
      Logger.e(_tag, '删除分组失败', e);
      if (!removed) rethrow;
    } finally {
      _deletingGroups.remove(id);
    }
  }

  @override
  Future<void> loadMessages() async {
    final groupId = _ref.read(currentGroupProvider)?.id;
    if (groupId == null) return;
    final selection = _selectionVersion;
    final history = ++_historyVersion;
    _isRefreshingHistory = true;
    _ref.read(isLoadingMoreProvider.notifier).state = false;
    final group = _ref.read(currentGroupProvider)!;
    ChatSessionBackend? loadingBackend;

    try {
      Logger.d(_tag, '开始加载历史消息...');
      if (!_available(group)) return;
      if (!group.isLocal) {
        final session = chatBackendSessionFor(group);
        final backend = _backendRegistry.resolve(session.backendId);
        loadingBackend = backend;
        final presentation = RiverpodChatBackendPresentationSink(_ref, session);
        if (backend is ChatBackendSessionObserver) {
          _ref.read(hasMoreMessagesProvider.notifier).state =
              _ref.read(chatBackendHistoryCursorProvider(groupId)) != null;
          (backend as ChatBackendSessionObserver).observeSession(
            session,
            presentation,
          );
          return;
        }
        final page = await backend.loadHistory(
          session,
          limit: _pageSize,
        );
        if (!_isSelected(selection, groupId) ||
            history != _historyVersion ||
            !identical(backend, _backendRegistry.lookup(group.backendId))) {
          return;
        }
        presentation.replaceHistory(page);
        return;
      }
      final dbHelper = _ref.read(databaseProvider);
      final provider = messagesForGroupProvider(groupId);
      final previous = _ref.read(provider);
      final previousById = {
        for (final message in previous) message.id: message
      };
      final target = _ref.read(chatHistoryTargetProvider);
      final anchor = target?.groupId == groupId
          ? target?.messageId
          : _ref.read(chatReadingPositionProvider).get(groupId);
      bool stillReading() => target != null
          ? identical(_ref.read(chatHistoryTargetProvider), target)
          : _ref.read(chatReadingPositionProvider).get(groupId) == anchor;
      // Keep the current turn available even when opening a distant hit.
      // A nearby hit needs just the ordinary latest page.
      final page = dbHelper is LocalChatHistory
          ? await dbHelper.historyPage(groupId, limit: _pageSize)
          : null;
      if (!_isSelected(selection, groupId) || history != _historyVersion) {
        return;
      }
      HistoryWindow? reading;
      if (dbHelper is LocalChatHistory &&
          anchor != null &&
          stillReading() &&
          page!.hasMore &&
          !page.messages.any((m) => m.id == anchor)) {
        reading = await dbHelper.historyWindow(groupId,
            aroundMessageId: anchor, limit: _pageSize);
      }
      if (!_isSelected(selection, groupId) || history != _historyVersion) {
        return;
      }
      // Returning to the latest answer also cancels an implicit restoration,
      // which has no explicit target while the two reads are in flight.
      if (reading != null && !stillReading()) reading = null;
      // A long turn can extend the target window all the way to the live
      // edge. Do not leave the reader detached when there is no next page.
      final atTail = reading != null && !reading.hasNewer;
      final messages = atTail
          ? reading.messages
          : page?.messages ?? await dbHelper.getMessagesByGroup(groupId);
      if (!_isSelected(selection, groupId) || history != _historyVersion) {
        return;
      }
      final hasMore = atTail
          ? reading.hasOlder
          : page?.hasMore ??
              await dbHelper.getGroupMessageCount(groupId) > messages.length;
      if (!_isSelected(selection, groupId) || history != _historyVersion) {
        return;
      }

      final running =
          _ref.read(agentRunManagerProvider).mainTurnForGroup(groupId) != null;
      final merged = {for (final message in messages) message.id: message};
      final unsaved = <ChatMessage>[];
      for (final message in _ref.read(provider)) {
        if (message.id == null) {
          unsaved.add(message);
        } else if ((running && merged.containsKey(message.id)) ||
            !identical(previousById[message.id], message) ||
            !previousById.containsKey(message.id)) {
          merged[message.id] = message;
        }
      }
      final currentTarget = _ref.read(chatHistoryTargetProvider);
      if (currentTarget != null && !identical(currentTarget, target)) return;
      _ref.read(provider.notifier).setMessages([...merged.values, ...unsaved]);
      _ref.read(readingWindowProvider.notifier).state = atTail ? null : reading;
      if (anchor != null &&
          target == null &&
          stillReading() &&
          reading == null &&
          !merged.containsKey(anchor)) {
        _ref.read(chatReadingPositionProvider).save(groupId, null);
      }
      _ref.read(hasMoreMessagesProvider.notifier).state = hasMore;
      Logger.i(_tag, '成功加载 ${messages.length} 条历史消息');
    } catch (e) {
      if (group.isLocal) {
        Logger.e(_tag, '加载历史消息失败', e);
      } else if (_isSelected(selection, groupId) &&
          history == _historyVersion &&
          identical(loadingBackend, _backendRegistry.lookup(group.backendId))) {
        _ref.read(chatBackendSessionErrorProvider(groupId).notifier).state =
            '无法加载远端会话';
      }
    } finally {
      if (_isSelected(selection, groupId) && history == _historyVersion) {
        _isRefreshingHistory = false;
        _ref.read(isInitializingProvider.notifier).state = false;
      }
    }
  }

  @override
  Future<void> loadMoreMessages({bool newer = false}) async {
    final currentGroup = _ref.read(currentGroupProvider);
    if (currentGroup?.id == null || !_available(currentGroup!)) return;
    final groupId = currentGroup.id!;

    final window = _ref.read(readingWindowProvider);
    final canLoad = newer
        ? window?.hasNewer == true
        : window?.hasOlder ?? _ref.read<bool>(hasMoreMessagesProvider);
    if (_isRefreshingHistory || _ref.read(isLoadingMoreProvider) || !canLoad) {
      return;
    }

    final selection = _selectionVersion;
    final history = _historyVersion;
    _ref.read(isLoadingMoreProvider.notifier).state = true;

    try {
      final group = currentGroup;
      if (!group.isLocal) {
        final session = chatBackendSessionFor(group);
        final cursorProvider = chatBackendHistoryCursorProvider(groupId);
        final cursor = _ref.read(cursorProvider);
        if (cursor == null) {
          _ref.read(hasMoreMessagesProvider.notifier).state = false;
          return;
        }
        final backend = _backendRegistry.resolve(session.backendId);
        if (backend is ChatBackendSessionObserver) {
          await (backend as ChatBackendSessionObserver).loadOlderHistory(
            session,
            cursor: cursor,
            limit: _pageSize,
          );
          return;
        }
        final page = await backend.loadHistory(
          session,
          cursor: cursor,
          limit: _pageSize,
        );
        if (!_isSelected(selection, groupId) ||
            history != _historyVersion ||
            !identical(backend, _backendRegistry.lookup(group.backendId)) ||
            _ref.read(cursorProvider) != cursor) {
          return;
        }
        if (page.nextCursor == cursor) {
          _ref.read(cursorProvider.notifier).state = null;
          _ref.read(hasMoreMessagesProvider.notifier).state = false;
          return;
        }
        if (page.messages.isNotEmpty) {
          _ref
              .read(selectedMessagesNotifierProvider)
              .insertMessages(0, page.messages);
        }
        _ref.read(cursorProvider.notifier).state = page.nextCursor;
        _ref.read(hasMoreMessagesProvider.notifier).state = page.hasMore;
        return;
      }
      final dbHelper = _ref.read(databaseProvider);
      final currentCount = _ref.read(messagesProvider).length;
      if (dbHelper is LocalChatHistory) {
        final visible = _ref.read(visibleMessagesProvider);
        final page = newer
            ? await dbHelper.newerHistoryPage(groupId,
                after: visible.last, limit: _pageSize)
            : await dbHelper.historyPage(groupId,
                before: visible.where((m) => m.id != null).firstOrNull,
                limit: _pageSize);
        if (!_isSelected(selection, groupId) ||
            history != _historyVersion ||
            window != _ref.read(readingWindowProvider)) {
          return;
        }
        _mergeHistoryPage(window, page, newer: newer);
        return;
      }
      final totalCount = await dbHelper.getGroupMessageCount(groupId);
      if (!_isSelected(selection, groupId) || history != _historyVersion) {
        return;
      }
      final newMessages = await dbHelper.getMessagesByGroupWithPagination(
        groupId: groupId,
        limit: _pageSize,
        offset: currentCount,
      );
      if (!_isSelected(selection, groupId) || history != _historyVersion) {
        return;
      }

      if (newMessages.isEmpty) {
        _ref.read(hasMoreMessagesProvider.notifier).state = false;
        return;
      }

      _ref
          .read(selectedMessagesNotifierProvider)
          .insertMessages(0, newMessages);
      _ref.read(hasMoreMessagesProvider.notifier).state =
          totalCount > currentCount + newMessages.length;
    } catch (e) {
      Logger.e(_tag, '加载更多消息失败', e);
    } finally {
      if (_isSelected(selection, groupId) && history == _historyVersion) {
        _ref.read(isLoadingMoreProvider.notifier).state = false;
      }
    }
  }

  // Trim only at whole-turn boundaries. The nearest pages on either side
  // stay mounted, so adding a page never evicts the reader's current turn.
  void _mergeHistoryPage(HistoryWindow? window, HistoryPage page,
      {required bool newer}) {
    final live = _ref.read(messagesProvider);
    final previous = window?.messages ?? live;
    final known = previous.map((m) => m.id).toSet();
    final incoming = page.messages.where((m) => !known.contains(m.id)).toList();
    final rows =
        newer ? [...previous, ...incoming] : [...incoming, ...previous];
    var hasOlder = newer ? window!.hasOlder : page.hasMore;
    var hasNewer = newer ? page.hasMore : window != null;
    // A single long incoming turn can exceed the nominal window size.
    // Preserve at least one page on the existing side of the boundary.
    final capacity = math.max(_pageSize * 2, incoming.length + _pageSize);
    if (rows.length > capacity) {
      if (newer) {
        var start = rows.length - capacity;
        while (start > 0 && !LocalChatHistory.startsTurn(rows[start])) {
          start--;
        }
        if (start > 0) {
          rows.removeRange(0, start);
          hasOlder = true;
        }
      } else {
        var end = capacity;
        while (end < rows.length && !LocalChatHistory.startsTurn(rows[end])) {
          end++;
        }
        if (end < rows.length) {
          rows.removeRange(end, rows.length);
          hasNewer = true;
        }
      }
    }
    final reading = _ref.read(readingWindowProvider.notifier);
    if (hasNewer) {
      reading.state = (messages: rows, hasOlder: hasOlder, hasNewer: true);
      return;
    }

    // At the tail prefer the live objects. A send may have arrived during I/O.
    final liveById = {
      for (final message in live)
        if (message.id != null) message.id: message
    };
    final rowIds = rows.map((m) => m.id).toSet();
    final last = rows.lastOrNull;
    _ref.read(selectedMessagesNotifierProvider).setMessages([
      for (final row in rows) liveById[row.id] ?? row,
      for (final message in live)
        if (!rowIds.contains(message.id) &&
            (message.id == null ||
                last == null ||
                compareChatMessagesForTimeline(message, last) > 0))
          message,
    ]);
    reading.state = null;
    _ref.read(hasMoreMessagesProvider.notifier).state = hasOlder;
  }

  @override
  Future<void> selectGroup(ChatGroup group) async {
    if (group.id == null) return _selectDraft(group);
    final selection = _showGroup(group);
    final groupId = group.id!;
    try {
      if (!group.isLocal) {
        await loadMessages();
        return;
      }
      final runtime = await _ref
          .read(sessionRuntimeConfigServiceProvider)
          .loadPersisted(groupId);
      if (!_isSelected(selection, groupId)) return;
      _ref.read(currentSessionRuntimeConfigProvider.notifier).state = runtime;
      final anchor = _ref.read(chatReadingPositionProvider).get(groupId);
      await loadMessages();
      if (anchor == null &&
          _isSelected(selection, groupId) &&
          _ref.read(chatReadingPositionProvider).isFollowingLatest(groupId) &&
          _ref.read(chatHistoryTargetProvider) == null) {
        final unread = _ref.read(unreadConversationResultIdProvider(groupId));
        if (unread != null &&
            _ref
                .read(messagesForGroupProvider(groupId))
                .any((row) => row.id == unread)) {
          _ref
              .read(chatReadingPositionProvider)
              .acknowledgeResult(groupId, unread);
        }
      }
      if (anchor != null &&
          _isSelected(selection, groupId) &&
          _ref.read(chatReadingPositionProvider).get(groupId) == anchor &&
          _ref.read(chatHistoryTargetProvider) == null &&
          _ref.read(visibleMessagesProvider).any((row) => row.id == anchor)) {
        await _ref
            .read(chatHistoryLocatorProvider)
            .openMessage(group, anchor, restoring: true);
      }
    } catch (e) {
      if (_isSelected(selection, groupId)) {
        _ref.read(isInitializingProvider.notifier).state = false;
      }
      rethrow;
    }
  }

  @override
  Future<void> updateCurrentGroupWorkspace(String? workspaceId) async {
    final currentGroup = _ref.read(currentGroupProvider);
    if (currentGroup == null || !currentGroup.isLocal) {
      return;
    }

    final normalizedWorkspaceId =
        workspaceId?.trim().isEmpty ?? true ? null : workspaceId!.trim();
    if (currentGroup.workspaceId == normalizedWorkspaceId) {
      return;
    }

    final updatedGroup =
        currentGroup.copyWith(workspaceId: normalizedWorkspaceId);
    _ref.read(currentGroupProvider.notifier).state = updatedGroup;

    final groups = _ref.read(groupsProvider);
    final nextGroups = groups
        .map(
          (group) => group.id == currentGroup.id ? updatedGroup : group,
        )
        .toList(growable: false);
    _ref.read(groupsProvider.notifier).setGroups(nextGroups);

    if (currentGroup.id != null) {
      await _ref
          .read(databaseProvider)
          .updateGroupWorkspaceId(currentGroup.id!, normalizedWorkspaceId);
    }
  }
}

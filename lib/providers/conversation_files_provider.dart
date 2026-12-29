import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../services/conversation_files.dart';
import '../services/application/application_lifecycle.dart';
import '../storage/local_chat_history.dart';
import 'chat_collection_providers.dart';
import 'chat_dependency_providers.dart';

/// Shared by the active conversation's header and file sheet. Refresh on
/// persisted file changes. File contents are read only when opened or exported.
final conversationFilesProvider = FutureProvider.autoDispose
    .family<List<ConversationFile>, int>((ref, groupId) async {
  final storage = ref.watch(databaseProvider);
  if (storage is! LocalChatHistory) return const [];
  ref.watch(removedAttachmentRevisionProvider(groupId));
  ref.watch(messagesForGroupProvider(groupId).select((messages) =>
      messages.reversed.where(affectsConversationFiles).firstOrNull));
  var disposed = false;
  ref.onDispose(() => disposed = true);
  return loadConversationFiles(storage, groupId, cancelled: () => disposed);
});

/// Resolve references across all pages. Refresh on application mutations,
/// independently of streamed text and read-only tool results.
final applicationLifecycleProvider = FutureProvider.autoDispose
    .family<ApplicationLifecycle?, int>((ref, groupId) async {
  final storage = ref.watch(databaseProvider);
  ref.watch(messagesForGroupProvider(groupId).select((messages) => messages
      .reversed
      .where(ApplicationLifecycle.affectsApplications)
      .firstOrNull));
  if (storage is! LocalChatHistory) return null;
  var disposed = false;
  ref.onDispose(() => disposed = true);
  return loadApplicationLifecycle(storage, groupId, cancelled: () => disposed);
});

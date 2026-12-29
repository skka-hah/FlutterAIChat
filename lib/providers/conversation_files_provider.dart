import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/response/message_content_type.dart';
import '../services/conversation_files.dart';
import '../services/application/application_lifecycle.dart';
import '../storage/local_chat_history.dart';
import 'chat_collection_providers.dart';
import 'chat_dependency_providers.dart';

/// Read on demand. Refresh an open sheet when a new result or attachment
/// is persisted, never for each token of an assistant response.
final conversationFilesProvider = FutureProvider.autoDispose
    .family<List<ConversationFile>, int>((ref, groupId) async {
  final storage = ref.watch(databaseProvider);
  if (storage is! LocalChatHistory) return const [];
  ref.watch(messagesForGroupProvider(groupId).select((messages) => messages
      .reversed
      .where((message) =>
          message.attachments.isNotEmpty ||
          message.contentType == MessageContentType.toolResult)
      .firstOrNull
      ?.id));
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
      .firstOrNull
      ?.id));
  if (storage is! LocalChatHistory) return null;
  var disposed = false;
  ref.onDispose(() => disposed = true);
  return loadApplicationLifecycle(storage, groupId, cancelled: () => disposed);
});

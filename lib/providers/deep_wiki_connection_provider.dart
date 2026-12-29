import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../services/mcp/deep_wiki_connection.dart';
import 'chat_dependency_providers.dart';

/// Shares live authorization between settings and local tool execution.
final deepWikiConnectionProvider = Provider<DeepWikiConnection>((ref) {
  final connection = DeepWikiConnection(settings: ref.watch(appSettingsRepositoryProvider));
  ref.onDispose(connection.close);
  return connection;
});

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../services/mcp/remote_mcp_manager.dart';
import 'chat_dependency_providers.dart';

/// App-scoped manager for user-configured remote Streamable HTTP MCP servers.
final remoteMcpManagerProvider = Provider<RemoteMcpManager>((ref) {
  final manager = RemoteMcpManager(
    settings: ref.watch(appSettingsRepositoryProvider),
  );
  ref.onDispose(manager.dispose);
  return manager;
});

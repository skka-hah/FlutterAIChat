import 'dart:convert';
import 'dart:io';

import '../../models/chat/chat_attachment.dart';
import '../../models/context/planner_context_carrier.dart';

import '../file_tools/agent_path_resolver.dart';
import '../file_tools/file_tool_root_service.dart';

/// Resolves attachment-local agent paths into host-visible files.
class ChatAttachmentHostFileResolver {
  ChatAttachmentHostFileResolver({
    required FileToolRootService rootService,
  }) : _pathResolver = AgentPathResolver(rootService: rootService);

  final AgentPathResolver _pathResolver;

  /// Make ephemeral copies for the current request. Never persist encoded media
  /// in the turn, transcript, or UI, and never resolve arbitrary tool paths.
  Future<List<PlannerContextCarrier>> forRequest(
      List<PlannerContextCarrier> carriers) async {
    final result = <PlannerContextCarrier>[];
    for (final carrier in carriers) {
      if (carrier is! SyntheticCarrier ||
          carrier.role != SyntheticRole.user ||
          carrier.attachments.isEmpty) {
        result.add(carrier);
        continue;
      }
      result.add(SyntheticCarrier.user(carrier.content, attachments: [
        for (final item in carrier.attachments) await _forRequest(item),
      ]));
    }
    return result;
  }

  Future<ChatAttachment> _forRequest(ChatAttachment item) async {
    final path = item.localPath;
    if (path == null ||
        path.contains('\\') ||
        path.contains('/../') ||
        path.contains('/./') ||
        item.providerFileRefJson?['data_url'] != null ||
        !RegExp(r'^/workspaces/[^/]+/attachments/persisted/[^/]+$')
            .hasMatch(path) ||
        !path.endsWith('/${item.localId}_${item.fileName}')) {
      return item;
    }
    final file = resolve(path);
    if (file == null || !await file.exists()) return item;
    final bytes = await file.readAsBytes();
    return item.copyWith(providerFileRefJson: {
      ...?item.providerFileRefJson,
      'data_url': 'data:${item.mimeType};base64,${base64Encode(bytes)}',
    });
  }

  File? resolve(String? localPath) {
    final trimmed = localPath?.trim();
    if (trimmed == null || trimmed.isEmpty) {
      return null;
    }
    if (trimmed.startsWith('file://')) {
      return File(Uri.parse(trimmed).toFilePath());
    }
    if (trimmed.startsWith('/')) {
      if (trimmed.startsWith('/workspaces/') ||
          trimmed.startsWith('/artifacts/') ||
          trimmed.startsWith('/tmp/') ||
          trimmed.startsWith('/memories/')) {
        final resolution = _pathResolver.resolvePath(trimmed, cwd: '/');
        return File(resolution.hostAbsolutePath);
      }
      return File(trimmed);
    }
    return File(trimmed);
  }
}

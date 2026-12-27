import '../../models/chat_group.dart';
import 'chat_backend_contract.dart';

/// Distinguish a missing product capability from a temporarily offline host.
enum ChatBackendAvailability { ready, disconnected, unsupported, invalid }

/// A backend that binds each of its conversations to one specific host.
abstract interface class HostedChatBackend {
  /// Stable identity, independent of the port used for a local connection.
  String get hostIdentity;

  /// Validates an opaque persisted reference without issuing a request.
  ChatBackendAvailability checkBinding(String binding);
}

/// The supported IDs stay fixed. Connection instances may change at runtime.
class ChatBackendRegistry {
  ChatBackendRegistry(
    Iterable<ChatSessionBackend> backends, {
    Set<String> additionalIds = const {},
    ChatSessionBackend? Function(String backendId)? resolveAdditional,
  })  : _resolveAdditional = resolveAdditional,
        _additionalIds = Set.unmodifiable(additionalIds),
        _backends = _buildIndex(backends) {
    if (_additionalIds.any(_backends.containsKey)) {
      throw ArgumentError('chat_backend_id_must_be_unique');
    }
  }

  final Map<String, ChatSessionBackend> _backends;
  final Set<String> _additionalIds;
  final ChatSessionBackend? Function(String backendId)? _resolveAdditional;

  /// Whether the selected product contains this implementation.
  bool supports(String id) =>
      _backends.containsKey(id) || _additionalIds.contains(id);

  /// Never let an extension intercept a different product's backend ID.
  ChatSessionBackend? lookup(String backendId) {
    if (!_additionalIds.contains(backendId)) return _backends[backendId];
    final backend = _resolveAdditional?.call(backendId);
    if (backend != null && backend.backendId != backendId) {
      throw StateError('chat_backend_id_mismatch');
    }
    return backend;
  }

  /// Pins unsent external drafts to the host selected at creation.
  String? hostIdentity(String backendId) {
    final backend = lookup(backendId);
    return backend is HostedChatBackend
        ? (backend as HostedChatBackend).hostIdentity
        : null;
  }

  /// Recheck on every command. A disabled control is not an authorization check.
  ChatBackendAvailability availability(ChatGroup group) {
    final id = group.backendId;
    if (id.trim().isEmpty || (id == localAgentBackendId && !group.isLocal)) {
      return ChatBackendAvailability.invalid;
    }
    if (!supports(id)) return ChatBackendAvailability.unsupported;
    final backend = lookup(id);
    if (backend == null) return ChatBackendAvailability.disconnected;
    if (backend is HostedChatBackend) {
      final hosted = backend as HostedChatBackend;
      if (group.id == null && group.backendSessionId == null) {
        return group.draftHostIdentity == hosted.hostIdentity
            ? ChatBackendAvailability.ready
            : ChatBackendAvailability.disconnected;
      }
      final binding = group.backendSessionId;
      if (binding == null) return ChatBackendAvailability.invalid;
      return hosted.checkBinding(binding);
    }
    return ChatBackendAvailability.ready;
  }

  static Map<String, ChatSessionBackend> _buildIndex(
    Iterable<ChatSessionBackend> backends,
  ) {
    final indexed = <String, ChatSessionBackend>{};
    for (final backend in backends) {
      if (indexed.containsKey(backend.backendId)) {
        throw ArgumentError('chat_backend_id_must_be_unique');
      }
      indexed[backend.backendId] = backend;
    }
    return Map.unmodifiable(indexed);
  }

  /// Resolve the active connection at the time the command is issued.
  ChatSessionBackend resolve(String backendId) {
    final backend = lookup(backendId);
    if (backend == null) {
      throw StateError('chat_backend_not_registered:$backendId');
    }
    return backend;
  }

  bool contains(String backendId) => lookup(backendId) != null;
}

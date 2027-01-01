/// Execution backend categories for shared host capabilities.
///
/// Routing order is deterministic:
/// `nativePlatform` -> `pureDart` -> `dynamicExtension` -> `remoteMcp`.
enum CapabilityBackendKind {
  nativePlatform,
  dynamicExtension,
  remoteMcp,
  pureDart,
}

/// Deterministic routing tier for [CapabilityBackendKind] (lower runs first).
int capabilityBackendTierOrder(CapabilityBackendKind kind) {
  return switch (kind) {
    CapabilityBackendKind.nativePlatform => 0,
    CapabilityBackendKind.pureDart => 1,
    CapabilityBackendKind.dynamicExtension => 2,
    CapabilityBackendKind.remoteMcp => 3,
  };
}

/// Outcome of probing whether a [CapabilityProvider] can serve a request.
sealed class CapabilityAvailability {
  const CapabilityAvailability();
}

/// Provider can execute immediately on the current host.
final class CapabilityReady extends CapabilityAvailability {
  const CapabilityReady(this.backend, {this.detail});

  final CapabilityBackendKind backend;
  final String? detail;

  @override
  String toString() =>
      'CapabilityReady(backend: ${backend.name}, detail: $detail)';
}

/// Capability requires an on-demand, user-confirmed non-executable asset.
final class CapabilityInstallable extends CapabilityAvailability {
  const CapabilityInstallable({
    required this.assetId,
    required this.version,
    required this.sizeBytes,
    required this.description,
  });

  final String assetId;
  final String version;
  final int sizeBytes;
  final String description;

  @override
  String toString() =>
      'CapabilityInstallable(assetId: $assetId, version: $version, '
      'sizeBytes: $sizeBytes)';
}

/// Capability can be delegated to an already-configured remote MCP server.
final class CapabilityRemoteAvailable extends CapabilityAvailability {
  const CapabilityRemoteAvailable({
    required this.serverName,
    required this.toolName,
  });

  final String serverName;
  final String toolName;

  @override
  String toString() =>
      'CapabilityRemoteAvailable(serverName: $serverName, toolName: $toolName)';
}

/// Capability is unavailable on this host with an honest limitation reason.
final class CapabilityUnsupported extends CapabilityAvailability {
  const CapabilityUnsupported(this.reason);

  final String reason;

  @override
  String toString() => 'CapabilityUnsupported($reason)';
}

/// Single backend implementation for a shared host capability.
abstract interface class CapabilityProvider<TRequest, TResult> {
  /// Backend tier this provider belongs to.
  CapabilityBackendKind get backendKind;

  /// Relative priority within the same [backendKind] (higher runs first).
  int get priority;

  /// Probes whether this provider can satisfy [request] on the current host.
  Future<CapabilityAvailability> checkAvailability(TRequest request);

  /// Executes [request] when [checkAvailability] returned [CapabilityReady].
  Future<TResult> execute(
    TRequest request, {
    bool Function()? isCancelled,
  });
}

/// Result of routing a request through [CapabilityRouter].
sealed class CapabilityRouteResult<TResult> {
  const CapabilityRouteResult();
}

/// A ready provider executed the request successfully.
final class CapabilityRouteSuccess<TResult>
    extends CapabilityRouteResult<TResult> {
  const CapabilityRouteSuccess({
    required this.value,
    required this.backend,
    this.detail,
  });

  final TResult value;
  final CapabilityBackendKind backend;
  final String? detail;
}

/// No ready provider could run; carries the best actionable availability status.
final class CapabilityRouteUnavailable<TResult>
    extends CapabilityRouteResult<TResult> {
  const CapabilityRouteUnavailable({
    required this.availability,
    this.probed = const <CapabilityAvailability>[],
  });

  final CapabilityAvailability availability;
  final List<CapabilityAvailability> probed;
}

/// Deterministic router that evaluates registered [CapabilityProvider]s in
/// backend-tier and priority order.
///
/// Order: `nativePlatform` -> `pureDart` -> `dynamicExtension` -> `remoteMcp`,
/// then descending [CapabilityProvider.priority], then registration order.
class CapabilityRouter<TRequest, TResult> {
  CapabilityRouter({
    required List<CapabilityProvider<TRequest, TResult>> providers,
  }) : _orderedProviders = _sortProviders(providers);

  final List<CapabilityProvider<TRequest, TResult>> _orderedProviders;

  /// Registered providers in deterministic evaluation order.
  List<CapabilityProvider<TRequest, TResult>> get providers =>
      _orderedProviders;

  /// Probes providers in order and returns the first [CapabilityReady] or the
  /// most actionable non-ready status (`installable` -> `remoteAvailable` ->
  /// `unsupported`).
  Future<CapabilityAvailability> checkAvailability(TRequest request) async {
    final (_, availability, _) = await _probe(request);
    return availability;
  }

  /// Evaluates providers in deterministic order, executes the highest-priority
  /// [CapabilityReady] provider, or returns [CapabilityRouteUnavailable] with
  /// the best actionable status and honest host limitation details.
  Future<CapabilityRouteResult<TResult>> execute(
    TRequest request, {
    bool Function()? isCancelled,
  }) async {
    if (isCancelled?.call() == true) {
      return const CapabilityRouteUnavailable(
        availability: CapabilityUnsupported('cancelled'),
      );
    }

    final (readyProvider, availability, probed) = await _probe(
      request,
      isCancelled: isCancelled,
    );

    if (isCancelled?.call() == true) {
      return CapabilityRouteUnavailable(
        availability: const CapabilityUnsupported('cancelled'),
        probed: List<CapabilityAvailability>.unmodifiable(probed),
      );
    }

    if (readyProvider == null || availability is! CapabilityReady) {
      return CapabilityRouteUnavailable(
        availability: availability,
        probed: List<CapabilityAvailability>.unmodifiable(probed),
      );
    }

    final value = await readyProvider.execute(
      request,
      isCancelled: isCancelled,
    );
    return CapabilityRouteSuccess<TResult>(
      value: value,
      backend: availability.backend,
      detail: availability.detail,
    );
  }

  Future<
      (
        CapabilityProvider<TRequest, TResult>?,
        CapabilityAvailability,
        List<CapabilityAvailability>,
      )> _probe(
    TRequest request, {
    bool Function()? isCancelled,
  }) async {
    if (_orderedProviders.isEmpty) {
      return (
        null,
        const CapabilityUnsupported(
          'No capability provider is registered on this host.',
        ),
        const <CapabilityAvailability>[],
      );
    }

    final probed = <CapabilityAvailability>[];
    CapabilityInstallable? firstInstallable;
    CapabilityRemoteAvailable? firstRemote;
    final unsupportedReasons = <String>[];

    for (final provider in _orderedProviders) {
      if (isCancelled?.call() == true) {
        return (
          null,
          const CapabilityUnsupported('cancelled'),
          probed,
        );
      }

      CapabilityAvailability status;
      try {
        status = await provider.checkAvailability(request);
      } catch (error) {
        status = CapabilityUnsupported(
          '${provider.backendKind.name} availability probe failed: $error',
        );
      }
      probed.add(status);

      switch (status) {
        case CapabilityReady():
          return (provider, status, probed);
        case CapabilityInstallable():
          firstInstallable ??= status;
        case CapabilityRemoteAvailable():
          firstRemote ??= status;
        case CapabilityUnsupported(:final reason):
          final trimmed = reason.trim();
          if (trimmed.isNotEmpty && !unsupportedReasons.contains(trimmed)) {
            unsupportedReasons.add(trimmed);
          }
      }
    }

    if (firstInstallable != null) {
      return (null, firstInstallable, probed);
    }
    if (firstRemote != null) {
      return (null, firstRemote, probed);
    }

    final reason = unsupportedReasons.isEmpty
        ? 'Capability is unsupported on this host.'
        : unsupportedReasons.join(' | ');
    return (null, CapabilityUnsupported(reason), probed);
  }

  static List<CapabilityProvider<TRequest, TResult>> _sortProviders<TRequest,
      TResult>(
    List<CapabilityProvider<TRequest, TResult>> providers,
  ) {
    final indexed = <(int, CapabilityProvider<TRequest, TResult>)>[
      for (var i = 0; i < providers.length; i++) (i, providers[i]),
    ];
    indexed.sort((a, b) {
      final tierCompare = capabilityBackendTierOrder(a.$2.backendKind)
          .compareTo(capabilityBackendTierOrder(b.$2.backendKind));
      if (tierCompare != 0) return tierCompare;
      final priorityCompare = b.$2.priority.compareTo(a.$2.priority);
      if (priorityCompare != 0) return priorityCompare;
      return a.$1.compareTo(b.$1);
    });
    return List<CapabilityProvider<TRequest, TResult>>.unmodifiable(
      indexed.map((entry) => entry.$2),
    );
  }
}

import 'dart:async';
import 'dart:math';

import 'package:flutter/services.dart';

import 'geo_coord_transform.dart';

/// Requested accuracy level for on-demand host location lookups.
enum LocationPrecision {
  coarse('coarse'),
  precise('precise');

  const LocationPrecision(this.wireValue);

  final String wireValue;

  static LocationPrecision? tryParse(String? raw) {
    if (raw == null) {
      return null;
    }
    switch (raw.trim().toLowerCase()) {
      case 'coarse':
        return LocationPrecision.coarse;
      case 'precise':
        return LocationPrecision.precise;
      default:
        return null;
    }
  }
}

/// Read-only authorization and location-service state reported by the host.
enum LocationPermissionState {
  grantedPrecise('granted_precise'),
  grantedCoarse('granted_coarse'),
  denied('denied'),
  permanentlyDenied('permanently_denied'),
  serviceDisabled('service_disabled'),
  unsupported('unsupported');

  const LocationPermissionState(this.wireValue);

  final String wireValue;

  static LocationPermissionState parse(String? raw) {
    switch (raw?.trim().toLowerCase()) {
      case 'granted_precise':
        return LocationPermissionState.grantedPrecise;
      case 'granted_coarse':
        return LocationPermissionState.grantedCoarse;
      case 'denied':
        return LocationPermissionState.denied;
      case 'permanently_denied':
      case 'permission_permanently_denied':
        return LocationPermissionState.permanentlyDenied;
      case 'service_disabled':
      case 'location_services_disabled':
        return LocationPermissionState.serviceDisabled;
      case 'unsupported':
      case 'unavailable':
      default:
        return LocationPermissionState.unsupported;
    }
  }
}

/// Normalized outcome status returned by [HostLocationService.getCurrentLocation].
enum LocationReadStatus {
  ok('ok'),
  permissionDenied('permission_denied'),
  permissionPermanentlyDenied('permission_permanently_denied'),
  locationServicesDisabled('location_services_disabled'),
  timeout('timeout'),
  cancelled('cancelled'),
  busy('busy'),
  unavailable('unavailable'),
  failed('failed');

  const LocationReadStatus(this.wireValue);

  final String wireValue;
}

/// Optional reverse-geocoded administrative area metadata attached to a fix.
class LocationAdminArea {
  const LocationAdminArea({
    this.countryCode,
    this.country,
    this.province,
    this.city,
    this.district,
  });

  final String? countryCode;
  final String? country;
  final String? province;
  final String? city;
  final String? district;

  bool get isEmpty =>
      countryCode == null &&
      country == null &&
      province == null &&
      city == null &&
      district == null;

  Map<String, dynamic> toJson() => <String, dynamic>{
        if (countryCode != null) 'countryCode': countryCode,
        if (country != null) 'country': country,
        if (province != null) 'province': province,
        if (city != null) 'city': city,
        if (district != null) 'district': district,
      };

  static LocationAdminArea? tryFromMap(Map<Object?, Object?> raw) {
    final area = LocationAdminArea(
      countryCode: _optionalTrimmedString(raw['countryCode']),
      country: _optionalTrimmedString(raw['country']),
      province: _optionalTrimmedString(raw['province']),
      city: _optionalTrimmedString(raw['city']),
      district: _optionalTrimmedString(raw['district']),
    );
    return area.isEmpty ? null : area;
  }
}

/// Single ephemeral location fix normalized by [HostLocationService].
class LocationSnapshot {
  const LocationSnapshot({
    required this.coordinate,
    required this.effectivePrecision,
    required this.capturedAt,
    this.accuracyMeters,
    this.stale = false,
    this.adminArea,
  });

  final GeoCoordinate coordinate;
  final LocationPrecision effectivePrecision;
  final DateTime capturedAt;
  final double? accuracyMeters;
  final bool stale;
  final LocationAdminArea? adminArea;

  double get latitude => coordinate.latitude;
  double get longitude => coordinate.longitude;
  GeoCoordSystem get coordSystem => coordinate.coordSystem;

  Map<String, dynamic> toJson() => <String, dynamic>{
        'latitude': latitude,
        'longitude': longitude,
        'coordSystem': coordSystem.wireValue,
        if (accuracyMeters != null) 'accuracyMeters': accuracyMeters,
        'effectivePrecision': effectivePrecision.wireValue,
        'capturedAt': capturedAt.toUtc().toIso8601String(),
        'stale': stale,
        if (adminArea != null && !adminArea!.isEmpty)
          'adminArea': adminArea!.toJson(),
      };
}

/// Normalized result returned by [HostLocationService.getCurrentLocation].
class LocationReadOutcome {
  const LocationReadOutcome({
    required this.status,
    this.snapshot,
    this.message,
  });

  final LocationReadStatus status;
  final LocationSnapshot? snapshot;
  final String? message;

  bool get isOk => status == LocationReadStatus.ok && snapshot != null;
}

/// Function signature used by Agent tool handlers and UI callers to fetch a
/// single on-demand location fix.
typedef CurrentLocationReader = Future<LocationReadOutcome> Function({
  LocationPrecision precision,
  bool allowPermissionPrompt,
  bool includeAdminArea,
  Duration timeout,
  Future<void>? cancelTrigger,
  bool Function()? isOwnerActive,
});

/// Shared on-demand host location service backed by `ai_chat/host_tools`.
///
/// Enforces:
/// - Single-shot on-demand retrieval (no background location tracking)
/// - Coarse coordinate truncation to 2 decimal places as a Dart-side safeguard
/// - Timeout, cancellation, single-flight interactive lock, and ownership guards
/// - Normalized error codes across Android, iOS, and unsupported hosts
class HostLocationService {
  static const String channelName = 'ai_chat/host_tools';
  static const String permissionStateMethod = 'getLocationPermissionState';
  static const String getCurrentLocationMethod = 'getCurrentLocation';
  static const String cancelLocationRequestMethod = 'cancelLocationRequest';

  static const Duration minTimeout = Duration(seconds: 3);
  static const Duration defaultTimeout = Duration(seconds: 10);
  static const Duration maxTimeout = Duration(seconds: 15);
  static const double minCoarseAccuracyMeters = 1000.0;

  HostLocationService({
    MethodChannel channel = const MethodChannel(channelName),
    DateTime Function()? nowProvider,
    String Function()? requestIdGenerator,
  })  : _channel = channel,
        _nowProvider = nowProvider ?? _defaultNowUtc,
        _requestIdGenerator = requestIdGenerator ?? _generateRequestId;

  final MethodChannel _channel;
  final DateTime Function() _nowProvider;
  final String Function() _requestIdGenerator;

  String? _activeInteractiveRequestId;
  final Set<String> _activeRequestIds = <String>{};

  /// Queries current location permission and service status without triggering
  /// any OS permission prompt.
  Future<LocationPermissionState> getPermissionState() async {
    try {
      final response = await _channel.invokeMapMethod<Object?, Object?>(
        permissionStateMethod,
      );
      if (response == null) {
        return LocationPermissionState.unsupported;
      }
      return LocationPermissionState.parse(
        _optionalTrimmedString(response['status']),
      );
    } on MissingPluginException {
      return LocationPermissionState.unsupported;
    } on PlatformException catch (error) {
      return LocationPermissionState.parse(error.code);
    } catch (_) {
      return LocationPermissionState.unsupported;
    }
  }

  /// Acquires one ephemeral location snapshot from the host platform.
  ///
  /// When [allowPermissionPrompt] is `false` (for example in background worker
  /// flows), the host must never display an OS permission dialog and returns
  /// [LocationReadStatus.permissionDenied] if permission is not already granted.
  Future<LocationReadOutcome> getCurrentLocation({
    LocationPrecision precision = LocationPrecision.coarse,
    bool allowPermissionPrompt = true,
    bool includeAdminArea = true,
    Duration timeout = defaultTimeout,
    Future<void>? cancelTrigger,
    bool Function()? isOwnerActive,
  }) async {
    if (isOwnerActive != null && !isOwnerActive()) {
      return const LocationReadOutcome(
        status: LocationReadStatus.cancelled,
        message: 'location_request_cancelled',
      );
    }

    if (allowPermissionPrompt && _activeInteractiveRequestId != null) {
      return const LocationReadOutcome(
        status: LocationReadStatus.busy,
        message: 'location_request_in_progress',
      );
    }

    final clampedTimeout = _clampTimeout(timeout);
    final requestId = _requestIdGenerator();
    _activeRequestIds.add(requestId);
    if (allowPermissionPrompt) {
      _activeInteractiveRequestId = requestId;
    }

    final completer = Completer<LocationReadOutcome>();
    var finished = false;
    Timer? timer;

    void finish(LocationReadOutcome outcome, {required bool cancelNative}) {
      if (finished) {
        return;
      }
      finished = true;
      timer?.cancel();
      _activeRequestIds.remove(requestId);
      if (_activeInteractiveRequestId == requestId) {
        _activeInteractiveRequestId = null;
      }
      if (cancelNative) {
        unawaited(_cancelNativeRequest(requestId));
      }
      if (!completer.isCompleted) {
        completer.complete(outcome);
      }
    }

    timer = Timer(clampedTimeout, () {
      finish(
        const LocationReadOutcome(
          status: LocationReadStatus.timeout,
          message: 'location_timeout',
        ),
        cancelNative: true,
      );
    });

    if (cancelTrigger != null) {
      unawaited(
        cancelTrigger.then<void>((_) {
          finish(
            const LocationReadOutcome(
              status: LocationReadStatus.cancelled,
              message: 'location_request_cancelled',
            ),
            cancelNative: true,
          );
        }, onError: (_) {
          finish(
            const LocationReadOutcome(
              status: LocationReadStatus.cancelled,
              message: 'location_request_cancelled',
            ),
            cancelNative: true,
          );
        }),
      );
    }

    unawaited(_invokeNativeLocation(
      requestId: requestId,
      precision: precision,
      timeoutMillis: clampedTimeout.inMilliseconds,
      allowPermissionPrompt: allowPermissionPrompt,
      includeAdminArea: includeAdminArea,
      isOwnerActive: isOwnerActive,
      onResult: (outcome) => finish(outcome, cancelNative: false),
    ));

    return completer.future;
  }

  /// Explicitly requests native cancellation for [requestId].
  Future<bool> cancelRequest(String requestId) async {
    _activeRequestIds.remove(requestId);
    if (_activeInteractiveRequestId == requestId) {
      _activeInteractiveRequestId = null;
    }
    return _cancelNativeRequest(requestId);
  }

  Future<void> _invokeNativeLocation({
    required String requestId,
    required LocationPrecision precision,
    required int timeoutMillis,
    required bool allowPermissionPrompt,
    required bool includeAdminArea,
    required bool Function()? isOwnerActive,
    required void Function(LocationReadOutcome outcome) onResult,
  }) async {
    try {
      final response = await _channel.invokeMapMethod<Object?, Object?>(
        getCurrentLocationMethod,
        <String, Object?>{
          'requestId': requestId,
          'precision': precision.wireValue,
          'timeoutMillis': timeoutMillis,
          'allowPermissionPrompt': allowPermissionPrompt,
          'includeAdminArea': includeAdminArea,
        },
      );
      if (!_activeRequestIds.contains(requestId)) {
        // Request timed out or was cancelled; silently discard late callback.
        return;
      }
      if (isOwnerActive != null && !isOwnerActive()) {
        onResult(
          const LocationReadOutcome(
            status: LocationReadStatus.cancelled,
            message: 'location_owner_inactive',
          ),
        );
        return;
      }
      onResult(_parseLocationResponse(response, requestedPrecision: precision));
    } on MissingPluginException {
      if (!_activeRequestIds.contains(requestId)) {
        return;
      }
      onResult(
        const LocationReadOutcome(
          status: LocationReadStatus.unavailable,
          message: 'location_plugin_unavailable',
        ),
      );
    } on PlatformException catch (error) {
      if (!_activeRequestIds.contains(requestId)) {
        return;
      }
      onResult(_mapPlatformException(error));
    } catch (error) {
      if (!_activeRequestIds.contains(requestId)) {
        return;
      }
      onResult(
        LocationReadOutcome(
          status: LocationReadStatus.failed,
          message: error.toString(),
        ),
      );
    }
  }

  Future<bool> _cancelNativeRequest(String requestId) async {
    try {
      final response = await _channel.invokeMapMethod<Object?, Object?>(
        cancelLocationRequestMethod,
        <String, Object?>{'requestId': requestId},
      );
      return response?['cancelled'] == true;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    } catch (_) {
      return false;
    }
  }

  LocationReadOutcome _parseLocationResponse(
    Map<Object?, Object?>? response, {
    required LocationPrecision requestedPrecision,
  }) {
    if (response == null) {
      return const LocationReadOutcome(
        status: LocationReadStatus.failed,
        message: 'empty_response',
      );
    }
    final statusRaw = _optionalTrimmedString(response['status']);
    final message = _optionalTrimmedString(response['message']);
    switch (statusRaw) {
      case 'ok':
        return _parseSuccessSnapshot(
          response,
          requestedPrecision: requestedPrecision,
          message: message,
        );
      case 'permission_denied':
        return LocationReadOutcome(
          status: LocationReadStatus.permissionDenied,
          message: message ?? 'location_permission_denied',
        );
      case 'permission_permanently_denied':
      case 'permanently_denied':
        return LocationReadOutcome(
          status: LocationReadStatus.permissionPermanentlyDenied,
          message: message ?? 'location_permission_permanently_denied',
        );
      case 'location_services_disabled':
      case 'service_disabled':
        return LocationReadOutcome(
          status: LocationReadStatus.locationServicesDisabled,
          message: message ?? 'location_services_disabled',
        );
      case 'timeout':
        return LocationReadOutcome(
          status: LocationReadStatus.timeout,
          message: message ?? 'location_timeout',
        );
      case 'cancelled':
        return LocationReadOutcome(
          status: LocationReadStatus.cancelled,
          message: message ?? 'location_request_cancelled',
        );
      case 'busy':
        return LocationReadOutcome(
          status: LocationReadStatus.busy,
          message: message ?? 'location_request_in_progress',
        );
      case 'unavailable':
      case 'unsupported':
        return LocationReadOutcome(
          status: LocationReadStatus.unavailable,
          message: message ?? 'location_unavailable',
        );
      default:
        return LocationReadOutcome(
          status: LocationReadStatus.failed,
          message: message ?? 'location_read_failed',
        );
    }
  }

  LocationReadOutcome _parseSuccessSnapshot(
    Map<Object?, Object?> response, {
    required LocationPrecision requestedPrecision,
    String? message,
  }) {
    final rawLat = response['latitude'];
    final rawLng = response['longitude'];
    if (rawLat is! num || rawLng is! num) {
      return const LocationReadOutcome(
        status: LocationReadStatus.failed,
        message: 'invalid_coordinates',
      );
    }
    final lat = rawLat.toDouble();
    final lng = rawLng.toDouble();
    if (!GeoCoordTransform.isValidLatLng(lat, lng)) {
      return const LocationReadOutcome(
        status: LocationReadStatus.failed,
        message: 'invalid_coordinates',
      );
    }

    final coordSystem =
        GeoCoordSystem.tryParse(_optionalTrimmedString(response['coordSystem'])) ??
            GeoCoordSystem.wgs84;
    final nativePrecision = LocationPrecision.tryParse(
          _optionalTrimmedString(response['effectivePrecision']),
        ) ??
        requestedPrecision;

    // Enforce coarse downgrade when either requested or effective precision is coarse.
    final effectivePrecision = requestedPrecision == LocationPrecision.coarse ||
            nativePrecision == LocationPrecision.coarse
        ? LocationPrecision.coarse
        : LocationPrecision.precise;

    var coordinate = GeoCoordinate(
      latitude: lat,
      longitude: lng,
      coordSystem: coordSystem,
    );
    double? accuracyMeters = response['accuracyMeters'] is num
        ? (response['accuracyMeters'] as num).toDouble()
        : null;
    if (accuracyMeters != null && (!accuracyMeters.isFinite || accuracyMeters < 0)) {
      accuracyMeters = null;
    }

    if (effectivePrecision == LocationPrecision.coarse) {
      coordinate = coordinate.toCoarse(fractionDigits: 2);
      accuracyMeters = accuracyMeters == null ||
              accuracyMeters < minCoarseAccuracyMeters
          ? minCoarseAccuracyMeters
          : accuracyMeters;
    }

    final capturedAtRaw = _optionalTrimmedString(response['capturedAt']);
    final capturedAt = (capturedAtRaw != null
            ? DateTime.tryParse(capturedAtRaw)
            : null) ??
        _nowProvider();
    final stale = response['stale'] == true;
    final rawAdmin = response['adminArea'];
    final adminArea = rawAdmin is Map<Object?, Object?>
        ? LocationAdminArea.tryFromMap(rawAdmin)
        : null;

    return LocationReadOutcome(
      status: LocationReadStatus.ok,
      snapshot: LocationSnapshot(
        coordinate: coordinate,
        effectivePrecision: effectivePrecision,
        capturedAt: capturedAt.toUtc(),
        accuracyMeters: accuracyMeters,
        stale: stale,
        adminArea: adminArea,
      ),
      message: message,
    );
  }

  LocationReadOutcome _mapPlatformException(PlatformException error) {
    final code = error.code.trim().toLowerCase();
    final message = _optionalTrimmedString(error.message) ??
        (code.isNotEmpty ? code : 'location_platform_error');
    switch (code) {
      case 'permission_denied':
        return LocationReadOutcome(
          status: LocationReadStatus.permissionDenied,
          message: message,
        );
      case 'permission_permanently_denied':
      case 'permanently_denied':
        return LocationReadOutcome(
          status: LocationReadStatus.permissionPermanentlyDenied,
          message: message,
        );
      case 'location_services_disabled':
      case 'service_disabled':
        return LocationReadOutcome(
          status: LocationReadStatus.locationServicesDisabled,
          message: message,
        );
      case 'timeout':
        return LocationReadOutcome(
          status: LocationReadStatus.timeout,
          message: message,
        );
      case 'cancelled':
        return LocationReadOutcome(
          status: LocationReadStatus.cancelled,
          message: message,
        );
      case 'busy':
        return LocationReadOutcome(
          status: LocationReadStatus.busy,
          message: message,
        );
      case 'unavailable':
      case 'unsupported':
        return LocationReadOutcome(
          status: LocationReadStatus.unavailable,
          message: message,
        );
      default:
        return LocationReadOutcome(
          status: LocationReadStatus.failed,
          message: message,
        );
    }
  }

  static Duration _clampTimeout(Duration timeout) {
    if (timeout < minTimeout) {
      return minTimeout;
    }
    if (timeout > maxTimeout) {
      return maxTimeout;
    }
    return timeout;
  }

  static DateTime _defaultNowUtc() => DateTime.now().toUtc();

  static final Random _random = Random();

  static String _generateRequestId() {
    final buffer = StringBuffer('loc_');
    for (var i = 0; i < 16; i++) {
      buffer.write(_random.nextInt(16).toRadixString(16));
    }
    return buffer.toString();
  }
}

String? _optionalTrimmedString(Object? value) {
  if (value is! String) {
    return null;
  }
  final trimmed = value.trim();
  return trimmed.isEmpty ? null : trimmed;
}

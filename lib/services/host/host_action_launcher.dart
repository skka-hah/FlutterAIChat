import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';
import 'package:url_launcher/url_launcher.dart' as url_launcher;

import '../location/geo_coord_transform.dart';

/// Normalized status for real-world host actions launched by user interaction.
enum HostActionStatus {
  launched,
  cancelled,
  invalidInput,
  unsupported,
  failed,
}

/// Result returned by [HostActionLauncher] methods.
class HostActionResult {
  const HostActionResult({
    required this.status,
    this.errorCode,
    this.userMessage,
    this.launchedUri,
    this.usedProvider,
  });

  final HostActionStatus status;
  final String? errorCode;
  final String? userMessage;
  final Uri? launchedUri;
  final ExternalMapProvider? usedProvider;

  bool get isLaunched => status == HostActionStatus.launched;
}

/// Supported external map providers for navigation and place inspection.
enum ExternalMapProvider {
  amap,
  baidu,
  appleMaps,
  googleMaps,
  systemGeo,
  webFallback,
}

/// Travel mode hint passed to external map navigation apps when supported.
enum MapNavigationMode {
  auto,
  driving,
  walking,
  transit,
  cycling,
}

/// Single event entry used for RFC 5545 `.ics` calendar export.
class IcsCalendarEvent {
  const IcsCalendarEvent({
    required this.title,
    required this.startAt,
    this.endAt,
    this.location,
    this.description,
    this.allDay = false,
    this.uid,
    this.timeZoneId,
  });

  final String title;
  final DateTime startAt;
  final DateTime? endAt;
  final String? location;
  final String? description;
  final bool allDay;
  final String? uid;

  /// Optional IANA time zone ID (e.g. `Asia/Shanghai`). When omitted, start and
  /// end timestamps are emitted in UTC (`Z`).
  final String? timeZoneId;
}

/// Sealed real-world action request consumed by [HostActionLauncher.launch].
sealed class HostActionRequest {
  const HostActionRequest();
}

final class HostDialAction extends HostActionRequest {
  const HostDialAction({required this.phoneNumber});
  final String phoneNumber;
}

final class HostEmailAction extends HostActionRequest {
  const HostEmailAction({
    required this.to,
    this.subject,
    this.body,
  });
  final String to;
  final String? subject;
  final String? body;
}

final class HostSmsAction extends HostActionRequest {
  const HostSmsAction({
    required this.phoneNumber,
    this.body,
  });
  final String phoneNumber;
  final String? body;
}

final class HostMapNavigationAction extends HostActionRequest {
  const HostMapNavigationAction({
    required this.label,
    this.address,
    this.coordinate,
    this.query,
    this.mode = MapNavigationMode.auto,
    this.preferredProvider,
  });

  final String label;
  final String? address;
  final GeoCoordinate? coordinate;
  final String? query;
  final MapNavigationMode mode;
  final ExternalMapProvider? preferredProvider;
}

final class HostOpenPlaceAction extends HostActionRequest {
  const HostOpenPlaceAction({
    required this.label,
    this.address,
    this.coordinate,
    this.query,
    this.preferredProvider,
  });

  final String label;
  final String? address;
  final GeoCoordinate? coordinate;
  final String? query;
  final ExternalMapProvider? preferredProvider;
}

final class HostStartTimerAction extends HostActionRequest {
  const HostStartTimerAction({
    required this.durationSeconds,
    this.label,
  });

  final int durationSeconds;
  final String? label;
}

final class HostExportIcsAction extends HostActionRequest {
  const HostExportIcsAction({
    required this.events,
    this.fileName,
    this.subject,
    this.sharePositionOrigin,
  });

  final List<IcsCalendarEvent> events;
  final String? fileName;
  final String? subject;
  final Rect? sharePositionOrigin;
}

typedef UrlCanLaunchChecker = Future<bool> Function(Uri uri);
typedef UrlLauncherCallback = Future<bool> Function(
  Uri uri, {
  url_launcher.LaunchMode mode,
});
typedef IcsFileShareCallback = Future<ShareResultStatus> Function({
  required String filePath,
  required String fileName,
  String? subject,
  Rect? sharePositionOrigin,
});
typedef TempDirectoryProvider = Future<Directory> Function();

/// Unified Standard host launcher for real-world user-triggered actions:
/// - External map navigation & place inspection with automatic coordinate
///   conversion (`WGS-84` / `GCJ-02` / `BD-09`)
/// - Communication composers (`tel:`, `mailto:`, `sms:`) with strict validation
/// - Android system countdown timer (`AlarmClock.ACTION_SET_TIMER`, `EXTRA_SKIP_UI = false`)
/// - RFC 5545 `.ics` single/batch calendar export via share sheet with temp file cleanup
class HostActionLauncher {
  static const String hostToolsChannelName = 'ai_chat/host_tools';
  static const String androidPackageId = 'com.skka.ai_chat';
  static const int maxLabelRunes = 120;
  static const int maxEmailTextChars = 8000;
  static const int maxSmsBodyChars = 2000;
  static const int maxTimerSeconds = 86400;
  static const int maxTimerLabelChars = 120;

  HostActionLauncher({
    UrlCanLaunchChecker? canLaunchUrl,
    UrlLauncherCallback? launchUrl,
    MethodChannel hostToolsChannel = const MethodChannel(hostToolsChannelName),
    IcsFileShareCallback? shareIcsFile,
    TempDirectoryProvider? tempDirectoryProvider,
    TargetPlatform? platformOverride,
    bool? isWebOverride,
    DateTime Function()? nowProvider,
  })  : _canLaunchUrl = canLaunchUrl ?? url_launcher.canLaunchUrl,
        _launchUrl = launchUrl ?? _defaultLaunchUrl,
        _hostToolsChannel = hostToolsChannel,
        _shareIcsFile = shareIcsFile ?? _defaultShareIcsFile,
        _tempDirectoryProvider =
            tempDirectoryProvider ?? getTemporaryDirectory,
        _platformOverride = platformOverride,
        _isWebOverride = isWebOverride,
        _nowProvider = nowProvider ?? _defaultNowUtc;

  final UrlCanLaunchChecker _canLaunchUrl;
  final UrlLauncherCallback _launchUrl;
  final MethodChannel _hostToolsChannel;
  final IcsFileShareCallback _shareIcsFile;
  final TempDirectoryProvider _tempDirectoryProvider;
  final TargetPlatform? _platformOverride;
  final bool? _isWebOverride;
  final DateTime Function() _nowProvider;

  bool get _isWeb => _isWebOverride ?? kIsWeb;
  TargetPlatform get _platform => _platformOverride ?? defaultTargetPlatform;

  /// Dispatches any [HostActionRequest] to the corresponding action handler.
  Future<HostActionResult> launch(HostActionRequest request) {
    return switch (request) {
      HostDialAction(:final phoneNumber) => openPhoneDialer(phoneNumber),
      HostEmailAction(:final to, :final subject, :final body) =>
        openEmailComposer(to: to, subject: subject, body: body),
      HostSmsAction(:final phoneNumber, :final body) =>
        openSmsComposer(phone: phoneNumber, body: body),
      HostMapNavigationAction(
        :final label,
        :final address,
        :final coordinate,
        :final query,
        :final mode,
        :final preferredProvider,
      ) =>
        openMapNavigation(
          label: label,
          address: address,
          coordinate: coordinate,
          query: query,
          mode: mode,
          preferredProvider: preferredProvider,
        ),
      HostOpenPlaceAction(
        :final label,
        :final address,
        :final coordinate,
        :final query,
        :final preferredProvider,
      ) =>
        openMapPlace(
          label: label,
          address: address,
          coordinate: coordinate,
          query: query,
          preferredProvider: preferredProvider,
        ),
      HostStartTimerAction(:final durationSeconds, :final label) =>
        setCountdownTimer(seconds: durationSeconds, label: label),
      HostExportIcsAction(
        :final events,
        :final fileName,
        :final subject,
        :final sharePositionOrigin,
      ) =>
        shareIcsEvents(
          events,
          fileName: fileName,
          subject: subject,
          sharePositionOrigin: sharePositionOrigin,
        ),
    };
  }

  /// Probes external map providers available on the current host platform.
  Future<List<ExternalMapProvider>> detectAvailableMapProviders() async {
    if (_isWeb) {
      return const <ExternalMapProvider>[ExternalMapProvider.webFallback];
    }
    final candidates = switch (_platform) {
      TargetPlatform.android => const <ExternalMapProvider>[
          ExternalMapProvider.amap,
          ExternalMapProvider.baidu,
          ExternalMapProvider.googleMaps,
          ExternalMapProvider.systemGeo,
          ExternalMapProvider.webFallback,
        ],
      TargetPlatform.iOS => const <ExternalMapProvider>[
          ExternalMapProvider.appleMaps,
          ExternalMapProvider.amap,
          ExternalMapProvider.baidu,
          ExternalMapProvider.googleMaps,
          ExternalMapProvider.webFallback,
        ],
      _ => const <ExternalMapProvider>[ExternalMapProvider.webFallback],
    };

    final available = <ExternalMapProvider>[];
    for (final provider in candidates) {
      if (provider == ExternalMapProvider.webFallback) {
        available.add(provider);
        continue;
      }
      final probeUri = _probeUriForProvider(provider, _platform);
      if (probeUri == null) {
        continue;
      }
      try {
        if (await _canLaunchUrl(probeUri)) {
          available.add(provider);
        }
      } catch (_) {
        // Treat probe errors as unavailable and continue probing fallbacks.
      }
    }
    return available;
  }

  /// Launches turn-by-turn / route navigation in an external map app.
  Future<HostActionResult> openMapNavigation({
    required String label,
    String? address,
    GeoCoordinate? coordinate,
    String? query,
    MapNavigationMode mode = MapNavigationMode.auto,
    ExternalMapProvider? preferredProvider,
    bool allowFallback = true,
  }) {
    return _openMap(
      isNavigation: true,
      label: label,
      address: address,
      coordinate: coordinate,
      query: query,
      mode: mode,
      preferredProvider: preferredProvider,
      allowFallback: allowFallback,
    );
  }

  /// Opens a place pin or keyword search in an external map app.
  Future<HostActionResult> openMapPlace({
    required String label,
    String? address,
    GeoCoordinate? coordinate,
    String? query,
    ExternalMapProvider? preferredProvider,
    bool allowFallback = true,
  }) {
    return _openMap(
      isNavigation: false,
      label: label,
      address: address,
      coordinate: coordinate,
      query: query,
      mode: MapNavigationMode.auto,
      preferredProvider: preferredProvider,
      allowFallback: allowFallback,
    );
  }

  /// Builds the target URI for [provider], automatically converting
  /// [coordinate] into the provider's expected coordinate reference system:
  /// - `amap`: GCJ-02
  /// - `baidu`: BD-09
  /// - `appleMaps` / `googleMaps`: GCJ-02 inside mainland China, WGS-84 outside
  /// - `systemGeo`: WGS-84
  /// - `webFallback`: AMap Web (GCJ-02) inside mainland China, OSM (WGS-84) outside
  static Uri buildMapUri({
    required ExternalMapProvider provider,
    required TargetPlatform platform,
    required bool isNavigation,
    String label = '',
    String? address,
    GeoCoordinate? coordinate,
    String? query,
    MapNavigationMode mode = MapNavigationMode.auto,
  }) {
    final cleanLabel = _sanitizeSingleLine(label, maxRunes: maxLabelRunes);
    final cleanAddress =
        _sanitizeSingleLine(address ?? '', maxRunes: maxLabelRunes);
    final explicitQuery =
        _sanitizeSingleLine(query ?? '', maxRunes: maxLabelRunes);
    final fallbackQuery = explicitQuery.isNotEmpty
        ? explicitQuery
        : <String>[
            if (cleanLabel.isNotEmpty) cleanLabel,
            if (cleanAddress.isNotEmpty && cleanAddress != cleanLabel)
              cleanAddress,
          ].join(' ');

    if (coordinate != null) {
      GeoCoordTransform.validateLatLng(
        coordinate.latitude,
        coordinate.longitude,
      );
    } else if (fallbackQuery.isEmpty) {
      throw ArgumentError('Either a valid coordinate or place query is required');
    }

    final displayName = cleanLabel.isNotEmpty ? cleanLabel : fallbackQuery;

    switch (provider) {
      case ExternalMapProvider.amap:
        return _buildAmapUri(
          platform: platform,
          isNavigation: isNavigation,
          name: displayName,
          query: fallbackQuery,
          coordinate: coordinate?.convertTo(GeoCoordSystem.gcj02),
          mode: mode,
        );
      case ExternalMapProvider.baidu:
        return _buildBaiduUri(
          isNavigation: isNavigation,
          name: displayName,
          address: cleanAddress,
          query: fallbackQuery,
          coordinate: coordinate?.convertTo(GeoCoordSystem.bd09),
          mode: mode,
        );
      case ExternalMapProvider.appleMaps:
        return _buildAppleMapsUri(
          isNavigation: isNavigation,
          name: displayName,
          query: fallbackQuery,
          coordinate: _convertForRegionAdaptiveProvider(coordinate),
          mode: mode,
        );
      case ExternalMapProvider.googleMaps:
        return _buildGoogleMapsUri(
          platform: platform,
          isNavigation: isNavigation,
          query: fallbackQuery,
          coordinate: _convertForRegionAdaptiveProvider(coordinate),
          mode: mode,
        );
      case ExternalMapProvider.systemGeo:
        return _buildSystemGeoUri(
          name: displayName,
          query: fallbackQuery,
          coordinate: coordinate?.convertTo(GeoCoordSystem.wgs84),
        );
      case ExternalMapProvider.webFallback:
        return _buildWebFallbackUri(
          isNavigation: isNavigation,
          name: displayName,
          query: fallbackQuery,
          coordinate: coordinate,
          mode: mode,
        );
    }
  }

  /// Opens the system phone dialer with a validated `tel:` URI.
  /// Never initiates a direct call without user confirmation.
  Future<HostActionResult> openPhoneDialer(String phone) async {
    final sanitized = _sanitizePhoneNumber(phone);
    if (sanitized == null) {
      return const HostActionResult(
        status: HostActionStatus.invalidInput,
        errorCode: 'invalid_phone_number',
        userMessage: '电话号码格式无效',
      );
    }
    final uri = Uri(scheme: 'tel', path: sanitized);
    return _launchExternalUri(
      uri,
      unsupportedCode: 'dialer_unsupported',
      unsupportedMessage: '当前设备不支持打开拨号盘',
    );
  }

  /// Opens the default email composer prefilled with recipient, subject, and body.
  Future<HostActionResult> openEmailComposer({
    required String to,
    String? subject,
    String? body,
  }) async {
    final normalizedTo = to.trim();
    if (!_isValidEmail(normalizedTo)) {
      return const HostActionResult(
        status: HostActionStatus.invalidInput,
        errorCode: 'invalid_email',
        userMessage: '邮箱地址格式无效',
      );
    }
    final cleanSubject = subject?.replaceAll(RegExp(r'[\r\n]+'), ' ').trim();
    final cleanBody = body?.trim();
    if ((cleanSubject != null && cleanSubject.length > maxEmailTextChars) ||
        (cleanBody != null && cleanBody.length > maxEmailTextChars)) {
      return const HostActionResult(
        status: HostActionStatus.invalidInput,
        errorCode: 'email_content_too_long',
        userMessage: '邮件内容过长，无法直接拉起邮件客户端',
      );
    }

    final queryParts = <String>[
      if (cleanSubject != null && cleanSubject.isNotEmpty)
        'subject=${Uri.encodeComponent(cleanSubject)}',
      if (cleanBody != null && cleanBody.isNotEmpty)
        'body=${Uri.encodeComponent(cleanBody)}',
    ];
    final uri = Uri(
      scheme: 'mailto',
      path: normalizedTo,
      query: queryParts.isEmpty ? null : queryParts.join('&'),
    );
    return _launchExternalUri(
      uri,
      unsupportedCode: 'email_unsupported',
      unsupportedMessage: '未找到可用的邮件客户端',
    );
  }

  /// Opens the system SMS composer prefilled with recipient and optional body.
  Future<HostActionResult> openSmsComposer({
    required String phone,
    String? body,
  }) async {
    final sanitized = _sanitizePhoneNumber(phone);
    if (sanitized == null) {
      return const HostActionResult(
        status: HostActionStatus.invalidInput,
        errorCode: 'invalid_phone_number',
        userMessage: '短信收件人号码格式无效',
      );
    }
    final cleanBody = body?.trim();
    if (cleanBody != null && cleanBody.length > maxSmsBodyChars) {
      return const HostActionResult(
        status: HostActionStatus.invalidInput,
        errorCode: 'sms_body_too_long',
        userMessage: '短信正文过长，请精简后再试',
      );
    }
    final query = (cleanBody != null && cleanBody.isNotEmpty)
        ? 'body=${Uri.encodeComponent(cleanBody)}'
        : null;
    final uri = Uri(scheme: 'sms', path: sanitized, query: query);
    return _launchExternalUri(
      uri,
      unsupportedCode: 'sms_unsupported',
      unsupportedMessage: '当前设备不支持打开短信编辑',
    );
  }

  /// Starts a system countdown timer on Android via `ai_chat/host_tools`
  /// (`set_timer` -> `AlarmClock.ACTION_SET_TIMER` with `EXTRA_SKIP_UI = false`).
  ///
  /// Explicitly returns [HostActionStatus.unsupported] on iOS and other platforms.
  Future<HostActionResult> setCountdownTimer({
    required int seconds,
    String? label,
  }) async {
    if (seconds < 1 || seconds > maxTimerSeconds) {
      return const HostActionResult(
        status: HostActionStatus.invalidInput,
        errorCode: 'invalid_timer_duration',
        userMessage: '倒计时时长需在 1 秒到 24 小时之间',
      );
    }
    final cleanLabel = label == null
        ? null
        : _sanitizeSingleLine(label, maxRunes: maxTimerLabelChars);
    if (label != null && label.trim().length > maxTimerLabelChars) {
      return const HostActionResult(
        status: HostActionStatus.invalidInput,
        errorCode: 'timer_label_too_long',
        userMessage: '倒计时标签过长',
      );
    }

    if (_isWeb || _platform != TargetPlatform.android) {
      final isIos = !_isWeb && _platform == TargetPlatform.iOS;
      return HostActionResult(
        status: HostActionStatus.unsupported,
        errorCode: isIos ? 'ios_timer_unsupported' : 'timer_unsupported',
        userMessage: isIos
            ? 'iOS 暂不支持从应用内直接启动系统倒计时，建议改用提醒事项'
            : '当前平台不支持直接启动系统倒计时',
      );
    }

    try {
      final response = await _hostToolsChannel.invokeMapMethod<Object?, Object?>(
        'launchHostIntent',
        <String, Object?>{
          'action': 'set_timer',
          'arguments': <String, Object?>{
            'lengthSeconds': seconds,
            if (cleanLabel != null && cleanLabel.isNotEmpty)
              'message': cleanLabel,
            'skipUi': false,
          },
        },
      );
      final status = response?['status'] as String?;
      final message = response?['message'] as String?;
      switch (status) {
        case 'launched':
          return const HostActionResult(status: HostActionStatus.launched);
        case 'unavailable':
          return HostActionResult(
            status: HostActionStatus.unsupported,
            errorCode: message ?? 'timer_app_unavailable',
            userMessage: '未找到支持倒计时的系统时钟应用',
          );
        default:
          return HostActionResult(
            status: HostActionStatus.failed,
            errorCode: message ?? 'timer_launch_failed',
            userMessage: '启动系统倒计时失败',
          );
      }
    } on MissingPluginException {
      return const HostActionResult(
        status: HostActionStatus.unsupported,
        errorCode: 'missing_host_bridge',
        userMessage: '当前环境不支持系统倒计时',
      );
    } on PlatformException catch (error) {
      return HostActionResult(
        status: HostActionStatus.failed,
        errorCode: error.code.isNotEmpty ? error.code : 'timer_platform_error',
        userMessage: '启动系统倒计时失败',
      );
    } catch (_) {
      return const HostActionResult(
        status: HostActionStatus.failed,
        errorCode: 'timer_launch_failed',
        userMessage: '启动系统倒计时失败',
      );
    }
  }

  /// Generates RFC 5545 compliant `.ics` content for one or more calendar events.
  ///
  /// Applies RFC 5545 text escaping (`\`, `;`, `,`, newlines), supports UTC and
  /// TZID timestamps as well as all-day events, uses CRLF (`\r\n`) line endings,
  /// and folds lines at 75 UTF-8 octets without splitting multi-byte runes.
  static String buildIcsContent(
    List<IcsCalendarEvent> events, {
    DateTime? now,
  }) {
    if (events.isEmpty) {
      throw ArgumentError.value(events, 'events', 'At least one event is required');
    }
    final dtStamp = _formatIcsUtc((now ?? DateTime.now()).toUtc());
    final lines = <String>[
      'BEGIN:VCALENDAR',
      'VERSION:2.0',
      'PRODID:-//Skka//FlutterAIChat//EN',
      'CALSCALE:GREGORIAN',
      'METHOD:PUBLISH',
    ];

    for (var i = 0; i < events.length; i++) {
      final event = events[i];
      final title = event.title.trim();
      if (title.isEmpty) {
        throw ArgumentError('Event at index $i must have a non-empty title');
      }
      final endAt = event.endAt ??
          (event.allDay
              ? DateTime(
                  event.startAt.year,
                  event.startAt.month,
                  event.startAt.day + 1,
                )
              : event.startAt.add(const Duration(hours: 1)));
      if (endAt.isBefore(event.startAt)) {
        throw ArgumentError('Event "$title" endAt must not be before startAt');
      }

      final tzid = event.timeZoneId?.trim();
      if (tzid != null &&
          tzid.isNotEmpty &&
          !RegExp(r'^[A-Za-z0-9_./+-]{1,64}$').hasMatch(tzid)) {
        throw ArgumentError('Invalid timeZoneId "$tzid"');
      }

      final uid = (event.uid != null && event.uid!.trim().isNotEmpty)
          ? _sanitizeSingleLine(event.uid!, maxRunes: 120)
          : 'aichat-${event.startAt.toUtc().millisecondsSinceEpoch}-$i@skka.local';

      lines.add('BEGIN:VEVENT');
      lines.add('UID:$uid');
      lines.add('DTSTAMP:$dtStamp');
      if (event.allDay) {
        final effectiveEnd = _isSameCalendarDate(event.startAt, endAt)
            ? DateTime(endAt.year, endAt.month, endAt.day + 1)
            : endAt;
        lines.add('DTSTART;VALUE=DATE:${_formatIcsDate(event.startAt)}');
        lines.add('DTEND;VALUE=DATE:${_formatIcsDate(effectiveEnd)}');
      } else if (tzid != null && tzid.isNotEmpty) {
        lines.add('DTSTART;TZID=$tzid:${_formatIcsLocal(event.startAt)}');
        lines.add('DTEND;TZID=$tzid:${_formatIcsLocal(endAt)}');
      } else {
        lines.add('DTSTART:${_formatIcsUtc(event.startAt.toUtc())}');
        lines.add('DTEND:${_formatIcsUtc(endAt.toUtc())}');
      }
      lines.add('SUMMARY:${_escapeIcsText(title)}');
      final location = event.location?.trim();
      if (location != null && location.isNotEmpty) {
        lines.add('LOCATION:${_escapeIcsText(location)}');
      }
      final description = event.description?.trim();
      if (description != null && description.isNotEmpty) {
        lines.add('DESCRIPTION:${_escapeIcsText(description)}');
      }
      lines.add('END:VEVENT');
    }

    lines.add('END:VCALENDAR');
    return '${lines.map(_foldIcsLine).join('\r\n')}\r\n';
  }

  /// Writes one or more events to a temporary `.ics` file, invokes the host
  /// share sheet, and deletes the temporary file in a `finally` block.
  Future<HostActionResult> shareIcsEvents(
    List<IcsCalendarEvent> events, {
    String? fileName,
    String? subject,
    Rect? sharePositionOrigin,
  }) async {
    final String content;
    try {
      content = buildIcsContent(events, now: _nowProvider());
    } on ArgumentError catch (error) {
      return HostActionResult(
        status: HostActionStatus.invalidInput,
        errorCode: 'invalid_ics_event',
        userMessage: error.message?.toString() ?? '日程信息无效，无法导出',
      );
    }

    if (_isWeb) {
      return const HostActionResult(
        status: HostActionStatus.unsupported,
        errorCode: 'ics_share_unsupported',
        userMessage: '当前平台暂不支持分享 .ics 日程文件',
      );
    }

    File? tempFile;
    try {
      final tempDir = await _tempDirectoryProvider();
      final safeName = _sanitizeIcsFileName(fileName ?? events.first.title);
      final uniquePrefix = _nowProvider().microsecondsSinceEpoch;
      tempFile = File(
        '${tempDir.path}${Platform.pathSeparator}aichat_${uniquePrefix}_$safeName',
      );
      await tempFile.writeAsBytes(utf8.encode(content), flush: true);

      final shareStatus = await _shareIcsFile(
        filePath: tempFile.path,
        fileName: safeName,
        subject: subject ?? events.first.title.trim(),
        sharePositionOrigin: sharePositionOrigin,
      );

      return switch (shareStatus) {
        ShareResultStatus.success =>
          const HostActionResult(status: HostActionStatus.launched),
        ShareResultStatus.dismissed =>
          const HostActionResult(status: HostActionStatus.cancelled),
        ShareResultStatus.unavailable => const HostActionResult(
            status: HostActionStatus.unsupported,
            errorCode: 'ics_share_unavailable',
            userMessage: '当前设备不支持分享日程文件',
          ),
      };
    } catch (_) {
      return const HostActionResult(
        status: HostActionStatus.failed,
        errorCode: 'ics_export_failed',
        userMessage: '导出日程文件失败',
      );
    } finally {
      if (tempFile != null) {
        try {
          if (await tempFile.exists()) {
            await tempFile.delete();
          }
        } on FileSystemException {
          // Best-effort cleanup; OS temp cache also reclaims orphaned files.
        }
      }
    }
  }

  Future<HostActionResult> _openMap({
    required bool isNavigation,
    required String label,
    required String? address,
    required GeoCoordinate? coordinate,
    required String? query,
    required MapNavigationMode mode,
    required ExternalMapProvider? preferredProvider,
    required bool allowFallback,
  }) async {
    if (coordinate != null && !coordinate.isValid) {
      return const HostActionResult(
        status: HostActionStatus.invalidInput,
        errorCode: 'invalid_coordinates',
        userMessage: '地点坐标无效',
      );
    }

    final cleanLabel = _sanitizeSingleLine(label, maxRunes: maxLabelRunes);
    final cleanAddress =
        _sanitizeSingleLine(address ?? '', maxRunes: maxLabelRunes);
    final cleanQuery =
        _sanitizeSingleLine(query ?? '', maxRunes: maxLabelRunes);
    if (coordinate == null &&
        cleanLabel.isEmpty &&
        cleanAddress.isEmpty &&
        cleanQuery.isEmpty) {
      return const HostActionResult(
        status: HostActionStatus.invalidInput,
        errorCode: 'missing_map_target',
        userMessage: '缺少地点名称或有效坐标',
      );
    }

    final candidates = _resolveMapCandidates(
      preferredProvider: preferredProvider,
      allowFallback: allowFallback,
    );

    for (final provider in candidates) {
      final uri = buildMapUri(
        provider: provider,
        platform: _platform,
        isNavigation: isNavigation,
        label: cleanLabel,
        address: cleanAddress,
        coordinate: coordinate,
        query: cleanQuery,
        mode: mode,
      );
      final isHttp = uri.scheme == 'https' || uri.scheme == 'http';
      try {
        if (!isHttp) {
          final canLaunch = await _canLaunchUrl(uri);
          if (!canLaunch) {
            continue;
          }
        }
        final launched = await _launchUrl(
          uri,
          mode: url_launcher.LaunchMode.externalApplication,
        );
        if (launched) {
          return HostActionResult(
            status: HostActionStatus.launched,
            launchedUri: uri,
            usedProvider: provider,
          );
        }
      } catch (_) {
        // Continue to next candidate in fallback chain.
      }
    }

    return const HostActionResult(
      status: HostActionStatus.unsupported,
      errorCode: 'map_app_unavailable',
      userMessage: '未找到可用的地图应用',
    );
  }

  List<ExternalMapProvider> _resolveMapCandidates({
    required ExternalMapProvider? preferredProvider,
    required bool allowFallback,
  }) {
    final ordered = <ExternalMapProvider>[];
    void addUnique(ExternalMapProvider provider) {
      if (!ordered.contains(provider)) {
        ordered.add(provider);
      }
    }

    if (preferredProvider != null) {
      addUnique(preferredProvider);
      if (!allowFallback) {
        return ordered;
      }
    }

    if (_isWeb) {
      addUnique(ExternalMapProvider.webFallback);
      return ordered;
    }

    switch (_platform) {
      case TargetPlatform.android:
        addUnique(ExternalMapProvider.systemGeo);
        addUnique(ExternalMapProvider.webFallback);
      case TargetPlatform.iOS:
        addUnique(ExternalMapProvider.appleMaps);
        addUnique(ExternalMapProvider.webFallback);
      default:
        addUnique(ExternalMapProvider.webFallback);
    }
    return ordered;
  }

  Future<HostActionResult> _launchExternalUri(
    Uri uri, {
    required String unsupportedCode,
    required String unsupportedMessage,
  }) async {
    try {
      final canLaunch = await _canLaunchUrl(uri);
      if (!canLaunch) {
        return HostActionResult(
          status: HostActionStatus.unsupported,
          errorCode: unsupportedCode,
          userMessage: unsupportedMessage,
        );
      }
      final launched = await _launchUrl(
        uri,
        mode: url_launcher.LaunchMode.externalApplication,
      );
      if (!launched) {
        return HostActionResult(
          status: HostActionStatus.unsupported,
          errorCode: unsupportedCode,
          userMessage: unsupportedMessage,
        );
      }
      return HostActionResult(
        status: HostActionStatus.launched,
        launchedUri: uri,
      );
    } catch (_) {
      return HostActionResult(
        status: HostActionStatus.failed,
        errorCode: '${unsupportedCode}_failed',
        userMessage: unsupportedMessage,
      );
    }
  }

  static Uri? _probeUriForProvider(
    ExternalMapProvider provider,
    TargetPlatform platform,
  ) {
    return switch (provider) {
      ExternalMapProvider.amap => Uri.parse(
          platform == TargetPlatform.iOS
              ? 'iosamap://poi?name=map'
              : 'androidamap://poi?keywords=map',
        ),
      ExternalMapProvider.baidu =>
        Uri.parse('baidumap://map/geocoder?address=map&src=$androidPackageId'),
      ExternalMapProvider.appleMaps => Uri.parse('https://maps.apple.com/?q=map'),
      ExternalMapProvider.googleMaps => Uri.parse(
          platform == TargetPlatform.iOS
              ? 'comgooglemaps://?q=map'
              : 'https://www.google.com/maps/search/?api=1&query=map',
        ),
      ExternalMapProvider.systemGeo => Uri.parse('geo:0,0?q=map'),
      ExternalMapProvider.webFallback =>
        Uri.parse('https://www.openstreetmap.org/'),
    };
  }

  static GeoCoordinate? _convertForRegionAdaptiveProvider(
    GeoCoordinate? coordinate,
  ) {
    if (coordinate == null) {
      return null;
    }
    final wgs = coordinate.convertTo(GeoCoordSystem.wgs84);
    if (GeoCoordTransform.isInMainlandChina(wgs.latitude, wgs.longitude)) {
      return wgs.convertTo(GeoCoordSystem.gcj02);
    }
    return wgs;
  }

  static Uri _buildAmapUri({
    required TargetPlatform platform,
    required bool isNavigation,
    required String name,
    required String query,
    required GeoCoordinate? coordinate,
    required MapNavigationMode mode,
  }) {
    final isIos = platform == TargetPlatform.iOS;
    if (coordinate == null) {
      return isIos
          ? Uri.parse(
              'iosamap://poi?sourceApplication=ai_chat&name=${Uri.encodeQueryComponent(query)}',
            )
          : Uri.parse(
              'androidamap://poi?sourceApplication=ai_chat&keywords=${Uri.encodeQueryComponent(query)}',
            );
    }
    final lat = _fmtCoord(coordinate.latitude);
    final lng = _fmtCoord(coordinate.longitude);
    final encodedName = Uri.encodeQueryComponent(name);
    if (!isNavigation) {
      final scheme = isIos ? 'iosamap' : 'androidamap';
      return Uri.parse(
        '$scheme://viewMap?sourceApplication=ai_chat&poiname=$encodedName&lat=$lat&lon=$lng&dev=0',
      );
    }
    final t = switch (mode) {
      MapNavigationMode.transit => '1',
      MapNavigationMode.walking => '2',
      MapNavigationMode.cycling => '3',
      MapNavigationMode.driving || MapNavigationMode.auto => '0',
    };
    return isIos
        ? Uri.parse(
            'iosamap://path?sourceApplication=ai_chat&dlat=$lat&dlon=$lng&dname=$encodedName&dev=0&t=$t',
          )
        : Uri.parse(
            'androidamap://route/plan/?sourceApplication=ai_chat&dlat=$lat&dlon=$lng&dname=$encodedName&dev=0&t=$t',
          );
  }

  static Uri _buildBaiduUri({
    required bool isNavigation,
    required String name,
    required String address,
    required String query,
    required GeoCoordinate? coordinate,
    required MapNavigationMode mode,
  }) {
    if (coordinate == null) {
      return Uri.parse(
        'baidumap://map/geocoder?address=${Uri.encodeQueryComponent(query)}&src=$androidPackageId',
      );
    }
    final lat = _fmtCoord(coordinate.latitude);
    final lng = _fmtCoord(coordinate.longitude);
    if (!isNavigation) {
      final title = Uri.encodeQueryComponent(name);
      final content =
          Uri.encodeQueryComponent(address.isNotEmpty ? address : name);
      return Uri.parse(
        'baidumap://map/marker?location=$lat,$lng&title=$title&content=$content&coord_type=bd09ll&src=$androidPackageId',
      );
    }
    final baiduMode = switch (mode) {
      MapNavigationMode.walking => 'walking',
      MapNavigationMode.transit => 'transit',
      MapNavigationMode.cycling => 'riding',
      MapNavigationMode.driving || MapNavigationMode.auto => 'driving',
    };
    final destination = Uri.encodeQueryComponent('name:$name|latlng:$lat,$lng');
    return Uri.parse(
      'baidumap://map/direction?destination=$destination&coord_type=bd09ll&mode=$baiduMode&src=$androidPackageId',
    );
  }

  static Uri _buildAppleMapsUri({
    required bool isNavigation,
    required String name,
    required String query,
    required GeoCoordinate? coordinate,
    required MapNavigationMode mode,
  }) {
    if (coordinate == null) {
      return Uri.parse(
        'https://maps.apple.com/?q=${Uri.encodeQueryComponent(query)}',
      );
    }
    final lat = _fmtCoord(coordinate.latitude);
    final lng = _fmtCoord(coordinate.longitude);
    final encodedName = Uri.encodeQueryComponent(name);
    if (!isNavigation) {
      return Uri.parse(
        'https://maps.apple.com/?ll=$lat,$lng&q=$encodedName',
      );
    }
    final dirflg = switch (mode) {
      MapNavigationMode.driving => '&dirflg=d',
      MapNavigationMode.walking || MapNavigationMode.cycling => '&dirflg=w',
      MapNavigationMode.transit => '&dirflg=r',
      MapNavigationMode.auto => '',
    };
    return Uri.parse(
      'https://maps.apple.com/?daddr=$lat,$lng&q=$encodedName$dirflg',
    );
  }

  static Uri _buildGoogleMapsUri({
    required TargetPlatform platform,
    required bool isNavigation,
    required String query,
    required GeoCoordinate? coordinate,
    required MapNavigationMode mode,
  }) {
    if (coordinate == null) {
      return Uri.parse(
        'https://www.google.com/maps/search/?api=1&query=${Uri.encodeQueryComponent(query)}',
      );
    }
    final lat = _fmtCoord(coordinate.latitude);
    final lng = _fmtCoord(coordinate.longitude);
    if (!isNavigation) {
      return Uri.parse(
        'https://www.google.com/maps/search/?api=1&query=$lat,$lng',
      );
    }
    final travelMode = switch (mode) {
      MapNavigationMode.driving => 'driving',
      MapNavigationMode.walking => 'walking',
      MapNavigationMode.transit => 'transit',
      MapNavigationMode.cycling => 'bicycling',
      MapNavigationMode.auto => null,
    };
    if (platform == TargetPlatform.iOS) {
      final modeParam =
          travelMode != null ? '&directionsmode=$travelMode' : '';
      return Uri.parse('comgooglemaps://?daddr=$lat,$lng$modeParam');
    }
    final modeParam = travelMode != null ? '&travelmode=$travelMode' : '';
    return Uri.parse(
      'https://www.google.com/maps/dir/?api=1&destination=$lat,$lng$modeParam',
    );
  }

  static Uri _buildSystemGeoUri({
    required String name,
    required String query,
    required GeoCoordinate? coordinate,
  }) {
    if (coordinate == null) {
      return Uri.parse('geo:0,0?q=${Uri.encodeQueryComponent(query)}');
    }
    final lat = _fmtCoord(coordinate.latitude);
    final lng = _fmtCoord(coordinate.longitude);
    if (name.isEmpty) {
      return Uri.parse('geo:$lat,$lng');
    }
    final labelQuery = Uri.encodeQueryComponent('$lat,$lng($name)');
    return Uri.parse('geo:$lat,$lng?q=$labelQuery');
  }

  static Uri _buildWebFallbackUri({
    required bool isNavigation,
    required String name,
    required String query,
    required GeoCoordinate? coordinate,
    required MapNavigationMode mode,
  }) {
    if (coordinate == null) {
      return Uri.parse(
        'https://www.openstreetmap.org/search?query=${Uri.encodeQueryComponent(query)}',
      );
    }
    final wgs = coordinate.convertTo(GeoCoordSystem.wgs84);
    if (GeoCoordTransform.isInMainlandChina(wgs.latitude, wgs.longitude)) {
      final gcj = wgs.convertTo(GeoCoordSystem.gcj02);
      final lat = _fmtCoord(gcj.latitude);
      final lng = _fmtCoord(gcj.longitude);
      final encodedName = Uri.encodeQueryComponent(name);
      if (!isNavigation) {
        return Uri.parse(
          'https://uri.amap.com/marker?position=$lng,$lat&name=$encodedName&coordinate=gaode',
        );
      }
      final amapMode = switch (mode) {
        MapNavigationMode.walking => 'walk',
        MapNavigationMode.transit => 'bus',
        MapNavigationMode.cycling => 'ride',
        MapNavigationMode.driving || MapNavigationMode.auto => 'car',
      };
      return Uri.parse(
        'https://uri.amap.com/navigation?to=$lng,$lat,$encodedName&mode=$amapMode&coordinate=gaode',
      );
    }
    final lat = _fmtCoord(wgs.latitude);
    final lng = _fmtCoord(wgs.longitude);
    if (!isNavigation) {
      return Uri.parse(
        'https://www.openstreetmap.org/?mlat=$lat&mlon=$lng#map=16/$lat/$lng',
      );
    }
    return Uri.parse(
      'https://www.openstreetmap.org/directions?to=$lat%2C$lng',
    );
  }

  static String? _sanitizePhoneNumber(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty || !RegExp(r'^[+\d\s\-().#*]+$').hasMatch(trimmed)) {
      return null;
    }
    final stripped = trimmed.replaceAll(RegExp(r'[\s\-()]'), '');
    if (stripped.isEmpty || stripped.length > 32) {
      return null;
    }
    // Plus sign is only allowed as the leading international prefix.
    if (stripped.indexOf('+', 1) != -1) {
      return null;
    }
    final digitCount = RegExp(r'\d').allMatches(stripped).length;
    if (digitCount < 3) {
      return null;
    }
    return stripped;
  }

  static bool _isValidEmail(String email) {
    if (email.isEmpty || email.length > 254) {
      return false;
    }
    if (RegExp(r'[\r\n\s<>]').hasMatch(email)) {
      return false;
    }
    return RegExp(r'^[^@\s<>]+@[^@\s<>]+\.[^@\s<>]+$').hasMatch(email);
  }

  static String _sanitizeSingleLine(String value, {required int maxRunes}) {
    final cleaned =
        value.replaceAll(RegExp(r'[\x00-\x1F\x7F]+'), ' ').trim();
    final runes = cleaned.runes;
    if (runes.length <= maxRunes) {
      return cleaned;
    }
    return String.fromCharCodes(runes.take(maxRunes));
  }

  static String _fmtCoord(double value) => value.toStringAsFixed(6);

  static String _escapeIcsText(String value) {
    return value
        .replaceAll('\\', '\\\\')
        .replaceAll('\r\n', '\n')
        .replaceAll('\r', '\n')
        .replaceAll('\n', '\\n')
        .replaceAll(';', '\\;')
        .replaceAll(',', '\\,');
  }

  static String _formatIcsUtc(DateTime utc) {
    return '${_formatIcsLocal(utc)}Z';
  }

  static String _formatIcsLocal(DateTime dt) {
    return '${_pad4(dt.year)}${_pad2(dt.month)}${_pad2(dt.day)}'
        'T${_pad2(dt.hour)}${_pad2(dt.minute)}${_pad2(dt.second)}';
  }

  static String _formatIcsDate(DateTime dt) {
    return '${_pad4(dt.year)}${_pad2(dt.month)}${_pad2(dt.day)}';
  }

  static bool _isSameCalendarDate(DateTime a, DateTime b) =>
      a.year == b.year && a.month == b.month && a.day == b.day;

  static String _pad2(int value) => value.toString().padLeft(2, '0');
  static String _pad4(int value) => value.toString().padLeft(4, '0');

  /// Folds one RFC 5545 content line at 75 UTF-8 octets without breaking
  /// multi-byte characters.
  static String _foldIcsLine(String line) {
    const maxOctets = 75;
    if (utf8.encode(line).length <= maxOctets) {
      return line;
    }
    final buffer = StringBuffer();
    var currentBytes = 0;
    for (final rune in line.runes) {
      final char = String.fromCharCode(rune);
      final charBytes = utf8.encode(char).length;
      if (currentBytes > 0 && currentBytes + charBytes > maxOctets) {
        buffer.write('\r\n ');
        currentBytes = 1; // Leading space counts toward folded line octets.
      }
      buffer.write(char);
      currentBytes += charBytes;
    }
    return buffer.toString();
  }

  static String _sanitizeIcsFileName(String raw) {
    final cleaned = raw
        .trim()
        .replaceAll(RegExp(r'[^\w\u4e00-\u9fff.-]+'), '_')
        .replaceAll(RegExp(r'_+'), '_')
        .replaceAll(RegExp(r'^_+|_+$'), '');
    final base = cleaned.isEmpty ? 'events' : cleaned;
    final truncated =
        base.runes.length > 48 ? String.fromCharCodes(base.runes.take(48)) : base;
    return truncated.toLowerCase().endsWith('.ics')
        ? truncated
        : '$truncated.ics';
  }

  static Future<bool> _defaultLaunchUrl(
    Uri uri, {
    url_launcher.LaunchMode mode = url_launcher.LaunchMode.externalApplication,
  }) {
    return url_launcher.launchUrl(uri, mode: mode);
  }

  static Future<ShareResultStatus> _defaultShareIcsFile({
    required String filePath,
    required String fileName,
    String? subject,
    Rect? sharePositionOrigin,
  }) async {
    final result = await SharePlus.instance.share(
      ShareParams(
        files: <XFile>[
          XFile(filePath, mimeType: 'text/calendar', name: fileName),
        ],
        subject: subject,
        sharePositionOrigin: sharePositionOrigin,
      ),
    );
    return result.status;
  }

  static DateTime _defaultNowUtc() => DateTime.now().toUtc();
}

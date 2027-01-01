import 'dart:async';
import 'dart:io';

import 'package:http/http.dart' as http;

/// Transport stage where an LLM request failed.
enum LlmRequestPhase {
  preflight,
  connecting,
  waitingFirstByte,
  streaming,
  responseBody,
}

/// Normalized failure categories used for retry policy and user guidance.
enum LlmFailureKind {
  offline,
  dnsLookup,
  connectTimeout,
  connectionRefused,
  connectionReset,
  tlsHandshake,
  responseTimeout,
  streamInterrupted,
  authError,
  endpointOrModelNotFound,
  badRequest,
  rateLimited,
  serverError,
  configInvalid,
  unknown,
}

/// Structured exception emitted by protocol runtimes and transport helpers.
abstract interface class LlmRequestException implements Exception {
  LlmFailureKind get kind;
  LlmRequestPhase get phase;
  int? get httpStatus;
  Duration? get retryAfter;
  String? get host;
  String? get serverMessage;
  String? get detail;
  Object? get cause;

  /// True when partial assistant/reasoning/tool stream data already arrived
  /// before the failure occurred.
  bool get hasReceivedContent;
}

/// Structured non-timeout network/protocol exception.
class LlmNetworkException implements LlmRequestException {
  const LlmNetworkException({
    required this.kind,
    required this.phase,
    this.httpStatus,
    this.retryAfter,
    this.host,
    this.serverMessage,
    this.detail,
    this.cause,
    this.hasReceivedContent = false,
  });

  @override
  final LlmFailureKind kind;
  @override
  final LlmRequestPhase phase;
  @override
  final int? httpStatus;
  @override
  final Duration? retryAfter;
  @override
  final String? host;
  @override
  final String? serverMessage;
  @override
  final String? detail;
  @override
  final Object? cause;
  @override
  final bool hasReceivedContent;

  @override
  String toString() {
    final parts = <String>[
      'LlmNetworkException(${kind.name}, phase=${phase.name}',
      if (httpStatus != null) 'status=$httpStatus',
      if (host != null && host!.isNotEmpty) 'host=$host',
      if (detail != null && detail!.isNotEmpty) 'detail=$detail',
      ')',
    ];
    return parts.join(', ').replaceFirst(', )', ')');
  }
}

/// Structured timeout exception that remains a [TimeoutException] for
/// compatibility with timeout diagnostics and existing callers.
class LlmTimeoutException extends TimeoutException
    implements LlmRequestException {
  LlmTimeoutException({
    required this.kind,
    required this.phase,
    required String message,
    Duration? duration,
    this.host,
    this.detail,
    this.cause,
    this.hasReceivedContent = false,
  }) : super(message, duration);

  @override
  final LlmFailureKind kind;
  @override
  final LlmRequestPhase phase;
  @override
  int? get httpStatus => null;
  @override
  Duration? get retryAfter => null;
  @override
  final String? host;
  @override
  String? get serverMessage => null;
  @override
  final String? detail;
  @override
  final Object? cause;
  @override
  final bool hasReceivedContent;
}

/// Classified failure carrying retry policy and user-facing guidance.
class LlmClassifiedFailure {
  const LlmClassifiedFailure({
    required this.kind,
    this.phase,
    this.httpStatus,
    this.retryAfter,
    this.host,
    this.serverMessage,
    this.rawDetail,
    this.hasReceivedContent = false,
    this.legacyRetriable = false,
  });

  final LlmFailureKind kind;
  final LlmRequestPhase? phase;
  final int? httpStatus;
  final Duration? retryAfter;
  final String? host;
  final String? serverMessage;
  final String? rawDetail;
  final bool hasReceivedContent;
  final bool legacyRetriable;

  /// Maximum attempts allowed for this scenario, bounded by [configuredMaxAttempts].
  int effectiveMaxAttempts(int configuredMaxAttempts) {
    if (configuredMaxAttempts <= 1) return 1;
    final cap = switch (kind) {
      LlmFailureKind.offline ||
      LlmFailureKind.tlsHandshake ||
      LlmFailureKind.authError ||
      LlmFailureKind.endpointOrModelNotFound ||
      LlmFailureKind.badRequest ||
      LlmFailureKind.configInvalid =>
        1,
      LlmFailureKind.dnsLookup ||
      LlmFailureKind.connectTimeout ||
      LlmFailureKind.connectionRefused ||
      LlmFailureKind.rateLimited =>
        2,
      LlmFailureKind.streamInterrupted => hasReceivedContent ? 1 : 2,
      LlmFailureKind.connectionReset ||
      LlmFailureKind.responseTimeout ||
      LlmFailureKind.serverError =>
        3,
      LlmFailureKind.unknown => legacyRetriable ? 2 : 1,
    };
    return configuredMaxAttempts < cap ? configuredMaxAttempts : cap;
  }

  bool get isRetryable => effectiveMaxAttempts(2) > 1;

  /// Optional bounded server-requested retry delay (e.g. HTTP 429 Retry-After).
  Duration? get boundedRetryAfter {
    final value = retryAfter;
    if (value == null || value <= Duration.zero) return null;
    const maxRetryAfter = Duration(seconds: 10);
    return value > maxRetryAfter ? maxRetryAfter : value;
  }

  /// Short status label shown in the live retry indicator while retrying.
  String get retryStatusLabel => switch (kind) {
        LlmFailureKind.offline => '网络不可用',
        LlmFailureKind.dnsLookup => '域名解析失败',
        LlmFailureKind.connectTimeout => '连接服务器超时',
        LlmFailureKind.connectionRefused => '服务器拒绝连接',
        LlmFailureKind.connectionReset => '服务器连接中断',
        LlmFailureKind.tlsHandshake => '安全连接失败',
        LlmFailureKind.responseTimeout => '等待模型响应超时',
        LlmFailureKind.streamInterrupted => '回复传输中断',
        LlmFailureKind.rateLimited => '模型服务限流',
        LlmFailureKind.serverError => '模型服务暂时繁忙',
        LlmFailureKind.authError => '模型认证失败',
        LlmFailureKind.endpointOrModelNotFound => '接口或模型不可用',
        LlmFailureKind.badRequest => '请求不被模型支持',
        LlmFailureKind.configInvalid => '模型配置不完整',
        LlmFailureKind.unknown => '请求失败',
      };

  /// Whether opening model settings is likely to help resolve this failure.
  bool get suggestsSettingsCheck => switch (kind) {
        LlmFailureKind.configInvalid ||
        LlmFailureKind.authError ||
        LlmFailureKind.endpointOrModelNotFound ||
        LlmFailureKind.dnsLookup ||
        LlmFailureKind.connectTimeout ||
        LlmFailureKind.connectionRefused ||
        LlmFailureKind.tlsHandshake =>
          true,
        LlmFailureKind.offline ||
        LlmFailureKind.connectionReset ||
        LlmFailureKind.responseTimeout ||
        LlmFailureKind.streamInterrupted ||
        LlmFailureKind.badRequest ||
        LlmFailureKind.rateLimited ||
        LlmFailureKind.serverError ||
        LlmFailureKind.unknown =>
          false,
      };

  /// Actionable, user-friendly Chinese guidance shown in the error notice card.
  String formatUserMessage({String? fallbackDetail}) {
    final hostLabel = _formatHostSuffix(host);
    final serverHint = _formatServerHint(serverMessage);
    switch (kind) {
      case LlmFailureKind.offline:
        return '当前设备似乎未连接网络，已提前中止本次请求。\n\n'
            '可以检查：\n'
            '- 是否开启了飞行模式，或 Wi-Fi / 蜂窝网络尚未连通\n'
            '- 恢复网络后，可点击下方「重新编辑问题」再次发送';
      case LlmFailureKind.dnsLookup:
        return '无法解析模型服务域名$hostLabel，请求未能发出。\n\n'
            '可以检查：\n'
            '- 当前网络或 DNS 是否正常，VPN / 代理分流是否拦截了该域名\n'
            '- 打开「模型设置」确认 Base URL 填写无误';
      case LlmFailureKind.connectTimeout:
        return '连接模型服务器超时$hostLabel，未能建立网络连接。\n\n'
            '可以检查：\n'
            '- 如果依赖 VPN 或代理访问该接口，请检查节点是否可用或切换节点\n'
            '- 确认当前网络环境可访问该服务地址，或切换其他可用模型重试';
      case LlmFailureKind.connectionRefused:
        return '无法连接到模型服务器$hostLabel（连接被拒绝）。\n\n'
            '可以检查：\n'
            '- 本地或系统代理是否已启动且端口正常，或尝试切换 VPN 节点\n'
            '- 打开「模型设置」确认 Base URL 与端口配置正确';
      case LlmFailureKind.connectionReset:
        return '与模型服务器的连接意外断开$hostLabel。\n\n'
            '可以检查：\n'
            '- 当前网络或 VPN / 代理连接是否不稳定或刚发生切换\n'
            '- 可直接重试，或切换更稳定的网络/代理节点';
      case LlmFailureKind.tlsHandshake:
        return '与模型服务器的安全连接（HTTPS/TLS）握手失败$hostLabel。\n\n'
            '可以检查：\n'
            '- 代理或 VPN 是否开启了异常的 HTTPS 抓包/证书拦截\n'
            '- 系统日期和时间是否准确，以及模型设置中的 Base URL 是否有效';
      case LlmFailureKind.responseTimeout:
        return '已连接到模型服务器$hostLabel，但长时间未收到回复，本次请求已超时。\n\n'
            '可以检查：\n'
            '- 当前模型可能正在排队、深度思考较慢，或本次附带的图片/上下文较大\n'
            '- 可稍后重试、精简输入内容，或切换其他响应更快的模型';
      case LlmFailureKind.streamInterrupted:
        return '模型回复中途连接中断或长时间未继续输出，本次生成已停止。\n\n'
            '可以检查：\n'
            '- 网络是否发生波动或切换（例如 Wi-Fi 与蜂窝切换、VPN 断线）\n'
            '- 可直接重试，或切换其他更稳定的模型继续';
      case LlmFailureKind.authError:
        final statusLabel = httpStatus != null ? 'HTTP $httpStatus' : '认证失败';
        return '模型服务拒绝了本次请求（$statusLabel）。$serverHint\n\n'
            '可以检查：\n'
            '- 打开「模型设置」确认 API Key 填写正确、未过期且具备该模型权限';
      case LlmFailureKind.endpointOrModelNotFound:
        return '未找到对应的模型或接口地址（HTTP 404）。$serverHint\n\n'
            '可以检查：\n'
            '- 打开「模型设置」核对 Base URL 路径与当前所选模型名称是否正确';
      case LlmFailureKind.badRequest:
        final statusLabel = httpStatus != null ? 'HTTP $httpStatus' : '请求参数错误';
        return '模型服务未接受本次请求（$statusLabel）。$serverHint\n\n'
            '可以检查：\n'
            '- 当前消息是否包含该模型不支持的内容（如图片输入、过长上下文或参数不兼容）\n'
            '- 可尝试精简内容或切换其他模型后再发送';
      case LlmFailureKind.rateLimited:
        return '当前模型触发了请求限流或额度不足（HTTP 429）。$serverHint\n\n'
            '可以检查：\n'
            '- 稍等片刻后重试，或切换其他备用模型继续\n'
            '- 检查服务商账户的速率限制与剩余额度';
      case LlmFailureKind.serverError:
        final statusLabel = httpStatus != null ? 'HTTP $httpStatus' : '服务端异常';
        return '模型服务端暂时不可用或负载过高（$statusLabel），通常不是本机网络问题。$serverHint\n\n'
            '可以检查：\n'
            '- 稍等片刻后重试，或先切换其他模型继续对话';
      case LlmFailureKind.configInvalid:
        final detail = (rawDetail ?? fallbackDetail ?? '').trim();
        final reasonLine =
            detail.isEmpty ? '当前模型配置不完整。' : '当前模型配置不完整：$detail';
        return '$reasonLine\n\n请打开「模型设置」补全配置后再试。';
      case LlmFailureKind.unknown:
        final normalizedDetail = (fallbackDetail ?? rawDetail ?? '').trim();
        if (normalizedDetail.isNotEmpty) {
          return '当前模型请求失败，已中断本轮流程。\n原因：$normalizedDetail';
        }
        return '这次模型请求失败了。可以重新编辑问题，或换个模型再发送。';
    }
  }

  static String _formatHostSuffix(String? host) {
    final trimmed = host?.trim();
    if (trimmed == null || trimmed.isEmpty) return '';
    return '（$trimmed）';
  }

  static String _formatServerHint(String? serverMessage) {
    final trimmed = serverMessage?.trim();
    if (trimmed == null || trimmed.isEmpty) return '';
    final normalized = trimmed.replaceAll(RegExp(r'\s+'), ' ');
    final clipped = normalized.length <= 160
        ? normalized
        : '${normalized.substring(0, 160)}...';
    return '\n服务返回：$clipped';
  }
}

/// Pure classifier mapping raw transport/SDK/HTTP errors into
/// [LlmClassifiedFailure].
class LlmFailureClassifier {
  const LlmFailureClassifier._();

  static final RegExp _httpStatusPattern = RegExp(
    r'(?:\bHTTP\s+|status(?:Code)?[\s:=]+)(\d{3})\b',
    caseSensitive: false,
  );
  static final RegExp _serverMessageAfterColon = RegExp(
    r'\(HTTP\s+\d{3}\)[：:]\s*(.+)$',
    caseSensitive: false,
  );

  static LlmClassifiedFailure classify(Object error) {
    if (error is LlmRequestException) {
      return LlmClassifiedFailure(
        kind: error.kind,
        phase: error.phase,
        httpStatus: error.httpStatus,
        retryAfter: error.retryAfter,
        host: error.host,
        serverMessage: error.serverMessage,
        rawDetail: error.detail ?? error.toString(),
        hasReceivedContent: error.hasReceivedContent,
      );
    }

    if (error is TimeoutException) {
      final message = (error.message ?? '').toLowerCase();
      if (message.contains('planner stream idle timeout') ||
          message.contains('模型持续未返回新内容')) {
        return LlmClassifiedFailure(
          kind: LlmFailureKind.streamInterrupted,
          phase: LlmRequestPhase.streaming,
          rawDetail: error.toString(),
        );
      }
      if (message.contains('connect') || message.contains('handshake')) {
        return LlmClassifiedFailure(
          kind: LlmFailureKind.connectTimeout,
          phase: LlmRequestPhase.connecting,
          rawDetail: error.toString(),
        );
      }
      return LlmClassifiedFailure(
        kind: LlmFailureKind.responseTimeout,
        phase: LlmRequestPhase.waitingFirstByte,
        rawDetail: error.toString(),
      );
    }

    if (error is HandshakeException || error is TlsException) {
      final lower = error.toString().toLowerCase();
      if (_isTransientHandshakeDrop(lower)) {
        return LlmClassifiedFailure(
          kind: LlmFailureKind.connectionReset,
          phase: LlmRequestPhase.connecting,
          rawDetail: error.toString(),
        );
      }
      return LlmClassifiedFailure(
        kind: LlmFailureKind.tlsHandshake,
        phase: LlmRequestPhase.connecting,
        rawDetail: error.toString(),
      );
    }

    if (error is SocketException) {
      return classifySocketException(error);
    }

    if (error is HttpException) {
      return LlmClassifiedFailure(
        kind: LlmFailureKind.connectionReset,
        phase: LlmRequestPhase.waitingFirstByte,
        host: error.uri?.host,
        rawDetail: error.message,
      );
    }

    if (error is http.ClientException) {
      return _classifyClientException(error);
    }

    final text = error.toString();
    final lower = text.toLowerCase();

    if (text.contains('请先在设置页配置')) {
      return LlmClassifiedFailure(
        kind: LlmFailureKind.configInvalid,
        phase: LlmRequestPhase.preflight,
        rawDetail: text.replaceFirst(RegExp(r'^Exception:\s*'), '').trim(),
      );
    }

    final statusMatch = _httpStatusPattern.firstMatch(text);
    if (statusMatch != null) {
      final status = int.tryParse(statusMatch.group(1) ?? '');
      if (status != null && status >= 400) {
        final serverMsg =
            _serverMessageAfterColon.firstMatch(text)?.group(1)?.trim();
        return fromHttpStatus(
          statusCode: status,
          serverMessage: serverMsg,
          rawDetail: text,
        );
      }
    }

    return _classifyFromText(lower, rawDetail: text);
  }

  static LlmClassifiedFailure classifySocketException(
    SocketException error, {
    LlmRequestPhase phase = LlmRequestPhase.connecting,
    String? host,
  }) {
    final resolvedHost = _firstNonEmpty(host, error.address?.host);
    final osCode = error.osError?.errorCode;
    final combined =
        '${error.message} ${error.osError?.message ?? ''}'.toLowerCase();

    if (_isOfflineText(combined) || _isOfflineErrno(osCode)) {
      return LlmClassifiedFailure(
        kind: LlmFailureKind.offline,
        phase: phase,
        host: resolvedHost,
        rawDetail: error.toString(),
      );
    }
    if (_isDnsText(combined)) {
      return LlmClassifiedFailure(
        kind: LlmFailureKind.dnsLookup,
        phase: phase,
        host: resolvedHost,
        rawDetail: error.toString(),
      );
    }
    if (_isConnectTimeoutText(combined) || _isTimeoutErrno(osCode)) {
      return LlmClassifiedFailure(
        kind: LlmFailureKind.connectTimeout,
        phase: phase,
        host: resolvedHost,
        rawDetail: error.toString(),
      );
    }
    if (_isConnectionRefusedText(combined) || _isRefusedErrno(osCode)) {
      return LlmClassifiedFailure(
        kind: LlmFailureKind.connectionRefused,
        phase: phase,
        host: resolvedHost,
        rawDetail: error.toString(),
      );
    }
    return LlmClassifiedFailure(
      kind: LlmFailureKind.connectionReset,
      phase: phase,
      host: resolvedHost,
      rawDetail: error.toString(),
    );
  }

  static LlmClassifiedFailure fromHttpStatus({
    required int statusCode,
    String? host,
    String? serverMessage,
    Duration? retryAfter,
    String? rawDetail,
    LlmRequestPhase phase = LlmRequestPhase.responseBody,
  }) {
    final kind = switch (statusCode) {
      401 || 403 => LlmFailureKind.authError,
      404 => LlmFailureKind.endpointOrModelNotFound,
      429 => LlmFailureKind.rateLimited,
      >= 500 && <= 599 => LlmFailureKind.serverError,
      >= 400 && <= 499 => LlmFailureKind.badRequest,
      _ => LlmFailureKind.unknown,
    };
    return LlmClassifiedFailure(
      kind: kind,
      phase: phase,
      httpStatus: statusCode,
      retryAfter: retryAfter,
      host: host,
      serverMessage: serverMessage,
      rawDetail: rawDetail,
    );
  }

  /// Parses an HTTP `Retry-After` header (integer seconds or HTTP-date).
  static Duration? parseRetryAfter(String? rawHeader) {
    final value = rawHeader?.trim();
    if (value == null || value.isEmpty) return null;
    final seconds = int.tryParse(value);
    if (seconds != null) {
      return seconds > 0 ? Duration(seconds: seconds) : Duration.zero;
    }
    try {
      final target = HttpDate.parse(value);
      final delta = target.difference(DateTime.now().toUtc());
      return delta.isNegative ? Duration.zero : delta;
    } catch (_) {
      return null;
    }
  }

  static LlmClassifiedFailure _classifyClientException(
    http.ClientException error,
  ) {
    final host = error.uri?.host;
    final message = error.message;
    final lower = message.toLowerCase();

    final statusMatch = _httpStatusPattern.firstMatch(message);
    if (statusMatch != null) {
      final status = int.tryParse(statusMatch.group(1) ?? '');
      if (status != null && status >= 400) {
        return fromHttpStatus(
          statusCode: status,
          host: host,
          rawDetail: message,
        );
      }
    }

    return _classifyFromText(lower, host: host, rawDetail: message);
  }

  static LlmClassifiedFailure _classifyFromText(
    String lower, {
    String? host,
    required String rawDetail,
  }) {
    if (_isTransientHandshakeDrop(lower)) {
      return LlmClassifiedFailure(
        kind: LlmFailureKind.connectionReset,
        phase: LlmRequestPhase.connecting,
        host: host,
        rawDetail: rawDetail,
      );
    }
    if (_isTlsText(lower)) {
      return LlmClassifiedFailure(
        kind: LlmFailureKind.tlsHandshake,
        phase: LlmRequestPhase.connecting,
        host: host,
        rawDetail: rawDetail,
      );
    }
    if (_isOfflineText(lower)) {
      return LlmClassifiedFailure(
        kind: LlmFailureKind.offline,
        phase: LlmRequestPhase.connecting,
        host: host,
        rawDetail: rawDetail,
      );
    }
    if (_isDnsText(lower)) {
      return LlmClassifiedFailure(
        kind: LlmFailureKind.dnsLookup,
        phase: LlmRequestPhase.connecting,
        host: host,
        rawDetail: rawDetail,
      );
    }
    if (_isConnectTimeoutText(lower)) {
      return LlmClassifiedFailure(
        kind: LlmFailureKind.connectTimeout,
        phase: LlmRequestPhase.connecting,
        host: host,
        rawDetail: rawDetail,
      );
    }
    if (_isConnectionRefusedText(lower)) {
      return LlmClassifiedFailure(
        kind: LlmFailureKind.connectionRefused,
        phase: LlmRequestPhase.connecting,
        host: host,
        rawDetail: rawDetail,
      );
    }
    if (_isConnectionResetText(lower)) {
      return LlmClassifiedFailure(
        kind: LlmFailureKind.connectionReset,
        phase: LlmRequestPhase.waitingFirstByte,
        host: host,
        rawDetail: rawDetail,
      );
    }
    if (lower.contains('timed out')) {
      return LlmClassifiedFailure(
        kind: LlmFailureKind.responseTimeout,
        phase: LlmRequestPhase.waitingFirstByte,
        host: host,
        rawDetail: rawDetail,
      );
    }
    if (lower.contains('socketexception')) {
      return LlmClassifiedFailure(
        kind: LlmFailureKind.connectionReset,
        phase: LlmRequestPhase.waitingFirstByte,
        host: host,
        rawDetail: rawDetail,
      );
    }
    return LlmClassifiedFailure(
      kind: LlmFailureKind.unknown,
      host: host,
      rawDetail: rawDetail,
    );
  }

  static bool _isOfflineText(String lower) =>
      lower.contains('network is unreachable') ||
      lower.contains('no route to host') ||
      lower.contains('network is down') ||
      lower.contains('software caused connection abort');

  static bool _isDnsText(String lower) =>
      lower.contains('failed host lookup') ||
      lower.contains('nodename nor servname') ||
      lower.contains('temporary failure in name resolution') ||
      lower.contains('no address associated with hostname') ||
      lower.contains('getaddrinfo');

  static bool _isConnectTimeoutText(String lower) =>
      lower.contains('connection timed out') ||
      lower.contains('operation timed out') ||
      lower.contains('connect timeout');

  static bool _isConnectionRefusedText(String lower) =>
      lower.contains('connection refused');

  static bool _isConnectionResetText(String lower) =>
      lower.contains('connection reset') ||
      lower.contains('connection closed before full header was received') ||
      lower.contains('broken pipe');

  static bool _isTransientHandshakeDrop(String lower) =>
      lower.contains('connection terminated during handshake') ||
      lower.contains('connection closed during handshake') ||
      (lower.contains('handshake') &&
          (lower.contains('connection reset') ||
              lower.contains('broken pipe') ||
              lower.contains('eof')));

  static bool _isTlsText(String lower) =>
      lower.contains('handshakeexception') ||
      lower.contains('tlsexception') ||
      lower.contains('certificate_verify_failed') ||
      lower.contains('handshake error') ||
      lower.contains('wrong_version_number');

  // Darwin (iOS/macOS) + Linux errno values for unreachable/down network.
  static bool _isOfflineErrno(int? code) =>
      code == 50 || code == 51 || code == 65 || code == 100 || code == 101 || code == 113;

  // Darwin (60) + Linux (110) ETIMEDOUT.
  static bool _isTimeoutErrno(int? code) => code == 60 || code == 110;

  // Darwin (61) + Linux (111) ECONNREFUSED.
  static bool _isRefusedErrno(int? code) => code == 61 || code == 111;

  static String? _firstNonEmpty(String? a, String? b) {
    final trimmedA = a?.trim();
    if (trimmedA != null && trimmedA.isNotEmpty) return trimmedA;
    final trimmedB = b?.trim();
    if (trimmedB != null && trimmedB.isNotEmpty) return trimmedB;
    return null;
  }
}

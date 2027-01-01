import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;
import 'package:http/http.dart' as http;
import 'package:http_parser/http_parser.dart';

import '../llm_config.dart';

/// Content-addressed key scoping cached provider file uploads by content hash,
/// provider identity, endpoint fingerprint, and upload purpose.
class ProviderFileCacheKey {
  ProviderFileCacheKey({
    required String sha256,
    required String providerId,
    required String baseUrlFingerprint,
    required String purpose,
  })  : sha256 = sha256.trim().toLowerCase(),
        providerId = providerId.trim(),
        baseUrlFingerprint = baseUrlFingerprint.trim(),
        purpose = purpose.trim();

  final String sha256;
  final String providerId;
  final String baseUrlFingerprint;
  final String purpose;

  /// Computes a deterministic SHA-256 hex fingerprint for a provider base URL
  /// after normalizing scheme, host, port, and trailing slashes.
  static String fingerprintBaseUrl(String rawUrl) {
    final trimmed = rawUrl.trim();
    final parsed = Uri.tryParse(trimmed);
    final canonical = parsed == null
        ? trimmed
        : parsed
            .replace(
              scheme: parsed.scheme.toLowerCase(),
              host: parsed.host.toLowerCase(),
              path: _stripTrailingSlash(parsed.path),
              query: null,
              fragment: null,
            )
            .toString();
    return crypto.sha256.convert(utf8.encode(canonical)).toString();
  }

  static String _stripTrailingSlash(String path) {
    var result = path;
    while (result.length > 1 && result.endsWith('/')) {
      result = result.substring(0, result.length - 1);
    }
    return result == '/' ? '' : result;
  }

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is ProviderFileCacheKey &&
            other.sha256 == sha256 &&
            other.providerId == providerId &&
            other.baseUrlFingerprint == baseUrlFingerprint &&
            other.purpose == purpose;
  }

  @override
  int get hashCode =>
      Object.hash(sha256, providerId, baseUrlFingerprint, purpose);

  @override
  String toString() =>
      'ProviderFileCacheKey(sha256: $sha256, providerId: $providerId, '
      'purpose: $purpose)';
}

/// Provider-side reference to a previously uploaded file asset.
class CachedProviderFileRef {
  const CachedProviderFileRef({
    this.fileId,
    this.fileUri,
    required this.mimeType,
    required this.byteSize,
    required this.uploadedAt,
    this.expiresAt,
  });

  final String? fileId;
  final String? fileUri;
  final String mimeType;
  final int byteSize;
  final DateTime uploadedAt;
  final DateTime? expiresAt;

  bool isExpiredAt(DateTime now) {
    final expiry = expiresAt;
    if (expiry == null) {
      return false;
    }
    return !now.isBefore(expiry);
  }

  CachedProviderFileRef withExpiresAt(DateTime expiresAt) {
    return CachedProviderFileRef(
      fileId: fileId,
      fileUri: fileUri,
      mimeType: mimeType,
      byteSize: byteSize,
      uploadedAt: uploadedAt,
      expiresAt: expiresAt,
    );
  }

  Map<String, dynamic> toProviderFileRefJson() {
    return <String, dynamic>{
      if (fileId != null && fileId!.isNotEmpty) 'file_id': fileId,
      if (fileUri != null && fileUri!.isNotEmpty) 'file_uri': fileUri,
      'mime_type': mimeType,
      'byte_size': byteSize,
      'uploaded_at': uploadedAt.toUtc().toIso8601String(),
      if (expiresAt != null) 'expires_at': expiresAt!.toUtc().toIso8601String(),
    };
  }

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is CachedProviderFileRef &&
            other.fileId == fileId &&
            other.fileUri == fileUri &&
            other.mimeType == mimeType &&
            other.byteSize == byteSize &&
            other.uploadedAt == uploadedAt &&
            other.expiresAt == expiresAt;
  }

  @override
  int get hashCode =>
      Object.hash(fileId, fileUri, mimeType, byteSize, uploadedAt, expiresAt);
}

/// Bounded LRU + TTL cache for content-addressed provider file references.
class ProviderFileCache {
  ProviderFileCache({
    this.maxEntries = 128,
    this.defaultTtl = const Duration(hours: 12),
    DateTime Function()? clock,
  })  : assert(maxEntries > 0),
        _clock = clock ?? DateTime.now;

  final int maxEntries;
  final Duration defaultTtl;
  final DateTime Function() _clock;
  final LinkedHashMap<ProviderFileCacheKey, CachedProviderFileRef> _entries =
      LinkedHashMap<ProviderFileCacheKey, CachedProviderFileRef>();

  int get length => _entries.length;

  /// Returns a valid cached reference and promotes it as most-recently-used.
  /// Evicts and returns `null` if the entry is missing or expired.
  CachedProviderFileRef? lookup(ProviderFileCacheKey key) {
    final entry = _entries[key];
    if (entry == null) {
      return null;
    }
    final now = _clock();
    if (_isExpired(entry, now)) {
      _entries.remove(key);
      return null;
    }
    // Promote to most recently used.
    _entries.remove(key);
    _entries[key] = entry;
    return entry;
  }

  /// Stores [ref] under [key], applying [defaultTtl] if `ref.expiresAt` is
  /// null and evicting the least-recently-used entries beyond [maxEntries].
  void put(ProviderFileCacheKey key, CachedProviderFileRef ref) {
    final now = _clock();
    final effective = ref.expiresAt == null
        ? ref.withExpiresAt(ref.uploadedAt.add(defaultTtl))
        : ref;
    if (_isExpired(effective, now)) {
      _entries.remove(key);
      return;
    }
    _entries.remove(key);
    _entries[key] = effective;
    while (_entries.length > maxEntries) {
      _entries.remove(_entries.keys.first);
    }
  }

  void invalidate(ProviderFileCacheKey key) {
    _entries.remove(key);
  }

  void invalidateProvider(String providerId) {
    final normalized = providerId.trim();
    _entries.removeWhere((key, _) => key.providerId == normalized);
  }

  void clear() {
    _entries.clear();
  }

  bool _isExpired(CachedProviderFileRef ref, DateTime now) {
    final expiry = ref.expiresAt ?? ref.uploadedAt.add(defaultTtl);
    return !now.isBefore(expiry);
  }
}

/// Transport contract for uploading raw file bytes to a provider Files API.
abstract class ProviderFileUploader {
  const ProviderFileUploader();

  Future<CachedProviderFileRef> uploadBytes({
    required Uint8List bytes,
    required String fileName,
    required String mimeType,
    required String purpose,
    required LLMConfig runtimeConfig,
    Duration? timeout,
  });
}

/// Uploads file bytes to OpenAI-compatible `<baseUrl>/files` endpoints via
/// `multipart/form-data`.
class OpenAiProviderFileUploader extends ProviderFileUploader {
  OpenAiProviderFileUploader({
    http.Client? httpClient,
    DateTime Function()? clock,
    this.defaultTimeout = const Duration(seconds: 60),
    this.defaultTtl = const Duration(hours: 12),
  })  : _httpClient = httpClient,
        _clock = clock ?? DateTime.now;

  final http.Client? _httpClient;
  final DateTime Function() _clock;
  final Duration defaultTimeout;
  final Duration defaultTtl;

  /// Resolves `<baseUrl>/files`, stripping known chat/responses suffixes.
  static Uri buildFilesUri(String rawUrl) {
    final uri = Uri.parse(rawUrl.trim());
    var path = uri.path;
    while (path.length > 1 && path.endsWith('/')) {
      path = path.substring(0, path.length - 1);
    }
    if (path == '/') {
      path = '';
    }
    final lower = path.toLowerCase();
    if (lower.endsWith('/chat/completions')) {
      path = path.substring(0, path.length - '/chat/completions'.length);
    } else if (lower.endsWith('/responses')) {
      path = path.substring(0, path.length - '/responses'.length);
    } else if (lower.endsWith('/v1/messages')) {
      path = path.substring(0, path.length - '/messages'.length);
    } else if (lower.endsWith('/files')) {
      return uri.replace(path: path);
    }
    final nextPath = path.isEmpty ? '/files' : '$path/files';
    return uri.replace(path: nextPath);
  }

  @override
  Future<CachedProviderFileRef> uploadBytes({
    required Uint8List bytes,
    required String fileName,
    required String mimeType,
    required String purpose,
    required LLMConfig runtimeConfig,
    Duration? timeout,
  }) async {
    final resolvedPurpose = purpose.trim().isEmpty ? 'user_data' : purpose.trim();
    final filesUri = buildFilesUri(runtimeConfig.apiUrl);
    final request = http.MultipartRequest('POST', filesUri)
      ..headers['Authorization'] = 'Bearer ${runtimeConfig.apiKey}'
      ..fields['purpose'] = resolvedPurpose
      ..files.add(
        http.MultipartFile.fromBytes(
          'file',
          bytes,
          filename: fileName.trim().isEmpty ? 'upload.bin' : fileName.trim(),
          contentType: _parseMediaType(mimeType),
        ),
      );

    final ownedClient = _httpClient == null ? http.Client() : null;
    final client = _httpClient ?? ownedClient!;
    try {
      final streamed =
          await client.send(request).timeout(timeout ?? defaultTimeout);
      final response = await http.Response.fromStream(streamed)
          .timeout(timeout ?? defaultTimeout);
      if (response.statusCode < 200 || response.statusCode >= 300) {
        final snippet = response.body.trim();
        final bounded = snippet.length > 240
            ? '${snippet.substring(0, 240)}...'
            : snippet;
        throw http.ClientException(
          'Provider file upload failed (HTTP ${response.statusCode})'
          '${bounded.isEmpty ? '' : ': $bounded'}',
          filesUri,
        );
      }

      final decoded = jsonDecode(utf8.decode(response.bodyBytes));
      if (decoded is! Map) {
        throw const FormatException('Invalid provider file upload response');
      }
      final map = decoded.cast<String, dynamic>();
      final fileId = _nonEmptyString(map['id']);
      final fileUri = _nonEmptyString(map['uri'] ?? map['file_uri']);
      if (fileId == null && fileUri == null) {
        throw const FormatException(
          'Provider file upload response missing id/uri',
        );
      }
      final now = _clock();
      final expiresAt = _parseExpiresAt(map['expires_at']) ??
          now.add(defaultTtl);
      final byteSize = map['bytes'] is int ? map['bytes'] as int : bytes.length;
      return CachedProviderFileRef(
        fileId: fileId,
        fileUri: fileUri,
        mimeType: mimeType,
        byteSize: byteSize,
        uploadedAt: now,
        expiresAt: expiresAt,
      );
    } finally {
      ownedClient?.close();
    }
  }

  static MediaType? _parseMediaType(String mimeType) {
    final trimmed = mimeType.trim();
    if (trimmed.isEmpty) return null;
    try {
      return MediaType.parse(trimmed);
    } catch (_) {
      return null;
    }
  }

  static String? _nonEmptyString(Object? value) {
    if (value is! String) return null;
    final trimmed = value.trim();
    return trimmed.isEmpty ? null : trimmed;
  }

  static DateTime? _parseExpiresAt(Object? raw) {
    if (raw is int && raw > 0) {
      return DateTime.fromMillisecondsSinceEpoch(raw * 1000, isUtc: true);
    }
    if (raw is String && raw.trim().isNotEmpty) {
      return DateTime.tryParse(raw.trim());
    }
    return null;
  }
}

/// Coordinates cache lookups, concurrent single-flight upload deduplication,
/// and cache writes for provider file uploads.
class ProviderFileUploadCoordinator {
  ProviderFileUploadCoordinator({
    required ProviderFileCache cache,
    required ProviderFileUploader uploader,
  })  : _cache = cache,
        _uploader = uploader;

  final ProviderFileCache _cache;
  final ProviderFileUploader _uploader;
  final Map<ProviderFileCacheKey, Future<CachedProviderFileRef>> _inFlight =
      <ProviderFileCacheKey, Future<CachedProviderFileRef>>{};

  /// Returns a cached [CachedProviderFileRef] for [bytes] when available,
  /// deduplicates concurrent in-flight uploads sharing the same content key,
  /// and caches successful uploads.
  Future<CachedProviderFileRef> ensureUploaded({
    required Uint8List bytes,
    required String fileName,
    required String mimeType,
    required String purpose,
    required String providerId,
    required LLMConfig runtimeConfig,
    String? sha256Hex,
    Duration? timeout,
  }) {
    final resolvedSha256 = (sha256Hex != null && sha256Hex.trim().isNotEmpty)
        ? sha256Hex.trim().toLowerCase()
        : crypto.sha256.convert(bytes).toString();
    final key = ProviderFileCacheKey(
      sha256: resolvedSha256,
      providerId: providerId,
      baseUrlFingerprint:
          ProviderFileCacheKey.fingerprintBaseUrl(runtimeConfig.apiUrl),
      purpose: purpose,
    );

    final cached = _cache.lookup(key);
    if (cached != null) {
      return Future<CachedProviderFileRef>.value(cached);
    }

    final existing = _inFlight[key];
    if (existing != null) {
      return existing;
    }

    return _inFlight.putIfAbsent(
      key,
      () => _uploadAndCache(
        key: key,
        bytes: bytes,
        fileName: fileName,
        mimeType: mimeType,
        purpose: purpose,
        runtimeConfig: runtimeConfig,
        timeout: timeout,
      ),
    );
  }

  Future<CachedProviderFileRef> _uploadAndCache({
    required ProviderFileCacheKey key,
    required Uint8List bytes,
    required String fileName,
    required String mimeType,
    required String purpose,
    required LLMConfig runtimeConfig,
    Duration? timeout,
  }) async {
    try {
      final uploaded = await _uploader.uploadBytes(
        bytes: bytes,
        fileName: fileName,
        mimeType: mimeType,
        purpose: purpose,
        runtimeConfig: runtimeConfig,
        timeout: timeout,
      );
      _cache.put(key, uploaded);
      return uploaded;
    } finally {
      unawaited(_inFlight.remove(key));
    }
  }
}

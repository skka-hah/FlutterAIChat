import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;

/// Non-executable asset categories supported across Android & iOS.
enum OnDemandAssetKind {
  model,
  font,
  template,
  data,
}

/// Immutable descriptor for one verifiable on-demand data/model asset.
class OnDemandAssetSpec {
  const OnDemandAssetSpec({
    required this.id,
    required this.version,
    required this.sha256,
    required this.sizeBytes,
    required this.minAppVersion,
    required this.kind,
    required this.downloadUri,
    required this.description,
    this.fileName = defaultPayloadFileName,
  });

  static const String defaultPayloadFileName = 'payload.bin';

  final String id;
  final String version;
  final String sha256;
  final int sizeBytes;
  final String minAppVersion;
  final OnDemandAssetKind kind;
  final Uri downloadUri;
  final String description;
  final String fileName;

  String get normalizedSha256 => sha256.trim().toLowerCase();
}

/// Metadata for a verified installed asset stored under app-private storage.
class InstalledOnDemandAsset {
  const InstalledOnDemandAsset({
    required this.id,
    required this.version,
    required this.kind,
    required this.sha256,
    required this.sizeBytes,
    required this.minAppVersion,
    required this.fileName,
    required this.description,
    required this.installedAt,
    required this.payloadFile,
  });

  final String id;
  final String version;
  final OnDemandAssetKind kind;
  final String sha256;
  final int sizeBytes;
  final String minAppVersion;
  final String fileName;
  final String description;
  final DateTime installedAt;
  final File payloadFile;

  Map<String, dynamic> toReceiptJson() => <String, dynamic>{
        'id': id,
        'version': version,
        'kind': kind.name,
        'sha256': sha256,
        'sizeBytes': sizeBytes,
        'minAppVersion': minAppVersion,
        'fileName': fileName,
        'description': description,
        'installedAt': installedAt.toUtc().toIso8601String(),
      };
}

/// Result of attempting to install an [OnDemandAssetSpec].
class OnDemandAssetInstallResult {
  const OnDemandAssetInstallResult.success(this.asset)
      : ok = true,
        errorCode = null,
        message = null;

  const OnDemandAssetInstallResult.failure({
    required String this.errorCode,
    required String this.message,
  })  : ok = false,
        asset = null;

  final bool ok;
  final String? errorCode;
  final String? message;
  final InstalledOnDemandAsset? asset;
}

/// Injectable streamed byte fetcher for on-demand asset downloads.
typedef OnDemandAssetFetcher = Future<Stream<List<int>>> Function(
  Uri uri, {
  bool Function()? isCancelled,
});

/// Cross-platform manager for non-executable data/model assets (offline
/// OCR/ASR models, CJK fonts, templates).
///
/// Assets are stored under `<appPrivateRoot>/extensions/assets/<id>/<version>/`,
/// strictly outside agent `/workspaces/`. Every download requires explicit user
/// confirmation, checks `minAppVersion`, verifies exact `sizeBytes` and
/// `SHA-256` against a staging file, and commits atomically.
class OnDemandAssetManager {
  OnDemandAssetManager({
    required Directory appPrivateRootDirectory,
    this.currentAppVersion = '1.0.0',
    OnDemandAssetFetcher? fetcher,
    http.Client? httpClient,
    DateTime Function()? clock,
  })  : _appPrivateRootDirectory = appPrivateRootDirectory,
        _fetcher = fetcher,
        _httpClient = httpClient,
        _clock = clock ?? DateTime.now;

  static const String _receiptFileName = 'receipt.json';
  static const String _stagingDirName = '.staging';

  static final RegExp _safeSegmentPattern = RegExp(r'^[a-zA-Z0-9._-]{1,64}$');
  static final RegExp _sha256HexPattern = RegExp(r'^[0-9a-f]{64}$');

  final Directory _appPrivateRootDirectory;
  final String currentAppVersion;
  final OnDemandAssetFetcher? _fetcher;
  final http.Client? _httpClient;
  final DateTime Function() _clock;
  int _stagingCounter = 0;

  /// Root directory for managed on-demand assets (`extensions/assets`).
  Directory get assetsRootDirectory => Directory(
        p.normalize(
          p.join(_appPrivateRootDirectory.path, 'extensions', 'assets'),
        ),
      );

  /// Returns whether [spec] is currently installed and passes receipt + size
  /// verification.
  Future<bool> isInstalled(OnDemandAssetSpec spec) async {
    return (await resolveInstalledFile(spec)) != null;
  }

  /// Resolves the installed payload file for [spec] after re-verifying receipt
  /// metadata, containment, and on-disk byte size.
  Future<File?> resolveInstalledFile(OnDemandAssetSpec spec) async {
    if (_validateSpec(spec) != null) {
      return null;
    }
    final versionDir = _versionDirectory(spec.id, spec.version);
    final receiptFile = File(p.join(versionDir.path, _receiptFileName));
    if (!await receiptFile.exists()) {
      return null;
    }

    final parsed = await _readReceipt(receiptFile, versionDir);
    if (parsed == null) {
      return null;
    }

    if (parsed.id != spec.id ||
        parsed.version != spec.version ||
        parsed.sha256 != spec.normalizedSha256 ||
        parsed.sizeBytes != spec.sizeBytes ||
        parsed.kind != spec.kind) {
      return null;
    }

    if (!await _isContainedRegularFile(parsed.payloadFile, versionDir)) {
      return null;
    }
    final actualLength = await parsed.payloadFile.length();
    if (actualLength != spec.sizeBytes) {
      return null;
    }
    return parsed.payloadFile;
  }

  /// Downloads, verifies, and atomically installs [spec].
  Future<OnDemandAssetInstallResult> install(
    OnDemandAssetSpec spec, {
    required bool userConfirmed,
    bool Function()? isCancelled,
    void Function(int received, int total)? onProgress,
  }) async {
    if (!userConfirmed) {
      return const OnDemandAssetInstallResult.failure(
        errorCode: 'confirmation_required',
        message: 'Explicit user confirmation is required before downloading '
            'an on-demand asset.',
      );
    }

    final specError = _validateSpec(spec);
    if (specError != null) {
      return OnDemandAssetInstallResult.failure(
        errorCode: 'invalid_asset_spec',
        message: specError,
      );
    }

    if (!_isAppVersionCompatible(
      currentVersion: currentAppVersion,
      minVersion: spec.minAppVersion,
    )) {
      return OnDemandAssetInstallResult.failure(
        errorCode: 'incompatible_app_version',
        message: 'Asset ${spec.id}@${spec.version} requires app version '
            '>= ${spec.minAppVersion} (current: $currentAppVersion).',
      );
    }

    if (isCancelled?.call() == true) {
      return const OnDemandAssetInstallResult.failure(
        errorCode: 'cancelled',
        message: 'Asset installation cancelled.',
      );
    }

    // Fast path when already installed and intact.
    final existingFile = await resolveInstalledFile(spec);
    if (existingFile != null) {
      final receiptFile = File(
        p.join(_versionDirectory(spec.id, spec.version).path, _receiptFileName),
      );
      final installed = await _readReceipt(
        receiptFile,
        _versionDirectory(spec.id, spec.version),
      );
      if (installed != null) {
        onProgress?.call(spec.sizeBytes, spec.sizeBytes);
        return OnDemandAssetInstallResult.success(installed);
      }
    }

    final stagingDir = Directory(
      p.join(assetsRootDirectory.path, _stagingDirName),
    );
    await stagingDir.create(recursive: true);

    final nonce = '${_clock().microsecondsSinceEpoch}_${_stagingCounter++}';
    final tempPayload = File(
      p.join(stagingDir.path, '${spec.id}_${spec.version}_$nonce.tmp'),
    );
    File? tempReceipt;

    IOSink? sink;
    try {
      final stream = await _openDownloadStream(
        spec.downloadUri,
        isCancelled: isCancelled,
      );
      final activeSink = tempPayload.openWrite();
      sink = activeSink;
      final digestSink = _SingleDigestSink();
      final hashInput = sha256.startChunkedConversion(digestSink);

      var receivedBytes = 0;
      await for (final chunk in stream) {
        if (isCancelled?.call() == true) {
          await _closeAndDelete(activeSink, tempPayload);
          sink = null;
          return const OnDemandAssetInstallResult.failure(
            errorCode: 'cancelled',
            message: 'Asset download cancelled.',
          );
        }
        if (chunk.isEmpty) continue;
        receivedBytes += chunk.length;
        if (receivedBytes > spec.sizeBytes) {
          await _closeAndDelete(activeSink, tempPayload);
          sink = null;
          return OnDemandAssetInstallResult.failure(
            errorCode: 'size_mismatch',
            message: 'Downloaded stream exceeded expected size '
                '(${spec.sizeBytes} bytes).',
          );
        }
        activeSink.add(chunk);
        hashInput.add(chunk);
        onProgress?.call(receivedBytes, spec.sizeBytes);
      }

      await activeSink.flush();
      await activeSink.close();
      sink = null;
      hashInput.close();

      if (isCancelled?.call() == true) {
        await _safeDeleteFile(tempPayload);
        return const OnDemandAssetInstallResult.failure(
          errorCode: 'cancelled',
          message: 'Asset installation cancelled before verification.',
        );
      }

      if (receivedBytes != spec.sizeBytes) {
        await _safeDeleteFile(tempPayload);
        return OnDemandAssetInstallResult.failure(
          errorCode: 'size_mismatch',
          message: 'Expected ${spec.sizeBytes} bytes but received '
              '$receivedBytes bytes.',
        );
      }

      final actualDigest = digestSink.value?.toString().toLowerCase();
      if (actualDigest != spec.normalizedSha256) {
        await _safeDeleteFile(tempPayload);
        return const OnDemandAssetInstallResult.failure(
          errorCode: 'checksum_mismatch',
          message: 'SHA-256 verification failed for downloaded asset.',
        );
      }

      if (isCancelled?.call() == true) {
        await _safeDeleteFile(tempPayload);
        return const OnDemandAssetInstallResult.failure(
          errorCode: 'cancelled',
          message: 'Asset installation cancelled before commit.',
        );
      }

      final versionDir = _versionDirectory(spec.id, spec.version);
      await versionDir.create(recursive: true);

      final finalPayload = File(p.join(versionDir.path, spec.fileName));
      final installedAsset = InstalledOnDemandAsset(
        id: spec.id,
        version: spec.version,
        kind: spec.kind,
        sha256: spec.normalizedSha256,
        sizeBytes: spec.sizeBytes,
        minAppVersion: spec.minAppVersion,
        fileName: spec.fileName,
        description: spec.description,
        installedAt: _clock().toUtc(),
        payloadFile: finalPayload,
      );

      tempReceipt = File(
        p.join(versionDir.path, '.$_receiptFileName.$nonce.tmp'),
      );
      await tempReceipt.writeAsString(
        const JsonEncoder.withIndent('  ').convert(
          installedAsset.toReceiptJson(),
        ),
        flush: true,
      );

      if (await finalPayload.exists()) {
        await finalPayload.delete();
      }
      await tempPayload.rename(finalPayload.path);

      final finalReceipt = File(p.join(versionDir.path, _receiptFileName));
      if (await finalReceipt.exists()) {
        await finalReceipt.delete();
      }
      await tempReceipt.rename(finalReceipt.path);
      tempReceipt = null;

      return OnDemandAssetInstallResult.success(installedAsset);
    } on _AssetDownloadException catch (error) {
      await _closeAndDelete(sink, tempPayload);
      if (tempReceipt != null) await _safeDeleteFile(tempReceipt);
      return OnDemandAssetInstallResult.failure(
        errorCode: error.code,
        message: error.message,
      );
    } catch (error) {
      await _closeAndDelete(sink, tempPayload);
      if (tempReceipt != null) await _safeDeleteFile(tempReceipt);
      return OnDemandAssetInstallResult.failure(
        errorCode: 'download_failed',
        message: 'Asset installation failed: $error',
      );
    }
  }

  /// Lists all verified installed assets with byte sizes for storage management.
  Future<List<InstalledOnDemandAsset>> listInstalled() async {
    final root = assetsRootDirectory;
    if (!await root.exists()) {
      return const <InstalledOnDemandAsset>[];
    }

    final installed = <InstalledOnDemandAsset>[];
    await for (final idEntity in root.list(followLinks: false)) {
      if (idEntity is! Directory) continue;
      final idName = p.basename(idEntity.path);
      if (idName == _stagingDirName || !_isSafeSegment(idName)) continue;

      await for (final versionEntity in idEntity.list(followLinks: false)) {
        if (versionEntity is! Directory) continue;
        final versionName = p.basename(versionEntity.path);
        if (!_isSafeSegment(versionName)) continue;

        final receiptFile = File(p.join(versionEntity.path, _receiptFileName));
        if (!await receiptFile.exists()) continue;

        final asset = await _readReceipt(receiptFile, versionEntity);
        if (asset == null) continue;
        if (asset.id != idName || asset.version != versionName) continue;
        if (!await _isContainedRegularFile(asset.payloadFile, versionEntity)) {
          continue;
        }
        if (await asset.payloadFile.length() != asset.sizeBytes) continue;
        installed.add(asset);
      }
    }

    installed.sort((a, b) {
      final idCmp = a.id.compareTo(b.id);
      if (idCmp != 0) return idCmp;
      return a.version.compareTo(b.version);
    });
    return List<InstalledOnDemandAsset>.unmodifiable(installed);
  }

  /// Removes all installed versions of [assetId] from app-private storage.
  Future<bool> uninstall(String assetId) async {
    if (!_isSafeSegment(assetId)) {
      return false;
    }
    final root = assetsRootDirectory;
    if (!await root.exists()) {
      return false;
    }
    final targetDir = Directory(p.normalize(p.join(root.path, assetId)));
    if (!await targetDir.exists()) {
      return false;
    }

    final canonicalRoot = await root.resolveSymbolicLinks();
    final canonicalTarget = await targetDir.resolveSymbolicLinks();
    if (!p.isWithin(canonicalRoot, canonicalTarget)) {
      return false;
    }

    await targetDir.delete(recursive: true);
    return true;
  }

  Directory _versionDirectory(String id, String version) {
    return Directory(
      p.normalize(p.join(assetsRootDirectory.path, id, version)),
    );
  }

  Future<Stream<List<int>>> _openDownloadStream(
    Uri uri, {
    bool Function()? isCancelled,
  }) async {
    if (_fetcher != null) {
      return _fetcher!(uri, isCancelled: isCancelled);
    }

    final scheme = uri.scheme.toLowerCase();
    if (scheme != 'https' && scheme != 'http') {
      throw const _AssetDownloadException(
        'invalid_download_uri',
        'Asset downloads require an HTTP(S) URL.',
      );
    }

    final ownsClient = _httpClient == null;
    final client = _httpClient ?? http.Client();
    try {
      final request = http.Request('GET', uri);
      final response = await client.send(request);
      if (response.statusCode < 200 || response.statusCode >= 300) {
        if (ownsClient) client.close();
        throw _AssetDownloadException(
          'http_${response.statusCode}',
          'Asset download failed with HTTP status ${response.statusCode}.',
        );
      }
      if (!ownsClient) {
        return response.stream;
      }
      final controller = StreamController<List<int>>();
      late final StreamSubscription<List<int>> sub;
      sub = response.stream.listen(
        controller.add,
        onError: controller.addError,
        onDone: () async {
          client.close();
          await controller.close();
        },
        cancelOnError: true,
      );
      controller.onCancel = () async {
        await sub.cancel();
        client.close();
      };
      return controller.stream;
    } catch (error) {
      if (ownsClient) client.close();
      rethrow;
    }
  }

  Future<InstalledOnDemandAsset?> _readReceipt(
    File receiptFile,
    Directory versionDir,
  ) async {
    try {
      final raw = jsonDecode(await receiptFile.readAsString());
      if (raw is! Map) return null;
      final id = raw['id'];
      final version = raw['version'];
      final kindName = raw['kind'];
      final hash = raw['sha256'];
      final sizeBytes = raw['sizeBytes'];
      final minAppVersion = raw['minAppVersion'];
      final fileName = raw['fileName'];
      final description = raw['description'];
      final installedAtRaw = raw['installedAt'];

      if (id is! String ||
          version is! String ||
          kindName is! String ||
          hash is! String ||
          sizeBytes is! int ||
          sizeBytes <= 0 ||
          minAppVersion is! String ||
          fileName is! String ||
          !_isSafeSegment(fileName) ||
          description is! String ||
          installedAtRaw is! String) {
        return null;
      }

      final kind = OnDemandAssetKind.values.byName(kindName);
      final installedAt = DateTime.tryParse(installedAtRaw);
      if (installedAt == null) return null;

      return InstalledOnDemandAsset(
        id: id,
        version: version,
        kind: kind,
        sha256: hash.toLowerCase(),
        sizeBytes: sizeBytes,
        minAppVersion: minAppVersion,
        fileName: fileName,
        description: description,
        installedAt: installedAt,
        payloadFile: File(p.join(versionDir.path, fileName)),
      );
    } catch (_) {
      return null;
    }
  }

  Future<bool> _isContainedRegularFile(File file, Directory parentDir) async {
    if (!await file.exists()) return false;
    try {
      final canonicalParent = await parentDir.resolveSymbolicLinks();
      final canonicalFile = await file.resolveSymbolicLinks();
      if (!p.isWithin(canonicalParent, canonicalFile)) {
        return false;
      }
      return FileSystemEntity.isFile(canonicalFile);
    } on FileSystemException {
      return false;
    }
  }

  String? _validateSpec(OnDemandAssetSpec spec) {
    if (!_isSafeSegment(spec.id)) {
      return 'Invalid asset id: "${spec.id}".';
    }
    if (!_isSafeSegment(spec.version)) {
      return 'Invalid asset version: "${spec.version}".';
    }
    if (!_isSafeSegment(spec.fileName)) {
      return 'Invalid asset fileName: "${spec.fileName}".';
    }
    if (!_sha256HexPattern.hasMatch(spec.normalizedSha256)) {
      return 'Asset sha256 must be a 64-character hex digest.';
    }
    if (spec.sizeBytes <= 0) {
      return 'Asset sizeBytes must be greater than zero.';
    }
    if (!spec.downloadUri.hasScheme || spec.downloadUri.toString().isEmpty) {
      return 'Asset downloadUri must be an absolute URI.';
    }
    if (_parseSemver(spec.minAppVersion) == null) {
      return 'Asset minAppVersion "${spec.minAppVersion}" is not valid semver.';
    }
    return null;
  }

  static bool _isSafeSegment(String value) {
    if (value.isEmpty || value == '.' || value == '..') return false;
    if (value.contains('/') || value.contains('\\')) return false;
    return _safeSegmentPattern.hasMatch(value);
  }

  static bool _isAppVersionCompatible({
    required String currentVersion,
    required String minVersion,
  }) {
    final current = _parseSemver(currentVersion);
    final minimum = _parseSemver(minVersion);
    if (current == null || minimum == null) return false;
    for (var i = 0; i < 3; i++) {
      if (current[i] != minimum[i]) {
        return current[i] > minimum[i];
      }
    }
    return true;
  }

  static List<int>? _parseSemver(String raw) {
    final cleaned = raw.trim().split('+').first.split('-').first;
    final parts = cleaned.split('.');
    if (parts.isEmpty || parts.length > 3) return null;
    final parsed = <int>[0, 0, 0];
    for (var i = 0; i < parts.length; i++) {
      final n = int.tryParse(parts[i]);
      if (n == null || n < 0) return null;
      parsed[i] = n;
    }
    return parsed;
  }

  static Future<void> _closeAndDelete(IOSink? sink, File file) async {
    if (sink != null) {
      try {
        await sink.close();
      } catch (_) {}
    }
    await _safeDeleteFile(file);
  }

  static Future<void> _safeDeleteFile(File file) async {
    try {
      if (await file.exists()) {
        await file.delete();
      }
    } catch (_) {}
  }
}

class _SingleDigestSink implements Sink<Digest> {
  Digest? value;

  @override
  void add(Digest data) {
    value = data;
  }

  @override
  void close() {}
}

class _AssetDownloadException implements Exception {
  const _AssetDownloadException(this.code, this.message);

  final String code;
  final String message;
}

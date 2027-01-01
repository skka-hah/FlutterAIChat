import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:ai_chat/models/llm/llm_config.dart';
import 'package:ai_chat/models/llm/runtime/provider_file_cache.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

class _FakeFileUploader extends ProviderFileUploader {
  _FakeFileUploader(this._onUpload);

  final Future<CachedProviderFileRef> Function(int callNumber, String purpose)
      _onUpload;
  int callCount = 0;

  @override
  Future<CachedProviderFileRef> uploadBytes({
    required Uint8List bytes,
    required String fileName,
    required String mimeType,
    required String purpose,
    required LLMConfig runtimeConfig,
    Duration? timeout,
  }) {
    callCount += 1;
    return _onUpload(callCount, purpose);
  }
}

void main() {
  group('ProviderFileCache', () {
    test('stores, retrieves, evicts LRU entries, and promotes on lookup', () {
      var now = DateTime.utc(2027, 1, 1, 10, 0, 0);
      final cache = ProviderFileCache(
        maxEntries: 2,
        defaultTtl: const Duration(hours: 12),
        clock: () => now,
      );

      final k1 = ProviderFileCacheKey(
        sha256: 'AAA',
        providerId: 'openai',
        baseUrlFingerprint: 'fp-1',
        purpose: 'vision',
      );
      final k2 = ProviderFileCacheKey(
        sha256: 'BBB',
        providerId: 'openai',
        baseUrlFingerprint: 'fp-1',
        purpose: 'vision',
      );
      final k3 = ProviderFileCacheKey(
        sha256: 'CCC',
        providerId: 'openai',
        baseUrlFingerprint: 'fp-1',
        purpose: 'vision',
      );

      final ref1 = CachedProviderFileRef(
        fileId: 'file-1',
        mimeType: 'image/png',
        byteSize: 100,
        uploadedAt: now,
      );
      final ref2 = CachedProviderFileRef(
        fileId: 'file-2',
        mimeType: 'image/png',
        byteSize: 200,
        uploadedAt: now,
      );
      final ref3 = CachedProviderFileRef(
        fileId: 'file-3',
        mimeType: 'image/png',
        byteSize: 300,
        uploadedAt: now,
      );

      cache.put(k1, ref1);
      cache.put(k2, ref2);
      // Touch k1 so k2 becomes the least-recently-used key.
      expect(cache.lookup(k1)?.fileId, 'file-1');

      cache.put(k3, ref3);
      expect(cache.length, 2);
      expect(cache.lookup(k2), isNull);
      expect(cache.lookup(k1)?.fileId, 'file-1');
      expect(cache.lookup(k3)?.fileId, 'file-3');
    });

    test('expires entries based on injectable clock and explicit expiresAt', () {
      var now = DateTime.utc(2027, 1, 1, 10, 0, 0);
      final cache = ProviderFileCache(
        maxEntries: 8,
        defaultTtl: const Duration(hours: 12),
        clock: () => now,
      );

      final defaultTtlKey = ProviderFileCacheKey(
        sha256: 'abc',
        providerId: 'p1',
        baseUrlFingerprint: 'fp',
        purpose: 'vision',
      );
      final customExpiryKey = ProviderFileCacheKey(
        sha256: 'def',
        providerId: 'p1',
        baseUrlFingerprint: 'fp',
        purpose: 'user_data',
      );

      cache.put(
        defaultTtlKey,
        CachedProviderFileRef(
          fileId: 'file-default',
          mimeType: 'image/png',
          byteSize: 10,
          uploadedAt: now,
        ),
      );
      cache.put(
        customExpiryKey,
        CachedProviderFileRef(
          fileId: 'file-short',
          mimeType: 'application/pdf',
          byteSize: 20,
          uploadedAt: now,
          expiresAt: now.add(const Duration(minutes: 30)),
        ),
      );

      now = now.add(const Duration(minutes: 30));
      expect(cache.lookup(customExpiryKey), isNull);
      expect(cache.lookup(defaultTtlKey)?.fileId, 'file-default');

      now = now.add(const Duration(hours: 12));
      expect(cache.lookup(defaultTtlKey), isNull);
      expect(cache.length, 0);
    });

    test('supports invalidate, invalidateProvider, and clear', () {
      final now = DateTime.utc(2027, 1, 1, 10, 0, 0);
      final cache = ProviderFileCache(clock: () => now);

      final kA1 = ProviderFileCacheKey(
        sha256: '111',
        providerId: 'provider-a',
        baseUrlFingerprint: 'fp',
        purpose: 'vision',
      );
      final kA2 = ProviderFileCacheKey(
        sha256: '222',
        providerId: 'provider-a',
        baseUrlFingerprint: 'fp',
        purpose: 'user_data',
      );
      final kB1 = ProviderFileCacheKey(
        sha256: '111',
        providerId: 'provider-b',
        baseUrlFingerprint: 'fp',
        purpose: 'vision',
      );

      final ref = CachedProviderFileRef(
        fileId: 'file-x',
        mimeType: 'image/png',
        byteSize: 4,
        uploadedAt: now,
      );
      cache
        ..put(kA1, ref)
        ..put(kA2, ref)
        ..put(kB1, ref);

      cache.invalidate(kA1);
      expect(cache.lookup(kA1), isNull);
      expect(cache.lookup(kA2), isNotNull);

      cache.invalidateProvider('provider-a');
      expect(cache.lookup(kA2), isNull);
      expect(cache.lookup(kB1), isNotNull);

      cache.clear();
      expect(cache.length, 0);
    });

    test('normalizes sha256 case and URL trailing slash in key fingerprint', () {
      final fp1 = ProviderFileCacheKey.fingerprintBaseUrl(
        'https://API.Example.com/v1/',
      );
      final fp2 = ProviderFileCacheKey.fingerprintBaseUrl(
        'https://api.example.com/v1',
      );
      expect(fp1, fp2);

      final k1 = ProviderFileCacheKey(
        sha256: 'ABCDEF',
        providerId: 'openai',
        baseUrlFingerprint: fp1,
        purpose: 'vision',
      );
      final k2 = ProviderFileCacheKey(
        sha256: 'abcdef',
        providerId: 'openai',
        baseUrlFingerprint: fp2,
        purpose: 'vision',
      );
      expect(k1, k2);
      expect(k1.hashCode, k2.hashCode);
    });
  });

  group('OpenAiProviderFileUploader', () {
    test('builds <baseUrl>/files URI from common endpoint variants', () {
      expect(
        OpenAiProviderFileUploader.buildFilesUri('https://api.openai.com/v1')
            .toString(),
        'https://api.openai.com/v1/files',
      );
      expect(
        OpenAiProviderFileUploader.buildFilesUri(
          'https://api.openai.com/v1/chat/completions',
        ).toString(),
        'https://api.openai.com/v1/files',
      );
      expect(
        OpenAiProviderFileUploader.buildFilesUri(
          'https://api.openai.com/v1/responses',
        ).toString(),
        'https://api.openai.com/v1/files',
      );
      expect(
        OpenAiProviderFileUploader.buildFilesUri(
          'https://api.openai.com/v1/files/',
        ).toString(),
        'https://api.openai.com/v1/files',
      );
    });

    test('uploads multipart bytes with Bearer token and parses response',
        () async {
      Uri? capturedUri;
      String? capturedAuth;
      String? capturedBody;
      final now = DateTime.utc(2027, 1, 1, 12, 0, 0);
      final expiresEpochSec =
          now.add(const Duration(hours: 6)).millisecondsSinceEpoch ~/ 1000;

      final client = MockClient((request) async {
        capturedUri = request.url;
        capturedAuth = request.headers['Authorization'];
        capturedBody = request.body;
        return http.Response(
          jsonEncode({
            'id': 'file-abc123',
            'bytes': 5,
            'expires_at': expiresEpochSec,
          }),
          200,
          headers: {'content-type': 'application/json'},
        );
      });

      final uploader = OpenAiProviderFileUploader(
        httpClient: client,
        clock: () => now,
      );

      final ref = await uploader.uploadBytes(
        bytes: Uint8List.fromList([1, 2, 3, 4, 5]),
        fileName: 'chart.png',
        mimeType: 'image/png',
        purpose: 'vision',
        runtimeConfig: const LLMConfig(
          apiKey: 'sk-test-token',
          apiUrl: 'https://api.openai.com/v1/responses',
          model: 'gpt-5',
        ),
      );

      expect(capturedUri.toString(), 'https://api.openai.com/v1/files');
      expect(capturedAuth, 'Bearer sk-test-token');
      expect(capturedBody, contains('name="purpose"'));
      expect(capturedBody, contains('vision'));
      expect(capturedBody, contains('filename="chart.png"'));
      expect(ref.fileId, 'file-abc123');
      expect(ref.byteSize, 5);
      expect(ref.mimeType, 'image/png');
      expect(ref.expiresAt, DateTime.utc(2027, 1, 1, 18, 0, 0));
    });

    test('throws ClientException on non-2xx upload response', () async {
      final client = MockClient(
        (_) async => http.Response('{"error":"quota exceeded"}', 429),
      );
      final uploader = OpenAiProviderFileUploader(httpClient: client);

      await expectLater(
        uploader.uploadBytes(
          bytes: Uint8List.fromList([9, 8]),
          fileName: 'doc.pdf',
          mimeType: 'application/pdf',
          purpose: 'user_data',
          runtimeConfig: const LLMConfig(
            apiKey: 'sk-test',
            apiUrl: 'https://api.openai.com/v1',
            model: 'gpt-5',
          ),
        ),
        throwsA(isA<http.ClientException>()),
      );
    });
  });

  group('ProviderFileUploadCoordinator', () {
    const config = LLMConfig(
      apiKey: 'sk-test',
      apiUrl: 'https://api.openai.com/v1',
      model: 'gpt-5',
    );

    test('deduplicates concurrent in-flight uploads and serves cached hits',
        () async {
      final now = DateTime.utc(2027, 1, 1, 12, 0, 0);
      final gate = Completer<CachedProviderFileRef>();
      final uploader = _FakeFileUploader((_, __) => gate.future);
      final cache = ProviderFileCache(clock: () => now);
      final coordinator = ProviderFileUploadCoordinator(
        cache: cache,
        uploader: uploader,
      );
      final payload = Uint8List.fromList(utf8.encode('same-image-bytes'));

      final firstFuture = coordinator.ensureUploaded(
        bytes: payload,
        fileName: 'a.png',
        mimeType: 'image/png',
        purpose: 'vision',
        providerId: 'openai-main',
        runtimeConfig: config,
      );
      final secondFuture = coordinator.ensureUploaded(
        bytes: payload,
        fileName: 'a.png',
        mimeType: 'image/png',
        purpose: 'vision',
        providerId: 'openai-main',
        runtimeConfig: config,
      );

      expect(uploader.callCount, 1);
      gate.complete(
        CachedProviderFileRef(
          fileId: 'file-singleflight',
          mimeType: 'image/png',
          byteSize: payload.length,
          uploadedAt: now,
        ),
      );

      final results = await Future.wait([firstFuture, secondFuture]);
      expect(results[0].fileId, 'file-singleflight');
      expect(results[1].fileId, 'file-singleflight');

      // Subsequent call hits the cache without invoking uploader.
      final third = await coordinator.ensureUploaded(
        bytes: payload,
        fileName: 'a.png',
        mimeType: 'image/png',
        purpose: 'vision',
        providerId: 'openai-main',
        runtimeConfig: config,
      );
      expect(third.fileId, 'file-singleflight');
      expect(uploader.callCount, 1);
    });

    test('clears in-flight slot on failure so subsequent retry succeeds',
        () async {
      final now = DateTime.utc(2027, 1, 1, 12, 0, 0);
      final uploader = _FakeFileUploader((callNumber, _) async {
        if (callNumber == 1) {
          throw StateError('transient upload error');
        }
        return CachedProviderFileRef(
          fileId: 'file-retried',
          mimeType: 'image/png',
          byteSize: 4,
          uploadedAt: now,
        );
      });
      final cache = ProviderFileCache(clock: () => now);
      final coordinator = ProviderFileUploadCoordinator(
        cache: cache,
        uploader: uploader,
      );
      final payload = Uint8List.fromList([1, 2, 3, 4]);

      await expectLater(
        coordinator.ensureUploaded(
          bytes: payload,
          fileName: 'retry.png',
          mimeType: 'image/png',
          purpose: 'vision',
          providerId: 'openai-main',
          runtimeConfig: config,
        ),
        throwsStateError,
      );
      expect(cache.length, 0);

      final retried = await coordinator.ensureUploaded(
        bytes: payload,
        fileName: 'retry.png',
        mimeType: 'image/png',
        purpose: 'vision',
        providerId: 'openai-main',
        runtimeConfig: config,
      );
      expect(retried.fileId, 'file-retried');
      expect(uploader.callCount, 2);
      expect(cache.length, 1);
    });
  });
}

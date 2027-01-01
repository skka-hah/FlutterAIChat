@Tags(['unit'])
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:ai_chat/services/capabilities/host_capability.dart';
import 'package:ai_chat/services/capabilities/on_demand_asset_manager.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

class _FakeProvider implements CapabilityProvider<String, String> {
  _FakeProvider({
    required this.backendKind,
    this.priority = 0,
    required this.availability,
    this.throwOnProbe = false,
    this.log,
    required this.label,
  });

  @override
  final CapabilityBackendKind backendKind;

  @override
  final int priority;

  final CapabilityAvailability availability;
  final bool throwOnProbe;
  final List<String>? log;
  final String label;

  @override
  Future<CapabilityAvailability> checkAvailability(String request) async {
    log?.add('probe:$label');
    if (throwOnProbe) {
      throw StateError('probe boom');
    }
    return availability;
  }

  @override
  Future<String> execute(
    String request, {
    bool Function()? isCancelled,
  }) async {
    log?.add('exec:$label');
    return '$label:$request';
  }
}

void main() {
  group('CapabilityRouter', () {
    test(
        'evaluates providers in deterministic tier + priority order and executes first ready provider',
        () async {
      final log = <String>[];
      final router = CapabilityRouter<String, String>(
        providers: [
          _FakeProvider(
            label: 'mcp',
            backendKind: CapabilityBackendKind.remoteMcp,
            priority: 999,
            availability:
                const CapabilityReady(CapabilityBackendKind.remoteMcp),
            log: log,
          ),
          _FakeProvider(
            label: 'ext',
            backendKind: CapabilityBackendKind.dynamicExtension,
            priority: 50,
            availability:
                const CapabilityReady(CapabilityBackendKind.dynamicExtension),
            log: log,
          ),
          _FakeProvider(
            label: 'dart_low',
            backendKind: CapabilityBackendKind.pureDart,
            priority: 10,
            availability: const CapabilityReady(CapabilityBackendKind.pureDart),
            log: log,
          ),
          _FakeProvider(
            label: 'dart_high',
            backendKind: CapabilityBackendKind.pureDart,
            priority: 80,
            availability: const CapabilityReady(
              CapabilityBackendKind.pureDart,
              detail: 'pure-dart-fast',
            ),
            log: log,
          ),
          _FakeProvider(
            label: 'native_unready',
            backendKind: CapabilityBackendKind.nativePlatform,
            priority: 100,
            availability: const CapabilityUnsupported('Native missing'),
            log: log,
          ),
        ],
      );

      final result = await router.execute('doc.pdf');
      expect(result, isA<CapabilityRouteSuccess<String>>());
      final success = result as CapabilityRouteSuccess<String>;
      expect(success.value, 'dart_high:doc.pdf');
      expect(success.backend, CapabilityBackendKind.pureDart);
      expect(success.detail, 'pure-dart-fast');
      expect(log, ['probe:native_unready', 'probe:dart_high', 'exec:dart_high']);
    });

    test(
        'returns best actionable status in precedence installable > remoteAvailable > unsupported',
        () async {
      const installable = CapabilityInstallable(
        assetId: 'ocr-zh',
        version: '1.2.0',
        sizeBytes: 12000000,
        description: 'Offline Chinese OCR weights',
      );
      const remote = CapabilityRemoteAvailable(
        serverName: 'Media Server',
        toolName: 'mcp__media__transcode',
      );

      final routerWithInstallable = CapabilityRouter<String, String>(
        providers: [
          _FakeProvider(
            label: 'native',
            backendKind: CapabilityBackendKind.nativePlatform,
            availability: const CapabilityUnsupported('Not on Web'),
          ),
          _FakeProvider(
            label: 'remote',
            backendKind: CapabilityBackendKind.remoteMcp,
            availability: remote,
          ),
          _FakeProvider(
            label: 'ext',
            backendKind: CapabilityBackendKind.dynamicExtension,
            availability: installable,
          ),
        ],
      );

      final r1 = await routerWithInstallable.execute('req');
      expect(r1, isA<CapabilityRouteUnavailable<String>>());
      expect(
        (r1 as CapabilityRouteUnavailable<String>).availability,
        same(installable),
      );

      final routerWithRemote = CapabilityRouter<String, String>(
        providers: [
          _FakeProvider(
            label: 'native',
            backendKind: CapabilityBackendKind.nativePlatform,
            availability: const CapabilityUnsupported('Not on Web'),
          ),
          _FakeProvider(
            label: 'remote',
            backendKind: CapabilityBackendKind.remoteMcp,
            availability: remote,
          ),
        ],
      );

      final r2 = await routerWithRemote.execute('req');
      expect(
        (r2 as CapabilityRouteUnavailable<String>).availability,
        same(remote),
      );

      final routerAllUnsupported = CapabilityRouter<String, String>(
        providers: [
          _FakeProvider(
            label: 'native',
            backendKind: CapabilityBackendKind.nativePlatform,
            throwOnProbe: true,
            availability: const CapabilityUnsupported('unused'),
          ),
          _FakeProvider(
            label: 'dart',
            backendKind: CapabilityBackendKind.pureDart,
            availability: const CapabilityUnsupported('Codec not in pure Dart'),
          ),
        ],
      );

      final r3 = await routerAllUnsupported.execute('req');
      final avail3 = (r3 as CapabilityRouteUnavailable<String>).availability;
      expect(avail3, isA<CapabilityUnsupported>());
      final reason = (avail3 as CapabilityUnsupported).reason;
      expect(reason, contains('probe boom'));
      expect(reason, contains('Codec not in pure Dart'));
    });

    test('honors cancellation before probing providers', () async {
      final log = <String>[];
      final router = CapabilityRouter<String, String>(
        providers: [
          _FakeProvider(
            label: 'native',
            backendKind: CapabilityBackendKind.nativePlatform,
            availability:
                const CapabilityReady(CapabilityBackendKind.nativePlatform),
            log: log,
          ),
        ],
      );

      final res = await router.execute('req', isCancelled: () => true);
      expect(res, isA<CapabilityRouteUnavailable<String>>());
      expect(
        ((res as CapabilityRouteUnavailable<String>).availability
                as CapabilityUnsupported)
            .reason,
        'cancelled',
      );
      expect(log, isEmpty);
    });
  });

  group('OnDemandAssetManager', () {
    late Directory tempRoot;

    setUp(() async {
      tempRoot = await Directory.systemTemp.createTemp('on_demand_assets_');
    });

    tearDown(() async {
      if (await tempRoot.exists()) {
        await tempRoot.delete(recursive: true);
      }
    });

    OnDemandAssetSpec specForBytes(
      List<int> bytes, {
      String id = 'whisper-tiny-int8',
      String version = '1.0.0',
      String minAppVersion = '1.0.0',
      String? sha256Override,
      int? sizeOverride,
      OnDemandAssetKind kind = OnDemandAssetKind.model,
      String fileName = 'weights.bin',
    }) {
      return OnDemandAssetSpec(
        id: id,
        version: version,
        sha256: sha256Override ?? sha256.convert(bytes).toString(),
        sizeBytes: sizeOverride ?? bytes.length,
        minAppVersion: minAppVersion,
        kind: kind,
        downloadUri: Uri.parse('https://cdn.example.com/assets/$id/$version'),
        description: 'Offline ASR model weights',
        fileName: fileName,
      );
    }

    test('refuses unconfirmed installs without calling fetcher or writing disk',
        () async {
      var fetchCalled = false;
      final manager = OnDemandAssetManager(
        appPrivateRootDirectory: tempRoot,
        fetcher: (uri, {isCancelled}) async {
          fetchCalled = true;
          return const Stream.empty();
        },
      );
      final spec = specForBytes(utf8.encode('model-payload'));

      final result = await manager.install(spec, userConfirmed: false);
      expect(result.ok, isFalse);
      expect(result.errorCode, 'confirmation_required');
      expect(fetchCalled, isFalse);
      expect(await manager.isInstalled(spec), isFalse);
    });

    test('rejects incompatible minAppVersion and path traversal spec IDs',
        () async {
      final manager = OnDemandAssetManager(
        appPrivateRootDirectory: tempRoot,
        currentAppVersion: '1.2.0+4',
        fetcher: (uri, {isCancelled}) async => const Stream.empty(),
      );

      final tooNew = specForBytes(
        utf8.encode('abc'),
        minAppVersion: '1.3.0',
      );
      final versionResult = await manager.install(tooNew, userConfirmed: true);
      expect(versionResult.ok, isFalse);
      expect(versionResult.errorCode, 'incompatible_app_version');

      final badId = specForBytes(
        utf8.encode('abc'),
        id: '../escape',
      );
      final idResult = await manager.install(badId, userConfirmed: true);
      expect(idResult.ok, isFalse);
      expect(idResult.errorCode, 'invalid_asset_spec');
    });

    test(
        'installs verified asset atomically under extensions/assets, lists, re-verifies, and uninstalls',
        () async {
      final payload = utf8.encode('offline-font-binary-content-1234567890');
      final spec = specForBytes(
        payload,
        id: 'cjk-serif-pack',
        version: '2.1.0',
        kind: OnDemandAssetKind.font,
        fileName: 'cjk.otf',
      );
      final progressEvents = <(int, int)>[];

      final manager = OnDemandAssetManager(
        appPrivateRootDirectory: tempRoot,
        currentAppVersion: '1.0.0+1',
        fetcher: (uri, {isCancelled}) async => Stream<List<int>>.fromIterable([
          payload.sublist(0, 12),
          payload.sublist(12),
        ]),
      );

      final installResult = await manager.install(
        spec,
        userConfirmed: true,
        onProgress: (received, total) => progressEvents.add((received, total)),
      );
      expect(installResult.ok, isTrue);
      expect(installResult.asset, isNotNull);
      expect(progressEvents, [
        (12, payload.length),
        (payload.length, payload.length),
      ]);

      expect(await manager.isInstalled(spec), isTrue);
      final resolved = await manager.resolveInstalledFile(spec);
      expect(resolved, isNotNull);
      expect(
        p.isWithin(
          p.join(tempRoot.path, 'extensions', 'assets', 'cjk-serif-pack', '2.1.0'),
          resolved!.path,
        ),
        isTrue,
      );
      expect(await resolved.readAsBytes(), payload);

      final installedList = await manager.listInstalled();
      expect(installedList, hasLength(1));
      expect(installedList.single.id, 'cjk-serif-pack');
      expect(installedList.single.sizeBytes, payload.length);

      // Tampering payload size invalidates resolveInstalledFile.
      await resolved.writeAsBytes([1, 2, 3]);
      expect(await manager.isInstalled(spec), isFalse);

      // Uninstall cleans up directory completely.
      expect(await manager.uninstall('cjk-serif-pack'), isTrue);
      expect(await manager.uninstall('cjk-serif-pack'), isFalse);
      expect(await manager.listInstalled(), isEmpty);
    });

    test('rolls back staging file on SHA-256 mismatch, size mismatch, or cancellation',
        () async {
      final payload = utf8.encode('good-payload-bytes');
      final stagingDir = Directory(
        p.join(tempRoot.path, 'extensions', 'assets', '.staging'),
      );

      // 1. SHA-256 mismatch
      final badHashSpec = specForBytes(
        payload,
        id: 'bad-hash',
        sha256Override: '0' * 64,
      );
      final manager1 = OnDemandAssetManager(
        appPrivateRootDirectory: tempRoot,
        fetcher: (uri, {isCancelled}) async => Stream.value(payload),
      );
      final res1 = await manager1.install(badHashSpec, userConfirmed: true);
      expect(res1.ok, isFalse);
      expect(res1.errorCode, 'checksum_mismatch');
      expect(await manager1.isInstalled(badHashSpec), isFalse);
      expect(await stagingDir.list().toList(), isEmpty);

      // 2. Oversized stream aborts early with size_mismatch
      final shortSpec = specForBytes(
        payload,
        id: 'oversized-stream',
        sizeOverride: 5,
      );
      final res2 = await manager1.install(shortSpec, userConfirmed: true);
      expect(res2.ok, isFalse);
      expect(res2.errorCode, 'size_mismatch');
      expect(await stagingDir.list().toList(), isEmpty);

      // 3. Mid-stream cancellation cleans up staging file
      var cancelled = false;
      final cancelSpec = specForBytes(payload, id: 'cancel-midway');
      final manager3 = OnDemandAssetManager(
        appPrivateRootDirectory: tempRoot,
        fetcher: (uri, {isCancelled}) async {
          final controller = StreamController<List<int>>();
          controller.add(payload.sublist(0, 4));
          cancelled = true;
          controller.add(payload.sublist(4));
          unawaited(controller.close());
          return controller.stream;
        },
      );
      final res3 = await manager3.install(
        cancelSpec,
        userConfirmed: true,
        isCancelled: () => cancelled,
      );
      expect(res3.ok, isFalse);
      expect(res3.errorCode, 'cancelled');
      expect(await manager3.isInstalled(cancelSpec), isFalse);
      expect(await stagingDir.list().toList(), isEmpty);
    });
  });
}

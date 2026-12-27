import 'dart:convert';
import 'dart:io';

import 'package:ai_chat/repositories/llm_local_defaults.dart';
import 'package:ai_chat/services/debug_assets.dart';
import 'package:ai_chat/services/debug_test_case_loader.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as path;

void main() {
  test('headless cases come from the same checked-in library', () async {
    final source =
        jsonDecode(await File('assets/debug/test_cases.json').readAsString())
            as Map;
    final loaded = await AssetDebugTestCaseLoader().load();
    expect(loaded.allCases, isNotEmpty);
    expect(loaded.allCases.map((item) => item.id), [
      for (final item in source['cases'] as List)
        if (item['enabled'] != false) item['id'],
    ]);
  });

  test('Apple debug resources stay in the main app bundle', () {
    expect(
      DebugAsset.defaults.applePath('Runner.app/Runner', macOS: false),
      path.join('Runner.app', 'DebugAssets', 'config/local_defaults.json'),
    );
    expect(
      DebugAsset.cases
          .applePath('Example.app/Contents/MacOS/Example', macOS: true),
      path.join('Example.app/Contents', 'Resources', 'DebugAssets',
          'assets/debug/test_cases.json'),
    );
  });

  test('missing or invalid private defaults leave setup empty', () async {
    for (final source in [null, '', 'invalid', '[]', '{}']) {
      final bundle = _DebugBundle(source);
      expect(await AssetLlmLocalDefaultsLoader(assetBundle: bundle).load(),
          isNull);
      expect(bundle.requests, ['config/local_defaults.json']);
    }
  });

  test('debug defaults retain the existing provider schema', () async {
    final bundle = _DebugBundle(jsonEncode({
      'default_provider_id': 'fixture',
      'providers': [
        {
          'id': 'fixture',
          'name': 'Fixture',
          'base_url': 'https://offline.invalid',
          'models': [
            {'id': 'example'}
          ],
        },
      ],
    }));
    final settings =
        await AssetLlmLocalDefaultsLoader(assetBundle: bundle).load();
    expect(settings?.providers.single.models.single.id, 'example');
    expect(bundle.requests, ['config/local_defaults.json']);
  });
}

class _DebugBundle extends CachingAssetBundle {
  _DebugBundle(this.source);

  final String? source;
  final requests = <String>[];

  @override
  Future<ByteData> load(String key) => throw UnimplementedError();

  @override
  Future<String> loadString(String key, {bool cache = true}) async {
    requests.add(key);
    return source ?? (throw StateError('Missing debug file'));
  }
}

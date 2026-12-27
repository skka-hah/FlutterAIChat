import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as path;

/// Development resources are excluded from the public Flutter asset manifest.
enum DebugAsset {
  cases('assets/debug/test_cases.json'),
  defaults('config/local_defaults.json');

  const DebugAsset(this.key);

  /// Relative key shared by Android's debug assets and the Apple build phase.
  final String key;

  /// Loads a fixed debug resource without probing any path in Profile/Release.
  Future<String> read({AssetBundle? bundle}) async {
    if (!kDebugMode) throw StateError('Debug assets unavailable');
    if (bundle != null) return bundle.loadString(key);
    if (kIsWeb) return _readWeb();
    if (Platform.isAndroid) return rootBundle.loadString(key);
    if (Platform.isIOS || Platform.isMacOS) {
      final executable = Platform.resolvedExecutable;
      if (Platform.isIOS ||
          path.basename(path.dirname(executable)) == 'MacOS') {
        return File(applePath(executable, macOS: Platform.isMacOS))
            .readAsString();
      }
    }
    // flutter_tester and desktop development read cases from the checkout.
    // Live tests inject their own provider configuration explicitly.
    if (this == defaults && Platform.environment.containsKey('FLUTTER_TEST')) {
      throw StateError('No private defaults in unit tests');
    }
    return File(key).readAsString();
  }

  /// iOS uses the bundle root. macOS stores resources beside Contents/MacOS.
  @visibleForTesting
  String applePath(String executable, {required bool macOS}) {
    final parent = path.dirname(executable);
    final resources =
        macOS ? path.join(path.dirname(parent), 'Resources') : parent;
    return path.join(resources, 'DebugAssets', key);
  }

  Future<String> _readWeb() async {
    if (this == cases) {
      // Inject public cases at debug launch; never stage them under web/.
      const encoded = String.fromEnvironment('DEBUG_CASES_BASE64');
      if (encoded.isEmpty) throw StateError('Missing DEBUG_CASES_BASE64');
      return utf8.decode(base64Decode(encoded));
    }
    final uri = Uri.base;
    if (!{'127.0.0.1', 'localhost', '::1'}.contains(uri.host)) {
      throw StateError('Private defaults require a local debug server');
    }
    final response = await http.get(uri.resolve(key));
    if (response.statusCode != 200) throw StateError('Missing debug defaults');
    return utf8.decode(response.bodyBytes);
  }
}

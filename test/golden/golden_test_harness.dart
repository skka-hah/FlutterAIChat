import 'dart:convert';

import 'package:ai_chat/theme/app_theme.dart';
import 'package:ai_chat/theme/app_theme_spec.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

bool _goldenFontsLoaded = false;

/// Loads the app's bundled typography and icon fonts once per test process
/// so golden snapshots render real glyphs instead of Flutter's Ahem fallback.
Future<void> loadGoldenTestFonts() async {
  if (_goldenFontsLoaded) {
    return;
  }
  TestWidgetsFlutterBinding.ensureInitialized();

  const bundledFamilies = <String, List<String>>{
    'AnthropicSans': <String>[
      'fonts/AnthropicSansVariable-TextRegular.ttf',
    ],
    'NotoSansCJKSC': <String>[
      'fonts/NotoSansCJKsc-Regular.otf',
      'fonts/NotoSansCJKsc-Medium.otf',
    ],
    'JetBrainsMono': <String>[
      'fonts/JetBrainsMono-Regular.ttf',
    ],
    'AIChatWelcomeSerif': <String>[
      'fonts/AIChatWelcomeSerif-Semibold.ttf',
    ],
  };

  for (final entry in bundledFamilies.entries) {
    final loader = FontLoader(entry.key);
    for (final assetPath in entry.value) {
      loader.addFont(rootBundle.load(assetPath));
    }
    await loader.load();
  }

  await _loadManifestIconFonts();
  _goldenFontsLoaded = true;
}

Future<void> _loadManifestIconFonts() async {
  try {
    final manifestJson = await rootBundle.loadString('FontManifest.json');
    final manifest = jsonDecode(manifestJson);
    if (manifest is! List) {
      return;
    }
    const iconFamilies = <String>{
      'MaterialIcons',
      'packages/cupertino_icons/CupertinoIcons',
    };
    for (final entry in manifest.whereType<Map>()) {
      final family = entry['family'];
      if (family is! String || !iconFamilies.contains(family)) {
        continue;
      }
      final fonts = entry['fonts'];
      if (fonts is! List || fonts.isEmpty) {
        continue;
      }
      final loader = FontLoader(family);
      for (final font in fonts.whereType<Map>()) {
        final asset = font['asset'];
        if (asset is String && asset.isNotEmpty) {
          loader.addFont(rootBundle.load(asset));
        }
      }
      await loader.load();
    }
  } catch (_) {
    // Some test runners omit FontManifest.json; bundled app fonts above remain loaded.
  }
}

/// Pumps [child] inside a deterministic themed [MaterialApp] viewport sized for
/// golden regression checks and resets the test view automatically on teardown.
Future<void> pumpGoldenScene(
  WidgetTester tester, {
  required Widget child,
  required AppThemeSpec theme,
  Size surfaceSize = const Size(390, 560),
  double devicePixelRatio = 1.0,
  EdgeInsetsGeometry padding = const EdgeInsets.all(16),
  List<Override> providerOverrides = const <Override>[],
}) async {
  await loadGoldenTestFonts();

  tester.view.devicePixelRatio = devicePixelRatio;
  tester.view.physicalSize = Size(
    surfaceSize.width * devicePixelRatio,
    surfaceSize.height * devicePixelRatio,
  );
  addTearDown(() {
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
  });

  await tester.pumpWidget(
    ProviderScope(
      overrides: providerOverrides,
      child: MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: AppTheme.fromSpec(theme),
        themeAnimationDuration: Duration.zero,
        home: Scaffold(
          body: SafeArea(
            child: Padding(
              padding: padding,
              child: child,
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

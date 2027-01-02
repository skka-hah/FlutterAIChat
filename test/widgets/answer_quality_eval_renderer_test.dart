@Tags(['widget'])
library;

import 'dart:convert';
import 'dart:io';

import 'package:ai_chat/providers/chat_dependency_providers.dart';
import 'package:ai_chat/theme/app_theme.dart';
import 'package:ai_chat/widgets/chat_blocks/final_response_block.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

import '../golden/golden_test_harness.dart';

/// Writes the rasterized PNG bytes produced by Flutter's native golden pipeline
/// directly to [targetFile] without comparing against a checked-in baseline.
class _PngCaptureComparator extends GoldenFileComparator {
  _PngCaptureComparator(this.targetFile);

  final File targetFile;

  @override
  Future<bool> compare(Uint8List imageBytes, Uri golden) async {
    targetFile.parent.createSync(recursive: true);
    targetFile.writeAsBytesSync(imageBytes, flush: true);
    return true;
  }

  @override
  Future<void> update(Uri golden, Uint8List imageBytes) async {
    await compare(imageBytes, golden);
  }
}

Future<void> _captureWidgetPng({
  required WidgetTester tester,
  required GlobalKey boundaryKey,
  required File outputFile,
}) async {
  final previous = goldenFileComparator;
  goldenFileComparator = _PngCaptureComparator(outputFile);
  try {
    await expectLater(
      find.byKey(boundaryKey),
      matchesGoldenFile(outputFile.path),
    );
  } finally {
    goldenFileComparator = previous;
  }
}

Future<bool> _probeNativeInteraction({
  required WidgetTester tester,
  required String kind,
}) async {
  var interacted = false;
  if (kind == 'checklist' || kind == 'quiz') {
    final targets = find.byType(InkWell);
    if (targets.evaluate().isNotEmpty) {
      await tester.tap(targets.first, warnIfMissed: false);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      interacted = true;
    }
  } else if (kind == 'controls') {
    final sliders = find.byType(Slider);
    if (sliders.evaluate().isNotEmpty) {
      final box = tester.getRect(sliders.first);
      await tester.tapAt(Offset(box.left + box.width * 0.82, box.center.dy));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      interacted = true;
    }
    final segments = find.byType(InkWell);
    if (segments.evaluate().length >= 2) {
      await tester.tap(segments.at(1), warnIfMissed: false);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      interacted = true;
    }
  }
  return interacted;
}

/// Loads Lucide icon font from FontManifest.json and pairs JetBrainsMono with
/// NotoSansCJKsc so icons and CJK code comments render cleanly offscreen.
Future<void> _loadExtraEvalFonts() async {
  try {
    final manifestJson = await rootBundle.loadString('FontManifest.json');
    final manifest = jsonDecode(manifestJson);
    if (manifest is List) {
      for (final entry in manifest.whereType<Map>()) {
        final family = entry['family'];
        if (family is! String || !family.toLowerCase().contains('lucide')) {
          continue;
        }
        final fonts = entry['fonts'];
        if (fonts is! List || fonts.isEmpty) continue;
        final loader = FontLoader(family);
        for (final font in fonts.whereType<Map>()) {
          final asset = font['asset'];
          if (asset is String && asset.isNotEmpty) {
            loader.addFont(rootBundle.load(asset));
          }
        }
        await loader.load();
      }
    }
  } catch (_) {}

  final monoWithCjk = FontLoader('JetBrainsMono')
    ..addFont(rootBundle.load('fonts/JetBrainsMono-Regular.ttf'))
    ..addFont(rootBundle.load('fonts/NotoSansCJKsc-Regular.otf'));
  await monoWithCjk.load();
}

void main() {
  final renderDirPath =
      (Platform.environment['ANSWER_QUALITY_EVAL_RENDER_DIR'] ?? '').trim();

  testWidgets(
    'renders collected Answer Quality Eval cases at 390px phone width',
    (tester) async {
      await loadGoldenTestFonts();
      await _loadExtraEvalFonts();
      final runDir = Directory(renderDirPath);
      final manifestFile = File(p.join(runDir.path, 'manifest.json'));
      expect(manifestFile.existsSync(), isTrue,
          reason: 'manifest.json missing in $renderDirPath');

      final manifest =
          jsonDecode(manifestFile.readAsStringSync()) as Map<String, dynamic>;
      final entries = ((manifest['cases'] as List?) ?? const [])
          .whereType<Map>()
          .map((e) => e.cast<String, dynamic>())
          .toList(growable: false);
      final assetsDir = Directory(p.join(runDir.path, 'assets'));
      assetsDir.createSync(recursive: true);

      const phoneWidth = 390.0;
      const surfaceHeight = 2400.0;
      tester.view.devicePixelRatio = 2.0;
      tester.view.physicalSize =
          const Size(phoneWidth * 2.0, surfaceHeight * 2.0);
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      SharedPreferences.setMockInitialValues({});
      final prefs = (await tester.runAsync(SharedPreferences.getInstance))!;

      for (final entry in entries) {
        final caseFile = File(p.join(runDir.path, entry['caseFile'] as String));
        if (!caseFile.existsSync()) continue;
        final record =
            jsonDecode(caseFile.readAsStringSync()) as Map<String, dynamic>;
        final item = (record['case'] as Map).cast<String, dynamic>();
        final caseId = item['id'] as String;
        final answer = (record['answer'] ?? '').toString();
        if (answer.trim().isEmpty) continue;

        final boundaryKey = GlobalKey();
        String? renderException;
        String? flutterInitialPng;
        String? flutterAfterPng;
        var flutterInteracted = false;

        await tester.pumpWidget(
          ProviderScope(
            key: ValueKey('eval-scope-$caseId'),
            overrides: [sharedPreferencesProvider.overrideWithValue(prefs)],
            child: MaterialApp(
              debugShowCheckedModeBanner: false,
              theme: AppTheme.light(),
              home: Scaffold(
                backgroundColor: AppTheme.light().scaffoldBackgroundColor,
                body: SingleChildScrollView(
                  child: RepaintBoundary(
                    key: boundaryKey,
                    child: Container(
                      width: phoneWidth,
                      color: AppTheme.light().scaffoldBackgroundColor,
                      padding: const EdgeInsets.fromLTRB(16, 16, 16, 24),
                      child: FinalResponseBlock(
                        title: '最终回答',
                        text: answer,
                        markdownCacheKey: 'eval-render-$caseId',
                        isStreaming: false,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));
        final exc = tester.takeException();
        if (exc != null) {
          renderException = exc.toString();
        } else {
          final initName = '${caseId}_flutter_initial.png';
          await _captureWidgetPng(
            tester: tester,
            boundaryKey: boundaryKey,
            outputFile: File(p.join(assetsDir.path, initName)),
          );
          flutterInitialPng = p.join('assets', initName);

          final probe = item['interactionProbe'];
          if (probe is Map && probe['kind'] is String) {
            final kind = probe['kind'] as String;
            if (kind == 'checklist' || kind == 'controls' || kind == 'quiz') {
              flutterInteracted = await _probeNativeInteraction(
                tester: tester,
                kind: kind,
              );
              if (flutterInteracted && tester.takeException() == null) {
                final afterName = '${caseId}_flutter_after.png';
                await _captureWidgetPng(
                  tester: tester,
                  boundaryKey: boundaryKey,
                  outputFile: File(p.join(assetsDir.path, afterName)),
                );
                flutterAfterPng = p.join('assets', afterName);
              }
            }
          }
        }

        record['renderException'] = renderException;
        record['screenshots'] = {
          'flutterInitial': flutterInitialPng,
          'flutterAfter': flutterAfterPng,
          'flutterInteracted': flutterInteracted,
        };
        caseFile.writeAsStringSync(
          const JsonEncoder.withIndent('  ').convert(record),
        );
        stdout.writeln(
          '[EVAL-RENDER] $caseId init=${flutterInitialPng != null} '
          'after=${flutterAfterPng != null} exc=${renderException != null}',
        );
      }
    },
    skip: renderDirPath.isEmpty,
  );
}

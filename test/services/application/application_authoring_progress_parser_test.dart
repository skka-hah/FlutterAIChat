import 'dart:convert';

import 'package:ai_chat/models/artifact/application_authoring_progress.dart';
import 'package:ai_chat/models/artifact/application_display.dart';
import 'package:ai_chat/models/artifact/application_runtime.dart';
import 'package:ai_chat/services/application/application_authoring_progress_parser.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('ApplicationAuthoringProgressParser', () {
    test('extracts metadata, multi-file modules, and source incrementally', () {
      final parser = ApplicationAuthoringProgressParser();
      final payload = jsonEncode({
        'id': 'star-blocks-3d',
        'title': '  星际方块 "3D"  ',
        'description': '第一人称\\俯视角切换的霓虹积木关卡\n支持触屏旋转',
        'uses': ['storage', 'haptics'],
        'runtime': 'react-three',
        'display': 'immersive',
        'orientation': 'landscape',
        'files': {
          'engine/scene.js': 'export function createScene() { return "ok"; }\n',
          'levels.json': '{"levels":[1,2,3]}',
        },
        'source': 'import { createScene } from "./engine/scene.js";\n'
            'export default function App() { return null; }',
      });

      // Stream 1 character at a time to stress every possible split boundary,
      // including mid-key, mid-escape, and mid-container.
      ApplicationAuthoringProgress? seenTitleOnly;
      ApplicationAuthoringProgress? seenFirstModuleStreaming;
      ApplicationAuthoringProgress? seenSecondModuleStreaming;
      ApplicationAuthoringProgress? seenSourceStreaming;
      late ApplicationAuthoringProgress latest;

      for (var i = 1; i <= payload.length; i++) {
        latest = parser.advance(payload.substring(0, i));
        expect(latest.totalCharacters, i);

        if (seenTitleOnly == null &&
            latest.title != null &&
            latest.description == null) {
          seenTitleOnly = latest;
        }
        if (seenFirstModuleStreaming == null &&
            latest.modules.length == 1 &&
            !latest.modules.first.completed &&
            latest.modules.first.receivedCharacters > 5) {
          seenFirstModuleStreaming = latest;
        }
        if (seenSecondModuleStreaming == null &&
            latest.modules.length == 2 &&
            latest.modules.first.completed &&
            !latest.modules.last.completed &&
            latest.modules.last.receivedCharacters > 3) {
          seenSecondModuleStreaming = latest;
        }
        if (seenSourceStreaming == null &&
            latest.isWritingSource &&
            !latest.sourceCompleted &&
            latest.sourceCharacters > 10) {
          seenSourceStreaming = latest;
        }
      }

      expect(seenTitleOnly, isNotNull);
      expect(seenTitleOnly!.title, '星际方块 "3D"');

      expect(seenFirstModuleStreaming, isNotNull);
      expect(seenFirstModuleStreaming!.modules.single.name, 'engine/scene.js');
      expect(
        seenFirstModuleStreaming.activeModule?.name,
        'engine/scene.js',
      );

      expect(seenSecondModuleStreaming, isNotNull);
      expect(seenSecondModuleStreaming!.modules[0].completed, isTrue);
      expect(seenSecondModuleStreaming.modules[1].name, 'levels.json');
      expect(seenSecondModuleStreaming.modules[1].completed, isFalse);

      expect(seenSourceStreaming, isNotNull);
      expect(seenSourceStreaming!.isWritingSource, isTrue);
      expect(seenSourceStreaming.sourceCompleted, isFalse);

      expect(latest.title, '星际方块 "3D"');
      expect(latest.description, '第一人称\\俯视角切换的霓虹积木关卡\n支持触屏旋转');
      expect(latest.runtime, ApplicationRuntime.reactThree180);
      expect(latest.displayMode, ApplicationDisplayMode.immersive);
      expect(latest.orientation, ApplicationOrientation.landscape);
      expect(latest.modeBadge, '3D · React · 沉浸');
      expect(latest.modules, hasLength(2));
      expect(
        latest.modules[0],
        const ApplicationAuthoringModuleProgress(
          name: 'engine/scene.js',
          receivedCharacters: 47,
          completed: true,
        ),
      );
      expect(
        latest.modules[1],
        const ApplicationAuthoringModuleProgress(
          name: 'levels.json',
          receivedCharacters: 18,
          completed: true,
        ),
      );
      expect(latest.activeModule, isNull);
      expect(latest.isWritingSource, isTrue);
      expect(latest.sourceCompleted, isTrue);
      expect(latest.sourceCharacters, 95);
      expect(latest.totalCharacters, payload.length);
      expect(latest, equals(ApplicationAuthoringProgressParser.parse(payload)));
    });

    test('decodes unicode escapes split across chunks and skips unknown values',
        () {
      final parser = ApplicationAuthoringProgressParser();
      const raw =
          '{"unknownObj":{"title":"Wrong","files":{"fake.js":"x"},'
          '"nested":[1,true,false,null,{"a":"b"}]},'
          '"uses":[],'
          '"title":"\\u661f\\u9645\\uD83D\\uDE80",'
          '"runtime":"three",'
          '"display":"utility",'
          '"orientation":"portrait",'
          '"source":"<div/>"}';

      // Split right inside \u661f and inside the surrogate pair.
      final cuts = [18, 45, 92, 106, 109, 114, 121, 128, raw.length];
      late ApplicationAuthoringProgress progress;
      for (final cut in cuts) {
        progress = parser.advance(raw.substring(0, cut));
      }

      expect(progress.title, '星际🚀');
      expect(progress.runtime, ApplicationRuntime.three180);
      expect(progress.displayMode, ApplicationDisplayMode.utility);
      expect(progress.orientation, ApplicationOrientation.portrait);
      expect(progress.modeBadge, '3D');
      expect(progress.modules, isEmpty);
      expect(progress.isWritingSource, isTrue);
      expect(progress.sourceCompleted, isTrue);
      expect(progress.sourceCharacters, 6);
    });

    test('bounds overly long title and description cleanly', () {
      final longTitle = '标' * 100;
      final longDesc = '描' * 160;
      final progress = ApplicationAuthoringProgressParser.parse(jsonEncode({
        'title': longTitle,
        'description': longDesc,
        'runtime': 'react',
        'source': 'export default function App() {}',
      }));

      expect(progress.title, isNotNull);
      expect(progress.title!.length, lessThanOrEqualTo(80));
      expect(progress.title!.endsWith('…'), isTrue);
      expect(progress.description, isNotNull);
      expect(progress.description!.length, lessThanOrEqualTo(120));
      expect(progress.description!.endsWith('…'), isTrue);
      expect(progress.runtime, ApplicationRuntime.react18);
      expect(progress.modeBadge, 'React');
    });

    test('resets automatically when input shrinks or diverges', () {
      final parser = ApplicationAuthoringProgressParser();
      final first = parser.advance(
        '{"title":"First App","runtime":"react-three",'
        '"files":{"a.js":"12345"},"source":"abc"}',
      );
      expect(first.title, 'First App');
      expect(first.modules.single.name, 'a.js');
      expect(first.sourceCompleted, isTrue);

      // Same input returns cached snapshot unchanged.
      expect(
        parser.advance(
          '{"title":"First App","runtime":"react-three",'
          '"files":{"a.js":"12345"},"source":"abc"}',
        ),
        equals(first),
      );

      // Shrunk input triggers full reset.
      final shrunk = parser.advance('{"title":"Second"');
      expect(shrunk.title, 'Second');
      expect(shrunk.runtime, ApplicationRuntime.html);
      expect(shrunk.modules, isEmpty);
      expect(shrunk.isWritingSource, isFalse);

      // Diverged longer input with changed prefix triggers reset.
      final diverged = parser.advance(
        '{"title":"Third App","display":"immersive","files":{"b.js":"xy"}}',
      );
      expect(diverged.title, 'Third App');
      expect(diverged.displayMode, ApplicationDisplayMode.immersive);
      expect(diverged.modules.single.name, 'b.js');
      expect(diverged.modules.single.receivedCharacters, 2);
      expect(diverged.modules.single.completed, isTrue);
    });

    test('handles 60 KiB payload across 150 incremental chunks rapidly', () {
      final engineCode = 'const step = (x) => x + 1;\n' * 600;
      final hudCode = 'export function Hud() { return null; }\n' * 500;
      final entryCode = 'export default function App() { return "hi"; }\n' * 550;
      final payload = jsonEncode({
        'id': 'perf-app',
        'title': '星际竞速 3D',
        'description': '多模块大型 3D 竞速应用',
        'uses': ['storage', 'haptics'],
        'runtime': 'react-three',
        'display': 'immersive',
        'files': {
          'engine/physics.js': engineCode,
          'components/Hud.jsx': hudCode,
        },
        'source': entryCode,
      });
      expect(payload.length, greaterThan(60 * 1024));

      final parser = ApplicationAuthoringProgressParser();
      const chunks = 150;
      final stopwatch = Stopwatch()..start();
      late ApplicationAuthoringProgress finalProgress;
      for (var step = 1; step <= chunks; step++) {
        final end = (payload.length * step) ~/ chunks;
        finalProgress = parser.advance(payload.substring(0, end));
      }
      stopwatch.stop();

      expect(
        stopwatch.elapsedMilliseconds,
        lessThan(500),
        reason: 'O(delta) incremental scan should complete well under 500ms',
      );
      expect(finalProgress.title, '星际竞速 3D');
      expect(finalProgress.runtime, ApplicationRuntime.reactThree180);
      expect(finalProgress.displayMode, ApplicationDisplayMode.immersive);
      expect(finalProgress.modules, hasLength(2));
      expect(finalProgress.modules[0].name, 'engine/physics.js');
      expect(finalProgress.modules[0].receivedCharacters, engineCode.length);
      expect(finalProgress.modules[0].completed, isTrue);
      expect(finalProgress.modules[1].name, 'components/Hud.jsx');
      expect(finalProgress.modules[1].receivedCharacters, hudCode.length);
      expect(finalProgress.modules[1].completed, isTrue);
      expect(finalProgress.isWritingSource, isTrue);
      expect(finalProgress.sourceCompleted, isTrue);
      expect(finalProgress.sourceCharacters, entryCode.length);
      expect(finalProgress.totalCharacters, payload.length);
    });
  });
}

import 'dart:async';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:ai_chat/models/assistant_display_name.dart'
    show defaultAssistantDisplayName;
import 'package:ai_chat/theme/app_theme.dart';
import 'package:ai_chat/widgets/assistant_avatar.dart';
import 'package:flutter/foundation.dart' show SynchronousFuture, listEquals;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show CachingAssetBundle, rootBundle;
import 'package:flutter_test/flutter_test.dart';

final _avatar = find.bySemanticsLabel('和小伴打招呼');
final _frame = find.byKey(const ValueKey('assistant-avatar-frame'));
const _directory = 'assets/images/assistant';

Future<void> _pumpAvatar(
  WidgetTester tester,
  _MotionAssets bundle, {
  double size = 46,
  bool reducedMotion = false,
  bool tickerEnabled = true,
  bool reactToActivity = true,
  String assistantName = defaultAssistantDisplayName,
  AssistantAvatarActivity activity = AssistantAvatarActivity.idle,
}) =>
    tester.pumpWidget(
      DefaultAssetBundle(
        bundle: bundle,
        child: MaterialApp(
          theme: AppTheme.light(),
          home: Scaffold(
            body: Center(
              child: MediaQuery(
                data: MediaQueryData(
                  devicePixelRatio: 3,
                  disableAnimations: reducedMotion,
                ),
                child: TickerMode(
                  enabled: tickerEnabled,
                  child: AssistantAvatarButton(
                    size: size,
                    reactToActivity: reactToActivity,
                    assistantName: assistantName,
                    activity: activity,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );

ui.Image _visibleFrame(WidgetTester tester) =>
    tester.widget<RawImage>(_frame).image!;

Future<void> _tapAvatar(WidgetTester tester) async {
  await tester.tap(_avatar);
  await tester.pump();
}

Future<void> _unmount(WidgetTester tester) =>
    tester.pumpWidget(const SizedBox.shrink());

Future<ui.Codec> _loadCodec(String path) async {
  final data = await rootBundle.load(path);
  return ui.instantiateImageCodec(Uint8List.sublistView(data));
}

Future<Uint8List> _pixels(ui.Image image) async {
  final rgba = await image.toByteData();
  return Uint8List.sublistView(rgba!);
}

void main() {
  final binding = _MotionTestBinding();

  Future<_MotionAssets> motionAssets(WidgetTester tester) async {
    final bundle =
        (await tester.runAsync(() => _MotionAssets.create(binding)))!;
    addTearDown(bundle.disposeUnusedBuffers);
    return bundle;
  }

  testWidgets('bundled full and compact clips open and close on the idle pose',
      (tester) async {
    await tester.runAsync(() async {
      final staticCodec = await _loadCodec(AssistantAvatar.assetPath);
      final staticHead = (await staticCodec.getNextFrame()).image;
      try {
        final staticPixels = await _pixels(staticHead);
        for (final compact in [false, true]) {
          Uint8List? idle = compact ? null : staticPixels;
          final suffix = compact ? '-compact' : '';
          final size = compact ? 144 : 352;
          for (final name in [
            'greeting',
            'curious',
            'celebration',
            'puzzled',
            'working',
          ]) {
            final codec =
                await _loadCodec('$_directory/$name-animation$suffix.webp');
            try {
              expect(codec.frameCount, name == 'greeting' ? 12 : 16,
                  reason: '$name$suffix');
              var hasMovingPose = false;
              for (var index = 0; index < codec.frameCount; index++) {
                final frame = await codec.getNextFrame();
                try {
                  expect(frame.image.width, size, reason: '$name$suffix');
                  expect(frame.image.height, size, reason: '$name$suffix');
                  expect(frame.duration, greaterThan(Duration.zero));
                  final pixels = await _pixels(frame.image);
                  idle ??= pixels;
                  final isIdle = listEquals(pixels, idle);
                  if (index == 0 || index == codec.frameCount - 1) {
                    expect(isIdle, isTrue, reason: '$name$suffix frame $index');
                  } else {
                    hasMovingPose |= !isIdle;
                  }
                } finally {
                  frame.image.dispose();
                }
              }
              expect(hasMovingPose, isTrue, reason: '$name$suffix');
            } finally {
              codec.dispose();
            }
          }
        }
      } finally {
        staticHead.dispose();
        staticCodec.dispose();
      }
    });
  });

  testWidgets(
      'cold tap shows the first moving pose with one frame of lookahead',
      (tester) async {
    final assets = await motionAssets(tester);
    final firstMoving = assets.hold('greeting-animation-compact', 1);
    await _pumpAvatar(tester, assets, size: 40);
    final target = tester.getRect(_avatar);
    final artworkBounds = tester.getRect(find.byType(AssistantAvatar));
    expect(target.size, const Size.square(44));

    await _tapAvatar(tester);
    await _tapAvatar(tester);
    final codec = assets.only('greeting-animation-compact');
    expect(codec.targetWidth, 120);
    expect(codec.reads, [0, 1]);
    expect(_frame, findsNothing);

    firstMoving.complete();
    await tester.idle();
    await tester.pump();
    expect(find.byType(AssistantAvatar), findsNothing);
    expect(_frame.hitTestable(), findsNothing);
    expect(tester.getRect(_frame), artworkBounds);
    expect(tester.getRect(_avatar), target);
    expect(_visibleFrame(tester), same(codec.images[1]));
    expect(codec.reads, [0, 1, 2]);
    expect(codec.images[0]!.debugDisposed, isTrue);

    final firstWidget = tester.widget<RawImage>(_frame);
    await _tapAvatar(tester);
    for (var index = 0; index < 4; index++) {
      await tester.pump(const Duration(milliseconds: 16));
      expect(tester.widget<RawImage>(_frame), same(firstWidget));
      expect(codec.reads, [0, 1, 2]);
    }
    await tester.pump(const Duration(milliseconds: 16));
    expect(_visibleFrame(tester), same(codec.images[2]));
    expect(codec.images[1]!.debugDisposed, isTrue);
    expect(codec.reads, [0, 1, 2, 3]);

    await tester.pump(const Duration(milliseconds: 120));
    expect(_visibleFrame(tester), same(codec.images[3]));
    await tester.pump(const Duration(milliseconds: 39));
    expect(_frame, findsOneWidget);
    await tester.pump(const Duration(milliseconds: 1));
    expect(_frame, findsNothing);
    expect(tester.getRect(find.byType(AssistantAvatar)), artworkBounds);
    expect(codec.disposals, 1);
    expect(codec.images.values.every((image) => image.debugDisposed), isTrue);
    await _unmount(tester);
  });

  testWidgets(
      'each warmed tap plays greeting, curious and celebration in order',
      (tester) async {
    final assets = await motionAssets(tester);
    await _pumpAvatar(tester, assets, size: 152);
    for (final name in ['greeting', 'curious', 'celebration', 'greeting']) {
      await tester.pump();
      final codec = assets.opened['$name-animation']!.last;
      expect(codec.targetWidth, 352);
      expect(codec.reads, [0, 1]);
      await _tapAvatar(tester);
      expect(_visibleFrame(tester), same(codec.images[1]));
      await tester.pump(const Duration(milliseconds: 80));
      expect(_visibleFrame(tester), same(codec.images[2]));
      await tester.pump(const Duration(milliseconds: 120));
      expect(_visibleFrame(tester), same(codec.images[3]));
      await tester.pump(const Duration(milliseconds: 40));
      expect(_frame, findsNothing);
    }
    expect(assets.opened['greeting-animation'], hasLength(2));
    expect(assets.opened['celebration-animation'], hasLength(1));
    await _unmount(tester);
  });

  testWidgets('late decoding does not shift the remaining source timeline',
      (tester) async {
    final assets = await motionAssets(tester);
    final secondMoving = assets.hold('greeting-animation-compact', 2);
    await _pumpAvatar(tester, assets);
    await _tapAvatar(tester);
    final codec = assets.only('greeting-animation-compact');

    await tester.pump(const Duration(milliseconds: 150));
    expect(_visibleFrame(tester), same(codec.images[1]));
    secondMoving.complete();
    await tester.idle();
    await tester.pump();
    expect(_visibleFrame(tester), same(codec.images[2]));

    await tester.pump(const Duration(milliseconds: 50));
    expect(_visibleFrame(tester), same(codec.images[3]));
    await tester.pump(const Duration(milliseconds: 40));
    expect(_frame, findsNothing);
    await _unmount(tester);
  });

  testWidgets('reduced motion never loads clips and stops a pending frame',
      (tester) async {
    final assets = await motionAssets(tester);
    final secondMoving = assets.hold('greeting-animation-compact', 2);
    await _pumpAvatar(tester, assets, reducedMotion: true);
    await _tapAvatar(tester);
    expect(assets.reads, isEmpty);
    expect(_frame, findsNothing);

    await _pumpAvatar(tester, assets);
    await _tapAvatar(tester);
    final codec = assets.only('greeting-animation-compact');
    expect(_visibleFrame(tester), same(codec.images[1]));
    await _pumpAvatar(tester, assets, reducedMotion: true);
    expect(_frame, findsNothing);
    expect(codec.images[1]!.debugDisposed, isTrue);

    secondMoving.complete();
    await tester.pump(const Duration(milliseconds: 500));
    expect(_frame, findsNothing);
    expect(codec.disposals, 1);
    expect(codec.images[2]!.debugDisposed, isTrue);
    expect(assets.reads, ['greeting-animation-compact']);
    expect(tester.takeException(), isNull);
  });

  testWidgets('ticker-muted work stops immediately and does not replay on show',
      (tester) async {
    final assets = await motionAssets(tester);
    await _pumpAvatar(tester, assets, tickerEnabled: false);
    await _tapAvatar(tester);
    expect(assets.reads, isEmpty);
    await _pumpAvatar(tester, assets,
        tickerEnabled: false, activity: AssistantAvatarActivity.working);
    expect(assets.reads, isEmpty);

    await _pumpAvatar(tester, assets,
        activity: AssistantAvatarActivity.working);
    await tester.pump();
    expect(assets.reads, ['greeting-animation-compact']);
    expect(_frame, findsNothing);

    await _tapAvatar(tester);
    expect(_frame, findsOneWidget);
    await _pumpAvatar(tester, assets,
        tickerEnabled: false, activity: AssistantAvatarActivity.working);
    expect(_frame, findsNothing);
    await tester.pump(const Duration(milliseconds: 500));
    expect(assets.reads, ['greeting-animation-compact']);
  });

  testWidgets('work and questions react once per visible activity transition',
      (tester) async {
    final assets = await motionAssets(tester);
    final pendingWork = assets.hold('working-animation-compact', 2);
    await _pumpAvatar(tester, assets,
        activity: AssistantAvatarActivity.completed);
    await tester.pump();
    expect(assets.reads, ['greeting-animation-compact']);
    expect(_frame, findsNothing);

    await _pumpAvatar(tester, assets,
        activity: AssistantAvatarActivity.working);
    await tester.pump();
    final work = assets.only('working-animation-compact');
    expect(_visibleFrame(tester), same(work.images[1]));

    await _pumpAvatar(tester, assets,
        activity: AssistantAvatarActivity.needsInput);
    await tester.pump();
    final puzzled = assets.only('puzzled-animation-compact');
    expect(_visibleFrame(tester), same(puzzled.images[1]));
    pendingWork.complete();
    await tester.pump();
    expect(work.images[2]!.debugDisposed, isTrue);
    expect(work.disposals, 1);
    expect(_visibleFrame(tester), same(puzzled.images[1]));

    await _pumpAvatar(tester, assets,
        reactToActivity: false, activity: AssistantAvatarActivity.completed);
    expect(_frame, findsNothing);
    await _pumpAvatar(tester, assets,
        activity: AssistantAvatarActivity.completed);
    expect(_frame, findsNothing);
    expect(assets.opened['celebration-animation-compact'], isNull);

    await _pumpAvatar(tester, assets);
    await _pumpAvatar(tester, assets,
        activity: AssistantAvatarActivity.completed);
    await tester.pump();
    final celebration = assets.only('celebration-animation-compact');
    expect(_visibleFrame(tester), same(celebration.images[1]));

    for (final duration in [80, 120, 40]) {
      await tester.pump(Duration(milliseconds: duration));
    }
    await _pumpAvatar(tester, assets,
        activity: AssistantAvatarActivity.completed);
    expect(_frame, findsNothing);
    expect(assets.opened['celebration-animation-compact'], hasLength(1));
    await _unmount(tester);
  });

  testWidgets('missing artwork keeps the head and allows the next tap',
      (tester) async {
    final assets = await motionAssets(tester);
    assets.missing.add('greeting-animation-compact');
    await _pumpAvatar(tester, assets);
    await _tapAvatar(tester);
    expect(find.byType(AssistantAvatar), findsOneWidget);
    expect(_frame, findsNothing);
    await tester.pump();
    await _tapAvatar(tester);
    expect(_visibleFrame(tester),
        same(assets.only('curious-animation-compact').images[1]));
    expect(tester.takeException(), isNull);
    await _unmount(tester);
  });

  testWidgets('renaming updates the accessible label during playback',
      (tester) async {
    final assets = await motionAssets(tester);
    await _pumpAvatar(tester, assets);
    await _tapAvatar(tester);
    final frame = _visibleFrame(tester);

    await _pumpAvatar(tester, assets, assistantName: '阿橘');
    expect(_avatar, findsNothing);
    expect(find.bySemanticsLabel('和阿橘打招呼'), findsOneWidget);
    expect(_visibleFrame(tester), same(frame));

    await tester.pump(const Duration(milliseconds: 80));
    expect(_visibleFrame(tester),
        same(assets.only('greeting-animation-compact').images[2]));
    await _unmount(tester);
  });

  testWidgets('teardown releases the current and late decoded frames',
      (tester) async {
    final assets = await motionAssets(tester);
    final secondMoving = assets.hold('greeting-animation-compact', 2);
    await _pumpAvatar(tester, assets);
    await _tapAvatar(tester);
    final codec = assets.only('greeting-animation-compact');
    expect(codec.reads, [0, 1, 2]);

    await _unmount(tester);
    expect(codec.images[1]!.debugDisposed, isTrue);
    expect(codec.disposals, 0);

    secondMoving.complete();
    await tester.pump(const Duration(milliseconds: 500));
    expect(codec.images[2]!.debugDisposed, isTrue);
    expect(codec.disposals, 1);
    expect(tester.takeException(), isNull);
  });
}

class _MotionTestBinding extends AutomatedTestWidgetsFlutterBinding {
  final codecs = Map<ui.ImmutableBuffer, _TestCodec>.identity();

  @override
  Future<ui.Codec> instantiateImageCodecWithSize(
    ui.ImmutableBuffer buffer, {
    ui.TargetImageSizeCallback? getTargetSize,
  }) {
    final codec = codecs.remove(buffer);
    if (codec == null) {
      return super
          .instantiateImageCodecWithSize(buffer, getTargetSize: getTargetSize);
    }
    codec.targetWidth =
        getTargetSize!(codec.intrinsicWidth, codec.intrinsicWidth).width;
    buffer.dispose();
    return SynchronousFuture(codec);
  }
}

class _MotionAssets extends CachingAssetBundle {
  _MotionAssets(this._binding, this._buffers);

  final _MotionTestBinding _binding;
  final List<ui.ImmutableBuffer> _buffers;
  final _gates = <String, Map<int, Completer<void>>>{};
  final reads = <String>[];
  final missing = <String>{};
  final opened = <String, List<_TestCodec>>{};

  static Future<_MotionAssets> create(_MotionTestBinding binding) async {
    final buffers = await Future.wait([
      for (var index = 0; index < 8; index++)
        ui.ImmutableBuffer.fromUint8List(Uint8List(1)),
    ]);
    return _MotionAssets(binding, buffers);
  }

  Completer<void> hold(String name, int frame) =>
      (_gates[name] ??= {})[frame] = Completer<void>();

  _TestCodec only(String name) => opened[name]!.single;

  void disposeUnusedBuffers() {
    for (final buffer in _buffers) {
      buffer.dispose();
    }
  }

  @override
  Future<ByteData> load(String key) => rootBundle.load(key);

  @override
  Future<ui.ImmutableBuffer> loadBuffer(String key) {
    if (!key.contains('-animation')) return rootBundle.loadBuffer(key);
    final name = key.split('/').last.replaceFirst('.webp', '');
    reads.add(name);
    if (missing.contains(name)) throw StateError('Missing $name');
    final codec = _TestCodec(
      name.endsWith('-compact') ? 144 : 352,
      _gates[name] ?? {},
    );
    (opened[name] ??= []).add(codec);
    final buffer = _buffers.removeLast();
    _binding.codecs[buffer] = codec;
    return SynchronousFuture(buffer);
  }
}

class _TestCodec implements ui.Codec {
  _TestCodec(this.intrinsicWidth, this._gates);

  final int intrinsicWidth;
  final Map<int, Completer<void>> _gates;
  final reads = <int>[];
  final images = <int, ui.Image>{};
  int? targetWidth;
  int disposals = 0;

  static const _durations = [100, 80, 120, 40];

  @override
  int get frameCount => _durations.length;

  @override
  int get repetitionCount => -1;

  @override
  Future<ui.FrameInfo> getNextFrame() async {
    expect(disposals, 0);
    final index = reads.length;
    reads.add(index);
    final gate = _gates[index];
    if (gate != null) await gate.future;
    final recorder = ui.PictureRecorder();
    final canvas = ui.Canvas(recorder);
    canvas.drawColor(
      ui.Color(0xff000000 + index),
      ui.BlendMode.src,
    );
    final picture = recorder.endRecording();
    final image = picture.toImageSync(2, 2);
    picture.dispose();
    images[index] = image;
    return _TestFrame(image, Duration(milliseconds: _durations[index]));
  }

  @override
  void dispose() => disposals++;
}

class _TestFrame implements ui.FrameInfo {
  const _TestFrame(this.image, this.duration);

  @override
  final ui.Image image;

  @override
  final Duration duration;
}

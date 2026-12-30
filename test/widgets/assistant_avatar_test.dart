import 'dart:async';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:ai_chat/theme/app_theme.dart';
import 'package:ai_chat/widgets/assistant_avatar.dart';
import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart'
    show AssetBundle, CachingAssetBundle, rootBundle;
import 'package:flutter_test/flutter_test.dart';

final _avatar = find.bySemanticsLabel('和个人助手打招呼');
final _greeting = find.byKey(const ValueKey('assistant-avatar-greeting'));

Future<void> _pumpAvatar(
  WidgetTester tester, {
  bool reducedMotion = false,
  AssetBundle? bundle,
}) =>
    tester.pumpWidget(
      DefaultAssetBundle(
        bundle: bundle ?? rootBundle,
        child: MaterialApp(
          theme: AppTheme.light(),
          home: Scaffold(
            body: Center(
              child: MediaQuery(
                data: MediaQueryData(disableAnimations: reducedMotion),
                child: const AssistantAvatarButton(size: 46),
              ),
            ),
          ),
        ),
      ),
    );

AnimationController _avatarMotion(WidgetTester tester) => tester
    .widget<AnimatedBuilder>(
      find.descendant(of: _avatar, matching: find.byType(AnimatedBuilder)),
    )
    .listenable as AnimationController;

Future<void> _startGreeting(WidgetTester tester) async {
  final motion = _avatarMotion(tester);
  final tap = tester
      .widget<InkWell>(
        find.descendant(of: _avatar, matching: find.byType(InkWell)),
      )
      .onTap!;
  // Image decoding uses the engine outside the fake widget-test clock.
  await tester.runAsync(() async {
    final started = Completer<void>.sync();
    void onStart(AnimationStatus status) {
      if (status == AnimationStatus.forward && !started.isCompleted) {
        started.complete();
      }
    }

    motion.addStatusListener(onStart);
    try {
      tap();
      await started.future.timeout(const Duration(seconds: 4));
    } finally {
      motion.removeStatusListener(onStart);
    }
  });
  await tester.pump();
}

double _transform(WidgetTester tester, String motion, int index) => tester
    .widget<Transform>(find.byKey(ValueKey('assistant-avatar-$motion')))
    .transform
    .storage[index];

Future<ui.Codec> _loadCodec(String path) async {
  final data = await rootBundle.load(path);
  return ui.instantiateImageCodec(
      data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes));
}

void main() {
  testWidgets(
      'the bundled greeting has 12 native frames and starts at the head',
      (tester) async {
    await tester.runAsync(() async {
      final staticCodec = await _loadCodec(AssistantAvatar.assetPath);
      final greetingCodec =
          await _loadCodec(AssistantAvatar.greetingAnimationAssetPath);
      final staticImage = (await staticCodec.getNextFrame()).image;
      try {
        expect(staticCodec.frameCount, 1);
        expect(greetingCodec.frameCount, 12);
        for (var index = 0; index < greetingCodec.frameCount; index++) {
          final frame = await greetingCodec.getNextFrame();
          try {
            expect(frame.image.width, 352);
            expect(frame.image.height, 352);
            expect(frame.duration, const Duration(milliseconds: 100));
            if (index == 0) {
              final head = await staticImage.toByteData();
              final firstFrame = await frame.image.toByteData();
              expect(
                  listEquals(head!.buffer.asUint8List(),
                      firstFrame!.buffer.asUint8List()),
                  isTrue);
            }
          } finally {
            frame.image.dispose();
          }
        }
      } finally {
        staticImage.dispose();
        staticCodec.dispose();
        greetingCodec.dispose();
      }
    });
  });

  testWidgets('greeting plays once in the head slot, then wiggle and hop',
      (tester) async {
    await _pumpAvatar(tester);
    expect(tester.getSize(_avatar).shortestSide, greaterThanOrEqualTo(44));
    final restingBounds = tester.getRect(_avatar);
    final artworkBounds = tester.getRect(find.byType(AssistantAvatar));
    expect(_greeting, findsNothing);

    ui.Image checkFrame() {
      expect(find.byType(AssistantAvatar), findsNothing);
      expect(_greeting.hitTestable(), findsNothing);
      expect(tester.getRect(_greeting), artworkBounds);
      expect(tester.getRect(_avatar), restingBounds);
      return tester.widget<RawImage>(_greeting).image!;
    }

    await _startGreeting(tester);
    expect(_avatarMotion(tester).duration, const Duration(milliseconds: 1200));
    await tester.pump(const Duration(milliseconds: 50));
    final first = checkFrame();
    await tester.pump(const Duration(milliseconds: 500));
    final middle = checkFrame();
    expect(identical(first, middle), isFalse);
    await tester.tap(_avatar);
    await tester.pump(const Duration(milliseconds: 600));
    final last = checkFrame();
    expect(identical(middle, last), isFalse);
    await tester.pump(const Duration(milliseconds: 51));
    expect(_greeting, findsNothing);
    expect(_avatarMotion(tester).isAnimating, isFalse);
    expect(tester.getRect(find.byType(AssistantAvatar)), artworkBounds);

    await tester.tap(_avatar);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 110));
    expect(_transform(tester, 'translation', 13), closeTo(0, .001));
    expect(_transform(tester, 'rotation', 1).abs(), greaterThan(.02));
    await tester.pumpAndSettle();

    await tester.tap(_avatar);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 70));
    expect(_transform(tester, 'scale', 0), greaterThan(1.05));
    await tester.pump(const Duration(milliseconds: 230));
    expect(_transform(tester, 'translation', 13), lessThan(-6));
    await tester.pumpAndSettle();
    expect(_transform(tester, 'translation', 13), closeTo(0, .001));
    expect(_transform(tester, 'scale', 0), closeTo(1, .001));
  });

  testWidgets('reduced motion keeps a still head without loading the greeting',
      (tester) async {
    final bundle = _WithoutGreeting();
    await _pumpAvatar(tester, reducedMotion: true, bundle: bundle);
    await tester.tap(_avatar);
    await tester.pump(const Duration(milliseconds: 110));
    expect(bundle.greetingReads, 0);
    expect(_greeting, findsNothing);
    expect(_transform(tester, 'translation', 13), 0);
    expect(_transform(tester, 'rotation', 1), 0);
    expect(_transform(tester, 'scale', 0), 1);
  });

  testWidgets('enabling reduced motion stops a greeting at once',
      (tester) async {
    await _pumpAvatar(tester);
    await _startGreeting(tester);
    await tester.pump(const Duration(milliseconds: 300));
    expect(_greeting, findsOneWidget);

    await _pumpAvatar(tester, reducedMotion: true);
    expect(_greeting, findsNothing);
    expect(find.byType(AssistantAvatar), findsOneWidget);
    expect(_avatarMotion(tester).isAnimating, isFalse);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a missing greeting keeps a single responsive head',
      (tester) async {
    final bundle = _WithoutGreeting();
    await _pumpAvatar(tester, bundle: bundle);
    await _startGreeting(tester);
    await tester.pump(const Duration(milliseconds: 200));
    expect(bundle.greetingReads, 1);
    expect(_greeting, findsNothing);
    expect(find.byType(AssistantAvatar), findsOneWidget);
    expect(_transform(tester, 'translation', 13), lessThan(0));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });
}

class _WithoutGreeting extends CachingAssetBundle {
  int greetingReads = 0;

  @override
  Future<ByteData> load(String key) async {
    if (key == AssistantAvatar.greetingAnimationAssetPath) {
      greetingReads++;
      throw FlutterError('The greeting animation is unavailable.');
    }
    return rootBundle.load(key);
  }
}

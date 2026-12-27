import 'dart:math' as math;

import 'package:ai_chat/providers/chat_providers.dart';
import 'package:ai_chat/theme/app_theme.dart';
import 'package:ai_chat/widgets/chat_input.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

const _frame = Duration(milliseconds: 16);
const _height = 844.0;

class _Keyboard {
  _Keyboard(this.tester, this.safeArea);

  final WidgetTester tester;
  final double safeArea;
  final scope = ProviderContainer();
  final dock = find.byKey(const ValueKey('chat-input-dock'));
  final field = find.byKey(const ValueKey('chat-input-field'));

  void _insets(double height) {
    final view = tester.view;
    final scale = view.devicePixelRatio;
    // The engine reports physical pixels. Only the unobscured part of the
    // home indicator inset belongs to padding as the keyboard moves past it.
    view.viewPadding = FakeViewPadding(bottom: safeArea * scale);
    view.padding =
        FakeViewPadding(bottom: math.max(0, safeArea - height) * scale);
    view.viewInsets = FakeViewPadding(bottom: height * scale);
  }

  Future<void> mount() async {
    tester.view.devicePixelRatio = 3;
    tester.view.physicalSize =
        const Size(390, _height) * tester.view.devicePixelRatio;
    addTearDown(tester.view.reset);
    addTearDown(scope.dispose);
    _insets(0);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: scope,
        child: MaterialApp(
          theme: AppTheme.light().copyWith(platform: TargetPlatform.iOS),
          home: Scaffold(
            resizeToAvoidBottomInset: true,
            body: Stack(children: [
              Positioned.fill(
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: () => FocusManager.instance.primaryFocus?.unfocus(),
                ),
              ),
              const Align(
                alignment: Alignment.bottomCenter,
                child: ChatInput(),
              ),
            ]),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<List<Rect>> frames(List<double> heights) async {
    final samples = <Rect>[];
    for (final height in heights) {
      _insets(height);
      await tester.pump(_frame);
      samples.add(tester.getRect(dock));
    }
    return samples;
  }

  Future<void> blur() async {
    await tester.tapAt(const Offset(130, 150));
    await tester.pump();
    expect(scope.read(focusNodeProvider).hasFocus, isFalse);
  }
}

void _expectTravel(List<Rect> samples,
    {required bool closing, required Rect resting}) {
  final sign = closing ? 1 : -1;
  void checkEdge(String edge, double Function(Rect) value) {
    final track = samples.map(value).toList();
    for (var i = 1; i < track.length; i++) {
      expect(
        (track[i] - track[i - 1]) * sign,
        greaterThanOrEqualTo(-0.5),
        reason: '$edge reversed at frame $i. Track: '
            '${track.map((v) => v.toStringAsFixed(1)).join(', ')}',
      );
    }
  }

  checkEdge('bottom', (rect) => rect.bottom);
  checkEdge('top', (rect) => rect.top);
  expect(samples.map((rect) => rect.bottom),
      everyElement(lessThanOrEqualTo(resting.bottom + 0.5)));
}

void main() {
  for (final safeArea in [34.0, 0.0]) {
    for (final draft in ['', '继续写']) {
      testWidgets(
          'composer follows keyboard dismissal without rebounding '
          '(safe bottom $safeArea, draft ${draft.isNotEmpty})', (tester) async {
        final keyboard = _Keyboard(tester, safeArea);
        await keyboard.mount();
        final resting = tester.getRect(keyboard.dock);
        await tester.tap(keyboard.field);
        if (draft.isNotEmpty) await tester.enterText(keyboard.field, draft);
        await keyboard.frames([310]);
        await tester.pumpAndSettle();
        final open = tester.getRect(keyboard.dock);
        expect(open.height, greaterThan(resting.height));
        expect(open.bottom, lessThanOrEqualTo(_height - 310));
        await keyboard.blur();
        final samples = [
          open,
          tester.getRect(keyboard.dock),
          ...await keyboard.frames([
            310,
            291,
            256,
            209,
            162,
            123,
            90,
            62,
            48,
            38,
            34,
            26,
            16,
            9,
            4,
            1,
            0,
            0,
          ]),
        ];
        await tester.pumpAndSettle();
        final end = tester.getRect(keyboard.dock);
        samples.add(end);
        expect(end.bottom, closeTo(resting.bottom, 0.5));
        expect(end.bottom, lessThanOrEqualTo(_height - safeArea));
        expect(end.height,
            closeTo(draft.isEmpty ? resting.height : open.height, 0.5));
        expect(keyboard.scope.read(textControllerProvider).text, draft);
        _expectTravel(samples, closing: true, resting: resting);
      });
    }
  }

  testWidgets('refocusing before dismissal finishes reverses the dock smoothly',
      (tester) async {
    final keyboard = _Keyboard(tester, 34);
    await keyboard.mount();
    final resting = tester.getRect(keyboard.dock);
    await tester.tap(keyboard.field);
    await keyboard.frames([310]);
    await tester.pumpAndSettle();
    final open = tester.getRect(keyboard.dock);
    await keyboard.blur();
    final down = [
      open,
      tester.getRect(keyboard.dock),
      ...await keyboard.frames([250, 190, 100, 50, 25, 10]),
    ];
    await tester.tap(keyboard.field);
    await tester.pump();
    final up = [
      down.last,
      tester.getRect(keyboard.dock),
      ...await keyboard.frames([10, 22, 33, 45, 90, 156, 248, 289, 310]),
    ];
    await tester.pumpAndSettle();
    expect(keyboard.scope.read(focusNodeProvider).hasFocus, isTrue);
    final end = tester.getRect(keyboard.dock);
    expect(end, open);
    _expectTravel(down, closing: true, resting: resting);
    _expectTravel([...up, end], closing: false, resting: resting);
  });
}

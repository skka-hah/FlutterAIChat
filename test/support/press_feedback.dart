import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';

/// Pixel checks for the press feedback rules in
/// `.agents/skills/flutter-ui-design/SKILL.md` (操作与图标).
///
/// The measured region is [target]'s paint bounds inside its nearest
/// repaint boundary, so the check sees what the user sees, including opaque
/// layers that might cover a Material ink highlight.
class PressFeedbackProbe {
  PressFeedbackProbe(this.tester, this.target);

  final WidgetTester tester;
  final Finder target;

  RenderRepaintBoundary _boundary() {
    RenderObject? node = tester.renderObject(target);
    while (node != null) {
      if (node is RenderRepaintBoundary && node.debugLayer != null) {
        return node;
      }
      node = node.parent;
    }
    throw StateError('No repaint boundary above $target');
  }

  /// Captures the RGBA bytes of the target region.
  Future<Uint8List> capture() async {
    final boundary = _boundary();
    final box = tester.renderObject<RenderBox>(target);
    final origin =
        box.localToGlobal(Offset.zero) - boundary.localToGlobal(Offset.zero);
    final rect = (origin & box.size).intersect(Offset.zero & boundary.size);
    return (await tester.runAsync(() async {
      final image = await boundary.toImage();
      try {
        final data =
            (await image.toByteData(format: ui.ImageByteFormat.rawRgba))!;
        final left = rect.left.floor(), top = rect.top.floor();
        final width = rect.width.floor(), height = rect.height.floor();
        final out = Uint8List(width * height * 4);
        for (var y = 0; y < height; y++) {
          final from = ((top + y) * image.width + left) * 4;
          out.setRange(y * width * 4, (y + 1) * width * 4,
              data.buffer.asUint8List(data.offsetInBytes + from, width * 4));
        }
        return out;
      } finally {
        image.dispose();
      }
    }))!;
  }

  /// Mean per-channel difference between two captures (0–255).
  static double difference(Uint8List a, Uint8List b) {
    expect(a.length, b.length, reason: 'target size changed between frames');
    var sum = 0;
    for (var i = 0; i < a.length; i++) {
      if (i % 4 == 3) continue;
      sum += (a[i] - b[i]).abs();
    }
    return sum / (a.length * 3 / 4);
  }
}

/// Asserts visible feedback from pointer down, through a short tap and a
/// cancelled press, without stacking a second tint while held.
///
/// Wrap the pumped tree in the reduced-motion `MediaQuery` before calling to
/// verify that the static tint remains.
Future<void> expectVisiblePressFeedback(
  WidgetTester tester,
  Finder target, {
  double minimumDifference = 1.5,
  bool tap = true,
}) async {
  final probe = PressFeedbackProbe(tester, target);
  final normal = await probe.capture();
  final center = tester.getCenter(target);

  // A cancelled press shows feedback right away and restores fully.
  final cancelled = await tester.startGesture(center);
  await tester.pump(const Duration(milliseconds: 16));
  await tester.pump(const Duration(milliseconds: 44));
  final early = PressFeedbackProbe.difference(normal, await probe.capture());
  expect(early, greaterThan(minimumDifference),
      reason: 'no visible feedback 60ms after pointer down');
  await tester.pump(const Duration(milliseconds: 60));
  final settled = PressFeedbackProbe.difference(normal, await probe.capture());
  await tester.pump(const Duration(milliseconds: 280));
  final held = PressFeedbackProbe.difference(normal, await probe.capture());
  expect(held, lessThan(settled * 1.3 + .5),
      reason: 'a second pressed layer stacked while held');
  await cancelled.cancel();
  await tester.pumpAndSettle();
  expect(PressFeedbackProbe.difference(normal, await probe.capture()),
      lessThan(.05),
      reason: 'feedback did not restore after cancel');

  if (!tap) return;
  // A quick tap stays visible after release, then restores.
  final quick = await tester.startGesture(center);
  await tester.pump(const Duration(milliseconds: 30));
  await quick.up();
  await tester.pump(const Duration(milliseconds: 16));
  expect(PressFeedbackProbe.difference(normal, await probe.capture()),
      greaterThan(minimumDifference / 2),
      reason: 'a quick tap left no visible feedback');
  await tester.pumpAndSettle();
}

/// Asserts that pressing [target] changes nothing on screen.
Future<void> expectNoPressFeedback(WidgetTester tester, Finder target) async {
  final probe = PressFeedbackProbe(tester, target);
  final normal = await probe.capture();
  final press = await tester.startGesture(tester.getCenter(target));
  await tester.pump(const Duration(milliseconds: 200));
  expect(PressFeedbackProbe.difference(normal, await probe.capture()),
      lessThan(.05));
  await press.cancel();
  await tester.pumpAndSettle();
}

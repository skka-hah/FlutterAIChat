import 'dart:math' as math;
import 'dart:ui' show PointMode;

import 'package:flutter/material.dart';

import '../../theme/app_theme_context.dart';
import '../../theme/app_theme_spec.dart';

/// Choose a greeting from the device clock once when entering a blank chat.
enum WelcomeScene {
  morning,
  afternoon,
  evening;

  /// Local time only. No location, account or conversation data is needed.
  static WelcomeScene at(DateTime local) => switch (local.hour) {
        >= 6 && < 12 => morning,
        >= 12 && < 18 => afternoon,
        _ => evening,
      };
}

/// Decorative print above the conversation starters. The last frame stands
/// alone so a reduced-motion greeting needs neither a ticker nor a placeholder.
class WelcomeArt extends StatelessWidget {
  const WelcomeArt({super.key, required this.scene, required this.progress});

  /// Space reserved for the print, including the moving edges.
  static const extent = Size(168, 104);

  /// The composition stays fixed for the lifetime of a greeting.
  final WelcomeScene scene;

  /// One entrance, from 0 to 1. There is no ambient loop on an idle screen.
  final double progress;

  @override
  Widget build(BuildContext context) => ExcludeSemantics(
        child: RepaintBoundary(
          child: CustomPaint(
            size: extent,
            painter: _Print(scene, progress, context.appThemeSpec),
          ),
        ),
      );
}

class _Print extends CustomPainter {
  _Print(this.scene, this.progress, this.theme);

  final WelcomeScene scene;
  final double progress;
  final AppThemeSpec theme;

  Color get paper => theme.chatBackground;
  Color get accent => theme.semantic.chart.series1;
  Color get blue => theme.semantic.chart.series3;
  Color get shade =>
      Color.lerp(theme.semantic.chart.series2, theme.primaryText, .44)!;
  Color wash(Color color, double amount) => Color.lerp(paper, color, amount)!;

  // One fixed grain field shared by every print, independent of frame rate.
  static final _grain = () {
    final random = math.Random(37);
    return List.generate(1150,
        (_) => Offset(random.nextDouble() * 168, random.nextDouble() * 104));
  }();

  Paint fill(Color color) => Paint()..color = color;
  Paint pen(Color color, [double width = 1.3]) => fill(color)
    ..style = PaintingStyle.stroke
    ..strokeWidth = width
    ..strokeCap = StrokeCap.round
    ..strokeJoin = StrokeJoin.round;

  void printShape(Canvas c, Path path, Color color) {
    c.drawPath(path, fill(color));
    c.save();
    c.clipPath(path);
    c.drawPoints(
        PointMode.points, _grain, pen(paper.withValues(alpha: .32), 1.2));
    c.restore();
  }

  Path disc(double x, double y, double radius) =>
      Path()..addOval(Rect.fromCircle(center: Offset(x, y), radius: radius));

  void glint(Canvas c, double x, double y, double r, Color color) {
    c.drawPath(
        Path()
          ..moveTo(x, y - r)
          ..quadraticBezierTo(x, y, x + r * .7, y)
          ..quadraticBezierTo(x, y, x, y + r)
          ..quadraticBezierTo(x, y, x - r * .7, y)
          ..quadraticBezierTo(x, y, x, y - r),
        fill(color));
  }

  @override
  void paint(Canvas c, Size size) {
    c.scale(size.width / WelcomeArt.extent.width,
        size.height / WelcomeArt.extent.height);
    final t = theme.core.motion.easeOut.transform(progress);
    switch (scene) {
      case WelcomeScene.morning:
        _flight(c, t);
      case WelcomeScene.afternoon:
        _sail(c, t);
      case WelcomeScene.evening:
        _light(c, t);
    }
  }

  void _flight(Canvas c, double t) {
    final y = 44.0 + 8 * (1 - t);
    printShape(c, disc(54, y, 18), wash(accent, .74));
    for (int i = 0; i < 7; i++) {
      final a = math.pi * (1 + i / 6);
      final dir = Offset(math.cos(a), math.sin(a));
      final center = Offset(54, y);
      c.drawLine(center + dir * 22, center + dir * (24 + (i.isOdd ? 3 : 0) * t),
          pen(accent, 1.5));
    }
    printShape(
        c,
        Path()
          ..moveTo(12, 78)
          ..cubicTo(34, 68, 35, 53, 56, 56)
          ..cubicTo(77, 59, 94, 88, 148, 77)
          ..cubicTo(104, 96, 50, 84, 12, 78),
        wash(shade, .27));
    printShape(
        c,
        Path()
          ..moveTo(40, 85)
          ..cubicTo(70, 77, 105, 47, 127, 62)
          ..quadraticBezierTo(143, 74, 157, 74)
          ..quadraticBezierTo(130, 91, 40, 85),
        wash(shade, .62));
    printShape(
        c,
        Path()
          ..moveTo(13, 81)
          ..quadraticBezierTo(40, 68, 77, 80)
          ..quadraticBezierTo(104, 88, 135, 85)
          ..quadraticBezierTo(73, 96, 13, 81),
        shade);
    final route = (Path()
          ..moveTo(11, 60)
          ..cubicTo(27, 46, 44, 73, 64, 65)
          ..cubicTo(88, 55, 68, 43, 65, 54)
          ..cubicTo(62, 69, 92, 58, 111, 40))
        .computeMetrics()
        .first;
    final length = route.length * (.42 + .58 * t);
    for (double d = 0; d < length; d += 6) {
      c.drawPath(
          route.extractPath(d, math.min(d + 2.8, length)), pen(shade, 1.35));
    }
    final tip = route.getTangentForOffset(length)!;
    c.save();
    c.translate(tip.position.dx, tip.position.dy);
    c.rotate((1 - t) * .38);
    final plane = Path()
      ..moveTo(-16, -7)
      ..lineTo(30, -24)
      ..lineTo(16, 12)
      ..lineTo(3, 4)
      ..lineTo(-5, 10)
      ..lineTo(-5, -1)
      ..close();
    printShape(c, plane, accent);
    c.drawPath(
        Path()
          ..moveTo(-5, 10)
          ..lineTo(-5, -1)
          ..lineTo(30, -24)
          ..lineTo(3, 4)
          ..close(),
        fill(Color.lerp(accent, theme.primaryText, .42)!));
    c.drawPath(
        Path()
          ..moveTo(-16, -7)
          ..lineTo(30, -24)
          ..lineTo(-5, -1)
          ..close(),
        fill(wash(accent, .56)));
    c.drawLine(const Offset(2, 3), const Offset(30, -24), pen(paper, 1.05));
    c.restore();
    glint(c, 89, 22, 4, shade);
    glint(c, 148, 47, 3.6, accent);
  }

  void _ripples(Canvas c, double t) {
    for (final (i, x) in [44.0, 77.0, 115.0, 98.0, 58.0, 83.0].indexed) {
      final y = 82.0 + 2.6 * i;
      final dx = (1 - t) * (i.isEven ? 7 : -7);
      c.drawLine(
          Offset(x + dx - 9, y),
          Offset(x + dx + 9 + (i == 1 ? 12 : 0), y - .7),
          pen(wash(shade, i.isEven ? .42 : .72)));
    }
  }

  void _sail(Canvas c, double t) {
    printShape(c, disc(108, 37, 20), wash(accent, .47));
    printShape(
        c,
        Path()
          ..moveTo(10, 74)
          ..cubicTo(30, 68, 35, 46, 52, 52)
          ..quadraticBezierTo(78, 69, 117, 72)
          ..lineTo(10, 74),
        wash(shade, .30));
    printShape(
        c,
        Path()
          ..moveTo(79, 75)
          ..cubicTo(112, 67, 124, 44, 138, 60)
          ..quadraticBezierTo(151, 74, 160, 73)
          ..close(),
        wash(shade, .59));
    for (final (x, h) in [(125.0, 13.0), (131.0, 22.0), (137.0, 17.0)]) {
      c.drawPath(
          Path()
            ..moveTo(x - 3, 72)
            ..quadraticBezierTo(x - 2, 72 - h, x, 72 - h)
            ..quadraticBezierTo(x + 2, 72 - h, x + 3, 72)
            ..close(),
          fill(shade));
    }
    for (final (x, y) in [(33.0, 32.0), (46.0, 25.0)]) {
      c.drawPath(
          Path()
            ..moveTo(x - 5, y - 2)
            ..quadraticBezierTo(x - 1, y - 2, x, y + 1)
            ..quadraticBezierTo(x + 2, y - 3, x + 6, y - 4),
          pen(shade, 1.6));
    }
    final wave = math.sin(progress * math.pi * 2) * (1 - progress);
    c.save();
    c.translate(76 - 19 * (1 - t), 74 + wave * 3);
    c.rotate(-.075 + wave * .13);
    c.drawLine(const Offset(1, 0), const Offset(1, -57), pen(shade, 1.7));
    c.drawPath(
        Path()
          ..moveTo(2, -57)
          ..lineTo(15, -54)
          ..lineTo(2, -51)
          ..close(),
        fill(accent));
    printShape(
        c,
        Path()
          ..moveTo(-2, -54)
          ..quadraticBezierTo(-26, -28, -29, -9)
          ..quadraticBezierTo(-15, -13, -2, -9)
          ..close(),
        accent);
    printShape(
        c,
        Path()
          ..moveTo(4, -46)
          ..lineTo(27, -11)
          ..quadraticBezierTo(14, -12, 4, -8)
          ..close(),
        wash(blue, .9));
    printShape(
        c,
        Path()
          ..moveTo(-27, -5)
          ..quadraticBezierTo(-6, -2, 32, -8)
          ..lineTo(20, 3)
          ..lineTo(-20, 3)
          ..close(),
        shade);
    c.restore();
    _ripples(c, t);
  }

  void _light(Canvas c, double t) {
    final night = Color.lerp(blue, theme.primaryText, .59)!;
    final sky = Path()
      ..moveTo(22, 74)
      ..cubicTo(28, 8, 89, -6, 124, 28)
      ..quadraticBezierTo(139, 42, 145, 75)
      ..close();
    printShape(c, sky, night);
    final moon = Path.combine(
        PathOperation.difference, disc(59, 35, 12), disc(64, 30, 11));
    c.drawPath(moon, fill(wash(theme.semantic.chart.series4, .47)));
    for (final (x, y, r) in [
      (85.0, 25.0, 4.0),
      (44.0, 51.0, 2.4),
      (76.0, 45.0, 2.0),
      (101.0, 19.0, 1.7),
      (127.0, 48.0, 3.2)
    ]) {
      glint(c, x, y, r, paper);
    }
    c.save();
    c.clipPath(sky);
    c.translate(106, 41);
    c.rotate(.66 * (1 - t));
    c.drawPath(
        Path()
          ..lineTo(-89, 29)
          ..lineTo(-89, 4)
          ..close(),
        fill(paper.withValues(alpha: .13 + .14 * t)));
    c.restore();
    printShape(
        c,
        Path()
          ..moveTo(11, 75)
          ..cubicTo(31, 73, 36, 52, 53, 65)
          ..quadraticBezierTo(72, 78, 111, 76)
          ..close(),
        wash(blue, .86));
    c.drawPath(
        Path()
          ..moveTo(94, 71)
          ..lineTo(101, 44)
          ..lineTo(111, 44)
          ..lineTo(116, 71)
          ..close(),
        fill(paper));
    c.drawPath(
        Path()
          ..moveTo(99, 52)
          ..lineTo(112, 48)
          ..lineTo(113.5, 55)
          ..lineTo(97, 60)
          ..close(),
        fill(accent));
    c.drawRect(const Rect.fromLTWH(101, 36, 10, 8),
        fill(wash(theme.semantic.chart.series4, .5)));
    c.drawPath(
        Path()
          ..moveTo(97, 36)
          ..lineTo(106, 28)
          ..lineTo(115, 36)
          ..close(),
        fill(accent));
    c.drawLine(const Offset(98, 44), const Offset(114, 44), pen(paper, 2));
    printShape(
        c,
        Path()
          ..moveTo(54, 78)
          ..cubicTo(83, 76, 95, 59, 121, 66)
          ..quadraticBezierTo(148, 76, 160, 74)
          ..quadraticBezierTo(147, 80, 54, 78),
        shade);
    _ripples(c, t);
  }

  @override
  bool shouldRepaint(_Print old) =>
      old.progress != progress || old.scene != scene || old.theme != theme;
}

part of 'action_mark.dart';

/// A 24-unit grid keeps stroke weight and optical margins consistent. A null
/// phase is an explicit resting pose, independent of where a cycle stopped.
class _ActionArt {
  _ActionArt(this.canvas, this.ink, this.phase);

  final Canvas canvas;
  final Color ink;
  final double? phase;
  late final double angle = (phase ?? 0) * 2 * math.pi;
  late final double swing = math.sin(angle);
  late final double lift = .5 - .5 * math.cos(angle);
  final _pen = Paint()
    ..strokeCap = StrokeCap.round
    ..strokeJoin = StrokeJoin.round;

  Paint _stroke([double opacity = 1, double width = 1.9]) => _pen
    ..color = opacity == 1 ? ink : ink.withValues(alpha: ink.a * opacity)
    ..style = PaintingStyle.stroke
    ..strokeWidth = width;

  void _line(double x, double y, double x2, double y2,
          [double opacity = 1, double width = 1.9]) =>
      canvas.drawLine(Offset(x, y), Offset(x2, y2), _stroke(opacity, width));

  void _dot(double x, double y, double radius) => canvas.drawCircle(
      Offset(x, y), radius, _stroke()..style = PaintingStyle.fill);

  void _box(double l, double t, double r, double b, [double radius = 2.5]) =>
      canvas.drawRRect(
          RRect.fromLTRBR(l, t, r, b, Radius.circular(radius)), _stroke());

  void _turn(double x, double y, double radians) {
    canvas.translate(x, y);
    canvas.rotate(radians);
    canvas.translate(-x, -y);
  }

  void draw(ActionGlyph glyph) {
    switch (glyph) {
      case ActionGlyph.process:
        _process();
      case ActionGlyph.thinking:
        _turn(12, 12, swing * .26);
        for (var i = 0; i < 10; i++) {
          final pulse = phase == null ? 0 : math.cos(angle - i * math.pi / 5);
          _line(12, 8.6, 12, 3 - pulse * 1.25, .85 + .15 * pulse, 2.3);
          _turn(12, 12, math.pi / 5);
        }
      case ActionGlyph.writing:
        for (var i = 0; i < 3; i++) {
          final pulse =
              phase == null ? 0.0 : .5 + .5 * math.cos(angle - i * 1.25);
          _dot(5.0 + 7 * i, 12 - 3 * pulse * pulse, 2.25);
        }
      case ActionGlyph.playback:
        for (var i = 0; i < 5; i++) {
          final offset = 3.0 + i * 4.5;
          final height = phase == null
              ? (i.isOdd ? 9.0 : 4.6)
              : 5.7 + 3.4 * math.sin(2 * angle + 2.4 * i);
          _line(offset, 12 - height, offset, 12 + height, 1, 2.45);
        }
      case ActionGlyph.webSearch:
        final x = 10 + 1.3 * swing;
        final y = 10 - lift;
        _lens(x, y, 7);
        canvas.drawOval(
            Rect.fromCenter(
                center: Offset(x, y), width: 5.5 + 1.5 * swing, height: 13),
            _stroke(.8, 1.5));
        _line(x - 6, y, x + 6, y, .8, 1.5);
      case ActionGlyph.webpage:
        _box(2, 3, 22, 21, 3);
        _line(2, 8.5, 22, 8.5);
        _dot(5.4, 5.8, .95);
        _dot(8.6, 5.8, .95);
        _scan(5.8, 12.5, 12.4);
      case ActionGlyph.imageSearch:
      case ActionGlyph.imageGeneration:
        _picture(glyph == ActionGlyph.imageSearch);
      case ActionGlyph.history:
        final rect = Rect.fromCircle(center: const Offset(12, 12), radius: 9);
        canvas.drawArc(rect, -math.pi * .92, math.pi * 1.78, false, _stroke());
        canvas.drawPath(
            Path()
              ..moveTo(3, 4)
              ..lineTo(3, 10)
              ..lineTo(8.5, 10),
            _stroke());
        _line(12, 12, 15.5, 14);
        _turn(12, 12, angle);
        _line(12, 12, 12, 7.5);
      case ActionGlyph.folder:
        final top = 10 + 2.5 * lift;
        canvas.drawPath(
            Path()
              ..moveTo(2.5, 17)
              ..lineTo(2.5, 6)
              ..quadraticBezierTo(2.5, 4, 4.5, 4)
              ..lineTo(9, 4)
              ..lineTo(12, 7)
              ..lineTo(18, 7)
              ..quadraticBezierTo(20, 7, 20, 9)
              ..lineTo(20, top),
            _stroke());
        canvas.drawPath(
            Path()
              ..moveTo(2.5, 18)
              ..lineTo(4, top)
              ..lineTo(22, top)
              ..lineTo(20.5, 18)
              ..quadraticBezierTo(20, 20, 18, 20)
              ..lineTo(4.5, 20)
              ..quadraticBezierTo(2.5, 20, 2.5, 18)
              ..close(),
            _stroke());
      case ActionGlyph.findFile:
      case ActionGlyph.grep:
      case ActionGlyph.read:
      case ActionGlyph.write:
      case ActionGlyph.artifactGuide:
        _document(glyph);
      case ActionGlyph.edit:
        _line(4, 21, 11 + 3 * swing, 21, .65);
        _pencil(4 + 1.7 * swing, 18 - lift, 13);
      case ActionGlyph.delete:
        canvas.drawPath(
            Path()
              ..moveTo(5, 9)
              ..lineTo(6, 19)
              ..quadraticBezierTo(6, 21, 8, 21)
              ..lineTo(16, 21)
              ..quadraticBezierTo(18, 21, 18, 19)
              ..lineTo(19, 9),
            _stroke());
        _line(10, 11, 10, 17);
        _line(14, 11, 14, 17);
        _turn(20, 6, .18 * lift);
        _line(3, 6, 21, 6);
        _line(9, 3, 15, 3);
      case ActionGlyph.question:
        canvas.drawPath(
            Path()
              ..moveTo(6, 18)
              ..quadraticBezierTo(2, 18, 2, 14)
              ..lineTo(2, 7)
              ..quadraticBezierTo(2, 3, 6, 3)
              ..lineTo(18, 3)
              ..quadraticBezierTo(22, 3, 22, 7)
              ..lineTo(22, 14)
              ..quadraticBezierTo(22, 18, 18, 18)
              ..lineTo(11, 18)
              ..lineTo(6, 21.5)
              ..close(),
            _stroke());
        canvas.translate(0, -.8 * lift);
        canvas.drawPath(
            Path()
              ..moveTo(9.6, 8.6)
              ..cubicTo(9.6, 5.8, 14.4, 5.8, 14.4, 8.6)
              ..cubicTo(14.4, 10.3, 12, 10.1, 12, 11.9),
            _stroke());
        _dot(12, 14.7, 1.05 + .2 * lift);
      case ActionGlyph.artifact:
        _code(12, 12, 9 + 1.5 * swing);
        _line(10, 19, 14, 5);
      case ActionGlyph.reminder:
        _turn(12, 4, .22 * math.sin(3 * angle) * lift);
        canvas.drawPath(
            Path()
              ..moveTo(4, 17)
              ..quadraticBezierTo(6, 14, 6, 10)
              ..cubicTo(6, 1, 18, 1, 18, 10)
              ..quadraticBezierTo(18, 14, 20, 17)
              ..close(),
            _stroke());
        _line(12, 2, 12, 3);
        canvas.drawArc(Rect.fromCircle(center: const Offset(12, 18), radius: 3),
            math.pi * .25, math.pi * .5, false, _stroke());
      case ActionGlyph.calendar:
        _box(3, 4.5, 21, 21);
        _line(8, 2.5, 8, 6.5);
        _line(16, 2.5, 16, 6.5);
        _line(3, 9.5, 21, 9.5);
        _dot(8, 13.5, 1);
        _dot(12, 13.5, 1);
        _dot(16, 13.5, 1);
        _dot(8, 17.5, 1);
        _dot(12, 17.5, 1);
        _dot(16, 17.5, 1.7 + .65 * math.sin(2 * angle));
      case ActionGlyph.share:
        canvas.drawPath(
            Path()
              ..moveTo(8, 10)
              ..lineTo(6, 10)
              ..quadraticBezierTo(4, 10, 4, 12)
              ..lineTo(4, 19)
              ..quadraticBezierTo(4, 21, 6, 21)
              ..lineTo(18, 21)
              ..quadraticBezierTo(20, 21, 20, 19)
              ..lineTo(20, 12)
              ..quadraticBezierTo(20, 10, 18, 10)
              ..lineTo(16, 10),
            _stroke());
        canvas.translate(0, -2.5 * lift);
        _line(12, 4, 12, 15);
        canvas.drawPath(
            Path()
              ..moveTo(8, 8)
              ..lineTo(12, 4)
              ..lineTo(16, 8),
            _stroke());
      case ActionGlyph.skill:
        _book();
      case ActionGlyph.tool:
        _turn(12, 12, angle / 8);
        canvas.drawCircle(const Offset(12, 12), 7.5, _stroke());
        canvas.drawCircle(const Offset(12, 12), 3, _stroke());
        for (var i = 0; i < 8; i++) {
          _line(12, 4.5, 12, 2.2, 1, 2.8);
          _turn(12, 12, math.pi / 4);
        }
    }
  }

  void _process() {
    canvas.drawPath(
        Path()
          ..moveTo(16, 5)
          ..lineTo(13.5, 5)
          ..quadraticBezierTo(11, 5, 11, 7.5)
          ..lineTo(11, 16.5)
          ..quadraticBezierTo(11, 19, 13.5, 19)
          ..lineTo(16, 19),
        _stroke(.72));
    _line(8, 12, 11, 12, .72);
    const nodes = [Offset(5, 12), Offset(19, 5), Offset(19, 19)];
    for (var i = 0; i < nodes.length; i++) {
      final pulse = phase == null ? 0.0 : math.cos(angle - i * 2 * math.pi / 3);
      canvas.drawCircle(
          nodes[i], 2.65 + pulse * .48, _stroke(.76 + .24 * pulse));
    }
  }

  void _lens(double x, double y, double r) {
    canvas.drawCircle(Offset(x, y), r, _stroke());
    _line(x + .72 * r, y + .72 * r, x + 1.45 * r, y + 1.45 * r, 1, 2.3);
  }

  void _scan(double x, double y, double width) {
    for (var i = 0; i < 2; i++) {
      _line(x, y + 4 * i, x + width * (i == 0 ? .68 : 1), y + 4 * i,
          phase == null ? 1 : .42);
    }
    if (phase != null) _line(x, y + 4 * lift, x + width, y + 4 * lift);
  }

  void _picture(bool search) {
    final frame = Path()
      ..moveTo(search ? 20 : 13, 4)
      ..lineTo(5, 4)
      ..quadraticBezierTo(2.5, 4, 2.5, 6.5)
      ..lineTo(2.5, 17.5)
      ..quadraticBezierTo(2.5, 20, 5, 20);
    if (search) {
      frame.lineTo(10, 20);
    } else {
      frame
        ..lineTo(18, 20)
        ..quadraticBezierTo(21, 20, 21, 17)
        ..lineTo(21, 11);
    }
    canvas.drawPath(frame, _stroke());
    _dot(7.5, 9, 1.65);
    canvas.drawPath(
        Path()
          ..moveTo(3, 17)
          ..lineTo(8, 12.5)
          ..lineTo(10.5, 15),
        _stroke());
    if (search) {
      _line(20, 4, 20, 8);
      _lens(16.6 + .85 * swing, 15 - lift, 3.7);
    } else {
      _line(10.5, 15, 14, 11.5);
      _line(14, 11.5, 20.5, 18);
      final r = 3.2 + .8 * swing;
      _turn(18.5, 6, angle / 4);
      canvas.drawPath(
          Path()
            ..moveTo(18.5, 6 - r)
            ..quadraticBezierTo(18.5, 6, 18.5 + r, 6)
            ..quadraticBezierTo(18.5, 6, 18.5, 6 + r)
            ..quadraticBezierTo(18.5, 6, 18.5 - r, 6)
            ..quadraticBezierTo(18.5, 6, 18.5, 6 - r),
          _stroke());
    }
  }

  void _document(ActionGlyph glyph) {
    final search = glyph == ActionGlyph.findFile;
    final writing = glyph == ActionGlyph.write;
    final open = search || writing;
    canvas.drawPath(
        Path()
          ..moveTo(19, open ? 9 : 21)
          ..lineTo(19, 7)
          ..lineTo(14, 2)
          ..lineTo(6, 2)
          ..quadraticBezierTo(4, 2, 4, 4)
          ..lineTo(4, 19)
          ..quadraticBezierTo(4, 21, 6, 21)
          ..lineTo(open ? 10 : 19, 21),
        _stroke());
    canvas.drawPath(
        Path()
          ..moveTo(13.5, 2.5)
          ..lineTo(13.5, 7.5)
          ..lineTo(18.5, 7.5),
        _stroke(.7));
    if (search) {
      _lens(15.7 + swing, 15.7 - lift, 4.1);
    } else if (writing) {
      _pencil(12.5 + swing, 19 - .7 * lift, 7);
    } else if (glyph == ActionGlyph.artifactGuide) {
      _code(11.5, 14, 4.3 + .6 * swing);
    } else if (glyph == ActionGlyph.grep) {
      _line(7.5, 12, 15.5, 12, .7);
      _line(7.5, 16.5, 15.5, 16.5, .7);
      _line(7.5 + 5 * lift, 12, 10.5 + 5 * lift, 12, 1, 3.6);
    } else {
      _scan(7.5, 12, 8);
    }
  }

  void _pencil(double x, double y, double length) {
    canvas.translate(x, y);
    canvas.drawPath(
        Path()
          ..moveTo(-.7, .7)
          ..lineTo(0, -3)
          ..lineTo(length - 3, -length)
          ..lineTo(length, 3 - length)
          ..lineTo(3, 0)
          ..close(),
        _stroke());
    if (length > 9) _line(length - 5, 2 - length, length - 2, 5 - length);
  }

  void _code(double x, double y, double r) {
    for (final d in const [-1.0, 1.0]) {
      final end = x + .5 * d * r;
      canvas.drawPath(
          Path()
            ..moveTo(end, y - .55 * r)
            ..lineTo(x + d * r, y)
            ..lineTo(end, y + .55 * r),
          _stroke());
    }
  }

  void _book() {
    for (final d in const [-1.0, 1.0]) {
      final edge = 12 + d * (9 - (d == 1 ? 3 * lift : 0));
      canvas.drawPath(
          Path()
            ..moveTo(12, 6)
            ..quadraticBezierTo(12 + 4 * d, 3, edge, 4)
            ..lineTo(edge, 18)
            ..quadraticBezierTo(12 + 4 * d, 17, 12, 20)
            ..close(),
          _stroke());
    }
    _line(6, 8, 9, 8.6);
    _line(6, 12, 9, 12.6);
  }
}

import 'dart:ui' as ui;

import 'package:ai_chat/theme/app_theme.dart';
import 'package:ai_chat/widgets/shared/app_fields.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('select fields visibly react to a press and restore on cancel',
      (tester) async {
    const boundaryKey = ValueKey('field boundary');
    var selections = 0;
    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.light(),
      home: Scaffold(
        body: Center(
          child: RepaintBoundary(
            key: boundaryKey,
            child: SizedBox(
              width: 250,
              child: AppSelectField(
                label: '供应商',
                placeholder: '选择',
                onTap: () => selections++,
              ),
            ),
          ),
        ),
      ),
    ));

    final field = find.byType(InkWell);
    final boundary = find.byKey(boundaryKey);
    final point = tester.getCenter(field) - tester.getTopLeft(boundary);
    Future<int> pixel() async {
      final render = tester.renderObject<RenderRepaintBoundary>(boundary);
      return (await tester.runAsync(() async {
        final image = await render.toImage();
        try {
          final pixels =
              await image.toByteData(format: ui.ImageByteFormat.rawRgba);
          return pixels!.getUint32(
              (point.dy.toInt() * image.width + point.dx.toInt()) * 4);
        } finally {
          image.dispose();
        }
      }))!;
    }

    final normal = await pixel();
    final press = await tester.startGesture(tester.getCenter(field));
    await tester.pump(const Duration(milliseconds: 150));
    await tester.pump(const Duration(milliseconds: 250));
    expect(await pixel(), isNot(normal));
    await press.cancel();
    await tester.pumpAndSettle();
    expect(await pixel(), normal);
    expect(selections, 0);
  });
}

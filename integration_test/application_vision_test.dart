// Run on a mobile device or simulator. These exercise the real bundled
// recognizers without opening a picker or accessing a user's photo library.
import 'dart:ui';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  const vision = MethodChannel('ai_chat/application_vision');

  testWidgets('reads Chinese and English from the same local image', (_) async {
    final bytes = await _png((canvas) {
      final paragraph = (ParagraphBuilder(ParagraphStyle(
        fontFamily: 'NotoSansCJKSC',
        fontSize: 82,
      ))
            ..pushStyle(TextStyle(color: const Color(0xff000000)))
            ..addText('本地文字识别\nLocal Example'))
          .build()
        ..layout(const ParagraphConstraints(width: 900));
      canvas.drawParagraph(paragraph, const Offset(80, 120));
      paragraph.dispose();
    });
    final lines = await vision.invokeListMethod<String>('ocr.read', bytes);
    final text = lines!.join().replaceAll(' ', '');
    expect(text, contains('本地'));
    expect(text, contains('LocalExample'));
  });

  testWidgets('decodes QR and EAN-13 as data', (_) async {
    for (final (rows, value, format) in [
      (_qr, 'local-123', 'qr'),
      ([_ean13], '4006381333931', 'ean13'),
    ]) {
      final bytes = await _png((canvas) {
        final width = rows.length == 1 ? 8.0 : 16.0;
        final height = rows.length == 1 ? 280.0 : 16.0;
        final black = Paint()..isAntiAlias = false;
        for (var y = 0; y < rows.length; y++) {
          for (var x = 0; x < rows[y].length; x++) {
            if (rows[y][x] == '1') {
              canvas.drawRect(
                  Rect.fromLTWH(
                    (1024 - rows[y].length * width) / 2 + x * width,
                    (512 - rows.length * height) / 2 + y * height,
                    width,
                    height,
                  ),
                  black);
            }
          }
        }
      });
      expect(await vision.invokeMethod<Object>('scan.code', bytes),
          {'value': value, 'format': format});
    }
  });

  testWidgets('a blank image is distinct from picker cancellation', (_) async {
    final blank = await _png((_) {});
    for (final method in ['scan.code', 'ocr.read']) {
      await expectLater(
        vision.invokeMethod<Object>(method, blank),
        throwsA(isA<PlatformException>()
            .having((error) => error.code, 'code', 'not_found')),
      );
    }
  });
}

Future<Uint8List> _png(void Function(Canvas) draw) async {
  final recorder = PictureRecorder();
  final canvas = Canvas(recorder)
    ..drawColor(const Color(0xffffffff), BlendMode.src);
  draw(canvas);
  final picture = recorder.endRecording();
  final image = await picture.toImage(1024, 512);
  picture.dispose();
  final data = await image.toByteData(format: ImageByteFormat.png);
  image.dispose();
  return data!.buffer.asUint8List();
}

// Standard EAN-13 modules for 4006381333931.
const _ean13 =
    '10100011010100111010111101111010001001011001101010100001010000101000010111010010000101100110101';

// CIQRCodeGenerator output for "local-123", one row per line.
const _qr = [
  '01111111001111011111110',
  '01000001001000010000010',
  '01011101010011010111010',
  '01011101011000010111010',
  '01011101010101010111010',
  '01000001011110010000010',
  '01111111010101011111110',
  '00000000011000000000000',
  '01011111001010011111000',
  '00111000001011111010010',
  '01111011011101001010100',
  '01010100010111101011000',
  '00110111011001111000110',
  '00000000011101010001010',
  '01111111000110111010100',
  '01000001010100000011010',
  '01011101010110000100100',
  '01011101010011111101000',
  '01011101011001011011000',
  '01000001001111111011000',
  '01111111010001000100100',
];

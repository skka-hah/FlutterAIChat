import 'package:ai_chat/services/documents/pdf_document_host_bridge.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const channel = MethodChannel(MethodChannelPdfDocumentHostBridge.channelName);

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  });

  group('MethodChannelPdfDocumentHostBridge', () {
    test('inspectPdf, extractPdfPageText, and renderPdfPages forward bounded arguments',
        () async {
      final calls = <MethodCall>[];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
        calls.add(call);
        return switch (call.method) {
          'inspectPdf' => {
              'pageCount': 12,
              'title': 'Quarterly Report',
              'isEncrypted': false,
              'canExtractText': true,
            },
          'extractPdfPageText' => '[Page 1]\nRevenue summary',
          'renderPdfPages' => [
              {
                'pageNumber': 1,
                'bytes': Uint8List.fromList([0xFF, 0xD8, 0xFF, 0xD9]),
                'mimeType': 'image/jpeg',
                'width': 1024,
                'height': 768,
              },
              {
                'pageNumber': 3,
                'bytes': Uint8List.fromList([0xFF, 0xD8, 0xFF, 0xD9]),
                'mimeType': 'image/jpeg',
                'width': 1024,
                'height': 768,
              },
            ],
          _ => null,
        };
      });

      final bridge = MethodChannelPdfDocumentHostBridge(
        channel: channel,
        platformSupportedOverride: true,
      );

      final info = await bridge.inspectPdf('/sandbox/report.pdf');
      expect(info, isNotNull);
      expect(info!.pageCount, 12);
      expect(info.title, 'Quarterly Report');
      expect(info.isEncrypted, isFalse);

      final text = await bridge.extractPdfPageText(
        '/sandbox/report.pdf',
        startPage: 0,
        endPage: 0,
        maxChars: 100000,
      );
      expect(text, contains('Revenue summary'));

      final rendered = await bridge.renderPdfPages(
        '/sandbox/report.pdf',
        pages: const [1, 1, 3, 5, 7],
        maxDimension: 4096,
      );
      expect(rendered, hasLength(2));
      expect(rendered.first.pageNumber, 1);
      expect(rendered.first.width, 1024);

      expect(calls[1].arguments, {
        'hostFilePath': '/sandbox/report.pdf',
        'startPage': 1,
        'endPage': 1,
        'maxChars': 64000,
      });
      expect(calls[2].arguments, {
        'hostFilePath': '/sandbox/report.pdf',
        'pages': [1, 3, 5],
        'maxDimension': PdfDocumentHostBridge.defaultMaxRenderDimension,
      });
    });

    test('returns null or empty gracefully on unsupported platforms or MissingPluginException',
        () async {
      final unsupported = MethodChannelPdfDocumentHostBridge(
        channel: channel,
        platformSupportedOverride: false,
      );
      expect(await unsupported.inspectPdf('/sandbox/a.pdf'), isNull);
      expect(
        await unsupported.extractPdfPageText(
          '/sandbox/a.pdf',
          startPage: 1,
          endPage: 1,
        ),
        isNull,
      );
      expect(
        await unsupported.renderPdfPages('/sandbox/a.pdf', pages: const [1]),
        isEmpty,
      );

      final missingPlugin = MethodChannelPdfDocumentHostBridge(
        channel: const MethodChannel('ai_chat/document_host_unregistered'),
        platformSupportedOverride: true,
      );
      expect(await missingPlugin.inspectPdf('/sandbox/a.pdf'), isNull);
      expect(
        await missingPlugin.extractPdfPageText(
          '/sandbox/a.pdf',
          startPage: 1,
          endPage: 1,
        ),
        isNull,
      );
      expect(
        await missingPlugin.renderPdfPages('/sandbox/a.pdf', pages: const [1]),
        isEmpty,
      );
    });

    test('maps native PlatformException to typed PdfDocumentHostException',
        () async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
        throw PlatformException(
          code: 'pdf_encrypted',
          message: 'Password required',
        );
      });

      final bridge = MethodChannelPdfDocumentHostBridge(
        channel: channel,
        platformSupportedOverride: true,
      );

      await expectLater(
        bridge.extractPdfPageText('/sandbox/locked.pdf', startPage: 1, endPage: 1),
        throwsA(
          isA<PdfDocumentHostException>()
              .having((e) => e.code, 'code', 'pdf_encrypted'),
        ),
      );
    });
  });
}

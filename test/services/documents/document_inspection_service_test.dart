import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:ai_chat/models/chat/chat_attachment.dart';
import 'package:ai_chat/services/attachments/image_payload_normalizer.dart';
import 'package:ai_chat/services/documents/document_inspection_service.dart';
import 'package:ai_chat/services/documents/pdf_document_host_bridge.dart';
import 'package:ai_chat/services/file_tools/file_tool_root_service.dart';
import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

class _FakePdfBridge implements PdfDocumentHostBridge {
  PdfDocumentInfo? info;
  String? Function(int startPage, int endPage, int maxChars)? onExtractText;
  List<RenderedPdfPage> Function(List<int> pages, int maxDimension)? onRender;
  Object? error;
  final List<List<int>> renderedPageRequests = [];

  @override
  Future<PdfDocumentInfo?> inspectPdf(String hostFilePath) async {
    if (error != null) throw error!;
    return info;
  }

  @override
  Future<String?> extractPdfPageText(
    String hostFilePath, {
    required int startPage,
    required int endPage,
    int maxChars = PdfDocumentHostBridge.defaultMaxExtractChars,
  }) async {
    if (error != null) throw error!;
    return onExtractText?.call(startPage, endPage, maxChars);
  }

  @override
  Future<List<RenderedPdfPage>> renderPdfPages(
    String hostFilePath, {
    required List<int> pages,
    int maxDimension = PdfDocumentHostBridge.defaultMaxRenderDimension,
  }) async {
    if (error != null) throw error!;
    renderedPageRequests.add(List<int>.from(pages));
    return onRender?.call(pages, maxDimension) ?? const <RenderedPdfPage>[];
  }
}

Uint8List _zipEntries(Map<String, String> entries) {
  final archive = Archive();
  entries.forEach((name, content) {
    archive.addFile(ArchiveFile.string(name, content));
  });
  return Uint8List.fromList(ZipEncoder().encode(archive));
}

Uint8List _pngBytes(int width, int height) {
  final out = BytesBuilder()
    ..add([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
    ..add((ByteData(4)..setUint32(0, 13, Endian.big)).buffer.asUint8List())
    ..add(ascii.encode('IHDR'))
    ..add((ByteData(8)
          ..setUint32(0, width, Endian.big)
          ..setUint32(4, height, Endian.big))
        .buffer
        .asUint8List())
    ..add([8, 2, 0, 0, 0]);
  return out.toBytes();
}

void main() {
  late Directory tempDir;
  late FileToolRootService rootService;
  late _FakePdfBridge pdfBridge;
  late DocumentInspectionService service;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('doc_inspect_');
    rootService = FileToolRootService(
      rootDirectory: Directory(p.join(tempDir.path, 'sandbox')),
    );
    await rootService.ensureReady();
    await Directory(p.join(rootService.rootPath, 'workspaces', '.default'))
        .create(recursive: true);
    pdfBridge = _FakePdfBridge();
    service = DocumentInspectionService(
      rootService: rootService,
      pdfBridge: pdfBridge,
      imageNormalizer: ImagePayloadNormalizer(
        downscaleCallback: ({
          required bytes,
          required mimeType,
          required maxDimension,
          required maxBytes,
          dimensions,
        }) async =>
            null,
      ),
    );
  });

  tearDown(() async {
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  Future<String> writeWorkspaceFile(String name, List<int> bytes) async {
    final file = File(
      p.join(rootService.rootPath, 'workspaces', '.default', name),
    );
    await file.writeAsBytes(bytes, flush: true);
    return '/workspaces/.default/$name';
  }

  group('Sandbox security and format guards', () {
    test('rejects traversal, symlink escape, oversized files, and DOCTYPE XML',
        () async {
      final outside = File(p.join(tempDir.path, 'secret.txt'));
      await outside.writeAsString('host-secret');

      final traversal = await service.inspect(
        filePath: '../../../secret.txt',
        cwd: '/workspaces/.default',
        action: DocumentInspectionAction.outline,
      );
      expect(traversal.isSuccess, isFalse);
      expect(traversal.errorCode, 'path_outside_sandbox');

      if (!Platform.isWindows) {
        final linkPath = p.join(
          rootService.rootPath,
          'workspaces',
          '.default',
          'escaped.txt',
        );
        await Link(linkPath).create(outside.path);
        final escaped = await service.inspect(
          filePath: '/workspaces/.default/escaped.txt',
          action: DocumentInspectionAction.read,
        );
        expect(escaped.isSuccess, isFalse);
        expect(escaped.errorCode, 'path_outside_sandbox');
        expect(escaped.errorMessage, isNot(contains(tempDir.path)));
      }

      final xxePath = await writeWorkspaceFile(
        'xxe.docx',
        _zipEntries({
          'word/document.xml':
              '<!DOCTYPE x [<!ENTITY a "1">]><w:document><w:p><w:t>&a;</w:t></w:p></w:document>',
        }),
      );
      final xxe = await service.inspect(
        filePath: xxePath,
        action: DocumentInspectionAction.outline,
      );
      expect(xxe.isSuccess, isFalse);
      expect(xxe.errorCode, 'unsafe_xml');

      final bigFile = File(
        p.join(rootService.rootPath, 'workspaces', '.default', 'huge.txt'),
      );
      final raf = await bigFile.open(mode: FileMode.write);
      await raf.truncate(DocumentInspectionService.maxFileBytes + 1);
      await raf.close();
      final tooLarge = await service.inspect(
        filePath: '/workspaces/.default/huge.txt',
        action: DocumentInspectionAction.outline,
      );
      expect(tooLarge.isSuccess, isFalse);
      expect(tooLarge.errorCode, 'file_too_large');
    });
  });

  group('XLSX and CSV outline, read, and deterministic query_table', () {
    test('inspects named XLSX worksheets and computes exact filtered aggregations',
        () async {
      final xlsxPath = await writeWorkspaceFile(
        'finance.xlsx',
        _zipEntries({
          'xl/workbook.xml':
              '<workbook xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships">'
                  '<sheets>'
                  '<sheet name="Expenses" sheetId="1" r:id="rId1"/>'
                  '<sheet name="Notes" sheetId="2" r:id="rId2"/>'
                  '</sheets></workbook>',
          'xl/_rels/workbook.xml.rels':
              '<Relationships>'
                  '<Relationship Id="rId1" Target="worksheets/sheet1.xml"/>'
                  '<Relationship Id="rId2" Target="worksheets/sheet2.xml"/>'
                  '</Relationships>',
          'xl/sharedStrings.xml':
              '<sst>'
                  '<si><t>Department</t></si>'
                  '<si><t>Item</t></si>'
                  '<si><t>Amount</t></si>'
                  '<si><t>Engineering</t></si>'
                  '<si><t>Cloud GPU</t></si>'
                  '<si><t>Marketing</t></si>'
                  '<si><t>Ads</t></si>'
                  '<si><t>CI Runners</t></si>'
                  '<si><t>TBD</t></si>'
                  '</sst>',
          'xl/worksheets/sheet1.xml':
              '<worksheet><sheetData>'
                  '<row r="1"><c r="A1" t="s"><v>0</v></c><c r="B1" t="s"><v>1</v></c><c r="C1" t="s"><v>2</v></c></row>'
                  '<row r="2"><c r="A2" t="s"><v>3</v></c><c r="B2" t="s"><v>4</v></c><c r="C2"><v>1200.50</v></c></row>'
                  '<row r="3"><c r="A3" t="s"><v>5</v></c><c r="B3" t="s"><v>6</v></c><c r="C3"><v>500</v></c></row>'
                  '<row r="4"><c r="A4" t="s"><v>3</v></c><c r="B4" t="s"><v>7</v></c><c r="C4"><v>799.50</v></c></row>'
                  '<row r="5"><c r="A5" t="s"><v>3</v></c><c r="B5" t="s"><v>8</v></c><c r="C5" t="s"><v>8</v></c></row>'
                  '</sheetData></worksheet>',
          'xl/worksheets/sheet2.xml':
              '<worksheet><sheetData>'
                  '<row r="1"><c r="A1" t="inlineStr"><is><t>Owner</t></is></c></row>'
                  '<row r="2"><c r="A2" t="inlineStr"><is><t>Finance Team</t></is></c></row>'
                  '</sheetData></worksheet>',
        }),
      );

      final outline = await service.inspect(
        filePath: xlsxPath,
        action: DocumentInspectionAction.outline,
      );
      expect(outline.isSuccess, isTrue);
      expect(outline.payload['sheetCount'], 2);
      final sheets = outline.payload['sheets'] as List;
      expect((sheets[0] as Map)['name'], 'Expenses');
      expect((sheets[0] as Map)['headers'], ['Department', 'Item', 'Amount']);
      expect((sheets[1] as Map)['name'], 'Notes');

      final query = await service.inspect(
        filePath: xlsxPath,
        action: DocumentInspectionAction.queryTable,
        sheet: 'Expenses',
        filterColumn: 'department',
        filterEquals: 'ENGINEERING',
        aggregateColumn: 'Amount',
      );
      expect(query.isSuccess, isTrue);
      expect(query.payload['totalRows'], 4);
      expect(query.payload['matchedRowCount'], 3);
      final agg = query.payload['aggregation'] as Map;
      expect(agg['count'], 3);
      expect(agg['numericCount'], 2);
      expect(agg['sum'], closeTo(2000.0, 1e-9));
      expect(agg['avg'], closeTo(1000.0, 1e-9));
      expect(agg['min'], closeTo(799.5, 1e-9));
      expect(agg['max'], closeTo(1200.5, 1e-9));

      final missingSheet = await service.inspect(
        filePath: xlsxPath,
        action: DocumentInspectionAction.queryTable,
        sheet: 'Nonexistent',
      );
      expect(missingSheet.isSuccess, isFalse);
      expect(missingSheet.errorCode, 'sheet_not_found');
      expect(missingSheet.payload['availableSheets'], ['Expenses', 'Notes']);
    });

    test('parses RFC-4180 CSV with BOM, quoted commas, and filter_contains',
        () async {
      final csvPath = await writeWorkspaceFile(
        'sales.csv',
        utf8.encode(
          '\uFEFFRegion,Product,Revenue\n'
          'APAC,"Widget, Pro","\$1,250.50"\n'
          'EMEA,"Widget, Basic",\$400.00\n'
          'APAC,"Widget, Mini",\$749.50\n',
        ),
      );

      final query = await service.inspect(
        filePath: csvPath,
        action: DocumentInspectionAction.queryTable,
        filterColumn: 'Region',
        filterContains: 'apa',
        aggregateColumn: 'Revenue',
      );
      expect(query.isSuccess, isTrue);
      expect(query.payload['matchedRowCount'], 2);
      final agg = query.payload['aggregation'] as Map;
      expect(agg['numericCount'], 2);
      expect(agg['sum'], closeTo(2000.0, 1e-9));
      expect(agg['avg'], closeTo(1000.0, 1e-9));
      final samples = query.payload['sampleRows'] as List;
      expect(
        ((samples.first as Map)['values'] as Map)['Product'],
        'Widget, Pro',
      );
    });
  });

  group('PPTX, DOCX, and Markdown outline + paginated read', () {
    test('outlines and paginates PPTX slides in numeric order with notes',
        () async {
      final pptxPath = await writeWorkspaceFile(
        'roadmap.pptx',
        _zipEntries({
          'ppt/slides/slide10.xml':
              '<p:sld xmlns:p="urn:p" xmlns:a="urn:a"><p:sp><p:nvSpPr><p:nvPr><p:ph type="title"/></p:nvPr></p:nvSpPr><p:txBody><a:p><a:r><a:t>Wrap Up</a:t></a:r></a:p></p:txBody></p:sp></p:sld>',
          'ppt/slides/slide2.xml':
              '<p:sld xmlns:p="urn:p" xmlns:a="urn:a"><a:p><a:r><a:t>Q2 Goals</a:t></a:r></a:p><a:p><a:r><a:t>Ship PDF rendering</a:t></a:r></a:p></p:sld>',
          'ppt/slides/slide1.xml':
              '<p:sld xmlns:p="urn:p" xmlns:a="urn:a"><a:p><a:r><a:t>Overview</a:t></a:r></a:p></p:sld>',
          'ppt/notesSlides/notesSlide2.xml':
              '<p:notes xmlns:p="urn:p" xmlns:a="urn:a"><a:p><a:r><a:t>Mention mobile benchmarks</a:t></a:r></a:p></p:notes>',
        }),
      );

      final outline = await service.inspect(
        filePath: pptxPath,
        action: DocumentInspectionAction.outline,
      );
      expect(outline.isSuccess, isTrue);
      expect(outline.payload['slideCount'], 3);
      final slides = outline.payload['slides'] as List;
      expect(slides.map((s) => (s as Map)['slideNumber']).toList(), [1, 2, 10]);
      expect((slides[1] as Map)['hasNotes'], isTrue);
      expect((slides[2] as Map)['title'], 'Wrap Up');

      final read = await service.inspect(
        filePath: pptxPath,
        action: DocumentInspectionAction.read,
        start: 2,
        end: 3,
      );
      expect(read.isSuccess, isTrue);
      expect(read.payload['content'], contains('[Slide 2]'));
      expect(read.payload['content'], contains('[Notes]\nMention mobile benchmarks'));
      expect(read.payload['content'], contains('[Slide 10]\nWrap Up'));
    });

    test('outlines DOCX headings and reads paginated Markdown lines', () async {
      final docxPath = await writeWorkspaceFile(
        'spec.docx',
        _zipEntries({
          'word/document.xml':
              '<w:document xmlns:w="urn:w">'
                  '<w:p><w:pPr><w:pStyle w:val="Heading1"/></w:pPr><w:r><w:t>Architecture</w:t></w:r></w:p>'
                  '<w:p><w:r><w:t>First paragraph.</w:t></w:r></w:p>'
                  '<w:p><w:r><w:t>Second paragraph.</w:t></w:r></w:p>'
                  '</w:document>',
        }),
      );
      final docxOutline = await service.inspect(
        filePath: docxPath,
        action: DocumentInspectionAction.outline,
      );
      expect(docxOutline.isSuccess, isTrue);
      expect(docxOutline.payload['headings'], ['Architecture']);
      expect(docxOutline.payload['paragraphCount'], 3);

      final docxRead = await service.inspect(
        filePath: docxPath,
        action: DocumentInspectionAction.read,
        offset: 1,
        limit: 1,
      );
      expect(docxRead.isSuccess, isTrue);
      expect(docxRead.payload['content'], '2\tFirst paragraph.');
      expect(docxRead.payload['hasMore'], isTrue);

      final mdPath = await writeWorkspaceFile(
        'guide.md',
        utf8.encode('# Title\n\n```sh\n# not a heading\n```\n## Details\nLine 7'),
      );
      final mdOutline = await service.inspect(
        filePath: mdPath,
        action: DocumentInspectionAction.outline,
      );
      expect(mdOutline.isSuccess, isTrue);
      expect(mdOutline.payload['headings'], ['# Title', '## Details']);
    });
  });

  group('PDF outline, read, and visual render_pages', () {
    test('outlines, reads, and visually renders up to 3 normalized PDF pages',
        () async {
      final pdfPath = await writeWorkspaceFile(
        'charts.pdf',
        utf8.encode('%PDF-1.4\n%stub'),
      );
      pdfBridge.info = const PdfDocumentInfo(
        pageCount: 6,
        title: 'Annual Charts',
      );
      pdfBridge.onExtractText = (start, end, maxChars) =>
          '[Page $start]\nText from pages $start..$end';
      pdfBridge.onRender = (pages, maxDim) => [
            for (final page in pages)
              RenderedPdfPage(
                pageNumber: page,
                bytes: _pngBytes(1200, 900),
                mimeType: 'image/png',
                width: 1200,
                height: 900,
              ),
          ];

      final outline = await service.inspect(
        filePath: pdfPath,
        action: DocumentInspectionAction.outline,
      );
      expect(outline.isSuccess, isTrue);
      expect(outline.payload['pageCount'], 6);
      expect(outline.payload['title'], 'Annual Charts');

      final read = await service.inspect(
        filePath: pdfPath,
        action: DocumentInspectionAction.read,
        start: 2,
        end: 4,
      );
      expect(read.isSuccess, isTrue);
      expect(read.payload['startPage'], 2);
      expect(read.payload['endPage'], 4);
      expect(read.payload['hasMore'], isTrue);

      final rendered = await service.inspect(
        filePath: pdfPath,
        action: DocumentInspectionAction.renderPages,
        pages: const [2, 4, 5, 6],
      );
      expect(rendered.isSuccess, isTrue);
      expect(pdfBridge.renderedPageRequests.single, [2, 4, 5]);
      expect(rendered.payload['requestedPagesCapped'], isTrue);
      expect(rendered.attachments, hasLength(3));
      for (final att in rendered.attachments) {
        expect(att.kind, ChatAttachmentKind.image);
        expect(att.status, ChatAttachmentStatus.ready);
        expect(att.localPath, isNull);
        expect(
          att.providerFileRefJson?['data_url'],
          startsWith('data:image/png;base64,'),
        );
        expect(att.providerFileRefJson?['width'], 1200);
        expect(att.providerFileRefJson?['height'], 900);
      }
    });

    test('fails cleanly when PDF is encrypted or host bridge is unavailable',
        () async {
      final pdfPath = await writeWorkspaceFile(
        'locked.pdf',
        utf8.encode('%PDF-1.4\n%locked'),
      );

      pdfBridge.info = null;
      final unavailable = await service.inspect(
        filePath: pdfPath,
        action: DocumentInspectionAction.outline,
      );
      expect(unavailable.isSuccess, isFalse);
      expect(unavailable.errorCode, 'pdf_host_unavailable');

      pdfBridge.info = const PdfDocumentInfo(
        pageCount: 2,
        isEncrypted: true,
        canExtractText: false,
      );
      final encrypted = await service.inspect(
        filePath: pdfPath,
        action: DocumentInspectionAction.renderPages,
        pages: const [1],
      );
      expect(encrypted.isSuccess, isFalse);
      expect(encrypted.errorCode, 'pdf_encrypted');
    });
  });
}

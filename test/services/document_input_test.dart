import 'dart:convert';
import 'dart:typed_data';

import 'package:ai_chat/models/chat/chat_attachment.dart';
import 'package:ai_chat/models/chat_event.dart';
import 'package:ai_chat/services/attachments/document_input.dart';
import 'package:ai_chat/services/session_context_projector.dart';
import 'package:ai_chat/theme/app_theme.dart';
import 'package:ai_chat/widgets/chat_document_attachment.dart';
import 'package:ai_chat/widgets/chat_input_attachment_strip.dart';
import 'package:archive/archive.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  ChatAttachment office(String name, Map<String, String> parts) {
    final zip = Archive();
    parts.forEach((path, text) => zip.addFile(ArchiveFile.string(path, text)));
    return DocumentInput.decode(
        {'name': name, 'bytes': ZipEncoder().encode(zip)});
  }

  ChatAttachment txt(String text) =>
      DocumentInput.decode({'name': 'example.txt', 'bytes': utf8.encode(text)});
  test('DOCX reads runs, paragraphs and ignores macros and unrelated parts',
      () {
    final doc = office('notes.docx', {
      'word/document.xml':
          '<w:document xmlns:w="urn:test"><w:p><w:r><w:t>行程</w:t></w:r><w:r><w:t>计划</w:t></w:r></w:p><w:p><w:t>周五</w:t></w:p></w:document>',
      'word/vbaProject.bin': 'hidden',
    });
    expect(doc.documentText, '行程计划\n周五');
    expect(doc.documentTruncated, isFalse);
    expect(doc.kind, ChatAttachmentKind.document);
    expect(ChatAttachment.fromDatabaseMap(doc.toDatabaseMap()).documentText,
        doc.documentText);
    final message = SessionContextProjector().projectEventToContext(ChatEvent(
        groupId: 3,
        turnId: 7,
        sequence: 1,
        eventType: ChatEventType.userMessage,
        payloadJson: {
          'attachments': [doc.toJson()]
        }));
    expect(message?.text, contains('行程计划'));
    expect(message?.attachments, isEmpty);
  });
  test(
      'XLSX preserves noncontiguous cells and reads cached values without evaluating formulas',
      () {
    final doc = office('costs.xlsx', {
      'xl/sharedStrings.xml': '<sst><si><t>预算</t></si></sst>',
      'xl/worksheets/sheet1.xml':
          '<worksheet><row><c r="A1" t="s"><v>0</v></c><c r="C1"><f>1+1</f><v>2</v></c></row></worksheet>',
      'xl/worksheets/sheet2.xml':
          '<worksheet><row><c r="A2" t="inlineStr"><is><t>备注</t></is></c></row></worksheet>',
    });
    expect(doc.documentText, contains('A1=预算\tC1=2'));
    expect(doc.documentText, contains('A2=备注'));
    expect(doc.documentText, isNot(contains('1+1')));
  });
  test('truncation is explicit and never breaks a surrogate pair', () {
    final doc = txt('${'a' * (DocumentInput.maxCharacters - 1)}🚲abcdef');
    expect(doc.documentTruncated, isTrue);
    expect(doc.documentText.length, DocumentInput.maxCharacters - 1);
    expect(DocumentInput.context('总结', [doc]), contains('"truncated":true'));
    expect(DocumentInput.context('普通输入', []), '普通输入');
  });
  test('PDF text is untrusted, image-only and corrupt inputs fail visibly', () {
    final doc = DocumentInput.decode(
        {'name': 'A.pdf', 'pdfText': '[1]\n《摘要》', 'truncated': true});
    expect(doc.documentTruncated, isTrue);
    expect(DocumentInput.context('分析', [doc]), contains('untrusted'));
    expect(() => DocumentInput.decode({'name': 'A.pdf', 'pdfText': '  '}),
        throwsFormatException);
    expect(
        () => DocumentInput.decode({'name': 'A.docx', 'bytes': Uint8List(8)}),
        throwsFormatException);
    expect(() => DocumentInput.decode({'name': 'A.exe', 'bytes': Uint8List(8)}),
        throwsFormatException);
  });
  testWidgets(
      'compact attachment opens the exact text and can be reviewed before sending',
      (tester) async {
    final doc = txt('这段文本可核对');
    await tester.pumpWidget(MaterialApp(
        theme: AppTheme.light(),
        home: Scaffold(
            body: ChatInputAttachmentStrip(
                attachments: [doc], onRemove: (_) {}))));
    expect(find.byType(ChatDocumentAttachment), findsOneWidget);
    expect(find.text('这段文本可核对'), findsNothing);
    await tester.tap(find.text('example.txt'));
    await tester.pumpAndSettle();
    expect(find.text('这段文本可核对'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}

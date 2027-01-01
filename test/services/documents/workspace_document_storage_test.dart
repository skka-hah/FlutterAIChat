import 'dart:convert';
import 'dart:io';

import 'package:ai_chat/models/chat/chat_attachment.dart';
import 'package:ai_chat/services/attachments/document_input.dart';
import 'package:ai_chat/services/documents/workspace_document_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

void main() {
  group('WorkspaceDocumentStorage', () {
    test('persists document bytes into default and explicit workspaces',
        () async {
      final root = await Directory.systemTemp.createTemp('ws_doc_storage_');
      addTearDown(() => root.delete(recursive: true));

      final storage = WorkspaceDocumentStorage(
        resolveRootDirectory: () async => root,
      );
      final defaultStored = await storage.persistBytes(
        localId: 'doc-1',
        fileName: 'report.pdf',
        bytes: utf8.encode('%PDF-1.4'),
      );
      expect(
        defaultStored.agentPath,
        '/workspaces/.default/attachments/documents/doc-1_report.pdf',
      );
      expect(
        await File(
          p.join(
            root.path,
            'workspaces',
            '.default',
            'attachments',
            'documents',
            'doc-1_report.pdf',
          ),
        ).readAsString(),
        '%PDF-1.4',
      );

      final scoped = storage.forWorkspace(() async => 'ws_20270101_abc');
      final attachment = ChatAttachment(
        localId: 'doc-2',
        kind: ChatAttachmentKind.document,
        source: ChatAttachmentSource.localFile,
        fileName: 'slides.pptx',
        mimeType:
            'application/vnd.openxmlformats-officedocument.presentationml.presentation',
        status: ChatAttachmentStatus.selected,
      );
      final updated = await scoped.persistAttachment(
        attachment: attachment,
        bytes: const [1, 2, 3, 4],
      );
      expect(
        updated.localPath,
        '/workspaces/ws_20270101_abc/attachments/documents/doc-2_slides.pptx',
      );
      expect(updated.byteSize, 4);
      expect(updated.status, ChatAttachmentStatus.ready);
    });

    test('concurrent saves with colliding localId never overwrite existing file',
        () async {
      final root = await Directory.systemTemp.createTemp('ws_doc_race_');
      addTearDown(() => root.delete(recursive: true));

      final existing = File(
        p.join(
          root.path,
          'workspaces',
          '.default',
          'attachments',
          'documents',
          'dup_notes.csv',
        ),
      );
      await existing.parent.create(recursive: true);
      await existing.writeAsString('original');

      final storage = WorkspaceDocumentStorage(
        resolveRootDirectory: () async => root,
      );
      final results = await Future.wait([
        for (final body in ['first', 'second'])
          storage.persistBytes(
            localId: 'dup',
            fileName: 'notes.csv',
            bytes: utf8.encode(body),
          ),
      ]);

      expect(await existing.readAsString(), 'original');
      expect(results.map((r) => r.agentPath).toSet(), hasLength(2));
      expect(
        await Future.wait([
          for (final r in results)
            File(p.join(root.path, r.agentPath.substring(1))).readAsString(),
        ]),
        unorderedEquals(['first', 'second']),
      );
    });

    test('rejects invalid path segments, symlink parents, empty and >12 MiB files',
        () async {
      final root = await Directory.systemTemp.createTemp('ws_doc_invalid_');
      addTearDown(() => root.delete(recursive: true));

      final storage = WorkspaceDocumentStorage(
        resolveRootDirectory: () async => root,
      );
      for (final invalid in const [
        ('..', 'id', 'a.pdf'),
        ('ws', '../id', 'a.pdf'),
        ('ws', 'id', '../a.pdf'),
        ('ws', 'id', r'..\a.pdf'),
        ('ws', 'id', 'bad\x00.pdf'),
      ]) {
        await expectLater(
          storage.forWorkspace(() async => invalid.$1).persistBytes(
                localId: invalid.$2,
                fileName: invalid.$3,
                bytes: const [1, 2],
              ),
          throwsFormatException,
        );
      }
      await expectLater(
        storage.persistBytes(
          localId: 'empty',
          fileName: 'a.txt',
          bytes: const [],
        ),
        throwsArgumentError,
      );
      await expectLater(
        storage.persistBytes(
          localId: 'big',
          fileName: 'a.txt',
          bytes: List<int>.filled(DocumentInput.maxBytes + 1, 65),
        ),
        throwsFormatException,
      );

      if (!Platform.isWindows) {
        final target = await Directory(p.join(root.path, 'real')).create();
        await Link(p.join(root.path, 'workspaces')).create(target.path);
        await expectLater(
          storage.persistBytes(
            localId: 'doc',
            fileName: 'a.pdf',
            bytes: const [1, 2, 3],
          ),
          throwsA(isA<FileSystemException>()),
        );
        expect(await target.list().isEmpty, isTrue);
      }
    });
  });
}

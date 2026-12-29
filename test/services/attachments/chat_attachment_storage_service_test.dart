import 'dart:io';

import 'package:ai_chat/models/chat/chat_attachment.dart';
import 'package:ai_chat/services/attachments/chat_attachment_storage_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

void main() {
  test('concurrent imports never overwrite an existing workspace file',
      () async {
    final root = await Directory.systemTemp.createTemp('import-');
    addTearDown(() => root.delete(recursive: true));
    final storage =
        ChatAttachmentStorageService(resolveRootDirectory: () async => root);
    final occupied = File(
        p.join(root.path, 'workspaces/.default/attachments/persisted/1_a.png'));
    await occupied.parent.create(recursive: true);
    await occupied.writeAsString('keep');
    final imports = await Future.wait([
      for (final data in ['left', 'right'])
        storage.persistSelectedImage(
            attachment: ChatAttachment.image(
          localId: '1',
          fileName: 'a.png',
          mimeType: 'image/png',
          status: ChatAttachmentStatus.selected,
          localPath:
              (await File(p.join(root.path, data)).writeAsString(data)).path,
        )),
    ]);
    expect(await occupied.readAsString(), 'keep');
    expect(imports.map((item) => item.localId).toSet(), hasLength(2));
    for (final item in imports) {
      final path = item.localPath!;
      expect(path, endsWith('/${item.localId}_a.png'));
      expect(await File(p.join(root.path, path.substring(1))).readAsString(),
          item == imports.first ? 'left' : 'right');
    }
  });

  test('rejects traversal and linked parents before writing image data',
      () async {
    final root = await Directory.systemTemp.createTemp('invalid-');
    addTearDown(() => root.delete(recursive: true));
    final service =
        ChatAttachmentStorageService(resolveRootDirectory: () async => root);
    Future<ChatAttachment> create(String workspace, String id, String name) =>
        service
            .forWorkspace(() async => workspace)
            .persistGeneratedImageDataUrl(
                localId: id,
                fileName: name,
                mimeType: 'image/png',
                dataUrl: 'data:image/png;base64,AQ==');
    for (final parts in [
      ('..', 'x', 'x.png'),
      ('ok', '../x', 'x.png'),
      ('ok', 'x', r'..\x.png'),
      ('ok', 'x', '../x.png'),
      ('ok', 'x', 'a\u0000.png')
    ]) {
      await expectLater(
          create(parts.$1, parts.$2, parts.$3), throwsFormatException);
    }
    expect(await root.list().isEmpty, isTrue);
    if (!Platform.isWindows) {
      final target = await Directory(p.join(root.path, 'real')).create();
      await Link(p.join(root.path, 'workspaces')).create(target.path);
      await expectLater(
          create('ok', 'x', 'x.png'), throwsA(isA<FileSystemException>()));
      expect(await target.list().isEmpty, isTrue);
    }
  });

  test(
      'storage service persists selected image into default workspace directory',
      () async {
    final tempRoot = await Directory.systemTemp.createTemp(
      'chat_attachment_storage_test',
    );
    addTearDown(() async {
      if (await tempRoot.exists()) {
        await tempRoot.delete(recursive: true);
      }
    });

    final sourceFile = File(p.join(tempRoot.path, 'source.png'));
    await sourceFile.writeAsBytes(const <int>[1, 2, 3, 4]);

    final service = ChatAttachmentStorageService(
      resolveRootDirectory: () async => tempRoot,
    );
    final stored = await service.persistSelectedImage(
      attachment: ChatAttachment.image(
        localId: 'att-1',
        fileName: 'demo.png',
        mimeType: 'image/png',
        byteSize: 4,
        localPath: sourceFile.path,
        status: ChatAttachmentStatus.selected,
      ),
    );

    expect(
      stored.localPath,
      '/workspaces/.default/attachments/persisted/att-1_demo.png',
    );
    expect(
      await File(
        p.join(
          tempRoot.path,
          'workspaces',
          '.default',
          'attachments',
          'persisted',
          'att-1_demo.png',
        ),
      ).exists(),
      isTrue,
    );
    expect(stored.status, ChatAttachmentStatus.ready);
    expect(stored.providerFileRefJson?['data_url'], isNull);
  });

  test('storage service does not persist inline data url metadata', () async {
    final tempRoot = await Directory.systemTemp.createTemp(
      'chat_attachment_storage_test_meta',
    );
    addTearDown(() async {
      if (await tempRoot.exists()) {
        await tempRoot.delete(recursive: true);
      }
    });

    final sourceFile = File(p.join(tempRoot.path, 'source.jpg'));
    await sourceFile
        .writeAsBytes(List<int>.generate(2048, (index) => index % 255));

    final service = ChatAttachmentStorageService(
      resolveRootDirectory: () async => tempRoot,
    );
    final stored = await service.persistSelectedImage(
      attachment: ChatAttachment.image(
        localId: 'att-2',
        fileName: 'camera.jpg',
        mimeType: 'image/jpeg',
        byteSize: 2048,
        localPath: sourceFile.path,
        status: ChatAttachmentStatus.selected,
      ),
    );

    expect(stored.providerFileRefJson?['data_url'], isNull);
    expect(stored.providerFileRefJson?['data_url_length'], isNull);
    expect(stored.providerFileRefJson?['send_mime_type'], isNull);
  });

  test(
      'storage service persists selected image into explicit workspace directory',
      () async {
    final tempRoot = await Directory.systemTemp.createTemp(
      'chat_attachment_storage_test_workspace',
    );
    addTearDown(() async {
      if (await tempRoot.exists()) {
        await tempRoot.delete(recursive: true);
      }
    });

    final sourceFile = File(p.join(tempRoot.path, 'source.png'));
    await sourceFile.writeAsBytes(const <int>[1, 2, 3, 4]);

    final service = ChatAttachmentStorageService(
      resolveRootDirectory: () async => tempRoot,
      resolveWorkspaceId: () async => 'ws_20260602_a3k9qx',
    );
    final stored = await service.persistSelectedImage(
      attachment: ChatAttachment.image(
        localId: 'att-3',
        fileName: 'demo.png',
        mimeType: 'image/png',
        byteSize: 4,
        localPath: sourceFile.path,
        status: ChatAttachmentStatus.selected,
      ),
    );

    expect(
      stored.localPath,
      '/workspaces/ws_20260602_a3k9qx/attachments/persisted/att-3_demo.png',
    );
    expect(
      await File(
        p.join(
          tempRoot.path,
          'workspaces',
          'ws_20260602_a3k9qx',
          'attachments',
          'persisted',
          'att-3_demo.png',
        ),
      ).exists(),
      isTrue,
    );
  });
}

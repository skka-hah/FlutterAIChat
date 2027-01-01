import 'dart:async';
import 'dart:io';

import 'package:ai_chat/services/file_tools/file_tool_post_write_hook.dart';
import 'package:ai_chat/services/file_tools/file_tool_root_service.dart';
import 'package:ai_chat/services/file_tools/file_tool_session_guard.dart';
import 'package:ai_chat/services/file_tools/file_tool_write_service.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('FileToolWriteService', () {
    late Directory tempDirectory;
    late FileToolRootService rootService;
    late FileToolSessionGuard guard;
    late FileToolWriteService service;

    setUp(() async {
      tempDirectory = await Directory.systemTemp.createTemp('file-write-');
      rootService = FileToolRootService(
        rootDirectory: Directory('${tempDirectory.path}/agent'),
      );
      await rootService.ensureReady();
      guard = FileToolSessionGuard();
      service = FileToolWriteService(
        rootService: rootService,
        sessionGuard: guard,
      );
    });

    tearDown(() async {
      if (tempDirectory.existsSync()) {
        await tempDirectory.delete(recursive: true);
      }
    });

    test('a different session cannot reuse the first session read', () async {
      final file = rootService.resolveFile('memories/demo.md');
      await file.parent.create(recursive: true);
      await file.writeAsString('original');
      guard.markRead(
        filePath: '/memories/demo.md',
        version: guard.snapshotForStat(await file.stat()),
      );
      final otherSession = service.withSessionGuard(FileToolSessionGuard());
      await expectLater(
        otherSession.writeFile(
            relativePath: 'memories/demo.md', content: 'other'),
        throwsA(isA<FileToolGuardException>()
            .having((error) => error.code, 'code', 'unread_file')),
      );
      expect(await file.readAsString(), 'original');
    });

    test('write rejects overwriting an unread existing file', () async {
      final file = File('${rootService.rootPath}/memories/demo.md');
      await file.create(recursive: true);
      await file.writeAsString('old');

      expect(
        () => service.writeFile(
          relativePath: '/memories/demo.md',
          content: 'new',
        ),
        throwsA(
          isA<FileToolGuardException>().having(
            (error) => error.code,
            'code',
            'unread_file',
          ),
        ),
      );
    });

    test('stopped write leaves the file untouched after waiting for a lock',
        () async {
      final file = rootService.resolveFile('memories/keep.md');
      await file.create(recursive: true);
      await file.writeAsString('keep');
      final held = Completer<void>();
      final release = Completer<void>();
      final lock = FileToolWriteService.withHostFileLock(file.path, () async {
        held.complete();
        await release.future;
      });
      await held.future;
      var stopped = false;
      final write = expectLater(
        service.writeFile(
          relativePath: 'memories/keep.md',
          content: 'changed',
          isCancellationRequested: () => stopped,
        ),
        throwsA(isA<FileToolWriteCancelled>()),
      );
      stopped = true;
      release.complete();
      await lock;
      await write;
      expect(await file.readAsString(), 'keep');
    });

    test('stop after validation skips source replacement', () async {
      final file = rootService.resolveFile('memories/keep.md');
      await file.create(recursive: true);
      await file.writeAsString('keep');
      guard.markRead(
        filePath: '/memories/keep.md',
        version: guard.snapshotForStat(await file.stat()),
      );
      var stopped = false;

      await expectLater(
        service.editFile(
          relativePath: 'memories/keep.md',
          oldString: 'keep',
          newString: 'changed',
          replaceAll: false,
          isCancellationRequested: () => stopped,
          validate: (_, __, ___) async {
            stopped = true;
            return () => fail('Stopped edit cannot enter the commit guard');
          },
        ),
        throwsA(isA<FileToolWriteCancelled>()),
      );
      expect(await file.readAsString(), 'keep');
    });

    test('stop after the write leaves the committed success intact', () async {
      var stopped = false;
      final writing = FileToolWriteService(
        rootService: rootService,
        sessionGuard: guard,
        postWriteHook: _StopAfterWrite(() => stopped = true),
      );
      final result = await writing.writeFile(
        relativePath: 'memories/saved.md',
        content: 'saved',
        isCancellationRequested: () => stopped,
      );
      expect(stopped, isTrue);
      expect(result.filePath, '/memories/saved.md');
      expect(await rootService.resolveFile('memories/saved.md').readAsString(),
          'saved');
    });

    test('write creates new file and refreshes seen state', () async {
      final outcome = await service.writeFile(
        relativePath: '/artifacts/report.md',
        content: 'hello',
      );

      expect(outcome.filePreviouslyExisted, isFalse);
      expect(outcome.newLength, 5);
      expect(outcome.oldContentPreview, isEmpty);
      expect(outcome.newContentPreview, 'hello');
      expect(outcome.contentPreviewTruncated, isFalse);
      expect(guard.hasSeen('/artifacts/report.md'), isTrue);
    });

    test(
        'edit fails when old_string matches multiple locations without replace_all',
        () async {
      final file = File('${rootService.rootPath}/memories/demo.md');
      await file.create(recursive: true);
      await file.writeAsString('return null;\nreturn null;');
      guard.markRead(
        filePath: '/memories/demo.md',
        version: guard.snapshotForStat(await file.stat()),
      );

      expect(
        () => service.editFile(
          relativePath: '/memories/demo.md',
          oldString: 'return null;',
          newString: 'return value;',
          replaceAll: false,
        ),
        throwsA(
          isA<FileToolWriteException>().having(
            (error) => error.code,
            'code',
            'ambiguous_old_string',
          ),
        ),
      );
    });

    test('edit replaces exact string and refreshes seen version', () async {
      final file = File('${rootService.rootPath}/memories/demo.md');
      await file.create(recursive: true);
      await file.writeAsString('alpha\nbeta\ngamma');
      guard.markRead(
        filePath: '/memories/demo.md',
        version: guard.snapshotForStat(await file.stat()),
      );

      final outcome = await service.editFile(
        relativePath: 'memories/demo.md',
        oldString: 'beta',
        newString: 'delta',
        replaceAll: false,
      );

      expect(outcome.replacementCount, 1);
      expect(outcome.oldContentPreview, 'alpha\nbeta\ngamma');
      expect(outcome.newContentPreview, 'alpha\ndelta\ngamma');
      expect(outcome.contentPreviewTruncated, isFalse);
      expect(await file.readAsString(), contains('delta'));
      expect(guard.hasSeen('/memories/demo.md'), isTrue);
    });

    test('deletePath deletes a single file', () async {
      final file =
          File('${rootService.rootPath}/workspaces/ws_1/artifacts/a.txt');
      await file.create(recursive: true);
      await file.writeAsString('hello');
      guard.markRead(
        filePath: '/workspaces/ws_1/artifacts/a.txt',
        version: guard.snapshotForStat(await file.stat()),
      );

      final outcome = await service.deletePath(
        relativePath: 'workspaces/ws_1/artifacts/a.txt',
      );

      expect(outcome.filePath, '/workspaces/ws_1/artifacts/a.txt');
      expect(outcome.deletedType, 'file');
      expect(outcome.deletedFileCount, 1);
      expect(outcome.deletedDirectoryCount, 0);
      expect(outcome.hadChildren, isFalse);
      expect(file.existsSync(), isFalse);
      expect(guard.hasSeen('/workspaces/ws_1/artifacts/a.txt'), isFalse);
    });

    test('deletePath throws file_not_found for missing targets', () async {
      expect(
        () => service.deletePath(relativePath: 'workspaces/ws_1/missing.txt'),
        throwsA(
          isA<FileToolWriteException>().having(
            (error) => error.code,
            'code',
            'file_not_found',
          ),
        ),
      );
    });

    test('deletePath deletes an empty directory', () async {
      final directory = Directory(
        '${rootService.rootPath}/workspaces/ws_1/artifacts/empty',
      );
      await directory.create(recursive: true);

      final outcome = await service.deletePath(
        relativePath: 'workspaces/ws_1/artifacts/empty',
      );

      expect(outcome.filePath, '/workspaces/ws_1/artifacts/empty');
      expect(outcome.deletedType, 'directory');
      expect(outcome.deletedFileCount, 0);
      expect(outcome.deletedDirectoryCount, 1);
      expect(outcome.hadChildren, isFalse);
      expect(directory.existsSync(), isFalse);
    });

    test('deletePath recursively deletes a populated directory', () async {
      final root = Directory(
        '${rootService.rootPath}/workspaces/ws_1/artifacts/tree',
      );
      await Directory('${root.path}/docs').create(recursive: true);
      await File('${root.path}/README.md').writeAsString('root file');
      await File('${root.path}/docs/a.txt').writeAsString('a');
      await File('${root.path}/docs/b.txt').writeAsString('b');

      final outcome = await service.deletePath(
        relativePath: 'workspaces/ws_1/artifacts/tree',
      );

      expect(outcome.filePath, '/workspaces/ws_1/artifacts/tree');
      expect(outcome.deletedType, 'directory');
      expect(outcome.deletedFileCount, 3);
      expect(outcome.deletedDirectoryCount, 2);
      expect(outcome.hadChildren, isTrue);
      expect(root.existsSync(), isFalse);
      expect(guard.hasSeen('/workspaces/ws_1/artifacts/tree'), isFalse);
    });

    test('deletePath removes a symlink without deleting its target', () async {
      final target =
          File('${rootService.rootPath}/workspaces/ws_1/artifacts/real.txt');
      await target.create(recursive: true);
      await target.writeAsString('keep me');
      final link = Link(
        '${rootService.rootPath}/workspaces/ws_1/artifacts/alias.txt',
      );
      await link.create(target.path);

      final outcome = await service.deletePath(
        relativePath: 'workspaces/ws_1/artifacts/alias.txt',
      );

      expect(outcome.deletedType, 'link');
      expect(outcome.deletedFileCount, 1);
      expect(outcome.deletedDirectoryCount, 0);
      expect(
        FileSystemEntity.typeSync(link.path, followLinks: false),
        FileSystemEntityType.notFound,
      );
      expect(target.existsSync(), isTrue);
      expect(await target.readAsString(), 'keep me');
    });

    test('deletePath deletes binary and non-UTF8 files without failing',
        () async {
      final binaryFile =
          File('${rootService.rootPath}/workspaces/ws_1/artifacts/image.bin');
      await binaryFile.create(recursive: true);
      await binaryFile.writeAsBytes(const [0x89, 0x50, 0x4E, 0x47, 0x00, 0xFF]);

      final invalidUtf8File =
          File('${rootService.rootPath}/workspaces/ws_1/artifacts/bad.txt');
      await invalidUtf8File.writeAsBytes(const [0xFF, 0xFE, 0xC3, 0x28]);

      final binaryOutcome = await service.deletePath(
        relativePath: 'workspaces/ws_1/artifacts/image.bin',
      );
      expect(binaryOutcome.deletedType, 'file');
      expect(binaryOutcome.oldContentPreview, isEmpty);
      expect(binaryFile.existsSync(), isFalse);

      final invalidUtf8Outcome = await service.deletePath(
        relativePath: 'workspaces/ws_1/artifacts/bad.txt',
      );
      expect(invalidUtf8Outcome.deletedType, 'file');
      expect(invalidUtf8Outcome.oldContentPreview, isEmpty);
      expect(invalidUtf8File.existsSync(), isFalse);
    });
  });
}

class _StopAfterWrite extends FileToolPostWriteHook {
  const _StopAfterWrite(this.stop);

  final void Function() stop;

  @override
  Future<Map<String, dynamic>> afterWrite(
      FileToolPostWriteContext context) async {
    stop();
    return const {};
  }
}

import 'dart:io';

import 'package:ai_chat/services/file_tools/file_tool_path_policy.dart';
import 'package:ai_chat/services/file_tools/file_tool_root_service.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('FileToolPathPolicy', () {
    late Directory tempDirectory;
    late FileToolPathPolicy policy;

    setUp(() async {
      tempDirectory = await Directory.systemTemp.createTemp(
        'file-tool-path-policy-',
      );
      final rootService = FileToolRootService(
        rootDirectory: Directory('${tempDirectory.path}/agent'),
      );
      await rootService.ensureReady();
      policy = FileToolPathPolicy(rootService: rootService);
    });

    tearDown(() async {
      if (tempDirectory.existsSync()) {
        await tempDirectory.delete(recursive: true);
      }
    });

    test('rejects parent directory traversal', () {
      final result = policy.normalizeSandboxPath('../secrets.txt', cwd: '/');

      expect(result.isValid, isFalse);
      expect(result.errorCode, 'path_outside_sandbox');
    });

    test('accepts agent absolute path', () {
      final result = policy.normalizeSandboxPath(
        '/memories/user/profile.md',
        cwd: '/',
      );

      expect(result.isValid, isTrue);
      expect(result.relativePath, 'memories/user/profile.md');
      expect(result.absolutePath, endsWith('agent/memories/user/profile.md'));
      expect(result.agentPath, '/memories/user/profile.md');
    });

    test('accepts agent-relative path against cwd', () {
      final result = policy.normalizeSandboxPath(
        './profile.md',
        cwd: '/memories/user',
      );

      expect(result.isValid, isTrue);
      expect(result.relativePath, 'memories/user/profile.md');
      expect(result.agentPath, '/memories/user/profile.md');
    });

    test('implicit directory uses cwd and rejects an invalid cwd', () {
      const cwd = '/workspaces/.default';
      for (final path in [null, '', '  ', '.', './']) {
        expect(policy.normalizeDirectoryPath(path, cwd: cwd).agentPath, cwd);
        expect(policy.normalizeDirectoryPath(path, cwd: '').isValid, isFalse);
      }
      expect(policy.normalizeDirectoryPath('/', cwd: cwd).agentPath, '/');
    });

    test('normalizes root directory path', () {
      final result = policy.normalizeDirectoryPath('.', cwd: '/');

      expect(result.isValid, isTrue);
      expect(result.relativePath, '');
      expect(result.agentPath, '/');
    });

    test('rejects symlinks that resolve outside the sandbox root', () async {
      final outsideDir = Directory('${tempDirectory.path}/outside');
      await outsideDir.create(recursive: true);
      final outsideFile = File('${outsideDir.path}/secret.txt');
      await outsideFile.writeAsString('secret');

      final workspaceDir = Directory('${tempDirectory.path}/agent/workspaces/ws1');
      await workspaceDir.create(recursive: true);

      final escapingFileLink = Link('${workspaceDir.path}/leak.txt');
      await escapingFileLink.create(outsideFile.path);

      final escapingDirLink = Link('${workspaceDir.path}/escape_dir');
      await escapingDirLink.create(outsideDir.path);

      final danglingEscapingLink = Link('${workspaceDir.path}/dangling.txt');
      await danglingEscapingLink.create('${outsideDir.path}/not_yet_created.txt');

      for (final rawPath in [
        '/workspaces/ws1/leak.txt',
        '/workspaces/ws1/escape_dir/secret.txt',
        '/workspaces/ws1/escape_dir/nested/new.txt',
        '/workspaces/ws1/dangling.txt',
      ]) {
        final result = policy.normalizeSandboxPath(rawPath, cwd: '/');
        expect(result.isValid, isFalse, reason: rawPath);
        expect(result.errorCode, 'path_outside_sandbox', reason: rawPath);
      }

      // A symlink staying inside the sandbox remains valid.
      final localFile = File('${workspaceDir.path}/real.txt');
      await localFile.writeAsString('ok');
      final localLink = Link('${workspaceDir.path}/local_alias.txt');
      await localLink.create(localFile.path);
      final allowed = policy.normalizeSandboxPath(
        '/workspaces/ws1/local_alias.txt',
        cwd: '/',
      );
      expect(allowed.isValid, isTrue);

      // A workspace symlink targeting /skills cannot bypass read-only skill protection.
      final skillFile = File(
        '${tempDirectory.path}/agent/skills/installed/demo/SKILL.md',
      );
      await skillFile.create(recursive: true);
      await skillFile.writeAsString('readonly');
      final skillLink = Link('${workspaceDir.path}/skill_alias.md');
      await skillLink.create(skillFile.path);
      final writableSkill = policy.normalizeWritablePath(
        '/workspaces/ws1/skill_alias.md',
        cwd: '/',
      );
      expect(writableSkill.isValid, isFalse);
      expect(writableSkill.errorCode, 'skill_path_read_only');
    });
  });
}

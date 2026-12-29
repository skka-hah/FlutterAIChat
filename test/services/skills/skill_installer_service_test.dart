import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:ai_chat/models/skill/bundled_skill.dart';
import 'package:ai_chat/models/skill/github_skill_source.dart';
import 'package:ai_chat/services/skills/github_skill_source_resolver.dart';
import 'package:ai_chat/services/skills/skill_installer_service.dart';
import 'package:ai_chat/services/skills/skill_storage_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

const _url = 'https://github.com/android/skills/tree/main/edge-to-edge';
const _scope =
    '---\nname: edge-to-edge\ndescription: Improve Android edge-to-edge handling.\n---\n';
const _oldCommit = '1111111111111111111111111111111111111111';
const _newCommit = '2222222222222222222222222222222222222222';

void main() {
  late Directory root;
  late SkillStorageService storage;
  late _FakeSkillFetcher fetcher;
  late SkillInstallerService installer;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('skill-installer-test-');
    storage = SkillStorageService(rootDirectoryProvider: () async => root);
    fetcher = _FakeSkillFetcher();
    installer = SkillInstallerService(
      storageService: storage,
      sourceResolver: const GitHubSkillSourceResolver(),
      fetcher: fetcher,
    );
  });

  tearDown(() => root.delete(recursive: true));

  test('previews a valid GitHub skill source', () async {
    final preview = await installer.previewFromGitHubUrl(_url);
    expect(preview.name, 'edge-to-edge');
    expect(preview.description, 'Improve Android edge-to-edge handling.');
    expect(preview.source.owner, 'android');
    expect(preview.source.repo, 'skills');
    expect(preview.commit, _oldCommit);
  });

  test('downloads once and replaces a same-source package with binary assets',
      () async {
    final first = await installer.installFromGitHubUrl(_url);
    expect(first.skillId, 'edge-to-edge');
    expect(fetcher.downloads, 1);
    final original = File(p.join(first.installedPath, 'references', 'old.md'));
    expect(await original.exists(), isTrue);

    fetcher.snapshot = _package(commit: _newCommit, instructions: 'New');
    final second = await installer.installFromGitHubUrl(_url);
    expect(fetcher.downloads, 2);
    expect(second.installedPath, first.installedPath);
    expect(await original.exists(), isFalse);
    expect(await File(p.join(second.installedPath, 'SKILL.md')).readAsString(),
        endsWith('New'));
    final binary = File(p.join(second.installedPath, 'assets', 'example.bin'));
    expect(await binary.readAsBytes(), [0, 255, 128, 42]);
    final source = File(p.join(second.installedPath, '.skill-source.json'));
    final metadata = jsonDecode(await source.readAsString());
    expect(metadata['commit'], _newCommit);
  });

  test('missing entry point leaves the last package usable', () async {
    final first = await installer.installFromGitHubUrl(_url);
    fetcher.snapshot = const SkillSourceSnapshot(commit: _newCommit, files: {});
    await expectLater(installer.installFromGitHubUrl(_url),
        throwsA(isA<SkillInstallerException>()));
    expect(await File(p.join(first.installedPath, 'SKILL.md')).readAsString(),
        endsWith('Original'));
  });

  test('rejects a same-name package from another source', () async {
    final first = await installer.installFromGitHubUrl(_url);
    fetcher.snapshot = _package(commit: _newCommit, instructions: 'New');
    await expectLater(
      installer.installFromGitHubUrl('https://github.com/example/other'),
      throwsA(isA<SkillInstallerException>()
          .having((error) => error.sourceConflict, 'sourceConflict', isTrue)),
    );
    expect(await File(p.join(first.installedPath, 'SKILL.md')).readAsString(),
        endsWith('Original'));
  });

  test('recovers a complete package after publication is interrupted',
      () async {
    final first = await installer.installFromGitHubUrl(_url);
    final skillRoot = await storage.skillsRootDirectory();
    final backupRoot =
        await Directory(p.join(skillRoot.path, '.backup')).create();
    await Directory(first.installedPath)
        .rename(p.join(backupRoot.path, first.skillId));

    final installed = await storage.skillDirectory(first.skillId);
    expect(await File(p.join(installed.path, 'SKILL.md')).readAsString(),
        endsWith('Original'));
    expect(await backupRoot.list().isEmpty, isTrue);
  });

  test('publishes each catalog skill offline with its exact entry and source',
      () async {
    for (final skill in bundledSkills) {
      expect(await installer.bundledState(skill.id),
          BundledSkillInstallState.available);

      final installed = await installer.installBundledSkill(skill.id);

      expect(installed.skillId, skill.id);
      expect(await installer.bundledState(skill.id),
          BundledSkillInstallState.installed);
      final directory = Directory(installed.installedPath);
      expect(
          await directory
              .list()
              .map((entry) => p.basename(entry.path))
              .toList(),
          unorderedEquals(['SKILL.md', '.skill-source.json']));
      expect(await File(p.join(directory.path, 'SKILL.md')).readAsBytes(),
          utf8.encode(skill.contents));
      final record = File(p.join(directory.path, '.skill-source.json'));
      expect(jsonDecode(await record.readAsString()),
          {'kind': 'bundled', 'id': skill.id, 'version': skill.version});
    }
    expect(fetcher.downloads, 0);
  });

  test('replaces an older package from the same bundled source', () async {
    final skill = bundledSkills.first;
    final first = await installer.installBundledSkill(skill.id);
    final record = File(p.join(first.installedPath, '.skill-source.json'));
    await record.writeAsString(
        jsonEncode({'kind': 'bundled', 'id': skill.id, 'version': '0.1.0'}));
    final obsolete = File(p.join(first.installedPath, 'obsolete.txt'));
    await obsolete.writeAsString('old release files');

    expect(await installer.bundledState(skill.id),
        BundledSkillInstallState.installed);
    final next = await installer.installBundledSkill(skill.id);

    expect(next.installedPath, first.installedPath);
    expect(await obsolete.exists(), isFalse);
    expect(jsonDecode(await record.readAsString())['version'], skill.version);
    expect(fetcher.downloads, 0);
  });

  test('protects manual packages whose directory normalizes to the catalog ID',
      () async {
    final skill = bundledSkills.first;
    final manual = await storage.skillDirectory(skill.id.replaceAll('-', '_'));
    await manual.create();
    final source = File(p.join(manual.path, 'SKILL.md'));
    await source.writeAsString('Manual package');

    expect(await installer.bundledState(skill.id),
        BundledSkillInstallState.conflict);
    await expectLater(
      installer.installBundledSkill(skill.id),
      throwsA(isA<SkillInstallerException>()
          .having((error) => error.sourceConflict, 'sourceConflict', isTrue)),
    );

    expect(await source.readAsString(), 'Manual package');
    expect(await (await storage.skillDirectory(skill.id)).exists(), isFalse);
    expect(fetcher.downloads, 0);
  });

  test('GitHub and bundled packages cannot replace each other', () async {
    final first = bundledSkills.first;
    const githubBody = 'External package';
    fetcher.snapshot = SkillSourceSnapshot(commit: _oldCommit, files: {
      'SKILL.md': Uint8List.fromList(utf8.encode(
          '---\nname: ${first.id}\ndescription: An external skill.\n---\n$githubBody')),
    });
    final github = await installer.installFromGitHubUrl(_url);
    expect(await installer.bundledState(first.id),
        BundledSkillInstallState.conflict);
    await expectLater(
      installer.installBundledSkill(first.id),
      throwsA(isA<SkillInstallerException>()
          .having((error) => error.sourceConflict, 'sourceConflict', isTrue)),
    );
    expect(await File(p.join(github.installedPath, 'SKILL.md')).readAsString(),
        endsWith(githubBody));

    final second = bundledSkills.last;
    final bundled = await installer.installBundledSkill(second.id);
    fetcher.snapshot = SkillSourceSnapshot(commit: _newCommit, files: {
      'SKILL.md': Uint8List.fromList(utf8.encode(
          '---\nname: ${second.id}\ndescription: An external skill.\n---\n$githubBody')),
    });
    await expectLater(
      installer.installFromGitHubUrl(_url),
      throwsA(isA<SkillInstallerException>()
          .having((error) => error.sourceConflict, 'sourceConflict', isTrue)),
    );
    expect(await File(p.join(bundled.installedPath, 'SKILL.md')).readAsBytes(),
        utf8.encode(second.contents));
  });

  test('unsupported host and unknown catalog IDs do not access storage',
      () async {
    final unavailable = SkillStorageService(
      rootDirectoryProvider: () async => throw StateError('Accessed storage'),
    );
    SkillInstallerService withSupport(bool support) => SkillInstallerService(
          storageService: unavailable,
          sourceResolver: const GitHubSkillSourceResolver(),
          fetcher: fetcher,
          supportsBundledInstallation: support,
        );
    final web = withSupport(false);
    final id = bundledSkills.first.id;
    await expectLater(
        web.bundledState(id), throwsA(isA<SkillInstallerException>()));
    await expectLater(
        web.installBundledSkill(id), throwsA(isA<SkillInstallerException>()));
    await expectLater(withSupport(true).installBundledSkill('../$id'),
        throwsA(isA<SkillInstallerException>()));
    expect(fetcher.downloads, 0);
  });
}

SkillSourceSnapshot _package({
  required String commit,
  required String instructions,
}) =>
    SkillSourceSnapshot(commit: commit, files: {
      'SKILL.md': Uint8List.fromList(utf8.encode('$_scope$instructions')),
      if (commit == _oldCommit)
        'references/old.md':
            Uint8List.fromList(utf8.encode('Original reference')),
      'assets/example.bin': Uint8List.fromList([0, 255, 128, 42]),
    });

class _FakeSkillFetcher implements SkillSourceFetcher {
  SkillSourceSnapshot snapshot =
      _package(commit: _oldCommit, instructions: 'Original');
  int downloads = 0;

  @override
  Future<SkillSourceSnapshot> fetchSkillFiles(GitHubSkillSource source) async {
    downloads++;
    return snapshot;
  }
}

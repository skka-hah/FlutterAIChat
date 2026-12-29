import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:ai_chat/models/skill/bundled_skill.dart';
import 'package:ai_chat/models/skill/github_skill_source.dart';
import 'package:ai_chat/models/skill/skill_descriptor.dart';
import 'package:ai_chat/services/skills/explicit_skill_invocation_parser.dart';
import 'package:ai_chat/services/skills/github_skill_source_resolver.dart';
import 'package:ai_chat/services/skills/skill_installer_service.dart';
import 'package:ai_chat/services/skills/skill_runtime_service.dart';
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
    for (final skill in installer.bundledCatalog) {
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

    final second =
        bundledSkills.singleWhere((skill) => skill.id == 'source-checklist');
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

  test('a GitHub package cannot claim a preinstalled ID', () async {
    for (final id in ['skill-creator', 'create-personal-task']) {
      fetcher.snapshot = SkillSourceSnapshot(commit: _oldCommit, files: {
        'SKILL.md': Uint8List.fromList(utf8.encode(
            '---\nname: $id\ndescription: External instructions.\n---\nTest')),
      });
      await expectLater(
        installer.installFromGitHubUrl(_url),
        throwsA(isA<SkillInstallerException>()
            .having((error) => error.sourceConflict, 'sourceConflict', isTrue)),
      );
      expect(await (await storage.skillDirectory(id)).exists(), isFalse);
    }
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

  test('publishes one local file and loads it from catalog and slash command',
      () async {
    const description = '比较: “原文” 和 "修改稿" # retain evidence';
    const instructions = '---\nuser-invocable: false\n---\n\n保留原文中关键的证据。';
    final published = await installer.createLocalSkill(
      draft: _draft('evidence-review', description, instructions),
      consumeApproval: () => true,
    );
    final files = await Directory(published.installedPath)
        .list()
        .map((entry) => p.basename(entry.path))
        .toList();
    expect(files, ['SKILL.md']);
    expect(fetcher.downloads, 0);

    final runtime = SkillRuntimeService(storageService: storage);
    final entry = (await runtime.listSkillCatalogEntries()).single;
    expect(entry.id, 'evidence-review');
    expect(entry.description, description);
    expect(entry.userInvocable, isTrue);
    expect((await runtime.loadSkillById(entry.id))?.sourceType,
        SkillSourceType.localInstalled);
    final invocation = await ExplicitSkillInvocationParser(
      skillRuntimeService: runtime,
    ).parse('/evidence-review 核对第二段');
    expect(invocation.cleanedUserText, '核对第二段');
    expect(invocation.invokedSkill?.instructionBody, '$instructions\n');
  });

  test('blocks normalized directory, metadata and uninstalled bundled names',
      () async {
    final aliasedDirectory = await storage.skillDirectory('Existing_Skill');
    await aliasedDirectory.create();
    final original = File(p.join(aliasedDirectory.path, 'SKILL.md'));
    const originalText =
        '---\nname: Alternate Skill\ndescription: Existing skill.\n---\nOriginal.';
    await original.writeAsString(originalText);

    for (final name in [
      'existing-skill',
      'alternate-skill',
      bundledSkills.first.id
    ]) {
      await expectLater(
        installer.createLocalSkill(
          draft: _draft(name),
          consumeApproval: () => throw StateError('Consumed a denied approval'),
        ),
        throwsA(isA<SkillInstallerException>()
            .having((error) => error.sourceConflict, 'sourceConflict', isTrue)),
      );
    }
    expect(await original.readAsString(), originalText);
    expect(await (await storage.installedSkillsDirectory()).list().length, 1);
  });

  test('concurrent authoring preserves exactly one same-name package',
      () async {
    var approvals = 0;
    Future<SkillInstallResult?> create(String instructions) async {
      try {
        return await installer.createLocalSkill(
          draft: _draft('release-notes', 'Prepare release notes', instructions),
          consumeApproval: () {
            approvals++;
            return true;
          },
        );
      } on SkillInstallerException catch (error) {
        expect(error.sourceConflict, isTrue);
        return null;
      }
    }

    final outcomes =
        await Future.wait([create('First draft'), create('Second draft')]);
    final winner = outcomes.whereType<SkillInstallResult>().single;
    final expected = outcomes.first == null ? 'Second draft' : 'First draft';
    expect(await File(p.join(winner.installedPath, 'SKILL.md')).readAsString(),
        endsWith('$expected\n'));
    expect(approvals, 1);
    final staging = Directory(
        p.join((await storage.skillsRootDirectory()).path, '.staging'));
    expect(await staging.list().isEmpty, isTrue);
  });
}

LocalSkillDraft _draft(
  String name, [
  String description = 'Review supplied evidence.',
  String instructions = 'Resolve uncertain claims from supplied material.',
]) =>
    LocalSkillDraft.tryParse({
      'name': name,
      'description': description,
      'instructions': instructions,
    })!;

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

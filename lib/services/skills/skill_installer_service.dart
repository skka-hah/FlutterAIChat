import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:path/path.dart' as p;

import '../../models/skill/bundled_skill.dart';
import '../../models/skill/github_skill_source.dart';
import '../../models/skill/skill_catalog_entry.dart';
import 'github_skill_source_resolver.dart';
import 'skill_frontmatter_parser.dart';
import 'skill_index_service.dart';
import 'skill_storage_service.dart';

abstract class SkillSourceFetcher {
  /// Fetches one immutable revision, preserving each file's original bytes.
  Future<SkillSourceSnapshot> fetchSkillFiles(GitHubSkillSource source);
}

/// Files from a single resolved GitHub revision.
class SkillSourceSnapshot {
  const SkillSourceSnapshot({required this.commit, required this.files});

  final String commit;
  final Map<String, Uint8List> files;
}

class SkillInstallPreview {
  final GitHubSkillSource source;
  final String name;
  final String description;
  final String commit;

  const SkillInstallPreview({
    required this.source,
    required this.name,
    required this.description,
    required this.commit,
  });
}

class SkillInstallResult {
  final String skillId;
  final String installedPath;

  const SkillInstallResult({
    required this.skillId,
    required this.installedPath,
  });
}

class SkillInstallerException implements Exception {
  final String message;
  final bool sourceConflict;
  final bool approvalRequired;

  const SkillInstallerException(this.message,
      {this.sourceConflict = false, this.approvalRequired = false});

  @override
  String toString() => 'SkillInstallerException: $message';
}

/// A validated draft containing the only fields model-authored skills accept.
class LocalSkillDraft {
  static const maxNameLength = 64;
  static const maxDescriptionLength = 220;
  static const maxInstructionsLength = 6000;
  static final _slug = RegExp(r'^[a-z0-9]+(?:-[a-z0-9]+)*$');
  static final _descriptionControl = RegExp(r'[\x00-\x1f\x7f\u2028\u2029]');
  static final _instructionControl = RegExp(r'[\x00-\x08\x0b-\x1f\x7f]');

  const LocalSkillDraft._(this.name, this.description, this.instructions);

  /// Stable slash-command name and package identifier.
  final String name;

  /// Single-line text shown in the local and model catalogs.
  final String description;

  /// Markdown used when the installed skill is explicitly loaded.
  final String instructions;

  /// Normalizes the complete draft or rejects fields outside its contract.
  static LocalSkillDraft? tryParse(Map<String, dynamic> arguments) {
    if (arguments.length != 3 ||
        arguments['name'] is! String ||
        arguments['description'] is! String ||
        arguments['instructions'] is! String) {
      return null;
    }
    final name = (arguments['name'] as String).trim();
    final description = (arguments['description'] as String).trim();
    final instructions =
        (arguments['instructions'] as String).replaceAll('\r\n', '\n').trim();
    if (name.length > maxNameLength ||
        !_slug.hasMatch(name) ||
        SkillInstallerService._reservedBasename.hasMatch(name) ||
        description.isEmpty ||
        description.length > maxDescriptionLength ||
        _descriptionControl.hasMatch(description) ||
        instructions.isEmpty ||
        instructions.length > maxInstructionsLength ||
        _instructionControl.hasMatch(instructions)) {
      return null;
    }
    return LocalSkillDraft._(name, description, instructions);
  }

  /// Arguments retained verbatim after normalization for user approval.
  Map<String, String> toArguments() => {
        'name': name,
        'description': description,
        'instructions': instructions,
      };
}

/// Local status of a catalog package, independent of its invocation setting.
enum BundledSkillInstallState { available, installed, conflict }

class SkillInstallerService {
  static const _sourceRecord = '.skill-source.json';
  static const _sourceConflict = SkillInstallerException(
    'A skill with this name is installed from another source.',
    sourceConflict: true,
  );
  static const _approvalRequired = SkillInstallerException(
    'The current turn did not authorize this skill publication.',
    approvalRequired: true,
  );
  static final _unsafePathCharacter = RegExp(r'[<>:"\\|?*\x00-\x1f]');
  static final _reservedBasename = RegExp(
      r'^(con|prn|aux|nul|com[1-9]|lpt[1-9])(?:\.|$)',
      caseSensitive: false);
  SkillInstallerService({
    required SkillStorageService storageService,
    required GitHubSkillSourceResolver sourceResolver,
    required SkillSourceFetcher fetcher,
    SkillFrontmatterParser frontmatterParser = const SkillFrontmatterParser(),
    bool supportsBundledInstallation = true,
    bool supportsPersonalTaskScheduling = false,
  })  : _storageService = storageService,
        _sourceResolver = sourceResolver,
        _fetcher = fetcher,
        _frontmatterParser = frontmatterParser,
        _supportsBundledInstallation = supportsBundledInstallation,
        _supportsPersonalTaskScheduling = supportsPersonalTaskScheduling;

  final SkillStorageService _storageService;
  final GitHubSkillSourceResolver _sourceResolver;
  final SkillSourceFetcher _fetcher;
  final SkillFrontmatterParser _frontmatterParser;
  final bool _supportsBundledInstallation;
  final bool _supportsPersonalTaskScheduling;

  SkillStorageService get storageService => _storageService;

  /// Catalog packages supported by this host, including preinstalled Skills.
  List<BundledSkill> get bundledCatalog => [
        if (!kIsWeb && _supportsBundledInstallation)
          for (final skill in bundledSkills)
            if (skill.id != personalTaskSkillId ||
                _supportsPersonalTaskScheduling)
              skill,
      ];

  Future<SkillInstallPreview> previewFromGitHubUrl(String input) async {
    final source = _sourceResolver.resolve(input);
    return _validate(source, await _fetcher.fetchSkillFiles(source));
  }

  SkillInstallPreview _validate(
    GitHubSkillSource source,
    SkillSourceSnapshot snapshot,
  ) {
    final skillContent = snapshot.files['SKILL.md'];
    if (skillContent == null) {
      throw const SkillInstallerException('Missing SKILL.md.');
    }
    final seen = <String>{};
    for (final relativePath in snapshot.files.keys) {
      final key = relativePath.toLowerCase();
      if (key == _sourceRecord ||
          !seen.add(key) ||
          relativePath.split('/').any((segment) =>
              segment.isEmpty ||
              segment.endsWith('.') ||
              segment.endsWith(' ') ||
              _unsafePathCharacter.hasMatch(segment) ||
              _reservedBasename.hasMatch(segment))) {
        throw const SkillInstallerException('Invalid path in skill package.');
      }
    }
    final parsed = _frontmatterParser.parse(utf8.decode(skillContent));
    if (normalizeSkillId(parsed.name).isEmpty) {
      throw const SkillInstallerException('Skill name needs a usable ID.');
    }
    if (isPreinstalledSkillId(normalizeSkillId(parsed.name))) {
      throw _sourceConflict;
    }
    return SkillInstallPreview(
      source: source,
      name: parsed.name,
      description: parsed.description,
      commit: snapshot.commit,
    );
  }

  Future<SkillInstallResult> installFromGitHubUrl(String input) async {
    final source = _sourceResolver.resolve(input);
    final snapshot = await _fetcher.fetchSkillFiles(source);
    final preview = _validate(source, snapshot);
    return _installPackage(
      skillId: normalizeSkillId(preview.name),
      files: snapshot.files,
      sourceRecord: {
        'owner': source.owner,
        'repo': source.repo,
        'ref': source.ref,
        'subdirectory': source.subdirectory,
        'commit': preview.commit,
      },
      canReplace: (directory) => _hasSameSource(directory, source),
    );
  }

  /// Publishes one local SKILL.md after consuming the active turn's approval.
  Future<SkillInstallResult> createLocalSkill({
    required LocalSkillDraft draft,
    required bool Function() consumeApproval,
  }) async {
    if (kIsWeb || !_supportsBundledInstallation) {
      throw const SkillInstallerException(
          'Local skill storage is unavailable.');
    }
    if (bundledSkills.any((skill) => skill.id == draft.name)) {
      throw _sourceConflict;
    }
    final index = SkillIndexService(
      storageService: _storageService,
      frontmatterParser: _frontmatterParser,
    );
    if ((await index.loadIndex())
        .entries
        .any((entry) => normalizeSkillId(entry.name) == draft.name)) {
      throw _sourceConflict;
    }
    final markdown = '---\n'
        'name: ${jsonEncode(draft.name)}\n'
        'description: ${jsonEncode(draft.description)}\n'
        '---\n\n'
        '${draft.instructions}\n';
    return _installPackage(
      skillId: draft.name,
      files: {'SKILL.md': Uint8List.fromList(utf8.encode(markdown))},
      canReplace: (_) => false,
      allowPublish: (installedRoot) {
        if (installedRoot.listSync(followLinks: false).any((entry) =>
            normalizeSkillId(p.basename(entry.path)) == draft.name)) {
          return false;
        }
        if (!consumeApproval()) throw _approvalRequired;
        return true;
      },
    );
  }

  /// Finds whether the bundled identity can be installed or already exists.
  Future<BundledSkillInstallState> bundledState(String id) async {
    final skill = _bundledSkill(id);
    return _stateForBundledSkill(skill);
  }

  /// Installs or updates the runtime's first-party packages before discovery.
  Future<void> ensurePreinstalledSkills() async {
    for (final skill in bundledCatalog.where((skill) => skill.preinstalled)) {
      final directory =
          await _storageService.skillDirectory(skill.id, preinstalled: true);
      if (_hasBundledSource(directory, skill.id, version: skill.version) &&
          File(p.join(directory.path, 'SKILL.md')).existsSync()) {
        continue;
      }
      await installBundledSkill(skill.id);
    }
  }

  /// Publishes a fixed catalog package offline using the normal installer.
  Future<SkillInstallResult> installBundledSkill(String id) async {
    final skill = _bundledSkill(id);
    final parsed = _frontmatterParser.parse(skill.contents);
    if (normalizeSkillId(parsed.name) != skill.id) {
      throw const SkillInstallerException('Invalid bundled skill metadata.');
    }
    if (await _stateForBundledSkill(skill) ==
        BundledSkillInstallState.conflict) {
      throw _sourceConflict;
    }
    return _installPackage(
      skillId: skill.id,
      files: {'SKILL.md': Uint8List.fromList(utf8.encode(skill.contents))},
      sourceRecord: {
        'kind': 'bundled',
        'id': skill.id,
        'version': skill.version
      },
      canReplace: (directory) => _hasBundledSource(directory, skill.id),
      preinstalled: skill.preinstalled,
    );
  }

  BundledSkill _bundledSkill(String id) {
    if (kIsWeb || !_supportsBundledInstallation) {
      throw const SkillInstallerException('Web 平台暂不支持本地 Skill 安装。');
    }
    for (final skill in bundledCatalog) {
      if (skill.id == id &&
          id.isNotEmpty &&
          normalizeSkillId(id) == id &&
          !_reservedBasename.hasMatch(id)) {
        return skill;
      }
    }
    throw const SkillInstallerException('Bundled skill is not in the catalog.');
  }

  Future<BundledSkillInstallState> _stateForBundledSkill(
      BundledSkill skill) async {
    final installed = await _storageService.installedSkillsDirectory(
        preinstalled: skill.preinstalled);
    var state = BundledSkillInstallState.available;
    // Indexing normalizes directory names. A manual alias occupies the ID too.
    for (final entry in installed.listSync(followLinks: false)) {
      final name = p.basename(entry.path);
      if (normalizeSkillId(name) != skill.id) continue;
      if (name != skill.id ||
          entry is! Directory ||
          !_hasBundledSource(entry, skill.id)) {
        return BundledSkillInstallState.conflict;
      }
      state = BundledSkillInstallState.installed;
    }
    return state;
  }

  bool _hasBundledSource(Directory directory, String id, {String? version}) {
    try {
      if (FileSystemEntity.typeSync(directory.path, followLinks: false) !=
          FileSystemEntityType.directory) {
        return false;
      }
      final recordFile = File(p.join(directory.path, _sourceRecord));
      if (FileSystemEntity.typeSync(recordFile.path, followLinks: false) !=
          FileSystemEntityType.file) {
        return false;
      }
      return switch (jsonDecode(recordFile.readAsStringSync())) {
        {
          'kind': 'bundled',
          'id': final String storedId,
          'version': final String storedVersion
        } =>
          storedId == id &&
              storedVersion.trim().isNotEmpty &&
              (version == null || version == storedVersion),
        _ => false,
      };
    } on FileSystemException {
      return false;
    } on FormatException {
      return false;
    }
  }

  Future<SkillInstallResult> _installPackage({
    required String skillId,
    required Map<String, Uint8List> files,
    required bool Function(Directory) canReplace,
    Map<String, Object?>? sourceRecord,
    bool Function(Directory)? allowPublish,
    bool preinstalled = false,
  }) async {
    final staging = await _storageService.createInstallStagingDirectory();
    try {
      for (final entry in files.entries) {
        final target = File(p.joinAll([staging.path, ...entry.key.split('/')]));
        await target.parent.create(recursive: true);
        await target.writeAsBytes(entry.value, flush: true);
      }
      if (sourceRecord != null) {
        await File(p.join(staging.path, _sourceRecord)).writeAsString(
          jsonEncode(sourceRecord),
          flush: true,
        );
      }
      final installed = await _storageService.publishInstall(
        staging: staging,
        skillId: skillId,
        canReplace: canReplace,
        allowPublish: allowPublish,
        preinstalled: preinstalled,
      );
      if (installed == null) {
        throw _sourceConflict;
      }
      return SkillInstallResult(
          skillId: skillId, installedPath: installed.path);
    } finally {
      if (await staging.exists()) {
        await staging.delete(recursive: true);
      }
    }
  }

  bool _hasSameSource(Directory installed, GitHubSkillSource source) {
    try {
      final record = jsonDecode(
        File(p.join(installed.path, _sourceRecord)).readAsStringSync(),
      );
      return record is Map &&
          (record['owner'] as String?)?.toLowerCase() ==
              source.owner.toLowerCase() &&
          (record['repo'] as String?)?.toLowerCase() ==
              source.repo.toLowerCase() &&
          record['subdirectory'] == source.subdirectory;
    } on FileSystemException {
      return false;
    } on FormatException {
      return false;
    } on TypeError {
      return false;
    }
  }
}

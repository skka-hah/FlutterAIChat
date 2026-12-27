import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;

import '../../models/skill/github_skill_source.dart';
import 'github_skill_source_resolver.dart';
import 'skill_frontmatter_parser.dart';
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

  const SkillInstallerException(this.message, {this.sourceConflict = false});

  @override
  String toString() => 'SkillInstallerException: $message';
}

class SkillInstallerService {
  static const _sourceRecord = '.skill-source.json';
  static final _unsafePathCharacter = RegExp(r'[<>:"\\|?*\x00-\x1f]');
  static final _reservedBasename = RegExp(
      r'^(con|prn|aux|nul|com[1-9]|lpt[1-9])(?:\.|$)',
      caseSensitive: false);
  SkillInstallerService({
    required SkillStorageService storageService,
    required GitHubSkillSourceResolver sourceResolver,
    required SkillSourceFetcher fetcher,
    SkillFrontmatterParser frontmatterParser = const SkillFrontmatterParser(),
  })  : _storageService = storageService,
        _sourceResolver = sourceResolver,
        _fetcher = fetcher,
        _frontmatterParser = frontmatterParser;

  final SkillStorageService _storageService;
  final GitHubSkillSourceResolver _sourceResolver;
  final SkillSourceFetcher _fetcher;
  final SkillFrontmatterParser _frontmatterParser;

  SkillStorageService get storageService => _storageService;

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
    if (_normalizeSkillId(parsed.name).isEmpty) {
      throw const SkillInstallerException('Skill name needs a usable ID.');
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
    final skillId = _normalizeSkillId(preview.name);
    final staging = await _storageService.createInstallStagingDirectory();
    try {
      for (final entry in snapshot.files.entries) {
        final target = File(p.joinAll([staging.path, ...entry.key.split('/')]));
        await target.parent.create(recursive: true);
        await target.writeAsBytes(entry.value, flush: true);
      }
      await File(p.join(staging.path, _sourceRecord)).writeAsString(
        jsonEncode({
          'owner': source.owner,
          'repo': source.repo,
          'ref': source.ref,
          'subdirectory': source.subdirectory,
          'commit': preview.commit,
        }),
        flush: true,
      );
      final installed = await _storageService.publishInstall(
        staging: staging,
        skillId: skillId,
        canReplace: (directory) => _hasSameSource(directory, source),
      );
      if (installed == null) {
        throw const SkillInstallerException(
          'A skill with this name is installed from another source.',
          sourceConflict: true,
        );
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

  String _normalizeSkillId(String value) {
    final lower = value.trim().toLowerCase();
    final normalized = lower.replaceAll(RegExp(r'[^a-z0-9]+'), '-');
    return normalized
        .replaceAll(RegExp(r'-+'), '-')
        .replaceAll(RegExp(r'^-|-$'), '');
  }
}

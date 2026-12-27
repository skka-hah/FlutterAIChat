import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import '../../models/skill/github_skill_source.dart';
import 'skill_installer_service.dart';

/// Resolves GitHub refs once and downloads a bounded set of regular files.
class GitHubSkillFetcher implements SkillSourceFetcher {
  GitHubSkillFetcher({http.Client? client}) : _client = client ?? http.Client();

  static const _maxFiles = 256;
  static const _maxFileBytes = 8 * 1024 * 1024;
  static const _maxPackageBytes = 24 * 1024 * 1024;
  static const _maxMetadataBytes = 4 * 1024 * 1024;
  static const _timeout = Duration(seconds: 20);
  static final _gitObjectId = RegExp(r'^[a-f0-9]{40}$');

  final http.Client _client;

  @override
  Future<SkillSourceSnapshot> fetchSkillFiles(GitHubSkillSource source) async {
    final commits = await _json(_repoUri(source, [
      'commits'
    ], {
      'per_page': '1',
      if (source.ref != null) 'sha': source.ref!,
    }));
    if (commits is! List || commits.isEmpty) {
      throw const SkillInstallerException(
          'GitHub revision could not be resolved.');
    }
    final revision = commits.first;
    final commit = _objectId(revision['sha']);
    var treeId = _objectId(revision['commit']['tree']['sha']);
    final folder = source.subdirectory?.split('/') ?? const <String>[];
    for (final segment in folder) {
      final entries = await _tree(source, treeId);
      final directory = entries
          .where((entry) => entry['path'] == segment && entry['type'] == 'tree')
          .firstOrNull;
      if (directory == null) {
        throw const SkillInstallerException('Skill directory was not found.');
      }
      treeId = _objectId(directory['sha']);
    }
    final entries = (await _tree(source, treeId, recursive: true))
        .where((entry) => entry['type'] != 'tree')
        .toList(growable: false);
    if (!entries.any((entry) => entry['path'] == 'SKILL.md')) {
      throw const SkillInstallerException('Missing SKILL.md.');
    }
    if (entries.length > _maxFiles) {
      throw const SkillInstallerException(
          'Skill package contains too many files.');
    }
    var packageBytes = 0;
    for (final entry in entries) {
      final mode = entry['mode'];
      final fileSize = entry['size'];
      if (entry['type'] != 'blob' ||
          (mode != '100644' && mode != '100755') ||
          entry['path'] is! String ||
          fileSize is! int ||
          fileSize < 0) {
        throw const SkillInstallerException(
            'Skill packages may contain only regular files.');
      }
      packageBytes += fileSize;
      if (fileSize > _maxFileBytes || packageBytes > _maxPackageBytes) {
        throw const SkillInstallerException(
            'Skill package exceeds the download size limit.');
      }
    }
    final files = <String, Uint8List>{};
    for (final entry in entries) {
      final path = entry['path'] as String;
      final segments = path.split('/');
      if (segments.any((part) => part.isEmpty || part == '.' || part == '..')) {
        throw const SkillInstallerException(
            'Invalid path in GitHub skill package.');
      }
      final size = entry['size'] as int;
      final bytes = await _read(
          Uri(
            scheme: 'https',
            host: 'raw.githubusercontent.com',
            pathSegments: [
              source.owner,
              source.repo,
              commit,
              ...folder,
              ...segments
            ],
          ),
          maxBytes: size);
      if (bytes.length != size || files.containsKey(path)) {
        throw const SkillInstallerException(
            'Inconsistent file in GitHub skill package.');
      }
      files[path] = bytes;
    }
    return SkillSourceSnapshot(commit: commit, files: files);
  }

  Future<List<Map<String, dynamic>>> _tree(
    GitHubSkillSource source,
    String treeId, {
    bool recursive = false,
  }) async {
    final result = await _json(_repoUri(
      source,
      ['git', 'trees', treeId],
      recursive ? {'recursive': '1'} : null,
    ));
    if (result is! Map ||
        result['truncated'] != false ||
        result['tree'] is! List) {
      throw const SkillInstallerException('Incomplete GitHub skill directory.');
    }
    return (result['tree'] as List).cast<Map<String, dynamic>>();
  }

  String _objectId(Object? candidate) {
    if (candidate is! String || !_gitObjectId.hasMatch(candidate)) {
      throw const SkillInstallerException('Invalid GitHub revision metadata.');
    }
    return candidate;
  }

  Uri _repoUri(
    GitHubSkillSource source,
    List<String> path, [
    Map<String, String>? query,
  ]) =>
      Uri(
        scheme: 'https',
        host: 'api.github.com',
        pathSegments: ['repos', source.owner, source.repo, ...path],
        queryParameters: query,
      );

  Future<Object?> _json(Uri uri) async => jsonDecode(utf8.decode(
        await _read(uri, maxBytes: _maxMetadataBytes),
      ));

  Future<Uint8List> _read(Uri uri, {required int maxBytes}) async {
    final request = http.Request('GET', uri)..followRedirects = false;
    if (uri.host == 'api.github.com') {
      request.headers['Accept'] = 'application/vnd.github+json';
    }
    final response = await _client.send(request).timeout(_timeout);
    if (response.statusCode != 200) {
      await response.stream.listen(null).cancel();
      throw SkillInstallerException(
          'GitHub download failed (${response.statusCode}).');
    }
    final bytes = BytesBuilder(copy: false);
    await for (final chunk in response.stream.timeout(_timeout)) {
      if (bytes.length + chunk.length > maxBytes) {
        throw const SkillInstallerException(
            'GitHub response exceeded its expected size.');
      }
      bytes.add(chunk);
    }
    return bytes.takeBytes();
  }
}

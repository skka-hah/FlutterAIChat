import 'dart:convert';

import 'package:ai_chat/models/skill/github_skill_source.dart';
import 'package:ai_chat/services/skills/github_skill_fetcher.dart';
import 'package:ai_chat/services/skills/skill_installer_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

const _commit = '1111111111111111111111111111111111111111';
const _rootTree = '2222222222222222222222222222222222222222';
const _skillTree = '3333333333333333333333333333333333333333';
const _source = GitHubSkillSource(
    owner: 'example', repo: 'skills', ref: 'main', subdirectory: 'sample');

void main() {
  test('resolves the branch once and reads all files from that commit',
      () async {
    final requests = <Uri>[];
    final client = MockClient((request) async {
      requests.add(request.url);
      return _fixture(request.url);
    });

    final snapshot =
        await GitHubSkillFetcher(client: client).fetchSkillFiles(_source);

    expect(snapshot.commit, _commit);
    expect(snapshot.files['assets/example.bin'], [0, 128, 255]);
    expect(requests.map((url) => url.pathSegments), [
      ['repos', 'example', 'skills', 'commits'],
      ['repos', 'example', 'skills', 'git', 'trees', _rootTree],
      ['repos', 'example', 'skills', 'git', 'trees', _skillTree],
      ['example', 'skills', _commit, 'sample', 'SKILL.md'],
      ['example', 'skills', _commit, 'sample', 'assets', 'example.bin'],
    ]);
    expect(requests.first.queryParameters['sha'], 'main');
  });

  test('rejects unexpected extra bytes from a file response', () async {
    final client = MockClient((request) async {
      if (request.url.path.endsWith('.bin')) {
        return http.Response.bytes([0, 128, 255, 0], 200);
      }
      return _fixture(request.url);
    });
    await expectLater(
        GitHubSkillFetcher(client: client).fetchSkillFiles(_source),
        throwsA(isA<SkillInstallerException>()));
  });
}

http.Response _fixture(Uri url) {
  if (url.host == 'raw.githubusercontent.com') {
    return http.Response.bytes(
      url.path.endsWith('SKILL.md') ? utf8.encode('entry') : [0, 128, 255],
      200,
    );
  }
  final Object value = switch (url.pathSegments.last) {
    'commits' => [
        {
          'sha': _commit,
          'commit': {
            'tree': {'sha': _rootTree}
          },
        },
      ],
    _rootTree => {
        'truncated': false,
        'tree': [
          {'type': 'tree', 'path': 'sample', 'sha': _skillTree}
        ],
      },
    _skillTree => {
        'truncated': false,
        'tree': [
          {'type': 'blob', 'mode': '100644', 'path': 'SKILL.md', 'size': 5},
          {
            'type': 'blob',
            'mode': '100644',
            'path': 'assets/example.bin',
            'size': 3
          },
        ],
      },
    _ => throw StateError('Unexpected fixture request'),
  };
  return http.Response(jsonEncode(value), 200);
}

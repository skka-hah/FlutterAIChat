import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:markdown/markdown.dart' as md;
import 'package:path/path.dart' as path;
import 'package:yaml/yaml.dart';

/// Deterministic health checks for the repository's developer harness
/// (`AGENTS.md` and `.agents/skills/`).
///
/// Enforces the meta-constraints documented in `AGENTS.md`:
/// - `AGENTS.md` stays within a strict byte budget to prevent silent truncation.
/// - Every project skill follows the Agent Skills frontmatter contract and size
///   ratchet, and is routed from `AGENTS.md`.
/// - Concrete repository paths cited in `AGENTS.md` (standalone or inside
///   commands) resolve on disk.
void main() {
  const agentsMaxBytes = 16 * 1024;
  const defaultSkillMaxBytes = 12 * 1024;
  // Legacy oversized skills are ratcheted: shrink over time, never grow.
  const skillByteRatchet = <String, int>{
    'flutter-ui-design': 19 * 1024,
  };

  test('AGENTS.md stays within the 16 KiB instruction budget', () {
    final file = File('AGENTS.md');
    expect(file.existsSync(), isTrue, reason: 'AGENTS.md must exist at repo root');
    final bytes = utf8.encode(file.readAsStringSync()).length;
    expect(
      bytes,
      lessThanOrEqualTo(agentsMaxBytes),
      reason: 'AGENTS.md is $bytes bytes (limit $agentsMaxBytes). '
          'Sink enforceable rules into code/tests or move module details '
          'to docs/architecture/ or .agents/skills/.',
    );
  });

  test('project skills satisfy frontmatter contract, size ratchet, and AGENTS.md routing',
      () {
    final skillsRoot = Directory('.agents/skills');
    expect(skillsRoot.existsSync(), isTrue);

    final agentsContent = File('AGENTS.md').readAsStringSync();
    final skillDirs = skillsRoot
        .listSync(followLinks: false)
        .whereType<Directory>()
        .toList()
      ..sort((a, b) => a.path.compareTo(b.path));
    expect(skillDirs, isNotEmpty);

    final failures = <String>[];
    for (final dir in skillDirs) {
      final dirName = path.basename(dir.path);
      final skillFile = File(path.join(dir.path, 'SKILL.md'));
      final relativeSkillPath = '.agents/skills/$dirName/SKILL.md';

      if (!skillFile.existsSync()) {
        failures.add('$dirName: missing SKILL.md');
        continue;
      }

      failures.addAll(
        _validateSkillDocument(
          dirName: dirName,
          relativeSkillPath: relativeSkillPath,
          content: skillFile.readAsStringSync(),
          maxBytes: skillByteRatchet[dirName] ?? defaultSkillMaxBytes,
          agentsContent: agentsContent,
        ),
      );
    }

    expect(failures, isEmpty, reason: failures.join('\n'));
  });

  test('repository paths cited in AGENTS.md resolve on disk', () {
    final content = File('AGENTS.md').readAsStringSync();
    final candidates = _extractCitedRepoPaths(content);
    expect(candidates, isNotEmpty);

    final missing = <String>[
      for (final candidate in candidates)
        if (FileSystemEntity.typeSync(candidate) ==
            FileSystemEntityType.notFound)
          'AGENTS.md cites missing path: $candidate',
    ];

    expect(missing, isEmpty, reason: missing.join('\n'));
  });

  test('validators detect missing frontmatter, name mismatch, bloat, orphan skills, and dead command paths',
      () {
    final skillFailures = _validateSkillDocument(
      dirName: 'demo-skill',
      relativeSkillPath: '.agents/skills/demo-skill/SKILL.md',
      content: '---\nname: wrong-name\ndescription: ""\n---\n${'a' * 200}',
      maxBytes: 128,
      agentsContent: '# AGENTS.md\n',
    );
    expect(
      skillFailures,
      containsAll(<Matcher>[
        contains('bytes (limit 128)'),
        contains('must match directory "demo-skill"'),
        contains('missing non-empty description'),
        contains('orphan skill'),
      ]),
    );

    final cited = _extractCitedRepoPaths('''
Run `bash scripts/does_not_exist.sh "\$ARG"` and check `lib/services/turn_harness.dart`.
Ignore `config/local_defaults.json`, `docs/architecture/*.md`, and `files/logs/app.log`.

```bash
python3 -B scripts/ci/test_health_report.py --check-baseline scripts/ci/test_health_baseline.json
```
''');
    expect(
      cited,
      equals(<String>{
        'scripts/does_not_exist.sh',
        'lib/services/turn_harness.dart',
        'scripts/ci/test_health_report.py',
        'scripts/ci/test_health_baseline.json',
      }),
    );
  });
}

const _trackedPrefixes = <String>[
  'lib/',
  'test/',
  'integration_test/',
  'scripts/',
  'tool/',
  'docs/',
  'assets/',
  'packages/',
  'android/',
  'ios/',
  '.agents/',
];

const _exactTrackedFiles = <String>{
  '.fvmrc',
  'README.md',
};

List<String> _validateSkillDocument({
  required String dirName,
  required String relativeSkillPath,
  required String content,
  required int maxBytes,
  required String agentsContent,
}) {
  final failures = <String>[];
  final bytes = utf8.encode(content).length;
  if (bytes > maxBytes) {
    failures.add(
      '$relativeSkillPath is $bytes bytes (limit $maxBytes); '
      'move detailed guidance into references/ or sink checks into code.',
    );
  }

  final namePattern = RegExp(r'^[a-z0-9-]+$');
  final frontmatter = _parseFrontmatter(content);
  if (frontmatter == null) {
    failures.add('$relativeSkillPath: missing valid YAML frontmatter');
  } else {
    final name = frontmatter['name'];
    final description = frontmatter['description'];
    if (name is! String || name.trim().isEmpty) {
      failures.add('$relativeSkillPath: frontmatter missing non-empty name');
    } else if (name != dirName || !namePattern.hasMatch(name)) {
      failures.add(
        '$relativeSkillPath: frontmatter name "$name" must match directory "$dirName"',
      );
    }
    if (description is! String || description.trim().isEmpty) {
      failures.add(
        '$relativeSkillPath: frontmatter missing non-empty description',
      );
    }
  }

  if (!agentsContent.contains(relativeSkillPath)) {
    failures.add(
      '$relativeSkillPath is not indexed in AGENTS.md (orphan skill)',
    );
  }
  return failures;
}

Map<Object?, Object?>? _parseFrontmatter(String content) {
  final normalized = content.replaceAll('\r\n', '\n');
  if (!normalized.startsWith('---\n')) return null;
  final endIndex = normalized.indexOf('\n---\n', 4);
  if (endIndex < 0) return null;
  final yamlText = normalized.substring(4, endIndex);
  try {
    final parsed = loadYaml(yamlText);
    if (parsed is YamlMap) {
      return Map<Object?, Object?>.from(parsed);
    }
  } on YamlException {
    return null;
  }
  return null;
}

Set<String> _extractCitedRepoPaths(String markdownContent) {
  final document = md.Document(extensionSet: md.ExtensionSet.gitHubFlavored);
  final codeSnippets = <String>[];
  _collectCodeText(document.parse(markdownContent), out: codeSnippets);

  final paths = <String>{};
  for (final snippet in codeSnippets) {
    for (final rawToken in snippet.split(RegExp(r'\s+'))) {
      final candidate = _normalizeRepoPathToken(rawToken);
      if (candidate != null) {
        paths.add(candidate);
      }
    }
  }
  return paths;
}

void _collectCodeText(List<md.Node> nodes, {required List<String> out}) {
  for (final node in nodes) {
    if (node is! md.Element) continue;
    if (node.tag == 'code') {
      out.add(node.textContent);
      continue;
    }
    if (node.children != null) {
      _collectCodeText(node.children!, out: out);
    }
  }
}

String? _normalizeRepoPathToken(String raw) {
  final token = raw.replaceAll(RegExp(r'''^["'`,(]+|["'`,).;:]+$'''), '');
  if (token.isEmpty) return null;
  if (token.contains('*') ||
      token.contains('<') ||
      token.contains('>') ||
      token.contains(r'$') ||
      token.contains('|') ||
      token.contains('#')) {
    return null;
  }
  if (_exactTrackedFiles.contains(token)) return token;
  if (!_trackedPrefixes.any(token.startsWith)) return null;
  final stripped =
      token.endsWith('/') ? token.substring(0, token.length - 1) : token;
  return path.normalize(stripped);
}

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:markdown/markdown.dart' as md;
import 'package:yaml/yaml.dart';

// Follow actual Markdown destinations, including the links between references.
class _Links implements md.NodeVisitor {
  final links = <String>[];

  @override
  bool visitElementBefore(md.Element element) {
    if (element.tag == 'a') links.add(element.attributes['href']!);
    return true;
  }

  @override
  void visitElementAfter(md.Element element) {}

  @override
  void visitText(md.Text text) {}
}

List<File> _linkedFiles(File source) {
  final visitor = _Links();
  for (final node in md.Document().parseLines(source.readAsLinesSync())) {
    node.accept(visitor);
  }
  return [
    for (final link in visitor.links.map(Uri.parse))
      if (!link.hasScheme && link.path.isNotEmpty)
        File.fromUri(source.absolute.uri.resolve(link.path)),
  ];
}

void main() {
  final skill = Directory('.agents/skills/flutter-ui-design');
  final entry = File('${skill.path}/SKILL.md');

  test('project instructions discover an implicitly invocable Flutter UI skill',
      () {
    final links = _linkedFiles(File('AGENTS.md')).map((file) => file.path);
    expect(links, contains(entry.absolute.path));
    final metadata = loadYaml(entry.readAsStringSync().split('---')[1]);
    expect(metadata['name'],
        skill.uri.pathSegments.where((s) => s.isNotEmpty).last);
    expect(metadata['description'], isNotEmpty);
    final config = loadYaml(
      File('${skill.path}/agents/openai.yaml').readAsStringSync(),
    );
    expect(config['policy']['allow_implicit_invocation'], isTrue);
  });

  test('all UI guidance is reachable and local skill links resolve', () {
    final seen = <String>{};
    final pending = [entry.absolute];
    while (pending.isNotEmpty) {
      final source = pending.removeLast();
      if (!seen.add(source.path)) continue;
      for (final file in _linkedFiles(source)) {
        expect(file.existsSync(), isTrue,
            reason: '${source.path} -> ${file.path}');
        if (file.path.startsWith(skill.absolute.uri.toFilePath()) &&
            file.path.endsWith('.md')) {
          pending.add(file);
        }
      }
    }
    final references = Directory('${skill.path}/references')
        .listSync(recursive: true)
        .whereType<File>()
        .where((file) => file.path.endsWith('.md'))
        .map((file) => file.absolute.path);
    expect(references, isNotEmpty);
    expect(seen, containsAll(references));
  });
}

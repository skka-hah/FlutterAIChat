import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:markdown/markdown.dart' as md;
import 'package:path/path.dart' as path;

// Parse Markdown so that examples inside inline code and fences stay inert.
Iterable<md.Element> _elements(List<md.Node> nodes) sync* {
  for (final element in nodes.whereType<md.Element>()) {
    yield element;
    if (element.children != null) yield* _elements(element.children!);
  }
}

Iterable<File> _documents() sync* {
  yield File('README.md');
  yield File('README.en.md');
  yield File('AGENTS.md');
  yield File('tool/ios_asr_lab/README.md');
  for (final folder in ['docs', '.agents/skills']) {
    yield* Directory(folder)
        .listSync(recursive: true, followLinks: false)
        .whereType<File>()
        .where((file) => file.path.endsWith('.md'));
  }
}

void main() {
  test('documentation links resolve and current architecture pages are indexed',
      () {
    final heading = RegExp(r'^h[1-6]$');
    final punctuation = RegExp(r'[^\p{L}\p{N}_ -]', unicode: true);
    final anchors = <String>{};
    final links = <String, Set<String>>{};
    final missing = <String>[];
    final overview =
        path.normalize('docs/architecture/project-architecture-overview.md');
    for (final file in _documents()) {
      final source = path.normalize(file.path);
      final document =
          md.Document(extensionSet: md.ExtensionSet.gitHubFlavored);
      final targets = links[source] = {};
      for (final element
          in _elements(document.parse(file.readAsStringSync()))) {
        if (heading.hasMatch(element.tag)) {
          // Keep Chinese letters in section links.
          final slug = element.textContent
              .trim()
              .toLowerCase()
              .replaceAll(punctuation, '')
              .replaceAll(' ', '-');
          anchors.add('$source#$slug');
        }
        final href = element.attributes['href'] ?? element.attributes['src'];
        if (href == null) continue;
        final uri = Uri.parse(href);
        if (uri.hasScheme || uri.hasAuthority) continue;
        final target = uri.path.isEmpty
            ? source
            : path.normalize(
                path.join(file.parent.path, Uri.decodeComponent(uri.path)),
              );
        if (path.isAbsolute(target) || path.split(target).first == '..') {
          missing.add('$source links outside the repository');
          continue;
        }
        if (FileSystemEntity.typeSync(target) ==
            FileSystemEntityType.notFound) {
          missing.add('$source -> $href');
        } else if (target.endsWith('.md') && uri.fragment.isNotEmpty) {
          targets.add('$target#${Uri.decodeComponent(uri.fragment)}');
        }
        targets.add(target);
      }
    }
    for (final MapEntry(key: source, value: targets) in links.entries) {
      for (final target in targets.where((link) => link.contains('#'))) {
        if (!anchors.contains(target)) missing.add('$source -> $target');
      }
      if (path.dirname(source) == path.dirname(overview) &&
          source != overview &&
          path.basename(source) != 'AGENTS.md' &&
          !links[overview]!.contains(source)) {
        missing.add('$overview -> $source');
      }
    }
    expect(missing, isEmpty, reason: missing.join('\n'));
  });
}

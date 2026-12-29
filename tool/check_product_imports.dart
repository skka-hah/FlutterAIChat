import 'dart:io';

import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:path/path.dart' as path;

/// Checks every reachable project source, including inactive platform branches.
int checkStandardImports(Directory root, {String entry = 'lib/main.dart'}) {
  final base = root.resolveSymbolicLinksSync();
  final visited = <String>{};
  final stack = <String>[];

  Never reject(String reason) =>
      throw StateError('$reason (import chain: ${stack.join(" -> ")})');

  void visit(String source) {
    final file = File(source);
    if (!file.existsSync())
      reject('Missing ${path.relative(source, from: base)}');
    final canonical = file.resolveSymbolicLinksSync();
    if (!visited.add(canonical)) return;
    final relative = path.relative(canonical, from: base);
    stack.add(relative);
    if (!path.isWithin(base, canonical) ||
        relative == 'lib/main_labs.dart' ||
        path.isWithin(path.join(base, 'lib', 'labs'), canonical)) {
      reject('Standard reached an out-of-scope library');
    }
    final result = parseString(
        content: file.readAsStringSync(),
        path: canonical,
        throwIfDiagnostics: false);
    if (result.errors.isNotEmpty) reject('Cannot parse source');
    for (final directive
        in result.unit.directives.whereType<UriBasedDirective>()) {
      final targets = [
        directive.uri,
        if (directive is NamespaceDirective)
          for (final option in directive.configurations) option.uri,
      ];
      for (final literal in targets) {
        final uri = Uri.tryParse(literal.stringValue ?? '');
        if (uri == null || uri.path.isEmpty) reject('Invalid URI');
        if (uri.scheme == 'dart') continue;
        if (uri.scheme == 'package') {
          if (uri.pathSegments.first != 'ai_chat') continue;
          visit(path.joinAll([base, 'lib', ...uri.pathSegments.skip(1)]));
        } else if (!uri.hasScheme && !uri.hasAuthority) {
          visit(File.fromUri(File(canonical).uri.resolveUri(uri)).path);
        } else {
          reject('Unexpected URI scheme');
        }
      }
    }
    stack.removeLast();
  }

  visit(path.join(base, entry));
  return visited.length;
}

void main() {
  final count = checkStandardImports(Directory.current);
  stdout.writeln('Standard dependency graph checked ($count Dart files).');
}

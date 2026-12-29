import 'dart:io';

import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as path;

void main() {
  test('production planning uses the shared Agent entry points', () {
    final sources = Directory('lib')
        .listSync(recursive: true, followLinks: false)
        .whereType<File>()
        .where((file) => file.path.endsWith('.dart'))
        .toList()
      ..sort((a, b) => a.path.compareTo(b.path));
    expect(sources, isNotEmpty);
    final violations = <String>[
      for (final file in sources)
        ..._violations(
          path.posix.joinAll(path.split(file.path)),
          file.readAsStringSync(),
        ),
    ];
    expect(
      violations,
      isEmpty,
      reason: 'Use TurnHarness for local Agent tasks. See AGENTS.md.\n'
          '${violations.join('\n')}',
    );
  });

  test('detects direct planning and a model method tear-off in a feature', () {
    const feature = 'lib/services/headless_recommendation.dart';
    final violations = _violations(feature, '''
/// [AgentPlannerService.planNextDecision] is a documentation reference.
class LegacyPlanner {
  void planNextDecision() {}
}
Future<void> recommend(AgentPlannerService planner, BaseLLM llm) async {
  const label = 'planTurnDecision';
  await planner.planNextDecision();
  final request = llm.planTurnDecision;
  await request();
}
''');
    expect(violations, [
      '$feature:7:17 references planNextDecision',
      '$feature:8:23 references planTurnDecision',
    ]);
  });

  test('the auxiliary memory entry can request a decision with no tools', () {
    const memory = 'lib/providers/memory_providers.dart';
    const source = '''
void createMemorySession(BaseLLM llm) {
  llm.planTurnDecision(currentTurnRunning: false, availableTools: const []);
}
''';
    expect(_violations(memory, source), isEmpty);
    expect(
      _violations(memory, source.replaceFirst('const []', '[search]')),
      ['$memory:2:7 references planTurnDecision'],
    );
    expect(
      _violations(
          memory, source.replaceFirst('createMemorySession', 'runTask')),
      ['$memory:2:7 references planTurnDecision'],
    );
  });
}

// Guard the two planning API names, including references through dynamic
// receivers. This source check does not infer which HTTP requests run a model.
List<String> _violations(String path, String source) {
  if (!source.contains('planNextDecision') &&
      !source.contains('planTurnDecision')) {
    return const [];
  }
  final parsed = parseString(content: source, path: path);
  final visitor = _PlanningBoundary(path);
  parsed.unit.accept(visitor);
  return visitor.violations.map((reference) {
    final location = parsed.lineInfo.getLocation(reference.offset);
    return '$path:${location.lineNumber}:${location.columnNumber} '
        'references ${reference.name}';
  }).toList();
}

class _PlanningBoundary extends RecursiveAstVisitor<void> {
  _PlanningBoundary(this.path);

  final String path;
  final violations = <SimpleIdentifier>[];

  @override
  void visitComment(Comment node) {}

  @override
  void visitSimpleIdentifier(SimpleIdentifier node) {
    final name = node.name;
    if (name != 'planNextDecision' && name != 'planTurnDecision') return;
    if (node.inDeclarationContext() || !node.inGetterContext()) return;
    final owner = node.thisOrAncestorOfType<ClassDeclaration>()?.name.lexeme;
    final parent = node.parent;
    final allowed = parent is MethodInvocation &&
        parent.methodName == node &&
        (name == 'planNextDecision'
            ? path == 'lib/services/turn_harness.dart' && owner == 'TurnHarness'
            : (path == 'lib/services/agent_planner_service.dart' &&
                    owner == 'AgentPlannerService') ||
                _isMemoryRequest(parent));
    if (!allowed) violations.add(node);
  }

  bool _isMemoryRequest(MethodInvocation call) {
    if (path != 'lib/providers/memory_providers.dart' ||
        call.thisOrAncestorOfType<FunctionDeclaration>()?.name.lexeme !=
            'createMemorySession') {
      return false;
    }
    final arguments = {
      for (final argument
          in call.argumentList.arguments.whereType<NamedExpression>())
        argument.name.label.name: argument.expression,
    };
    return switch (arguments) {
      {
        'currentTurnRunning': BooleanLiteral(value: false),
        'availableTools': ListLiteral(elements: final tools),
      } =>
        tools.isEmpty,
      _ => false,
    };
  }
}

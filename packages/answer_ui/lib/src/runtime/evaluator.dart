import 'dart:math' as math;

import '../language/ast.dart';
import '../registry/component_spec.dart';

/// Safety limits preventing runaway evaluation on untrusted model output.
class UiEvalLimits {
  const UiEvalLimits({
    this.maxNodes = 120,
    this.maxComponentDepth = 10,
    this.maxExprDepth = 32,
    this.maxEvalSteps = 4000,
    this.maxLoopItems = 48,
  });

  final int maxNodes;
  final int maxComponentDepth;
  final int maxExprDepth;
  final int maxEvalSteps;
  final int maxLoopItems;
}

class UiRuntimeDiagnostic {
  const UiRuntimeDiagnostic({
    required this.line,
    required this.message,
  });

  final int line;
  final String message;

  @override
  String toString() => 'Runtime(line $line): $message';
}

/// Evaluated action descriptor ready for execution when user taps a control.
class UiResolvedAction {
  const UiResolvedAction({
    required this.name,
    required this.positionalArgs,
    required this.namedArgs,
  });

  final String name;
  final List<Object?> positionalArgs;
  final Map<String, Object?> namedArgs;
}

/// State binding reference passed into interactive controls (e.g. `Slider($days, ...)`).
class UiStateBinding {
  const UiStateBinding(this.name);

  /// State key without leading `$`.
  final String name;
}

/// Evaluated visual tree node.
sealed class UiResolvedNode {
  const UiResolvedNode({required this.path});

  /// Stable structural path used to preserve local widget state across stream updates.
  final String path;
}

final class UiResolvedElement extends UiResolvedNode {
  const UiResolvedElement({
    required super.path,
    required this.spec,
    required this.props,
    this.children = const <UiResolvedNode>[],
  });

  final UiComponentSpec spec;
  final Map<String, Object?> props;
  final List<UiResolvedNode> children;

  String get typeName => spec.name;
}

/// Placeholder for a forward reference whose definition has not streamed in yet.
final class UiResolvedPending extends UiResolvedNode {
  const UiResolvedPending({required super.path, required this.symbol});
  final String symbol;
}

/// Graceful per-node fallback when a single component has unrecoverable props.
final class UiResolvedFallback extends UiResolvedNode {
  const UiResolvedFallback({required super.path, required this.text});
  final String text;
}

class UiResolvedTree {
  const UiResolvedTree({
    required this.root,
    required this.diagnostics,
    required this.streaming,
    required this.hasPendingNodes,
    required this.nodeCount,
  });

  final UiResolvedNode? root;
  final List<UiRuntimeDiagnostic> diagnostics;
  final bool streaming;
  final bool hasPendingNodes;
  final int nodeCount;

  bool get isValid => root != null;
}

/// Pure, bounded evaluator turning a [UiProgram] + live `$state` into a [UiResolvedTree].
class UiEvaluator {
  const UiEvaluator({
    required this.catalog,
    this.limits = const UiEvalLimits(),
  });

  final UiComponentCatalog catalog;
  final UiEvalLimits limits;

  /// Evaluates declared `$state = defaultExpr` entries to seed initial state.
  /// Also infers safe fallback defaults for controls bound to undeclared `$var`s
  /// (e.g. `Segmented($scene, ...)` when a model forgets `$scene = ...`).
  Map<String, Object?> evaluateInitialStates(UiProgram program) {
    final result = <String, Object?>{};
    final ctx = _EvalContext(
      program: program,
      catalog: catalog,
      limits: limits,
      state: result,
      streaming: false,
    );
    for (final entry in program.stateDecls.entries) {
      final value = ctx.evalExpr(
        entry.value.initialValue,
        const <String, Object?>{},
        'state:${entry.key}',
        componentDepth: 0,
        exprDepth: 0,
      );
      if (value is! UiResolvedNode) {
        result[entry.key] = value;
      }
    }

    // Infer defaults for interactive controls whose $state was omitted.
    void inferFromExpr(UiExpr expr) {
      switch (expr) {
        case UiCallExpr(:final callee, :final args):
          if (args.isNotEmpty) {
            final spec = catalog.lookup(callee);
            UiExpr? stateExpr;
            for (final a in args) {
              if (a.name == 'state') {
                stateExpr = a.value;
                break;
              }
            }
            if (stateExpr == null && spec != null) {
              final stateIdx =
                  spec.props.indexWhere((p) => p.name == 'state');
              if (stateIdx >= 0) {
                var posIdx = 0;
                for (final a in args) {
                  if (a.name == null) {
                    if (posIdx == stateIdx) {
                      stateExpr = a.value;
                      break;
                    }
                    posIdx++;
                  }
                }
              }
            }
            if (stateExpr is UiStateRefExpr) {
              final name = stateExpr.name;
              if (!result.containsKey(name)) {
                final inferred = _inferControlDefault(callee, args, ctx);
                if (inferred != null) result[name] = inferred;
              }
            }
          }
          for (final arg in args) {
            inferFromExpr(arg.value);
          }
        case UiListExpr(:final items):
          items.forEach(inferFromExpr);
        case UiMapExpr(:final entries):
          entries.values.forEach(inferFromExpr);
        case UiEachExpr(:final template):
          inferFromExpr(template);
        case UiTernaryExpr(:final whenTrue, :final whenFalse):
          inferFromExpr(whenTrue);
          inferFromExpr(whenFalse);
        default:
          break;
      }
    }

    for (final binding in program.bindings.values) {
      inferFromExpr(binding.expression);
    }
    return result;
  }

  Object? _inferControlDefault(
    String callee,
    List<UiCallArg> args,
    _EvalContext ctx,
  ) {
    UiExpr? argByNameOrPos(String name, int pos) {
      for (final a in args) {
        if (a.name == name) return a.value;
      }
      var idx = 0;
      for (final a in args) {
        if (a.name == null) {
          if (idx == pos) return a.value;
          idx++;
        }
      }
      return null;
    }

    switch (callee) {
      case 'Toggle':
        return false;
      case 'Slider':
      case 'NumberInput':
        final minExpr = argByNameOrPos('min', 2);
        if (minExpr != null) {
          final v = ctx.evalExpr(
            minExpr,
            const <String, Object?>{},
            'infer:$callee',
            componentDepth: 0,
            exprDepth: 0,
          );
          if (v is num && v.isFinite) return v.toDouble();
        }
        if (callee == 'Slider') {
          final samplesExpr = argByNameOrPos('samples', 6);
          if (samplesExpr != null) {
            final samples = ctx.evalExpr(
              samplesExpr,
              const <String, Object?>{},
              'infer:$callee:samples',
              componentDepth: 0,
              exprDepth: 0,
            );
            if (samples is List && samples.isNotEmpty) {
              final first = samples.first;
              if (first is num && first.isFinite) return first.toDouble();
              if (first is List &&
                  first.length >= 2 &&
                  first[1] is num &&
                  (first[1] as num).isFinite) {
                return (first[1] as num).toDouble();
              }
            }
          }
        }
        return 0.0;
      case 'Segmented':
      case 'Select':
        final optExpr = argByNameOrPos('options', 2);
        if (optExpr != null) {
          final opts = ctx.evalExpr(
            optExpr,
            const <String, Object?>{},
            'infer:$callee',
            componentDepth: 0,
            exprDepth: 0,
          );
          if (opts is List && opts.isNotEmpty) {
            final first = opts.first;
            if (first is List && first.length >= 2) return first[1];
            if (first is Map) {
              return first['value'] ?? first['id'] ?? first['label'];
            }
            return first;
          }
        }
        return null;
      case 'Checklist':
      case 'Tabs':
        return 0;
      default:
        return null;
    }
  }

  /// Resolves the UI tree against current [state].
  UiResolvedTree evaluate(
    UiProgram program, {
    required Map<String, Object?> state,
    bool streaming = false,
  }) {
    final rootDecl = program.rootBinding;
    if (rootDecl == null) {
      return UiResolvedTree(
        root: null,
        diagnostics: const [],
        streaming: streaming,
        hasPendingNodes: program.hasPendingTail,
        nodeCount: 0,
      );
    }

    final ctx = _EvalContext(
      program: program,
      catalog: catalog,
      limits: limits,
      state: state,
      streaming: streaming,
    );
    final raw = ctx.evalExpr(
      rootDecl.expression,
      const <String, Object?>{},
      rootDecl.name,
      componentDepth: 0,
      exprDepth: 0,
    );
    final UiResolvedNode? rootNode = switch (raw) {
      UiResolvedNode node => node,
      String text when text.trim().isNotEmpty =>
        UiResolvedFallback(path: rootDecl.name, text: text),
      _ => null,
    };

    return UiResolvedTree(
      root: rootNode,
      diagnostics: List.unmodifiable(ctx.diagnostics),
      streaming: streaming,
      hasPendingNodes: ctx.hasPendingNodes || program.hasPendingTail,
      nodeCount: ctx.nodeCount,
    );
  }
}

class _EvalContext {
  _EvalContext({
    required this.program,
    required this.catalog,
    required this.limits,
    required this.state,
    required this.streaming,
  });

  final UiProgram program;
  final UiComponentCatalog catalog;
  final UiEvalLimits limits;
  final Map<String, Object?> state;
  final bool streaming;

  final List<UiRuntimeDiagnostic> diagnostics = <UiRuntimeDiagnostic>[];
  final Set<String> _resolvingSymbols = <String>{};
  int _steps = 0;
  int nodeCount = 0;
  bool hasPendingNodes = false;

  bool _consumeStep(int line) {
    if (++_steps > limits.maxEvalSteps) {
      diagnostics.add(UiRuntimeDiagnostic(
        line: line,
        message: 'Evaluation step limit exceeded',
      ));
      return false;
    }
    return true;
  }

  Object? evalExpr(
    UiExpr expr,
    Map<String, Object?> locals,
    String path, {
    required int componentDepth,
    required int exprDepth,
  }) {
    if (!_consumeStep(expr.line)) return null;
    if (exprDepth > limits.maxExprDepth) {
      diagnostics.add(UiRuntimeDiagnostic(
        line: expr.line,
        message: 'Maximum expression depth exceeded',
      ));
      return null;
    }

    return switch (expr) {
      UiLiteralExpr(:final value) => value,
      UiStateRefExpr(:final name) => state[name],
      UiRefExpr(:final name, :final line) => _evalRef(
          name,
          locals,
          '$path/$name',
          componentDepth: componentDepth,
          exprDepth: exprDepth,
          line: line,
        ),
      UiListExpr(:final items) => _evalList(
          items,
          locals,
          path,
          componentDepth: componentDepth,
          exprDepth: exprDepth,
        ),
      UiMapExpr(:final entries) => _evalMap(
          entries,
          locals,
          path,
          componentDepth: componentDepth,
          exprDepth: exprDepth,
        ),
      UiCallExpr() => _evalCall(
          expr,
          locals,
          path,
          componentDepth: componentDepth,
          exprDepth: exprDepth,
        ),
      UiActionExpr() => _evalAction(
          expr,
          locals,
          path,
          componentDepth: componentDepth,
          exprDepth: exprDepth,
        ),
      UiEachExpr() => _evalEach(
          expr,
          locals,
          path,
          componentDepth: componentDepth,
          exprDepth: exprDepth,
        ),
      UiUnaryExpr() => _evalUnary(
          expr,
          locals,
          path,
          componentDepth: componentDepth,
          exprDepth: exprDepth,
        ),
      UiBinaryExpr() => _evalBinary(
          expr,
          locals,
          path,
          componentDepth: componentDepth,
          exprDepth: exprDepth,
        ),
      UiTernaryExpr() => _evalTernary(
          expr,
          locals,
          path,
          componentDepth: componentDepth,
          exprDepth: exprDepth,
        ),
      UiMemberExpr() => _evalMember(
          expr,
          locals,
          path,
          componentDepth: componentDepth,
          exprDepth: exprDepth,
        ),
      UiIndexExpr() => _evalIndex(
          expr,
          locals,
          path,
          componentDepth: componentDepth,
          exprDepth: exprDepth,
        ),
    };
  }

  Object? _evalRef(
    String name,
    Map<String, Object?> locals,
    String path, {
    required int componentDepth,
    required int exprDepth,
    required int line,
  }) {
    if (locals.containsKey(name)) return locals[name];
    final binding = program.bindings[name];
    if (binding == null) {
      // Allow referencing state without `$` if uniquely declared as state.
      if (state.containsKey(name)) return state[name];
      if (streaming) {
        hasPendingNodes = true;
        return UiResolvedPending(path: path, symbol: name);
      }
      diagnostics.add(UiRuntimeDiagnostic(
        line: line,
        message: 'Unresolved symbol "$name"',
      ));
      return null;
    }
    if (!_resolvingSymbols.add(name)) {
      diagnostics.add(UiRuntimeDiagnostic(
        line: line,
        message: 'Cyclic reference to "$name"',
      ));
      return null;
    }
    try {
      return evalExpr(
        binding.expression,
        locals,
        path,
        componentDepth: componentDepth,
        exprDepth: exprDepth + 1,
      );
    } finally {
      _resolvingSymbols.remove(name);
    }
  }

  List<Object?> _evalList(
    List<UiExpr> items,
    Map<String, Object?> locals,
    String path, {
    required int componentDepth,
    required int exprDepth,
  }) {
    final result = <Object?>[];
    for (var i = 0; i < items.length; i++) {
      final item = items[i];
      final val = evalExpr(
        item,
        locals,
        '$path[$i]',
        componentDepth: componentDepth,
        exprDepth: exprDepth + 1,
      );
      // Flatten @Each results when nested directly in a list.
      if (item is UiEachExpr && val is List<Object?>) {
        result.addAll(val);
      } else {
        result.add(val);
      }
    }
    return result;
  }

  Map<String, Object?> _evalMap(
    Map<String, UiExpr> entries,
    Map<String, Object?> locals,
    String path, {
    required int componentDepth,
    required int exprDepth,
  }) {
    final map = <String, Object?>{};
    for (final entry in entries.entries) {
      map[entry.key] = evalExpr(
        entry.value,
        locals,
        '$path.${entry.key}',
        componentDepth: componentDepth,
        exprDepth: exprDepth + 1,
      );
    }
    return map;
  }

  Object? _evalCall(
    UiCallExpr expr,
    Map<String, Object?> locals,
    String path, {
    required int componentDepth,
    required int exprDepth,
  }) {
    final spec = catalog.lookup(expr.callee);
    if (spec != null) {
      return _evalComponent(
        spec,
        expr,
        locals,
        path,
        componentDepth: componentDepth,
        exprDepth: exprDepth,
      );
    }
    // Check safe built-in pure functions (case-insensitive convenience).
    final fnResult = _tryEvalBuiltinFunction(
      expr,
      locals,
      path,
      componentDepth: componentDepth,
      exprDepth: exprDepth,
    );
    if (fnResult.handled) return fnResult.value;

    diagnostics.add(UiRuntimeDiagnostic(
      line: expr.line,
      message: 'Unknown component or function "${expr.callee}"',
    ));
    // Graceful degradation: extract readable strings from arguments if any.
    final fallbackText = _extractFallbackText(
      expr.args,
      locals,
      path,
      componentDepth: componentDepth,
      exprDepth: exprDepth,
    );
    if (fallbackText.isNotEmpty) {
      return UiResolvedFallback(path: path, text: fallbackText);
    }
    return null;
  }

  UiResolvedNode? _evalComponent(
    UiComponentSpec spec,
    UiCallExpr expr,
    Map<String, Object?> locals,
    String path, {
    required int componentDepth,
    required int exprDepth,
  }) {
    if (componentDepth >= limits.maxComponentDepth) {
      diagnostics.add(UiRuntimeDiagnostic(
        line: expr.line,
        message: 'Maximum component nesting depth (${limits.maxComponentDepth}) exceeded',
      ));
      return null;
    }
    if (++nodeCount > limits.maxNodes) {
      diagnostics.add(UiRuntimeDiagnostic(
        line: expr.line,
        message: 'Node limit (${limits.maxNodes}) exceeded',
      ));
      return null;
    }

    // Bind positional & named arguments to the component's schema props.
    final bound = <String, UiExpr>{};
    var nextPos = 0;
    for (final arg in expr.args) {
      if (arg.name != null) {
        final target = spec.props.where((p) => p.name == arg.name).firstOrNull;
        if (target != null) {
          bound[target.name] = arg.value;
        } else {
          diagnostics.add(UiRuntimeDiagnostic(
            line: expr.line,
            message: 'Ignored unknown prop "${arg.name}" on ${spec.name}',
          ));
        }
      } else {
        while (nextPos < spec.props.length &&
            bound.containsKey(spec.props[nextPos].name)) {
          nextPos++;
        }
        if (nextPos < spec.props.length) {
          bound[spec.props[nextPos].name] = arg.value;
          nextPos++;
        }
      }
    }

    // Smart tolerance for Card([child1, child2]) where model omits optional title.
    if (spec.name == 'Card' &&
        !bound.containsKey('children') &&
        bound['title'] is UiListExpr) {
      bound['children'] = bound.remove('title')!;
    }

    final resolvedProps = <String, Object?>{};
    var childNodes = <UiResolvedNode>[];
    final nextComponentDepth = componentDepth + 1;

    for (final prop in spec.props) {
      final rawExpr = bound[prop.name];
      if (rawExpr == null) {
        if (prop.defaultValue != null) {
          resolvedProps[prop.name] = prop.defaultValue;
        } else if (prop.required) {
          diagnostics.add(UiRuntimeDiagnostic(
            line: expr.line,
            message: 'Missing required prop "${prop.name}" on ${spec.name}',
          ));
          final fallback = _extractFallbackText(
            expr.args,
            locals,
            path,
            componentDepth: nextComponentDepth,
            exprDepth: exprDepth,
          );
          return fallback.isEmpty
              ? null
              : UiResolvedFallback(path: path, text: fallback);
        }
        continue;
      }

      if (prop.kind == UiPropKind.stateBinding) {
        final binding = _resolveStateBinding(rawExpr);
        if (binding == null) {
          diagnostics.add(UiRuntimeDiagnostic(
            line: expr.line,
            message:
                'Prop "${prop.name}" on ${spec.name} must bind a \$state variable',
          ));
          if (prop.required) return null;
        } else {
          resolvedProps[prop.name] = binding;
        }
        continue;
      }

      // Accept unquoted enum token identifiers (e.g. `tone: tip`, `gap: md`)
      // when they match an allowlisted enum value and are not string bindings.
      if (prop.kind == UiPropKind.enumValue &&
          rawExpr is UiRefExpr &&
          !locals.containsKey(rawExpr.name) &&
          program.bindings[rawExpr.name]?.expression is! UiLiteralExpr &&
          prop.allowedValues.contains(rawExpr.name)) {
        resolvedProps[prop.name] = rawExpr.name;
        continue;
      }

      final evaluated = evalExpr(
        rawExpr,
        locals,
        '$path:${spec.name}.${prop.name}',
        componentDepth: nextComponentDepth,
        exprDepth: 0,
      );

      if (prop.kind == UiPropKind.nodeList) {
        final nodes = _coerceNodeList(evaluated, '$path:${spec.name}');
        if (prop.name == 'children') {
          childNodes = nodes;
        } else {
          resolvedProps[prop.name] = nodes;
        }
        continue;
      }

      if (prop.kind == UiPropKind.enumValue) {
        final str = evaluated?.toString();
        if (str != null && prop.allowedValues.contains(str)) {
          resolvedProps[prop.name] = str;
        } else {
          if (evaluated != null) {
            diagnostics.add(UiRuntimeDiagnostic(
              line: expr.line,
              message:
                  'Invalid value "$str" for ${spec.name}.${prop.name}, using default',
            ));
          }
          resolvedProps[prop.name] = prop.defaultValue;
        }
        continue;
      }

      if (evaluated == null && prop.required) {
        if (streaming && hasPendingNodes) {
          return UiResolvedPending(path: path, symbol: spec.name);
        }
        diagnostics.add(UiRuntimeDiagnostic(
          line: expr.line,
          message: 'Required prop "${prop.name}" on ${spec.name} resolved null',
        ));
        return null;
      }

      resolvedProps[prop.name] = _coercePropValue(prop, evaluated);
    }

    return UiResolvedElement(
      path: path,
      spec: spec,
      props: Map.unmodifiable(resolvedProps),
      children: List.unmodifiable(childNodes),
    );
  }

  UiStateBinding? _resolveStateBinding(UiExpr expr) => switch (expr) {
        UiStateRefExpr(:final name) => UiStateBinding(name),
        UiLiteralExpr(value: final String s) when s.isNotEmpty =>
          UiStateBinding(s.startsWith(r'$') ? s.substring(1) : s),
        _ => null,
      };

  List<UiResolvedNode> _coerceNodeList(Object? value, String basePath) {
    final nodes = <UiResolvedNode>[];
    void addItem(Object? item, int index) {
      if (item is UiResolvedNode) {
        nodes.add(item);
      } else if (item is List<Object?>) {
        for (var i = 0; i < item.length; i++) {
          addItem(item[i], i);
        }
      } else if (item is String && item.trim().isNotEmpty) {
        nodes.add(UiResolvedFallback(path: '$basePath[$index]', text: item));
      }
    }

    addItem(value, 0);
    return nodes;
  }

  Object? _coercePropValue(UiPropSpec prop, Object? value) {
    if (value == null) return prop.defaultValue;
    return switch (prop.kind) {
      UiPropKind.string => value.toString(),
      UiPropKind.number => value is num
          ? (value.isFinite ? value.toDouble() : prop.defaultValue)
          : double.tryParse(value.toString()) ?? prop.defaultValue,
      UiPropKind.boolean => _toBool(value),
      _ => value,
    };
  }

  Object? _evalAction(
    UiActionExpr expr,
    Map<String, Object?> locals,
    String path, {
    required int componentDepth,
    required int exprDepth,
  }) {
    // Allow pure functions called with leading `@` too (e.g. `@round(x)`).
    final pureCheck = _tryEvalBuiltinFunction(
      UiCallExpr(line: expr.line, callee: expr.name, args: expr.args),
      locals,
      path,
      componentDepth: componentDepth,
      exprDepth: exprDepth,
    );
    if (pureCheck.handled) return pureCheck.value;

    final positional = <Object?>[];
    final named = <String, Object?>{};
    for (var i = 0; i < expr.args.length; i++) {
      final arg = expr.args[i];
      // Preserve first arg of @Set / @Toggle as state binding target.
      Object? val;
      if ((expr.name == 'Set' || expr.name == 'Toggle') &&
          i == 0 &&
          arg.name == null &&
          arg.value is UiStateRefExpr) {
        val = UiStateBinding((arg.value as UiStateRefExpr).name);
      } else {
        val = evalExpr(
          arg.value,
          locals,
          '$path@${expr.name}[$i]',
          componentDepth: componentDepth,
          exprDepth: exprDepth + 1,
        );
      }
      if (arg.name != null) {
        named[arg.name!] = val;
      } else {
        positional.add(val);
      }
    }
    return UiResolvedAction(
      name: expr.name,
      positionalArgs: List.unmodifiable(positional),
      namedArgs: Map.unmodifiable(named),
    );
  }

  List<Object?> _evalEach(
    UiEachExpr expr,
    Map<String, Object?> locals,
    String path, {
    required int componentDepth,
    required int exprDepth,
  }) {
    final iterable = evalExpr(
      expr.iterable,
      locals,
      '$path@each.in',
      componentDepth: componentDepth,
      exprDepth: exprDepth + 1,
    );
    if (iterable is! List<Object?>) {
      return const <Object?>[];
    }
    final count = math.min(iterable.length, limits.maxLoopItems);
    final results = <Object?>[];
    for (var i = 0; i < count; i++) {
      final childLocals = Map<String, Object?>.of(locals)
        ..[expr.alias] = iterable[i]
        ..['${expr.alias}_index'] = i;
      results.add(evalExpr(
        expr.template,
        childLocals,
        '$path[$i]',
        componentDepth: componentDepth,
        exprDepth: exprDepth + 1,
      ));
    }
    return results;
  }

  Object? _evalUnary(
    UiUnaryExpr expr,
    Map<String, Object?> locals,
    String path, {
    required int componentDepth,
    required int exprDepth,
  }) {
    final val = evalExpr(
      expr.operand,
      locals,
      path,
      componentDepth: componentDepth,
      exprDepth: exprDepth + 1,
    );
    if (expr.operator == '!') return !_toBool(val);
    if (expr.operator == '-') {
      final n = _toNum(val);
      return n == null ? null : -n;
    }
    return null;
  }

  Object? _evalBinary(
    UiBinaryExpr expr,
    Map<String, Object?> locals,
    String path, {
    required int componentDepth,
    required int exprDepth,
  }) {
    if (expr.operator == '&&') {
      final left = evalExpr(
        expr.left,
        locals,
        path,
        componentDepth: componentDepth,
        exprDepth: exprDepth + 1,
      );
      if (!_toBool(left)) return false;
      return _toBool(evalExpr(
        expr.right,
        locals,
        path,
        componentDepth: componentDepth,
        exprDepth: exprDepth + 1,
      ));
    }
    if (expr.operator == '||') {
      final left = evalExpr(
        expr.left,
        locals,
        path,
        componentDepth: componentDepth,
        exprDepth: exprDepth + 1,
      );
      if (_toBool(left)) return true;
      return _toBool(evalExpr(
        expr.right,
        locals,
        path,
        componentDepth: componentDepth,
        exprDepth: exprDepth + 1,
      ));
    }

    final left = evalExpr(
      expr.left,
      locals,
      path,
      componentDepth: componentDepth,
      exprDepth: exprDepth + 1,
    );
    final right = evalExpr(
      expr.right,
      locals,
      path,
      componentDepth: componentDepth,
      exprDepth: exprDepth + 1,
    );

    switch (expr.operator) {
      case '==':
        return _equals(left, right);
      case '!=':
        return !_equals(left, right);
      case '+':
        if (left is String || right is String) {
          return '${_formatInlineValue(left)}${_formatInlineValue(right)}';
        }
        final a = _toNum(left);
        final b = _toNum(right);
        return (a != null && b != null) ? a + b : null;
      case '-':
        final a = _toNum(left);
        final b = _toNum(right);
        return (a != null && b != null) ? a - b : null;
      case '*':
        final a = _toNum(left);
        final b = _toNum(right);
        return (a != null && b != null) ? a * b : null;
      case '/':
        final a = _toNum(left);
        final b = _toNum(right);
        if (a == null || b == null || b == 0) return null;
        final res = a / b;
        return res.isFinite ? res : null;
      case '%':
        final a = _toNum(left);
        final b = _toNum(right);
        if (a == null || b == null || b == 0) return null;
        return a % b;
      case '<':
        final a = _toNum(left);
        final b = _toNum(right);
        return (a != null && b != null) ? a < b : false;
      case '<=':
        final a = _toNum(left);
        final b = _toNum(right);
        return (a != null && b != null) ? a <= b : false;
      case '>':
        final a = _toNum(left);
        final b = _toNum(right);
        return (a != null && b != null) ? a > b : false;
      case '>=':
        final a = _toNum(left);
        final b = _toNum(right);
        return (a != null && b != null) ? a >= b : false;
      default:
        return null;
    }
  }

  Object? _evalTernary(
    UiTernaryExpr expr,
    Map<String, Object?> locals,
    String path, {
    required int componentDepth,
    required int exprDepth,
  }) {
    final cond = evalExpr(
      expr.condition,
      locals,
      '$path?cond',
      componentDepth: componentDepth,
      exprDepth: exprDepth + 1,
    );
    return _toBool(cond)
        ? evalExpr(
            expr.whenTrue,
            locals,
            '$path?t',
            componentDepth: componentDepth,
            exprDepth: exprDepth + 1,
          )
        : evalExpr(
            expr.whenFalse,
            locals,
            '$path?f',
            componentDepth: componentDepth,
            exprDepth: exprDepth + 1,
          );
  }

  Object? _evalMember(
    UiMemberExpr expr,
    Map<String, Object?> locals,
    String path, {
    required int componentDepth,
    required int exprDepth,
  }) {
    final target = evalExpr(
      expr.target,
      locals,
      path,
      componentDepth: componentDepth,
      exprDepth: exprDepth + 1,
    );
    if (target is Map<String, Object?>) {
      return target[expr.property];
    }
    if (target is List<Object?> && expr.property == 'length') {
      return target.length;
    }
    if (target is String && expr.property == 'length') {
      return target.length;
    }
    return null;
  }

  Object? _evalIndex(
    UiIndexExpr expr,
    Map<String, Object?> locals,
    String path, {
    required int componentDepth,
    required int exprDepth,
  }) {
    final target = evalExpr(
      expr.target,
      locals,
      path,
      componentDepth: componentDepth,
      exprDepth: exprDepth + 1,
    );
    final idx = evalExpr(
      expr.index,
      locals,
      path,
      componentDepth: componentDepth,
      exprDepth: exprDepth + 1,
    );
    if (target is List<Object?> && idx is num) {
      final i = idx.toInt();
      if (i >= 0 && i < target.length) return target[i];
    }
    if (target is Map<String, Object?> && idx is String) {
      return target[idx];
    }
    return null;
  }

  ({bool handled, Object? value}) _tryEvalBuiltinFunction(
    UiCallExpr expr,
    Map<String, Object?> locals,
    String path, {
    required int componentDepth,
    required int exprDepth,
  }) {
    final name = expr.callee.toLowerCase();
    const builtins = {
      'round',
      'floor',
      'ceil',
      'abs',
      'min',
      'max',
      'pow',
      'clamp',
      'sum',
      'avg',
      'count',
      'len',
      'fixed',
      'percent',
      'if',
    };
    if (!builtins.contains(name)) return (handled: false, value: null);

    final args = [
      for (var i = 0; i < expr.args.length; i++)
        evalExpr(
          expr.args[i].value,
          locals,
          '$path:$name[$i]',
          componentDepth: componentDepth,
          exprDepth: exprDepth + 1,
        ),
    ];

    double? numAt(int i) => i < args.length ? _toNum(args[i]) : null;
    List<double> numsFrom(Object? v) {
      if (v is List<Object?>) {
        return [
          for (final item in v)
            if (_toNum(item) case final double n) n,
        ];
      }
      return [
        for (final item in args)
          if (_toNum(item) case final double n) n,
      ];
    }

    final Object? result = switch (name) {
      'round' => () {
          final n = numAt(0);
          if (n == null) return null;
          final digits = numAt(1)?.toInt().clamp(0, 6) ?? 0;
          if (digits == 0) return n.roundToDouble();
          final scale = math.pow(10, digits).toDouble();
          return (n * scale).roundToDouble() / scale;
        }(),
      'floor' => numAt(0)?.floorToDouble(),
      'ceil' => numAt(0)?.ceilToDouble(),
      'abs' => numAt(0)?.abs(),
      'min' => () {
          final ns = numsFrom(args.length == 1 ? args.first : null);
          return ns.isEmpty ? null : ns.reduce(math.min);
        }(),
      'max' => () {
          final ns = numsFrom(args.length == 1 ? args.first : null);
          return ns.isEmpty ? null : ns.reduce(math.max);
        }(),
      'pow' => () {
          final a = numAt(0);
          final b = numAt(1);
          if (a == null || b == null) return null;
          final p = math.pow(a, b).toDouble();
          return p.isFinite ? p : null;
        }(),
      'clamp' => () {
          final n = numAt(0);
          final lo = numAt(1);
          final hi = numAt(2);
          if (n == null || lo == null || hi == null || lo > hi) return null;
          return n.clamp(lo, hi).toDouble();
        }(),
      'sum' => () {
          final ns = numsFrom(args.length == 1 ? args.first : null);
          return ns.fold<double>(0, (a, b) => a + b);
        }(),
      'avg' => () {
          final ns = numsFrom(args.length == 1 ? args.first : null);
          return ns.isEmpty
              ? null
              : ns.fold<double>(0, (a, b) => a + b) / ns.length;
        }(),
      'count' || 'len' => () {
          if (args.isEmpty) return 0;
          final first = args.first;
          if (first is List) return first.length;
          if (first is Map) return first.length;
          if (first is String) return first.length;
          return 0;
        }(),
      'fixed' => () {
          final n = numAt(0);
          if (n == null) return '—';
          final digits = numAt(1)?.toInt().clamp(0, 6) ?? 2;
          return n.toStringAsFixed(digits);
        }(),
      'percent' => () {
          final n = numAt(0);
          if (n == null) return '—';
          final ratio = args.length >= 2 ? (numAt(1) ?? 1) : 1;
          if (ratio == 0) return '—';
          final pct = args.length >= 2 ? (n / ratio) * 100 : n * 100;
          final rounded = (pct * 10).roundToDouble() / 10;
          return '${_formatNumber(rounded)}%';
        }(),
      'if' => args.length >= 3
          ? (_toBool(args[0]) ? args[1] : args[2])
          : (args.length == 2 && _toBool(args[0]) ? args[1] : null),
      _ => null,
    };

    return (handled: true, value: result);
  }

  String _extractFallbackText(
    List<UiCallArg> args,
    Map<String, Object?> locals,
    String path, {
    required int componentDepth,
    required int exprDepth,
  }) {
    final parts = <String>[];
    for (var i = 0; i < args.length; i++) {
      final val = evalExpr(
        args[i].value,
        locals,
        '$path.fb[$i]',
        componentDepth: componentDepth,
        exprDepth: exprDepth + 1,
      );
      if (val is String && val.trim().isNotEmpty) {
        parts.add(val.trim());
      } else if (val is num) {
        parts.add(_formatNumber(val.toDouble()));
      }
    }
    return parts.join(' · ');
  }

  static bool _toBool(Object? value) => switch (value) {
        null => false,
        bool b => b,
        num n => n != 0 && n.isFinite,
        String s => s.isNotEmpty,
        List l => l.isNotEmpty,
        Map m => m.isNotEmpty,
        _ => true,
      };

  static double? _toNum(Object? value) {
    if (value is num) return value.isFinite ? value.toDouble() : null;
    if (value is String) {
      final parsed = double.tryParse(value.trim());
      return (parsed != null && parsed.isFinite) ? parsed : null;
    }
    return null;
  }

  static bool _equals(Object? a, Object? b) {
    if (a is num && b is num) return a.toDouble() == b.toDouble();
    return a == b;
  }

  static String _formatInlineValue(Object? value) {
    if (value == null) return '';
    if (value is num) return _formatNumber(value.toDouble());
    return value.toString();
  }

  static String _formatNumber(double n) {
    if (!n.isFinite) return '—';
    if (n == 0) return '0';
    if (n.abs() >= 1e12 || n.abs() < 0.0001) return n.toStringAsExponential(3);
    return n.toStringAsFixed(6).replaceFirst(RegExp(r'\.?0+$'), '');
  }
}

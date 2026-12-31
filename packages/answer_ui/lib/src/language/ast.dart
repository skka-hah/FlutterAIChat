/// Non-fatal parse diagnostic attached to a specific logical statement.
class UiParseDiagnostic {
  const UiParseDiagnostic({
    required this.line,
    required this.message,
    this.rawStatement = '',
  });

  /// 1-indexed starting line number in the source block.
  final int line;
  final String message;
  final String rawStatement;

  @override
  String toString() => 'Line $line: $message';
}

/// Parsed program produced by the streaming line-oriented parser.
class UiProgram {
  const UiProgram({
    required this.stateDecls,
    required this.bindings,
    required this.bindingOrder,
    required this.diagnostics,
    required this.hasPendingTail,
    required this.exceededLimit,
  });

  /// State declarations (`$name = defaultExpr`), keyed by state name without `$`.
  final Map<String, UiStateDecl> stateDecls;

  /// Named component/data bindings (`name = expr`), last definition wins.
  final Map<String, UiBindingDecl> bindings;

  /// Insertion order of bindings (useful for graceful fallback if `root` is omitted).
  final List<String> bindingOrder;

  /// Recoverable parse errors for skipped malformed statements.
  final List<UiParseDiagnostic> diagnostics;

  /// Whether the tail statement is still streaming/incomplete.
  final bool hasPendingTail;

  /// Whether a hard safety bound (bytes or statement count) truncated parsing.
  final bool exceededLimit;

  /// Entry binding (`root` if present, otherwise first component binding if any).
  UiBindingDecl? get rootBinding =>
      bindings['root'] ??
      (bindingOrder.isNotEmpty ? bindings[bindingOrder.first] : null);

  bool get hasExplicitRoot => bindings.containsKey('root');
}

/// Base class for top-level statements.
sealed class UiStatement {
  const UiStatement({required this.line});
  final int line;
}

/// Reactive state variable declaration: `$days = 5`.
final class UiStateDecl extends UiStatement {
  const UiStateDecl({
    required super.line,
    required this.name,
    required this.initialValue,
  });

  /// Variable name without the leading `$`.
  final String name;
  final UiExpr initialValue;
}

/// Symbol binding: `hero = MediaCard(...)` or `root = Stack([...])`.
final class UiBindingDecl extends UiStatement {
  const UiBindingDecl({
    required super.line,
    required this.name,
    required this.expression,
  });

  final String name;
  final UiExpr expression;
}

/// Argument inside a component, function, or action call.
class UiCallArg {
  const UiCallArg({this.name, required this.value});

  /// Optional parameter name (`null` for positional arguments).
  final String? name;
  final UiExpr value;
}

/// Base class for all pure DSL expressions.
sealed class UiExpr {
  const UiExpr({required this.line});
  final int line;
}

final class UiLiteralExpr extends UiExpr {
  const UiLiteralExpr({required super.line, required this.value});

  /// One of `String`, `num`, `bool`, or `null`.
  final Object? value;
}

final class UiRefExpr extends UiExpr {
  const UiRefExpr({required super.line, required this.name});
  final String name;
}

final class UiStateRefExpr extends UiExpr {
  const UiStateRefExpr({required super.line, required this.name});

  /// Variable name without the leading `$`.
  final String name;
}

final class UiListExpr extends UiExpr {
  const UiListExpr({required super.line, required this.items});
  final List<UiExpr> items;
}

final class UiMapExpr extends UiExpr {
  const UiMapExpr({required super.line, required this.entries});
  final Map<String, UiExpr> entries;
}

/// Component constructor call (`MediaCard(...)`) or pure function call (`round(...)`).
final class UiCallExpr extends UiExpr {
  const UiCallExpr({
    required super.line,
    required this.callee,
    required this.args,
  });

  final String callee;
  final List<UiCallArg> args;
}

/// Built-in prefixed action/directive call (`@Set(...)`, `@Toggle(...)`, `@Copy(...)`, `@Draft(...)`).
final class UiActionExpr extends UiExpr {
  const UiActionExpr({
    required super.line,
    required this.name,
    required this.args,
  });

  /// Action name without the leading `@`.
  final String name;
  final List<UiCallArg> args;
}

/// Bounded list iteration: `@Each(items, "item", TemplateExpr)`.
final class UiEachExpr extends UiExpr {
  const UiEachExpr({
    required super.line,
    required this.iterable,
    required this.alias,
    required this.template,
  });

  final UiExpr iterable;
  final String alias;
  final UiExpr template;
}

final class UiUnaryExpr extends UiExpr {
  const UiUnaryExpr({
    required super.line,
    required this.operator,
    required this.operand,
  });

  /// `-` or `!`.
  final String operator;
  final UiExpr operand;
}

final class UiBinaryExpr extends UiExpr {
  const UiBinaryExpr({
    required super.line,
    required this.operator,
    required this.left,
    required this.right,
  });

  final String operator;
  final UiExpr left;
  final UiExpr right;
}

final class UiTernaryExpr extends UiExpr {
  const UiTernaryExpr({
    required super.line,
    required this.condition,
    required this.whenTrue,
    required this.whenFalse,
  });

  final UiExpr condition;
  final UiExpr whenTrue;
  final UiExpr whenFalse;
}

/// Property access (`item.title`).
final class UiMemberExpr extends UiExpr {
  const UiMemberExpr({
    required super.line,
    required this.target,
    required this.property,
  });

  final UiExpr target;
  final String property;
}

/// Index access (`row[0]` or `map["key"]`).
final class UiIndexExpr extends UiExpr {
  const UiIndexExpr({
    required super.line,
    required this.target,
    required this.index,
  });

  final UiExpr target;
  final UiExpr index;
}

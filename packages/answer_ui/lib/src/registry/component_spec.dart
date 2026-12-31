/// Expressiveness tier in the Answer UI architecture.
enum UiComponentTier {
  /// Layer A: High-expressiveness semantic components (~75% of everyday UI).
  semantic,

  /// Layer B: Composable layout & content primitives with token-guarded styling (~20%).
  primitive,

  /// Layer C: Escape hatch embedding turn-verified visualizations (~5%).
  escapeHatch,
}

/// Supported schema value kinds for component properties.
enum UiPropKind {
  string,
  number,
  boolean,
  anyScalar,
  node,
  nodeList,
  stateBinding,
  action,
  list,
  map,
  enumValue,
}

/// Single property specification belonging to a [UiComponentSpec].
class UiPropSpec {
  const UiPropSpec({
    required this.name,
    required this.kind,
    this.required = false,
    this.allowedValues = const <String>[],
    this.defaultValue,
    this.hint,
  });

  final String name;
  final UiPropKind kind;
  final bool required;
  final List<String> allowedValues;
  final Object? defaultValue;

  /// Optional compact shape hint rendered into the prompt signature.
  final String? hint;
}

/// Single Source of Truth schema for one Answer UI component.
///
/// Prompt signatures, runtime argument binding/validation, and fallback text
/// projection all derive from this specification.
class UiComponentSpec {
  const UiComponentSpec({
    required this.name,
    required this.tier,
    required this.category,
    required this.props,
    required this.summaryEn,
    required this.summaryZh,
  });

  final String name;
  final UiComponentTier tier;
  final String category;
  final List<UiPropSpec> props;
  final String summaryEn;
  final String summaryZh;

  /// Compact positional signature: `Name(req1, req2, opt1?, opt2?)`.
  String positionalSignature() {
    final parts = [
      for (final p in props) _formatProp(p, namedOptional: false),
    ];
    return '$name(${parts.join(', ')})';
  }

  /// Compact mixed signature: required args positional, optional args named.
  String mixedNamedSignature() {
    final parts = [
      for (final p in props) _formatProp(p, namedOptional: !p.required),
    ];
    return '$name(${parts.join(', ')})';
  }

  String _formatProp(UiPropSpec prop, {required bool namedOptional}) {
    final typeHint = prop.hint ??
        (prop.allowedValues.isNotEmpty
            ? prop.allowedValues.join('|')
            : null);
    final base = namedOptional ? '${prop.name}:' : prop.name;
    final suffix = prop.required ? '' : (namedOptional ? '' : '?');
    if (typeHint != null && typeHint.isNotEmpty) {
      return namedOptional
          ? '${prop.name}?: $typeHint'
          : '${prop.name}$suffix:$typeHint';
    }
    return namedOptional ? '${prop.name}?' : '$base$suffix';
  }
}

/// Immutable registry of all allowed components in an Answer UI engine.
class UiComponentCatalog {
  UiComponentCatalog(List<UiComponentSpec> specs)
      : specs = List.unmodifiable(specs),
        _byName = Map.unmodifiable({
          for (final spec in specs) spec.name: spec,
        });

  final List<UiComponentSpec> specs;
  final Map<String, UiComponentSpec> _byName;

  UiComponentSpec? lookup(String name) => _byName[name];

  bool contains(String name) => _byName.containsKey(name);
}

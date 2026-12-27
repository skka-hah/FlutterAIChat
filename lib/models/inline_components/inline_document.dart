import 'dart:convert';

/// Wire names and compact signatures shared with the prompt. A child is a node.
enum InlineKind {
  row('children'),
  column('children'),
  grid('children, columns?'),
  group('children, title?'),
  markdown('text'),
  bar('title?, unit?, data'),
  line('title?, unit?, data'),
  donut('title?, unit?, data'),
  metric('label, value, unit?'),
  progress('label, value, max, unit?'),
  timeline('items:[[time,description],...]'),
  flowchart('steps:[text or parallel array of texts,...]'),
  slider('id, label, unit?, data OR min,max,step?,value'),
  segmented('id, label, options:[[label,number],...]'),
  tabs('labels:[text,...], children');

  const InlineKind(this.signature);

  /// Accepted fields, with optional properties marked by a question mark.
  final String signature;
}

/// Bounded, data-only component tree for one fenced region of an answer.
class InlineDocument {
  InlineDocument._(this.root, this.defaults);

  /// A single layout or content node.
  final InlineNode root;

  /// Initial scalar bindings, isolated from all other regions.
  final Map<String, double> defaults;

  /// Reject malformed blocks atomically, including hidden tab contents.
  static InlineDocument? parse(String source) {
    if (source.length > 16384 || utf8.encode(source).length > 16384) {
      return null;
    }
    try {
      final parser = _Decoder();
      final root = parser.node(jsonDecode(source), 0);
      if (!parser.values.keys.toSet().containsAll(parser.references)) {
        return null;
      }
      return InlineDocument._(root, Map.unmodifiable(parser.values));
    } on FormatException {
      return null;
    }
  }

  /// Export all tab contents and original data, independent of transient input.
  String get text => root.describe(defaults);

  /// Copy just the visible inputs and readouts from this block. Selection
  /// indices distinguish options that share the same numeric value.
  String currentResult(
      Map<String, double> values, Map<InlineNode, int> selections) {
    if (defaults.isEmpty) return '';
    String render(InlineNode node) {
      final label = node.string('label');
      switch (node.kind) {
        case InlineKind.segmented:
        case InlineKind.slider:
          final options = node.data;
          final amount = node.amount(values[node.string('id')]);
          if (options.isEmpty) return '$label · $amount';
          final index = selections[node] ?? node.initialIndex;
          return '$label · ${options[index].$1} · $amount';
        case InlineKind.metric:
          return node.describe(values);
        case InlineKind.progress:
          final value = node.evaluate(values);
          final max = node.number('max');
          final percent =
              inlinePercent(value == null ? null : value / max * 100);
          return '$label · ${node.amount(value)} / ${node.amount(max)} · $percent';
        case InlineKind.tabs:
          final index = selections[node] ?? 0;
          final content = render(node.children[index]);
          return content.isEmpty
              ? ''
              : '${node.list('labels')[index]}\n$content';
        default:
          final content = node.children.map(render).where((s) => s.isNotEmpty);
          final title = node.string('title');
          final body = content.join('\n');
          return body.isEmpty || title.isEmpty ? body : '$title\n$body';
      }
    }

    return render(root);
  }

  /// Recover literal pairs as plain text when an invalid block cannot render.
  /// Never infer missing values, run calculations or interpret Markdown here.
  static String fallback(String source) {
    const unavailable = '这部分内容暂时无法显示';
    if (source.length > 16384) return unavailable;
    try {
      final raw = jsonDecode(source);
      if (raw is! Map || raw['data'] is! List) return unavailable;
      final unit = raw['unit'] is String ? raw['unit'] : '';
      final lines = <String>[];
      for (final entry in (raw['data'] as List).take(32)) {
        if (entry case [String label, num value] when value.isFinite) {
          lines.add('$label · $value $unit'.trim());
        }
      }
      if (lines.isNotEmpty) return [unavailable, ...lines].join('\n');
    } on FormatException {
      return unavailable;
    }
    return unavailable;
  }
}

/// Validated node. A field can only be accessed in the corresponding kind.
class InlineNode {
  InlineNode._(this.kind, this._fields, this.children);

  /// Rendering and validation discriminator.
  final InlineKind kind;
  final Map<String, dynamic> _fields;

  /// Ordered nested content for layout nodes and tabs.
  final List<InlineNode> children;

  /// A sampled slider may give an explicit zero- or one-based index domain.
  int get initialIndex => (number('value') - number('min')).toInt();

  /// Literal display text, optional units, or a local binding name.
  String string(String key) => (_fields[key] as String?) ?? '';

  /// A static control parameter.
  double number(String key, [double fallback = 0]) =>
      (_fields[key] as num?)?.toDouble() ?? fallback;

  /// Labels, timeline entries, or parallel steps.
  List<dynamic> list(String key) => (_fields[key] as List?) ?? const [];

  /// Paired labels and numbers stay together during selection.
  List<(String, double)> get data => [
        for (final pair
            in list(kind == InlineKind.segmented ? 'options' : 'data'))
          (pair[0] as String, (pair[1] as num).toDouble()),
      ];

  /// Evaluate an allowlisted arithmetic tree, with null for undefined results.
  double? evaluate(Map<String, double> values) =>
      _calculate(_fields['value'], values);

  /// Match calculated percentage readouts to the progress track precision.
  String amount(double? value) {
    final unit = string('unit');
    if (_fields['value'] is List && (unit == '%' || unit == '％')) {
      return inlinePercent(value);
    }
    return '${inlineNumber(value)} $unit'.trim();
  }

  /// Human-readable projection used by answer copy and sharing.
  String describe(Map<String, double> values) {
    final lines = <String>[string('title')];
    switch (kind) {
      case InlineKind.markdown:
        lines.add(string('text'));
      case InlineKind.timeline:
        for (final entry in list('items')) {
          lines.add('${entry.first} · ${entry.last}');
        }
      case InlineKind.flowchart:
        lines.add(list('steps')
            .map((s) => s is List ? s.join(' / ') : s)
            .join(' → '));
      case InlineKind.metric:
      case InlineKind.progress:
        final limit =
            kind == InlineKind.progress ? ' / ${amount(number('max'))}' : '';
        lines.add("${string('label')} · ${amount(evaluate(values))}$limit");
      case InlineKind.slider when data.isEmpty:
        lines.add("${string('label')} · ${amount(number('value'))}");
      case InlineKind.bar:
      case InlineKind.line:
      case InlineKind.donut:
      case InlineKind.slider:
      case InlineKind.segmented:
        lines.add(string('label'));
        for (final (label, value) in data) {
          lines.add('$label · ${amount(value)}');
        }
      default:
        for (final (index, child) in children.indexed) {
          if (kind == InlineKind.tabs) lines.add(list('labels')[index] as String);
          lines.add(child.describe(values));
        }
    }
    return lines.where((s) => s.isNotEmpty).join('\n');
  }
}

/// Percent values are already scaled by 100. Keep very small shares visible.
String inlinePercent(double? n) {
  if (n == null || !n.isFinite) return '—';
  if (n.abs() < 0.1 || n.abs() >= 1e12) return '${inlineNumber(n)}%';
  return '${inlineNumber((n * 10).roundToDouble() / 10)}%';
}

/// Keep small values meaningful and suppress binary floating point tails.
String inlineNumber(double? n) {
  if (n == null || !n.isFinite) return '—';
  if (n == 0) return '0';
  if (n.abs() >= 1e12 || n.abs() < 0.0001) return n.toStringAsExponential(3);
  return n.toStringAsFixed(6).replaceFirst(RegExp(r'\.?0+$'), '');
}

double? _calculate(dynamic expression, Map<String, double> values) {
  if (expression is num) return expression.toDouble();
  if (expression is String) return values[expression];
  if (expression is! List) return null;
  var result = _calculate(expression[1], values);
  for (var i = 2; i < expression.length; i++) {
    final operand = _calculate(expression[i], values);
    if (result == null || operand == null) return null;
    result = switch (expression[0]) {
      '+' => result + operand,
      '-' => result - operand,
      '*' => result * operand,
      _ => result / operand,
    };
    if (!result.isFinite) return null;
  }
  return result;
}

class _Decoder {
  int count = 0;
  final values = <String, double>{};
  final references = <String>{};

  Never invalid() => throw const FormatException('Invalid inline component');

  void check(bool valid) {
    if (!valid) invalid();
  }

  String text(Object? value, [int limit = 100]) {
    if (value is! String || value.trim().isEmpty || value.length > limit) {
      invalid();
    }
    return value;
  }

  double scalar(dynamic value) {
    if (value is! num || !value.isFinite || value.abs() > 1e12) invalid();
    return value.toDouble();
  }

  List sequence(dynamic value, int max, [int min = 1]) {
    if (value is! List || value.length < min || value.length > max) invalid();
    return value;
  }

  void expression(dynamic value, int depth) {
    check(depth <= 6);
    if (value is List) {
      sequence(value, 9, 3);
      check(const ['+', '-', '*', '/'].contains(value.first));
      check(value.length == 3 || value.first == '+' || value.first == '*');
      for (final argument in value.skip(1)) {
        expression(argument, depth + 1);
      }
    } else if (value is String) {
      references.add(value);
    } else {
      scalar(value);
    }
  }

  void bind(dynamic id, double initial) {
    final name = text(id, 32);
    check(!values.containsKey(name));
    values[name] = initial;
  }

  InlineNode node(dynamic raw, int depth) {
    if (raw is! Map<String, dynamic> || depth > 5 || ++count > 40) invalid();
    if (raw.containsKey('v')) check(depth == 0 && raw['v'] == 1);
    final kind = InlineKind.values
        .firstWhere((k) => k.name == raw['type'], orElse: invalid);
    final children = <InlineNode>[];
    final fields = {'type', 'v'};
    void allow(String keys) => fields.addAll(keys.split(' '));
    for (final key in ['title', 'unit', 'label']) {
      if (raw.containsKey(key)) text(raw[key], key == 'unit' ? 16 : 100);
    }
    void pairs(String key, int max, [int min = 1]) {
      for (final pair in sequence(raw[key], max, min)) {
        sequence(pair, 2, 2);
        text(pair[0]);
        final value = scalar(pair[1]);
        if (kind == InlineKind.donut) check(value >= 0);
      }
    }

    switch (kind) {
      case InlineKind.row:
      case InlineKind.column:
      case InlineKind.grid:
      case InlineKind.group:
      case InlineKind.tabs:
        allow('children');
        for (final child in sequence(raw['children'], 16)) {
          children.add(node(child, depth + 1));
        }
        if (kind == InlineKind.group) allow('title');
        if (kind == InlineKind.grid) {
          allow('columns');
          if (raw.containsKey('columns')) {
            check(const [1, 2, 3, 4].contains(raw['columns']));
          }
        }
        if (kind == InlineKind.tabs) {
          allow('labels');
          final labels = sequence(raw['labels'], 6, 2);
          check(labels.length == children.length);
          for (final label in labels) {
            text(label, 40);
          }
        }
      case InlineKind.markdown:
        allow('text');
        final content = text(raw['text'], 2048);
        // Nested text has no resource loading capability.
        check(!content.contains('!['));
      case InlineKind.bar:
      case InlineKind.line:
      case InlineKind.donut:
        allow('title unit data');
        pairs('data', kind == InlineKind.donut ? 5 : 32,
            kind == InlineKind.line ? 2 : 1);
        if (kind == InlineKind.donut) {
          check((raw['data'] as List).any((p) => (p[1] as num) > 0));
        }
      case InlineKind.metric:
      case InlineKind.progress:
        allow('label value unit');
        text(raw['label']);
        expression(raw['value'], 0);
        if (kind == InlineKind.progress) {
          allow('max');
          check(scalar(raw['max']) > 0);
        }
      case InlineKind.timeline:
        allow('items');
        for (final item in sequence(raw['items'], 20)) {
          sequence(item, 2, 2);
          text(item[0]);
          text(item[1], 400);
        }
      case InlineKind.flowchart:
        allow('steps');
        for (final step in sequence(raw['steps'], 16, 2)) {
          if (step is List) {
            for (final branch in sequence(step, 3, 2)) {
              text(branch);
            }
          } else {
            text(step);
          }
        }
      case InlineKind.segmented:
        allow('id label options');
        text(raw['label']);
        pairs('options', 6, 2);
        bind(raw['id'], scalar(raw['options'][0][1]));
      case InlineKind.slider:
        allow('id label unit');
        text(raw['label']);
        if (raw.containsKey('data')) {
          allow('data');
          pairs('data', 32, 2);
          var index = 0;
          if (raw.containsKey('min')) {
            allow('min max step value');
            final min = scalar(raw['min']);
            final max = scalar(raw['max']);
            final value = scalar(raw['value']);
            check((min == 0 || min == 1) &&
                max - min == raw['data'].length - 1 &&
                (!raw.containsKey('step') || raw['step'] == 1) &&
                value >= min &&
                value <= max &&
                value == value.round());
            index = (value - min).toInt();
          }
          bind(raw['id'], scalar(raw['data'][index][1]));
        } else {
          allow('min max step value');
          final min = scalar(raw['min']);
          final max = scalar(raw['max']);
          final initial = scalar(raw['value']);
          check(max > min && initial >= min && initial <= max);
          if (raw.containsKey('step')) {
            final step = scalar(raw['step']);
            check(step > 0);
            final divisions = (max - min) / step;
            check(divisions >= 1 &&
                divisions <= 10000 &&
                (divisions - divisions.round()).abs() < 1e-7);
            final tick = (initial - min) / step;
            check((tick - tick.round()).abs() < 1e-7);
          }
          bind(raw['id'], initial);
        }
    }
    check(fields.containsAll(raw.keys));
    return InlineNode._(kind, raw, children);
  }
}

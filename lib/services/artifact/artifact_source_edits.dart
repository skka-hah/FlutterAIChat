import 'package:html/dom.dart';

/// Applies edits to the original HTML, preserving all other
/// source, including comments, entity spellings, SVG syntax and line endings.
/// Use nodes from a fragment parsed with generateSpans enabled.
class ArtifactSourceEdits {
  ArtifactSourceEdits(this._source);

  final String _source;
  final _changes = <({int start, int end, String value})>[];

  // package:html normalizes CRLF to LF before it assigns source offsets.
  late final _lineStarts = [
    0,
    for (final match in RegExp(r'\r\n?|\n').allMatches(_source)) match.end,
  ];

  /// Original source offset immediately after this token.
  int endOf(Node node) {
    final end = node.sourceSpan!.end;
    return _lineStarts[end.line] + end.column;
  }

  /// Replaces one opening tag, or the whole element if [end] is supplied.
  void replace(Element element, String value, {int? end}) {
    final start = element.sourceSpan!.start;
    _changes.add((
      start: _lineStarts[start.line] + start.column,
      end: end ?? endOf(element),
      value: value,
    ));
  }

  /// Apply edits in source order, which can differ from parsed tree order.
  String apply() {
    if (_changes.isEmpty) return _source;
    _changes.sort((a, b) => a.start.compareTo(b.start));
    final result = StringBuffer();
    var cursor = 0;
    for (final change in _changes) {
      // An enclosing element may have been removed in the same pass.
      if (change.end <= cursor) continue;
      result
        ..write(_source.substring(cursor, change.start))
        ..write(change.value);
      cursor = change.end;
    }
    return (result..write(_source.substring(cursor))).toString();
  }
}

import 'dart:convert';

import 'package:html/dom.dart';
import 'package:html/parser.dart' as html;

import 'artifact_source_edits.dart';

/// Validated source or a failure the author can correct before saving.
class ArtifactSanitizationResult {
  /// Whether the source may be persisted.
  final bool isValid;

  /// Source with unsupported dependencies removed.
  final String sanitizedSource;

  /// UTF-8 length of the exact source written to storage.
  final int bytes;

  /// Non-fatal changes to the authored markup.
  final List<String> warnings;

  /// Stable validation code for the tool result.
  final String? errorCode;

  /// Concrete correction shown to the model for an invalid document.
  final String? correction;

  const ArtifactSanitizationResult({
    required this.isValid,
    required this.sanitizedSource,
    required this.bytes,
    this.warnings = const <String>[],
    this.errorCode,
    this.correction,
  });

  factory ArtifactSanitizationResult.invalid(String errorCode,
      {String? correction}) {
    return ArtifactSanitizationResult(
      isValid: false,
      sanitizedSource: '',
      bytes: 0,
      errorCode: errorCode,
      correction: correction,
    );
  }
}

/// Validates document structure without interpreting JavaScript.
class ArtifactSourceSanitizer {
  static const int defaultMaxBytes = 200 * 1024;

  const ArtifactSourceSanitizer({
    this.maxBytes = defaultMaxBytes,
  });

  final int maxBytes;

  /// Checks the fragment in its host scope and removes unsupported resources.
  ArtifactSanitizationResult sanitize(
    String source, {
    String toolName = 'create_visualization',
  }) {
    final parser = html.HtmlParser(source, generateSpans: true);
    final fragment = parser.parseFragment();
    // HTML ignores a self-closing slash on a script. Its parsed text may
    // include subsequent markup up to a completely different script's end.
    late final invalidClosures = {
      for (final error in parser.errors)
        if (error.errorCode == 'non-void-element-with-trailing-solidus')
          error.span?.start.offset,
    };
    final edits = ArtifactSourceEdits(source);
    final warnings = <String>{};
    for (final node in fragment.querySelectorAll('script, link')) {
      if (node.localName == 'script' && _hasScriptSource(node)) {
        final end = _scriptEnd(node, source, edits);
        if (end == null ||
            invalidClosures.contains(node.sourceSpan!.start.offset)) {
          return ArtifactSanitizationResult.invalid(
            'unclosed_external_script',
            correction: 'Remove the external script. HTML script elements '
                'need an explicit </script> closing tag. Retry $toolName.',
          );
        }
        edits.replace(node, '', end: end);
        warnings.add('removed_external_script');
        node.remove();
      } else if (_isStylesheet(node)) {
        edits.replace(node, '');
        warnings.add('removed_external_stylesheet');
        node.remove();
      }
    }

    final sanitized = edits.apply();
    if (sanitized.trim().isEmpty) {
      return ArtifactSanitizationResult.invalid('empty_source');
    }
    final bytes = utf8.encode(sanitized).length;
    if (bytes > maxBytes) {
      return ArtifactSanitizationResult.invalid('source_too_large');
    }

    // Template contents aren't part of the live document. Drop them only
    // from this validation tree, never from the source we return.
    for (final template in fragment.querySelectorAll('template')) {
      template.nodes.clear();
    }
    final ids = <String>{'artifact-root'};
    for (final node in fragment.querySelectorAll('[id]')) {
      final id = node.id;
      if (id.isEmpty || ids.add(id)) continue;
      final label = id.length <= 80 ? ' "$id"' : '';
      return ArtifactSanitizationResult.invalid(
        'duplicate_element_id',
        correction: id == 'artifact-root'
            ? 'The host already provides #artifact-root. Remove the duplicate '
                'id from your fragment and retry $toolName.'
            : 'Duplicate element id$label in HTML or SVG. Give each element '
                'a unique id, update the references and retry $toolName.',
      );
    }

    return ArtifactSanitizationResult(
      isValid: true,
      sanitizedSource: sanitized,
      bytes: bytes,
      warnings: warnings.toList(),
    );
  }

  static bool _isStylesheet(Element node) {
    if (node.localName != 'link' || !node.attributes.containsKey('href')) {
      return false;
    }
    final rel = node.attributes['rel']?.toLowerCase() ?? '';
    return rel.split(RegExp(r'\s+')).contains('stylesheet');
  }

  static const _svg = 'http://www.w3.org/2000/svg';

  static bool _hasScriptSource(Element script) =>
      script.attributes.containsKey('src') ||
      (script.namespaceUri == _svg &&
          (script.attributes.containsKey('href') ||
              script.attributes.keys
                  .any((key) => key.toString() == 'xlink:href')));

  // package:html does not populate endSourceSpan on script elements. Only
  // accept a closing tag immediately after the parsed script content. Never
  // scan forward into another element looking for a replacement boundary.
  static int? _scriptEnd(
      Element script, String source, ArtifactSourceEdits edits) {
    final contentEnd = edits.endOf(script.nodes.lastOrNull ?? script);
    final close = _scriptClose.matchAsPrefix(source, contentEnd);
    if (close != null) return close.end;
    if (script.namespaceUri == _svg &&
        script.nodes.isEmpty &&
        script.sourceSpan!.text.endsWith('/>')) {
      return contentEnd;
    }
    return null;
  }

  static final _scriptClose = RegExp(r'</script\s*/?>', caseSensitive: false);
}

import '../contract/answer_ui_core_types.dart';
import '../language/parser.dart';
import '../runtime/evaluator.dart';
import 'component_spec.dart';

/// Projects an Answer UI program or resolved tree into clean, readable plain text
/// for clipboard copy, TTS read-aloud, excerpts, and branch quoting.
class UiTextProjector {
  const UiTextProjector({
    required this.catalog,
    this.parser = const UiStreamingParser(),
    this.strings = const AnswerUiStrings.zh(),
  });

  final UiComponentCatalog catalog;
  final UiStreamingParser parser;
  final AnswerUiStrings strings;

  String projectSource(String source, {AnswerUiPhotoResolver? media}) {
    final program = parser.parse(source, streaming: false);
    final evaluator = UiEvaluator(catalog: catalog);
    final initialState = evaluator.evaluateInitialStates(program);
    final tree = evaluator.evaluate(
      program,
      state: initialState,
      streaming: false,
    );
    if (tree.root == null) return strings.unavailableBlock;
    return projectNode(tree.root!, state: initialState, media: media);
  }

  String projectNode(
    UiResolvedNode node, {
    Map<String, Object?> state = const <String, Object?>{},
    AnswerUiPhotoResolver? media,
  }) {
    final lines = <String>[];
    _collect(node, state, media, lines);
    return lines.where((l) => l.trim().isNotEmpty).join('\n');
  }

  void _collect(
    UiResolvedNode node,
    Map<String, Object?> state,
    AnswerUiPhotoResolver? media,
    List<String> out,
  ) {
    switch (node) {
      case UiResolvedPending():
        return;
      case UiResolvedFallback(:final text):
        out.add(text);
        return;
      case UiResolvedElement(:final spec, :final props, :final children):
        String str(String key) => (props[key]?.toString() ?? '').trim();
        switch (spec.name) {
          case 'Title':
          case 'Text':
          case 'Caption':
          case 'Markdown':
            out.add(str('text'));
          case 'Badge':
            out.add(str('label'));
          case 'Callout':
            final title = str('title');
            final body = str('body');
            out.add(title.isEmpty ? body : '$title：$body');
          case 'Metric':
            final unit = str('unit');
            final delta = str('delta');
            final value = _formatScalar(props['value']);
            final suffix = [
              if (unit.isNotEmpty) unit,
              if (delta.isNotEmpty) '($delta)',
            ].join(' ');
            out.add('${str('label')} · $value${suffix.isEmpty ? '' : ' $suffix'}');
          case 'Progress':
            final value = _formatScalar(props['value']);
            final max = _formatScalar(props['max']);
            final unit = str('unit');
            out.add(
                '${str('label')} · $value / $max${unit.isEmpty ? '' : ' $unit'}');
          case 'KeyValue':
            final items = props['items'];
            if (items is List) {
              for (final pair in items) {
                if (pair is List && pair.length >= 2) {
                  out.add('${pair[0]}：${pair[1]}');
                }
              }
            }
          case 'MediaCard':
            final title = str('title');
            final badge = str('badge');
            out.add(badge.isEmpty ? title : '$title [$badge]');
            final subtitle = str('subtitle');
            if (subtitle.isNotEmpty) out.add(subtitle);
            final summary = str('summary');
            if (summary.isNotEmpty) out.add(summary);
            final specs = props['specs'];
            if (specs is List) {
              for (final pair in specs) {
                if (pair is List && pair.length >= 2) {
                  out.add('- ${pair[0]}：${pair[1]}');
                }
              }
            }
          case 'Photo':
            final caption = str('caption');
            final id = str('id');
            final resolved = media?.resolvePhoto(id);
            if (caption.isNotEmpty) out.add(caption);
            if (resolved != null && resolved.sourceLabel.isNotEmpty) {
              out.add('${strings.photoSourcePrefix}${resolved.sourceLabel}');
            }
          case 'PhotoGallery':
            final photos = props['photos'];
            if (photos is List) {
              for (final item in photos) {
                if (item is List && item.length >= 2) {
                  out.add(item[1].toString());
                }
              }
            }
          case 'DataTable':
            final title = str('title');
            if (title.isNotEmpty) out.add(title);
            final cols = props['columns'];
            if (cols is List && cols.isNotEmpty) {
              out.add(cols.map((c) => c.toString()).join(' | '));
            }
            final rows = props['rows'];
            if (rows is List) {
              for (final row in rows) {
                if (row is List) {
                  out.add(row.map(_formatScalar).join(' | '));
                }
              }
            }
          case 'CompareView':
            final items = props['items'];
            if (items is List) {
              for (final entry in items) {
                if (entry is Map) {
                  final t = entry['title']?.toString() ?? '';
                  final b = entry['badge']?.toString() ?? '';
                  if (t.isNotEmpty) out.add(b.isEmpty ? t : '$t [$b]');
                  final specs = entry['specs'];
                  if (specs is List) {
                    for (final pair in specs) {
                      if (pair is List && pair.length >= 2) {
                        out.add('- ${pair[0]}：${pair[1]}');
                      }
                    }
                  }
                }
              }
            }
          case 'Checklist':
            final title = str('title');
            if (title.isNotEmpty) out.add(title);
            final items = props['items'];
            if (items is List) {
              for (final item in items) {
                if (item is List && item.isNotEmpty) {
                  final done = item.length >= 3 && item[2] == true;
                  final detail =
                      item.length >= 2 && item[1] != null ? ' — ${item[1]}' : '';
                  out.add('${done ? '[x]' : '[ ]'} ${item[0]}$detail');
                } else {
                  out.add('[ ] $item');
                }
              }
            }
          case 'Accordion':
            final items = props['items'];
            if (items is List) {
              for (final entry in items) {
                if (entry is List && entry.length >= 2) {
                  out.add(entry[0].toString());
                  final body = entry[1];
                  if (body is UiResolvedNode) {
                    _collect(body, state, media, out);
                  } else {
                    out.add(body.toString());
                  }
                }
              }
            }
          case 'Tabs':
            final labels = props['labels'] is List ? props['labels'] as List : const [];
            for (var i = 0; i < children.length; i++) {
              if (i < labels.length) out.add(labels[i].toString());
              _collect(children[i], state, media, out);
            }
          case 'Quiz':
            out.add(str('question'));
            final options = props['options'];
            if (options is List) {
              for (var i = 0; i < options.length; i++) {
                out.add('${i + 1}. ${options[i]}');
              }
            }
          case 'Flashcard':
            out.add('${str('front')} → ${str('back')}');
          case 'BarChart':
          case 'LineChart':
          case 'DonutChart':
            final title = str('title');
            if (title.isNotEmpty) out.add(title);
            final unit = str('unit');
            final data = props['data'];
            if (data is List) {
              for (final pair in data) {
                if (pair is List && pair.length >= 2) {
                  final v = _formatScalar(pair[1]);
                  out.add('${pair[0]} · $v${unit.isEmpty ? '' : ' $unit'}');
                }
              }
            }
          case 'Timeline':
            final items = props['items'];
            if (items is List) {
              for (final item in items) {
                if (item is List && item.length >= 2) {
                  final detail =
                      item.length >= 3 && item[2] != null ? '：${item[2]}' : '';
                  out.add('${item[0]} · ${item[1]}$detail');
                }
              }
            }
          case 'Flowchart':
            final steps = props['steps'];
            if (steps is List) {
              String formatStep(Object? item) {
                if (item is List) {
                  if (item.length == 2 &&
                      item[0] is! List &&
                      item[1] is List) {
                    return '${item[0]}：${formatStep(item[1])}';
                  }
                  return item.map(formatStep).where((s) => s.isNotEmpty).join(' / ');
                }
                return item?.toString().trim() ?? '';
              }

              out.add(steps
                  .map(formatStep)
                  .where((s) => s.isNotEmpty)
                  .join(' → '));
            }
          case 'Slider':
          case 'Segmented':
          case 'Toggle':
          case 'NumberInput':
          case 'Select':
            final label = str('label');
            final binding = props['state'];
            final current =
                binding is UiStateBinding ? state[binding.name] : null;
            final unit = str('unit');
            if (current != null) {
              out.add(
                  '$label · ${_formatScalar(current)}${unit.isEmpty ? '' : ' $unit'}');
            } else if (label.isNotEmpty) {
              out.add(label);
            }
          case 'Card':
            final title = str('title');
            final subtitle = str('subtitle');
            if (title.isNotEmpty) out.add(title);
            if (subtitle.isNotEmpty) out.add(subtitle);
            for (final child in children) {
              _collect(child, state, media, out);
            }
          case 'EmbedVisualization':
            final caption = str('caption');
            if (caption.isNotEmpty) out.add(caption);
          default:
            for (final child in children) {
              _collect(child, state, media, out);
            }
        }
    }
  }

  static String _formatScalar(Object? value) {
    if (value == null) return '—';
    if (value is double) {
      if (!value.isFinite) return '—';
      if (value == value.roundToDouble() && value.abs() < 1e12) {
        return value.toInt().toString();
      }
      return value.toStringAsFixed(4).replaceFirst(RegExp(r'\.?0+$'), '');
    }
    return value.toString();
  }
}

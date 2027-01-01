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

  String projectSource(
    String source, {
    AnswerUiPhotoResolver? media,
    AnswerUiGeoResolver? geo,
  }) {
    final program = parser.parse(source, streaming: false);
    final evaluator = UiEvaluator(catalog: catalog);
    final initialState = evaluator.evaluateInitialStates(program);
    final tree = evaluator.evaluate(
      program,
      state: initialState,
      streaming: false,
    );
    if (tree.root == null) return strings.unavailableBlock;
    return projectNode(
      tree.root!,
      state: initialState,
      media: media,
      geo: geo,
    );
  }

  String projectNode(
    UiResolvedNode node, {
    Map<String, Object?> state = const <String, Object?>{},
    AnswerUiPhotoResolver? media,
    AnswerUiGeoResolver? geo,
  }) {
    final lines = <String>[];
    _collect(node, state, media, geo, lines);
    return lines.where((l) => l.trim().isNotEmpty).join('\n');
  }

  void _collect(
    UiResolvedNode node,
    Map<String, Object?> state,
    AnswerUiPhotoResolver? media,
    AnswerUiGeoResolver? geo,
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
          case 'MapView':
            _projectMapView(props, geo, out);
          case 'PlaceCard':
            _projectPlaceCard(props, geo, out);
          case 'Accordion':
            final items = props['items'];
            if (items is List) {
              for (final entry in items) {
                if (entry is List && entry.length >= 2) {
                  out.add(entry[0].toString());
                  final body = entry[1];
                  if (body is UiResolvedNode) {
                    _collect(body, state, media, geo, out);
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
              _collect(children[i], state, media, geo, out);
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
              _collect(child, state, media, geo, out);
            }
          case 'EmbedVisualization':
            final caption = str('caption');
            if (caption.isNotEmpty) out.add(caption);
          default:
            for (final child in children) {
              _collect(child, state, media, geo, out);
            }
        }
    }
  }

  void _projectMapView(
    Map<String, Object?> props,
    AnswerUiGeoResolver? geo,
    List<String> out,
  ) {
    final title = (props['title']?.toString() ?? '').trim();
    if (title.isNotEmpty) out.add(title);

    final sources = <String>{};

    final rawRoutes = props['routes'];
    if (rawRoutes is List) {
      var routeCount = 0;
      for (final entry in rawRoutes) {
        if (routeCount >= 8) break;
        AnswerUiRouteAsset? resolved;
        String label = '';
        String modeRaw = '';
        if (entry is String && entry.trim().isNotEmpty) {
          resolved = geo?.resolveRoute(entry.trim());
          label = resolved?.label ?? '';
        } else if (entry is Map) {
          final id = (entry['id'] ?? entry['routeId'])?.toString().trim() ?? '';
          if (id.isNotEmpty) resolved = geo?.resolveRoute(id);
          label = (entry['label'] ?? entry['title'] ?? resolved?.label ?? '')
              .toString()
              .trim();
          modeRaw = (entry['mode'] ?? '').toString().trim();
        }
        if (resolved != null && resolved.sourceLabel.trim().isNotEmpty) {
          sources.add(resolved.sourceLabel.trim());
        }
        final mode = modeRaw.isNotEmpty
            ? AnswerUiNavigationMode.parse(modeRaw)
            : (resolved?.mode ?? AnswerUiNavigationMode.auto);
        final details = <String>[
          if (strings.formatNavMode(mode).isNotEmpty)
            strings.formatNavMode(mode),
          if (strings.formatDistance(resolved?.distanceMeters).isNotEmpty)
            strings.formatDistance(resolved?.distanceMeters),
          if (strings.formatDuration(resolved?.durationSeconds).isNotEmpty)
            strings.formatDuration(resolved?.durationSeconds),
        ];
        if (label.isNotEmpty || details.isNotEmpty) {
          final heading = label.isNotEmpty ? label : details.first;
          final detailSuffix =
              details.isEmpty ? '' : '（${details.join(' · ')}）';
          out.add('${strings.mapRoutePrefix}$heading$detailSuffix');
          routeCount++;
        }
      }
    }

    final rawPlaces = props['places'];
    if (rawPlaces is List) {
      var idx = 0;
      for (final entry in rawPlaces) {
        if (idx >= 30) break;
        AnswerUiPlaceAsset? resolved;
        String name = '';
        String day = '';
        String address = '';
        String openHours = '';
        String note = '';

        if (entry is String && entry.trim().isNotEmpty) {
          final trimmed = entry.trim();
          resolved = geo?.resolvePlace(trimmed);
          name = resolved?.name ?? trimmed;
          day = resolved?.day ?? '';
          address = resolved?.address ?? '';
          openHours = resolved?.openHours ?? '';
          note = resolved?.note ?? '';
        } else if (entry is Map) {
          final id = (entry['id'] ?? entry['placeId'] ?? entry['place'])
                  ?.toString()
                  .trim() ??
              '';
          if (id.isNotEmpty) resolved = geo?.resolvePlace(id);
          final inlineName =
              (entry['title'] ?? entry['name'] ?? entry['label'] ?? '')
                  .toString()
                  .trim();
          name = inlineName.isNotEmpty
              ? inlineName
              : (resolved?.name ?? '');
          day = (entry['day'] ?? resolved?.day ?? '').toString().trim();
          final inlineAddress = (entry['address'] ?? '').toString().trim();
          address = (resolved?.verified == true && resolved!.address.isNotEmpty)
              ? resolved.address
              : inlineAddress;
          openHours =
              (entry['openHours'] ?? resolved?.openHours ?? '').toString().trim();
          note = (entry['note'] ?? resolved?.note ?? '').toString().trim();
        }
        if (resolved != null && resolved.sourceLabel.trim().isNotEmpty) {
          sources.add(resolved.sourceLabel.trim());
        }
        if (name.isEmpty) continue;
        idx++;
        final dayPart = day.isNotEmpty ? '（$day）' : '';
        final extras = <String>[
          if (address.isNotEmpty) address,
          if (openHours.isNotEmpty) '${strings.mapHoursPrefix}$openHours',
          if (note.isNotEmpty) note,
        ];
        final extraPart = extras.isEmpty
            ? ''
            : (dayPart.isNotEmpty
                ? '· ${extras.join(' · ')}'
                : ' · ${extras.join(' · ')}');
        out.add('$idx. $name$dayPart$extraPart');
      }
    }

    if (sources.isNotEmpty) {
      out.add('${strings.placeSourcePrefix}${sources.join(' / ')}');
    }
  }

  void _projectPlaceCard(
    Map<String, Object?> props,
    AnswerUiGeoResolver? geo,
    List<String> out,
  ) {
    final placeId = (props['place']?.toString() ?? '').trim();
    final resolved = placeId.isNotEmpty ? geo?.resolvePlace(placeId) : null;

    final inlineTitle = (props['title']?.toString() ?? '').trim();
    final title = inlineTitle.isNotEmpty ? inlineTitle : (resolved?.name ?? '');
    final inlineCategory = (props['category']?.toString() ?? '').trim();
    final category = inlineCategory.isNotEmpty
        ? inlineCategory
        : [
            if ((resolved?.category ?? '').isNotEmpty) resolved!.category,
            if ((resolved?.rating ?? '').isNotEmpty) resolved!.rating,
          ].join(' · ');

    if (title.isNotEmpty) {
      out.add(category.isEmpty ? title : '$title [$category]');
    }

    final inlineAddress = (props['address']?.toString() ?? '').trim();
    final address = (resolved?.verified == true && resolved!.address.isNotEmpty)
        ? resolved.address
        : inlineAddress;
    if (address.isNotEmpty) {
      out.add('${strings.mapAddressPrefix}$address');
    }

    final meta = props['meta'];
    var hasHoursInMeta = false;
    if (meta is List) {
      var count = 0;
      for (final pair in meta) {
        if (count >= 4) break;
        if (pair is List && pair.length >= 2) {
          final k = pair[0].toString().trim();
          final v = _formatScalar(pair[1]);
          if (k.isNotEmpty) {
            if (k.contains('营业') || k.toLowerCase().contains('hour')) {
              hasHoursInMeta = true;
            }
            out.add('- $k：$v');
            count++;
          }
        }
      }
    }
    if (!hasHoursInMeta && (resolved?.openHours ?? '').trim().isNotEmpty) {
      out.add('${strings.mapHoursPrefix}${resolved!.openHours.trim()}');
    }

    final summary = (props['summary']?.toString() ?? '').trim();
    if (summary.isNotEmpty) {
      out.add(summary);
    } else if ((resolved?.note ?? '').trim().isNotEmpty) {
      out.add(resolved!.note.trim());
    }

    if (resolved != null && resolved.sourceLabel.trim().isNotEmpty) {
      out.add('${strings.placeSourcePrefix}${resolved.sourceLabel.trim()}');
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

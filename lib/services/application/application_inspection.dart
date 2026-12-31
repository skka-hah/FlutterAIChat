/// Immutable logical-pixel bounding rectangle reported by sandbox inspection.
typedef ApplicationRect = ({double x, double y, double w, double h});

ApplicationRect _parseRect(Object? raw) {
  if (raw is! Map) {
    return (x: 0, y: 0, w: 0, h: 0);
  }
  return (
    x: _finiteDouble(raw['x'] ?? raw['left']),
    y: _finiteDouble(raw['y'] ?? raw['top']),
    w: _finiteDouble(raw['w'] ?? raw['width']),
    h: _finiteDouble(raw['h'] ?? raw['height']),
  );
}

Map<String, double> _rectToJson(ApplicationRect rect) => {
      'x': rect.x,
      'y': rect.y,
      'w': rect.w,
      'h': rect.h,
    };

double _finiteDouble(Object? raw) {
  if (raw is num && raw.isFinite) {
    return (raw.toDouble() * 10).round() / 10;
  }
  return 0;
}

int _nonNegativeInt(Object? raw) {
  if (raw is int) return raw < 0 ? 0 : raw;
  if (raw is num && raw.isFinite) {
    final value = raw.round();
    return value < 0 ? 0 : value;
  }
  return 0;
}

String _sanitizeBoundedText(Object? raw, {required int maxChars}) {
  if (raw is! String) return '';
  var text = raw
      .replaceAll(
        RegExp(r'[\u0000-\u001F\u007F-\u009F\u202A-\u202E\u2066-\u2069]'),
        ' ',
      )
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();
  if (text.isEmpty) return '';
  text = _redactPaths(text);
  final runes = text.runes;
  if (runes.length > maxChars) {
    return '${String.fromCharCodes(runes.take(maxChars - 1))}…';
  }
  return text;
}

String _redactPaths(String text) {
  var result = text.replaceAll(
    RegExp(r'(?:file|content)://[^\s)]+'),
    '<sandbox>',
  );
  result = result.replaceAll(
    RegExp(
      r'/(?:private/)?(?:Users|var|data|storage|home|sdcard|mnt|android_asset)/[^\s:)]+',
    ),
    '<sandbox>',
  );
  return result;
}

String _formatNumber(double value) {
  final rounded = (value * 10).round() / 10;
  return rounded == rounded.truncateToDouble()
      ? '${rounded.toInt()}'
      : '$rounded';
}

String _formatRect(ApplicationRect rect) =>
    '(${_formatNumber(rect.x)},${_formatNumber(rect.y)} '
    '${_formatNumber(rect.w)}x${_formatNumber(rect.h)})';

/// A layout or touch-target defect detected inside a rendered application.
class ApplicationLayoutIssue {
  const ApplicationLayoutIssue({
    required this.kind,
    required this.label,
    required this.tag,
    required this.rect,
    required this.detail,
  });

  static const String kindCapsuleOverlap = 'capsule_overlap';
  static const String kindOffscreenClip = 'offscreen_clip';
  static const String kindSmallTouchTarget = 'small_touch_target';

  static const Set<String> knownKinds = {
    kindCapsuleOverlap,
    kindOffscreenClip,
    kindSmallTouchTarget,
  };

  /// Issue category: `'capsule_overlap'`, `'offscreen_clip'`, or
  /// `'small_touch_target'`.
  final String kind;

  /// Human-readable label of the affected element, if available.
  final String label;

  /// Lowercase HTML tag name (e.g. `'button'`, `'input'`).
  final String tag;

  /// Bounding box of the element in viewport logical pixels.
  final ApplicationRect rect;

  /// Compact explanation of the issue.
  final String detail;

  /// Builds from a decoded JSON map, sanitizing and bounding all text fields.
  factory ApplicationLayoutIssue.fromJson(Map<String, dynamic> json) {
    final rawKind = json['kind'];
    final kind = rawKind is String && knownKinds.contains(rawKind)
        ? rawKind
        : kindOffscreenClip;
    return ApplicationLayoutIssue(
      kind: kind,
      label: _sanitizeBoundedText(json['label'], maxChars: 80),
      tag: _sanitizeBoundedText(json['tag'], maxChars: 32).toLowerCase(),
      rect: _parseRect(json['rect']),
      detail: _sanitizeBoundedText(json['detail'], maxChars: 160),
    );
  }

  /// Safely parses an untrusted wire object, returning `null` if malformed.
  static ApplicationLayoutIssue? tryFromJson(Object? raw) {
    if (raw is! Map) return null;
    final kind = raw['kind'];
    if (kind is! String || !knownKinds.contains(kind)) return null;
    return ApplicationLayoutIssue.fromJson(
      Map<String, dynamic>.from(raw),
    );
  }

  Map<String, dynamic> toJson() => {
        'kind': kind,
        'label': label,
        'tag': tag,
        'rect': _rectToJson(rect),
        'detail': detail,
      };

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is ApplicationLayoutIssue &&
          other.kind == kind &&
          other.label == label &&
          other.tag == tag &&
          other.rect == rect &&
          other.detail == detail;

  @override
  int get hashCode => Object.hash(kind, label, tag, rect, detail);

  @override
  String toString() =>
      'ApplicationLayoutIssue($kind, <$tag> "$label", ${_formatRect(rect)}, $detail)';
}

/// Snapshot of a visible interactive control discovered in `#artifact-root`.
class ApplicationControlSnapshot {
  const ApplicationControlSnapshot({
    required this.selector,
    required this.tag,
    required this.role,
    required this.label,
    required this.rect,
    this.disabled = false,
  });

  /// Compact CSS selector targeting this control.
  final String selector;

  /// Lowercase HTML tag name.
  final String tag;

  /// Explicit ARIA role if set, otherwise empty string.
  final String role;

  /// Accessible label or visible text excerpt.
  final String label;

  /// Bounding box in viewport logical pixels.
  final ApplicationRect rect;

  /// Whether the control is disabled or `aria-disabled="true"`.
  final bool disabled;

  factory ApplicationControlSnapshot.fromJson(Map<String, dynamic> json) {
    return ApplicationControlSnapshot(
      selector: _sanitizeBoundedText(json['selector'], maxChars: 120),
      tag: _sanitizeBoundedText(json['tag'], maxChars: 32).toLowerCase(),
      role: _sanitizeBoundedText(json['role'], maxChars: 32).toLowerCase(),
      label: _sanitizeBoundedText(json['label'], maxChars: 80),
      rect: _parseRect(json['rect']),
      disabled: json['disabled'] == true,
    );
  }

  static ApplicationControlSnapshot? tryFromJson(Object? raw) {
    if (raw is! Map) return null;
    final tag = _sanitizeBoundedText(raw['tag'], maxChars: 32).toLowerCase();
    final selector = _sanitizeBoundedText(raw['selector'], maxChars: 120);
    if (tag.isEmpty && selector.isEmpty) return null;
    return ApplicationControlSnapshot.fromJson(
      Map<String, dynamic>.from(raw),
    );
  }

  Map<String, dynamic> toJson() => {
        'selector': selector,
        'tag': tag,
        'role': role,
        'label': label,
        'rect': _rectToJson(rect),
        'disabled': disabled,
      };

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is ApplicationControlSnapshot &&
          other.selector == selector &&
          other.tag == tag &&
          other.role == role &&
          other.label == label &&
          other.rect == rect &&
          other.disabled == disabled;

  @override
  int get hashCode => Object.hash(selector, tag, role, label, rect, disabled);

  @override
  String toString() =>
      'ApplicationControlSnapshot($selector, <$tag>, "$label", disabled: $disabled)';
}

/// Bounded DOM, layout, rendering, and console diagnostic snapshot of a
/// running standalone application.
class ApplicationInspectionReport {
  const ApplicationInspectionReport({
    required this.viewportWidth,
    required this.viewportHeight,
    required this.isBlank,
    required this.canvasCount,
    required this.webglActive,
    required this.interactiveCount,
    this.issues = const [],
    this.controls = const [],
    this.consoleErrors = const [],
    this.textExcerpt = '',
    this.actionResults = const [],
  });

  static const int maxIssues = 20;
  static const int maxControls = 30;
  static const int maxConsoleErrors = 10;
  static const int maxConsoleErrorLength = 240;
  static const int maxTextExcerptLength = 600;
  static const int maxActionResults = 12;

  /// Current sandbox viewport width in logical pixels.
  final double viewportWidth;

  /// Current sandbox viewport height in logical pixels.
  final double viewportHeight;

  /// True when `#artifact-root` has no visible non-empty text, canvas, svg,
  /// or image with positive area.
  final bool isBlank;

  /// Number of visible `<canvas>` elements with positive area.
  final int canvasCount;

  /// Whether at least one visible canvas holds an active, non-lost WebGL context.
  final bool webglActive;

  /// Total visible interactive controls observed during the bounded scan.
  final int interactiveCount;

  /// Detected layout and touch-target issues (bounded to <= 20).
  final List<ApplicationLayoutIssue> issues;

  /// Visible interactive control snapshots (bounded to <= 30).
  final List<ApplicationControlSnapshot> controls;

  /// Recent `console.error` entries captured in the sandbox (bounded to <= 10).
  final List<String> consoleErrors;

  /// Collapsed visible text excerpt from `#artifact-root` (bounded to <= 600 chars).
  final String textExcerpt;

  /// Optional per-step summaries when produced by an interaction sequence.
  final List<String> actionResults;

  factory ApplicationInspectionReport.fromJson(Map<String, dynamic> json) {
    final parsedIssues = <ApplicationLayoutIssue>[];
    final rawIssues = json['issues'];
    if (rawIssues is List) {
      for (final item in rawIssues) {
        if (parsedIssues.length >= maxIssues) break;
        final issue = ApplicationLayoutIssue.tryFromJson(item);
        if (issue != null) parsedIssues.add(issue);
      }
    }

    final parsedControls = <ApplicationControlSnapshot>[];
    final rawControls = json['controls'];
    if (rawControls is List) {
      for (final item in rawControls) {
        if (parsedControls.length >= maxControls) break;
        final control = ApplicationControlSnapshot.tryFromJson(item);
        if (control != null) parsedControls.add(control);
      }
    }

    final parsedErrors = <String>[];
    final rawErrors = json['consoleErrors'];
    if (rawErrors is List) {
      for (final item in rawErrors) {
        if (parsedErrors.length >= maxConsoleErrors) break;
        final text = _sanitizeBoundedText(
          item,
          maxChars: maxConsoleErrorLength,
        );
        if (text.isNotEmpty) {
          parsedErrors.add(text);
        }
      }
    }

    final parsedActions = <String>[];
    final rawActions = json['actionResults'];
    if (rawActions is List) {
      for (final item in rawActions) {
        if (parsedActions.length >= maxActionResults) break;
        final text = _sanitizeBoundedText(item, maxChars: 160);
        if (text.isNotEmpty) parsedActions.add(text);
      }
    }

    return ApplicationInspectionReport(
      viewportWidth: _finiteDouble(json['viewportWidth']),
      viewportHeight: _finiteDouble(json['viewportHeight']),
      isBlank: json['isBlank'] == true,
      canvasCount: _nonNegativeInt(json['canvasCount']),
      webglActive: json['webglActive'] == true,
      interactiveCount: _nonNegativeInt(json['interactiveCount']),
      issues: List<ApplicationLayoutIssue>.unmodifiable(parsedIssues),
      controls: List<ApplicationControlSnapshot>.unmodifiable(parsedControls),
      consoleErrors: List<String>.unmodifiable(parsedErrors),
      textExcerpt: _sanitizeBoundedText(
        json['textExcerpt'],
        maxChars: maxTextExcerptLength,
      ),
      actionResults: List<String>.unmodifiable(parsedActions),
    );
  }

  Map<String, dynamic> toJson() => {
        'viewportWidth': viewportWidth,
        'viewportHeight': viewportHeight,
        'isBlank': isBlank,
        'canvasCount': canvasCount,
        'webglActive': webglActive,
        'interactiveCount': interactiveCount,
        'issues': issues
            .take(maxIssues)
            .map((e) => e.toJson())
            .toList(growable: false),
        'controls': controls
            .take(maxControls)
            .map((e) => e.toJson())
            .toList(growable: false),
        'consoleErrors':
            consoleErrors.take(maxConsoleErrors).toList(growable: false),
        'textExcerpt': textExcerpt,
        'actionResults':
            actionResults.take(maxActionResults).toList(growable: false),
      };

  /// Formats a compact, structured diagnostic block safe to append to a chat
  /// draft or project into planner context.
  String formatForAssistant({
    required String title,
    required String sourcePath,
    bool includeScreenshotHint = false,
  }) {
    final safeTitle = _sanitizeBoundedText(title, maxChars: 80);
    final safePath = _redactPaths(sourcePath.trim());
    final buf = StringBuffer()
      ..writeln('Application inspection: "$safeTitle" ($safePath)')
      ..writeln(
        'Status: viewport=${_formatNumber(viewportWidth)}x'
        '${_formatNumber(viewportHeight)}, '
        'blank=${isBlank ? 'yes' : 'no'}, '
        'canvas=$canvasCount, '
        'webgl=${webglActive ? 'active' : 'inactive'}, '
        'interactive=$interactiveCount',
      );

    if (isBlank) {
      buf.writeln(
        'Warning: #artifact-root rendered blank (no visible text, canvas, svg, or image).',
      );
    }

    if (actionResults.isNotEmpty) {
      buf.writeln('Actions (${actionResults.length}):');
      for (final step in actionResults.take(maxActionResults)) {
        buf.writeln('- $step');
      }
    }

    if (issues.isEmpty) {
      buf.writeln('Layout issues: none');
    } else {
      buf.writeln('Layout issues (${issues.length}):');
      for (final issue in issues.take(maxIssues)) {
        final labelPart = issue.label.isEmpty ? '' : ' "${issue.label}"';
        buf.writeln(
          '- [${issue.kind}] <${issue.tag}>$labelPart '
          '${_formatRect(issue.rect)}: ${issue.detail}',
        );
      }
    }

    if (consoleErrors.isEmpty) {
      buf.writeln('Console errors: none');
    } else {
      buf.writeln('Console errors (${consoleErrors.length}):');
      for (final err in consoleErrors.take(maxConsoleErrors)) {
        buf.writeln('- $err');
      }
    }

    if (controls.isEmpty) {
      buf.writeln('Visible controls: none');
    } else {
      buf.writeln('Visible controls (${controls.length}):');
      for (final control in controls.take(maxControls)) {
        final rolePart = control.role.isEmpty ? '' : ' role=${control.role}';
        final labelPart = control.label.isEmpty ? '' : ' "${control.label}"';
        final disabledPart = control.disabled ? ' [disabled]' : '';
        buf.writeln(
          '- ${control.selector} (<${control.tag}>$rolePart)$labelPart '
          '${_formatRect(control.rect)}$disabledPart',
        );
      }
    }

    if (textExcerpt.isNotEmpty) {
      buf.writeln('Text excerpt: $textExcerpt');
    }

    if (includeScreenshotHint) {
      buf.writeln(
        'Note: A rendered screenshot is attached alongside this inspection report for visual verification.',
      );
    }

    return buf.toString().trimRight();
  }
}

/// Validated single automation step for `window.__interactArtifact`.
class ApplicationInteractionStep {
  const ApplicationInteractionStep({
    required this.type,
    this.target,
    this.value,
    this.fromX,
    this.fromY,
    this.toX,
    this.toY,
    this.ms,
  });

  static const String typeTap = 'tap';
  static const String typeInput = 'input';
  static const String typeDrag = 'drag';
  static const String typeWait = 'wait';

  static const Set<String> supportedTypes = {
    typeTap,
    typeInput,
    typeDrag,
    typeWait,
  };

  static const int defaultMaxSteps = 6;
  static const int minWaitMs = 50;
  static const int maxWaitMs = 1500;
  static const int defaultWaitMs = 250;
  static const int maxTargetLength = 200;
  static const int maxInputValueLength = 2000;
  static const double maxCoordinateValue = 10000;

  /// Action type: `'tap'`, `'input'`, `'drag'`, or `'wait'`.
  final String type;

  /// CSS selector or accessible text/aria-label for `tap`, `input`, or `drag`.
  final String? target;

  /// Text value for `input`.
  final String? value;

  /// Drag start/end coordinates (normalized `0..1` or logical pixels).
  final double? fromX;
  final double? fromY;
  final double? toX;
  final double? toY;

  /// Wait duration in milliseconds (clamped `50..1500`).
  final int? ms;

  /// Strictly validates a raw list of interaction steps, returning either the
  /// validated list or a concise error message.
  static ({List<ApplicationInteractionStep>? steps, String? error}) parseList(
    Object? raw, {
    int maxSteps = defaultMaxSteps,
  }) {
    final limit = maxSteps < 1 ? 1 : maxSteps;
    if (raw is! List || raw.isEmpty) {
      return (steps: null, error: 'steps must be a non-empty list.');
    }
    if (raw.length > limit) {
      return (
        steps: null,
        error: 'steps cannot exceed $limit items (got ${raw.length}).',
      );
    }

    final parsed = <ApplicationInteractionStep>[];
    for (var i = 0; i < raw.length; i++) {
      final item = raw[i];
      if (item is! Map) {
        return (steps: null, error: 'steps[$i] must be an object.');
      }
      final type = item['type'];
      if (type is! String || !supportedTypes.contains(type)) {
        return (
          steps: null,
          error: 'steps[$i].type must be one of: tap, input, drag, wait.',
        );
      }

      switch (type) {
        case typeTap:
          final target = _validateTarget(item['target']);
          if (target == null) {
            return (
              steps: null,
              error: 'steps[$i].target must be a non-empty string '
                  '(<= $maxTargetLength chars) for tap.',
            );
          }
          parsed.add(ApplicationInteractionStep(type: typeTap, target: target));

        case typeInput:
          final target = _validateTarget(item['target']);
          if (target == null) {
            return (
              steps: null,
              error: 'steps[$i].target must be a non-empty string '
                  '(<= $maxTargetLength chars) for input.',
            );
          }
          final rawValue = item['value'];
          if (rawValue is! String || rawValue.length > maxInputValueLength) {
            return (
              steps: null,
              error: 'steps[$i].value must be a string '
                  '(<= $maxInputValueLength chars) for input.',
            );
          }
          parsed.add(
            ApplicationInteractionStep(
              type: typeInput,
              target: target,
              value: rawValue,
            ),
          );

        case typeDrag:
          final fromX = _validateCoordinate(item['fromX']);
          final fromY = _validateCoordinate(item['fromY']);
          final toX = _validateCoordinate(item['toX']);
          final toY = _validateCoordinate(item['toY']);
          if (fromX == null || fromY == null || toX == null || toY == null) {
            return (
              steps: null,
              error: 'steps[$i] drag requires finite non-negative numeric '
                  'fromX, fromY, toX, and toY coordinates.',
            );
          }
          String? target;
          if (item.containsKey('target') && item['target'] != null) {
            target = _validateTarget(item['target']);
            if (target == null) {
              return (
                steps: null,
                error: 'steps[$i].target must be a non-empty string '
                    '(<= $maxTargetLength chars) when provided for drag.',
              );
            }
          }
          parsed.add(
            ApplicationInteractionStep(
              type: typeDrag,
              target: target,
              fromX: fromX,
              fromY: fromY,
              toX: toX,
              toY: toY,
            ),
          );

        case typeWait:
          final rawMs = item['ms'];
          final int clampedMs;
          if (rawMs == null) {
            clampedMs = defaultWaitMs;
          } else if (rawMs is num && rawMs.isFinite) {
            clampedMs = rawMs.round().clamp(minWaitMs, maxWaitMs);
          } else {
            return (
              steps: null,
              error: 'steps[$i].ms must be a finite number for wait.',
            );
          }
          parsed.add(ApplicationInteractionStep(type: typeWait, ms: clampedMs));
      }
    }

    return (
      steps: List<ApplicationInteractionStep>.unmodifiable(parsed),
      error: null,
    );
  }

  static String? _validateTarget(Object? raw) {
    if (raw is! String) return null;
    final trimmed = raw.trim();
    if (trimmed.isEmpty || trimmed.length > maxTargetLength) return null;
    return trimmed;
  }

  static double? _validateCoordinate(Object? raw) {
    if (raw is! num || !raw.isFinite) return null;
    final value = raw.toDouble();
    if (value < 0 || value > maxCoordinateValue) return null;
    return value;
  }

  Map<String, dynamic> toJson() => {
        'type': type,
        if (target != null) 'target': target,
        if (value != null) 'value': value,
        if (fromX != null) 'fromX': fromX,
        if (fromY != null) 'fromY': fromY,
        if (toX != null) 'toX': toX,
        if (toY != null) 'toY': toY,
        if (ms != null) 'ms': ms,
      };

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is ApplicationInteractionStep &&
          other.type == type &&
          other.target == target &&
          other.value == value &&
          other.fromX == fromX &&
          other.fromY == fromY &&
          other.toX == toX &&
          other.toY == toY &&
          other.ms == ms;

  @override
  int get hashCode =>
      Object.hash(type, target, value, fromX, fromY, toX, toY, ms);

  @override
  String toString() => 'ApplicationInteractionStep(${toJson()})';
}

/// Wraps `console.error` inside the sandbox closure (preserving the original
/// call) and records up to 10 recent error strings (<= 240 chars each) in a
/// closure-private array accessible only to the inspection routine. Also
/// observes `HTMLCanvasElement.prototype.getContext` passively so inspection
/// can detect active WebGL contexts without mutating uninitialized canvases.
const String applicationConsoleCaptureScript = r'''
  const __artifactConsoleErrors = [];
  const __artifactWebglContexts = typeof WeakMap === 'function' ? new WeakMap() : null;
  (() => {
    const formatArg = value => {
      if (value instanceof Error) return value.message || String(value);
      if (typeof value === 'string') return value;
      if (value && typeof value === 'object') {
        try { return JSON.stringify(value); } catch (_) { return String(value); }
      }
      return String(value);
    };
    try {
      if (typeof console !== 'undefined' && typeof console.error === 'function') {
        const origError = console.error;
        console.error = function(...args) {
          try {
            const line = args.map(formatArg).join(' ').replace(/\s+/g, ' ').trim().slice(0, 240);
            if (line) {
              __artifactConsoleErrors.push(line);
              if (__artifactConsoleErrors.length > 10) __artifactConsoleErrors.shift();
            }
          } catch (_) {}
          return origError.apply(this, args);
        };
      }
    } catch (_) {}
    try {
      if (__artifactWebglContexts &&
          typeof HTMLCanvasElement === 'function' &&
          HTMLCanvasElement.prototype &&
          typeof HTMLCanvasElement.prototype.getContext === 'function') {
        const origGetContext = HTMLCanvasElement.prototype.getContext;
        HTMLCanvasElement.prototype.getContext = function(type) {
          const ctx = origGetContext.apply(this, arguments);
          if (ctx && (type === 'webgl2' || type === 'webgl' || type === 'experimental-webgl')) {
            __artifactWebglContexts.set(this, ctx);
          }
          return ctx;
        };
      }
    } catch (_) {}
  })();
''';

/// Handles `{type: 'artifact-inspect', requestId, capsuleRect}` messages posted
/// from the trusted outer host window. Caps DOM traversal to 150 elements,
/// batches geometry reads without mutating styles, bounds the serialized report
/// to <= 12 KiB, and posts `{event: 'inspectResult', requestId, report}` back.
const String applicationInspectHandlerScript = r'''
  const __artifactInspectR1 = n => Math.round((Number(n) || 0) * 10) / 10;
  const __artifactInteractiveSelector =
    'button, a, input, select, textarea, [role="button"], [tabindex]';
  const __artifactCompactText = (raw, maxLen) =>
    String(raw || '').replace(/\s+/g, ' ').trim().slice(0, maxLen);
  const __artifactEscapeAttr = raw =>
    String(raw || '').replace(/\\/g, '\\\\').replace(/"/g, '\\"');
  const __artifactIsVisible = (el, rectCache) => {
    if (!el || el.hidden) return null;
    if (typeof getComputedStyle === 'function') {
      try {
        const cs = getComputedStyle(el);
        if (cs && (cs.display === 'none' || cs.visibility === 'hidden' ||
            cs.visibility === 'collapse' || parseFloat(cs.opacity) === 0)) {
          return null;
        }
      } catch (_) {}
    }
    if (typeof el.getBoundingClientRect !== 'function') return null;
    let rect = rectCache ? rectCache.get(el) : null;
    if (!rect) {
      rect = el.getBoundingClientRect();
      if (rectCache && rect) rectCache.set(el, rect);
    }
    if (!rect || !(rect.width > 0 && rect.height > 0)) return null;
    return rect;
  };
  const __artifactElementLabel = el => {
    const attr = name => (typeof el.getAttribute === 'function' ? el.getAttribute(name) : null);
    return __artifactCompactText(
      attr('aria-label') || attr('title') || attr('placeholder') || attr('alt') ||
        el.innerText || el.textContent ||
        (typeof el.value === 'string' && el.tagName === 'INPUT' &&
          (el.type === 'button' || el.type === 'submit') ? el.value : '') ||
        attr('name') || el.id || '',
      80,
    );
  };
  const __artifactBuildSelector = el => {
    const tag = String(el.tagName || 'div').toLowerCase();
    if (typeof el.id === 'string' && /^[A-Za-z_][A-Za-z0-9_-]*$/.test(el.id)) {
      return ('#' + el.id).slice(0, 120);
    }
    const attr = name => (typeof el.getAttribute === 'function' ? el.getAttribute(name) : null);
    const testId = attr('data-testid');
    if (testId) return (tag + '[data-testid="' + __artifactEscapeAttr(testId.slice(0, 48)) + '"]').slice(0, 120);
    const name = attr('name');
    if (name) return (tag + '[name="' + __artifactEscapeAttr(name.slice(0, 48)) + '"]').slice(0, 120);
    const aria = attr('aria-label');
    if (aria && aria.length <= 40) {
      return (tag + '[aria-label="' + __artifactEscapeAttr(aria) + '"]').slice(0, 120);
    }
    const siblings = el.parentElement && el.parentElement.children
      ? Array.from(el.parentElement.children).filter(s => String(s.tagName || '').toLowerCase() === tag)
      : [];
    if (siblings.length > 1) {
      const index = siblings.indexOf(el) + 1;
      if (index > 0) return (tag + ':nth-of-type(' + index + ')').slice(0, 120);
    }
    return tag.slice(0, 120);
  };
  const __runArtifactInspect = (capsuleRect, actionResults) => {
    const MAX_NODES = 150;
    const MAX_ISSUES = 20;
    const MAX_CONTROLS = 30;
    const MAX_JSON_BYTES = 12288;
    const vw = Number(window.innerWidth) || Number(document.documentElement?.clientWidth) || 0;
    const vh = Number(window.innerHeight) || Number(document.documentElement?.clientHeight) || 0;
    const docScrollHeight = Math.max(
      Number(document.documentElement?.scrollHeight) || 0,
      Number(document.body?.scrollHeight) || 0,
    );
    const root = document.getElementById('artifact-root') || document.body;
    const rectCache = typeof WeakMap === 'function' ? new WeakMap() : new Map();
    let inspected = 0;

    let rootVisible = false;
    let textExcerpt = '';
    if (root) {
      let rootHidden = Boolean(root.hidden);
      if (!rootHidden && typeof getComputedStyle === 'function') {
        try {
          const cs = getComputedStyle(root);
          if (cs && (cs.display === 'none' || cs.visibility === 'hidden' || parseFloat(cs.opacity) === 0)) {
            rootHidden = true;
          }
        } catch (_) {}
      }
      rootVisible = !rootHidden;
      if (rootVisible) {
        textExcerpt = __artifactCompactText(
          typeof root.innerText === 'string' && root.innerText.trim()
            ? root.innerText
            : root.textContent || '',
          600,
        );
      }
    }

    let canvasCount = 0;
    let webglActive = false;
    let hasVisibleMedia = false;

    if (root && rootVisible && typeof root.querySelectorAll === 'function') {
      const mediaNodes = root.querySelectorAll('canvas, svg, img');
      for (let i = 0; i < mediaNodes.length && inspected < MAX_NODES; i++) {
        const node = mediaNodes[i];
        inspected++;
        const rect = __artifactIsVisible(node, rectCache);
        if (!rect) continue;
        const tag = String(node.tagName || '').toLowerCase();
        if (tag === 'img') {
          if (node.complete === false || (typeof node.naturalWidth === 'number' && node.naturalWidth === 0)) {
            continue;
          }
          hasVisibleMedia = true;
        } else if (tag === 'svg') {
          hasVisibleMedia = true;
        } else if (tag === 'canvas') {
          canvasCount++;
          hasVisibleMedia = true;
          if (!webglActive) {
            if (typeof __artifactWebglContexts !== 'undefined' && __artifactWebglContexts && __artifactWebglContexts.has(node)) {
              const gl = __artifactWebglContexts.get(node);
              if (gl && !(typeof gl.isContextLost === 'function' && gl.isContextLost())) {
                webglActive = true;
              }
            } else if (typeof HTMLCanvasElement === 'undefined' && typeof node.getContext === 'function') {
              try {
                const gl = node.getContext('webgl2') || node.getContext('webgl');
                if (gl && !(typeof gl.isContextLost === 'function' && gl.isContextLost())) {
                  webglActive = true;
                }
              } catch (_) {}
            }
          }
        }
      }
    }

    const cap = capsuleRect && typeof capsuleRect === 'object'
      ? {
          x: Number(capsuleRect.x ?? capsuleRect.left) || 0,
          y: Number(capsuleRect.y ?? capsuleRect.top) || 0,
          w: Number(capsuleRect.w ?? capsuleRect.width) || 0,
          h: Number(capsuleRect.h ?? capsuleRect.height) || 0,
        }
      : null;
    const hasCapsule = Boolean(cap && cap.w > 0 && cap.h > 0);

    const visibleItems = [];
    if (root && rootVisible && typeof root.querySelectorAll === 'function') {
      const nodes = root.querySelectorAll(__artifactInteractiveSelector);
      const seen = typeof Set === 'function' ? new Set() : null;
      for (let i = 0; i < nodes.length && inspected < MAX_NODES; i++) {
        const el = nodes[i];
        if (seen) {
          if (seen.has(el)) continue;
          seen.add(el);
        }
        inspected++;
        const tag = String(el.tagName || '').toLowerCase();
        const role = typeof el.getAttribute === 'function' ? __artifactCompactText(el.getAttribute('role') || '', 32).toLowerCase() : '';
        const isNativeInteractive = tag === 'button' || tag === 'a' || tag === 'input' ||
          tag === 'select' || tag === 'textarea' || role === 'button';
        if (!isNativeInteractive) {
          const tabIdx = typeof el.getAttribute === 'function' ? el.getAttribute('tabindex') : null;
          if (tabIdx !== null && Number(tabIdx) < 0) continue;
        }
        const rect = __artifactIsVisible(el, rectCache);
        if (!rect) continue;
        visibleItems.push({
          el,
          tag,
          role,
          rect,
          label: __artifactElementLabel(el),
          disabled: Boolean(el.disabled || (typeof el.getAttribute === 'function' && el.getAttribute('aria-disabled') === 'true')),
        });
      }
    }

    const controls = [];
    const overlapIssues = [];
    const clipIssues = [];
    const smallIssues = [];
    const scrollableY = docScrollHeight > vh + 4;

    for (let i = 0; i < visibleItems.length; i++) {
      const item = visibleItems[i];
      const x = item.rect.left;
      const y = item.rect.top;
      const w = item.rect.width;
      const h = item.rect.height;
      const right = x + w;
      const bottom = y + h;
      const box = {
        x: __artifactInspectR1(x),
        y: __artifactInspectR1(y),
        w: __artifactInspectR1(w),
        h: __artifactInspectR1(h),
      };

      if (controls.length < MAX_CONTROLS) {
        controls.push({
          selector: __artifactBuildSelector(item.el),
          tag: item.tag,
          role: item.role,
          label: item.label,
          rect: box,
          disabled: item.disabled,
        });
      }

      if (hasCapsule && overlapIssues.length < MAX_ISSUES) {
        const ow = Math.min(right, cap.x + cap.w) - Math.max(x, cap.x);
        const oh = Math.min(bottom, cap.y + cap.h) - Math.max(y, cap.y);
        if (ow > 1 && oh > 1) {
          overlapIssues.push({
            kind: 'capsule_overlap',
            label: item.label,
            tag: item.tag,
            rect: box,
            detail: 'Overlaps immersive capsule by ' + __artifactInspectR1(ow) + 'x' + __artifactInspectR1(oh) + 'px',
          });
        }
      }

      if (vw > 0 && vh > 0 && clipIssues.length < MAX_ISSUES) {
        const edges = [];
        if (x < -2) edges.push('left');
        if (right > vw + 2) edges.push('right');
        if (y < -2) edges.push('top');
        if (bottom > vh + 2 && (y < vh || !scrollableY)) edges.push('bottom');
        if (edges.length > 0) {
          clipIssues.push({
            kind: 'offscreen_clip',
            label: item.label,
            tag: item.tag,
            rect: box,
            detail: 'Clipped outside viewport (' + edges.join(', ') + ' edge)',
          });
        }
      }

      if ((w < 36 || h < 36) && smallIssues.length < MAX_ISSUES) {
        smallIssues.push({
          kind: 'small_touch_target',
          label: item.label,
          tag: item.tag,
          rect: box,
          detail: 'Touch target ' + __artifactInspectR1(w) + 'x' + __artifactInspectR1(h) + 'px is under 36px minimum',
        });
      }
    }

    const issues = overlapIssues.concat(clipIssues, smallIssues).slice(0, MAX_ISSUES);
    const consoleErrors = typeof __artifactConsoleErrors !== 'undefined'
      ? __artifactConsoleErrors.slice(-10)
      : [];
    const report = {
      viewportWidth: __artifactInspectR1(vw),
      viewportHeight: __artifactInspectR1(vh),
      isBlank: !rootVisible || (!textExcerpt && !hasVisibleMedia),
      canvasCount,
      webglActive,
      interactiveCount: visibleItems.length,
      issues,
      controls,
      consoleErrors,
      textExcerpt,
    };
    if (Array.isArray(actionResults) && actionResults.length > 0) {
      report.actionResults = actionResults.slice(0, 12).map(s => __artifactCompactText(s, 160));
    }

    const jsonBytes = obj => {
      try {
        const encoded = JSON.stringify(obj);
        return typeof TextEncoder === 'function'
          ? new TextEncoder().encode(encoded).length
          : encoded.length * 3;
      } catch (_) {
        return MAX_JSON_BYTES + 1;
      }
    };
    while (jsonBytes(report) > MAX_JSON_BYTES) {
      if (report.controls.length > 5) {
        report.controls.pop();
      } else if (report.textExcerpt.length > 120) {
        report.textExcerpt = report.textExcerpt.slice(0, Math.floor(report.textExcerpt.length / 2));
      } else if (report.issues.length > 5) {
        report.issues.pop();
      } else if (report.consoleErrors.length > 3) {
        report.consoleErrors.shift();
      } else if (report.controls.length > 0) {
        report.controls.pop();
      } else {
        report.textExcerpt = '';
        break;
      }
    }
    return report;
  };
  window.addEventListener('message', event => {
    if (event.source !== parent) return;
    const data = event.data;
    if (data?.type !== 'artifact-inspect') return;
    try {
      send({
        event: 'inspectResult',
        requestId: data.requestId,
        report: __runArtifactInspect(data.capsuleRect, null),
      });
    } catch (err) {
      send({
        event: 'inspectResult',
        requestId: data.requestId,
        report: {
          viewportWidth: 0,
          viewportHeight: 0,
          isBlank: true,
          canvasCount: 0,
          webglActive: false,
          interactiveCount: 0,
          issues: [],
          controls: [],
          consoleErrors: [__artifactCompactText(err?.message || err || 'Inspect failed', 240)],
          textExcerpt: '',
        },
      });
    }
  });
''';

/// Automation handler injected ONLY when `allowAutomation == true`.
/// Handles `{type: 'artifact-interact', requestId, steps, capsuleRect}` from
/// `parent`, sequentially runs at most 6 validated steps (`tap`, `input`,
/// `drag`, `wait` clamped 50..1500ms) with zero `eval`/`Function`, then posts
/// `{event: 'interactResult', requestId, report}` back to `parent`.
const String applicationInteractHandlerScript = r'''
  let __artifactInteractBusy = false;
  (() => {
    const MAX_STEPS = 6;
    const MAX_FIND_NODES = 150;
    const makePointerEvent = (type, x, y, buttons) => {
      const init = {
        bubbles: true,
        cancelable: true,
        composed: true,
        clientX: x,
        clientY: y,
        pointerId: 1,
        pointerType: 'touch',
        isPrimary: true,
        button: 0,
        buttons,
      };
      if (typeof PointerEvent === 'function') return new PointerEvent(type, init);
      if (typeof Event === 'function') return Object.assign(new Event(type, {bubbles: true, cancelable: true}), init);
      return Object.assign({type}, init);
    };
    const makeMouseEvent = (type, x, y) => {
      const init = {bubbles: true, cancelable: true, composed: true, clientX: x, clientY: y, button: 0};
      if (typeof MouseEvent === 'function') return new MouseEvent(type, init);
      if (typeof Event === 'function') return Object.assign(new Event(type, {bubbles: true, cancelable: true}), init);
      return Object.assign({type}, init);
    };
    const makeSimpleEvent = type => {
      if (typeof Event === 'function') return new Event(type, {bubbles: true, cancelable: true});
      return {type, bubbles: true, cancelable: true};
    };
    const findTarget = (target, preferredSelector) => {
      if (typeof target !== 'string') return null;
      const query = target.trim().slice(0, 200);
      if (!query) return null;
      const root = document.getElementById('artifact-root') || document.body;
      if (!root) return null;
      if (typeof root.querySelector === 'function') {
        try {
          const direct = root.querySelector(query);
          if (direct && __artifactIsVisible(direct, null)) return direct;
        } catch (_) {}
      }
      if (typeof root.querySelectorAll !== 'function') return null;
      const needle = query.toLowerCase();
      const selector = preferredSelector || __artifactInteractiveSelector;
      const searchLists = [root.querySelectorAll(selector)];
      if (preferredSelector) searchLists.push(root.querySelectorAll(__artifactInteractiveSelector));
      let scanned = 0;
      let partialMatch = null;
      for (let s = 0; s < searchLists.length && scanned < MAX_FIND_NODES; s++) {
        const list = searchLists[s];
        for (let i = 0; i < list.length && scanned < MAX_FIND_NODES; i++) {
          const el = list[i];
          scanned++;
          if (!__artifactIsVisible(el, null)) continue;
          const attr = name => (typeof el.getAttribute === 'function' ? el.getAttribute(name) : '');
          const candidates = [
            attr('aria-label'),
            attr('title'),
            attr('placeholder'),
            attr('alt'),
            typeof el.innerText === 'string' ? el.innerText : '',
            el.textContent || '',
          ].map(v => __artifactCompactText(v, 120).toLowerCase()).filter(Boolean);
          for (let c = 0; c < candidates.length; c++) {
            if (candidates[c] === needle) return el;
            if (!partialMatch && candidates[c].includes(needle)) partialMatch = el;
          }
        }
      }
      return partialMatch;
    };
    const setNativeValue = (el, val) => {
      const tag = String(el.tagName || '').toUpperCase();
      const proto =
        tag === 'TEXTAREA' && typeof HTMLTextAreaElement === 'function'
          ? HTMLTextAreaElement.prototype
          : tag === 'SELECT' && typeof HTMLSelectElement === 'function'
            ? HTMLSelectElement.prototype
            : typeof HTMLInputElement === 'function'
              ? HTMLInputElement.prototype
              : Object.getPrototypeOf(el);
      const desc = proto ? Object.getOwnPropertyDescriptor(proto, 'value') : null;
      if (desc && typeof desc.set === 'function') {
        desc.set.call(el, val);
      } else {
        el.value = val;
      }
    };
    const isDisabled = el =>
      Boolean(el.disabled || (typeof el.getAttribute === 'function' && el.getAttribute('aria-disabled') === 'true'));
    const executeStep = async step => {
      if (!step || typeof step !== 'object') return 'skipped: invalid step';
      const type = step.type;
      const targetText = __artifactCompactText(step.target || '', 60);
      if (type === 'tap') {
        let el = findTarget(step.target, null);
        let cx = null;
        let cy = null;
        if (!el && typeof step.fromX === 'number' && typeof step.fromY === 'number' &&
            Number.isFinite(step.fromX) && Number.isFinite(step.fromY) &&
            step.fromX >= 0 && step.fromY >= 0) {
          const vw = Number(window.innerWidth) || Number(document.documentElement?.clientWidth) || 0;
          const vh = Number(window.innerHeight) || Number(document.documentElement?.clientHeight) || 0;
          const isNorm = step.fromX <= 1 && step.fromY <= 1 && vw > 1 && vh > 1;
          cx = isNorm ? step.fromX * vw : step.fromX;
          cy = isNorm ? step.fromY * vh : step.fromY;
          if (typeof document.elementFromPoint === 'function') {
            el = document.elementFromPoint(cx, cy);
          }
          if (!el) el = document.getElementById('artifact-root') || document.body;
        }
        if (!el) return 'tap failed: target not found (' + targetText + ')';
        if (isDisabled(el)) return 'tap skipped: target disabled (' + targetText + ')';
        const rect = el.getBoundingClientRect();
        if (cx === null || cy === null) {
          cx = rect.left + rect.width / 2;
          cy = rect.top + rect.height / 2;
        }
        el.dispatchEvent(makePointerEvent('pointerdown', cx, cy, 1));
        el.dispatchEvent(makePointerEvent('pointerup', cx, cy, 0));
        el.dispatchEvent(makeMouseEvent('click', cx, cy));
        return 'tap ok: ' + (targetText || String(el.tagName || '').toLowerCase());
      }
      if (type === 'input') {
        const el = findTarget(step.target, 'input, textarea, select');
        if (!el) return 'input failed: target not found (' + targetText + ')';
        if (isDisabled(el) || el.readOnly) return 'input skipped: target disabled (' + targetText + ')';
        const val = typeof step.value === 'string' ? step.value.slice(0, 2000) : '';
        setNativeValue(el, val);
        el.dispatchEvent(makeSimpleEvent('input'));
        el.dispatchEvent(makeSimpleEvent('change'));
        return 'input ok: ' + (targetText || String(el.tagName || '').toLowerCase());
      }
      if (type === 'drag') {
        const fx = Number(step.fromX);
        const fy = Number(step.fromY);
        const tx = Number(step.toX);
        const ty = Number(step.toY);
        if (!Number.isFinite(fx) || !Number.isFinite(fy) || !Number.isFinite(tx) || !Number.isFinite(ty) ||
            fx < 0 || fy < 0 || tx < 0 || ty < 0) {
          return 'drag failed: invalid coordinates';
        }
        const vw = Number(window.innerWidth) || Number(document.documentElement?.clientWidth) || 0;
        const vh = Number(window.innerHeight) || Number(document.documentElement?.clientHeight) || 0;
        const isNorm = fx <= 1 && fy <= 1 && tx <= 1 && ty <= 1;
        let el = null;
        let x1;
        let y1;
        let x2;
        let y2;
        if (typeof step.target === 'string' && step.target.trim()) {
          el = findTarget(step.target, null);
          if (!el) return 'drag failed: target not found (' + targetText + ')';
          const r = el.getBoundingClientRect();
          x1 = isNorm ? r.left + fx * r.width : fx;
          y1 = isNorm ? r.top + fy * r.height : fy;
          x2 = isNorm ? r.left + tx * r.width : tx;
          y2 = isNorm ? r.top + ty * r.height : ty;
        } else {
          x1 = isNorm ? fx * vw : fx;
          y1 = isNorm ? fy * vh : fy;
          x2 = isNorm ? tx * vw : tx;
          y2 = isNorm ? ty * vh : ty;
          el = (typeof document.elementFromPoint === 'function' ? document.elementFromPoint(x1, y1) : null) ||
            document.getElementById('artifact-root') || document.body;
        }
        if (!el || typeof el.dispatchEvent !== 'function') return 'drag failed: no target element';
        el.dispatchEvent(makePointerEvent('pointerdown', x1, y1, 1));
        for (let i = 1; i <= 5; i++) {
          const t = i / 5;
          el.dispatchEvent(makePointerEvent('pointermove', x1 + (x2 - x1) * t, y1 + (y2 - y1) * t, 1));
        }
        el.dispatchEvent(makePointerEvent('pointerup', x2, y2, 0));
        return 'drag ok: (' + __artifactInspectR1(x1) + ',' + __artifactInspectR1(y1) + ')->(' +
          __artifactInspectR1(x2) + ',' + __artifactInspectR1(y2) + ')';
      }
      if (type === 'wait') {
        const rawMs = Number(step.ms);
        const ms = Number.isFinite(rawMs)
          ? Math.max(50, Math.min(1500, Math.round(rawMs)))
          : 250;
        await new Promise(resolve => setTimeout(resolve, ms));
        return 'wait ok: ' + ms + 'ms';
      }
      return 'skipped: unsupported step type';
    };
    window.addEventListener('message', event => {
      if (event.source !== parent) return;
      const data = event.data;
      if (data?.type !== 'artifact-interact') return;
      if (__artifactInteractBusy) {
        send({
          event: 'interactResult',
          requestId: data.requestId,
          report: __runArtifactInspect(data.capsuleRect, ['interact skipped: busy']),
        });
        return;
      }
      __artifactInteractBusy = true;
      (async () => {
        const results = [];
        const steps = Array.isArray(data.steps) ? data.steps.slice(0, MAX_STEPS) : [];
        for (let i = 0; i < steps.length; i++) {
          try {
            results.push(await executeStep(steps[i]));
          } catch (err) {
            results.push('step ' + i + ' failed: ' + __artifactCompactText(err?.message || err, 100));
          }
        }
        const report = __runArtifactInspect(data.capsuleRect, results);
        send({event: 'interactResult', requestId: data.requestId, report});
      })().catch(err => {
        send({
          event: 'interactResult',
          requestId: data.requestId,
          report: __runArtifactInspect(data.capsuleRect, [
            'interact failed: ' + __artifactCompactText(err?.message || err, 120),
          ]),
        });
      }).finally(() => {
        __artifactInteractBusy = false;
      });
    });
  })();
''';

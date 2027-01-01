import 'package:flutter/foundation.dart';

import '../contract/answer_ui_ports.dart';
import '../language/ast.dart';
import '../language/parser.dart';
import '../registry/component_spec.dart';
import 'evaluator.dart';

/// Reactive, state-preserving runtime session for a single Answer UI block.
///
/// Decouples `$state` and transient widget choices (tabs, accordions, sort
/// columns, checklist ticks) from streamed source updates so user interactions
/// are never reset while the model is still streaming or during final takeover.
class AnswerUiSession extends ChangeNotifier {
  AnswerUiSession({
    required UiComponentCatalog catalog,
    UiStreamingParser parser = const UiStreamingParser(),
    UiEvalLimits evalLimits = const UiEvalLimits(),
  })  : _parser = parser,
        _evaluator = UiEvaluator(catalog: catalog, limits: evalLimits);

  final UiStreamingParser _parser;
  final UiEvaluator _evaluator;

  String _lastSource = '';
  bool _streaming = false;
  bool _disposed = false;
  UiProgram? _program;
  UiResolvedTree? _tree;

  /// Reactive `$state` values. Keys touched by the user are never overwritten by stream updates.
  final Map<String, Object?> _state = <String, Object?>{};
  final Set<String> _userModifiedStates = <String>{};

  /// Transient local UI state indexed by stable structural node path.
  final Map<String, Object?> _localUiState = <String, Object?>{};

  UiProgram? get program => _program;
  UiResolvedTree? get tree => _tree;
  bool get streaming => _streaming;
  bool get isDisposed => _disposed;
  Map<String, Object?> get state => Map.unmodifiable(_state);

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }

  /// Updates the session with new streamed or completed DSL source.
  ///
  /// Set [notify] to `false` when calling synchronously from `initState` or
  /// `didUpdateWidget` so listeners are not notified during Flutter's build phase.
  void update(
    String source, {
    required bool streaming,
    bool notify = true,
  }) {
    if (_disposed) return;
    if (source == _lastSource && streaming == _streaming && _tree != null) {
      return;
    }
    _lastSource = source;
    _streaming = streaming;
    final parsed = _parser.parse(source, streaming: streaming);
    _program = parsed;

    // Seed newly declared $state variables without clobbering user edits.
    // Explicit $state declarations arriving later in a stream may overwrite an
    // earlier inferred fallback if the user has not edited that key yet.
    final defaults = _evaluator.evaluateInitialStates(parsed);
    for (final entry in defaults.entries) {
      if (_userModifiedStates.contains(entry.key)) continue;
      if (!_state.containsKey(entry.key) ||
          parsed.stateDecls.containsKey(entry.key)) {
        _state[entry.key] = entry.value;
      }
    }

    _recompute(notify: notify);
  }

  /// Reads a reactive `$state` value.
  Object? readState(String name) => _state[name];

  /// Mutates a reactive `$state` value from user interaction and recomputes tree.
  void setState(String name, Object? value) {
    if (_disposed) return;
    if (_state[name] == value && _userModifiedStates.contains(name)) return;
    _userModifiedStates.add(name);
    _state[name] = value;
    _recompute();
  }

  /// Toggles a boolean `$state` variable.
  void toggleState(String name) {
    if (_disposed) return;
    final current = _state[name];
    final next = current is bool ? !current : true;
    setState(name, next);
  }

  /// Reads transient node-local UI state (e.g. accordion open set, sort column).
  T? readLocal<T>(String nodePath) {
    final val = _localUiState[nodePath];
    return val is T ? val : null;
  }

  /// Writes transient node-local UI state without resetting `$state`.
  void writeLocal(String nodePath, Object? value) {
    if (_disposed) return;
    if (_localUiState[nodePath] == value) return;
    _localUiState[nodePath] = value;
    notifyListeners();
  }

  /// Executes a built-in action expression; returns an optional host action
  /// when the action should be forwarded to the host app (`@Copy`, `@Draft`,
  /// `@Navigate`, `@OpenPlace`, `@Call`, `@Email`, `@Sms`, `@Timer`, `@CalendarIcs`).
  AnswerUiHostAction? dispatchAction(
    UiResolvedAction action, {
    AnswerUiGeoResolver? geoResolver,
  }) {
    String? readStr(String key, [int? posIndex]) {
      final named = action.namedArgs[key];
      if (named != null) {
        final s = named.toString().trim();
        if (s.isNotEmpty) return s;
      }
      if (posIndex != null && posIndex < action.positionalArgs.length) {
        final raw = action.positionalArgs[posIndex];
        if (raw != null) {
          final s = raw.toString().trim();
          if (s.isNotEmpty) return s;
        }
      }
      return null;
    }

    switch (action.name) {
      case 'Set':
        if (action.positionalArgs.length >= 2 &&
            action.positionalArgs[0] is UiStateBinding) {
          final target = action.positionalArgs[0] as UiStateBinding;
          setState(target.name, action.positionalArgs[1]);
        }
        return null;
      case 'Toggle':
        if (action.positionalArgs.isNotEmpty &&
            action.positionalArgs[0] is UiStateBinding) {
          final target = action.positionalArgs[0] as UiStateBinding;
          toggleState(target.name);
        }
        return null;
      case 'Copy':
        final text = readStr('text', 0) ?? '';
        return text.isEmpty ? null : AnswerUiCopyAction(text);
      case 'Draft':
        final text = readStr('text', 0) ?? '';
        return text.isEmpty ? null : AnswerUiInsertDraftAction(text);
      case 'Navigate':
        return _buildOpenMapAction(action, geoResolver: geoResolver);
      case 'OpenPlace':
        return _buildOpenPlaceAction(action, geoResolver: geoResolver);
      case 'Call':
      case 'Dial':
        final phone = readStr('phoneNumber') ??
            readStr('phone') ??
            readStr('number', 0);
        if (phone == null) return null;
        return AnswerUiHostExternalAction.sanitized(
          kind: AnswerUiExternalActionKind.tel,
          payload: <String, Object?>{'phoneNumber': phone},
        );
      case 'Email':
      case 'Mailto':
        final to = readStr('to', 0) ?? readStr('email');
        if (to == null) return null;
        return AnswerUiHostExternalAction.sanitized(
          kind: AnswerUiExternalActionKind.mailto,
          payload: <String, Object?>{
            'to': to,
            'subject': readStr('subject', 1),
            'body': readStr('body', 2),
          },
        );
      case 'Sms':
        final phone = readStr('phoneNumber') ??
            readStr('phone') ??
            readStr('number', 0);
        if (phone == null) return null;
        return AnswerUiHostExternalAction.sanitized(
          kind: AnswerUiExternalActionKind.sms,
          payload: <String, Object?>{
            'phoneNumber': phone,
            'body': readStr('body', 1),
          },
        );
      case 'Timer':
        final rawDur = action.namedArgs['durationSeconds'] ??
            action.namedArgs['seconds'] ??
            (action.positionalArgs.isNotEmpty
                ? action.positionalArgs[0]
                : null);
        final durNum = rawDur is num
            ? rawDur
            : (rawDur is String ? num.tryParse(rawDur.trim()) : null);
        if (durNum == null || !durNum.isFinite || durNum <= 0) return null;
        return AnswerUiHostExternalAction.sanitized(
          kind: AnswerUiExternalActionKind.timer,
          payload: <String, Object?>{
            'durationSeconds': durNum.round(),
            'label': readStr('label', 1),
          },
        );
      case 'CalendarIcs':
        final title = readStr('title', 0);
        final startAt = readStr('startAt', 1);
        if (title == null || startAt == null) return null;
        return AnswerUiHostExternalAction.sanitized(
          kind: AnswerUiExternalActionKind.calendarIcs,
          payload: <String, Object?>{
            'title': title,
            'startAt': startAt,
            'endAt': readStr('endAt', 2),
            'location': readStr('location', 3),
            'notes': readStr('notes', 4),
          },
        );
      default:
        return null;
    }
  }

  AnswerUiOpenMapAction? _buildOpenMapAction(
    UiResolvedAction action, {
    AnswerUiGeoResolver? geoResolver,
  }) {
    String? namedStr(String key) {
      final v = action.namedArgs[key]?.toString().trim();
      return (v == null || v.isEmpty) ? null : v;
    }

    final pos0 = action.positionalArgs.isNotEmpty
        ? action.positionalArgs[0]?.toString().trim()
        : null;
    final pos1 = action.positionalArgs.length > 1
        ? action.positionalArgs[1]?.toString().trim()
        : null;

    final explicitPlaceId = namedStr('placeId') ?? namedStr('place');
    final explicitName = namedStr('name') ?? namedStr('label');
    final explicitAddress = namedStr('address') ?? '';
    final mode = AnswerUiNavigationMode.parse(namedStr('mode') ?? pos1);

    final candidateId = explicitPlaceId ??
        ((pos0 != null && pos0.isNotEmpty) ? pos0 : null);
    final resolved =
        candidateId != null ? geoResolver?.resolvePlace(candidateId) : null;

    if (resolved != null) {
      final verifiedCoords = resolved.verified && resolved.hasValidCoordinates;
      return AnswerUiOpenMapAction(
        name: explicitName ?? resolved.name,
        placeId: resolved.id,
        address: explicitAddress.isNotEmpty ? explicitAddress : resolved.address,
        lat: verifiedCoords ? resolved.lat : null,
        lng: verifiedCoords ? resolved.lng : null,
        coordSystem: resolved.coordSystem,
        mode: mode,
        place: resolved,
      );
    }

    // Never trust unverified raw lat/lng supplied directly in untrusted DSL.
    final fallbackName = explicitName ??
        ((pos0 != null && pos0.isNotEmpty) ? pos0 : explicitPlaceId) ??
        '';
    if (fallbackName.isEmpty) return null;

    final looksLikePlaceId =
        explicitPlaceId != null || fallbackName.startsWith('pl_');
    return AnswerUiOpenMapAction(
      name: fallbackName,
      placeId: explicitPlaceId ?? (looksLikePlaceId ? fallbackName : null),
      address: explicitAddress,
      mode: mode,
    );
  }

  AnswerUiOpenPlaceAction? _buildOpenPlaceAction(
    UiResolvedAction action, {
    AnswerUiGeoResolver? geoResolver,
  }) {
    String? namedStr(String key) {
      final v = action.namedArgs[key]?.toString().trim();
      return (v == null || v.isEmpty) ? null : v;
    }

    final pos0 = action.positionalArgs.isNotEmpty
        ? action.positionalArgs[0]?.toString().trim()
        : null;
    final pos1 = action.positionalArgs.length > 1
        ? action.positionalArgs[1]?.toString().trim()
        : null;

    final explicitPlaceId = namedStr('placeId') ?? namedStr('place');
    final explicitName = namedStr('name') ?? namedStr('label');
    final explicitAddress = namedStr('address') ?? pos1 ?? '';

    final candidateId = explicitPlaceId ??
        ((pos0 != null && pos0.isNotEmpty) ? pos0 : null);
    final resolved =
        candidateId != null ? geoResolver?.resolvePlace(candidateId) : null;

    if (resolved != null) {
      final verifiedCoords = resolved.verified && resolved.hasValidCoordinates;
      return AnswerUiOpenPlaceAction(
        name: explicitName ?? resolved.name,
        placeId: resolved.id,
        address: explicitAddress.isNotEmpty ? explicitAddress : resolved.address,
        lat: verifiedCoords ? resolved.lat : null,
        lng: verifiedCoords ? resolved.lng : null,
        coordSystem: resolved.coordSystem,
        place: resolved,
      );
    }

    final fallbackName = explicitName ??
        ((pos0 != null && pos0.isNotEmpty) ? pos0 : explicitPlaceId) ??
        '';
    if (fallbackName.isEmpty) return null;

    final looksLikePlaceId =
        explicitPlaceId != null || fallbackName.startsWith('pl_');
    return AnswerUiOpenPlaceAction(
      name: fallbackName,
      placeId: explicitPlaceId ?? (looksLikePlaceId ? fallbackName : null),
      address: explicitAddress,
    );
  }

  void _recompute({bool notify = true}) {
    if (_disposed) return;
    final prog = _program;
    if (prog == null) return;
    _tree = _evaluator.evaluate(
      prog,
      state: _state,
      streaming: _streaming,
    );
    if (notify) {
      notifyListeners();
    }
  }
}

/// Optional host-owned store retaining [AnswerUiSession]s across Markdown
/// reparenting (e.g. late reference links or math blocks resetting chunks).
class AnswerUiSessionStore {
  final Map<String, AnswerUiSession> _sessions = <String, AnswerUiSession>{};

  AnswerUiSession obtain(
    String blockKey, {
    required UiComponentCatalog catalog,
  }) {
    final existing = _sessions[blockKey];
    if (existing != null && !existing.isDisposed) return existing;
    final created = AnswerUiSession(catalog: catalog);
    _sessions[blockKey] = created;
    return created;
  }

  void dispose() {
    for (final session in _sessions.values) {
      session.dispose();
    }
    _sessions.clear();
  }
}

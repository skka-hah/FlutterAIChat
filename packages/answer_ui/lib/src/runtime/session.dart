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
  /// when the action should be forwarded to the host app (`@Copy`, `@Draft`).
  AnswerUiHostAction? dispatchAction(UiResolvedAction action) {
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
        final text = action.positionalArgs.isNotEmpty
            ? (action.positionalArgs.first?.toString() ?? '')
            : '';
        return text.trim().isEmpty ? null : AnswerUiCopyAction(text);
      case 'Draft':
        final text = action.positionalArgs.isNotEmpty
            ? (action.positionalArgs.first?.toString() ?? '')
            : '';
        return text.trim().isEmpty ? null : AnswerUiInsertDraftAction(text);
      default:
        return null;
    }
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

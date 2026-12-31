import 'package:flutter/foundation.dart' show listEquals;

import 'application_display.dart';
import 'application_runtime.dart';

/// Real-time progress snapshot extracted incrementally from a streaming
/// `create_application` tool call without decoding or executing the source.
class ApplicationAuthoringModuleProgress {
  const ApplicationAuthoringModuleProgress({
    required this.name,
    required this.receivedCharacters,
    required this.completed,
  });

  /// Normalized companion module name (e.g. `engine/scene.js`).
  final String name;

  /// Streamed character count observed for this module so far.
  final int receivedCharacters;

  /// True once the module string literal has closed in the streamed JSON.
  final bool completed;

  @override
  bool operator ==(Object other) =>
      other is ApplicationAuthoringModuleProgress &&
      name == other.name &&
      receivedCharacters == other.receivedCharacters &&
      completed == other.completed;

  @override
  int get hashCode => Object.hash(name, receivedCharacters, completed);
}

/// User-facing live progress projected while an application is being authored.
class ApplicationAuthoringProgress {
  const ApplicationAuthoringProgress({
    this.title,
    this.description,
    this.runtime = ApplicationRuntime.html,
    this.displayMode = ApplicationDisplayMode.utility,
    this.orientation = ApplicationOrientation.auto,
    this.modules = const <ApplicationAuthoringModuleProgress>[],
    this.isWritingSource = false,
    this.sourceCompleted = false,
    this.sourceCharacters = 0,
    this.totalCharacters = 0,
  });

  /// Application title once streamed, or null while still arriving.
  final String? title;

  /// Optional one-line purpose once streamed.
  final String? description;

  /// Selected authoring runtime (`html`, `react`, `three`, `react-three`).
  final ApplicationRuntime runtime;

  /// Selected display presentation (`utility` or `immersive`).
  final ApplicationDisplayMode displayMode;

  /// Selected screen orientation (`auto`, `portrait`, `landscape`).
  final ApplicationOrientation orientation;

  /// Companion modules discovered in arrival order.
  final List<ApplicationAuthoringModuleProgress> modules;

  /// True once the entry `source` string field has started streaming.
  final bool isWritingSource;

  /// True once the entry `source` string literal has closed.
  final bool sourceCompleted;

  /// Streamed character count observed inside `source`.
  final int sourceCharacters;

  /// Total raw argument characters received for this tool call.
  final int totalCharacters;

  /// Short semantic tag describing non-default runtime/display modes.
  String? get modeBadge {
    final parts = <String>[
      if (runtime.usesThree) '3D',
      if (runtime.usesReact) 'React',
      if (displayMode == ApplicationDisplayMode.immersive) '沉浸',
    ];
    return parts.isEmpty ? null : parts.join(' · ');
  }

  /// Active companion module currently being streamed, if any.
  ApplicationAuthoringModuleProgress? get activeModule {
    for (var i = modules.length - 1; i >= 0; i--) {
      if (!modules[i].completed) return modules[i];
    }
    return null;
  }

  @override
  bool operator ==(Object other) =>
      other is ApplicationAuthoringProgress &&
      title == other.title &&
      description == other.description &&
      runtime == other.runtime &&
      displayMode == other.displayMode &&
      orientation == other.orientation &&
      listEquals(modules, other.modules) &&
      isWritingSource == other.isWritingSource &&
      sourceCompleted == other.sourceCompleted &&
      sourceCharacters == other.sourceCharacters &&
      totalCharacters == other.totalCharacters;

  @override
  int get hashCode => Object.hash(
        title,
        description,
        runtime,
        displayMode,
        orientation,
        Object.hashAll(modules),
        isWritingSource,
        sourceCompleted,
        sourceCharacters,
        totalCharacters,
      );
}

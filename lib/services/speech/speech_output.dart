import 'dart:async';
import 'dart:convert';

import 'package:flutter/widgets.dart';
import 'package:flutter_tts/flutter_tts.dart';
import 'package:markdown/markdown.dart' as md;

/// Per-device speech engine. Completion means playback has actually finished.
abstract interface class SpeechEngine {
  Future<void> speak(String text);
  Future<void> stop();
}

/// The platform voice is initialized only after an explicit playback request.
class PlatformSpeechEngine implements SpeechEngine {
  FlutterTts? _engine;
  int _epoch = 0;

  @override
  Future<void> speak(String text) async {
    final epoch = _epoch;
    final engine = _engine ??= FlutterTts();
    await engine.awaitSpeakCompletion(true);
    if (_epoch != epoch) return;
    final result = await engine.speak(text);
    if (result == 0) throw StateError('speech_output_failed');
  }

  @override
  Future<void> stop() async {
    _epoch++;
    await _engine?.stop();
  }
}

/// Read Markdown prose and link labels, leaving out images and code blocks.
String spokenText(String text) {
  final document = md.Document(
    extensionSet: md.ExtensionSet.gitHubFlavored,
    encodeHtml: false,
  );
  String content(md.Node node) {
    if (node is! md.Element) return node.textContent;
    if (node.tag == 'img' || node.tag == 'pre') return '';
    final separator =
        const {'ul', 'ol', 'tr', 'table', 'tbody'}.contains(node.tag)
            ? '\n'
            : '';
    return node.children?.map(content).join(separator) ?? '';
  }

  return document
      .parseLines(const LineSplitter().convert(text))
      .map(content)
      .where((s) => s.trim().isNotEmpty)
      .join('\n')
      .trim();
}

/// One playback owner at a time. Cancelling an old answer cannot stop a newer one.
class SpeechOutput extends ChangeNotifier with WidgetsBindingObserver {
  SpeechOutput(this._engine) {
    WidgetsBinding.instance.addObserver(this);
  }

  final SpeechEngine _engine;
  Object? _owner;
  Completer<void>? _cancel;
  Future<void> _stopping = Future.value();
  bool _disposed = false;

  /// True while this particular surface owns playback.
  bool isSpeaking(Object owner) => identical(_owner, owner);

  /// Returns false when interrupted. Long replies use bounded Unicode chunks.
  Future<bool> play(Object owner, String text) async {
    final prose = spokenText(text);
    if (_disposed || prose.isEmpty) return false;
    final stopping = stop();
    final token = Completer<void>();
    _cancel = token;
    _owner = owner;
    notifyListeners();
    try {
      await stopping;
      final symbols = prose.runes.toList();
      for (var start = 0; start < symbols.length; start += 1500) {
        if (token.isCompleted) return false;
        final chunk = String.fromCharCodes(symbols.skip(start).take(1500));
        await Future.any([_engine.speak(chunk), token.future]);
      }
      return !token.isCompleted;
    } finally {
      if (_cancel == token) {
        _cancel = null;
        _owner = null;
        if (!_disposed) notifyListeners();
      }
    }
  }

  /// Stop the current voice without waiting for a native completion event.
  Future<void> stop({Object? owner}) {
    if (_owner == null || (owner != null && !isSpeaking(owner))) {
      return _stopping;
    }
    _cancel?.complete();
    _cancel = null;
    _owner = null;
    _stopping = _engine.stop().catchError((Object _) {});
    if (!_disposed) notifyListeners();
    return _stopping;
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) unawaited(stop());
  }

  @override
  void dispose() {
    _disposed = true;
    WidgetsBinding.instance.removeObserver(this);
    unawaited(stop());
    super.dispose();
  }
}

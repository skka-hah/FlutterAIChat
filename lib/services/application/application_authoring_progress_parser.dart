import 'package:ai_chat/models/artifact/application_authoring_progress.dart';
import 'package:ai_chat/models/artifact/application_display.dart';
import 'package:ai_chat/models/artifact/application_runtime.dart';

/// Incremental O(delta) JSON scanner that extracts user-facing authoring
/// progress from streaming `create_application` tool arguments without
/// invoking `jsonDecode` or storing the full source payload.
class ApplicationAuthoringProgressParser {
  ApplicationAuthoringProgressParser();

  static const int _maxTitleChars = 80;
  static const int _maxDescriptionChars = 120;
  static const int _maxTopKeyChars = 64;
  static const int _maxFileKeyChars = 256;
  static const int _maxMetaBufferChars = 256;
  static const int _sampleWindow = 32;

  int _cursor = 0;
  String _prefixSample = '';
  int _midSampleStart = 0;
  String _midSample = '';
  int _tailSampleStart = 0;
  String _tailSample = '';

  final List<_Container> _stack = <_Container>[];
  _Expect _expect = _Expect.beforeRoot;

  bool _inString = false;
  bool _escapePending = false;
  int _unicodeRemaining = 0;
  int _unicodeValue = 0;
  _StringRole _stringRole = _StringRole.skipValue;
  final StringBuffer _stringBuffer = StringBuffer();
  int _stringBufferLimit = 0;
  bool _stringOverflow = false;

  String? _currentTopKey;
  String? _currentFileKey;

  String? _title;
  String? _description;
  ApplicationRuntime _runtime = ApplicationRuntime.html;
  ApplicationDisplayMode _displayMode = ApplicationDisplayMode.utility;
  ApplicationOrientation _orientation = ApplicationOrientation.auto;

  final List<_MutableModule> _modules = <_MutableModule>[];
  int _activeModuleIndex = -1;

  bool _isWritingSource = false;
  bool _sourceCompleted = false;
  int _sourceCharacters = 0;

  ApplicationAuthoringProgress _snapshot = const ApplicationAuthoringProgress();

  /// Incrementally advances from the previous cursor position in O(delta)
  /// time when [rawArguments] grows by appending. Automatically resets if
  /// [rawArguments] shrinks or diverges.
  ApplicationAuthoringProgress advance(String rawArguments) {
    final len = rawArguments.length;
    if (len == _cursor && _matchesPreviousInput(rawArguments)) {
      return _snapshot;
    }
    if (len < _cursor || !_matchesPreviousInput(rawArguments)) {
      _reset();
    }

    for (var i = _cursor; i < len; i++) {
      _consumeCodeUnit(rawArguments.codeUnitAt(i));
    }

    _cursor = len;
    _captureInputFingerprint(rawArguments);
    _snapshot = _buildSnapshot(len);
    return _snapshot;
  }

  /// Convenience one-shot parse.
  static ApplicationAuthoringProgress parse(String rawArguments) =>
      ApplicationAuthoringProgressParser().advance(rawArguments);

  bool _matchesPreviousInput(String rawArguments) {
    if (_cursor == 0) return true;
    if (rawArguments.length < _cursor) return false;
    if (!_matchesSlice(rawArguments, 0, _prefixSample)) return false;
    if (_midSample.isNotEmpty &&
        !_matchesSlice(rawArguments, _midSampleStart, _midSample)) {
      return false;
    }
    if (_tailSample.isNotEmpty &&
        !_matchesSlice(rawArguments, _tailSampleStart, _tailSample)) {
      return false;
    }
    return true;
  }

  static bool _matchesSlice(String source, int start, String expected) {
    final len = expected.length;
    if (start + len > source.length) return false;
    for (var i = 0; i < len; i++) {
      if (source.codeUnitAt(start + i) != expected.codeUnitAt(i)) {
        return false;
      }
    }
    return true;
  }

  void _captureInputFingerprint(String rawArguments) {
    final len = rawArguments.length;
    if (len == 0) {
      _prefixSample = '';
      _midSampleStart = 0;
      _midSample = '';
      _tailSampleStart = 0;
      _tailSample = '';
      return;
    }
    final prefixEnd = len < _sampleWindow ? len : _sampleWindow;
    _prefixSample = rawArguments.substring(0, prefixEnd);

    if (len > _sampleWindow) {
      final tailStart = len - _sampleWindow;
      _tailSampleStart = tailStart;
      _tailSample = rawArguments.substring(tailStart, len);
    } else {
      _tailSampleStart = 0;
      _tailSample = '';
    }

    if (len > _sampleWindow * 2) {
      final midStart = (len >> 1) - (_sampleWindow >> 2);
      final midEnd = midStart + (_sampleWindow >> 1);
      _midSampleStart = midStart;
      _midSample = rawArguments.substring(midStart, midEnd);
    } else {
      _midSampleStart = 0;
      _midSample = '';
    }
  }

  void _reset() {
    _cursor = 0;
    _prefixSample = '';
    _midSampleStart = 0;
    _midSample = '';
    _tailSampleStart = 0;
    _tailSample = '';
    _stack.clear();
    _expect = _Expect.beforeRoot;
    _inString = false;
    _escapePending = false;
    _unicodeRemaining = 0;
    _unicodeValue = 0;
    _stringRole = _StringRole.skipValue;
    _stringBuffer.clear();
    _stringBufferLimit = 0;
    _stringOverflow = false;
    _currentTopKey = null;
    _currentFileKey = null;
    _title = null;
    _description = null;
    _runtime = ApplicationRuntime.html;
    _displayMode = ApplicationDisplayMode.utility;
    _orientation = ApplicationOrientation.auto;
    _modules.clear();
    _activeModuleIndex = -1;
    _isWritingSource = false;
    _sourceCompleted = false;
    _sourceCharacters = 0;
    _snapshot = const ApplicationAuthoringProgress();
  }

  void _consumeCodeUnit(int cu) {
    if (_expect == _Expect.done) return;

    if (_inString) {
      _consumeStringCodeUnit(cu);
      return;
    }

    if (_expect == _Expect.inPrimitive) {
      if (_isWhitespace(cu) || cu == _comma || cu == _rBrace || cu == _rBracket) {
        _finishPrimitive();
        if (_isWhitespace(cu)) return;
        // Fall through to process structural delimiter (`,`, `}`, `]`).
      } else {
        return;
      }
    }

    if (_isWhitespace(cu)) return;

    switch (_expect) {
      case _Expect.beforeRoot:
        if (cu == _lBrace) {
          _stack.add(_Container.rootObject);
          _expect = _Expect.objectKeyOrEnd;
        }
        return;

      case _Expect.objectKeyOrEnd:
        if (cu == _rBrace) {
          _popContainer();
        } else if (cu == _quote) {
          _startKeyString();
        }
        return;

      case _Expect.colon:
        if (cu == _colon) {
          _expect = _Expect.value;
        }
        return;

      case _Expect.value:
        if (cu == _quote) {
          _startValueString();
        } else if (cu == _lBrace) {
          final isFiles = _stack.isNotEmpty &&
              _stack.last == _Container.rootObject &&
              _currentTopKey == 'files';
          _stack.add(isFiles ? _Container.filesObject : _Container.skipObject);
          _expect = _Expect.objectKeyOrEnd;
        } else if (cu == _lBracket) {
          _stack.add(_Container.skipArray);
          _expect = _Expect.value;
        } else if (cu == _rBracket) {
          if (_stack.isNotEmpty && _stack.last == _Container.skipArray) {
            _popContainer();
          }
        } else {
          _expect = _Expect.inPrimitive;
        }
        return;

      case _Expect.commaOrEnd:
        if (cu == _comma) {
          if (_stack.isNotEmpty && _stack.last == _Container.skipArray) {
            _expect = _Expect.value;
          } else {
            _expect = _Expect.objectKeyOrEnd;
          }
        } else if (cu == _rBrace || cu == _rBracket) {
          _popContainer();
        }
        return;

      case _Expect.inPrimitive:
      case _Expect.done:
        return;
    }
  }

  void _consumeStringCodeUnit(int cu) {
    if (_unicodeRemaining > 0) {
      final digit = _hexDigit(cu);
      if (digit >= 0) {
        _unicodeValue = (_unicodeValue << 4) | digit;
        _unicodeRemaining--;
        if (_unicodeRemaining == 0) {
          _emitStringChar(_unicodeValue);
        }
        return;
      }
      // Malformed \u escape: abort escape and process `cu` normally.
      _unicodeRemaining = 0;
    }

    if (_escapePending) {
      _escapePending = false;
      switch (cu) {
        case _quote:
          _emitStringChar(_quote);
        case _backslash:
          _emitStringChar(_backslash);
        case _slash:
          _emitStringChar(_slash);
        case 0x62: // 'b'
          _emitStringChar(0x08);
        case 0x66: // 'f'
          _emitStringChar(0x0C);
        case 0x6E: // 'n'
          _emitStringChar(0x0A);
        case 0x72: // 'r'
          _emitStringChar(0x0D);
        case 0x74: // 't'
          _emitStringChar(0x09);
        case 0x75: // 'u'
          _unicodeRemaining = 4;
          _unicodeValue = 0;
        default:
          _emitStringChar(cu);
      }
      return;
    }

    if (cu == _backslash) {
      _escapePending = true;
      return;
    }

    if (cu == _quote) {
      _inString = false;
      _finishString();
      return;
    }

    _emitStringChar(cu);
  }

  void _emitStringChar(int codeUnit) {
    switch (_stringRole) {
      case _StringRole.topKey:
      case _StringRole.filesKey:
      case _StringRole.topMetaValue:
        if (_stringBuffer.length < _stringBufferLimit) {
          _stringBuffer.writeCharCode(codeUnit);
        } else {
          _stringOverflow = true;
        }
      case _StringRole.fileValue:
        if (_activeModuleIndex >= 0 && _activeModuleIndex < _modules.length) {
          _modules[_activeModuleIndex].receivedCharacters++;
        }
      case _StringRole.sourceValue:
        _sourceCharacters++;
      case _StringRole.skipKey:
      case _StringRole.skipValue:
        break;
    }
  }

  void _startKeyString() {
    _inString = true;
    _escapePending = false;
    _unicodeRemaining = 0;
    _stringBuffer.clear();
    _stringOverflow = false;
    if (_stack.isEmpty) {
      _stringRole = _StringRole.skipKey;
      _stringBufferLimit = 0;
      return;
    }
    switch (_stack.last) {
      case _Container.rootObject:
        _stringRole = _StringRole.topKey;
        _stringBufferLimit = _maxTopKeyChars;
      case _Container.filesObject:
        _stringRole = _StringRole.filesKey;
        _stringBufferLimit = _maxFileKeyChars;
      case _Container.skipObject:
      case _Container.skipArray:
        _stringRole = _StringRole.skipKey;
        _stringBufferLimit = 0;
    }
  }

  void _startValueString() {
    _inString = true;
    _escapePending = false;
    _unicodeRemaining = 0;
    _stringBuffer.clear();
    _stringOverflow = false;
    if (_stack.isEmpty) {
      _stringRole = _StringRole.skipValue;
      _stringBufferLimit = 0;
      return;
    }
    switch (_stack.last) {
      case _Container.rootObject:
        switch (_currentTopKey) {
          case 'source':
            _isWritingSource = true;
            _sourceCompleted = false;
            _sourceCharacters = 0;
            _stringRole = _StringRole.sourceValue;
            _stringBufferLimit = 0;
          case 'title':
          case 'description':
          case 'runtime':
          case 'display':
          case 'orientation':
            _stringRole = _StringRole.topMetaValue;
            _stringBufferLimit = _maxMetaBufferChars;
          default:
            _stringRole = _StringRole.skipValue;
            _stringBufferLimit = 0;
        }
      case _Container.filesObject:
        final key = _currentFileKey;
        if (key != null) {
          var idx = _modules.indexWhere((m) => m.name == key);
          if (idx < 0) {
            _modules.add(_MutableModule(key));
            idx = _modules.length - 1;
          } else {
            _modules[idx].receivedCharacters = 0;
            _modules[idx].completed = false;
          }
          _activeModuleIndex = idx;
          _stringRole = _StringRole.fileValue;
          _stringBufferLimit = 0;
        } else {
          _stringRole = _StringRole.skipValue;
          _stringBufferLimit = 0;
        }
      case _Container.skipObject:
      case _Container.skipArray:
        _stringRole = _StringRole.skipValue;
        _stringBufferLimit = 0;
    }
  }

  void _finishString() {
    switch (_stringRole) {
      case _StringRole.topKey:
        _currentTopKey = _stringOverflow ? null : _stringBuffer.toString();
        _stringBuffer.clear();
        _stringOverflow = false;
        _expect = _Expect.colon;
      case _StringRole.filesKey:
        final name = _stringBuffer.toString().trim();
        _stringBuffer.clear();
        _stringOverflow = false;
        _currentFileKey = name.isEmpty ? null : name;
        _expect = _Expect.colon;
      case _StringRole.topMetaValue:
        final raw = _stringBuffer.toString();
        _stringBuffer.clear();
        _stringOverflow = false;
        _applyTopMetaValue(_currentTopKey, raw);
        _currentTopKey = null;
        _expect = _Expect.commaOrEnd;
      case _StringRole.fileValue:
        if (_activeModuleIndex >= 0 && _activeModuleIndex < _modules.length) {
          _modules[_activeModuleIndex].completed = true;
        }
        _activeModuleIndex = -1;
        _currentFileKey = null;
        _expect = _Expect.commaOrEnd;
      case _StringRole.sourceValue:
        _sourceCompleted = true;
        _currentTopKey = null;
        _expect = _Expect.commaOrEnd;
      case _StringRole.skipKey:
        _expect = _Expect.colon;
      case _StringRole.skipValue:
        if (_stack.isNotEmpty) {
          if (_stack.last == _Container.rootObject) {
            _currentTopKey = null;
          } else if (_stack.last == _Container.filesObject) {
            _currentFileKey = null;
          }
        }
        _expect = _Expect.commaOrEnd;
    }
  }

  void _finishPrimitive() {
    if (_stack.isNotEmpty) {
      if (_stack.last == _Container.rootObject) {
        _currentTopKey = null;
      } else if (_stack.last == _Container.filesObject) {
        _currentFileKey = null;
      }
    }
    _expect = _Expect.commaOrEnd;
  }

  void _popContainer() {
    if (_stack.isEmpty) {
      _expect = _Expect.done;
      return;
    }
    final popped = _stack.removeLast();
    if (_stack.isEmpty) {
      _currentTopKey = null;
      _currentFileKey = null;
      _expect = _Expect.done;
      return;
    }
    if (popped == _Container.filesObject) {
      _currentFileKey = null;
      _currentTopKey = null;
    } else if (_stack.last == _Container.rootObject) {
      _currentTopKey = null;
    } else if (_stack.last == _Container.filesObject) {
      _currentFileKey = null;
    }
    _expect = _Expect.commaOrEnd;
  }

  void _applyTopMetaValue(String? key, String raw) {
    switch (key) {
      case 'title':
        final bounded = _boundTrimmed(raw, _maxTitleChars);
        if (bounded != null) _title = bounded;
      case 'description':
        final bounded = _boundTrimmed(raw, _maxDescriptionChars);
        if (bounded != null) _description = bounded;
      case 'runtime':
        _runtime = _parseRuntime(raw.trim());
      case 'display':
        _displayMode = ApplicationDisplayMode.fromSaved(raw.trim());
      case 'orientation':
        _orientation = ApplicationOrientation.fromSaved(raw.trim());
    }
  }

  static ApplicationRuntime _parseRuntime(String value) {
    switch (value) {
      case 'react':
      case 'react-18.3.1':
        return ApplicationRuntime.react18;
      case 'three':
      case 'three-0.180.0':
        return ApplicationRuntime.three180;
      case 'react-three':
      case 'react-18.3.1+three-0.180.0':
        return ApplicationRuntime.reactThree180;
      default:
        return ApplicationRuntime.html;
    }
  }

  static String? _boundTrimmed(String raw, int maxChars) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return null;
    if (trimmed.length <= maxChars) return trimmed;
    // Truncate without splitting UTF-16 surrogate pairs.
    final out = StringBuffer();
    for (final rune in trimmed.runes) {
      final charWidth = rune > 0xFFFF ? 2 : 1;
      if (out.length + charWidth > maxChars - 1) break;
      out.writeCharCode(rune);
    }
    out.write('…');
    return out.toString();
  }

  ApplicationAuthoringProgress _buildSnapshot(int totalCharacters) {
    final moduleList = _modules.isEmpty
        ? const <ApplicationAuthoringModuleProgress>[]
        : List<ApplicationAuthoringModuleProgress>.unmodifiable(
            _modules.map((m) => ApplicationAuthoringModuleProgress(
                  name: m.name,
                  receivedCharacters: m.receivedCharacters,
                  completed: m.completed,
                )),
          );
    return ApplicationAuthoringProgress(
      title: _title,
      description: _description,
      runtime: _runtime,
      displayMode: _displayMode,
      orientation: _orientation,
      modules: moduleList,
      isWritingSource: _isWritingSource,
      sourceCompleted: _sourceCompleted,
      sourceCharacters: _sourceCharacters,
      totalCharacters: totalCharacters,
    );
  }

  static bool _isWhitespace(int cu) =>
      cu == 0x20 || cu == 0x09 || cu == 0x0A || cu == 0x0D;

  static int _hexDigit(int cu) {
    if (cu >= 0x30 && cu <= 0x39) return cu - 0x30;
    if (cu >= 0x41 && cu <= 0x46) return cu - 0x41 + 10;
    if (cu >= 0x61 && cu <= 0x66) return cu - 0x61 + 10;
    return -1;
  }

  static const int _quote = 0x22;
  static const int _comma = 0x2C;
  static const int _slash = 0x2F;
  static const int _colon = 0x3A;
  static const int _lBracket = 0x5B;
  static const int _backslash = 0x5C;
  static const int _rBracket = 0x5D;
  static const int _lBrace = 0x7B;
  static const int _rBrace = 0x7D;
}

enum _Container { rootObject, filesObject, skipObject, skipArray }

enum _Expect {
  beforeRoot,
  objectKeyOrEnd,
  colon,
  value,
  commaOrEnd,
  inPrimitive,
  done,
}

enum _StringRole {
  topKey,
  filesKey,
  topMetaValue,
  fileValue,
  sourceValue,
  skipKey,
  skipValue,
}

class _MutableModule {
  _MutableModule(this.name);

  final String name;
  int receivedCharacters = 0;
  bool completed = false;
}

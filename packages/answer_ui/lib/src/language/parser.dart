import 'dart:convert';

import 'ast.dart';
import 'lexer.dart';

/// Hard bounds keeping untrusted model output predictable and fast on mobile.
class UiParserLimits {
  const UiParserLimits({
    this.maxBytes = 32768,
    this.maxStatements = 160,
    this.maxExprDepth = 16,
  });

  final int maxBytes;
  final int maxStatements;
  final int maxExprDepth;
}

class _RawStatement {
  const _RawStatement({
    required this.line,
    required this.text,
    required this.closed,
  });

  final int line;
  final String text;

  /// True when terminated by a top-level newline/semicolon or balanced EOF.
  final bool closed;
}

/// Fault-tolerant, streaming-first parser for the Answer UI line-oriented DSL.
///
/// - Splits statements at top-level newlines while honoring multi-line brackets.
/// - While [streaming] is true, an incomplete trailing statement is held back
///   as pending rather than raising a diagnostic.
/// - A malformed completed statement produces a diagnostic and is skipped so
///   valid sibling statements still render.
/// - Accepts both pure positional arguments and named arguments (`k: v` or `k=v`).
class UiStreamingParser {
  const UiStreamingParser({this.limits = const UiParserLimits()});

  final UiParserLimits limits;

  UiProgram parse(String source, {bool streaming = false}) {
    var exceededLimit = false;
    var input = source;
    if (input.length > limits.maxBytes ||
        utf8.encode(input).length > limits.maxBytes) {
      exceededLimit = true;
      // Truncate cleanly at a line boundary within the byte cap.
      input = _truncateToByteLimit(input, limits.maxBytes);
    }

    final splitResult = _splitStatements(input, streaming: streaming);
    final stateDecls = <String, UiStateDecl>{};
    final bindings = <String, UiBindingDecl>{};
    final bindingOrder = <String>[];
    final diagnostics = <UiParseDiagnostic>[];
    var hasPendingTail = splitResult.hasPendingTail;
    var anonIndex = 0;

    final statements = splitResult.statements;
    if (statements.length > limits.maxStatements) {
      exceededLimit = true;
    }

    final cappedCount = statements.length > limits.maxStatements
        ? limits.maxStatements
        : statements.length;

    for (var idx = 0; idx < cappedCount; idx++) {
      final raw = statements[idx];
      final isTail = idx == cappedCount - 1;
      final trimmed = raw.text.trim();
      if (trimmed.isEmpty) continue;
      if (trimmed.startsWith('//') || trimmed.startsWith('#')) continue;

      final tokens = UiLexer(trimmed, startLine: raw.line).tokenize();
      if (tokens.any((t) => t.kind == UiTokenKind.unterminatedString)) {
        if (streaming && isTail) {
          hasPendingTail = true;
          continue;
        }
        diagnostics.add(UiParseDiagnostic(
          line: raw.line,
          message: 'Unterminated string literal',
          rawStatement: trimmed,
        ));
        continue;
      }

      try {
        final stmtParser =
            _StatementParser(tokens, maxDepth: limits.maxExprDepth);
        final stmt = stmtParser.parseStatement(
          defaultBindingName: () =>
              bindings.containsKey('root') ? '_expr_${anonIndex++}' : 'root',
        );
        if (stmt is UiStateDecl) {
          stateDecls[stmt.name] = stmt;
        } else if (stmt is UiBindingDecl) {
          if (!bindings.containsKey(stmt.name)) {
            bindingOrder.add(stmt.name);
          }
          bindings[stmt.name] = stmt;
        }
      } on _ParseError catch (error) {
        if (streaming && isTail && !raw.closed) {
          hasPendingTail = true;
          continue;
        }
        diagnostics.add(UiParseDiagnostic(
          line: raw.line,
          message: error.message,
          rawStatement: trimmed,
        ));
      }
    }

    return UiProgram(
      stateDecls: Map.unmodifiable(stateDecls),
      bindings: Map.unmodifiable(bindings),
      bindingOrder: List.unmodifiable(bindingOrder),
      diagnostics: List.unmodifiable(diagnostics),
      hasPendingTail: hasPendingTail,
      exceededLimit: exceededLimit,
    );
  }

  String _truncateToByteLimit(String source, int maxBytes) {
    final lines = source.split('\n');
    final buffer = StringBuffer();
    var bytes = 0;
    for (final line in lines) {
      final lineBytes = utf8.encode(line).length + 1;
      if (bytes + lineBytes > maxBytes) break;
      buffer.writeln(line);
      bytes += lineBytes;
    }
    return buffer.toString();
  }

  static final RegExp _topLevelDeclHeader =
      RegExp(r'^\$?[A-Za-z_][A-Za-z0-9_]*[ \t]*=(?!=)');

  ({List<_RawStatement> statements, bool hasPendingTail}) _splitStatements(
    String source, {
    required bool streaming,
  }) {
    final statements = <_RawStatement>[];
    final buffer = StringBuffer();
    var line = 1;
    var stmtStartLine = 1;
    var parenDepth = 0;
    var bracketDepth = 0;
    var braceDepth = 0;
    int? activeQuote;
    var inLineComment = false;
    var hasNonWhitespace = false;
    var atLineStart = true;

    void flush({required bool closed}) {
      final text = buffer.toString();
      buffer.clear();
      if (text.trim().isNotEmpty) {
        statements.add(_RawStatement(
          line: stmtStartLine,
          text: text,
          closed: closed,
        ));
      }
      hasNonWhitespace = false;
      parenDepth = 0;
      bracketDepth = 0;
      braceDepth = 0;
    }

    final length = source.length;
    for (var i = 0; i < length; i++) {
      final ch = source.codeUnitAt(i);

      // Recovery: if a previous statement forgot to close a bracket/paren and
      // an unindented top-level assignment begins on a new line, flush the
      // broken statement so all following sibling statements still parse.
      if (atLineStart &&
          activeQuote == null &&
          !inLineComment &&
          hasNonWhitespace &&
          (parenDepth > 0 || bracketDepth > 0 || braceDepth > 0)) {
        final lineEnd = source.indexOf('\n', i);
        final currentLine =
            lineEnd == -1 ? source.substring(i) : source.substring(i, lineEnd);
        if (_topLevelDeclHeader.hasMatch(currentLine)) {
          flush(closed: true);
        }
      }
      atLineStart = false;

      if (!hasNonWhitespace &&
          ch != 0x20 &&
          ch != 0x09 &&
          ch != 0x0D &&
          ch != 0x0A) {
        stmtStartLine = line;
        hasNonWhitespace = true;
      }

      if (inLineComment) {
        if (ch == 0x0A) {
          inLineComment = false;
          if (parenDepth == 0 && bracketDepth == 0 && braceDepth == 0) {
            flush(closed: true);
          } else {
            buffer.write('\n');
          }
          line++;
          atLineStart = true;
        }
        continue;
      }

      if (activeQuote != null) {
        buffer.writeCharCode(ch);
        if (ch == 0x5C && i + 1 < length) {
          i++;
          final next = source.codeUnitAt(i);
          buffer.writeCharCode(next);
          if (next == 0x0A) {
            line++;
            atLineStart = true;
          }
          continue;
        }
        if (ch == activeQuote) {
          activeQuote = null;
        } else if (ch == 0x0A) {
          line++;
          atLineStart = true;
        }
        continue;
      }

      // Comment starts with //
      if (ch == 0x2F && i + 1 < length && source.codeUnitAt(i + 1) == 0x2F) {
        inLineComment = true;
        i++;
        continue;
      }

      // String literal opening (mirror UiLexer's stray trailing quote tolerance
      // immediately after a numeric digit before a structural delimiter/EOL).
      if (ch == 0x22 || ch == 0x27) {
        final prev = i > 0 ? source.codeUnitAt(i - 1) : -1;
        final next = i + 1 < length ? source.codeUnitAt(i + 1) : -1;
        final isStrayAfterDigit = prev >= 0x30 &&
            prev <= 0x39 &&
            (next == -1 ||
                next == 0x2C || // ,
                next == 0x5D || // ]
                next == 0x29 || // )
                next == 0x7D || // }
                next == 0x0A || // \n
                next == 0x0D);
        if (isStrayAfterDigit) {
          continue;
        }
        activeQuote = ch;
        buffer.writeCharCode(ch);
        continue;
      }

      // Top-level newline or semicolon ends statement
      if ((ch == 0x0A || ch == 0x3B) &&
          parenDepth == 0 &&
          bracketDepth == 0 &&
          braceDepth == 0) {
        flush(closed: true);
        if (ch == 0x0A) {
          line++;
          atLineStart = true;
        }
        continue;
      }

      if (ch == 0x0A) {
        line++;
        atLineStart = true;
      } else if (ch == 0x28) {
        parenDepth++;
      } else if (ch == 0x29 && parenDepth > 0) {
        parenDepth--;
      } else if (ch == 0x5B) {
        bracketDepth++;
      } else if (ch == 0x5D && bracketDepth > 0) {
        bracketDepth--;
      } else if (ch == 0x7B) {
        braceDepth++;
      } else if (ch == 0x7D && braceDepth > 0) {
        braceDepth--;
      }

      buffer.writeCharCode(ch);
    }

    var hasPendingTail = false;
    final remaining = buffer.toString();
    if (remaining.trim().isNotEmpty) {
      final unclosed =
          activeQuote != null || parenDepth > 0 || bracketDepth > 0 || braceDepth > 0;
      if (streaming && unclosed) {
        hasPendingTail = true;
      } else {
        statements.add(_RawStatement(
          line: stmtStartLine,
          text: remaining,
          closed: !unclosed && !streaming,
        ));
      }
    }

    return (statements: statements, hasPendingTail: hasPendingTail);
  }
}

class _ParseError implements Exception {
  const _ParseError(this.message);
  final String message;
}

class _StatementParser {
  _StatementParser(this.tokens, {required this.maxDepth});

  final List<UiToken> tokens;
  final int maxDepth;
  int _pos = 0;
  int _depth = 0;

  UiToken get _current => tokens[_pos];
  UiToken _peek(int offset) =>
      (_pos + offset) < tokens.length ? tokens[_pos + offset] : tokens.last;

  UiToken _advance() {
    final token = _current;
    if (_pos < tokens.length - 1) _pos++;
    return token;
  }

  bool _match(UiTokenKind kind) {
    if (_current.kind == kind) {
      _advance();
      return true;
    }
    return false;
  }

  UiToken _expect(UiTokenKind kind, String message) {
    if (_current.kind != kind) {
      throw _ParseError('$message (got "${_current.lexeme}")');
    }
    return _advance();
  }

  T _guardDepth<T>(T Function() fn) {
    if (++_depth > maxDepth) {
      throw const _ParseError('Expression nesting exceeds maximum depth');
    }
    try {
      return fn();
    } finally {
      _depth--;
    }
  }

  UiStatement parseStatement({
    required String Function() defaultBindingName,
  }) {
    final startLine = _current.line;

    // Optional leading `let ` / `const ` tolerance in case an LLM writes JS-like declarations.
    if (_current.kind == UiTokenKind.identifier &&
        (_current.lexeme == 'const' || _current.lexeme == 'let') &&
        (_peek(1).kind == UiTokenKind.identifier ||
            _peek(1).kind == UiTokenKind.stateIdentifier) &&
        _peek(2).kind == UiTokenKind.assign) {
      _advance();
    }

    // $state = expr
    if (_current.kind == UiTokenKind.stateIdentifier &&
        _peek(1).kind == UiTokenKind.assign) {
      final name = _advance().literalValue as String;
      _advance(); // =
      final expr = _parseExpr();
      _expect(UiTokenKind.eof, 'Unexpected trailing tokens');
      return UiStateDecl(line: startLine, name: name, initialValue: expr);
    }

    // identifier = expr
    if (_current.kind == UiTokenKind.identifier &&
        _peek(1).kind == UiTokenKind.assign) {
      final name = _advance().lexeme;
      _advance(); // =
      final expr = _parseExpr();
      _expect(UiTokenKind.eof, 'Unexpected trailing tokens');
      return UiBindingDecl(line: startLine, name: name, expression: expr);
    }

    // Graceful fallback: bare expression (e.g. a single root component call)
    final expr = _parseExpr();
    _expect(UiTokenKind.eof, 'Unexpected trailing tokens');
    return UiBindingDecl(
      line: startLine,
      name: defaultBindingName(),
      expression: expr,
    );
  }

  UiExpr _parseExpr() => _guardDepth(_parseTernary);

  UiExpr _parseTernary() {
    final cond = _parseOr();
    if (_match(UiTokenKind.question)) {
      final whenTrue = _parseExpr();
      _expect(UiTokenKind.colon, 'Expected ":" in ternary expression');
      final whenFalse = _parseExpr();
      return UiTernaryExpr(
        line: cond.line,
        condition: cond,
        whenTrue: whenTrue,
        whenFalse: whenFalse,
      );
    }
    return cond;
  }

  UiExpr _parseOr() {
    var left = _parseAnd();
    while (_match(UiTokenKind.orOr)) {
      final right = _parseAnd();
      left = UiBinaryExpr(
        line: left.line,
        operator: '||',
        left: left,
        right: right,
      );
    }
    return left;
  }

  UiExpr _parseAnd() {
    var left = _parseEquality();
    while (_match(UiTokenKind.andAnd)) {
      final right = _parseEquality();
      left = UiBinaryExpr(
        line: left.line,
        operator: '&&',
        left: left,
        right: right,
      );
    }
    return left;
  }

  UiExpr _parseEquality() {
    var left = _parseComparison();
    while (_current.kind == UiTokenKind.eq ||
        _current.kind == UiTokenKind.neq) {
      final op = _advance().lexeme;
      final right = _parseComparison();
      left = UiBinaryExpr(
        line: left.line,
        operator: op,
        left: left,
        right: right,
      );
    }
    return left;
  }

  UiExpr _parseComparison() {
    var left = _parseAdditive();
    while (_current.kind == UiTokenKind.lt ||
        _current.kind == UiTokenKind.lte ||
        _current.kind == UiTokenKind.gt ||
        _current.kind == UiTokenKind.gte) {
      final op = _advance().lexeme;
      final right = _parseAdditive();
      left = UiBinaryExpr(
        line: left.line,
        operator: op,
        left: left,
        right: right,
      );
    }
    return left;
  }

  UiExpr _parseAdditive() {
    var left = _parseMultiplicative();
    while (_current.kind == UiTokenKind.plus ||
        _current.kind == UiTokenKind.minus) {
      final op = _advance().lexeme;
      final right = _parseMultiplicative();
      left = UiBinaryExpr(
        line: left.line,
        operator: op,
        left: left,
        right: right,
      );
    }
    return left;
  }

  UiExpr _parseMultiplicative() {
    var left = _parseUnary();
    while (_current.kind == UiTokenKind.star ||
        _current.kind == UiTokenKind.slash ||
        _current.kind == UiTokenKind.percent) {
      final op = _advance().lexeme;
      final right = _parseUnary();
      left = UiBinaryExpr(
        line: left.line,
        operator: op,
        left: left,
        right: right,
      );
    }
    return left;
  }

  UiExpr _parseUnary() {
    if (_current.kind == UiTokenKind.minus ||
        _current.kind == UiTokenKind.bang) {
      return _guardDepth(() {
        final token = _advance();
        final operand = _parseUnary();
        return UiUnaryExpr(
          line: token.line,
          operator: token.lexeme,
          operand: operand,
        );
      });
    }
    return _parsePostfix();
  }

  UiExpr _parsePostfix() {
    var expr = _parsePrimary();
    while (true) {
      if (_match(UiTokenKind.dot)) {
        final prop = _expect(
          UiTokenKind.identifier,
          'Expected property name after "."',
        );
        expr = UiMemberExpr(
          line: expr.line,
          target: expr,
          property: prop.lexeme,
        );
      } else if (_match(UiTokenKind.lBracket)) {
        final index = _parseExpr();
        _expect(UiTokenKind.rBracket, 'Expected "]" after index expression');
        expr = UiIndexExpr(line: expr.line, target: expr, index: index);
      } else {
        break;
      }
    }
    return expr;
  }

  UiExpr _parsePrimary() {
    final token = _current;
    switch (token.kind) {
      case UiTokenKind.string:
      case UiTokenKind.number:
      case UiTokenKind.boolTrue:
      case UiTokenKind.boolFalse:
      case UiTokenKind.nullLiteral:
        _advance();
        return UiLiteralExpr(line: token.line, value: token.literalValue);

      case UiTokenKind.stateIdentifier:
        _advance();
        return UiStateRefExpr(
          line: token.line,
          name: token.literalValue as String,
        );

      case UiTokenKind.atIdentifier:
        _advance();
        final name = token.literalValue as String;
        final args = _match(UiTokenKind.lParen)
            ? _parseCallArgs()
            : const <UiCallArg>[];
        if (name == 'Each') {
          if (args.length != 3) {
            throw const _ParseError('@Each requires (list, "alias", template)');
          }
          final aliasExpr = args[1].value;
          final alias = switch (aliasExpr) {
            UiLiteralExpr(value: final String s) => s,
            UiRefExpr(name: final s) => s,
            _ => throw const _ParseError('@Each alias must be a string or identifier'),
          };
          return UiEachExpr(
            line: token.line,
            iterable: args[0].value,
            alias: alias,
            template: args[2].value,
          );
        }
        return UiActionExpr(line: token.line, name: name, args: args);

      case UiTokenKind.identifier:
        _advance();
        if (_match(UiTokenKind.lParen)) {
          final args = _parseCallArgs();
          return UiCallExpr(line: token.line, callee: token.lexeme, args: args);
        }
        return UiRefExpr(line: token.line, name: token.lexeme);

      case UiTokenKind.lBracket:
        _advance();
        final items = <UiExpr>[];
        if (_current.kind != UiTokenKind.rBracket) {
          while (true) {
            items.add(_parseExpr());
            if (!_match(UiTokenKind.comma)) break;
            if (_current.kind == UiTokenKind.rBracket) break; // trailing comma
          }
        }
        _expect(UiTokenKind.rBracket, 'Expected "]" to close array');
        return UiListExpr(line: token.line, items: items);

      case UiTokenKind.lBrace:
        _advance();
        final entries = <String, UiExpr>{};
        if (_current.kind != UiTokenKind.rBrace) {
          while (true) {
            final keyToken = _current;
            String key;
            if (keyToken.kind == UiTokenKind.identifier) {
              key = _advance().lexeme;
            } else if (keyToken.kind == UiTokenKind.string) {
              key = _advance().literalValue as String;
            } else {
              throw _ParseError('Expected object key, got "${keyToken.lexeme}"');
            }
            _expect(UiTokenKind.colon, 'Expected ":" after object key');
            entries[key] = _parseExpr();
            if (!_match(UiTokenKind.comma)) break;
            if (_current.kind == UiTokenKind.rBrace) break; // trailing comma
          }
        }
        _expect(UiTokenKind.rBrace, 'Expected "}" to close object');
        return UiMapExpr(line: token.line, entries: entries);

      case UiTokenKind.lParen:
        _advance();
        final inner = _parseExpr();
        _expect(UiTokenKind.rParen, 'Expected ")" to close grouped expression');
        return inner;

      default:
        throw _ParseError('Unexpected token "${token.lexeme}"');
    }
  }

  List<UiCallArg> _parseCallArgs() {
    final args = <UiCallArg>[];
    if (_current.kind != UiTokenKind.rParen) {
      while (true) {
        // Named argument tolerance: `key: expr` OR `key=expr`
        if (_current.kind == UiTokenKind.identifier &&
            (_peek(1).kind == UiTokenKind.colon ||
                _peek(1).kind == UiTokenKind.assign)) {
          final name = _advance().lexeme;
          _advance(); // : or =
          args.add(UiCallArg(name: name, value: _parseExpr()));
        } else {
          args.add(UiCallArg(value: _parseExpr()));
        }
        if (!_match(UiTokenKind.comma)) break;
        if (_current.kind == UiTokenKind.rParen) break; // trailing comma
      }
    }
    _expect(UiTokenKind.rParen, 'Expected ")" to close argument list');
    return args;
  }
}

enum UiTokenKind {
  identifier,
  stateIdentifier,
  atIdentifier,
  string,
  unterminatedString,
  number,
  boolTrue,
  boolFalse,
  nullLiteral,
  lParen,
  rParen,
  lBracket,
  rBracket,
  lBrace,
  rBrace,
  comma,
  colon,
  dot,
  question,
  assign,
  plus,
  minus,
  star,
  slash,
  percent,
  eq,
  neq,
  lt,
  lte,
  gt,
  gte,
  andAnd,
  orOr,
  bang,
  eof,
  invalid,
}

class UiToken {
  const UiToken({
    required this.kind,
    required this.lexeme,
    required this.line,
    this.literalValue,
  });

  final UiTokenKind kind;
  final String lexeme;
  final int line;
  final Object? literalValue;
}

/// Single-pass tokenizer for a single logical statement.
class UiLexer {
  UiLexer(this.source, {this.startLine = 1});

  final String source;
  final int startLine;

  List<UiToken> tokenize() {
    final tokens = <UiToken>[];
    var i = 0;
    var line = startLine;
    final length = source.length;

    bool isDigit(int code) => code >= 0x30 && code <= 0x39;
    bool isIdentStart(int code) =>
        (code >= 0x41 && code <= 0x5A) ||
        (code >= 0x61 && code <= 0x7A) ||
        code == 0x5F;
    bool isIdentPart(int code) => isIdentStart(code) || isDigit(code);

    while (i < length) {
      final ch = source.codeUnitAt(i);
      // Whitespace
      if (ch == 0x20 || ch == 0x09 || ch == 0x0D) {
        i++;
        continue;
      }
      if (ch == 0x0A) {
        line++;
        i++;
        continue;
      }
      // Line comment: // ...
      if (ch == 0x2F && i + 1 < length && source.codeUnitAt(i + 1) == 0x2F) {
        i += 2;
        while (i < length && source.codeUnitAt(i) != 0x0A) {
          i++;
        }
        continue;
      }
      // Strings ("..." or '...')
      if (ch == 0x22 || ch == 0x27) {
        final quote = ch;
        final tokenLine = line;
        final start = i++;
        final buffer = StringBuffer();
        var closed = false;
        while (i < length) {
          final current = source.codeUnitAt(i);
          if (current == quote) {
            i++;
            closed = true;
            break;
          }
          if (current == 0x5C && i + 1 < length) {
            i++;
            final esc = source.codeUnitAt(i);
            switch (esc) {
              case 0x6E: // n
                buffer.write('\n');
              case 0x74: // t
                buffer.write('\t');
              case 0x72: // r
                buffer.write('\r');
              case 0x22: // "
                buffer.write('"');
              case 0x27: // '
                buffer.write("'");
              case 0x5C: // \
                buffer.write(r'\');
              case 0x75: // uXXXX
                if (i + 4 < length) {
                  final hex = source.substring(i + 1, i + 5);
                  final parsed = int.tryParse(hex, radix: 16);
                  if (parsed != null) {
                    buffer.writeCharCode(parsed);
                    i += 4;
                  } else {
                    buffer.write('u');
                  }
                } else {
                  buffer.write('u');
                }
              default:
                buffer.writeCharCode(esc);
            }
            i++;
            continue;
          }
          if (current == 0x0A) {
            line++;
          }
          buffer.writeCharCode(current);
          i++;
        }
        tokens.add(UiToken(
          kind: closed ? UiTokenKind.string : UiTokenKind.unterminatedString,
          lexeme: source.substring(start, i),
          line: tokenLine,
          literalValue: buffer.toString(),
        ));
        continue;
      }
      // Numbers
      if (isDigit(ch)) {
        final start = i;
        while (i < length && isDigit(source.codeUnitAt(i))) {
          i++;
        }
        if (i + 1 < length &&
            source.codeUnitAt(i) == 0x2E &&
            isDigit(source.codeUnitAt(i + 1))) {
          i++;
          while (i < length && isDigit(source.codeUnitAt(i))) {
            i++;
          }
        }
        if (i < length &&
            (source.codeUnitAt(i) == 0x65 || source.codeUnitAt(i) == 0x45)) {
          final expStart = i;
          i++;
          if (i < length &&
              (source.codeUnitAt(i) == 0x2B || source.codeUnitAt(i) == 0x2D)) {
            i++;
          }
          if (i < length && isDigit(source.codeUnitAt(i))) {
            while (i < length && isDigit(source.codeUnitAt(i))) {
              i++;
            }
          } else {
            i = expStart;
          }
        }
        final lexeme = source.substring(start, i);
        final num? parsed = int.tryParse(lexeme) ?? double.tryParse(lexeme);
        tokens.add(UiToken(
          kind: parsed != null ? UiTokenKind.number : UiTokenKind.invalid,
          lexeme: lexeme,
          line: line,
          literalValue: parsed,
        ));
        // Tolerate stray closing quote immediately after a number (e.g. `40.3"]`)
        // that LLMs occasionally emit inside mixed string/number table rows.
        if (i < length &&
            (source.codeUnitAt(i) == 0x22 || source.codeUnitAt(i) == 0x27)) {
          final next = i + 1 < length ? source.codeUnitAt(i + 1) : -1;
          if (next == -1 ||
              next == 0x2C || // ,
              next == 0x5D || // ]
              next == 0x29 || // )
              next == 0x7D || // }
              next == 0x0A || // \n
              next == 0x0D) {
            i++;
          }
        }
        continue;
      }
      // $stateIdentifier
      if (ch == 0x24) {
        final start = i++;
        if (i < length && isIdentStart(source.codeUnitAt(i))) {
          while (i < length && isIdentPart(source.codeUnitAt(i))) {
            i++;
          }
          final lexeme = source.substring(start, i);
          tokens.add(UiToken(
            kind: UiTokenKind.stateIdentifier,
            lexeme: lexeme,
            line: line,
            literalValue: lexeme.substring(1),
          ));
        } else {
          tokens.add(UiToken(
            kind: UiTokenKind.invalid,
            lexeme: r'$',
            line: line,
          ));
        }
        continue;
      }
      // @atIdentifier
      if (ch == 0x40) {
        final start = i++;
        if (i < length && isIdentStart(source.codeUnitAt(i))) {
          while (i < length && isIdentPart(source.codeUnitAt(i))) {
            i++;
          }
          final lexeme = source.substring(start, i);
          tokens.add(UiToken(
            kind: UiTokenKind.atIdentifier,
            lexeme: lexeme,
            line: line,
            literalValue: lexeme.substring(1),
          ));
        } else {
          tokens.add(UiToken(
            kind: UiTokenKind.invalid,
            lexeme: '@',
            line: line,
          ));
        }
        continue;
      }
      // Identifiers & keywords
      if (isIdentStart(ch)) {
        final start = i++;
        while (i < length && isIdentPart(source.codeUnitAt(i))) {
          i++;
        }
        final lexeme = source.substring(start, i);
        final kind = switch (lexeme) {
          'true' => UiTokenKind.boolTrue,
          'false' => UiTokenKind.boolFalse,
          'null' || 'nil' || 'None' => UiTokenKind.nullLiteral,
          _ => UiTokenKind.identifier,
        };
        tokens.add(UiToken(
          kind: kind,
          lexeme: lexeme,
          line: line,
          literalValue: switch (kind) {
            UiTokenKind.boolTrue => true,
            UiTokenKind.boolFalse => false,
            UiTokenKind.nullLiteral => null,
            _ => lexeme,
          },
        ));
        continue;
      }
      // Two-char operators
      if (i + 1 < length) {
        final two = source.substring(i, i + 2);
        final twoKind = switch (two) {
          '==' => UiTokenKind.eq,
          '!=' => UiTokenKind.neq,
          '<=' => UiTokenKind.lte,
          '>=' => UiTokenKind.gte,
          '&&' => UiTokenKind.andAnd,
          '||' => UiTokenKind.orOr,
          _ => null,
        };
        if (twoKind != null) {
          tokens.add(UiToken(kind: twoKind, lexeme: two, line: line));
          i += 2;
          continue;
        }
      }
      // Single-char operators & punctuation
      final one = source[i];
      final oneKind = switch (one) {
        '(' => UiTokenKind.lParen,
        ')' => UiTokenKind.rParen,
        '[' => UiTokenKind.lBracket,
        ']' => UiTokenKind.rBracket,
        '{' => UiTokenKind.lBrace,
        '}' => UiTokenKind.rBrace,
        ',' => UiTokenKind.comma,
        ':' => UiTokenKind.colon,
        '.' => UiTokenKind.dot,
        '?' => UiTokenKind.question,
        '=' => UiTokenKind.assign,
        '+' => UiTokenKind.plus,
        '-' => UiTokenKind.minus,
        '*' => UiTokenKind.star,
        '/' => UiTokenKind.slash,
        '%' => UiTokenKind.percent,
        '<' => UiTokenKind.lt,
        '>' => UiTokenKind.gt,
        '!' => UiTokenKind.bang,
        _ => UiTokenKind.invalid,
      };
      tokens.add(UiToken(kind: oneKind, lexeme: one, line: line));
      i++;
    }

    tokens.add(UiToken(kind: UiTokenKind.eof, lexeme: '', line: line));
    return tokens;
  }
}

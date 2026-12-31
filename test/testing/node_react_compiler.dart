import 'dart:convert';
import 'dart:io';

import 'package:ai_chat/services/application/application_react_compiler.dart';

/// Compiles React / React-Three application sources on desktop test hosts by
/// executing the exact production `assets/application/react/babel.min.js` and
/// `assets/application/react/compiler.js` inside a sandboxed Node VM.
Future<String> compileApplicationReactWithNode(
  String source, {
  bool allowThree = false,
  Map<String, String> files = const {},
}) async {
  final payload = jsonEncode({
    'source': source,
    'options': <String, Object?>{
      if (allowThree) 'allowThree': true,
      if (files.isNotEmpty) 'files': files,
    },
  });
  final process = await Process.start('node', const ['-e', _nodeCompileRunner]);
  process.stdin.write(payload);
  await process.stdin.close();
  final stdoutFuture = process.stdout.transform(utf8.decoder).join();
  final stderrFuture = process.stderr.transform(utf8.decoder).join();
  final exitCode = await process.exitCode;
  final out = (await stdoutFuture).trim();
  final err = (await stderrFuture).trim();
  if (exitCode != 0 || out.isEmpty) {
    throw ApplicationReactCompileException(
      'react_compiler_unavailable',
      err.isEmpty ? 'Node JSX compiler failed (exit $exitCode).' : err,
    );
  }
  final decoded = jsonDecode(out) as Map<String, dynamic>;
  if (decoded case {'script': final String script}) {
    return script;
  }
  throw ApplicationReactCompileException(
    decoded['code'] as String? ?? 'react_syntax_error',
    decoded['message'] as String? ?? 'Check JSX and JavaScript syntax.',
    line: decoded['line'] as int?,
    column: decoded['column'] as int?,
  );
}

const _nodeCompileRunner = r'''
const fs = require('fs');
const vm = require('vm');
let input = '';
process.stdin.setEncoding('utf8');
process.stdin.on('data', chunk => { input += chunk; });
process.stdin.on('end', () => {
  const { source, options } = JSON.parse(input);
  const ctx = { TextEncoder, TextDecoder, console };
  ctx.window = ctx;
  ctx.self = ctx;
  ctx.globalThis = ctx;
  vm.createContext(ctx);
  vm.runInContext(fs.readFileSync('assets/application/react/babel.min.js', 'utf8'), ctx);
  vm.runInContext(fs.readFileSync('assets/application/react/compiler.js', 'utf8'), ctx);
  process.stdout.write(ctx.compileApplicationReact(source, options));
});
''';

import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:webview_flutter/webview_flutter.dart';

const _compilerAsset = 'assets/application/react/compiler.html';
const _maxSourceBytes = 48 * 1024;
const _maxOutputBytes = 200 * 1024;
const _compilerDeadline = Duration(seconds: 15);

bool _compiling = false;

/// A local JSX compilation diagnostic with an optional one-based source location.
class ApplicationReactCompileException implements Exception {
  const ApplicationReactCompileException(this.code, this.message,
      {this.line, this.column});

  /// Stable identifier for the compiler or source failure.
  final String code;

  /// A short diagnostic without the source text or device path.
  final String message;

  /// One-based source line, when the compiler could locate the error.
  final int? line;

  /// One-based source column, when the compiler could locate the error.
  final int? column;

  @override
  String toString() => message;
}

/// Compiles a JSX entry to a script for the separate application runtime.
/// Authored code is passed to Babel as data and does not run in this WebView.
Future<String> compileApplicationReact(String source) async {
  if (source.length > _maxSourceBytes ||
      utf8.encode(source).length > _maxSourceBytes) {
    throw const ApplicationReactCompileException(
        'react_source_too_large', 'JSX source exceeds 48 KiB.');
  }
  if (source.trim().isEmpty) {
    throw const ApplicationReactCompileException(
        'react_source_empty', 'Provide a JSX application entry.');
  }
  if (kIsWeb ||
      !{TargetPlatform.android, TargetPlatform.iOS}
          .contains(defaultTargetPlatform)) {
    throw const ApplicationReactCompileException('react_compiler_unavailable',
        'JSX compilation requires Android or iOS.');
  }
  if (_compiling) {
    throw const ApplicationReactCompileException(
        'react_compiler_busy', 'Another application is compiling. Try again.');
  }

  _compiling = true;
  var active = true;
  WebViewController? controller;
  try {
    controller = WebViewController(
      onPermissionRequest: (request) => unawaited(request.deny()),
    );
    return await _compileInWebView(controller, source, () => active)
        .timeout(_compilerDeadline);
  } on TimeoutException {
    throw const ApplicationReactCompileException(
        'react_compile_timeout', 'JSX compilation timed out.');
  } on ApplicationReactCompileException {
    rethrow;
  } catch (_) {
    throw _compilerUnavailable;
  } finally {
    active = false;
    _compiling = false;
    if (controller != null) unawaited(_releaseCompiler(controller));
  }
}

const _compilerUnavailable = ApplicationReactCompileException(
    'react_compiler_unavailable',
    'The local JSX compiler could not be loaded.');

Future<String> _compileInWebView(
    WebViewController controller, String source, bool Function() active) async {
  final loaded = Completer<bool>();
  await controller.setJavaScriptMode(JavaScriptMode.unrestricted);
  if (!active()) throw _compilerUnavailable;
  await controller.setNavigationDelegate(NavigationDelegate(
    onNavigationRequest: (request) =>
        (request.isMainFrame && _isCompilerAsset(request.url)) ||
                request.url == 'about:blank'
            ? NavigationDecision.navigate
            : NavigationDecision.prevent,
    onPageFinished: (url) {
      if (!loaded.isCompleted && _isCompilerAsset(url)) loaded.complete(true);
    },
    onWebResourceError: (error) {
      if (!loaded.isCompleted && error.isForMainFrame != false) {
        loaded.complete(false);
      }
    },
  ));
  if (!active()) throw _compilerUnavailable;
  await controller.loadFlutterAsset(_compilerAsset);
  if (!active() || !await loaded.future || !active()) {
    throw _compilerUnavailable;
  }

  // Some JavaScript engines historically treated these code points as newlines.
  final argument = jsonEncode(source)
      .replaceAll('\u2028', r'\u2028')
      .replaceAll('\u2029', r'\u2029');
  final raw = await controller.runJavaScriptReturningResult(
    'typeof globalThis.compileApplicationReact === "function" '
    '? globalThis.compileApplicationReact($argument) : ""',
  );
  if (!active() || raw is! String || raw.trim().isEmpty) {
    throw _compilerUnavailable;
  }
  final decoded = jsonDecode(raw);
  // Android quotes string results. WKWebView supplies the original JSON string.
  final result = decoded is String ? jsonDecode(decoded) : decoded;
  if (result case {'script': final String script}) {
    if (utf8.encode(script).length > _maxOutputBytes) {
      throw const ApplicationReactCompileException(
          'react_output_too_large', 'Compiled JSX exceeds 200 KiB.');
    }
    return script;
  }
  if (result
      case {'code': final String code, 'message': final String message}) {
    final diagnostic = result as Map<String, dynamic>;
    throw ApplicationReactCompileException(code, message,
        line: diagnostic['line'] as int?, column: diagnostic['column'] as int?);
  }
  throw _compilerUnavailable;
}

bool _isCompilerAsset(String url) {
  final uri = Uri.tryParse(url);
  return uri != null &&
      uri.scheme == 'file' &&
      uri.host.isEmpty &&
      uri.path.endsWith('/$_compilerAsset') &&
      !uri.hasQuery &&
      !uri.hasFragment;
}

Future<void> _releaseCompiler(WebViewController controller) async {
  try {
    await controller.loadRequest(Uri.parse('about:blank'));
  } catch (_) {
    // Dropping the controller also releases the platform view on disposal.
  }
}

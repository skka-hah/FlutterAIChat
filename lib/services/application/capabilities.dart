import 'package:flutter/foundation.dart';

/// One source for SDK injection, host dispatch and the authoring guide.
/// Names identify fixed host operations, never arbitrary channel methods.
abstract final class ApplicationCapabilities {
  /// Fixed HTML SDK ceiling shared by every host, including saved applications.
  static const moduleNames = [
    'storage',
    'photo',
    'ocr',
    'scan',
    'haptics',
    'clipboard',
    'share',
    'chat',
  ];

  /// Fast membership checks for untrusted declarations and saved results.
  static const modules = {...moduleNames};
  static const _implicit = {'storage', 'haptics'};

  static const _signatures = {
    'storage.get': '(key) → JSON|null',
    'storage.set': '(key,value) → void (JSON, 4 MiB total)',
    'storage.remove': '(key) → void',
    'photo.capture': '() → ImageRef|null',
    'photo.pick': '() → ImageRef|null',
    'ocr.read': '(imageRef) → {text,lines:string[]}',
    'scan.code':
        '({source:"gallery"}?) → {value,format}|null (camera by default, not_found if unreadable)',
    'haptics.tap': '() → void',
    'haptics.impact': '("light"|"medium"|"heavy"?) → void',
    'haptics.selection': '() → void',
    'haptics.notification': '("success"|"warning"|"error") → void',
    'clipboard.writeText':
        '(text) → true|null (write only, show copy success only on true)',
    'share.text':
        '(text) → "opened"|null (system share sheet only, never confirms copying or delivery)',
    'chat.attach':
        '({text}) → void|null (append to the original editable chat draft, never send)',
  };

  static bool get platformSupported =>
      !kIsWeb &&
      (defaultTargetPlatform == TargetPlatform.android ||
          defaultTargetPlatform == TargetPlatform.iOS);

  static bool isValidInstanceId(Object? value) =>
      value is String && RegExp(r'^[0-9a-f]{32}$').hasMatch(value);

  static const _maxTextLength = 24000;

  /// Text shown for confirmation must fit the host limit without truncation.
  static bool isValidText(String text) =>
      text.length <= _maxTextLength && text.trim().isNotEmpty;

  /// Snapshot declared modules so a saved record or mutable input cannot add
  /// host capabilities to an already open document.
  static Set<String> declared(Iterable<String> uses) =>
      Set.unmodifiable(uses.where(modules.contains));

  /// Module names are scoped to the current policy, not OS permission grants.
  static Set<String> available(Set<String> blockedTools) => {
        if (!blockedTools.contains('create_application') &&
            !blockedTools.contains('create_application__guideline'))
          for (final module in modules)
            if (module != 'share' || !blockedTools.contains('share_result'))
              module,
      };

  /// The application cannot expand its initial grants with JavaScript.
  static Set<String> enabled(Iterable<String> uses, Set<String> blocked) =>
      available(blocked).intersection({..._implicit, ...uses});

  static Iterable<String> methods(Iterable<String> allowed) =>
      _signatures.keys.where((key) => allowed.contains(key.split('.').first));

  /// Compact contract for the next planner request, scoped to this host.
  static String guide(Iterable<String> available) => [
        'window.artifact.has(module) reports support, not permission. '
            'Declare every required module in create_application.uses before writing code. '
            'Undeclared modules do not exist. '
            'All methods below return Promises. Use user controls for device actions. '
            'Handle null on cancellation and catch errors by code (denied, unavailable, invalid_argument, busy, not_found, quota_exceeded, failed). '
            'Use a fresh tap per device action. On cancellation keep the current state without a success or failure message. Text must be nonblank, up to $_maxTextLength characters. Storage keys are 1–128 characters. ImageRef is an opaque temporary id for OCR.',
        for (final module in available)
          for (final name in methods([module]))
            '${_implicit.contains(module) ? "implicit" : "uses: $module"} | artifact.$name${_signatures[name]}',
      ].join('\n');
}

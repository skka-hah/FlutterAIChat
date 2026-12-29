import 'package:flutter/widgets.dart';

/// Ephemeral document-font override used by debug preview surfaces.
///
/// The override lives only in widget memory for the current session and never
/// persists to user settings.
@immutable
class DocumentFontPreviewConfig {
  final String uiFontFamily;
  final String documentFontFamily;
  final List<String> documentFontFallback;

  const DocumentFontPreviewConfig({
    required this.uiFontFamily,
    required this.documentFontFamily,
    required this.documentFontFallback,
  });
}

/// Inherited preview scope that lets a subtree temporarily swap UI/document
/// font families without affecting the rest of the app.
class DocumentFontPreviewScope extends InheritedWidget {
  final DocumentFontPreviewConfig config;

  const DocumentFontPreviewScope({
    super.key,
    required this.config,
    required super.child,
  });

  static DocumentFontPreviewConfig? maybeOf(BuildContext context) {
    return context
        .dependOnInheritedWidgetOfExactType<DocumentFontPreviewScope>()
        ?.config;
  }

  @override
  bool updateShouldNotify(DocumentFontPreviewScope oldWidget) {
    return config.uiFontFamily != oldWidget.config.uiFontFamily ||
        config.documentFontFamily != oldWidget.config.documentFontFamily ||
        !_sameFallbacks(
          config.documentFontFallback,
          oldWidget.config.documentFontFallback,
        );
  }

  static bool _sameFallbacks(List<String> a, List<String> b) {
    if (identical(a, b)) {
      return true;
    }
    if (a.length != b.length) {
      return false;
    }
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) {
        return false;
      }
    }
    return true;
  }
}

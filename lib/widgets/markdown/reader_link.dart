import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

/// Tool results may describe only a web page without embedded credentials.
Uri? readerWebDestination(Object? value) {
  if (value is! String) return null;
  final uri = Uri.tryParse(value.trim());
  return uri != null &&
          {'http', 'https'}.contains(uri.scheme) &&
          uri.host.isNotEmpty &&
          uri.userInfo.isEmpty
      ? uri
      : null;
}

/// Give readers one visible failure state for links in prose and source lists.
/// A parsing or launcher error must never expose the raw address.
Future<void> openReaderLink(BuildContext context, Uri? uri) async {
  try {
    if (uri != null &&
        uri.hasScheme &&
        await launchUrl(uri, mode: LaunchMode.platformDefault)) {
      return;
    }
  } on Exception {
    // The platform may reject a malformed URL or have no browser installed.
  }
  if (!context.mounted) return;
  ScaffoldMessenger.of(context).showSnackBar(
    const SnackBar(content: Text('无法打开此来源，请检查浏览器设置。')),
  );
}

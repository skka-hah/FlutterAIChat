import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

/// Reserved for local tool output references resolved by the chat host.
const sandboxLinkScheme = 'sandbox';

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
  if (uri?.scheme == sandboxLinkScheme) {
    showUnavailableLocalLink(context);
    return;
  }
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

/// Keep an unresolved local link inside the conversation.
void showUnavailableLocalLink(BuildContext context) {
  ScaffoldMessenger.of(context).showSnackBar(
    const SnackBar(content: Text('此链接无法打开。请使用对应的应用卡片或对话文件。')),
  );
}

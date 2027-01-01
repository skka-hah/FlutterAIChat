import 'package:ai_chat/models/chat_turn.dart';

enum ApiStyle {
  chatCompletions,
  responses,
  anthropicMessages,
  geminiGenerateContent,
}

extension ApiStyleChatTurnProviderStyle on ApiStyle {
  ChatTurnProviderStyle toChatTurnProviderStyle() {
    switch (this) {
      case ApiStyle.chatCompletions:
        return ChatTurnProviderStyle.openaiChatCompletions;
      case ApiStyle.responses:
        return ChatTurnProviderStyle.openaiResponses;
      case ApiStyle.anthropicMessages:
        return ChatTurnProviderStyle.anthropicMessages;
      case ApiStyle.geminiGenerateContent:
        return ChatTurnProviderStyle.geminiGenerateContent;
    }
  }
}

class ApiProtocolResolver {
  const ApiProtocolResolver();

  static final RegExp _geminiActionPathPattern = RegExp(
    r'/models/[^/]+:(?:streamGenerateContent|generateContent)$',
    caseSensitive: false,
  );

  /// Use the saved API style when present. Endpoint detection is a fallback.
  ApiStyle resolveStyle(String rawUrl, {ApiStyle? configuredStyle}) {
    return configuredStyle ?? detectExplicitStyle(rawUrl) ?? ApiStyle.responses;
  }

  ApiStyle? detectExplicitStyle(String rawUrl) {
    final uri = Uri.parse(rawUrl.trim());
    final path = _normalizedPath(uri.path).toLowerCase();
    if (path.endsWith('/v1/messages')) {
      return ApiStyle.anthropicMessages;
    }
    if (path.endsWith('/chat/completions')) {
      return ApiStyle.chatCompletions;
    }
    if (path.endsWith('/responses')) {
      return ApiStyle.responses;
    }
    if (path.endsWith(':generatecontent') ||
        path.endsWith(':streamgeneratecontent')) {
      return ApiStyle.geminiGenerateContent;
    }
    if (uri.host.toLowerCase() == 'generativelanguage.googleapis.com' &&
        !path.contains('/openai')) {
      return ApiStyle.geminiGenerateContent;
    }
    return null;
  }

  /// Builds a Gemini `generateContent` or `streamGenerateContent?alt=sse` URI
  /// while preserving already-explicit model URLs cleanly.
  Uri buildGeminiGenerateContentUri(
    String rawUrl, {
    required String modelName,
    required bool stream,
  }) {
    final uri = Uri.parse(rawUrl.trim());
    final normalizedPath = _normalizedPath(uri.path);
    final action = stream ? ':streamGenerateContent' : ':generateContent';

    Uri withPathAndStreamQuery(String targetPath) {
      final params = Map<String, String>.from(uri.queryParameters);
      if (stream) {
        params['alt'] = 'sse';
      } else {
        params.remove('alt');
      }
      return Uri(
        scheme: uri.scheme,
        userInfo: uri.userInfo,
        host: uri.host,
        port: uri.hasPort ? uri.port : null,
        path: targetPath,
        queryParameters: params.isEmpty ? null : params,
      );
    }

    if (_geminiActionPathPattern.hasMatch(normalizedPath)) {
      final colonIndex = normalizedPath.lastIndexOf(':');
      final nextPath = '${normalizedPath.substring(0, colonIndex)}$action';
      return withPathAndStreamQuery(nextPath);
    }

    var basePath = _basePathWithoutEndpoint(normalizedPath);
    final lowerBase = basePath.toLowerCase();
    if (lowerBase.endsWith('/models')) {
      basePath = basePath.substring(0, basePath.length - '/models'.length);
    }
    final lowerAfterModels = basePath.toLowerCase();
    if (!lowerAfterModels.endsWith('/v1beta') &&
        !lowerAfterModels.endsWith('/v1')) {
      basePath = _appendPath(basePath, '/v1beta');
    }

    final normalizedModel = _normalizeGeminiModelName(modelName);
    final targetPath = _appendPath(basePath, '/models/$normalizedModel$action');
    return withPathAndStreamQuery(targetPath);
  }

  Uri buildRequestUri(String rawUrl, ApiStyle style) {
    final uri = Uri.parse(rawUrl.trim());
    final explicitStyle = detectExplicitStyle(rawUrl);
    if (explicitStyle == style) {
      if (style == ApiStyle.geminiGenerateContent) {
        final normalizedPath = _normalizedPath(uri.path);
        if (_geminiActionPathPattern.hasMatch(normalizedPath) ||
            normalizedPath.toLowerCase().endsWith('/v1beta') ||
            normalizedPath.toLowerCase().endsWith('/v1')) {
          return uri.replace(path: normalizedPath);
        }
        return uri.replace(path: _appendPath(normalizedPath, '/v1beta'));
      }
      return uri.replace(path: _normalizedPath(uri.path));
    }
    final path = _basePathWithoutEndpoint(uri.path);
    if (style == ApiStyle.geminiGenerateContent) {
      final lower = path.toLowerCase();
      if (lower.endsWith('/v1beta') || lower.endsWith('/v1')) {
        return uri.replace(path: path);
      }
      return uri.replace(path: _appendPath(path, '/v1beta'));
    }
    final suffix = style == ApiStyle.anthropicMessages &&
            path.toLowerCase().endsWith('/v1')
        ? '/messages'
        : _requestSuffix(style);
    return uri.replace(path: _appendPath(path, suffix));
  }

  /// SDKs append their own operation path to this common endpoint's base.
  String buildSdkBaseUrl(String rawUrl, ApiStyle style) {
    final uri = buildRequestUri(rawUrl, style);
    final suffix = _requestSuffix(style);
    if (style == ApiStyle.geminiGenerateContent) {
      return uri.toString();
    }
    return uri
        .replace(path: uri.path.substring(0, uri.path.length - suffix.length))
        .toString();
  }

  Uri buildModelsUri(String rawUrl) {
    final uri = Uri.parse(rawUrl.trim());
    final path = _basePathWithoutEndpoint(uri.path);
    return uri.replace(path: _appendPath(path, '/models'));
  }

  String _requestSuffix(ApiStyle style) => switch (style) {
        ApiStyle.chatCompletions => '/chat/completions',
        ApiStyle.responses => '/responses',
        ApiStyle.anthropicMessages => '/v1/messages',
        ApiStyle.geminiGenerateContent => '/v1beta',
      };

  String _basePathWithoutEndpoint(String rawPath) {
    final path = _normalizedPath(rawPath);
    final lowerPath = path.toLowerCase();
    if (lowerPath.endsWith('/chat/completions')) {
      return path.substring(0, path.length - '/chat/completions'.length);
    }
    if (lowerPath.endsWith('/v1/messages')) {
      return path.substring(0, path.length - '/messages'.length);
    }
    if (lowerPath.endsWith('/responses')) {
      return path.substring(0, path.length - '/responses'.length);
    }
    final geminiMatch = _geminiActionPathPattern.firstMatch(path);
    if (geminiMatch != null) {
      return path.substring(0, geminiMatch.start);
    }
    return path;
  }

  String _normalizeGeminiModelName(String modelName) {
    final trimmed = modelName.trim();
    if (trimmed.startsWith('models/')) {
      return trimmed.substring('models/'.length);
    }
    return trimmed;
  }

  String _normalizedPath(String rawPath) {
    if (rawPath == '/') {
      return '';
    }
    if (rawPath.endsWith('/') && rawPath.length > 1) {
      return rawPath.substring(0, rawPath.length - 1);
    }
    return rawPath;
  }

  String _appendPath(String basePath, String suffix) {
    final normalizedBase = _normalizedPath(basePath);
    if (normalizedBase.isEmpty) {
      return suffix;
    }
    return '$normalizedBase$suffix';
  }
}

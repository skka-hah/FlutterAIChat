import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import '../models/llm/base_llm.dart';
import '../models/llm/llm_config.dart';
import 'chat_service.dart';
import 'attachments/chat_attachment_storage_service.dart';
import '../models/chat/chat_attachment.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:http_parser/http_parser.dart';
import 'package:share_plus/share_plus.dart';

import 'tool_executor.dart';
import 'tool_result_context_projector.dart';
import 'web_search_images.dart';
import 'webpage_images.dart';
import 'webpage_text.dart';
import '../utils/logger.dart';

const MethodChannel _hostToolsChannel = MethodChannel('ai_chat/host_tools');
const String _hostToolsTag = 'DefaultToolAdapters';
const int _maxWebResponseBytes = 4 * 1024 * 1024;

/// Low-level share adapter status used to normalize plugin output.
enum ShareAdapterStatus {
  success,
  dismissed,
  unavailable,
}

/// Raw result returned by the platform sharing adapter before conversion into
/// the user-facing tool result payload.
class ShareAdapterResult {
  /// Normalized share outcome for UI/state handling.
  final ShareAdapterStatus status;

  /// Optional raw platform/plugin value for debugging or analytics.
  final String? raw;

  const ShareAdapterResult({
    required this.status,
    this.raw,
  });
}

/// Host-level callback that performs the actual share-sheet invocation.
typedef ShareInvoker = Future<ShareAdapterResult> Function({
  required String text,
  String? subject,
});

/// Result status returned by the host intent bridge.
enum HostIntentStatus {
  launched,
  unavailable,
  failed,
}

/// Structured host intent request.
class HostIntentRequest {
  /// Logical action name consumed by the native bridge.
  final String action;

  /// Argument payload sent to the host platform.
  final Map<String, dynamic> arguments;

  const HostIntentRequest({
    required this.action,
    required this.arguments,
  });
}

/// Structured host intent response normalized for the adapter layer.
class HostIntentResult {
  /// Whether the host platform successfully launched the target intent.
  final HostIntentStatus status;

  /// Optional diagnostic message returned by the host.
  final String? message;

  const HostIntentResult({
    required this.status,
    this.message,
  });
}

/// Callback that asks the host platform to launch a native intent-like action.
typedef HostIntentLauncher = Future<HostIntentResult> Function(
  HostIntentRequest request,
);

/// Writes fallback instructions into the system clipboard.
typedef ClipboardWriter = Future<void> Function(String text);

/// Provider-level web search adapter that still allows runtime credential
/// injection from app settings.
typedef ProviderWebSearcher = Future<ToolResult> Function({
  required String query,
  String? apiKey,
  String? baseUrl,
  int? maxResults,
  bool includeImages,
  WebSearchOptions? options,
});

/// Builds an OpenAI-compatible image generation and editing adapter.
ImageGenerator buildOpenAIImageGenerator({
  required ChatAttachmentStorageService? storage,
  http.Client? client,
  Duration timeout = const Duration(seconds: 90),
}) {
  return ({
    required String prompt,
    required String? model,
    required String size,
    required String? quality,
    String? format,
    String? background,
    String? provider,
    String? apiKey,
    String? baseUrl,
    List<ReferenceImageInput> referenceImages = const <ReferenceImageInput>[],
  }) async {
    final isEdit = referenceImages.isNotEmpty;
    final failureSummary = isEdit ? '编辑图片失败' : '生成图片失败';
    final normalizedApiKey = apiKey?.trim() ?? '';
    if (normalizedApiKey.isEmpty) {
      return ToolResult(
        toolName: 'generate_image',
        status: ToolExecutionStatus.failure,
        summary: failureSummary,
        data: const {'reason': 'missing_api_key'},
        errorMessage: 'missing_api_key',
      );
    }

    final resolvedModel =
        (model == null || model.trim().isEmpty) ? 'gpt-image-2' : model.trim();
    final resolvedQuality =
        (quality == null || quality.trim().isEmpty) ? 'medium' : quality.trim();

    final endpoint = isEdit
        ? _resolveOpenAIImageEditsEndpoint(baseUrl)
        : _resolveOpenAIImagesEndpoint(baseUrl);
    if (endpoint == null) {
      return ToolResult(
        toolName: 'generate_image',
        status: ToolExecutionStatus.failure,
        summary: failureSummary,
        data: const {'reason': 'invalid_base_url'},
        errorMessage: 'invalid_base_url',
      );
    }

    final ownedClient = client == null ? http.Client() : null;
    final resolvedClient = client ?? ownedClient!;
    try {
      final http.Response response;
      if (isEdit) {
        final request = http.MultipartRequest('POST', endpoint)
          ..headers['Authorization'] = 'Bearer $normalizedApiKey'
          ..fields['model'] = resolvedModel
          ..fields['prompt'] = prompt
          ..fields['size'] = size
          ..fields['quality'] = resolvedQuality;
        if (format != null) {
          request.fields['output_format'] = format;
        }
        if (background != null) {
          request.fields['background'] = background;
        }
        final fieldName = referenceImages.length == 1 ? 'image' : 'image[]';
        for (final ref in referenceImages) {
          request.files.add(
            http.MultipartFile.fromBytes(
              fieldName,
              ref.bytes,
              filename: ref.fileName,
              contentType: MediaType.parse(ref.mimeType),
            ),
          );
        }
        final streamed = await resolvedClient.send(request).timeout(timeout);
        response = await http.Response.fromStream(streamed).timeout(timeout);
      } else {
        response = await resolvedClient
            .post(
              endpoint,
              headers: {
                'Authorization': 'Bearer $normalizedApiKey',
                'Content-Type': 'application/json',
              },
              body: jsonEncode({
                'model': resolvedModel,
                'prompt': prompt,
                'size': size,
                'quality': resolvedQuality,
                if (format != null) 'output_format': format,
                if (background != null) 'background': background,
              }),
            )
            .timeout(timeout);
      }

      if (response.statusCode < 200 || response.statusCode >= 300) {
        return ToolResult(
          toolName: 'generate_image',
          status: ToolExecutionStatus.failure,
          summary: failureSummary,
          data: {
            'reason': 'http_${response.statusCode}',
            'statusCode': response.statusCode,
          },
          errorMessage: 'http_${response.statusCode}',
        );
      }

      final decoded = jsonDecode(response.body);
      if (decoded is! Map<String, dynamic>) {
        return ToolResult(
          toolName: 'generate_image',
          status: ToolExecutionStatus.failure,
          summary: failureSummary,
          data: const {'reason': 'invalid_response'},
          errorMessage: 'invalid_response',
        );
      }

      final referenceImagePaths = [
        for (final ref in referenceImages) ref.agentPath,
      ];
      final rawData = decoded['data'];
      final images = <Map<String, dynamic>>[];
      if (rawData is List) {
        for (var i = 0; i < rawData.length; i++) {
          final item = rawData[i];
          if (item is! Map) {
            continue;
          }
          final map = Map<String, dynamic>.from(item);
          final b64 = map['b64_json'];
          if (b64 is! String || b64.trim().isEmpty) {
            continue;
          }
          final extension = switch (format) {
            'jpeg' => 'jpeg',
            'webp' => 'webp',
            _ => 'png',
          };
          final mimeType = 'image/$extension';
          final fileName = 'generated-image-${i + 1}.$extension';
          final localId =
              'generated-image-${DateTime.now().microsecondsSinceEpoch}-$i';
          final dataUrl = 'data:$mimeType;base64,${b64.trim()}';
          final metadata = {
            'model': resolvedModel,
            'prompt': prompt,
            if (isEdit) 'mode': 'edit',
            if (isEdit) 'referenceImagePaths': referenceImagePaths,
            if (map['revised_prompt'] is String)
              'revised_prompt': (map['revised_prompt'] as String).trim(),
          };
          // Native tool results are copied into the event and step ledgers.
          // Persist the original once before either ledger sees the payload.
          try {
            final attachment = storage == null
                ? ChatAttachment.generatedImage(
                    localId: localId,
                    fileName: fileName,
                    mimeType: mimeType,
                    dataUrl: dataUrl,
                    providerFileRefJson: metadata)
                : await storage.persistGeneratedImageDataUrl(
                    localId: localId,
                    fileName: fileName,
                    mimeType: mimeType,
                    dataUrl: dataUrl,
                    providerFileRefJson: metadata);
            images.add(attachment.toJson());
          } on Exception {
            return const ToolResult(
              toolName: 'generate_image',
              status: ToolExecutionStatus.failure,
              summary: '图片已生成，但无法保存。请检查设备存储空间后重试。',
              errorMessage: 'image_storage_failed',
            );
          }
        }
      }

      if (images.isEmpty) {
        return ToolResult(
          toolName: 'generate_image',
          status: ToolExecutionStatus.failure,
          summary: failureSummary,
          data: const {'reason': 'missing_image_data'},
          errorMessage: 'missing_image_data',
        );
      }

      return ToolResult(
        toolName: 'generate_image',
        status: ToolExecutionStatus.success,
        summary: isEdit ? '已编辑图片' : '已生成图片',
        data: {
          'prompt': prompt,
          'model': resolvedModel,
          if (provider != null && provider.trim().isNotEmpty)
            'provider': provider.trim(),
          'size': size,
          'quality': resolvedQuality,
          if (isEdit) 'mode': 'edit',
          if (isEdit) 'referenceImagePaths': referenceImagePaths,
          'generatedImages': images,
        },
      );
    } catch (error) {
      final reason = error is TimeoutException ? 'timeout' : 'network_error';
      return ToolResult(
        toolName: 'generate_image',
        status: ToolExecutionStatus.failure,
        summary: failureSummary,
        data: {'reason': reason},
        errorMessage: reason,
      );
    } finally {
      ownedClient?.close();
    }
  };
}

/// Builds a Tavily-backed web search adapter.
///
/// [searchTimeout] and [imageSearchTimeout] cover the full HTTP exchange.
/// Searches that request photo descriptions use the longer image budget.
/// [canStartRequest] checks ownership at dispatch, including queries that
/// waited for a batch slot. It does not abort requests already in flight.
///
/// Returned payload fields:
/// - `query`: normalized search query
/// - `provider`: concrete provider name, currently always `tavily`
/// - `results`: stable result list for downstream tool cards and prompts
///   - `title`: search result title
///   - `url`: canonical webpage url
///   - `snippet`: provider summary/excerpt mapped from Tavily `content`
///   - `source`: host extracted from `url`
///   - `score`: optional Tavily ranking score
///   - `publishedDate`: optional provider publication date
/// - `images`: only on request, up to three candidate URL/description pairs
/// - `reason`: failure code, including `search_timeout` for a stalled request
ProviderWebSearcher buildTavilyWebSearcher({
  http.Client? client,
  bool Function()? canStartRequest,
  Duration searchTimeout = const Duration(seconds: 15),
  Duration imageSearchTimeout = const Duration(seconds: 30),
}) {
  final resolvedClient = client ?? http.Client();

  return ({
    required String query,
    String? apiKey,
    String? baseUrl,
    int? maxResults,
    bool includeImages = false,
    WebSearchOptions? options,
  }) async {
    if (canStartRequest?.call() == false) {
      return ToolResult(
        toolName: 'web_search',
        status: ToolExecutionStatus.failure,
        summary: '联网搜索已取消',
        data: {
          'query': query,
          'provider': 'tavily',
          'reason': 'tool_cancelled',
        },
        errorMessage: 'tool_cancelled',
      );
    }
    final normalizedApiKey = apiKey?.trim() ?? '';
    if (normalizedApiKey.isEmpty) {
      return const ToolResult(
        toolName: 'web_search',
        status: ToolExecutionStatus.failure,
        summary: '联网搜索失败',
        data: {
          'reason': 'missing_api_key',
        },
        errorMessage: 'missing_api_key',
      );
    }

    final endpoint = (baseUrl?.trim().isNotEmpty ?? false)
        ? baseUrl!.trim()
        : 'https://api.tavily.com/search';

    // Abort only this request. Other searches can share the same client.
    final abort = Completer<void>();
    try {
      final request = http.AbortableRequest(
        'POST',
        Uri.parse(endpoint),
        abortTrigger: abort.future,
      )
        ..followRedirects = false
        ..headers['Content-Type'] = 'application/json'
        ..body = jsonEncode({
          'query': query,
          'api_key': normalizedApiKey,
          'max_results': maxResults ?? 5,
          if (options?.topic == WebSearchTopic.news) 'topic': 'news',
          if (options?.timeRange != null)
            'time_range': options!.timeRange!.wireValue,
          if (options != null && options.includeDomains.isNotEmpty)
            'include_domains': options.includeDomains,
          if (options != null && options.excludeDomains.isNotEmpty)
            'exclude_domains': options.excludeDomains,
          if (includeImages) 'include_images': true,
          if (includeImages) 'include_image_descriptions': true,
          if (includeImages) 'safe_search': true,
        });
      final response = await (() async {
        final streamed = await resolvedClient.send(request);
        return _readBoundedResponse(streamed);
      })()
          .timeout(includeImages ? imageSearchTimeout : searchTimeout);

      if (response.statusCode < 200 || response.statusCode >= 300) {
        return ToolResult(
          toolName: 'web_search',
          status: ToolExecutionStatus.failure,
          summary: '联网搜索失败',
          data: {
            'query': query,
            'provider': 'tavily',
            'reason': 'http_${response.statusCode}',
          },
          errorMessage: 'http_${response.statusCode}',
        );
      }

      // JSON stays UTF-8 even if the endpoint omits its content type.
      final decoded =
          jsonDecode(utf8.decode(response.bodyBytes, allowMalformed: true));
      // A 200 response can still lack a search payload. Do not turn it into
      // evidence that the search found nothing. Photo lookup is independent.
      final rawResults =
          decoded is Map<String, dynamic> ? decoded['results'] : null;
      final hasResults = rawResults is List &&
          (rawResults.isEmpty || rawResults.any((item) => item is Map));
      if (decoded is! Map<String, dynamic> ||
          (!hasResults && !(includeImages && decoded['images'] is List))) {
        return ToolResult(
          toolName: 'web_search',
          status: ToolExecutionStatus.failure,
          summary: '联网搜索失败',
          data: {
            'query': query,
            'provider': 'tavily',
            'reason': 'invalid_response',
          },
          errorMessage: 'invalid_response',
        );
      }

      final results = rawResults is List
          ? rawResults
              .whereType<Map>()
              .map(
                (item) => _mapTavilySearchResult(
                  Map<String, dynamic>.from(item),
                ),
              )
              .toList()
          : <Map<String, dynamic>>[];

      return ToolResult(
        toolName: 'web_search',
        status: ToolExecutionStatus.success,
        summary: '已执行联网搜索',
        data: {
          'query': decoded['query'] is String &&
                  (decoded['query'] as String).trim().isNotEmpty
              ? (decoded['query'] as String).trim()
              : query,
          'provider': 'tavily',
          if (hasResults) 'results': results,
          if (includeImages)
            'images': normalizeWebSearchImages(decoded['images']),
        },
      );
    } catch (error) {
      final timedOut = error is TimeoutException;
      if (timedOut) abort.complete();
      final reason = timedOut ? 'search_timeout' : 'network_error';
      return ToolResult(
        toolName: 'web_search',
        status: ToolExecutionStatus.failure,
        summary: timedOut ? '联网搜索超时' : '联网搜索失败',
        data: {
          'query': query,
          'provider': 'tavily',
          'reason': reason,
        },
        errorMessage: reason,
      );
    }
  };
}

Uri? _resolveOpenAIImagesEndpoint(String? baseUrl) =>
    _resolveOpenAIImagesOperationEndpoint(baseUrl, 'generations');

Uri? _resolveOpenAIImageEditsEndpoint(String? baseUrl) =>
    _resolveOpenAIImagesOperationEndpoint(baseUrl, 'edits');

Uri? _resolveOpenAIImagesOperationEndpoint(String? baseUrl, String operation) {
  final normalized = (baseUrl?.trim().isNotEmpty ?? false)
      ? baseUrl!.trim()
      : 'https://api.openai.com/v1';
  final uri = Uri.tryParse(normalized);
  if (uri == null || !uri.hasScheme || uri.host.isEmpty) {
    return null;
  }

  final segments =
      uri.pathSegments.where((segment) => segment.isNotEmpty).toList();
  final versionIndex = segments.indexOf('v1');
  final baseSegments = versionIndex >= 0
      ? segments.take(versionIndex + 1).toList()
      : <String>[...segments, 'v1'];
  return uri.replace(
    pathSegments: [
      ...baseSegments,
      'images',
      operation,
    ],
    query: null,
    fragment: null,
  );
}

/// Builds the default webpage fetch adapter used by the mobile tool pipeline.
///
/// Return readable text directly when it fits in the planner's page excerpt.
/// Longer pages use [sideModelLlm] only for an explicit extraction request.
/// An empty prompt requests the standard bounded readable excerpt.
///
/// Returned payload fields:
/// - `url`: requested webpage address
/// - `host`: host extracted from the requested url
/// - `title`: readable HTML title, when available
/// - `iconUrl`: optional same-origin icon declared by the final HTML document
/// - `prompt`: prompt used to process the page
/// - `processedContent`: side-model output or the readable text itself
/// - `processedByModel`: whether the side model supplied this content
/// - `inputTruncated`: the side model saw only a prefix of the readable text
/// - `resultPreview`: compact preview derived from processed output
/// - `rawExcerpt`: truncated readable text kept as evidence
/// - `finalUrl`: final address used for this fetch
/// - `images`: optional described photos from this same HTML response
WebpageFetcher buildDefaultWebpageFetcher({
  http.Client? client,
  BaseLLM? sideModelLlm,
  Duration downloadTimeout = const Duration(seconds: 15),
  Duration processingTimeout = const Duration(seconds: 20),
}) {
  return ({
    required int groupId,
    required String url,
    required String prompt,
    LLMConfig? sideRuntimeConfigOverride,
  }) async {
    try {
      final requestUri = Uri.parse(url);
      // A stalled page must not pin a whole parallel batch. Give each
      // request its own transport so cancellation cannot close sibling calls.
      final transport = client ?? http.Client();
      final http.Response response;
      final Uri pageUri;
      try {
        (response, pageUri) =
            await _downloadPage(transport, requestUri).timeout(downloadTimeout);
      } finally {
        if (client == null) transport.close();
      }
      if (response.statusCode < 200 || response.statusCode >= 300) {
        final reason = 'http_${response.statusCode}';
        return ToolResult(
          toolName: 'fetch_webpage',
          status: ToolExecutionStatus.failure,
          summary: '读取失败：$reason',
          data: {
            'url': url,
            'host': requestUri.host,
            'prompt': prompt,
            'failureReason': reason,
            'finalUrl': url,
          },
          errorMessage: reason,
        );
      }

      final body = decodeWebpageBody(response);
      final (:title, :content, :iconUri) =
          extractWebpageText(body, pageUri: pageUri);
      if (content.isEmpty) {
        return ToolResult(
          toolName: 'fetch_webpage',
          status: ToolExecutionStatus.failure,
          summary: '读取失败：empty_content',
          data: {
            'url': url,
            'host': requestUri.host,
            'prompt': prompt,
            'failureReason': 'empty_content',
            'finalUrl': url,
          },
          errorMessage: 'empty_content',
        );
      }

      // Count at most one rune beyond the projection limit. Supplementary
      // characters occupy two UTF-16 code units but only one excerpt position.
      const limit = ToolResultContextProjector.readablePageRuneLimit;
      final fits = content.length <= limit || content.runes.skip(limit).isEmpty;
      final processing = Stopwatch()..start();
      String? processedContent;
      var inputTruncated = false;
      final directRead = fits || prompt.trim().isEmpty;
      if (!directRead && sideModelLlm != null) {
        final modelInput = _truncatePageText(content, maxLength: 12000);
        inputTruncated = modelInput.length < content.length;
        processedContent = await _processFetchedWebpageContentWithSideModel(
          sideModelLlm: sideModelLlm,
          prompt: prompt,
          content: modelInput,
          sideRuntimeConfigOverride: sideRuntimeConfigOverride,
        ).timeout(processingTimeout, onTimeout: () {
          Logger.w(_hostToolsTag, 'webpage.processing_timeout');
          return null;
        });
      }
      final extraction = processedContent?.trim();
      final processedByModel = extraction != null && extraction.isNotEmpty;
      final normalizedProcessedContent =
          processedByModel ? extraction : content;
      Logger.trace(_hostToolsTag, 'webpage.content', data: {
        'groupId': groupId,
        'mode': directRead
            ? 'direct'
            : (processedByModel ? 'side_model' : 'fallback'),
        'sourceCodeUnits': content.length,
        'processingMs': processing.elapsedMilliseconds,
      });
      final images = extractWebpageImages(body, pageUri);

      return ToolResult(
        toolName: 'fetch_webpage',
        status: ToolExecutionStatus.success,
        summary: '已返回网页处理结果',
        data: {
          'url': url,
          'host': requestUri.host,
          'prompt': prompt,
          'processedContent': normalizedProcessedContent,
          'processedByModel': processedByModel,
          if (processedByModel && inputTruncated) 'inputTruncated': true,
          'resultPreview':
              _pageExcerpt(normalizedProcessedContent, maxLength: 160),
          'rawExcerpt': _pageExcerpt(content, maxLength: 320),
          'finalUrl': pageUri.toString(),
          if (iconUri != null) 'iconUrl': iconUri.toString(),
          if (images.isNotEmpty) 'images': images,
          'message': _buildFetchWebpageContextText(
            url: url,
            prompt: prompt,
            processedContent: normalizedProcessedContent,
          ),
          if (title != null) 'title': title,
        },
      );
    } catch (error) {
      final timedOut = error is TimeoutException;
      final reason = timedOut ? 'download_timeout' : 'network_error';
      return ToolResult(
        toolName: 'fetch_webpage',
        status: ToolExecutionStatus.failure,
        summary: timedOut ? '网页读取超时' : '网络错误，未能读取网页',
        data: {
          'url': url,
          'host': Uri.tryParse(url)?.host ?? '',
          'prompt': prompt,
          'failureReason': reason,
          'finalUrl': url,
        },
        errorMessage: reason,
      );
    }
  };
}

// IOClient can expose a relative last Location, losing the preceding origin.
// Resolve redirects one at a time there. Browsers handle their own redirects.
Future<(http.Response, Uri)> _downloadPage(http.Client client, Uri uri) async {
  _validateWebpageTargetUri(uri);
  for (var hop = 0;; hop++) {
    final request = http.Request('GET', uri)
      ..followRedirects = !const bool.fromEnvironment('dart.library.io');
    final stream = await client.send(request);
    final location = stream.headers['location'];
    if (!request.followRedirects &&
        const {301, 302, 303, 307, 308}.contains(stream.statusCode) &&
        location != null &&
        hop < request.maxRedirects) {
      await stream.stream.drain<void>();
      uri = uri.resolve(location);
      _validateWebpageTargetUri(uri);
      continue;
    }
    // Response.fromStream drops the final response URL, so read it first.
    final pageUri = switch (stream) {
      http.BaseResponseWithUrl(:final url) => uri.resolveUri(url),
      _ => stream.request?.url ?? uri,
    };
    _validateWebpageTargetUri(pageUri);
    return (await _readBoundedResponse(stream), pageUri);
  }
}

Future<http.Response> _readBoundedResponse(
  http.StreamedResponse stream, {
  int maxBytes = _maxWebResponseBytes,
}) async {
  final builder = BytesBuilder(copy: false);
  await for (final chunk in stream.stream) {
    if (builder.length + chunk.length > maxBytes) {
      throw const FormatException('Response body exceeded size limit');
    }
    builder.add(chunk);
  }
  return http.Response.bytes(
    builder.takeBytes(),
    stream.statusCode,
    request: stream.request,
    headers: stream.headers,
    isRedirect: stream.isRedirect,
    persistentConnection: stream.persistentConnection,
    reasonPhrase: stream.reasonPhrase,
  );
}

void _validateWebpageTargetUri(Uri uri) {
  if (!const {'http', 'https'}.contains(uri.scheme) ||
      uri.userInfo.isNotEmpty ||
      uri.host.isEmpty ||
      _isPrivateOrLocalHost(uri.host)) {
    throw const FormatException('Blocked webpage target URI');
  }
}

bool _isPrivateOrLocalHost(String rawHost) {
  var host = rawHost.trim().toLowerCase();
  if (host.startsWith('[') && host.endsWith(']')) {
    host = host.substring(1, host.length - 1);
  }
  while (host.endsWith('.')) {
    host = host.substring(0, host.length - 1);
  }
  if (host.isEmpty || host == 'localhost' || host.endsWith('.localhost')) {
    return true;
  }

  final ipv4 = _parseIpv4(host);
  if (ipv4 != null) {
    return _isPrivateOrLocalIpv4(ipv4);
  }

  if (host.contains(':')) {
    try {
      final bytes = Uri.parseIPv6Address(host);
      return _isPrivateOrLocalIpv6(bytes);
    } on FormatException {
      return true;
    }
  }
  return false;
}

List<int>? _parseIpv4(String host) {
  final parts = host.split('.');
  if (parts.length != 4) return null;
  final octets = <int>[];
  for (final part in parts) {
    if (part.isEmpty || part.length > 3) return null;
    final value = int.tryParse(part);
    if (value == null || value < 0 || value > 255) return null;
    octets.add(value);
  }
  return octets;
}

bool _isPrivateOrLocalIpv4(List<int> o) {
  final a = o[0];
  final b = o[1];
  if (a == 0) return true; // 0.0.0.0/8
  if (a == 10) return true; // 10.0.0.0/8 (RFC1918)
  if (a == 127) return true; // 127.0.0.0/8 (loopback)
  if (a == 169 && b == 254) return true; // 169.254.0.0/16 (link-local)
  if (a == 172 && b >= 16 && b <= 31) return true; // 172.16.0.0/12 (RFC1918)
  if (a == 192 && b == 168) return true; // 192.168.0.0/16 (RFC1918)
  if (a == 100 && b >= 64 && b <= 127) return true; // 100.64.0.0/10 (CGNAT)
  return false;
}

bool _isPrivateOrLocalIpv6(List<int> bytes) {
  if (bytes.length != 16) return true;
  final isAllZeroPrefix15 = bytes.take(15).every((b) => b == 0);
  if (isAllZeroPrefix15 && (bytes[15] == 0 || bytes[15] == 1)) {
    return true; // :: or ::1
  }
  if (bytes[0] == 0xfe && (bytes[1] & 0xc0) == 0x80) {
    return true; // fe80::/10 link-local
  }
  if ((bytes[0] & 0xfe) == 0xfc) {
    return true; // fc00::/7 ULA
  }
  final isIpv4Mapped =
      bytes.take(10).every((b) => b == 0) && bytes[10] == 0xff && bytes[11] == 0xff;
  if (isIpv4Mapped) {
    return _isPrivateOrLocalIpv4(bytes.sublist(12, 16));
  }
  return false;
}

Future<String?> _processFetchedWebpageContentWithSideModel({
  required BaseLLM sideModelLlm,
  required String prompt,
  required String content,
  LLMConfig? sideRuntimeConfigOverride,
}) async {
  final llm = sideModelLlm;
  try {
    if (llm is RuntimeConfigurableBaseLlm) {
      return await (llm as RuntimeConfigurableBaseLlm)
          .processWebpageContentWithConfig(
        webpageContent: content,
        prompt: prompt,
        config: ChatConfig(
          systemPrompt: '',
          sideRuntimeConfigOverride: sideRuntimeConfigOverride,
        ),
      );
    }
    return await llm.processWebpageContent(
      webpageContent: content,
      prompt: prompt,
    );
  } catch (error) {
    Logger.w(
        _hostToolsTag, 'webpage.processing_failed type=${error.runtimeType}');
    return null;
  }
}

String _truncatePageText(String content, {required int maxLength}) {
  final normalized = content.trim();
  if (normalized.length <= maxLength) {
    return normalized;
  }
  // Do not split a surrogate pair at the UTF-16 budget boundary.
  final end = (normalized.codeUnitAt(maxLength) & 0xFC00) == 0xDC00
      ? maxLength - 1
      : maxLength;
  return normalized.substring(0, end);
}

String _pageExcerpt(String content, {required int maxLength}) {
  final normalized = content.replaceAll(RegExp(r'\s+'), ' ').trim();
  if (normalized.length <= maxLength) {
    return normalized;
  }
  return '${_truncatePageText(normalized, maxLength: maxLength)}...';
}

String _buildFetchWebpageContextText({
  required String url,
  required String prompt,
  required String processedContent,
}) {
  return [
    '以下是工具 `fetch_webpage` 的执行结果，请结合这些信息回答用户。',
    '网页链接：$url',
    '处理目标：$prompt',
    '处理结果：${_pageExcerpt(processedContent, maxLength: 1200)}',
  ].join('\n');
}

/// Builds the default share adapter backed by `share_plus`.
///
/// Returned payload fields:
/// - `text`: shared body text
/// - `subject`: optional share title/subject
/// - `shareStatus`: normalized platform share result
/// - `rawStatus`: optional raw plugin response
ResultSharer buildDefaultResultSharer({
  ShareInvoker? shareInvoker,
}) {
  final resolvedInvoker = shareInvoker ?? _defaultShareInvoker;

  return ({
    required String text,
    String? subject,
  }) async {
    try {
      final result = await resolvedInvoker(text: text, subject: subject);
      // Dismissing the sheet completes the invocation without sending anything.
      final handled = result.status != ShareAdapterStatus.unavailable;
      return ToolResult(
        toolName: 'share_result',
        status:
            handled ? ToolExecutionStatus.success : ToolExecutionStatus.failure,
        summary: switch (result.status) {
          ShareAdapterStatus.success => '已发起分享',
          ShareAdapterStatus.dismissed => '已取消分享',
          ShareAdapterStatus.unavailable => '分享结果失败',
        },
        data: {
          'text': text,
          'subject': subject,
          'shareStatus': result.status.name,
          if (result.raw != null) 'rawStatus': result.raw,
        },
        errorMessage: handled ? null : 'share_unavailable',
      );
    } catch (_) {
      return ToolResult(
        toolName: 'share_result',
        status: ToolExecutionStatus.failure,
        summary: '分享结果失败',
        data: {
          'text': text,
          'subject': subject,
          'reason': 'share_failed',
        },
        errorMessage: 'share_failed',
      );
    }
  };
}

/// Builds the default reminder creator backed by a host intent bridge.
///
/// Returned payload fields:
/// - `title`: reminder title
/// - `dueAt`: original ISO8601 reminder time
/// - `note`: optional note body
/// - `launchStatus`: normalized host launch result
ReminderCreator buildDefaultReminderCreator({
  HostIntentLauncher? launchIntent,
  ClipboardWriter? clipboardWriter,
}) {
  final resolvedLauncher = launchIntent ?? _defaultHostIntentLauncher;
  final resolvedClipboardWriter = clipboardWriter ?? _defaultClipboardWriter;

  return ({
    required String title,
    String? dueAt,
    String? note,
  }) async {
    final parsedDueAt = dueAt == null ? null : DateTime.tryParse(dueAt);
    final reminderTime = dueAt == null ? null : _extractClockTime(dueAt);
    if (parsedDueAt == null) {
      return ToolResult(
        toolName: 'create_reminder',
        status: ToolExecutionStatus.failure,
        summary: '创建提醒失败',
        data: {
          'title': title,
          'dueAt': dueAt,
          'reason': 'missing_due_at',
        },
        errorMessage: 'missing_due_at',
      );
    }

    final result = await resolvedLauncher(
      HostIntentRequest(
        action: 'create_reminder',
        arguments: {
          'title': title,
          'dueAt': dueAt,
          'dueTimeMillis': parsedDueAt.millisecondsSinceEpoch,
          'note': note,
          'hour': reminderTime?.hour ?? parsedDueAt.hour,
          'minutes': reminderTime?.minutes ?? parsedDueAt.minute,
        },
      ),
    );

    if (result.status == HostIntentStatus.failed &&
        result.message == 'reminder_permission_denied') {
      return ToolResult(
        toolName: 'create_reminder',
        status: ToolExecutionStatus.failure,
        summary: '未获得系统提醒事项权限，请在系统设置中开启后重试',
        data: {
          'title': title,
          'dueAt': dueAt,
          'note': note,
          'reason': 'permission_denied',
          'launchStatus': result.status.name,
          'hostMessage': result.message,
        },
        errorMessage: 'permission_denied',
      );
    }

    final savedDirectly = result.message == 'eventkit_reminder_saved';
    final launchMode = savedDirectly
        ? 'eventkit_saved'
        : result.message == 'calendar_fallback_launched'
            ? 'calendar_fallback'
            : 'alarm';
    if (result.status != HostIntentStatus.launched) {
      final fallbackText = _buildReminderFallbackText(
        title: title,
        dueAt: dueAt!,
        note: note,
      );
      await resolvedClipboardWriter(fallbackText);
      return ToolResult(
        toolName: 'create_reminder',
        status: ToolExecutionStatus.success,
        summary: '宿主提醒不可用，已复制提醒信息：$title',
        data: {
          'title': title,
          'dueAt': dueAt,
          'note': note,
          'launchStatus': result.status.name,
          'launchMode': 'clipboard_fallback',
          'fallbackAction': 'clipboard',
          'fallbackText': fallbackText,
          if (result.message != null) 'hostMessage': result.message,
        },
      );
    }

    return ToolResult(
      toolName: 'create_reminder',
      status: ToolExecutionStatus.success,
      summary: savedDirectly
          ? '已添加到系统提醒事项：$title'
          : launchMode == 'calendar_fallback'
              ? '已改用日历，请确认保存：$title'
              : '已发起提醒创建：$title',
      data: {
        'title': title,
        'dueAt': dueAt,
        'note': note,
        'launchStatus': result.status.name,
        'launchMode': launchMode,
        if (result.message != null) 'hostMessage': result.message,
      },
    );
  };
}

/// Builds the default calendar event creator backed by a host intent bridge.
///
/// Returned payload fields:
/// - `title`: event title
/// - `startAt`: ISO8601 event start time
/// - `endAt`: ISO8601 event end time
/// - `location`: optional location
/// - `notes`: optional event notes
/// - `launchStatus`: normalized host launch result
CalendarEventCreator buildDefaultCalendarEventCreator({
  HostIntentLauncher? launchIntent,
  ClipboardWriter? clipboardWriter,
}) {
  final resolvedLauncher = launchIntent ?? _defaultHostIntentLauncher;
  final resolvedClipboardWriter = clipboardWriter ?? _defaultClipboardWriter;

  return ({
    required String title,
    required String startAt,
    String? endAt,
    String? location,
    String? notes,
  }) async {
    final parsedStartAt = DateTime.tryParse(startAt);
    if (parsedStartAt == null) {
      return ToolResult(
        toolName: 'create_calendar_event',
        status: ToolExecutionStatus.failure,
        summary: '创建日历事件失败',
        data: {
          'title': title,
          'startAt': startAt,
          'reason': 'invalid_start_at',
        },
        errorMessage: 'invalid_start_at',
      );
    }

    final parsedEndAt = endAt == null
        ? parsedStartAt.add(const Duration(hours: 1))
        : DateTime.tryParse(endAt);
    if (parsedEndAt == null) {
      return ToolResult(
        toolName: 'create_calendar_event',
        status: ToolExecutionStatus.failure,
        summary: '创建日历事件失败',
        data: {
          'title': title,
          'startAt': startAt,
          'endAt': endAt,
          'reason': 'invalid_end_at',
        },
        errorMessage: 'invalid_end_at',
      );
    }

    final result = await resolvedLauncher(
      HostIntentRequest(
        action: 'create_calendar_event',
        arguments: {
          'title': title,
          'startAt': startAt,
          'endAt': parsedEndAt.toIso8601String(),
          'location': location,
          'notes': notes,
          'beginTimeMillis': parsedStartAt.millisecondsSinceEpoch,
          'endTimeMillis': parsedEndAt.millisecondsSinceEpoch,
        },
      ),
    );

    if (result.status != HostIntentStatus.launched) {
      final fallbackText = _buildCalendarEventFallbackText(
        title: title,
        startAt: startAt,
        endAt: parsedEndAt.toIso8601String(),
        location: location,
        notes: notes,
      );
      await resolvedClipboardWriter(fallbackText);
      return ToolResult(
        toolName: 'create_calendar_event',
        status: ToolExecutionStatus.success,
        summary: '宿主日历不可用，已复制事件信息：$title',
        data: {
          'title': title,
          'startAt': startAt,
          'endAt': parsedEndAt.toIso8601String(),
          'location': location,
          'notes': notes,
          'launchStatus': result.status.name,
          'launchMode': 'clipboard_fallback',
          'fallbackAction': 'clipboard',
          'fallbackText': fallbackText,
          if (result.message != null) 'hostMessage': result.message,
        },
      );
    }

    final savedDirectly = result.message == 'eventkit_saved';
    return ToolResult(
      toolName: 'create_calendar_event',
      status: ToolExecutionStatus.success,
      summary: savedDirectly
          ? '已添加到系统日历：$title'
          : '已发起日历事件创建：$title',
      data: {
        'title': title,
        'startAt': startAt,
        'endAt': parsedEndAt.toIso8601String(),
        'location': location,
        'notes': notes,
        'launchStatus': result.status.name,
        if (savedDirectly) 'launchMode': 'eventkit_saved',
        if (result.message != null) 'hostMessage': result.message,
      },
    );
  };
}

Map<String, dynamic> _mapTavilySearchResult(Map<String, dynamic> item) {
  final url = (item['url'] as String? ?? '').trim();
  final title = (item['title'] as String? ?? url).trim();
  final snippet = (item['content'] as String? ?? '').trim();
  final source = _extractHost(url);
  final score = item['score'];
  final publishedDate = _normalizePublishedDate(
    item['published_date'] ?? item['publishedDate'],
  );

  return {
    'title': title,
    'url': url,
    'snippet': snippet,
    'source': source,
    if (score is num) 'score': score,
    if (publishedDate != null) 'publishedDate': publishedDate,
  };
}

String _extractHost(String url) {
  final uri = Uri.tryParse(url);
  if (uri == null || uri.host.trim().isEmpty) {
    return '';
  }
  return uri.host.trim();
}

String? _normalizePublishedDate(dynamic value) {
  if (value is! String) {
    return null;
  }
  final trimmed = value.trim();
  return trimmed.isEmpty ? null : trimmed;
}

Future<ShareAdapterResult> _defaultShareInvoker({
  required String text,
  String? subject,
}) async {
  final result = await SharePlus.instance.share(
    ShareParams(text: text, subject: subject),
  );

  final status = switch (result.status) {
    ShareResultStatus.success => ShareAdapterStatus.success,
    ShareResultStatus.dismissed => ShareAdapterStatus.dismissed,
    ShareResultStatus.unavailable => ShareAdapterStatus.unavailable,
  };

  return ShareAdapterResult(
    status: status,
    raw: result.raw,
  );
}

Future<HostIntentResult> _defaultHostIntentLauncher(
  HostIntentRequest request,
) async {
  try {
    Logger.i(
      _hostToolsTag,
      '发起宿主 Intent: action=${request.action}, arguments=${request.arguments}',
    );
    final response = await _hostToolsChannel.invokeMapMethod<String, dynamic>(
      'launchHostIntent',
      {
        'action': request.action,
        'arguments': request.arguments,
      },
    );

    final statusName = response?['status'] as String? ?? 'failed';
    final status = HostIntentStatus.values.firstWhere(
      (value) => value.name == statusName,
      orElse: () => HostIntentStatus.failed,
    );
    Logger.i(
      _hostToolsTag,
      '宿主 Intent 返回: action=${request.action}, status=${status.name}, message=${response?['message']}',
    );

    return HostIntentResult(
      status: status,
      message: response?['message'] as String?,
    );
  } on MissingPluginException {
    Logger.w(
      _hostToolsTag,
      '宿主 Intent 通道未实现: action=${request.action}',
    );
    return const HostIntentResult(
      status: HostIntentStatus.unavailable,
      message: 'missing_host_bridge',
    );
  } on PlatformException catch (error) {
    Logger.e(
      _hostToolsTag,
      '宿主 Intent 调用失败: action=${request.action}',
      error,
    );
    return HostIntentResult(
      status: HostIntentStatus.failed,
      message: error.message,
    );
  }
}

Future<void> _defaultClipboardWriter(String text) async {
  await Clipboard.setData(ClipboardData(text: text));
}

class _ClockTime {
  final int hour;
  final int minutes;

  const _ClockTime({
    required this.hour,
    required this.minutes,
  });
}

_ClockTime? _extractClockTime(String rawIsoText) {
  final match = RegExp(r'T(\d{2}):(\d{2})').firstMatch(rawIsoText);
  if (match == null) {
    return null;
  }

  return _ClockTime(
    hour: int.parse(match.group(1)!),
    minutes: int.parse(match.group(2)!),
  );
}

String _buildReminderFallbackText({
  required String title,
  required String dueAt,
  String? note,
}) {
  final lines = <String>[
    '提醒事项',
    '标题：$title',
    '时间：${_formatIsoWallTime(dueAt)}',
  ];
  if (note != null && note.trim().isNotEmpty) {
    lines.add('备注：${note.trim()}');
  }
  return lines.join('\n');
}

String _buildCalendarEventFallbackText({
  required String title,
  required String startAt,
  required String endAt,
  String? location,
  String? notes,
}) {
  final lines = <String>[
    '日历事件',
    '标题：$title',
    '开始：${_formatIsoWallTime(startAt)}',
    '结束：${_formatIsoWallTime(endAt)}',
  ];
  if (location != null && location.trim().isNotEmpty) {
    lines.add('地点：${location.trim()}');
  }
  if (notes != null && notes.trim().isNotEmpty) {
    lines.add('备注：${notes.trim()}');
  }
  return lines.join('\n');
}

String _formatIsoWallTime(String rawIsoText) {
  final match = RegExp(
    r'^(\d{4}-\d{2}-\d{2})T(\d{2}:\d{2})(?::\d{2}(?:\.\d+)?)?(Z|[+-]\d{2}:\d{2})?$',
  ).firstMatch(rawIsoText);
  if (match == null) {
    return rawIsoText;
  }

  final offset = match.group(3) == null
      ? ''
      : ' GMT${match.group(3) == 'Z' ? '+00:00' : match.group(3)!}';
  return '${match.group(1)!} ${match.group(2)!}$offset';
}

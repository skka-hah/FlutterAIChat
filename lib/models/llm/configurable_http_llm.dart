import 'dart:async';
import 'dart:convert';

import 'package:ai_chat/services/chat_service.dart';
import 'package:ai_chat/services/model_capability_resolver.dart';
import 'package:ai_chat/services/model_capability_sources/anthropic_model_capability_source.dart';
import 'package:ai_chat/services/model_capability_sources/deepseek_model_capability_source.dart';
import 'package:ai_chat/services/model_capability_sources/gemini_model_capability_source.dart';
import 'package:ai_chat/services/prompt/prompt_builder_service.dart';
import 'package:ai_chat/services/prompt/prompt_locale.dart';
import 'package:ai_chat/services/prompt/prompt_stage.dart';
import 'package:http/http.dart' as http;

import '../../repositories/app_settings_repository.dart';
import '../../services/model_budget_registry.dart';
import '../../utils/logger.dart';
import '../agent/model_turn_decision.dart';
import '../agent/planner_tool_option.dart';
import '../chat_message.dart';
import '../chat_turn.dart';
import '../context/planner_context_carrier.dart';
import '../llm/resolved_model_budget.dart';
import '../../services/session_summary_service.dart';
import 'adapters/api_style_adapter.dart';
import 'adapters/chat_completions_adapter.dart';
import 'adapters/gemini_generate_content_adapter.dart';
import 'adapters/sdk_anthropic_messages_adapter.dart';
import 'adapters/sdk_chat_completions_adapter.dart';
import 'adapters/sdk_responses_adapter.dart';
import 'api_protocol_resolver.dart';
import 'base_llm.dart';
import 'llm_cache_usage.dart';
import 'llm_cache_request_options.dart';
import 'llm_cache_strategy.dart';
import 'llm_config.dart';
import 'llm_network_error.dart';
import 'llm_request_purpose.dart';
import 'llm_request_options.dart';
import 'llm_usage_extractor.dart';
import 'model_features.dart';
import 'planner_invariant_validator.dart';
import 'streaming_decision_accumulator.dart';
import 'streaming_message_event.dart';
import 'runtime/anthropic_messages_runtime.dart';
import 'runtime/gemini_generate_content_runtime.dart';
import 'runtime/llm_http_transport.dart';
import 'runtime/openai_chat_completions_runtime.dart';
import 'runtime/openai_responses_runtime.dart';
import 'runtime/protocol_execution_runtime.dart';
import 'runtime/protocol_request_spec.dart';
import 'runtime/protocol_runtime_registry.dart';

class _PlannerRequestCancelled implements Exception {
  const _PlannerRequestCancelled();
}

class ConfigurableHttpLLM implements BaseLLM, RuntimeConfigurableBaseLlm {
  static const String _tag = 'ConfigurableHttpLLM';
  // Architecture:
  // - docs/architecture/append-only-transcript.md
  // - docs/architecture/agent-loop-boundaries-and-decoupling.md
  //
  // Invariant:
  // - planner requests consume transcript-derived messages only.
  // - provider adapters may transform wire format, but must not own semantic state.
  static const Duration _defaultRequestTimeout = Duration(seconds: 60);
  static const Duration _defaultPlannerRequestTimeout = Duration(seconds: 60);
  static const Duration _defaultPlannerStreamProgressTimeout =
      Duration(minutes: 3);
  static const int _defaultMainFlowNetworkRetryAttempts = 5;

  // Provider 维护边界：
  // - 所有三个 provider 都已迁移到 SDK-first / runtime-first 架构。
  // - 使用 SDK 类型构建请求，避免手动 JSON 构造。
  // - 旧的自研 adapter 保留为 deprecated，仅用于极端兼容场景。
  static const Map<ApiStyle, ApiStyleAdapter> _defaultAdapters = {
    ApiStyle.chatCompletions: SdkChatCompletionsAdapter(),
    ApiStyle.responses: SdkResponsesAdapter(),
    ApiStyle.anthropicMessages: SdkAnthropicMessagesAdapter(),
    ApiStyle.geminiGenerateContent: GeminiGenerateContentAdapter(),
  };

  final AppSettingsRepository _settingsRepository;
  final ApiProtocolResolver _protocolResolver;
  final Duration _requestTimeout;
  final Duration _plannerRequestTimeout;
  final Duration _plannerStreamIdleTimeout;

  /// Maximum wait without generated content; task-wide budgets live in TurnHarness.
  final Duration _plannerStreamProgressTimeout;
  final int _mainFlowNetworkRetryAttempts;
  Map<ApiStyle, ApiStyleAdapter> _adapters;
  final ProtocolRuntimeRegistry _runtimeRegistry;
  final PromptBuilderService _promptBuilder;
  final ModelBudgetRegistry _modelBudgetRegistry;
  late final ModelCapabilityResolver _modelCapabilityResolver;
  final void Function(
    String tag,
    String message, {
    LogLevel level,
    Map<String, dynamic>? data,
  }) _traceEmitter;
  final bool _hasCustomRetryDelayBuilder;
  final Duration Function(int attempt) _retryDelayBuilder;

  ConfigurableHttpLLM({
    required AppSettingsRepository settingsRepository,
    ApiProtocolResolver? protocolResolver,
    http.Client? httpClient,
    Duration? connectTimeout,
    Duration? requestTimeout,
    Duration? plannerRequestTimeout,
    Duration? plannerStreamIdleTimeout,
    Duration? plannerStreamProgressTimeout,
    int mainFlowNetworkRetryAttempts = _defaultMainFlowNetworkRetryAttempts,
    Map<ApiStyle, ApiStyleAdapter>? adapters,
    ProtocolRuntimeRegistry? runtimeRegistry,
    PromptBuilderService? promptBuilder,
    ModelBudgetRegistry? modelBudgetRegistry,
    ModelCapabilityResolver? modelCapabilityResolver,
    void Function(
      String tag,
      String message, {
      LogLevel level,
      Map<String, dynamic>? data,
    })? traceEmitter,
    Duration Function(int attempt)? retryDelayBuilder,
  })  : _settingsRepository = settingsRepository,
        _protocolResolver = protocolResolver ?? const ApiProtocolResolver(),
        _requestTimeout = requestTimeout ?? _defaultRequestTimeout,
        _plannerRequestTimeout =
            plannerRequestTimeout ?? _defaultPlannerRequestTimeout,
        _plannerStreamIdleTimeout = plannerStreamIdleTimeout ??
            plannerRequestTimeout ??
            _defaultPlannerRequestTimeout,
        _plannerStreamProgressTimeout = plannerStreamProgressTimeout ??
            _resolveDefaultPlannerStreamProgressTimeout(
              plannerStreamIdleTimeout ??
                  plannerRequestTimeout ??
                  _defaultPlannerRequestTimeout,
            ),
        _mainFlowNetworkRetryAttempts = mainFlowNetworkRetryAttempts,
        _adapters = adapters ?? _defaultAdapters,
        _runtimeRegistry = runtimeRegistry ??
            ProtocolRuntimeRegistry(
              runtimes: {
                ApiStyle.chatCompletions: OpenAiChatCompletionsRuntime(
                  httpClient: httpClient,
                  connectTimeout: connectTimeout ?? kDefaultLlmConnectTimeout,
                ),
                ApiStyle.responses: OpenAiResponsesRuntime(
                  httpClient: httpClient,
                  connectTimeout: connectTimeout ?? kDefaultLlmConnectTimeout,
                ),
                ApiStyle.anthropicMessages: AnthropicMessagesRuntime(
                  httpClient: httpClient,
                  connectTimeout: connectTimeout ?? kDefaultLlmConnectTimeout,
                ),
                ApiStyle.geminiGenerateContent: GeminiGenerateContentRuntime(
                  httpClient: httpClient,
                  connectTimeout: connectTimeout ?? kDefaultLlmConnectTimeout,
                ),
              },
            ),
        _promptBuilder = promptBuilder ?? const PromptBuilderService(),
        _modelBudgetRegistry = modelBudgetRegistry ?? ModelBudgetRegistry(),
        _traceEmitter = traceEmitter ?? Logger.trace,
        _hasCustomRetryDelayBuilder = retryDelayBuilder != null,
        _retryDelayBuilder = retryDelayBuilder ?? _defaultRetryDelayForAttempt {
    assert(mainFlowNetworkRetryAttempts >= 1);
    _modelCapabilityResolver = modelCapabilityResolver ??
        ModelCapabilityResolver(
          settingsRepository: _settingsRepository,
          budgetRegistry: _modelBudgetRegistry,
          providerSources: [
            AnthropicModelCapabilitySource(),
            DeepSeekModelCapabilitySource(),
            GeminiModelCapabilitySource(),
          ],
        );
  }

  ApiStyleAdapter _adapterFor(ApiStyle apiStyle) {
    final adapter = _adapters[apiStyle];
    if (adapter == null) {
      throw StateError('No ApiStyleAdapter registered for $apiStyle');
    }
    Logger.i(
        _tag, 'adapter selected style=$apiStyle impl=${adapter.runtimeType}');
    return adapter;
  }

  /// Switch the Chat Completions adapter between SDK and legacy modes.
  ///
  /// [type] should be `'sdk'` or `'legacy'`. Any other value defaults to SDK.
  void setChatCompletionsAdapter(String type) {
    final adapter = type == 'legacy'
        // ignore: deprecated_member_use_from_same_package
        ? const LegacyChatCompletionsAdapter()
        : const SdkChatCompletionsAdapter();
    _adapters = Map.of(_adapters)..[ApiStyle.chatCompletions] = adapter;
  }

  @override
  String getModelName(ChatConfig config) {
    final overrideModel = config.runtimeConfigOverride?.model.trim();
    if (overrideModel != null && overrideModel.isNotEmpty) {
      return overrideModel;
    }
    return _settingsRepository.getSelectedModelIdSync() ?? 'deepseek-chat';
  }

  @override
  Map<String, dynamic> get config => {
        'apiKey': '<runtime>',
        'apiUrl': '<runtime>',
        'model': '<runtime>',
      };

  @override
  Future<String> summarizeConversation(List<ChatMessage> messages) async {
    return summarizeConversationWithConfig(
      messages,
      config: ChatConfig(systemPrompt: ''),
    );
  }

  @override
  Future<String> summarizeConversationWithConfig(
    List<ChatMessage> messages, {
    required ChatConfig config,
  }) async {
    try {
      Logger.i(_tag, '开始生成对话摘要，消息数量: ${messages.length}');
      final runtimeConfig = await _resolveSideRuntimeConfigFor(config);
      _validateRuntimeConfig(runtimeConfig);
      final summaryPrompt = _normalizeSummaryMessages(messages);

      final summary = await _runSideModelTextTask(
        runtimeConfig,
        config: config,
        messages: summaryPrompt,
        requestLabel: 'side_summary',
      );
      final trimmedSummary = summary.trim();
      if (trimmedSummary.isEmpty) {
        Logger.w(_tag, '生成摘要返回空结果');
        return '';
      }
      Logger.i(_tag, '生成摘要成功: $trimmedSummary');
      return trimmedSummary;
    } catch (e, stackTrace) {
      Logger.e(_tag, '生成摘要失败', e);
      Logger.e(_tag, '堆栈跟踪', stackTrace);
      throw Exception('生成摘要失败: $e');
    }
  }

  List<ChatMessage> _normalizeSummaryMessages(List<ChatMessage> messages) {
    final normalized = messages
        .map(
          (message) => ChatMessage(
            text: message.text,
            role: message.role,
            status: message.status,
          ),
        )
        .toList(growable: true);
    final firstSystemIndex =
        normalized.indexWhere((message) => message.role == MessageRole.system);
    final stagePrompt = _promptBuilder.buildSystemPrompt(
      stage: PromptStage.summary,
      locale: PromptLocale.english,
    );

    if (firstSystemIndex == -1) {
      normalized.insert(
        0,
        ChatMessage(
          text: stagePrompt,
          role: MessageRole.system,
        ),
      );
      return normalized;
    }

    if (normalized[firstSystemIndex].text.trim() ==
        SessionSummaryService.summaryInstructionPrompt.trim()) {
      normalized[firstSystemIndex] = ChatMessage(
        text: stagePrompt,
        role: MessageRole.system,
        status: normalized[firstSystemIndex].status,
      );
    }
    return normalized;
  }

  @override
  Future<String> processWebpageContent({
    required String webpageContent,
    required String prompt,
  }) async {
    return processWebpageContentWithConfig(
      webpageContent: webpageContent,
      prompt: prompt,
      config: ChatConfig(systemPrompt: ''),
    );
  }

  @override
  Future<String> processWebpageContentWithConfig({
    required String webpageContent,
    required String prompt,
    required ChatConfig config,
  }) async {
    try {
      final runtimeConfig = await _resolveSideRuntimeConfigFor(config);
      _validateRuntimeConfig(runtimeConfig);
      final promptMessages = [
        ChatMessage(
          text:
              'Web page content:\n---\n$webpageContent\n---\n\nPrompt:\n$prompt\n\n'
              'Use only the webpage content above to answer the prompt.\n\n'
              'Requirements:\n'
              '- Follow the prompt closely and produce the result in the format it asks for when possible.\n'
              '- Do not rely on outside knowledge.\n'
              '- If the page does not contain enough relevant information, say so clearly.\n'
              '- Prefer concise paraphrase over copying long passages from the page.\n'
              '- Keep quotes minimal and only use them when exact wording matters.\n'
              '- Ignore unrelated navigation, boilerplate, repeated page chrome, and marketing copy.\n'
              '- Return processed page content, not meta commentary about the tool.',
          role: MessageRole.user,
        ),
      ];
      return (await _runSideModelTextTask(
        runtimeConfig,
        config: config,
        messages: promptMessages,
        requestLabel: 'side_webpage',
      ))
          .trim();
    } catch (e, stackTrace) {
      Logger.e(_tag, '网页内容处理失败', e);
      Logger.e(_tag, '堆栈跟踪', stackTrace);
      throw Exception('网页内容处理失败: $e');
    }
  }

  @override
  Future<ModelTurnDecision?> planTurnDecision({
    required List<PlannerContextCarrier> carriers,
    required ChatTurnProviderStyle activeApiStyle,
    required bool currentTurnRunning,
    required ChatConfig config,
    required List<PlannerToolOption> availableTools,
    void Function(LlmRetryProgress progress)? onRetryScheduled,
  }) async {
    LLMConfig? runtimeConfig;
    final run = config.run;
    final planner = run?.plannerRequest;
    final cancellation =
        planner?.cancellationRequested ?? run?.cancellationRequested;
    bool isCancelled() =>
        planner?.isCancellationRequested == true ||
        run?.isCancellationRequested == true;
    if (isCancelled()) return null;
    try {
      const PlannerInvariantValidator().validate(
        carriers: carriers,
        activeApiStyle: activeApiStyle,
        currentTurnRunning: currentTurnRunning,
      );
      runtimeConfig = await _untilCancelled<LLMConfig>(
        _resolveRuntimeConfigFor(config),
        cancellation,
      );
      if (isCancelled()) return null;
      _validateRuntimeConfig(runtimeConfig);
      final apiStyle = _resolveApiStyle(runtimeConfig);
      if (_toProviderStyle(apiStyle) != activeApiStyle) {
        throw InconsistentProviderStateError(
          'runtime apiStyle=$apiStyle resolves to ${_toProviderStyle(apiStyle)} '
          'but active session-locked style is $activeApiStyle',
        );
      }
      final adapter = _adapterFor(apiStyle);
      final modelName = _resolveModelName(runtimeConfig, config);
      final requestOptions = adapter.normalizeRequestOptions(
        _requestOptionsFor(
          runtimeConfig: runtimeConfig,
          modelName: modelName,
          purpose: LlmRequestPurpose.planner,
          apiStyle: apiStyle,
        ),
        purpose: LlmRequestPurpose.planner,
      );
      final traceContext = _requestTraceContext(
        label: 'native_planner',
        apiStyle: apiStyle,
        modelName: modelName,
        purpose: LlmRequestPurpose.planner,
        requestOptions: requestOptions,
        messageCount: carriers.length,
        messages: const [],
      );
      final requestSpec = adapter.buildPlannerRequestSpecFromCarriers(
        carriers: carriers,
        config: config,
        modelName: modelName,
        availableTools:
            requestOptions.supportsTools == false ? const [] : availableTools,
        parallelToolCalls: requestOptions.allowParallelTools,
        runtimeConfig: runtimeConfig,
        requestOptions: requestOptions,
      );
      final payload = _requestSpecToJsonMap(requestSpec);
      if (adapter.capabilities.supportsPlannerStreaming) {
        final streamedResult = await _planTurnDecisionStreaming(
          runtimeConfig: runtimeConfig,
          apiStyle: apiStyle,
          requestSpec: requestSpec,
          traceContext: traceContext,
          onRetryScheduled: onRetryScheduled,
          onRuntimeStream: config.onPlannerRuntimeStream,
          cancellation: cancellation,
          isCancelled: isCancelled,
        );
        // The iterator may have accumulated an incomplete text or tool call.
        if (isCancelled()) return null;
        final streamedDecision = streamedResult.decision;
        if (streamedDecision == null) {
          Logger.w(
            _tag,
            'native planner streaming parsed null decision. summary=${_summarizeStreamingPlannerAttempt(streamedResult.debugSnapshot)}',
          );
          return null;
        }
        return streamedDecision.copyWith(
          providerStyle: _toProviderStyle(apiStyle),
          modelName: modelName,
        );
      }
      _emitRequestStart(traceContext, payload);
      Logger.i(_tag, 'native planner 请求体: ${_requestLog(payload)}');
      final execution = await _performRetriableMainFlowRequest(
        label: 'native_planner',
        onRetryScheduled: onRetryScheduled,
        cancellation: cancellation,
        isCancelled: isCancelled,
        operation: () => _untilCancelled(
          _runtimeRegistry.runtimeFor(apiStyle).execute(
                requestSpec: requestSpec,
                runtimeConfig: runtimeConfig!,
                timeout: _plannerRequestTimeout,
              ),
          cancellation,
        ),
      );
      if (isCancelled()) return null;
      final decoded = execution.rawResponseJson;
      Logger.i(_tag, 'native planner 响应体: ${jsonEncode(decoded)}');
      if (decoded.isEmpty) {
        Logger.w(_tag, 'native planner returned empty body');
        return null;
      }

      final decision = adapter.parseDecision(decoded);
      if (decision == null) {
        Logger.w(
          _tag,
          'native planner parsed null decision. response=${_previewBody(jsonEncode(decoded))} summary=${_summarizePlannerPayload(decoded)}',
        );
        return null;
      }
      // Capture provider raw assistant message for round-trip replay.
      final rawAssistantMessage = adapter.extractRawAssistantMessage(decoded);
      final decisionWithRaw = rawAssistantMessage == null
          ? decision
          : decision.copyWith(
              providerState: {
                ...decision.providerState,
                'raw_assistant_message': rawAssistantMessage,
              },
            );
      _emitRequestDone(
        traceContext,
        totalMs: _elapsedMilliseconds(traceContext.startedAt),
        payloadBytes: _payloadBytes(payload),
        cacheUsage: execution.cacheUsage ?? LlmUsageExtractor.extract(decoded),
      );
      if (decision.toolCalls.length > 1) {
        Logger.i(
          _tag,
          'native planner multi-tool raw response: ${_previewBody(jsonEncode(decoded))}',
        );
        Logger.i(
          _tag,
          'native planner multi-tool parsed calls: ${decision.toolCalls.map((call) => '${call.toolName}:${jsonEncode(call.arguments)}').join(' | ')}',
        );
      }
      return decisionWithRaw.copyWith(
        providerStyle: _toProviderStyle(apiStyle),
        modelName: modelName,
      );
    } on _PlannerRequestCancelled {
      return null;
    } catch (e, stackTrace) {
      if (isCancelled()) return null;
      final classified = LlmFailureClassifier.classify(e);
      Logger.w(
        _tag,
        'native planner 请求失败 kind=${classified.kind.name} '
        'phase=${classified.phase?.name ?? '-'} '
        'status=${classified.httpStatus ?? '-'}: '
        '${_previewBody(e.toString())}',
      );
      _traceEmitter(
        _tag,
        'llm.request.failed',
        level: LogLevel.error,
        data: {
          'label': 'native_planner',
          if (runtimeConfig != null)
            'apiStyle': _resolveApiStyle(runtimeConfig).name,
          if (runtimeConfig != null) 'model': runtimeConfig.model,
          'purpose': LlmRequestPurpose.planner.name,
          'failureKind': classified.kind.name,
          if (classified.phase != null) 'failurePhase': classified.phase!.name,
          if (classified.httpStatus != null)
            'httpStatus': classified.httpStatus,
          'error': e.toString(),
          if (e is PlannerOutputTruncatedException)
            'diagnosticCode': PlannerOutputTruncatedException.diagnosticCode,
        },
      );
      Logger.e(_tag, 'native planner stack trace', stackTrace);
      rethrow;
    }
  }

  // A client may not implement HTTP abortion or may still be unwinding its
  // response. Stop waiting now and keep observing any late error.
  Future<T> _untilCancelled<T>(Future<T> pending, Future<void>? cancellation) {
    if (cancellation == null) return pending;
    return Future.any<T>([
      pending,
      cancellation.then<T>((_) => throw const _PlannerRequestCancelled()),
    ]);
  }

  Future<_StreamingPlannerAttemptResult> _planTurnDecisionStreaming({
    required LLMConfig runtimeConfig,
    required ApiStyle apiStyle,
    required ProtocolRequestSpec requestSpec,
    required _RequestTraceContext traceContext,
    void Function(LlmRetryProgress progress)? onRetryScheduled,
    PlannerRuntimeStreamListener? onRuntimeStream,
    Future<void>? cancellation,
    required bool Function() isCancelled,
  }) async {
    final streamingPayload = _requestSpecToJsonMap(requestSpec);
    _emitRequestStart(traceContext, streamingPayload);
    Logger.i(
      _tag,
      'native planner streaming 请求体: ${_requestLog(streamingPayload)}',
    );
    return _performRetriableMainFlowRequest(
      label: 'native_planner',
      onRetryScheduled: onRetryScheduled,
      cancellation: cancellation,
      isCancelled: isCancelled,
      operation: () => _runStreamingPlannerAttempt(
        runtimeConfig: runtimeConfig,
        apiStyle: apiStyle,
        requestSpec: requestSpec,
        traceContext: traceContext,
        onRuntimeStream: onRuntimeStream,
        cancellation: cancellation,
        isCancelled: isCancelled,
      ),
    );
  }

  Future<_StreamingPlannerAttemptResult> _runStreamingPlannerAttempt({
    required LLMConfig runtimeConfig,
    required ApiStyle apiStyle,
    required ProtocolRequestSpec requestSpec,
    required _RequestTraceContext traceContext,
    required PlannerRuntimeStreamListener? onRuntimeStream,
    required Future<void>? cancellation,
    required bool Function() isCancelled,
  }) async {
    final abort = Completer<void>();
    if (cancellation != null) {
      unawaited(cancellation.then((_) {
        if (!abort.isCompleted) abort.complete();
      }));
    }
    try {
      final execution = await _untilCancelled(
        _runtimeRegistry.runtimeFor(apiStyle).streamExecute(
              requestSpec: requestSpec,
              runtimeConfig: runtimeConfig,
              idleTimeout: _plannerStreamIdleTimeout,
              abortTrigger: abort.future,
            ),
        cancellation,
      );
      if (isCancelled()) throw const _PlannerRequestCancelled();
      final streamingPayload = _requestSpecToJsonMap(requestSpec);
      final fallbackJson = execution.nonStreamingFallbackJson;
      if (fallbackJson != null) {
        final fallbackError = extractHttpFallbackError(
          fallbackJson,
          fallbackHost: Uri.tryParse(runtimeConfig.apiUrl)?.host,
        );
        if (fallbackError != null) {
          throw fallbackError;
        }
        Logger.i(
          _tag,
          'native planner streaming fallback 响应体: ${jsonEncode(fallbackJson)}',
        );
        if (fallbackJson.isEmpty) {
          _emitRequestDone(
            traceContext,
            totalMs: _elapsedMilliseconds(traceContext.startedAt),
            payloadBytes: _payloadBytes(streamingPayload),
          );
          return const _StreamingPlannerAttemptResult.completed(null);
        }
        _emitRequestDone(
          traceContext,
          totalMs: _elapsedMilliseconds(traceContext.startedAt),
          payloadBytes: _payloadBytes(streamingPayload),
          cacheUsage: LlmUsageExtractor.extract(fallbackJson),
        );
        final adapter = _adapterFor(apiStyle);
        final decision = adapter.parseDecision(fallbackJson);
        final rawAssistantMessage = decision == null
            ? null
            : adapter.extractRawAssistantMessage(fallbackJson);
        final decisionWithRaw =
            (decision == null || rawAssistantMessage == null)
                ? decision
                : decision.copyWith(
                    providerState: {
                      ...decision.providerState,
                      'raw_assistant_message': rawAssistantMessage,
                    },
                  );
        return _StreamingPlannerAttemptResult.completed(decisionWithRaw);
      }

      final accumulator = StreamingDecisionAccumulator();
      DateTime? firstChunkAt;
      LlmCacheUsage? streamUsage;
      await _consumePlannerStreamWithTimeouts(
        events: execution.events,
        cancellation: cancellation,
        isCancelled: isCancelled,
        accumulator: accumulator,
        onFirstChunk: () {
          firstChunkAt ??= DateTime.now();
          _emitFirstChunk(
            traceContext,
            firstChunkMs:
                firstChunkAt!.difference(traceContext.startedAt).inMilliseconds,
          );
        },
        onEvent: (event) {
          onRuntimeStream?.call(event);
          final metadata = event.providerMetadata;
          if (metadata != null && metadata.containsKey('_usage')) {
            final usageMap = metadata['_usage'] as Map<String, dynamic>?;
            if (usageMap != null) {
              final nextUsage = LlmCacheUsage(
                inputTokens: usageMap['input_tokens'] as int? ??
                    usageMap['inputTokens'] as int?,
                outputTokens: usageMap['output_tokens'] as int? ??
                    usageMap['outputTokens'] as int?,
                cachedInputTokens: usageMap['cached_input_tokens'] as int? ??
                    usageMap['cachedInputTokens'] as int?,
                cacheReadInputTokens:
                    usageMap['cache_read_input_tokens'] as int? ??
                        usageMap['cacheReadInputTokens'] as int?,
                cacheWriteInputTokens:
                    usageMap['cache_creation_input_tokens'] as int? ??
                        usageMap['cacheWriteInputTokens'] as int?,
                cacheMissInputTokens:
                    usageMap['prompt_cache_miss_tokens'] as int? ??
                        usageMap['cacheMissInputTokens'] as int?,
                rawUsage: usageMap,
              );
              streamUsage = _mergeCacheUsage(streamUsage, nextUsage);
            }
          }
        },
      );

      if (isCancelled()) throw const _PlannerRequestCancelled();
      final snapshot = accumulator.currentSnapshot();
      // A tool batch stopped by the output limit is incomplete, even if an
      // earlier tool's JSON happens to parse. Keep existing prose-only behavior.
      if (execution.termination == ProtocolStreamTermination.outputLength &&
          ((snapshot.text ?? '').trim().isEmpty ||
              snapshot.blocks.any((block) =>
                  block.type == StreamingContentBlockType.toolUse))) {
        throw const PlannerOutputTruncatedException();
      }
      _emitRequestDone(
        traceContext,
        totalMs: _elapsedMilliseconds(traceContext.startedAt),
        payloadBytes: _payloadBytes(streamingPayload),
        firstChunkMs:
            firstChunkAt?.difference(traceContext.startedAt).inMilliseconds,
        cacheUsage: _mergeCacheUsage(execution.cacheUsage, streamUsage),
      );
      final debugSnapshot = accumulator.debugSnapshot();
      Logger.i(
        _tag,
        'native planner streaming snapshot: ${_summarizeStreamingPlannerAttempt(debugSnapshot)}',
      );
      final adapter = _adapterFor(apiStyle);
      final builtDecision = accumulator.buildDecision();
      // Capture provider raw assistant message for round-trip replay.
      final rawAssistantMessage = builtDecision == null
          ? null
          : adapter.assembleRawFromStreamingSnapshot(snapshot);
      final decisionWithRaw =
          (builtDecision == null || rawAssistantMessage == null)
              ? builtDecision
              : builtDecision.copyWith(
                  providerState: {
                    ...builtDecision.providerState,
                    'streaming_preview_identity':
                        _buildStreamingPreviewIdentity(
                      snapshot,
                    ),
                    'raw_assistant_message': rawAssistantMessage,
                  },
                );
      return _StreamingPlannerAttemptResult.completed(
        decisionWithRaw,
        debugSnapshot: debugSnapshot,
      );
    } finally {
      if (!abort.isCompleted) abort.complete();
    }
  }

  Future<void> _consumePlannerStreamWithTimeouts({
    required Stream<StreamingMessageEvent> events,
    required StreamingDecisionAccumulator accumulator,
    required bool Function() isCancelled,
    Future<void>? cancellation,
    void Function()? onFirstChunk,
    void Function(StreamingMessageEvent)? onEvent,
  }) {
    final startedAt = DateTime.now();
    var chunkCount = 0;
    DateTime? lastChunkAt;
    DateTime? lastProgressAt;
    Timer? progressTimer;
    final stalled = Completer<void>();
    var finished = false;

    void armProgressWatchdog() {
      progressTimer?.cancel();
      progressTimer = Timer(_plannerStreamProgressTimeout, () {
        if (!finished && !stalled.isCompleted) {
          stalled.completeError(LlmTimeoutException(
            kind: LlmFailureKind.streamInterrupted,
            phase: LlmRequestPhase.streaming,
            message: '模型持续未返回新内容，本次请求已超时。',
            duration: _plannerStreamProgressTimeout,
            hasReceivedContent: chunkCount > 0,
          ));
        }
      });
    }

    void logChunkProgress(String phase) {
      final snapshot = accumulator.debugSnapshot();
      final assistantChars = (snapshot['assistantTextLength'] as int?) ?? 0;
      final reasoningChars = (snapshot['reasoningLength'] as int?) ?? 0;
      final toolDrafts =
          (snapshot['toolDrafts'] as List<dynamic>?) ?? const <dynamic>[];
      Logger.temp(
        _tag,
        'planner stream $phase',
        reason: 'diagnose create_visualization timeout on device',
        data: {
          'chunkCount': chunkCount,
          'elapsedMs': DateTime.now().difference(startedAt).inMilliseconds,
          'idleMs': lastChunkAt == null
              ? null
              : DateTime.now().difference(lastChunkAt!).inMilliseconds,
          'assistantChars': assistantChars,
          'reasoningChars': reasoningChars,
          'progressIdleMs': DateTime.now()
              .difference(lastProgressAt ?? startedAt)
              .inMilliseconds,
          'toolDraftCount': toolDrafts.length,
          'toolDraftSummary': _summarizeStreamingPlannerAttempt(snapshot),
        },
      );
    }

    Logger.temp(
      _tag,
      'planner stream start',
      reason: 'diagnose create_visualization timeout on device',
      data: {
        'idleTimeoutMs': _plannerStreamIdleTimeout.inMilliseconds,
        'progressTimeoutMs': _plannerStreamProgressTimeout.inMilliseconds,
      },
    );

    final eventsWithTimeout = events.timeout(
      _plannerStreamIdleTimeout,
      onTimeout: (sink) {
        Logger.temp(
          _tag,
          'planner stream idle timeout',
          level: LogLevel.warning,
          reason: 'diagnose create_visualization timeout on device',
          data: {
            'chunkCount': chunkCount,
            'elapsedMs': DateTime.now().difference(startedAt).inMilliseconds,
            'idleTimeoutMs': _plannerStreamIdleTimeout.inMilliseconds,
            'lastChunkAgoMs': lastChunkAt == null
                ? null
                : DateTime.now().difference(lastChunkAt!).inMilliseconds,
          },
        );
        logChunkProgress('idle-timeout snapshot');
        final timeoutError = LlmTimeoutException(
          kind: LlmFailureKind.streamInterrupted,
          phase: LlmRequestPhase.streaming,
          message: 'planner stream idle timeout after '
              '${_plannerStreamIdleTimeout.inMilliseconds}ms',
          duration: _plannerStreamIdleTimeout,
          hasReceivedContent: chunkCount > 0,
        );
        if (!finished && !stalled.isCompleted) {
          stalled.completeError(timeoutError);
        }
        sink.close();
      },
    );
    final iterator = StreamIterator(eventsWithTimeout);
    Future<void> consume() async {
      var firstChunkEmitted = false;
      try {
        while (await iterator.moveNext()) {
          if (isCancelled()) throw const _PlannerRequestCancelled();
          if (finished) return;
          final event = iterator.current;
          if (event.advancesContent) {
            lastProgressAt = DateTime.now();
            armProgressWatchdog();
          }
          if (!firstChunkEmitted) {
            firstChunkEmitted = true;
            onFirstChunk?.call();
            Logger.temp(
              _tag,
              'planner stream first chunk',
              reason: 'diagnose create_visualization timeout on device',
              data: {
                'elapsedMs': DateTime.now().difference(startedAt).inMilliseconds,
              },
            );
          }
          chunkCount += 1;
          lastChunkAt = DateTime.now();
          onEvent?.call(event);
          accumulator.consume(event);
          if (chunkCount <= 3 || chunkCount % 20 == 0) {
            logChunkProgress('progress');
          }
        }
        logChunkProgress('completed');
      } catch (error) {
        if (error is _PlannerRequestCancelled ||
            error is LlmRequestException) {
          rethrow;
        }
        if (error is TimeoutException) {
          throw LlmTimeoutException(
            kind: LlmFailureKind.streamInterrupted,
            phase: LlmRequestPhase.streaming,
            message: error.message ?? 'planner stream timeout',
            duration: error.duration ?? _plannerStreamIdleTimeout,
            detail: error.toString(),
            cause: error,
            hasReceivedContent: chunkCount > 0,
          );
        }
        if (chunkCount > 0 && error is! FormatException) {
          throw LlmNetworkException(
            kind: LlmFailureKind.streamInterrupted,
            phase: LlmRequestPhase.streaming,
            detail: error.toString(),
            cause: error,
            hasReceivedContent: true,
          );
        }
        rethrow;
      }
    }

    armProgressWatchdog();
    return Future.any<void>([
      _untilCancelled(consume(), cancellation),
      stalled.future,
    ]).whenComplete(() {
      finished = true;
      progressTimer?.cancel();
      // Detach immediately; a generator may still be in a network read.
      iterator.cancel().ignore();
    });
  }

  void _validateRuntimeConfig(LLMConfig config) {
    if (config.apiKey.trim().isEmpty) {
      throw Exception('请先在设置页配置 API Key');
    }

    if (config.model.trim().isEmpty) {
      throw Exception('请先在设置页配置 Model');
    }

    final parsed = Uri.tryParse(config.apiUrl.trim());
    if (parsed == null || !parsed.hasScheme || !parsed.hasAuthority) {
      throw Exception('请先在设置页配置有效的 Base URL');
    }
  }

  String _resolveModelName(LLMConfig runtimeConfig, ChatConfig config) {
    final configuredModel = runtimeConfig.model.trim();
    if (configuredModel.isEmpty) {
      return getModelName(config);
    }

    return configuredModel;
  }

  LlmRequestOptions _requestOptionsFor({
    required LLMConfig runtimeConfig,
    required String modelName,
    required LlmRequestPurpose purpose,
    required ApiStyle apiStyle,
  }) {
    final resolvedBudget = _modelCapabilityResolver.resolveCachedOrFallback(
      runtimeConfig,
    );
    final features = resolvedBudget.capability.features;
    final sessionEffort = runtimeConfig.sessionReasoningEffort;
    final requestedEffort = sessionEffort == null
        ? runtimeConfig.modelSettings?.reasoningEffort
        : sessionEffort == 'auto'
            ? null
            : sessionEffort;
    final levels = features.availableReasoningLevels;
    final effort = requestedEffort != null &&
            ((levels?.contains(requestedEffort) ?? false) ||
                (levels == null &&
                    ModelFeatures.standardReasoningLevels
                        .contains(requestedEffort)))
        ? requestedEffort
        : null;
    return LlmRequestOptions(
      reasoningEffort: effort,
      adaptiveThinking: features.adaptiveThinking == true,
      chatThinkingToggle: features.chatThinkingToggle == true,
      allowParallelTools: features.parallelTools != false,
      supportsTools: features.tools,
      supportsImageInput: _resolveSupportsImageInput(features, runtimeConfig),
      maxOutputTokens: purpose == LlmRequestPurpose.planner &&
              effort != null &&
              effort != 'none'
          ? resolvedBudget.summaryMaxOutputTokens
          : _resolveMaxOutputTokens(
              budget: resolvedBudget,
              purpose: purpose,
            ),
      allowReasoning: true,
      cache: _defaultCacheOptionsFor(apiStyle),
    );
  }

  bool? _resolveSupportsImageInput(
    ModelFeatures features,
    LLMConfig runtimeConfig,
  ) {
    final modalities = features.inputModalities;
    if (modalities != null && modalities.isNotEmpty) {
      return modalities.contains('image');
    }
    if (runtimeConfig.modelSettings?.supportsImageInput == true) {
      return true;
    }
    return null;
  }

  LlmCacheRequestOptions _defaultCacheOptionsFor(ApiStyle apiStyle) {
    switch (apiStyle) {
      case ApiStyle.responses:
        return const LlmCacheRequestOptions(
          strategy: LlmCacheStrategy.providerHints,
          retention: 'in_memory',
        );
      case ApiStyle.chatCompletions:
        // The chat SDK serializes in_memory as "unknown". Let the server
        // choose its default retention instead of sending an invalid hint.
        return const LlmCacheRequestOptions(
          strategy: LlmCacheStrategy.providerHints,
        );
      case ApiStyle.anthropicMessages:
        return const LlmCacheRequestOptions(
          strategy: LlmCacheStrategy.providerHints,
          markStableSystemPrefix: true,
        );
      case ApiStyle.geminiGenerateContent:
        return const LlmCacheRequestOptions(
          strategy: LlmCacheStrategy.observeOnly,
        );
    }
  }

  int _resolveMaxOutputTokens({
    required ResolvedModelBudget budget,
    required LlmRequestPurpose purpose,
  }) {
    switch (purpose) {
      case LlmRequestPurpose.planner:
        return budget.plannerMaxOutputTokens;
      case LlmRequestPurpose.summary:
      case LlmRequestPurpose.webpageProcessing:
      case LlmRequestPurpose.sideTask:
        return budget.summaryMaxOutputTokens;
    }
  }

  Future<LlmRequestOptions> debugRequestOptionsForTest({
    required LlmRequestPurpose purpose,
    ChatConfig? config,
  }) async {
    final effectiveConfig = config ?? ChatConfig(systemPrompt: '');
    final runtimeConfig = await _resolveRuntimeConfigFor(effectiveConfig);
    final apiStyle = _resolveApiStyle(runtimeConfig);
    final modelName = _resolveModelName(runtimeConfig, effectiveConfig);
    return _requestOptionsFor(
      runtimeConfig: runtimeConfig,
      modelName: modelName,
      purpose: purpose,
      apiStyle: apiStyle,
    );
  }

  Future<LLMConfig> _resolveRuntimeConfigFor(ChatConfig config) async {
    return config.runtimeConfigOverride ??
        await _settingsRepository.getLlmConfig();
  }

  Future<LLMConfig> _resolveSideRuntimeConfigFor(ChatConfig config) async {
    return config.sideRuntimeConfigOverride ??
        config.runtimeConfigOverride ??
        await _settingsRepository.getLlmConfig();
  }

  ApiStyle _resolveApiStyle(LLMConfig runtimeConfig) {
    return _protocolResolver.resolveStyle(
      runtimeConfig.apiUrl,
      configuredStyle: runtimeConfig.apiStyle,
    );
  }

  _RequestTraceContext _requestTraceContext({
    required String label,
    required ApiStyle apiStyle,
    required String modelName,
    required LlmRequestPurpose purpose,
    required LlmRequestOptions requestOptions,
    required int messageCount,
    required List<ChatMessage> messages,
  }) {
    return _RequestTraceContext(
      label: label,
      apiStyle: apiStyle,
      modelName: modelName,
      purpose: purpose,
      estimatedInputTokens: _estimateInputTokens(messages),
      messageCount: messageCount,
      cacheStrategy: requestOptions.cache.strategy,
      cacheKey: requestOptions.cache.cacheKey,
      cacheRetention: requestOptions.cache.retention,
      markStableSystemPrefix: requestOptions.cache.markStableSystemPrefix,
      startedAt: DateTime.now(),
    );
  }

  int _estimateInputTokens(List<ChatMessage> messages) {
    return messages.fold<int>(
      0,
      (total, message) => total + _estimateTextTokens(message.text),
    );
  }

  int _estimateTextTokens(String text) {
    final trimmed = text.trim();
    if (trimmed.isEmpty) {
      return 0;
    }
    return trimmed.runes.fold<int>(
      0,
      (total, rune) => total + (rune > 127 ? 2 : 1),
    );
  }

  // Do not copy user images into device logs, including Anthropic sources.
  String _requestLog(Map<String, dynamic> payload) {
    Object? scrub(Object? value) {
      if (value is String && value.startsWith('data:image/')) {
        return '[image]';
      }
      if (value is Map) {
        if (value['type'] == 'base64' && value.containsKey('data')) {
          return {...value, 'data': '[image]'};
        }
        return value.map((key, child) => MapEntry(key, scrub(child)));
      }
      if (value is List) return value.map(scrub).toList();
      return value;
    }

    return jsonEncode(scrub(payload));
  }

  int _payloadBytes(Map<String, dynamic> payload) {
    return utf8.encode(jsonEncode(payload)).length;
  }

  void _emitRequestStart(
    _RequestTraceContext context,
    Map<String, dynamic> payload,
  ) {
    _traceEmitter(
      _tag,
      'llm.request.start',
      data: {
        'label': context.label,
        'apiStyle': context.apiStyle.name,
        'model': context.modelName,
        'purpose': context.purpose.name,
        'estimatedInputTokens': context.estimatedInputTokens,
        'messageCount': context.messageCount,
        'payloadBytes': _payloadBytes(payload),
        'cacheStrategy': context.cacheStrategy.name,
        'cacheKeyPresent':
            context.cacheKey != null && context.cacheKey!.isNotEmpty,
        if ((context.cacheRetention ?? '').isNotEmpty)
          'cacheRetention': context.cacheRetention,
        if (context.markStableSystemPrefix) 'markStableSystemPrefix': true,
      },
    );
  }

  void _emitFirstChunk(
    _RequestTraceContext context, {
    required int firstChunkMs,
  }) {
    _traceEmitter(
      _tag,
      'llm.first_chunk',
      data: {
        'label': context.label,
        'apiStyle': context.apiStyle.name,
        'model': context.modelName,
        'purpose': context.purpose.name,
        'firstChunkMs': firstChunkMs,
        'cacheStrategy': context.cacheStrategy.name,
      },
    );
  }

  void _emitRequestDone(
    _RequestTraceContext context, {
    required int totalMs,
    required int payloadBytes,
    int? firstChunkMs,
    LlmCacheUsage? cacheUsage,
  }) {
    _traceEmitter(
      _tag,
      'llm.request.done',
      data: {
        'label': context.label,
        'apiStyle': context.apiStyle.name,
        'model': context.modelName,
        'purpose': context.purpose.name,
        'estimatedInputTokens': context.estimatedInputTokens,
        'messageCount': context.messageCount,
        'payloadBytes': payloadBytes,
        'firstChunkMs': firstChunkMs,
        'totalMs': totalMs,
        'cacheStrategy': context.cacheStrategy.name,
        if (cacheUsage != null) 'inputTokens': cacheUsage.inputTokens,
        if (cacheUsage != null) 'outputTokens': cacheUsage.outputTokens,
        if (cacheUsage != null)
          'cachedInputTokens': cacheUsage.cachedInputTokens,
        if (cacheUsage != null)
          'cacheReadInputTokens': cacheUsage.cacheReadInputTokens,
        if (cacheUsage != null)
          'cacheWriteInputTokens': cacheUsage.cacheWriteInputTokens,
        if (cacheUsage != null)
          'cacheMissInputTokens': cacheUsage.cacheMissInputTokens,
        if (cacheUsage != null) 'usageKeys': cacheUsage.rawUsage.keys.toList(),
        if (cacheUsage != null && cacheUsage.rawUsage.isNotEmpty)
          'rawUsage': cacheUsage.rawUsage,
      },
    );
  }

  int _elapsedMilliseconds(DateTime startedAt) {
    return DateTime.now().difference(startedAt).inMilliseconds;
  }

  ChatTurnProviderStyle _toProviderStyle(ApiStyle apiStyle) {
    switch (apiStyle) {
      case ApiStyle.responses:
        return ChatTurnProviderStyle.openaiResponses;
      case ApiStyle.chatCompletions:
        return ChatTurnProviderStyle.openaiChatCompletions;
      case ApiStyle.anthropicMessages:
        return ChatTurnProviderStyle.anthropicMessages;
      case ApiStyle.geminiGenerateContent:
        return ChatTurnProviderStyle.geminiGenerateContent;
    }
  }

  Future<String> _runSideModelTextTask(
    LLMConfig runtimeConfig, {
    required ChatConfig config,
    required List<ChatMessage> messages,
    required String requestLabel,
    Duration? timeout,
  }) async {
    final effectiveTimeout = timeout ?? _requestTimeout;
    final apiStyle = _resolveApiStyle(runtimeConfig);
    final adapter = _adapterFor(apiStyle);
    final modelName = _resolveModelName(runtimeConfig, config);
    final purpose = switch (requestLabel) {
      'side_summary' => LlmRequestPurpose.summary,
      'side_webpage' => LlmRequestPurpose.webpageProcessing,
      _ => LlmRequestPurpose.sideTask,
    };
    final requestOptions = adapter.normalizeRequestOptions(
      _requestOptionsFor(
        runtimeConfig: runtimeConfig,
        modelName: modelName,
        purpose: purpose,
        apiStyle: apiStyle,
      ),
      purpose: purpose,
    );
    final traceContext = _requestTraceContext(
      label: requestLabel,
      apiStyle: apiStyle,
      modelName: modelName,
      purpose: purpose,
      requestOptions: requestOptions,
      messageCount: messages.length,
      messages: messages,
    );
    // Side-model tasks (summary / webpage processing) have no provider
    // round-trip history — every message is our-side synthetic. Preserve
    // speaker attribution when assistant turns are present instead of
    // flattening them into unlabeled user turns.
    final hasAssistantMessage =
        messages.any((m) => m.role == MessageRole.assistant);
    final sideCarriers = <PlannerContextCarrier>[
      for (final m in messages)
        if (m.text.trim().isNotEmpty)
          switch (m.role) {
            MessageRole.system => SyntheticCarrier.system(m.text),
            MessageRole.user => SyntheticCarrier.user(
                hasAssistantMessage ? 'User: ${m.text}' : m.text,
              ),
            MessageRole.assistant => SyntheticCarrier.user(
                'Assistant: ${m.text}',
              ),
          },
    ];
    final payload = adapter.buildPlannerPayloadFromCarriers(
      carriers: sideCarriers,
      config: config,
      modelName: modelName,
      availableTools: const [],
      parallelToolCalls: false,
      requestOptions: requestOptions,
    );
    final requestSpec = adapter.buildPlannerRequestSpecFromCarriers(
      carriers: sideCarriers,
      config: config,
      modelName: modelName,
      availableTools: const [],
      parallelToolCalls: false,
      runtimeConfig: runtimeConfig,
      requestOptions: requestOptions,
    );
    _emitRequestStart(traceContext, payload);
    Logger.i(_tag, '$requestLabel 请求体: ${_requestLog(payload)}');
    final execution = await _performRetriableMainFlowRequest(
      label: requestLabel,
      operation: () => _runtimeRegistry.runtimeFor(apiStyle).execute(
            requestSpec: requestSpec,
            runtimeConfig: runtimeConfig,
            timeout: effectiveTimeout,
          ),
    );
    final decoded = execution.rawResponseJson;
    final decision = adapter.parseDecision(decoded);
    _emitRequestDone(
      traceContext,
      totalMs: _elapsedMilliseconds(traceContext.startedAt),
      payloadBytes: _payloadBytes(payload),
      cacheUsage: execution.cacheUsage ?? LlmUsageExtractor.extract(decoded),
    );
    if (decision != null) {
      if (decision.toolCalls.isNotEmpty) {
        Logger.w(_tag, '$requestLabel 意外返回 tool calls，已忽略');
      }
      return (decision.assistantMessage ?? '').trim();
    }
    return adapter.extractNonStreamText(decoded).trim();
  }

  String _previewBody(String value) {
    final normalized = value.replaceAll(RegExp(r'\s+'), ' ').trim();
    if (normalized.isEmpty) {
      return '<empty>';
    }
    if (normalized.length <= 240) {
      return normalized;
    }
    return '${normalized.substring(0, 240)}...';
  }

  String _summarizePlannerPayload(Map<String, dynamic> payload) {
    final output = payload['output'];
    if (output is List) {
      final itemTypes = output
          .whereType<Map>()
          .map((item) => item['type']?.toString() ?? '<unknown>')
          .join(',');
      return 'keys=${payload.keys.join(',')} outputTypes=[$itemTypes]';
    }

    final choices = payload['choices'];
    if (choices is List && choices.isNotEmpty) {
      final first = choices.first;
      if (first is Map && first['message'] is Map) {
        final message = (first['message'] as Map).cast<String, dynamic>();
        final hasToolCalls = message['tool_calls'] is List;
        final contentType =
            message['content']?.runtimeType.toString() ?? 'null';
        return 'keys=${payload.keys.join(',')} hasToolCalls=$hasToolCalls contentType=$contentType';
      }
      return 'keys=${payload.keys.join(',')} choices=${choices.length}';
    }

    return 'keys=${payload.keys.join(',')}';
  }

  String _summarizeStreamingPlannerAttempt(Map<String, dynamic>? snapshot) {
    if (snapshot == null || snapshot.isEmpty) {
      return 'no_snapshot';
    }
    final toolDrafts = snapshot['toolDrafts'];
    final toolDraftSummary = toolDrafts is List
        ? toolDrafts
            .whereType<Map>()
            .map(
              (draft) => '#${draft['sequence']}'
                  ':name=${draft['toolName'] ?? '-'}'
                  ':id=${draft['providerCallId'] ?? '-'}'
                  ':done=${draft['isCompleted'] == true}'
                  ':argsLen=${draft['rawArgumentsLength'] ?? 0}',
            )
            .join('|')
        : '';
    return 'assistantLen=${snapshot['assistantTextLength'] ?? 0} '
        'reasoningLen=${snapshot['reasoningLength'] ?? 0} '
        'providerKeys=${snapshot['providerStateKeys'] ?? const []} '
        'toolDrafts=${toolDraftSummary.isEmpty ? '[]' : '[$toolDraftSummary]'}';
  }

  Future<T> _performRetriableMainFlowRequest<T>({
    required String label,
    required Future<T> Function() operation,
    void Function(LlmRetryProgress progress)? onRetryScheduled,
    Future<void>? cancellation,
    bool Function()? isCancelled,
  }) async {
    Object? lastError;
    StackTrace? lastStackTrace;

    for (var attempt = 1;
        attempt <= _mainFlowNetworkRetryAttempts;
        attempt += 1) {
      try {
        if (isCancelled?.call() == true) throw const _PlannerRequestCancelled();
        if (attempt > 1) {
          Logger.i(
            _tag,
            'main flow request retry start label=$label attempt=$attempt/$_mainFlowNetworkRetryAttempts',
          );
        }
        return await operation();
      } catch (error, stackTrace) {
        if (isCancelled?.call() == true) throw const _PlannerRequestCancelled();
        lastError = error;
        lastStackTrace = stackTrace;
        final classified = LlmFailureClassifier.classify(error);
        final effectiveMaxAttempts =
            classified.effectiveMaxAttempts(_mainFlowNetworkRetryAttempts);
        final shouldRetry = attempt < effectiveMaxAttempts;
        if (!shouldRetry) {
          if (effectiveMaxAttempts < _mainFlowNetworkRetryAttempts) {
            Logger.i(
              _tag,
              'main flow fail-fast label=$label kind=${classified.kind.name} '
              'attempt=$attempt/$effectiveMaxAttempts '
              '(configured=$_mainFlowNetworkRetryAttempts)',
            );
          }
          Error.throwWithStackTrace(error, stackTrace);
        }

        final delay = (!_hasCustomRetryDelayBuilder
                ? classified.boundedRetryAfter
                : null) ??
            _retryDelayBuilder(attempt);
        Logger.w(
          _tag,
          'main flow request retry scheduled label=$label kind=${classified.kind.name} '
          'attempt=$attempt/$effectiveMaxAttempts delayMs=${delay.inMilliseconds} '
          'reason=${_previewBody(error.toString())}',
        );
        onRetryScheduled?.call(
          LlmRetryProgress(
            label: label,
            attempt: attempt,
            maxAttempts: effectiveMaxAttempts,
            delay: delay,
            error: error,
          ),
        );
        final pause = Future<void>.delayed(delay);
        if (cancellation == null) {
          await pause;
        } else {
          await Future.any([pause, cancellation]);
        }
      }
    }

    if (lastError != null && lastStackTrace != null) {
      Error.throwWithStackTrace(lastError, lastStackTrace);
    }
    throw StateError('unexpected retry state for $label');
  }

  static Duration _defaultRetryDelayForAttempt(int attempt) {
    final backoffSeconds = switch (attempt) {
      1 => 1,
      2 => 2,
      3 => 4,
      4 => 8,
      _ => 12,
    };
    return Duration(seconds: backoffSeconds);
  }

  static Duration _resolveDefaultPlannerStreamProgressTimeout(
    Duration idleTimeout,
  ) {
    final tripled = Duration(milliseconds: idleTimeout.inMilliseconds * 3);
    if (tripled > _defaultPlannerStreamProgressTimeout) {
      return tripled;
    }
    return _defaultPlannerStreamProgressTimeout;
  }

  LlmCacheUsage? _mergeCacheUsage(
    LlmCacheUsage? base,
    LlmCacheUsage? overlay,
  ) {
    if (base == null) return overlay;
    if (overlay == null) return base;
    return LlmCacheUsage(
      inputTokens: overlay.inputTokens ?? base.inputTokens,
      outputTokens: overlay.outputTokens ?? base.outputTokens,
      cachedInputTokens: overlay.cachedInputTokens ?? base.cachedInputTokens,
      cacheReadInputTokens:
          overlay.cacheReadInputTokens ?? base.cacheReadInputTokens,
      cacheWriteInputTokens:
          overlay.cacheWriteInputTokens ?? base.cacheWriteInputTokens,
      cacheMissInputTokens:
          overlay.cacheMissInputTokens ?? base.cacheMissInputTokens,
      rawUsage: {
        ...base.rawUsage,
        ...overlay.rawUsage,
      },
    );
  }

  Map<String, dynamic> _requestSpecToJsonMap(ProtocolRequestSpec requestSpec) {
    switch (requestSpec) {
      case JsonProtocolRequestSpec(:final payload):
        return payload;
      case ChatCompletionsRequestSpec(:final payload):
        return payload;
      case ResponsesRequestSpec(:final payload):
        return payload;
      case AnthropicMessagesRequestSpec(:final request):
        return request.toJson();
    }
  }

  Map<String, dynamic>? _buildStreamingPreviewIdentity(
    StreamingDecisionAccumulatorSnapshot snapshot,
  ) {
    final messageId = snapshot.messageId?.trim();
    if (messageId == null || messageId.isEmpty) {
      return null;
    }
    String? reasoningBlockId;
    String? textBlockId;
    for (final block in snapshot.blocks) {
      if (block.type == StreamingContentBlockType.thinking &&
          block.text.trim().isNotEmpty) {
        reasoningBlockId ??= block.contentBlockId;
      } else if (block.type == StreamingContentBlockType.text &&
          block.text.trim().isNotEmpty) {
        textBlockId ??= block.contentBlockId;
      }
    }
    if (reasoningBlockId == null && textBlockId == null) {
      return null;
    }
    return {
      'messageId': messageId,
      if (reasoningBlockId != null) 'reasoningBlockId': reasoningBlockId,
      if (textBlockId != null) 'textBlockId': textBlockId,
    };
  }
}

class _StreamingPlannerAttemptResult {
  const _StreamingPlannerAttemptResult.completed(
    this.decision, {
    this.debugSnapshot,
  });

  final ModelTurnDecision? decision;
  final Map<String, dynamic>? debugSnapshot;
}

class _RequestTraceContext {
  final String label;
  final ApiStyle apiStyle;
  final String modelName;
  final LlmRequestPurpose purpose;
  final int estimatedInputTokens;
  final int messageCount;
  final LlmCacheStrategy cacheStrategy;
  final String? cacheKey;
  final String? cacheRetention;
  final bool markStableSystemPrefix;
  final DateTime startedAt;

  const _RequestTraceContext({
    required this.label,
    required this.apiStyle,
    required this.modelName,
    required this.purpose,
    required this.estimatedInputTokens,
    required this.messageCount,
    required this.cacheStrategy,
    required this.cacheKey,
    required this.cacheRetention,
    required this.markStableSystemPrefix,
    required this.startedAt,
  });
}

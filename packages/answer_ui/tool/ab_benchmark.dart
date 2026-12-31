import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:answer_ui/answer_ui_core.dart';

class _EvalCase {
  const _EvalCase({
    required this.id,
    required this.prompt,
    required this.expectUi,
    this.expectInteractive = false,
  });

  final String id;
  final String prompt;
  final bool expectUi;
  final bool expectInteractive;
}

const _cases = <_EvalCase>[
  _EvalCase(
    id: 'compare-backpacks',
    prompt:
        '对比这三款轻量徒步背包，帮我挑一款适合周末单日徒步的：松林 23L 重 360g 售价 499 元防水一般；云谷 18L 重 295g 售价 389 元轻度防泼水；岩川 30L 重 480g 售价 629 元自带防雨罩。',
    expectUi: true,
  ),
  _EvalCase(
    id: 'sales-chart',
    prompt: '帮我分析这四家门店本周的销量表现：南店 128 件、北店 95 件、西店 173 件、东店 142 件。谁最好，差距有多大？',
    expectUi: true,
  ),
  _EvalCase(
    id: 'mortgage-calc',
    prompt:
        '我想买一套房，贷款总额在 100 万到 300 万之间，贷款年限可能是 20 年或 30 年，年利率大概 3.2%。能给我一个可以自己调贷款金额和年限、马上看到大致月供的工具吗？',
    expectUi: true,
    expectInteractive: true,
  ),
  _EvalCase(
    id: 'kyoto-trip',
    prompt: '帮我规划一个京都 2 天轻松行程，顺便给我一个出发前可以一项项勾选的打包清单。',
    expectUi: true,
  ),
  _EvalCase(
    id: 'budget-split',
    prompt:
        '我们打算去云南玩，人数可能在 2 到 6 人之间，天数 4 到 7 天，住宿档位分经济（人均每晚 180 元）和舒适（人均每晚 350 元），加上每人往返交通 1200 元和每天餐饮 150 元。帮我算算总预算和人均花销，最好我能自己调人数和天数看变化。',
    expectUi: true,
    expectInteractive: true,
  ),
  _EvalCase(
    id: 'study-quiz',
    prompt:
        '我在复习 HTTP 状态码，容易搞混 401、403、404、429 和 502。帮我梳理一下，并出 2 道能自己点选项检查答案的小测验。',
    expectUi: true,
  ),
  _EvalCase(
    id: 'temp-trend',
    prompt:
        '记录了这周一到周日每天的最高气温：周一 22°C、周二 25°C、周三 27°C、周四 24°C、周五 21°C、周六 26°C、周日 28°C。帮我看看这周气温走势。',
    expectUi: true,
  ),
  _EvalCase(
    id: 'coffee-card',
    prompt:
        '帮我做一个家庭手冲咖啡新手速查卡片：包含推荐粉水比（1:15）、水温（92°C）、研磨度、3 步冲煮流程，再配一个可以调咖啡粉克数（10g 到 30g）实时算出对应注水量的换算器。',
    expectUi: true,
    expectInteractive: true,
  ),
  _EvalCase(
    id: 'neg-simple-fact',
    prompt: '中国的首都是哪里？人口大概是多少？简单答一句就行。',
    expectUi: false,
  ),
  _EvalCase(
    id: 'neg-code-debug',
    prompt:
        "Dart 里 LateInitializationError: Field 'controller' has not been initialized 一般是什么原因，怎么修？",
    expectUi: false,
  ),
];

class _ProviderSpec {
  const _ProviderSpec({
    required this.id,
    required this.apiStyle,
    required this.baseUrl,
    required this.apiKey,
    required this.model,
  });

  final String id;
  final String apiStyle;
  final String baseUrl;
  final String apiKey;
  final String model;
}

class _CaseResult {
  const _CaseResult({
    required this.caseId,
    required this.expectUi,
    required this.expectInteractive,
    required this.providerId,
    required this.model,
    required this.style,
    required this.elapsedMs,
    required this.uiBlocks,
    required this.uiChars,
    required this.parseDiagnostics,
    required this.runtimeDiagnostics,
    required this.fallbackNodes,
    required this.validTrees,
    required this.interactiveHealthy,
    required this.usedComponents,
    this.error,
  });

  final String caseId;
  final bool expectUi;
  final bool expectInteractive;
  final String providerId;
  final String model;
  final UiSyntaxStyle style;
  final int elapsedMs;
  final int uiBlocks;
  final int uiChars;
  final List<String> parseDiagnostics;
  final List<String> runtimeDiagnostics;
  final int fallbackNodes;
  final int validTrees;
  final bool interactiveHealthy;
  final Set<String> usedComponents;
  final String? error;
}

Future<void> main(List<String> args) async {
  final defaultsPath = Platform.environment['LIVE_LLM_LOCAL_DEFAULTS_PATH'] ??
      '../../config/local_defaults.json';
  final file = File(defaultsPath);
  if (!file.existsSync()) {
    stderr.writeln('Local defaults file not found.');
    exitCode = 1;
    return;
  }

  final raw = jsonDecode(file.readAsStringSync()) as Map<String, dynamic>;
  final providers = <_ProviderSpec>[];
  for (final item in (raw['providers'] as List? ?? const [])) {
    if (item is! Map<String, dynamic>) continue;
    final key = (item['api_key'] ?? item['apiKey'] ?? '').toString().trim();
    final baseUrl =
        (item['base_url'] ?? item['baseUrl'] ?? '').toString().trim();
    final id = (item['id'] ?? '').toString().trim();
    final style = (item['api_style'] ?? item['apiStyle'] ?? '').toString().trim();
    final models = (item['models'] as List? ?? const []);
    String model = '';
    for (final m in models) {
      if (m is Map && m['id'] != null && m['supports_image_generation'] != true) {
        model = m['id'].toString();
        break;
      }
    }
    if (key.isEmpty || baseUrl.isEmpty || model.isEmpty) continue;
    if (args.isNotEmpty && !args.contains(id)) continue;
    providers.add(_ProviderSpec(
      id: id,
      apiStyle: style,
      baseUrl: baseUrl,
      apiKey: key,
      model: model,
    ));
  }

  if (providers.isEmpty) {
    stderr.writeln('No runnable providers found.');
    exitCode = 1;
    return;
  }

  stdout.writeln(
    'Running Stage 1 DSL A/B experiment on ${providers.length} provider(s): '
    '${providers.map((p) => '${p.id}(${p.model})').join(', ')}',
  );

  final allResults = <_CaseResult>[];
  for (final provider in providers) {
    for (final style in UiSyntaxStyle.values) {
      stdout.writeln(
          '\n=== Provider: ${provider.id} (${provider.model}) | Style: ${style.name} ===');
      final systemPrompt = _buildFullSystemPrompt(style);
      final futures = <Future<void>>[];
      // Run with bounded concurrency of 4
      final queue = List<_EvalCase>.from(_cases);
      Future<void> worker() async {
        while (queue.isNotEmpty) {
          final c = queue.removeAt(0);
          final res = await _runSingle(
            provider: provider,
            style: style,
            systemPrompt: systemPrompt,
            evalCase: c,
          );
          allResults.add(res);
          _printCaseLine(res);
        }
      }

      for (var i = 0; i < 4; i++) {
        futures.add(worker());
      }
      await Future.wait(futures);
    }
  }

  _printSummary(allResults);
}

String _buildFullSystemPrompt(UiSyntaxStyle style) {
  final uiSection = UiPromptGenerator(
    catalog: standardAnswerUiCatalog,
    syntaxStyle: style,
  ).generate(
    locale: AnswerUiLocale.chinese,
    density: AnswerUiDensity.autoRich,
  );
  return '''
你是一个以解决用户问题为首要目标的 AI 助手。
回答应直接、真实、有用、简洁。使用用户的语言回答。

$uiSection
''';
}

Future<_CaseResult> _runSingle({
  required _ProviderSpec provider,
  required UiSyntaxStyle style,
  required String systemPrompt,
  required _EvalCase evalCase,
}) async {
  final sw = Stopwatch()..start();
  try {
    final text = await _callModel(
      provider: provider,
      systemPrompt: systemPrompt,
      userPrompt: evalCase.prompt,
    );
    sw.stop();

    final blocks = _extractUiFences(text);
    const parser = UiStreamingParser();
    final evaluator = UiEvaluator(catalog: standardAnswerUiCatalog);

    final parseDiags = <String>[];
    final runtimeDiags = <String>[];
    var fallbackCount = 0;
    var validTrees = 0;
    var uiChars = 0;
    var hasState = false;
    var hasControl = false;
    var hasValidMetric = false;
    final usedComponents = <String>{};

    for (final src in blocks) {
      uiChars += src.length;
      final prog = parser.parse(src, streaming: false);
      parseDiags.addAll(prog.diagnostics.map((d) => d.toString()));
      if (prog.stateDecls.isNotEmpty) hasState = true;
      final initialState = evaluator.evaluateInitialStates(prog);
      final tree = evaluator.evaluate(prog, state: initialState, streaming: false);
      runtimeDiags.addAll(tree.diagnostics.map((d) => d.toString()));
      if (tree.root != null) {
        validTrees++;
        void walk(UiResolvedNode node) {
          switch (node) {
            case UiResolvedPending():
              break;
            case UiResolvedFallback():
              fallbackCount++;
            case UiResolvedElement(:final spec, :final props, :final children):
              usedComponents.add(spec.name);
              if (const {'Slider', 'Segmented', 'Toggle', 'NumberInput', 'Select'}
                  .contains(spec.name)) {
                hasControl = true;
              }
              if (spec.name == 'Metric' && props['value'] != null) {
                hasValidMetric = true;
              }
              for (final child in children) {
                walk(child);
              }
          }
        }

        walk(tree.root!);
      }
    }

    final interactiveHealthy =
        !evalCase.expectInteractive || (hasState && hasControl && hasValidMetric);

    return _CaseResult(
      caseId: evalCase.id,
      expectUi: evalCase.expectUi,
      expectInteractive: evalCase.expectInteractive,
      providerId: provider.id,
      model: provider.model,
      style: style,
      elapsedMs: sw.elapsedMilliseconds,
      uiBlocks: blocks.length,
      uiChars: uiChars,
      parseDiagnostics: parseDiags,
      runtimeDiagnostics: runtimeDiags,
      fallbackNodes: fallbackCount,
      validTrees: validTrees,
      interactiveHealthy: interactiveHealthy,
      usedComponents: usedComponents,
    );
  } catch (e) {
    sw.stop();
    return _CaseResult(
      caseId: evalCase.id,
      expectUi: evalCase.expectUi,
      expectInteractive: evalCase.expectInteractive,
      providerId: provider.id,
      model: provider.model,
      style: style,
      elapsedMs: sw.elapsedMilliseconds,
      uiBlocks: 0,
      uiChars: 0,
      parseDiagnostics: const [],
      runtimeDiagnostics: const [],
      fallbackNodes: 0,
      validTrees: 0,
      interactiveHealthy: false,
      usedComponents: const {},
      error: e.toString(),
    );
  }
}

List<String> _extractUiFences(String markdown) {
  final matches = RegExp(
    r'^ {0,3}(?:```|~~~)[ \t]*ui[ \t]*\r?\n([\s\S]*?)^ {0,3}(?:```|~~~)[ \t]*$',
    multiLine: true,
  ).allMatches(markdown);
  return [for (final m in matches) m.group(1) ?? ''];
}

Future<String> _callModel({
  required _ProviderSpec provider,
  required String systemPrompt,
  required String userPrompt,
}) async {
  final client = HttpClient()
    ..connectionTimeout = const Duration(seconds: 25)
    ..findProxy = HttpClient.findProxyFromEnvironment;
  try {
    final base = provider.baseUrl.endsWith('/')
        ? provider.baseUrl.substring(0, provider.baseUrl.length - 1)
        : provider.baseUrl;
    final isResponses = provider.apiStyle == 'responses';
    final uri = Uri.parse(
        isResponses ? '$base/responses' : '$base/chat/completions');
    final req = await client.postUrl(uri);
    req.headers.contentType = ContentType.json;
    req.headers.set('Authorization', 'Bearer ${provider.apiKey}');

    final payload = isResponses
        ? {
            'model': provider.model,
            'instructions': systemPrompt,
            'input': [
              {
                'role': 'user',
                'content': [
                  {'type': 'input_text', 'text': userPrompt},
                ],
              },
            ],
          }
        : {
            'model': provider.model,
            'messages': [
              {'role': 'system', 'content': systemPrompt},
              {'role': 'user', 'content': userPrompt},
            ],
            'temperature': 0.2,
          };

    req.add(utf8.encode(jsonEncode(payload)));
    final resp = await req.close().timeout(const Duration(seconds: 90));
    final body = await utf8.decodeStream(resp);
    if (resp.statusCode < 200 || resp.statusCode >= 300) {
      throw HttpException('HTTP ${resp.statusCode}: ${body.substring(0, body.length.clamp(0, 300))}');
    }
    final decoded = jsonDecode(body) as Map<String, dynamic>;
    if (isResponses) {
      if (decoded['output_text'] is String) {
        return decoded['output_text'] as String;
      }
      final buf = StringBuffer();
      for (final item in (decoded['output'] as List? ?? const [])) {
        if (item is Map && item['content'] is List) {
          for (final part in item['content'] as List) {
            if (part is Map && part['text'] is String) {
              buf.write(part['text']);
            }
          }
        }
      }
      return buf.toString();
    } else {
      final choices = decoded['choices'] as List? ?? const [];
      if (choices.isEmpty) return '';
      final msg = choices.first['message'] as Map? ?? const {};
      return (msg['content'] ?? '').toString();
    }
  } finally {
    client.close(force: true);
  }
}

void _printCaseLine(_CaseResult r) {
  if (r.error != null) {
    stdout.writeln('  [ERR] ${r.caseId}: ${r.error}');
    return;
  }
  final triggerOk = r.expectUi ? r.uiBlocks > 0 : r.uiBlocks == 0;
  final cleanOk = r.parseDiagnostics.isEmpty &&
      r.runtimeDiagnostics.isEmpty &&
      r.fallbackNodes == 0;
  final status = !triggerOk
      ? 'MISS'
      : (r.expectUi
          ? (cleanOk && r.interactiveHealthy ? 'PASS' : 'WARN')
          : 'PASS');
  stdout.writeln(
    '  [$status] ${r.caseId.padRight(18)} blocks=${r.uiBlocks} chars=${r.uiChars.toString().padLeft(4)} '
    'ms=${r.elapsedMs.toString().padLeft(5)} parseErr=${r.parseDiagnostics.length} '
    'rtErr=${r.runtimeDiagnostics.length} fb=${r.fallbackNodes} '
    'inter=${r.interactiveHealthy ? "ok" : "NO"} comps=${r.usedComponents.join(",")}',
  );
  for (final d in r.parseDiagnostics.take(3)) {
    stdout.writeln('       parse: $d');
  }
  for (final d in r.runtimeDiagnostics.take(3)) {
    stdout.writeln('       rt:    $d');
  }
}

void _printSummary(List<_CaseResult> results) {
  stdout.writeln('\n================ STAGE 1 A/B SUMMARY ================');
  final groups = <(String, UiSyntaxStyle), List<_CaseResult>>{};
  for (final r in results) {
    groups.putIfAbsent((r.providerId, r.style), () => []).add(r);
  }
  for (final entry in groups.entries) {
    final (provider, style) = entry.key;
    final list = entry.value;
    final pos = list.where((r) => r.expectUi).toList();
    final neg = list.where((r) => !r.expectUi).toList();
    final inter = pos.where((r) => r.expectInteractive).toList();

    final triggered = pos.where((r) => r.uiBlocks > 0).length;
    final restrained = neg.where((r) => r.uiBlocks == 0 && r.error == null).length;
    final zeroParseErr =
        pos.where((r) => r.uiBlocks > 0 && r.parseDiagnostics.isEmpty).length;
    final zeroRtErr = pos
        .where((r) =>
            r.uiBlocks > 0 &&
            r.parseDiagnostics.isEmpty &&
            r.runtimeDiagnostics.isEmpty &&
            r.fallbackNodes == 0)
        .length;
    final renderable =
        pos.where((r) => r.validTrees > 0 && r.fallbackNodes == 0).length;
    final interOk = inter.where((r) => r.interactiveHealthy).length;
    final avgChars = triggered == 0
        ? 0
        : (pos
                    .where((r) => r.uiBlocks > 0)
                    .fold<int>(0, (s, r) => s + r.uiChars) /
                triggered)
            .round();
    final avgMs = list.isEmpty
        ? 0
        : (list.fold<int>(0, (s, r) => s + r.elapsedMs) / list.length).round();

    stdout.writeln(
      '${provider.padRight(10)} | ${style.name.padRight(10)} | '
      'trigger=$triggered/${pos.length} | restraint=$restrained/${neg.length} | '
      'cleanParse=$zeroParseErr/$triggered | zeroDiag=$zeroRtErr/$triggered | '
      'renderable=$renderable/${pos.length} | inter=$interOk/${inter.length} | '
      'avgUiChars=$avgChars | avgMs=$avgMs',
    );
  }
}

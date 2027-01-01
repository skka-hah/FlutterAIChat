import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:ai_chat/models/chat_message.dart';
import 'package:ai_chat/models/tool/tool_result.dart';
import 'package:ai_chat/models/workspace/resolved_workspace.dart';
import 'package:ai_chat/services/file_tools/file_tool_budget_service.dart';
import 'package:ai_chat/services/file_tools/file_tool_discovery_service.dart';
import 'package:ai_chat/services/file_tools/file_tool_host_adapters.dart';
import 'package:ai_chat/services/file_tools/file_tool_path_policy.dart';
import 'package:ai_chat/services/file_tools/file_tool_read_formatter.dart';
import 'package:ai_chat/services/file_tools/file_tool_root_service.dart';
import 'package:ai_chat/services/file_tools/file_tool_session_guard.dart';
import 'package:ai_chat/services/prompt/prompt_locale.dart';
import 'package:ai_chat/services/vision/host_vision_service.dart';
import 'package:ai_chat/tools/adapters/tool_host_adapters.dart';
import 'package:ai_chat/tools/core/tool_execution_context.dart';
import 'package:ai_chat/tools/handlers/extract_image_text_tool_handler.dart';
import 'package:ai_chat/tools/handlers/scan_image_code_tool_handler.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final messenger =
      TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;
  const channel = HostVisionService.defaultChannel;

  final pngBytes = Uint8List.fromList([
    0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A,
    0x00, 0x00, 0x00, 0x0D,
  ]);
  final jpegBytes = Uint8List.fromList([0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10]);
  final webpBytes = Uint8List.fromList([
    0x52, 0x49, 0x46, 0x46, 0x24, 0x00, 0x00, 0x00,
    0x57, 0x45, 0x42, 0x50, 0x56, 0x50, 0x38, 0x20,
  ]);

  late Directory tempDir;
  late FileToolRootService rootService;
  late FileToolHostAdapters fileTools;
  late ResolvedWorkspace defaultWorkspace;

  ToolExecutionContext buildContext({
    required String toolName,
    required Map<String, dynamic> arguments,
    String cwd = '/workspaces/.default',
    ResolvedWorkspace? workspace,
    bool includeWorkspace = true,
    bool Function()? isCancellationRequested,
  }) {
    return ToolExecutionContext(
      groupId: 1,
      toolName: toolName,
      arguments: arguments,
      history: const <ChatMessage>[],
      now: DateTime(2027, 1, 1),
      cwd: cwd,
      workspace: includeWorkspace ? (workspace ?? defaultWorkspace) : null,
      hostAdapters: ToolHostAdapters(fileTools: fileTools),
      isCancellationRequested: isCancellationRequested,
    );
  }

  Future<File> writeSandboxFile(String relativePath, List<int> bytes) async {
    final file = rootService.resolveFile(relativePath);
    await file.parent.create(recursive: true);
    await file.writeAsBytes(bytes, flush: true);
    return file;
  }

  void expectNoHostPathLeak(ToolResult result) {
    final serialized = jsonEncode(result.toJson());
    expect(serialized, isNot(contains(tempDir.path)));
    expect(result.summary, isNot(contains(tempDir.path)));
  }

  setUp(() async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    tempDir = await Directory.systemTemp.createTemp('vision-tools-');
    rootService = FileToolRootService(
      rootDirectory: Directory('${tempDir.path}/agent'),
    );
    await rootService.ensureReady();
    final pathPolicy = FileToolPathPolicy(rootService: rootService);
    fileTools = FileToolHostAdapters(
      rootService: rootService,
      pathPolicy: pathPolicy,
      sessionGuard: FileToolSessionGuard(),
      budgetService: const FileToolBudgetService(),
      readFormatter: const FileToolReadFormatter(),
      discoveryService: FileToolDiscoveryService(
        rootService: rootService,
        pathPolicy: pathPolicy,
      ),
    );
    defaultWorkspace = const ResolvedWorkspace(
      workspaceId: '.default',
      isDefault: true,
      fileRoot: '/workspaces/.default',
    );
  });

  tearDown(() async {
    messenger.setMockMethodCallHandler(channel, null);
    debugDefaultTargetPlatformOverride = null;
    if (tempDir.existsSync()) {
      await tempDir.delete(recursive: true);
    }
  });

  group('Tool metadata and argument normalization', () {
    test('declares mobile-only read-only concurrency-safe definitions', () {
      final ocrHandler = ExtractImageTextToolHandler();
      final scanHandler = ScanImageCodeToolHandler();

      for (final def in [ocrHandler.definition, scanHandler.definition]) {
        expect(def.supportedPlatforms, ['android', 'ios']);
        expect(def.requiresConfirmation, isFalse);
        expect(def.isConcurrencySafe, isTrue);
        expect(def.canReadAlongsideQuestion, isTrue);
        expect(def.resolveTitle(PromptLocale.english), isNotEmpty);
        expect(def.resolveTitle(PromptLocale.chinese), isNotEmpty);
        expect(def.resolveDescriptionForModel(PromptLocale.english), isNotEmpty);
        expect(def.resolveDescriptionForModel(PromptLocale.chinese), isNotEmpty);
        final schema = def.toPlannerJsonSchema();
        expect(schema['required'], contains('image_path'));
      }

      expect(ocrHandler.definition.name, 'extract_image_text');
      expect(scanHandler.definition.name, 'scan_image_code');
    });

    test('validates and clamps arguments for extract_image_text', () async {
      final handler = ExtractImageTextToolHandler();

      final missing = await handler.normalizeArguments(
        rawArguments: const {},
        userMessage: 'ocr',
        history: const [],
        now: DateTime(2027, 1, 1),
      );
      expect(missing.isValid, isFalse);
      expect(missing.errorCode, 'invalid_image_path');

      final badMax = await handler.normalizeArguments(
        rawArguments: {'image_path': 'a.png', 'max_chars': 0},
        userMessage: 'ocr',
        history: const [],
        now: DateTime(2027, 1, 1),
      );
      expect(badMax.isValid, isFalse);
      expect(badMax.errorCode, 'invalid_max_chars');

      final floatMax = await handler.normalizeArguments(
        rawArguments: {'image_path': 'a.png', 'max_chars': 12.5},
        userMessage: 'ocr',
        history: const [],
        now: DateTime(2027, 1, 1),
      );
      expect(floatMax.isValid, isFalse);
      expect(floatMax.errorCode, 'invalid_max_chars');

      final clampedLow = await handler.normalizeArguments(
        rawArguments: {'image_path': ' photo.jpg ', 'max_chars': 50},
        userMessage: 'ocr',
        history: const [],
        now: DateTime(2027, 1, 1),
      );
      expect(clampedLow.isValid, isTrue);
      expect(clampedLow.normalizedArguments, {
        'image_path': 'photo.jpg',
        'max_chars': ExtractImageTextToolHandler.minMaxChars,
      });

      final clampedHigh = await handler.normalizeArguments(
        rawArguments: {'image_path': 'photo.jpg', 'max_chars': 999999},
        userMessage: 'ocr',
        history: const [],
        now: DateTime(2027, 1, 1),
      );
      expect(clampedHigh.normalizedArguments['max_chars'],
          ExtractImageTextToolHandler.maxMaxChars);
    });

    test('validates arguments for scan_image_code', () async {
      final handler = ScanImageCodeToolHandler();
      final missing = await handler.normalizeArguments(
        rawArguments: const {'image_path': '   '},
        userMessage: 'scan',
        history: const [],
        now: DateTime(2027, 1, 1),
      );
      expect(missing.isValid, isFalse);
      expect(missing.errorCode, 'invalid_image_path');

      final valid = await handler.normalizeArguments(
        rawArguments: const {'image_path': ' /workspaces/.default/qr.png '},
        userMessage: 'scan',
        history: const [],
        now: DateTime(2027, 1, 1),
      );
      expect(valid.isValid, isTrue);
      expect(valid.normalizedArguments,
          {'image_path': '/workspaces/.default/qr.png'});
    });
  });

  group('Workspace path and image safety validation', () {
    test('rejects memories, skills, cross-workspace, traversal, and host URIs',
        () async {
      await writeSandboxFile('memories/secret.png', pngBytes);
      await writeSandboxFile('skills/installed/demo/icon.png', pngBytes);
      await writeSandboxFile('workspaces/other/pic.png', pngBytes);
      final externalFile =
          await File('${tempDir.path}/outside.png').writeAsBytes(pngBytes);
      final linkDir =
          Directory('${rootService.rootPath}/workspaces/.default/links');
      await linkDir.create(recursive: true);
      await Link('${linkDir.path}/escape.png').create(externalFile.path);

      var visionCalled = false;
      messenger.setMockMethodCallHandler(channel, (_) async {
        visionCalled = true;
        return ['should not run'];
      });

      final ocrHandler = ExtractImageTextToolHandler();
      final scanHandler = ScanImageCodeToolHandler();

      final blockedPaths = <({String path, String expectedCode})>[
        (path: '/memories/secret.png', expectedCode: 'path_outside_workspace'),
        (
          path: '/skills/installed/demo/icon.png',
          expectedCode: 'path_outside_workspace'
        ),
        (
          path: '/workspaces/other/pic.png',
          expectedCode: 'path_outside_workspace'
        ),
        (
          path: '../other/pic.png',
          expectedCode: 'path_outside_workspace',
        ),
        (
          path: '../../../../etc/passwd',
          expectedCode: 'path_outside_workspace'
        ),
        (
          path: '/workspaces/.default',
          expectedCode: 'path_outside_workspace',
        ),
        (
          path: '/workspaces/.default/links/escape.png',
          expectedCode: 'path_outside_workspace'
        ),
        (
          path: 'file://${externalFile.path}',
          expectedCode: 'invalid_image_path'
        ),
        (path: r'C:\temp\photo.png', expectedCode: 'invalid_image_path'),
      ];

      for (final testCase in blockedPaths) {
        final ocrResult = await ocrHandler.execute(buildContext(
          toolName: ExtractImageTextToolHandler.toolName,
          arguments: {'image_path': testCase.path, 'max_chars': 8000},
        ));
        expect(ocrResult.status, ToolExecutionStatus.failure,
            reason: 'OCR ${testCase.path}');
        expect(ocrResult.errorMessage, testCase.expectedCode,
            reason: 'OCR ${testCase.path}');
        expectNoHostPathLeak(ocrResult);

        final scanResult = await scanHandler.execute(buildContext(
          toolName: ScanImageCodeToolHandler.toolName,
          arguments: {'image_path': testCase.path},
        ));
        expect(scanResult.status, ToolExecutionStatus.failure,
            reason: 'Scan ${testCase.path}');
        expect(scanResult.errorMessage, testCase.expectedCode,
            reason: 'Scan ${testCase.path}');
        expectNoHostPathLeak(scanResult);
      }

      expect(visionCalled, isFalse);
    });

    test('rejects missing files, unsupported formats, spoofed magic bytes, and >16 MiB',
        () async {
      await writeSandboxFile('workspaces/.default/notes.txt', utf8.encode('hi'));
      await writeSandboxFile(
        'workspaces/.default/spoofed.png',
        utf8.encode('not actually a png file'),
      );
      await writeSandboxFile('workspaces/.default/empty.jpg', const []);
      await writeSandboxFile(
        'workspaces/.default/huge.jpg',
        Uint8List(HostVisionService.maxImageBytes + 1)
          ..[0] = 0xFF
          ..[1] = 0xD8
          ..[2] = 0xFF,
      );

      final ocrHandler = ExtractImageTextToolHandler();
      final scanHandler = ScanImageCodeToolHandler();

      final cases = <({String path, String code})>[
        (path: 'missing.png', code: 'file_not_found'),
        (path: 'notes.txt', code: 'unsupported_image_format'),
        (path: 'spoofed.png', code: 'unsupported_image_format'),
        (path: 'empty.jpg', code: 'unsupported_image_format'),
        (path: 'huge.jpg', code: 'image_too_large'),
      ];

      for (final c in cases) {
        final r1 = await ocrHandler.execute(buildContext(
          toolName: ExtractImageTextToolHandler.toolName,
          arguments: {'image_path': c.path, 'max_chars': 8000},
        ));
        expect(r1.status, ToolExecutionStatus.failure, reason: c.path);
        expect(r1.errorMessage, c.code, reason: c.path);
        expectNoHostPathLeak(r1);

        final r2 = await scanHandler.execute(buildContext(
          toolName: ScanImageCodeToolHandler.toolName,
          arguments: {'image_path': c.path},
        ));
        expect(r2.status, ToolExecutionStatus.failure, reason: c.path);
        expect(r2.errorMessage, c.code, reason: c.path);
        expectNoHostPathLeak(r2);
      }
    });
  });

  group('ExtractImageTextToolHandler execution', () {
    test('reads persisted workspace image and projects OCR lines without host path',
        () async {
      await writeSandboxFile(
        'workspaces/.default/attachments/persisted/att1_receipt.jpg',
        jpegBytes,
      );
      messenger.setMockMethodCallHandler(channel, (call) async {
        expect(call.method, 'ocr.read');
        expect(call.arguments, jpegBytes);
        return ['发票抬头：测试科技', '合计：¥128.00'];
      });

      final handler = ExtractImageTextToolHandler();
      final result = await handler.execute(buildContext(
        toolName: ExtractImageTextToolHandler.toolName,
        arguments: {
          'image_path': 'attachments/persisted/att1_receipt.jpg',
          'max_chars': 8000,
        },
      ));

      expect(result.status, ToolExecutionStatus.success);
      expect(result.data, {
        'status': 'ok',
        'imagePath': '/workspaces/.default/attachments/persisted/att1_receipt.jpg',
        'text': '发票抬头：测试科技\n合计：¥128.00',
        'lines': ['发票抬头：测试科技', '合计：¥128.00'],
        'lineCount': 2,
        'truncated': false,
        'source': 'on_device_ocr',
      });
      expectNoHostPathLeak(result);
    });

    test('truncates long OCR text at max_chars without splitting surrogate pairs',
        () async {
      await writeSandboxFile('workspaces/.default/poster.webp', webpBytes);
      // 199 ASCII chars + 1 emoji (2 UTF-16 code units) + more text.
      final longLine = '${'a' * 199}😀tail';
      messenger.setMockMethodCallHandler(channel, (_) async => [longLine]);

      final handler = ExtractImageTextToolHandler();
      final result = await handler.execute(buildContext(
        toolName: ExtractImageTextToolHandler.toolName,
        arguments: {
          'image_path': '/workspaces/.default/poster.webp',
          'max_chars': 200,
        },
      ));

      expect(result.status, ToolExecutionStatus.success);
      expect(result.data['truncated'], isTrue);
      expect(result.data['text'], 'a' * 199);
      expectNoHostPathLeak(result);
    });

    test('returns success with status not_found when OCR detects no text',
        () async {
      await writeSandboxFile('workspaces/.default/blank.png', pngBytes);
      messenger.setMockMethodCallHandler(
        channel,
        (_) async => throw PlatformException(code: 'not_found'),
      );

      final handler = ExtractImageTextToolHandler();
      final result = await handler.execute(buildContext(
        toolName: ExtractImageTextToolHandler.toolName,
        arguments: {'image_path': 'blank.png', 'max_chars': 8000},
      ));

      expect(result.status, ToolExecutionStatus.success);
      expect(result.data['status'], 'not_found');
      expect(result.data['imagePath'], '/workspaces/.default/blank.png');
      expect(result.data['text'], '');
      expect(result.data['lineCount'], 0);
      expectNoHostPathLeak(result);
    });

    test('maps vision unavailable, failed, and cancellation accurately',
        () async {
      await writeSandboxFile('workspaces/.default/photo.png', pngBytes);
      final handler = ExtractImageTextToolHandler();

      debugDefaultTargetPlatformOverride = TargetPlatform.linux;
      final unavailable = await handler.execute(buildContext(
        toolName: ExtractImageTextToolHandler.toolName,
        arguments: {'image_path': 'photo.png', 'max_chars': 8000},
      ));
      expect(unavailable.status, ToolExecutionStatus.failure);
      expect(unavailable.errorMessage, 'vision_unavailable');

      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      messenger.setMockMethodCallHandler(
        channel,
        (_) async => throw PlatformException(code: 'failed', message: tempDir.path),
      );
      final failed = await handler.execute(buildContext(
        toolName: ExtractImageTextToolHandler.toolName,
        arguments: {'image_path': 'photo.png', 'max_chars': 8000},
      ));
      expect(failed.status, ToolExecutionStatus.failure);
      expect(failed.errorMessage, 'vision_failed');
      expectNoHostPathLeak(failed);

      final cancelled = await handler.execute(buildContext(
        toolName: ExtractImageTextToolHandler.toolName,
        arguments: {'image_path': 'photo.png', 'max_chars': 8000},
        isCancellationRequested: () => true,
      ));
      expect(cancelled.isSkipped, isTrue);
    });
  });

  group('ScanImageCodeToolHandler execution', () {
    test('scans QR/barcode from workspace image and returns normalized data',
        () async {
      await writeSandboxFile(
        'workspaces/.default/attachments/generated/ticket.png',
        pngBytes,
      );
      messenger.setMockMethodCallHandler(channel, (call) async {
        expect(call.method, 'scan.code');
        expect(call.arguments, pngBytes);
        return {
          'value': 'WIFI:T:WPA;S:Guest;P:secret;;',
          'format': 'qr',
        };
      });

      final handler = ScanImageCodeToolHandler();
      final result = await handler.execute(buildContext(
        toolName: ScanImageCodeToolHandler.toolName,
        arguments: {
          'image_path': '/workspaces/.default/attachments/generated/ticket.png',
        },
      ));

      expect(result.status, ToolExecutionStatus.success);
      expect(result.data, {
        'status': 'ok',
        'imagePath': '/workspaces/.default/attachments/generated/ticket.png',
        'value': 'WIFI:T:WPA;S:Guest;P:secret;;',
        'format': 'qr',
        'source': 'on_device_barcode',
      });
      expectNoHostPathLeak(result);
    });

    test('returns success with status not_found when no code is present',
        () async {
      await writeSandboxFile('workspaces/.default/plain.jpg', jpegBytes);
      messenger.setMockMethodCallHandler(
        channel,
        (_) async => throw PlatformException(code: 'not_found'),
      );

      final handler = ScanImageCodeToolHandler();
      final result = await handler.execute(buildContext(
        toolName: ScanImageCodeToolHandler.toolName,
        arguments: {'image_path': 'plain.jpg'},
      ));

      expect(result.status, ToolExecutionStatus.success);
      expect(result.data['status'], 'not_found');
      expect(result.data['imagePath'], '/workspaces/.default/plain.jpg');
      expectNoHostPathLeak(result);
    });

    test('concurrent OCR and barcode tool calls serialize cleanly via shared service',
        () async {
      await writeSandboxFile('workspaces/.default/a.png', pngBytes);
      await writeSandboxFile('workspaces/.default/b.jpg', jpegBytes);

      final firstEntered = Completer<void>();
      final firstRelease = Completer<Object?>();
      final methods = <String>[];

      messenger.setMockMethodCallHandler(channel, (call) async {
        methods.add(call.method);
        if (call.method == 'ocr.read') {
          firstEntered.complete();
          return firstRelease.future;
        }
        return {'value': '9780201379624', 'format': 'ean13'};
      });

      final sharedVision = HostVisionService();
      final ocrHandler = ExtractImageTextToolHandler(visionService: sharedVision);
      final scanHandler = ScanImageCodeToolHandler(visionService: sharedVision);

      final ocrFuture = ocrHandler.execute(buildContext(
        toolName: ExtractImageTextToolHandler.toolName,
        arguments: {'image_path': 'a.png', 'max_chars': 8000},
      ));
      await firstEntered.future;

      final scanFuture = scanHandler.execute(buildContext(
        toolName: ScanImageCodeToolHandler.toolName,
        arguments: {'image_path': 'b.jpg'},
      ));
      // Second call must wait for the first to finish.
      await pumpEventQueue();
      expect(methods, ['ocr.read']);

      firstRelease.complete(['Hello']);
      final results = await Future.wait([ocrFuture, scanFuture]);
      expect(results[0].status, ToolExecutionStatus.success);
      expect(results[0].data['text'], 'Hello');
      expect(results[1].status, ToolExecutionStatus.success);
      expect(results[1].data['value'], '9780201379624');
      expect(methods, ['ocr.read', 'scan.code']);
    });
  });
}

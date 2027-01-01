import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:ai_chat/models/chat/chat_attachment.dart';
import 'package:ai_chat/models/chat_message.dart';
import 'package:ai_chat/models/tool/tool_result.dart';
import 'package:ai_chat/services/file_tools/file_tool_budget_service.dart';
import 'package:ai_chat/services/file_tools/file_tool_discovery_service.dart';
import 'package:ai_chat/services/file_tools/file_tool_host_adapters.dart';
import 'package:ai_chat/services/file_tools/file_tool_path_policy.dart';
import 'package:ai_chat/services/file_tools/file_tool_read_formatter.dart';
import 'package:ai_chat/services/file_tools/file_tool_root_service.dart';
import 'package:ai_chat/services/file_tools/file_tool_session_guard.dart';
import 'package:ai_chat/services/tool_result_context_projector.dart';
import 'package:ai_chat/tools/adapters/tool_host_adapters.dart';
import 'package:ai_chat/tools/core/tool_execution_context.dart';
import 'package:ai_chat/tools/handlers/read_tool_handler.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('ReadToolHandler', () {
    late Directory tempDirectory;
    late FileToolSessionGuard guard;
    late FileToolRootService rootService;
    late ReadToolHandler handler;

    setUp(() async {
      tempDirectory = await Directory.systemTemp.createTemp('read-handler-');
      rootService = FileToolRootService(
        rootDirectory: Directory('${tempDirectory.path}/agent'),
      );
      await rootService.ensureReady();
      await Directory('${rootService.rootPath}/memories')
          .create(recursive: true);
      await File('${rootService.rootPath}/memories/demo.md').writeAsString(
        'alpha\nbeta\ngamma',
      );
      guard = FileToolSessionGuard();
      handler = ReadToolHandler();
    });

    tearDown(() async {
      if (tempDirectory.existsSync()) {
        await tempDirectory.delete(recursive: true);
      }
    });

    test('read returns numbered content and registers file version', () async {
      final resolution = await handler.normalizeArguments(
        rawArguments: {
          'file_path': 'memories/demo.md',
          'offset': 1,
          'limit': 2,
        },
        userMessage: 'read the file',
        history: const [],
        now: DateTime(2026, 4, 13),
      );

      final result = await handler.execute(
        ToolExecutionContext(
          groupId: 1,
          toolName: 'Read',
          arguments: resolution.normalizedArguments,
          history: const <ChatMessage>[],
          now: DateTime(2026, 4, 13),
          hostAdapters: ToolHostAdapters(
            fileTools: FileToolHostAdapters(
              rootService: rootService,
              pathPolicy: FileToolPathPolicy(rootService: rootService),
              sessionGuard: guard,
              budgetService: const FileToolBudgetService(),
              readFormatter: const FileToolReadFormatter(),
              discoveryService: FileToolDiscoveryService(
                rootService: rootService,
                pathPolicy: FileToolPathPolicy(rootService: rootService),
              ),
            ),
          ),
        ),
      );

      expect(result.status, ToolExecutionStatus.success);
      final content = result.data['content'] as String;
      expect(content.split('\n').map((line) => line.trimLeft()),
          ['2\tbeta', '3\tgamma']);
      expect(result.data['linesReturned'], 2);
      expect(result.data['fileVersion'], isA<Map<String, dynamic>>());
      expect(result.summary, contains('/memories/demo.md'));
      expect(guard.hasSeen('/memories/demo.md'), isTrue);

      final text = const ToolResultContextProjector()
          .projectToContextText(ToolResult.fromJson(result.toJson()));
      expect(text, contains(content));
      expect(text, contains('truncated: false'));
      expect(text, isNot(contains('next Read offset')));
      expect(text, isNot(contains('fileVersion')));
    });

    test('read failure preserves the error and resolved agent path', () async {
      final resolution = await handler.normalizeArguments(
        rawArguments: {
          'file_path': 'memories/missing.md',
        },
        userMessage: 'read the file',
        history: const [],
        now: DateTime(2026, 4, 13),
      );

      final result = await handler.execute(
        ToolExecutionContext(
          groupId: 1,
          toolName: 'Read',
          arguments: resolution.normalizedArguments,
          history: const <ChatMessage>[],
          now: DateTime(2026, 4, 13),
          hostAdapters: ToolHostAdapters(
            fileTools: FileToolHostAdapters(
              rootService: rootService,
              pathPolicy: FileToolPathPolicy(rootService: rootService),
              sessionGuard: guard,
              budgetService: const FileToolBudgetService(),
              readFormatter: const FileToolReadFormatter(),
              discoveryService: FileToolDiscoveryService(
                rootService: rootService,
                pathPolicy: FileToolPathPolicy(rootService: rootService),
              ),
            ),
          ),
        ),
      );

      expect(result.status, ToolExecutionStatus.failure);
      expect(result.errorMessage, 'file_not_found');
      expect(result.data['filePath'], '/memories/missing.md');
      expect(result.data['message'], contains('/memories/missing.md'));
      final text =
          const ToolResultContextProjector().projectToContextText(result);
      expect(text, contains('file_not_found'));
      expect(text, contains('/memories/missing.md'));
      expect(text, isNot(contains(rootService.rootPath)));
    });

    test('read returns multimodal image attachment for valid PNG, JPEG, and WebP files',
        () async {
      await Directory('${rootService.rootPath}/workspaces/.default')
          .create(recursive: true);

      final pngBytes = _pngHeader(640, 480);
      final jpegBytes = _jpegHeader(800, 600);
      final webpBytes = _webpVp8lHeader(320, 240);

      final cases = [
        (
          relPath: 'workspaces/.default/chart.png',
          agentPath: '/workspaces/.default/chart.png',
          mime: 'image/png',
          width: 640,
          height: 480,
          bytes: pngBytes,
        ),
        (
          relPath: 'workspaces/.default/photo.jpg',
          agentPath: '/workspaces/.default/photo.jpg',
          mime: 'image/jpeg',
          width: 800,
          height: 600,
          bytes: jpegBytes,
        ),
        (
          relPath: 'workspaces/.default/diagram.webp',
          agentPath: '/workspaces/.default/diagram.webp',
          mime: 'image/webp',
          width: 320,
          height: 240,
          bytes: webpBytes,
        ),
      ];

      for (final item in cases) {
        await File('${rootService.rootPath}/${item.relPath}')
            .writeAsBytes(item.bytes);

        final resolution = await handler.normalizeArguments(
          rawArguments: {'file_path': item.agentPath},
          userMessage: 'inspect image',
          history: const [],
          now: DateTime(2026, 4, 13),
        );
        final result = await handler.execute(
          ToolExecutionContext(
            groupId: 1,
            toolName: 'Read',
            arguments: resolution.normalizedArguments,
            history: const <ChatMessage>[],
            now: DateTime(2026, 4, 13),
            hostAdapters: ToolHostAdapters(
              fileTools: FileToolHostAdapters(
                rootService: rootService,
                pathPolicy: FileToolPathPolicy(rootService: rootService),
                sessionGuard: guard,
                budgetService: const FileToolBudgetService(),
                readFormatter: const FileToolReadFormatter(),
                discoveryService: FileToolDiscoveryService(
                  rootService: rootService,
                  pathPolicy: FileToolPathPolicy(rootService: rootService),
                ),
              ),
            ),
          ),
        );

        expect(result.status, ToolExecutionStatus.success, reason: item.mime);
        expect(result.data['filePath'], item.agentPath);
        expect(result.data['mimeType'], item.mime);
        expect(result.data['byteSize'], item.bytes.length);
        expect(result.data['width'], item.width);
        expect(result.data['height'], item.height);
        expect(guard.hasSeen(item.agentPath), isTrue);

        final rawAttachments = result.data['multimodalAttachments'] as List;
        expect(rawAttachments, hasLength(1));
        final attachment = ChatAttachment.fromJson(
          Map<String, dynamic>.from(rawAttachments.single as Map),
        );
        expect(attachment.kind, ChatAttachmentKind.image);
        expect(attachment.status, ChatAttachmentStatus.ready);
        expect(attachment.mimeType, item.mime);
        expect(attachment.localPath, item.agentPath);
        expect(attachment.localPath, isNot(contains(rootService.rootPath)));

        final projected = const ToolResultContextProjector()
            .projectToContext(ToolResult.fromJson(result.toJson()));
        expect(projected, isNotNull);
        expect(projected!.text, contains('Read path: ${item.agentPath}'));
        expect(projected.text, contains('mimeType: ${item.mime}'));
        expect(projected.text, contains('dimensions: ${item.width}x${item.height}'));
        expect(projected.text, contains('Image attached for visual inspection.'));
        expect(projected.text, isNot(contains('content: unavailable')));
        expect(projected.attachments, hasLength(1));
        expect(projected.attachments.single.localPath, item.agentPath);
      }
    });

    test('read still rejects non-image binaries and mismatched image headers',
        () async {
      await Directory('${rootService.rootPath}/workspaces/.default')
          .create(recursive: true);
      await File('${rootService.rootPath}/workspaces/.default/archive.bin')
          .writeAsBytes([0x00, 0x01, 0x02, 0x03]);
      await File('${rootService.rootPath}/workspaces/.default/fake.png')
          .writeAsBytes([0x00, 0x01, 0x02, 0x03]);

      for (final filePath in [
        '/workspaces/.default/archive.bin',
        '/workspaces/.default/fake.png',
      ]) {
        final result = await handler.execute(
          ToolExecutionContext(
            groupId: 1,
            toolName: 'Read',
            arguments: {'file_path': filePath},
            history: const <ChatMessage>[],
            now: DateTime(2026, 4, 13),
            hostAdapters: ToolHostAdapters(
              fileTools: FileToolHostAdapters(
                rootService: rootService,
                pathPolicy: FileToolPathPolicy(rootService: rootService),
                sessionGuard: guard,
                budgetService: const FileToolBudgetService(),
                readFormatter: const FileToolReadFormatter(),
                discoveryService: FileToolDiscoveryService(
                  rootService: rootService,
                  pathPolicy: FileToolPathPolicy(rootService: rootService),
                ),
              ),
            ),
          ),
        );

        expect(result.status, ToolExecutionStatus.failure, reason: filePath);
        expect(result.errorMessage, 'binary_file_not_supported',
            reason: filePath);
      }
    });
  });
}

Uint8List _pngHeader(int width, int height) {
  final out = BytesBuilder();
  out.add([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]);
  final ihdrLen = ByteData(4)..setUint32(0, 13, Endian.big);
  out.add(ihdrLen.buffer.asUint8List());
  out.add(ascii.encode('IHDR'));
  final dims = ByteData(8)
    ..setUint32(0, width, Endian.big)
    ..setUint32(4, height, Endian.big);
  out.add(dims.buffer.asUint8List());
  out.add([8, 2, 0, 0, 0]);
  return out.toBytes();
}

Uint8List _jpegHeader(int width, int height) {
  final out = BytesBuilder();
  out.add([0xFF, 0xD8, 0xFF, 0xC0]);
  final sof = ByteData(9)
    ..setUint16(0, 11, Endian.big)
    ..setUint8(2, 8)
    ..setUint16(3, height, Endian.big)
    ..setUint16(5, width, Endian.big)
    ..setUint8(7, 1)
    ..setUint8(8, 0);
  out.add(sof.buffer.asUint8List());
  out.add([0x00, 0x00, 0xFF, 0xD9]);
  return out.toBytes();
}

Uint8List _webpVp8lHeader(int width, int height) {
  final bytes = Uint8List(25);
  bytes.setRange(0, 4, ascii.encode('RIFF'));
  bytes.setRange(8, 12, ascii.encode('WEBP'));
  bytes.setRange(12, 16, ascii.encode('VP8L'));
  bytes[20] = 0x2F;
  final bits = ((width - 1) & 0x3FFF) | (((height - 1) & 0x3FFF) << 14);
  bytes[21] = bits & 0xFF;
  bytes[22] = (bits >> 8) & 0xFF;
  bytes[23] = (bits >> 16) & 0xFF;
  bytes[24] = (bits >> 24) & 0xFF;
  return bytes;
}

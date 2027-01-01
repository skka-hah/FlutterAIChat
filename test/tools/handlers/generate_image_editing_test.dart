import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:ai_chat/models/chat_message.dart';
import 'package:ai_chat/models/llm/model_features.dart';
import 'package:ai_chat/services/attachments/chat_attachment_storage_service.dart';
import 'package:ai_chat/services/default_tool_adapters.dart';
import 'package:ai_chat/services/file_tools/file_tool_budget_service.dart';
import 'package:ai_chat/services/file_tools/file_tool_discovery_service.dart';
import 'package:ai_chat/services/file_tools/file_tool_host_adapters.dart';
import 'package:ai_chat/services/file_tools/file_tool_path_policy.dart';
import 'package:ai_chat/services/file_tools/file_tool_read_formatter.dart';
import 'package:ai_chat/services/file_tools/file_tool_root_service.dart';
import 'package:ai_chat/services/file_tools/file_tool_session_guard.dart';
import 'package:ai_chat/services/image_generation_config_resolver.dart';
import 'package:ai_chat/services/prompt/prompt_locale.dart';
import 'package:ai_chat/services/tool_executor.dart';
import 'package:ai_chat/tools/adapters/tool_host_adapters.dart';
import 'package:ai_chat/tools/core/tool_execution_context.dart';
import 'package:ai_chat/tools/handlers/generate_image_tool_handler.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;

import '../../testing/testing.dart';

void main() {
  group('GenerateImageToolHandler reference-image editing', () {
    test('exposes reference_images and mode in localized planner schemas', () {
      final handler = GenerateImageToolHandler(
        imageGenerator: _unusedImageGenerator,
      );

      for (final locale in PromptLocale.values) {
        final schema = handler.definition.toPlannerJsonSchema(locale: locale);
        final props = schema['properties'] as Map<String, dynamic>;
        expect(props['reference_images']['type'], 'array');
        expect(props['reference_images']['minItems'], 1);
        expect(props['reference_images']['maxItems'], 4);
        expect(props['mode']['enum'], ['generate', 'edit']);
        expect(props.keys, isNot(contains('apiKey')));
        expect(props.keys, isNot(contains('baseUrl')));
      }
      expect(
        handler.definition.descriptionForModel.toLowerCase(),
        contains('reference_images'),
      );
      expect(
        handler.definition.localizedDescriptionForModel!.chinese,
        contains('reference_images'),
      );
    });

    test('normalizes edit mode automatically when reference_images supplied',
        () async {
      final handler = GenerateImageToolHandler(
        imageGenerator: _unusedImageGenerator,
        resolveRuntimeConfig: () async => _runtimeConfig(
          features: const ImageModelFeatures(
            editing: true,
            referenceImages: 4,
          ),
        ),
      );

      final res = await handler.normalizeArguments(
        rawArguments: const {
          'prompt': 'Turn this into watercolor style',
          'reference_images': [
            '/workspaces/.default/photo.png',
            ' /workspaces/.default/style.webp ',
          ],
        },
        userMessage: '把这张图改成水彩风',
        history: const <ChatMessage>[],
        now: DateTime(2026, 6, 12),
      );

      expect(res.isValid, isTrue);
      expect(res.normalizedArguments['mode'], 'edit');
      expect(res.normalizedArguments['reference_images'], [
        '/workspaces/.default/photo.png',
        '/workspaces/.default/style.webp',
      ]);
    });

    test('rejects invalid reference_images and mismatched modes', () async {
      final handler = GenerateImageToolHandler(
        imageGenerator: _unusedImageGenerator,
        resolveRuntimeConfig: () async => _runtimeConfig(),
      );

      Future<String?> errorOf(Map<String, dynamic> args) async {
        final res = await handler.normalizeArguments(
          rawArguments: {'prompt': 'Edit this image', ...args},
          userMessage: 'edit',
          history: const <ChatMessage>[],
          now: DateTime(2026, 6, 12),
        );
        expect(res.isValid, isFalse);
        return res.errorCode;
      }

      expect(await errorOf({'mode': 'edit'}), 'invalid_reference_images');
      expect(await errorOf({'reference_images': <String>[]}),
          'invalid_reference_images');
      expect(await errorOf({'reference_images': 'not-a-list'}),
          'invalid_reference_images');
      expect(await errorOf({'reference_images': ['   ']}),
          'invalid_reference_images');
      expect(
        await errorOf({
          'mode': 'generate',
          'reference_images': ['/workspaces/.default/a.png'],
        }),
        'invalid_reference_images',
      );
      expect(await errorOf({'mode': 'remix'}), 'invalid_mode');
    });

    test('enforces runtime feature editing support and reference image ceiling',
        () async {
      final noEditHandler = GenerateImageToolHandler(
        imageGenerator: _unusedImageGenerator,
        resolveRuntimeConfig: () async => _runtimeConfig(
          features: const ImageModelFeatures(editing: false),
        ),
      );
      final noEditRes = await noEditHandler.normalizeArguments(
        rawArguments: const {
          'prompt': 'Add sunglasses',
          'reference_images': ['/workspaces/.default/a.png'],
        },
        userMessage: 'add sunglasses',
        history: const <ChatMessage>[],
        now: DateTime(2026, 6, 12),
      );
      expect(noEditRes.isValid, isFalse);
      expect(noEditRes.errorCode, 'image_editing_not_supported');

      final cappedHandler = GenerateImageToolHandler(
        imageGenerator: _unusedImageGenerator,
        resolveRuntimeConfig: () async => _runtimeConfig(
          features: const ImageModelFeatures(editing: true, referenceImages: 2),
        ),
      );
      final cappedRes = await cappedHandler.normalizeArguments(
        rawArguments: const {
          'prompt': 'Blend all three',
          'reference_images': [
            '/workspaces/.default/a.png',
            '/workspaces/.default/b.png',
            '/workspaces/.default/c.png',
          ],
        },
        userMessage: 'blend',
        history: const <ChatMessage>[],
        now: DateTime(2026, 6, 12),
      );
      expect(cappedRes.isValid, isFalse);
      expect(cappedRes.errorCode, 'too_many_reference_images');

      final defaultCapHandler = GenerateImageToolHandler(
        imageGenerator: _unusedImageGenerator,
        resolveRuntimeConfig: () async => _runtimeConfig(),
      );
      final tooManyRes = await defaultCapHandler.normalizeArguments(
        rawArguments: const {
          'prompt': 'Blend five',
          'reference_images': [
            '/workspaces/.default/1.png',
            '/workspaces/.default/2.png',
            '/workspaces/.default/3.png',
            '/workspaces/.default/4.png',
            '/workspaces/.default/5.png',
          ],
        },
        userMessage: 'blend',
        history: const <ChatMessage>[],
        now: DateTime(2026, 6, 12),
      );
      expect(tooManyRes.isValid, isFalse);
      expect(tooManyRes.errorCode, 'too_many_reference_images');
    });

    test('loads validated PNG, JPEG, and WebP reference images from sandbox',
        () async {
      final root = await Directory.systemTemp.createTemp('gen-img-edit-');
      addTearDown(() => root.delete(recursive: true));
      final adapters = _buildFileTools(root);

      final wsDir = Directory(p.join(root.path, 'workspaces', '.default'));
      await wsDir.create(recursive: true);
      final pngBytes = _validPngBytes();
      final jpegBytes = _validJpegBytes();
      final webpBytes = _validWebpBytes();
      await File(p.join(wsDir.path, 'base.png')).writeAsBytes(pngBytes);
      await File(p.join(wsDir.path, 'style.jpg')).writeAsBytes(jpegBytes);
      await File(p.join(wsDir.path, 'detail.webp')).writeAsBytes(webpBytes);

      List<ReferenceImageInput>? capturedRefs;
      final handler = GenerateImageToolHandler(
        imageGenerator: ({
          required prompt,
          required model,
          required size,
          required quality,
          format,
          background,
          provider,
          apiKey,
          baseUrl,
          List<ReferenceImageInput> referenceImages =
              const <ReferenceImageInput>[],
        }) async {
          capturedRefs = referenceImages;
          return const ToolResult(
            toolName: 'generate_image',
            status: ToolExecutionStatus.success,
            summary: '已编辑图片',
          );
        },
      );

      final result = await handler.execute(
        ToolExecutionContext(
          groupId: 1,
          toolName: 'generate_image',
          arguments: const {
            'prompt': 'Combine styles cleanly',
            'model': 'gpt-image-2',
            'size': '1024x1024',
            'quality': 'high',
            'mode': 'edit',
            'reference_images': [
              '/workspaces/.default/base.png',
              'style.jpg',
              '/workspaces/.default/detail.webp',
            ],
          },
          history: const <ChatMessage>[],
          now: DateTime(2026, 6, 12),
          cwd: '/workspaces/.default',
          hostAdapters: ToolHostAdapters(fileTools: adapters),
        ),
      );

      expect(result.status, ToolExecutionStatus.success);
      expect(capturedRefs, isNotNull);
      expect(capturedRefs, hasLength(3));
      expect(capturedRefs![0].mimeType, 'image/png');
      expect(capturedRefs![0].fileName, 'base.png');
      expect(capturedRefs![0].agentPath, '/workspaces/.default/base.png');
      expect(capturedRefs![0].bytes, pngBytes);
      expect(capturedRefs![1].mimeType, 'image/jpeg');
      expect(capturedRefs![1].fileName, 'style.jpg');
      expect(capturedRefs![1].agentPath, '/workspaces/.default/style.jpg');
      expect(capturedRefs![2].mimeType, 'image/webp');
      expect(capturedRefs![2].fileName, 'detail.webp');
    });

    test(
        'rejects traversal, missing file, symlink, non-image, and oversized reference images',
        () async {
      final root = await Directory.systemTemp.createTemp('gen-img-sec-');
      final outside = await Directory.systemTemp.createTemp('gen-img-out-');
      addTearDown(() => root.delete(recursive: true));
      addTearDown(() => outside.delete(recursive: true));

      final adapters = _buildFileTools(root);
      final wsDir = Directory(p.join(root.path, 'workspaces', '.default'));
      await wsDir.create(recursive: true);

      final outsideFile = File(p.join(outside.path, 'secret.png'));
      await outsideFile.writeAsBytes(_validPngBytes());
      final symlinkFile = Link(p.join(wsDir.path, 'link.png'));
      await symlinkFile.create(outsideFile.path);

      final fakePng = File(p.join(wsDir.path, 'not_image.png'));
      await fakePng.writeAsString('this is plain text, not a png');

      final hugePng = File(p.join(wsDir.path, 'huge.png'));
      final hugeBytes = Uint8List(
        GenerateImageToolHandler.maxReferenceImageBytes + 16,
      );
      hugeBytes.setRange(0, _validPngBytes().length, _validPngBytes());
      await hugePng.writeAsBytes(hugeBytes);

      var generatorCalled = false;
      final handler = GenerateImageToolHandler(
        imageGenerator: ({
          required prompt,
          required model,
          required size,
          required quality,
          format,
          background,
          provider,
          apiKey,
          baseUrl,
          List<ReferenceImageInput> referenceImages =
              const <ReferenceImageInput>[],
        }) async {
          generatorCalled = true;
          return const ToolResult(
            toolName: 'generate_image',
            status: ToolExecutionStatus.success,
            summary: 'ok',
          );
        },
      );

      Future<ToolResult> runWithPath(String refPath) => handler.execute(
            ToolExecutionContext(
              groupId: 1,
              toolName: 'generate_image',
              arguments: {
                'prompt': 'Edit',
                'model': 'gpt-image-2',
                'size': '1024x1024',
                'quality': 'medium',
                'reference_images': [refPath],
              },
              history: const <ChatMessage>[],
              now: DateTime(2026, 6, 12),
              cwd: '/workspaces/.default',
              hostAdapters: ToolHostAdapters(fileTools: adapters),
            ),
          );

      final traversal = await runWithPath('../../../outside.png');
      expect(traversal.status, ToolExecutionStatus.failure);
      expect(traversal.errorMessage, 'invalid_reference_image_path');

      final missing = await runWithPath('/workspaces/.default/missing.png');
      expect(missing.status, ToolExecutionStatus.failure);
      expect(missing.errorMessage, 'reference_image_not_found');

      final symlink = await runWithPath('/workspaces/.default/link.png');
      expect(symlink.status, ToolExecutionStatus.failure);
      expect(symlink.errorMessage, 'invalid_reference_image_path');

      final nonImage = await runWithPath('/workspaces/.default/not_image.png');
      expect(nonImage.status, ToolExecutionStatus.failure);
      expect(nonImage.errorMessage, 'unsupported_reference_image');

      final tooLarge = await runWithPath('/workspaces/.default/huge.png');
      expect(tooLarge.status, ToolExecutionStatus.failure);
      expect(tooLarge.errorMessage, 'reference_image_too_large');

      expect(generatorCalled, isFalse);
    });
  });

  group('buildOpenAIImageGenerator edits multipart endpoint', () {
    test('sends multipart POST to /images/edits with image field for 1 ref',
        () async {
      final multipartRequests = <http.MultipartRequest>[];
      final client = _buildMultipartCaptureClient(
        multipartRequests: multipartRequests,
        response: http.Response(
          jsonEncode({
            'data': [
              {
                'b64_json': base64Encode(_validPngBytes()),
                'revised_prompt': 'Watercolor robot',
              },
            ],
          }),
          200,
          headers: {'content-type': 'application/json'},
        ),
      );
      final storageRoot =
          await Directory.systemTemp.createTemp('gen-edit-store-');
      addTearDown(() => storageRoot.delete(recursive: true));

      final generator = buildOpenAIImageGenerator(
        client: client,
        storage: ChatAttachmentStorageService(
          resolveRootDirectory: () async => storageRoot,
        ),
      );

      final result = await generator(
        prompt: 'Make it watercolor',
        model: 'gpt-image-2',
        size: '1024x1024',
        quality: 'high',
        format: 'png',
        background: 'transparent',
        provider: 'openai',
        apiKey: 'secret-key',
        baseUrl: 'https://api.openai.com/v1/chat/completions',
        referenceImages: [
          ReferenceImageInput(
            bytes: _validPngBytes(),
            mimeType: 'image/png',
            fileName: 'robot.png',
            agentPath: '/workspaces/.default/robot.png',
          ),
        ],
      );

      expect(result.status, ToolExecutionStatus.success);
      expect(result.summary, '已编辑图片');
      expect(result.data['mode'], 'edit');
      expect(
        result.data['referenceImagePaths'],
        ['/workspaces/.default/robot.png'],
      );

      final req = multipartRequests.single;
      expect(req.url.toString(), 'https://api.openai.com/v1/images/edits');
      expect(req.headers['Authorization'], 'Bearer secret-key');
      expect(req.fields, {
        'model': 'gpt-image-2',
        'prompt': 'Make it watercolor',
        'size': '1024x1024',
        'quality': 'high',
        'output_format': 'png',
        'background': 'transparent',
      });
      expect(req.files, hasLength(1));
      expect(req.files.single.field, 'image');
      expect(req.files.single.filename, 'robot.png');
      expect(req.files.single.contentType.mimeType, 'image/png');

      final images = result.data['generatedImages'] as List;
      expect(images, hasLength(1));
      final meta = images.single['providerFileRefJson'] as Map<String, dynamic>;
      expect(meta['mode'], 'edit');
      expect(meta['referenceImagePaths'], ['/workspaces/.default/robot.png']);
      expect(meta['revised_prompt'], 'Watercolor robot');
    });

    test('uses image[] multipart field when multiple reference images given',
        () async {
      final multipartRequests = <http.MultipartRequest>[];
      final client = _buildMultipartCaptureClient(
        multipartRequests: multipartRequests,
        response: http.Response(
          jsonEncode({
            'data': [
              {'b64_json': base64Encode(_validPngBytes())},
            ],
          }),
          200,
          headers: {'content-type': 'application/json'},
        ),
      );
      final generator = buildOpenAIImageGenerator(
        client: client,
        storage: null,
      );

      final result = await generator(
        prompt: 'Merge both scenes',
        model: 'gpt-image-2',
        size: 'auto',
        quality: 'medium',
        apiKey: 'secret-key',
        baseUrl: 'https://proxy.example.test/openai',
        referenceImages: [
          ReferenceImageInput(
            bytes: _validPngBytes(),
            mimeType: 'image/png',
            fileName: 'a.png',
            agentPath: '/workspaces/.default/a.png',
          ),
          ReferenceImageInput(
            bytes: _validJpegBytes(),
            mimeType: 'image/jpeg',
            fileName: 'b.jpg',
            agentPath: '/workspaces/.default/b.jpg',
          ),
        ],
      );

      expect(result.status, ToolExecutionStatus.success);
      final req = multipartRequests.single;
      expect(
        req.url.toString(),
        'https://proxy.example.test/openai/v1/images/edits',
      );
      expect(req.files, hasLength(2));
      expect(req.files[0].field, 'image[]');
      expect(req.files[0].contentType.mimeType, 'image/png');
      expect(req.files[1].field, 'image[]');
      expect(req.files[1].contentType.mimeType, 'image/jpeg');
      expect(result.data['referenceImagePaths'], [
        '/workspaces/.default/a.png',
        '/workspaces/.default/b.jpg',
      ]);
    });
  });
}

ImageGenerationRuntimeConfig _runtimeConfig({ImageModelFeatures? features}) =>
    ImageGenerationRuntimeConfig(
      providerId: 'openai',
      apiKey: 'test-key',
      baseUrl: 'https://api.openai.com/v1',
      model: 'gpt-image-2',
      qualityDefault: 'medium',
      features: features,
    );

FileToolHostAdapters _buildFileTools(Directory root) {
  final rootService = FileToolRootService(rootDirectory: root);
  final pathPolicy = FileToolPathPolicy(rootService: rootService);
  return FileToolHostAdapters(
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
}

Uint8List _validPngBytes() => Uint8List.fromList(const [
      0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A,
      0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52,
      0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01,
      0x08, 0x02, 0x00, 0x00, 0x00, 0x90, 0x77, 0x53, 0xDE,
    ]);

Uint8List _validJpegBytes() => Uint8List.fromList(const [
      0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10, 0x4A, 0x46,
      0x49, 0x46, 0x00, 0x01, 0x01, 0x00, 0x00, 0x01,
      0x00, 0x01, 0x00, 0x00, 0xFF, 0xD9,
    ]);

Uint8List _validWebpBytes() => Uint8List.fromList(const [
      0x52, 0x49, 0x46, 0x46, 0x1A, 0x00, 0x00, 0x00,
      0x57, 0x45, 0x42, 0x50, 0x56, 0x50, 0x38, 0x20,
      0x0E, 0x00, 0x00, 0x00, 0x30, 0x01, 0x00, 0x9D,
      0x01, 0x2A, 0x01, 0x00, 0x01, 0x00, 0x00, 0x00,
    ]);

FakeHttpClient _buildMultipartCaptureClient({
  required List<http.MultipartRequest> multipartRequests,
  required http.Response response,
}) {
  return FakeHttpClient(
    handler: (request) async {
      if (request is http.MultipartRequest) {
        multipartRequests.add(request);
        // Drain the finalized multipart body so encoding errors surface in tests.
        await request.finalize().drain<void>();
      }
      return response;
    },
  );
}

Future<ToolResult> _unusedImageGenerator({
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
  throw UnimplementedError();
}

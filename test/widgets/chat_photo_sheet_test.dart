import 'package:ai_chat/bootstrap/product_composition.dart';
import 'package:ai_chat/models/chat/chat_attachment.dart';
import 'package:ai_chat/services/attachments/image_picker_chat_attachment_picker_service.dart';
import 'package:ai_chat/theme/app_theme.dart';
import 'package:ai_chat/widgets/chat_attachment_image_preview_dialog.dart';
import 'package:ai_chat/widgets/chat_photo_sheet.dart';
import 'package:ai_chat/widgets/shared/app_action_tile.dart';
import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image_picker/image_picker.dart';

class _Picker extends ImagePicker {
  final sources = <ImageSource>[];
  bool cancelled = false;

  XFile _photo(String name) =>
      XFile.fromData(Uint8List(4), path: name, length: 4);

  @override
  Future<List<XFile>> pickMultiImage({
    double? maxWidth,
    double? maxHeight,
    int? imageQuality,
    int? limit,
    bool requestFullMetadata = true,
  }) async {
    expect(requestFullMetadata, isFalse);
    sources.add(ImageSource.gallery);
    return cancelled ? [] : [_photo('one.png'), _photo('two.jpg')];
  }

  @override
  Future<XFile?> pickImage({
    required ImageSource source,
    double? maxWidth,
    double? maxHeight,
    int? imageQuality,
    CameraDevice preferredCameraDevice = CameraDevice.rear,
    bool requestFullMetadata = true,
  }) async {
    expect(requestFullMetadata, isFalse);
    sources.add(source);
    return cancelled ? null : _photo('camera.jpg');
  }
}

void main() {
  const photos = MethodChannel('com.fluttercandies/photo_manager');
  const input = MethodChannel('ai_chat/mobile_input');
  final messenger =
      TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;
  late _Picker picker;
  final calls = <String>[];
  late Future<({List<ChatAttachment> items, ComposerAction? action})> selection;

  setUp(() {
    picker = _Picker();
    calls.clear();
    messenger.setMockMethodCallHandler(photos, (call) async {
      calls.add(call.method);
      return 0;
    });
    messenger.setMockMethodCallHandler(input, (call) async {
      calls.add(call.method);
      return [];
    });
  });
  tearDown(() {
    messenger.setMockMethodCallHandler(photos, null);
    messenger.setMockMethodCallHandler(input, null);
  });

  Future<void> open(WidgetTester tester,
      {bool labs = false, bool large = false}) async {
    await tester.pumpWidget(ProviderScope(
      overrides: [if (labs) isLabsProductProvider.overrideWithValue(true)],
      child: MaterialApp(
        theme: large ? AppTheme.dark() : AppTheme.light(),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(
            textScaler: TextScaler.linear(large ? 2 : 1),
            disableAnimations: large,
          ),
          child: child!,
        ),
        home: Scaffold(
          body: Builder(
              builder: (context) => TextButton(
                    onPressed: () {
                      selection = chooseComposerAction(
                        context,
                        ImagePickerChatAttachmentPickerService(picker: picker),
                      );
                    },
                    child: const Text('打开'),
                  )),
        ),
      ),
    ));
    await tester.tap(find.text('打开'));
    await tester.pumpAndSettle();
  }

  Future<List<String>> choose(WidgetTester tester, String action) async {
    final label = find.text(action);
    await tester.ensureVisible(label);
    await tester.tap(label);
    await tester.pumpAndSettle();
    return (await selection).items.map((item) => item.fileName).toList();
  }

  testWidgets('Android Standard never asks for library access, even on cancel',
      (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 720);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    await open(tester, large: true);
    expect(find.text('开启照片预览'), findsNothing);
    for (final action in ['拍照', '相册', '文档', '粘贴']) {
      final tile = find.ancestor(
          of: find.text(action), matching: find.byType(AppActionTile));
      expect(tester.getSize(tile).shortestSide, greaterThanOrEqualTo(44));
    }
    expect(await choose(tester, '相册'), ['one.png', 'two.jpg']);
    await open(tester);
    expect(await choose(tester, '拍照'), ['camera.jpg']);
    picker.cancelled = true;
    await open(tester);
    expect(await choose(tester, '相册'), isEmpty);
    expect(picker.sources, [
      ImageSource.gallery,
      ImageSource.camera,
      ImageSource.gallery,
    ]);
    expect(calls, isEmpty);
    await open(tester);
    expect(await choose(tester, '文档'), isEmpty);
    await open(tester);
    final rejected = expectLater(selection, throwsFormatException);
    await tester.tap(find.text('粘贴'));
    await tester.pumpAndSettle();
    await rejected;
    expect(calls, ['pick', 'paste']);
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  testWidgets('sharing a selected Android photo only uses the share sheet',
      (tester) async {
    const share = MethodChannel('dev.fluttercommunity.plus/share');
    messenger.setMockMethodCallHandler(share, (call) async {
      calls.add(call.method);
      expect(call.arguments['paths'], ['one.png']);
      expect(call.arguments['mimeTypes'], ['image/png']);
      return '';
    });
    addTearDown(() => messenger.setMockMethodCallHandler(share, null));
    await open(tester);
    await choose(tester, '相册');
    final photo = (await selection).items.first;
    await tester.pumpWidget(ProviderScope(
      child: MaterialApp(
        theme: AppTheme.light(),
        home: Scaffold(body: PhotoActions(photo: photo)),
      ),
    ));
    await tester.tap(find.byTooltip('图片操作'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('分享'));
    await tester.pumpAndSettle();
    expect(calls, ['share']);
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  testWidgets('iOS and Android Labs retain opt-in previews and system picker',
      (tester) async {
    await open(tester, labs: defaultTargetPlatform == TargetPlatform.android);
    expect(find.text('开启照片预览'), findsOneWidget);
    expect(calls, ['getPermissionState']);
    await tester.tap(find.text('开启照片预览'));
    await tester.pumpAndSettle();
    expect(find.text('开启照片预览'), findsNothing);
    expect(await choose(tester, '相册'), ['one.png', 'two.jpg']);
    expect(calls, ['getPermissionState', 'requestPermissionExtend']);
  },
      variant: const TargetPlatformVariant(
          {TargetPlatform.android, TargetPlatform.iOS}));
}

import 'dart:async';

import 'package:ai_chat/labs/labs_product.dart';
import 'package:ai_chat/models/chat/chat_attachment.dart';
import 'package:ai_chat/services/attachments/image_picker_chat_attachment_picker_service.dart';
import 'package:ai_chat/theme/app_theme.dart';
import 'package:ai_chat/widgets/chat_attachment_image_preview_dialog.dart';
import 'package:ai_chat/widgets/chat_photo_sheet.dart';
import 'package:ai_chat/widgets/shared/app_action_tile.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image_picker/image_picker.dart';
import 'package:photo_manager/photo_manager.dart';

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
  final photoCalls = <String>[];
  late PermissionState permission;
  late FutureOr<PermissionState> answer;
  late Future<({List<ChatAttachment> items, ComposerAction? action})> selection;

  setUp(() {
    picker = _Picker();
    calls.clear();
    photoCalls.clear();
    permission = PermissionState.notDetermined;
    answer = PermissionState.denied;
    messenger.setMockMethodCallHandler(photos, (call) async {
      photoCalls.add(call.method);
      switch (call.method) {
        case 'getPermissionState':
        case 'requestPermissionExtend':
          expect(call.arguments['androidPermission'],
              {'type': RequestType.image.value, 'mediaLocation': false});
          if (call.method == 'requestPermissionExtend') {
            permission = await answer;
          }
          return permission.index;
        case 'getAssetsByRange':
          expect(call.arguments['type'], RequestType.image.value);
          return {
            'data': [
              {'id': 'visible', 'type': 1, 'width': 100, 'height': 100}
            ]
          };
        case 'getThumb':
          expect(call.arguments['id'], 'visible');
          return null;
        default:
          fail('Unexpected photo query: ${call.method}');
      }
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
      overrides: labs ? labsOverrides() : const [],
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

  testWidgets('Android Standard system actions never request library access',
      (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 720);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    await open(tester, large: true);
    expect(find.text('开启照片预览'), findsOneWidget);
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
    expect(photoCalls, List.filled(5, 'getPermissionState'));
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
    expect(photoCalls, ['getPermissionState']);
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  testWidgets('denying photo previews leaves the system picker available',
      (tester) async {
    await open(tester);
    expect(find.text('开启照片预览'), findsOneWidget);
    expect(photoCalls, ['getPermissionState']);
    await tester.tap(find.text('开启照片预览'));
    await tester.pumpAndSettle();
    expect(find.text('开启照片预览'), findsNothing);
    expect(await choose(tester, '相册'), ['one.png', 'two.jpg']);
    expect(photoCalls, ['getPermissionState', 'requestPermissionExtend']);
  },
      variant: const TargetPlatformVariant(
          {TargetPlatform.android, TargetPlatform.iOS}));

  for (final labs in [false, true]) {
    testWidgets('Android limited photos need one explicit grant (labs=$labs)',
        (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(390, 844);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      final grant = Completer<PermissionState>();
      answer = grant.future;
      await open(tester, labs: labs);
      expect(photoCalls, ['getPermissionState']);
      final enable = find.text('开启照片预览');
      await tester.tap(enable);
      await tester.tap(enable);
      await tester.pump();
      expect(photoCalls, ['getPermissionState', 'requestPermissionExtend']);
      grant.complete(PermissionState.limited);
      await tester.pumpAndSettle();
      expect(photoCalls, [
        'getPermissionState',
        'requestPermissionExtend',
        'getAssetsByRange',
        'getThumb',
      ]);
      final photo = find.byType(RecentPhotoTile);
      expect(photo, findsOneWidget);
      await tester.tap(photo);
      await tester.pumpAndSettle();
      expect(find.text('添加 (1)'), findsOneWidget);
      await tester.tap(photo);
      await tester.pumpAndSettle();
      expect(await choose(tester, '相册'), ['one.png', 'two.jpg']);
      photoCalls.clear();
      await open(tester, labs: labs);
      expect(photo, findsOneWidget);
      expect(
          photoCalls, ['getPermissionState', 'getAssetsByRange', 'getThumb']);
    }, variant: TargetPlatformVariant.only(TargetPlatform.android));
  }

  testWidgets('Android Standard honors granted and revoked access on reopen',
      (tester) async {
    permission = PermissionState.authorized;
    await open(tester);
    expect(find.byType(RecentPhotoTile), findsOneWidget);
    expect(photoCalls, ['getPermissionState', 'getAssetsByRange', 'getThumb']);
    await choose(tester, '相册');
    permission = PermissionState.denied;
    photoCalls.clear();
    await open(tester);
    expect(find.byType(RecentPhotoTile), findsNothing);
    expect(photoCalls, ['getPermissionState']);
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));
}

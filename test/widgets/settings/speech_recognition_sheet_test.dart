import 'dart:async';

import 'package:ai_chat/providers/chat_dependency_providers.dart';
import 'package:ai_chat/providers/speech_recognition_providers.dart';
import 'package:ai_chat/theme/app_theme.dart';
import 'package:ai_chat/widgets/animations/action_mark.dart';
import 'package:ai_chat/widgets/settings/speech_recognition_sheet.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  const channel = MethodChannel('ai_chat/apple_speech');
  const screen = ValueKey('speech-settings');
  late SharedPreferences prefs;
  late String status;
  late List<String> calls;
  late Future<String> Function() prepare;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    prefs = await SharedPreferences.getInstance();
    status = 'ready';
    calls = [];
    prepare = () async => throw PlatformException(code: 'download_failed');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
      calls.add(call.method);
      if (call.method == 'availability') return status;
      if (call.method == 'prepare') return prepare();
      throw UnsupportedError(call.method);
    });
  });

  Future<void> open(
    WidgetTester tester, {
    bool cloud = false,
    Future<bool> Function()? readCloud,
    bool reduced = false,
    bool olive = false,
    double scale = 1,
  }) async {
    await tester.binding.setSurfaceSize(const Size(360, 740));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(ProviderScope(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        appleSpeechSupportedPlatformProvider.overrideWithValue(true),
        aliyunSpeechConfiguredProvider.overrideWith(
            (ref) async => readCloud == null ? cloud : await readCloud()),
      ],
      child: RepaintBoundary(
        key: screen,
        child: MaterialApp(
          theme: olive ? AppTheme.dark() : AppTheme.light(),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(
              disableAnimations: reduced,
              textScaler: TextScaler.linear(scale),
            ),
            child: child!,
          ),
          home: const Scaffold(body: SpeechRecognitionSettingsRow()),
        ),
      ),
    ));
    expect(find.text('Apple 设备端'), findsOneWidget);
    expect(calls, isEmpty);
    await tester.tap(find.text('语音识别'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pump();
    expect(calls, ['availability']);
  }

  Future<Uint8List> frame(WidgetTester tester) async {
    final box = tester.renderObject<RenderRepaintBoundary>(find.byKey(screen));
    return (await tester.runAsync(() async {
      final image = await box.toImage();
      final bytes = await image.toByteData();
      image.dispose();
      return bytes!.buffer.asUint8List();
    }))!;
  }

  testWidgets('explicit cloud choice persists and Apple can be restored',
      (tester) async {
    await open(tester, cloud: true);
    expect(find.textContaining('音频会上传至阿里云'), findsOneWidget);
    await tester.tap(find.text('阿里云识别'));
    await tester.pumpAndSettle();
    expect(find.text('阿里云'), findsOneWidget);
    expect(prefs.getBool('speech.useAppleOnDevice'), isFalse);
    await tester.tap(find.text('Apple 设备端识别'));
    await tester.pumpAndSettle();
    expect(find.text('Apple 设备端'), findsOneWidget);
    expect(prefs.getBool('speech.useAppleOnDevice'), isTrue);
    expect(calls, ['availability']);
  });

  testWidgets(
      'unconfigured cloud cannot be selected when offline is unavailable',
      (tester) async {
    status = 'unsupported';
    await open(tester, olive: true, scale: 1.5);
    expect(find.textContaining('不支持中文离线识别'), findsOneWidget);
    expect(find.textContaining('配置不完整'), findsOneWidget);
    await tester.tap(find.text('阿里云识别'));
    await tester.pumpAndSettle();
    expect(find.text('Apple 设备端'), findsOneWidget);
    expect(prefs.getKeys(), isEmpty);
    expect(find.text('下载中文模型'), findsNothing);
  });

  testWidgets('failed cloud refresh blocks stale configuration until retry',
      (tester) async {
    var reads = 0;
    await open(tester, readCloud: () async {
      if (++reads == 2) throw StateError('unavailable');
      return true;
    });
    final scope = ProviderScope.containerOf(
        tester.element(find.byType(SpeechRecognitionSettingsRow)),
        listen: false);
    scope.invalidate(aliyunSpeechConfiguredProvider);
    await tester.pumpAndSettle();
    expect(find.text('无法读取阿里云配置。'), findsOneWidget);
    await tester.tap(find.text('阿里云识别'));
    await tester.pumpAndSettle();
    expect(prefs.getKeys(), isEmpty);
    await tester.tap(find.text('重试读取配置'));
    await tester.pumpAndSettle();
    expect(find.textContaining('音频会上传至阿里云'), findsOneWidget);
    expect(reads, 3);
  });

  testWidgets(
      'model preparation requires a tap and supports retry without cloud',
      (tester) async {
    status = 'downloadable';
    await open(tester, cloud: true);
    expect(find.text('下载中文模型'), findsOneWidget);
    await tester.tap(find.text('下载中文模型'));
    await tester.pumpAndSettle();
    expect(find.textContaining('下载失败'), findsOneWidget);
    expect(find.byType(ActionMark), findsNothing);
    expect(prefs.getKeys(), isEmpty);
    final download = Completer<String>();
    prepare = () => download.future;
    await tester.tap(find.text('重试下载'));
    await tester.pump();
    await tester.pump(const Duration(seconds: 2));
    expect(find.text('正在下载中文离线模型…'), findsOneWidget);
    expect(find.byType(ActionMark), findsOneWidget);
    expect(find.text('重试下载'), findsNothing);
    final first = await frame(tester);
    await tester.pump(const Duration(milliseconds: 435));
    expect(await frame(tester), isNot(orderedEquals(first)));
    status = 'ready';
    download.complete(status);
    await tester.pumpAndSettle();
    expect(calls.where((m) => m == 'prepare'), hasLength(2));
    expect(find.textContaining('音频留在本机'), findsOneWidget);
    expect(find.byType(ActionMark), findsNothing);
    expect(prefs.getKeys(), isEmpty);
  });

  testWidgets('reduced motion keeps ongoing download readable and recheckable',
      (tester) async {
    status = 'downloading';
    await open(tester, reduced: true, olive: true);
    await tester.pumpAndSettle();
    expect(find.text('正在下载中文离线模型…'), findsOneWidget);
    final still = await frame(tester);
    await tester.pump(const Duration(milliseconds: 435));
    expect(await frame(tester), orderedEquals(still));
    expect(tester.binding.transientCallbackCount, 0);
    status = 'denied';
    await tester.tap(find.text('重新检查'));
    await tester.pumpAndSettle();
    expect(find.textContaining('允许语音识别'), findsOneWidget);
    expect(find.byType(ActionMark), findsNothing);
    status = 'ready';
    await tester.tap(find.text('重新检查'));
    await tester.pumpAndSettle();
    expect(find.textContaining('音频留在本机'), findsOneWidget);
    expect(calls, ['availability', 'availability', 'availability']);
  });
}

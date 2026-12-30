import 'dart:async';
import 'dart:ui' as ui;

import 'package:ai_chat/models/artifact/artifact_turn_projection.dart';
import 'package:ai_chat/models/artifact/artifact_type.dart';
import 'package:ai_chat/models/chat/answer_media.dart';
import 'package:ai_chat/services/speech/speech_output.dart';
import 'package:ai_chat/theme/app_spacing.dart';
import 'package:ai_chat/theme/app_theme.dart';
import 'package:ai_chat/widgets/animations/action_mark.dart';
import 'package:ai_chat/widgets/chat_blocks/artifact_block.dart';
import 'package:ai_chat/widgets/chat_blocks/artifact_preview_surface.dart';
import 'package:ai_chat/widgets/chat_blocks/final_response_block.dart';
import 'package:ai_chat/widgets/chat_blocks/read_answer_button.dart';
import 'package:ai_chat/widgets/inline_components/component_markdown.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:webview_flutter_platform_interface/webview_flutter_platform_interface.dart';

import '../../helpers/fake_webview_platform.dart';

const _imageUrl = 'https://images.example.org/canal.png';
const _photo = ResolvedAnswerPhoto(url: _imageUrl, description: '运河沿岸实景');
const _photoFence = '```answer-media\n'
    '{"type":"photo","id":"abc123def456","caption":"桥的入口在左岸"}\n```';
const _visualFence = '```answer-media\n'
    '{"type":"visualization","id":"visual-1","caption":"箭头指向出口"}\n```';
const _width = 360.0;
final _theme = AppTheme.light();

Widget _answer(
  String source, {
  bool streaming = false,
  bool reduceMotion = false,
  Map<int, ResolvedAnswerMedia>? media = const {},
  Widget? earlier,
}) =>
    ProviderScope(
      child: MaterialApp(
        theme: _theme,
        home: Scaffold(
          body: MediaQuery(
            data: MediaQueryData(
              size: const Size(_width, 800),
              disableAnimations: reduceMotion,
            ),
            child: SingleChildScrollView(
              child: SizedBox(
                width: _width,
                child: Column(children: [
                  if (earlier != null) earlier,
                  FinalResponseBlock(
                    title: '最终回答',
                    text: source,
                    markdownCacheKey: 'answer-media-test',
                    answerMediaByLine: media,
                    isStreaming: streaming,
                  ),
                ]),
              ),
            ),
          ),
        ),
      ),
    );

Future<Completer<ImageInfo>> _preparePhoto() async {
  final width = (_width - 2 * _theme.extension<AppSpacing>()!.sm).ceil();
  final provider = ResizeImage(const NetworkImage(_imageUrl), width: width);
  final key = await provider.obtainKey(ImageConfiguration.empty);
  final frame = Completer<ImageInfo>();
  imageCache.putIfAbsent(key, () => OneFrameImageStreamCompleter(frame.future));
  addTearDown(() => imageCache.evict(key));
  return frame;
}

ImageInfo _imageFrame({int width = 640, int height = 384}) {
  final recorder = ui.PictureRecorder();
  ui.Canvas(recorder).drawRect(
    ui.Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble()),
    ui.Paint()..color = const ui.Color(0xff406d73),
  );
  final picture = recorder.endRecording();
  final image = picture.toImageSync(width, height);
  picture.dispose();
  return ImageInfo(image: image);
}

void main() {
  const source = '先解释怎么去。\n\n$_photoFence\n\n然后从左边进入。';
  final photoFade = find.ancestor(
    of: find.byType(RawImage),
    matching: find.byType(FadeTransition),
  );
  final photoSize = find.ancestor(
    of: find.byType(Image),
    matching: find.byType(AnimatedSize),
  );

  testWidgets('photo appears at its paragraph and eases in once when ready',
      (tester) async {
    final frame = await _preparePhoto();
    await tester.pumpWidget(_answer(source, streaming: true));
    expect(find.text('桥的入口在左岸'), findsOneWidget);
    expect(find.byType(Image), findsNothing);

    // A resolved host asset can arrive without a change to the Markdown.
    await tester
        .pumpWidget(_answer(source, streaming: true, media: {2: _photo}));
    final loading = find.byWidgetPredicate((widget) =>
        widget is ActionMark && widget.glyph == ActionGlyph.imageSearch);
    expect(loading, findsOneWidget);
    final before = find.text('先解释怎么去。');
    final after = find.text('然后从左边进入。');
    final image = find.byType(Image);
    final imageRect = tester.getRect(image);
    final afterOffset = tester.getTopLeft(after);
    expect(tester.getTopLeft(before).dy, lessThan(imageRect.top));
    expect(afterOffset.dy, greaterThan(imageRect.bottom));

    frame.complete(_imageFrame());
    await tester.pump();
    double opacity() =>
        tester.widget<FadeTransition>(photoFade.first).opacity.value;
    expect(loading, findsNothing);
    expect(opacity(), 0);
    await tester.pump(const Duration(milliseconds: 60));
    expect(opacity(), allOf(greaterThan(0), lessThan(1)));
    final mid = opacity();
    final longer = '$source\n\n${'补充行程。' * 175}';
    await tester
        .pumpWidget(_answer(longer, streaming: true, media: {2: _photo}));
    expect(opacity(), greaterThanOrEqualTo(mid));
    await tester.pumpWidget(_answer(longer, media: {2: _photo}));
    expect(opacity(), greaterThanOrEqualTo(mid));
    await tester.pump(const Duration(milliseconds: 200));
    expect(opacity(), 1);
    expect(tester.getRect(image), imageRect);
    expect(tester.getTopLeft(after), afterOffset);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpWidget(_answer(source, media: {2: _photo}));
    expect(opacity(), 1);
    expect(find.text('图片来源 · images.example.org'), findsOneWidget);
  });

  testWidgets('reduced motion makes the photo ready immediately',
      (tester) async {
    final frame = await _preparePhoto();
    await tester.pumpWidget(_answer(source,
        streaming: true, reduceMotion: true, media: {2: _photo}));
    frame.complete(_imageFrame());
    await tester.pump();
    expect(tester.widget<FadeTransition>(photoFade.first).opacity.value, 1);
  });

  for (final (name, fixtureWidth, fixtureHeight) in [
    ('wide', 960, 320),
    ('portrait', 450, 900),
  ]) {
    testWidgets('$name photo fits its own canvas with no colored well',
        (tester) async {
      final frame = await _preparePhoto();
      await tester
          .pumpWidget(_answer(source, streaming: true, media: {2: _photo}));
      final reserved = tester.getRect(photoSize);
      frame.complete(_imageFrame(width: fixtureWidth, height: fixtureHeight));
      await tester.pump();

      final raw = find.byType(RawImage);
      final clip =
          find.ancestor(of: raw, matching: find.byType(ClipRRect)).first;
      final ready = tester.getRect(raw);
      expect(ready.topLeft, reserved.topLeft);
      expect(tester.getRect(clip), ready);
      expect(tester.widget<RawImage>(raw).fit, BoxFit.contain);
      expect(
          ready.size.aspectRatio, closeTo(fixtureWidth / fixtureHeight, .001));
      expect(find.descendant(of: clip, matching: find.byType(ColoredBox)),
          findsNothing);
      if (name == 'wide') {
        expect(ready.width, reserved.width);
        expect(ready.height, lessThan(reserved.height));
      } else {
        expect(ready.width, lessThan(reserved.width));
        expect(ready.height, inInclusiveRange(360, 440));
      }
      expect(tester.getRect(photoSize).height, reserved.height);
      await tester.pump(const Duration(milliseconds: 130));
      final mid = tester.getRect(photoSize);
      expect(mid.topLeft, reserved.topLeft);
      expect(
          mid.height,
          inExclusiveRange(
              ready.height < reserved.height ? ready.height : reserved.height,
              ready.height > reserved.height ? ready.height : reserved.height));
      await tester.pump(const Duration(milliseconds: 130));
      expect(tester.getRect(photoSize), ready);
      expect(tester.getTopLeft(find.text('桥的入口在左岸')).dy,
          greaterThan(ready.bottom));
    });
  }

  testWidgets('a live photo can finish loading after terminal handoff',
      (tester) async {
    final frame = await _preparePhoto();
    await tester
        .pumpWidget(_answer(source, streaming: true, media: {2: _photo}));
    await tester.pumpWidget(_answer(source, media: {2: _photo}));
    frame.complete(_imageFrame());
    await tester.pump();
    double opacity() =>
        tester.widget<FadeTransition>(photoFade.first).opacity.value;
    expect(opacity(), 0);
    await tester.pump(const Duration(milliseconds: 130));
    expect(opacity(), allOf(greaterThan(0), lessThan(1)));
    await tester.pump(const Duration(milliseconds: 200));
    expect(opacity(), 1);
  });

  testWidgets('failed photo keeps caption and source for reading and copy',
      (tester) async {
    final frame = await _preparePhoto();
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    String? copied;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        copied = call.arguments['text'] as String;
      }
      return null;
    });
    addTearDown(() =>
        messenger.setMockMethodCallHandler(SystemChannels.platform, null));

    await tester.pumpWidget(_answer(source, media: {2: _photo}));
    final pendingHeight = tester.getSize(photoSize).height;
    frame.completeError(const FormatException('invalid media fixture'));
    await tester.pump();
    expect(tester.getSize(photoSize).height, pendingHeight);
    await tester.pump(const Duration(milliseconds: 80));
    final settlingHeight = tester.getSize(photoSize).height;
    expect(settlingHeight, lessThan(pendingHeight));
    await tester.pumpAndSettle();
    final fallbackHeight = tester.getSize(photoSize).height;
    expect(fallbackHeight, lessThan(settlingHeight));
    expect(fallbackHeight, lessThan(pendingHeight / 3));
    expect(find.text('图片暂不可用'), findsOneWidget);
    expect(find.text('桥的入口在左岸'), findsOneWidget);
    expect(find.text('图片来源 · images.example.org'), findsOneWidget);
    final readable =
        tester.widget<ReadAnswerButton>(find.byType(ReadAnswerButton)).text();
    expect(
      readable,
      allOf(contains('桥的入口在左岸'), contains(_imageUrl),
          isNot(contains('abc123def456'))),
    );
    expect(spokenText(readable), contains('图片来源：images.example.org'));
    expect(spokenText(readable), isNot(contains(_imageUrl)));
    await tester.tap(find.byTooltip('复制全文'));
    await tester.pump();
    expect(copied, contains('图片来源：[images.example.org](<$_imageUrl>)'));
    expect(copied, isNot(contains('answer-media')));
    await tester.pump(const Duration(seconds: 3));
  });

  testWidgets('failed photo collapses immediately with reduced motion',
      (tester) async {
    final frame = await _preparePhoto();
    await tester.pumpWidget(_answer(source,
        streaming: true, reduceMotion: true, media: {2: _photo}));
    final photo = find.byType(Image);
    final pendingHeight = tester.getSize(photo).height;
    frame.completeError(const FormatException('invalid media fixture'));
    await tester.pump();
    expect(find.text('图片暂不可用'), findsOneWidget);
    expect(photoSize, findsNothing);
    expect(tester.getSize(photo).height, lessThan(pendingHeight / 3));
  });

  testWidgets('unfinished refs stop animating and examples never mount media',
      (tester) async {
    const pending = '原段\n\n```answer-media\n{"type":"photo",';
    await tester.pumpWidget(_answer(pending, streaming: true));
    expect(find.text('正在生成…'), findsOneWidget);
    await tester.pumpWidget(_answer(pending));
    expect(find.text('内容未生成完整'), findsOneWidget);
    expect(find.byType(ActionMark), findsNothing);

    const nested = '~~~~markdown\n$_photoFence\n~~~~';
    await tester.pumpWidget(_answer(nested, media: {1: _photo}));
    expect(find.byType(Image), findsNothing);
    expect(readableAnswer(nested, mediaByLine: {1: _photo}), nested);
    await tester.pumpWidget(_answer(source, media: null));
    expect(find.byType(Image), findsNothing);
    expect(readableAnswer(source), source);
  });

  testWidgets('a visualization moves from its earlier row without remounting',
      (tester) async {
    final platform = FakeWebViewPlatform();
    WebViewPlatform.instance = platform;
    final time = DateTime.utc(2026);
    final visual = ArtifactTurnProjection(
      artifactId: 'visual-1',
      turnId: 'answer-media-visual-test',
      title: '出口示意',
      type: ArtifactType.svg,
      sourcePath: 'inline://visual-1',
      source:
          '<svg xmlns="http://www.w3.org/2000/svg" width="160" height="90"></svg>',
      createdAt: time,
      updatedAt: time,
    );
    const logicalId = 'artifact:answer-media-widget-test';
    final earlier = ArtifactBlock(projection: visual, logicalId: logicalId);
    await tester
        .pumpWidget(_answer('先看路线。', earlier: earlier, streaming: true));
    await tester.pump();
    final surface = find.byType(ArtifactPreviewSurface);
    final first = tester.state(surface);
    expect(platform.controllers, hasLength(1));

    const placed = '先看路线。\n\n$_visualFence\n\n$_visualFence\n\n再出发。';
    await tester.pumpWidget(_answer(placed, streaming: true, media: {
      2: ResolvedAnswerVisualization(projection: visual, logicalId: logicalId),
    }));
    await tester.pump();
    expect(surface, findsOneWidget);
    expect(tester.state(surface), same(first));
    expect(platform.controllers, hasLength(1));
    expect(tester.getTopLeft(find.text('先看路线。')).dy,
        lessThan(tester.getTopLeft(surface).dy));
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  for (final reduceMotion in [false, true]) {
    testWidgets(
        'HTML reveals its first live content with reduced motion $reduceMotion',
        (tester) async {
      final platform = FakeWebViewPlatform();
      WebViewPlatform.instance = platform;
      final time = DateTime.utc(2026);
      const id = 'artifact:answer-media-live-html';
      const story = '先看方向。\n\n然后出发。';
      const body = '<section><p>沿运河向北</p><p>从左岸上桥</p></section>';
      ArtifactTurnProjection visual({required bool live}) =>
          ArtifactTurnProjection(
            artifactId: 'visual-1',
            turnId: 'answer-media-live-html-test',
            providerCallId: 'canal-directions',
            title: '方向示意',
            type: ArtifactType.html,
            sourcePath: live ? 'runtime://directions' : 'inline://visual-1',
            source: body,
            isRuntimePreview: live,
            createdAt: time,
            updatedAt: time,
          );

      void commitDom() =>
          platform.controllers.last.javaScriptChannels['ArtifactRenderState']!
              .onMessageReceived(
            const JavaScriptMessage(message: '{"event":"dom_commit"}'),
          );
      Widget liveAnswer() => _answer(
            story,
            streaming: true,
            reduceMotion: reduceMotion,
            earlier:
                ArtifactBlock(projection: visual(live: true), logicalId: id),
          );

      await tester.pumpWidget(liveAnswer());
      final waiting = find.byKey(const Key('artifact-interactive-placeholder'));
      final reveal =
          find.byKey(const Key('artifact-preview-first-content-reveal'));
      final surface = find.byType(ArtifactPreviewSurface);
      final following = find.text('然后出发。');
      expect(waiting, findsOneWidget);
      final initial = tester.state(surface);
      final before = tester.getRect(surface);
      final followingBefore = tester.getTopLeft(following);

      commitDom();
      await tester.pump();
      expect(waiting, findsNothing);
      if (reduceMotion) {
        expect(reveal, findsNothing);
      } else {
        final cover =
            find.descendant(of: reveal, matching: find.byType(ColoredBox));
        expect(tester.widget<ColoredBox>(cover).color.a, 1);
        await tester.pump(const Duration(milliseconds: 60));
        expect(tester.widget<ColoredBox>(cover).color.a,
            allOf(greaterThan(0), lessThan(1)));
        expect(tester.getRect(surface), before);
        expect(tester.getTopLeft(following), followingBefore);
        await tester.pump(const Duration(milliseconds: 160));
        expect(reveal, findsNothing);
      }
      expect(tester.getRect(surface), before);
      expect(tester.getTopLeft(following), followingBefore);
      expect(tester.state(surface), same(initial));
      expect(platform.controllers, hasLength(1));

      await tester.pumpWidget(_answer('先看方向。\n\n$_visualFence\n\n然后出发。',
          reduceMotion: reduceMotion,
          media: {
            2: ResolvedAnswerVisualization(
                projection: visual(live: false), logicalId: id),
          }));
      await tester.pump();
      expect(tester.state(surface), same(initial));
      expect(reveal, findsNothing);
      expect(find.text('箭头指向出口'), findsOneWidget);
      expect(tester.getTopLeft(following).dy,
          greaterThan(tester.getBottomLeft(surface).dy));

      // The route's storage outlives a recycled live preview.
      await tester.pumpWidget(_answer('在读其他段落。'));
      expect(surface, findsNothing);
      await tester.pumpWidget(liveAnswer());
      commitDom();
      await tester.pump();
      expect(waiting, findsNothing);
      expect(reveal, findsNothing);
    });
  }
}

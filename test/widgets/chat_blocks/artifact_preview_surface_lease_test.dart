import 'package:ai_chat/services/artifact/artifact_render_session_recorder.dart';
import 'package:ai_chat/services/artifact/artifact_webview_lease_coordinator.dart';
import 'package:ai_chat/utils/logger.dart';
import 'package:ai_chat/widgets/chat_blocks/artifact_preview_surface.dart';
import 'package:ai_chat/widgets/chat_timeline/artifact_keep_alive.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:webview_flutter/webview_flutter.dart' show WebViewWidget;
import 'package:webview_flutter_platform_interface/webview_flutter_platform_interface.dart';

import '../../helpers/fake_webview_platform.dart';

void main() {
  late FakeWebViewPlatform platform;

  setUp(() {
    platform = FakeWebViewPlatform();
    WebViewPlatform.instance = platform;
    artifactLeaseReattachProbeDelay = const Duration(milliseconds: 50);
  });

  tearDown(() {
    artifactLeaseReattachProbeDelay = const Duration(milliseconds: 300);
  });

  testWidgets('a scripted preview starts once after Android reports a width',
      (tester) async {
    var width = 0;
    platform.javaScriptResultHandler =
        (js) => js == 'window.innerWidth' ? width : '"success"';
    await tester.pumpWidget(const MaterialApp(
      home: Scaffold(
        body: ArtifactPreviewSurface(
          artifactId: 'seed',
          source: '<canvas></canvas><script>start()</script>',
          sourcePath: 'test://seed',
        ),
      ),
    ));
    await tester.pump();
    final controller = platform.controllers.single;
    expect(controller.loadedHtmlStrings, isEmpty);
    width = 320;
    await tester.pumpAndSettle();
    expect(controller.loadedHtmlStrings.single, contains('start()'));
  });

  Widget buildArtifactList({
    required ScrollController controller,
    required ArtifactWebViewLeaseCoordinator coordinator,
    required EventRecordingSessionRecorder recorder,
    double? gap,
    double cacheExtent = 0,
  }) {
    return MaterialApp(
      home: Scaffold(
        body: ListView(
          controller: controller,
          cacheExtent: cacheExtent,
          children: [
            ArtifactKeepAlive(
              child: ArtifactPreviewSurface(
                artifactId: 'artifact-a',
                source: '<div>doc-a</div>',
                sourcePath: 'inline://a',
                sessionRecorder: recorder,
                leaseCoordinator: coordinator,
                turnId: 'turn-a',
              ),
            ),
            if (gap != null)
              SizedBox(height: gap)
            else
              ...List.generate(
                20,
                (i) => SizedBox(height: 300, child: Text('filler $i')),
              ),
            ArtifactKeepAlive(
              child: ArtifactPreviewSurface(
                artifactId: 'artifact-b',
                source: '<div>doc-b</div>',
                sourcePath: 'inline://b',
                sessionRecorder: recorder,
                leaseCoordinator: coordinator,
                turnId: 'turn-b',
              ),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> scrollBy(WidgetTester tester, double delta) async {
    // Multiple short drags keep each gesture inside the list bounds while
    // exercising the real scroll-activity lifecycle (drag → ballistic →
    // settle), which is what drives the coordinator's grant passes.
    var remaining = delta;
    while (remaining.abs() > 0) {
      final step = remaining.clamp(-400.0, 400.0);
      await tester.drag(find.byType(ListView), Offset(0, -step));
      remaining -= step;
    }
    await tester.pumpAndSettle();
  }

  testWidgets('an offscreen cache addition cannot displace a visible document',
      (tester) async {
    final coordinator = ArtifactWebViewLeaseCoordinator(maxMounted: 1);
    final recorder = EventRecordingSessionRecorder();
    Widget document(String id) => ArtifactKeepAlive(
          key: ValueKey(id),
          child: ArtifactPreviewSurface(
            artifactId: id,
            source: '<div>$id</div>',
            sourcePath: 'inline://$id',
            sessionRecorder: recorder,
            leaseCoordinator: coordinator,
          ),
        );
    Widget history({bool append = false}) => MaterialApp(
          home: Scaffold(
            body: ListView(
              cacheExtent: 800,
              children: [
                document('visible'),
                const SizedBox(height: 600),
                if (append) document('cached'),
              ],
            ),
          ),
        );
    await tester.pumpWidget(history());
    await tester.pumpAndSettle();
    final view = tester.element(find.byType(WebViewWidget));
    await tester.pumpWidget(history(append: true));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('cached'), skipOffstage: false),
        findsOneWidget);
    expect(find.byKey(const ValueKey('cached')), findsNothing);
    expect(recorder.leaseStatesFor('visible'), ['mounted']);
    expect(tester.element(find.byType(WebViewWidget)), same(view));
    expect(platform.controllers, hasLength(1));
  });

  testWidgets('reloading a released page keeps the waiting layer until ready',
      (tester) async {
    final scroll = ScrollController();
    addTearDown(scroll.dispose);
    final coordinator = ArtifactWebViewLeaseCoordinator(
      maxMounted: 1,
      maxControllers: 1,
    );
    await tester.pumpWidget(buildArtifactList(
      controller: scroll,
      coordinator: coordinator,
      recorder: EventRecordingSessionRecorder(),
    ));
    await tester.pumpAndSettle();
    final original = platform.controllers.single;
    original.javaScriptChannels['ArtifactHeight']!
        .onMessageReceived(const JavaScriptMessage(message: '490'));
    await tester.pump(const Duration(milliseconds: 120));
    await scrollBy(tester, 6400);
    platform.autoCompletePageLoads = false;
    scroll.jumpTo(0);
    await tester.pump();
    await tester.pump();
    await tester.pump();
    final reloaded = platform.controllers.last;
    expect(reloaded, isNot(same(original)));
    expect(reloaded.loadedHtmlStrings.single, contains('doc-a'));
    final shell = find.byKey(const Key('artifact-preview-sweep-shell'));
    expect(shell, findsOneWidget);
    expect(tester.getSize(shell).height, 490);
    original.firePageFinished();
    await tester.pump();
    expect(shell, findsOneWidget);
    reloaded.firePageFinished();
    await tester.pump();
    expect(shell, findsNothing);
    expect(tester.getSize(find.byType(WebViewWidget)).height, 490);
  }, variant: TargetPlatformVariant.mobile());

  testWidgets('a long history jump remounts the retained page without a drag',
      (tester) async {
    platform.javaScriptResultHandler = (js) =>
        js.contains('document.readyState') ? '"complete:true"' : '"success"';
    final scroll = ScrollController();
    addTearDown(scroll.dispose);
    final recorder = EventRecordingSessionRecorder();
    await tester.pumpWidget(buildArtifactList(
      controller: scroll,
      coordinator: ArtifactWebViewLeaseCoordinator(maxMounted: 1),
      recorder: recorder,
    ));
    await tester.pumpAndSettle();
    final original = platform.controllers.single;
    await scrollBy(tester, 6400);
    expect(recorder.leaseStatesFor('artifact-a').last, 'controllerOnly');
    scroll.jumpTo(0);
    await tester.pumpAndSettle();
    await tester.pump(const Duration(milliseconds: 100));
    expect(recorder.leaseStatesFor('artifact-a').last, 'mounted');
    final view = tester.widget<WebViewWidget>(find.byType(WebViewWidget));
    expect(view.platform.params.controller, same(original));
    expect(original.loadedHtmlStrings, hasLength(1));
    expect(find.byKey(const Key('artifact-preview-sweep-shell')), findsNothing);
  }, variant: TargetPlatformVariant.mobile());

  testWidgets('the first post-frame jump displays the end of cached history',
      (tester) async {
    final scroll = ScrollController();
    addTearDown(scroll.dispose);
    final recorder = EventRecordingSessionRecorder();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      scroll.jumpTo(scroll.position.maxScrollExtent);
    });
    await tester.pumpWidget(buildArtifactList(
      controller: scroll,
      coordinator: ArtifactWebViewLeaseCoordinator(maxMounted: 1),
      recorder: recorder,
      cacheExtent: 7000,
    ));
    await tester.pumpAndSettle();
    expect(recorder.leaseStatesFor('artifact-b').last, 'mounted');
    expect(find.byType(WebViewWidget), findsOneWidget);
    expect(
        platform.controllers.last.loadedHtmlStrings.single, contains('doc-b'));
  });

  testWidgets('a new row entering during a slow drag waits for scroll end',
      (tester) async {
    final scroll = ScrollController();
    addTearDown(scroll.dispose);
    await tester.pumpWidget(buildArtifactList(
      controller: scroll,
      coordinator: ArtifactWebViewLeaseCoordinator(maxMounted: 1),
      recorder: EventRecordingSessionRecorder(),
      gap: 400,
    ));
    await tester.pumpAndSettle();
    final view = tester.element(find.byType(WebViewWidget));
    // The next document starts at 660, just outside the 600px viewport.
    final gesture = await tester.startGesture(const Offset(100, 420));
    await gesture.moveBy(const Offset(0, -120));
    await tester.pump();
    await tester.pump();
    await tester.pump();
    expect(scroll.position.isScrollingNotifier.value, isTrue);
    expect(tester.element(find.byType(WebViewWidget)), same(view));
    expect(find.byKey(artifactPreviewLeasePlaceholderKey), findsOneWidget);
    expect(platform.controllers, hasLength(1));
    await gesture.moveBy(const Offset(0, -190));
    await tester.pump();
    await gesture.up();
    await tester.pumpAndSettle();
    expect(find.byType(WebViewWidget), findsOneWidget);
    expect(platform.controllers, hasLength(2));
  });

  testWidgets(
      'keep-alive keeps the surface state alive while the lease demotes the '
      'off-screen webview to a placeholder', (WidgetTester tester) async {
    platform.javaScriptResultHandler = (js) =>
        js.contains('document.readyState') ? '"complete:true"' : '"success"';
    final coordinator = ArtifactWebViewLeaseCoordinator(maxMounted: 1);
    final recorder = EventRecordingSessionRecorder();
    final controller = ScrollController();
    addTearDown(controller.dispose);

    await tester.pumpWidget(
      buildArtifactList(
        controller: controller,
        coordinator: coordinator,
        recorder: recorder,
      ),
    );
    await tester.pumpAndSettle();
    expect(platform.controllers, hasLength(1));
    final controllerA = platform.controllers.first;

    await scrollBy(tester, 6400);
    // Surface B is now visible and takes the single mounted slot; surface A
    // must survive in the keep-alive bucket without being disposed.
    expect(recorder.eventsFor('artifact-a'), isNot(contains('dispose')));
    expect(
      recorder.leaseStatesFor('artifact-a'),
      contains('controllerOnly'),
    );
    expect(platform.controllers, hasLength(2));

    // Scroll back: A regains the mount, the retained controller is reused
    // (no extra loadHtmlString) after a healthy re-attach probe.
    await scrollBy(tester, -6400);
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pumpAndSettle();

    expect(recorder.eventsFor('artifact-a'), isNot(contains('dispose')));
    expect(recorder.leaseStatesFor('artifact-a').last, 'mounted');
    expect(controllerA.loadedHtmlStrings, hasLength(1));
    expect(recorder.eventsFor('artifact-a'),
        isNot(contains('lease_reattach_reload')));
    // The single placeholder left belongs to surface B, which gave the
    // mounted slot back to A.
    expect(
      find.byKey(artifactPreviewLeasePlaceholderKey, skipOffstage: false),
      findsOneWidget,
    );
    expect(recorder.leaseStatesFor('artifact-b').last, 'controllerOnly');
  });

  testWidgets(
      'a released document reloads unchanged source after scrolling back',
      (tester) async {
    final recorder = EventRecordingSessionRecorder();
    final scroll = ScrollController();
    addTearDown(scroll.dispose);
    await tester.pumpWidget(buildArtifactList(
      controller: scroll,
      coordinator: ArtifactWebViewLeaseCoordinator(
        maxMounted: 1,
        maxControllers: 1,
      ),
      recorder: recorder,
    ));
    await tester.pumpAndSettle();
    final original = platform.controllers.single;
    expect(original.loadedHtmlStrings.single, contains('doc-a'));
    await scrollBy(tester, 6400);
    expect(recorder.leaseStatesFor('artifact-a').last, 'released');
    expect(
        platform.controllers.last.loadedHtmlStrings.single, contains('doc-b'));
    await scrollBy(tester, -6400);
    expect(recorder.leaseStatesFor('artifact-a').last, 'mounted');
    expect(platform.controllers.last, isNot(same(original)));
    expect(
        platform.controllers.last.loadedHtmlStrings.single, contains('doc-a'));
  });

  testWidgets('failed re-attach probe rebuilds the controller',
      (WidgetTester tester) async {
    platform.javaScriptResultHandler = (js) =>
        js.contains('document.readyState') ? '"unknown:false"' : '"success"';
    final coordinator = ArtifactWebViewLeaseCoordinator(maxMounted: 1);
    final recorder = EventRecordingSessionRecorder();
    final controller = ScrollController();
    addTearDown(controller.dispose);

    await tester.pumpWidget(
      buildArtifactList(
        controller: controller,
        coordinator: coordinator,
        recorder: recorder,
      ),
    );
    await tester.pumpAndSettle();
    final controllerA = platform.controllers.first;
    expect(controllerA.loadedHtmlStrings, hasLength(1));

    await scrollBy(tester, 6400);
    expect(recorder.leaseStatesFor('artifact-a'), contains('controllerOnly'));

    await scrollBy(tester, -6400);
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pumpAndSettle();

    // The probe reported a dead document; the surface must reload from
    // scratch on a fresh controller.
    expect(recorder.eventsFor('artifact-a'), contains('lease_reattach_reload'));
    final controllersForA = platform.controllers
        .where((c) => c.loadedHtmlStrings.any((html) => html.contains('doc-a')))
        .toList();
    expect(controllersForA.length, greaterThan(1));
  });

  testWidgets('placeholder keeps the persisted preview height',
      (WidgetTester tester) async {
    platform.javaScriptResultHandler = (js) =>
        js.contains('document.readyState') ? '"complete:true"' : '"success"';
    final coordinator = ArtifactWebViewLeaseCoordinator(maxMounted: 1);
    final recorder = EventRecordingSessionRecorder();
    final controller = ScrollController();
    addTearDown(controller.dispose);

    await tester.pumpWidget(
      buildArtifactList(
        controller: controller,
        coordinator: coordinator,
        recorder: recorder,
      ),
    );
    await tester.pumpAndSettle();

    await scrollBy(tester, 6400);
    final placeholderFinder = find.byKey(
      artifactPreviewLeasePlaceholderKey,
      skipOffstage: false,
    );
    expect(placeholderFinder, findsOneWidget);
    final placeholder = tester.widget<Container>(placeholderFinder.first);
    // Both build branches size themselves from the same `_previewHeight`
    // (260 by default here, since no height message ever arrived), so the
    // row extent cannot shift when the webview is swapped for the shell.
    expect(placeholder.constraints, isNotNull);
    expect(placeholder.constraints!.maxHeight, 260);
  });
}

class EventRecordingSessionRecorder extends ArtifactRenderSessionRecorder {
  EventRecordingSessionRecorder()
      : super(traceEmitter: (_, __, {level = LogLevel.info, data}) {});

  final List<({String artifactId, String event, Map<String, dynamic> data})>
      events = [];

  @override
  void recordSurfaceLifecycle({
    required String sessionId,
    required String event,
    required DateTime timestamp,
    Map<String, dynamic> data = const <String, dynamic>{},
  }) {
    events.add((
      artifactId: '${data['artifactId']}',
      event: event,
      data: Map<String, dynamic>.from(data),
    ));
    super.recordSurfaceLifecycle(
      sessionId: sessionId,
      event: event,
      timestamp: timestamp,
      data: data,
    );
  }

  List<String> eventsFor(String artifactId) => events
      .where((e) => e.artifactId == artifactId)
      .map((e) => e.event)
      .toList(growable: false);

  List<String> leaseStatesFor(String artifactId) => events
      .where(
          (e) => e.artifactId == artifactId && e.event == 'lease_state_changed')
      .map((e) => '${e.data['leaseState']}')
      .toList(growable: false);
}

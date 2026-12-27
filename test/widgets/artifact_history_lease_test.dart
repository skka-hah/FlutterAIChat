import 'package:ai_chat/services/artifact/artifact_webview_lease_coordinator.dart';
import 'package:ai_chat/widgets/chat_blocks/artifact_preview_surface.dart';
import 'package:ai_chat/widgets/chat_timeline/artifact_keep_alive.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:webview_flutter/webview_flutter.dart' show WebViewWidget;
import 'package:webview_flutter_platform_interface/webview_flutter_platform_interface.dart';

import '../helpers/fake_webview_platform.dart';

void main() {
  testWidgets(
      'a cached artifact moved by paging can be sampled and shown again',
      (tester) async {
    WebViewPlatform.instance = FakeWebViewPlatform()
      ..javaScriptResultHandler = (js) =>
          js.contains('document.readyState') ? '"complete:true"' : '"success"';
    final scroll = ScrollController();
    addTearDown(scroll.dispose);
    final leases = ArtifactWebViewLeaseCoordinator(maxMounted: 1);

    Widget document(String id) => ArtifactKeepAlive(
          key: ValueKey(id),
          child: ArtifactPreviewSurface(
            artifactId: id,
            sourcePath: 'inline://$id',
            source: '<div>$id</div>',
            leaseCoordinator: leases,
          ),
        );
    Widget history({bool prepend = false}) => MaterialApp(
          home: Scaffold(
            body: ListView(
              controller: scroll,
              cacheExtent: 0,
              children: [
                if (prepend) const SizedBox(height: 120),
                document('first'),
                for (var i = 0; i < 5; i++)
                  SizedBox(key: ValueKey(i), height: 300),
                document('last'),
              ],
            ),
          ),
        );

    await tester.pumpWidget(history());
    await tester.pumpAndSettle();
    scroll.jumpTo(1400);
    await tester.pumpAndSettle();
    final last = tester.state(find.byType(ArtifactPreviewSurface))
        as ArtifactWebViewLeaseClient;
    expect(last.sampleVisibility().distanceToViewportPx, 0);

    scroll.jumpTo(0);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('first')), findsOneWidget);
    // Prepending history moves the cached last row to a previously unused
    // slot. Its layout offset stays null until the sliver visits it again.
    await tester.pumpWidget(history(prepend: true));
    expect(last.sampleVisibility().attached, isFalse);

    scroll.jumpTo(1520);
    await tester.pumpAndSettle();
    await tester.pump(artifactLeaseReattachProbeDelay);
    expect(last.sampleVisibility().distanceToViewportPx, 0);
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('last')),
        matching: find.byType(WebViewWidget),
      ),
      findsOneWidget,
    );
  }, variant: TargetPlatformVariant.mobile());
}

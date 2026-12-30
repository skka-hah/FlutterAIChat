import 'package:ai_chat/theme/app_theme.dart';
import 'package:ai_chat/widgets/assistant_avatar.dart';
import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter_test/flutter_test.dart';

void main() {
  Future<void> pumpAvatar(WidgetTester tester, {bool reducedMotion = false}) =>
      tester.pumpWidget(MaterialApp(
        theme: AppTheme.light(),
        home: Scaffold(
            body: Center(
                child: MediaQuery(
          data: MediaQueryData(disableAnimations: reducedMotion),
          child: const AssistantAvatarButton(size: 46),
        ))),
      ));

  double transform(WidgetTester tester, String motion, int index) => tester
      .widget<Transform>(find.byKey(ValueKey('assistant-avatar-$motion')))
      .transform
      .storage[index];

  testWidgets('assistant taps cycle a peek, wiggle and hop without stacking',
      (tester) async {
    final sameArtwork = await tester.runAsync(() async {
      final head = await rootBundle.load(AssistantAvatar.assetPath);
      final greeting = await rootBundle.load(AssistantAvatar.greetingAssetPath);
      return listEquals(
        head.buffer.asUint8List(head.offsetInBytes, head.lengthInBytes),
        greeting.buffer
            .asUint8List(greeting.offsetInBytes, greeting.lengthInBytes),
      );
    });
    expect(sameArtwork, isFalse);
    await pumpAvatar(tester);
    final avatar = find.bySemanticsLabel('和个人助手打招呼');
    final greeting = find.byKey(const ValueKey('assistant-avatar-greeting'));
    expect(tester.getSize(avatar).shortestSide, greaterThanOrEqualTo(44));
    final restingBounds = tester.getRect(avatar);
    expect(greeting, findsNothing);

    await tester.tap(avatar);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    expect(tester.widget<Opacity>(greeting).opacity, greaterThan(.9));
    final image = tester.widget<Image>(
      find.descendant(of: greeting, matching: find.byType(Image)),
    );
    expect((image.image as AssetImage).assetName,
        AssistantAvatar.greetingAssetPath);
    expect(greeting.hitTestable(), findsNothing);
    expect(tester.getRect(avatar), restingBounds);
    await tester.tap(avatar);
    await tester.pumpAndSettle();
    expect(greeting, findsNothing);
    expect(tester.getRect(avatar), restingBounds);

    await tester.tap(avatar);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 110));
    expect(transform(tester, 'translation', 13), closeTo(0, .001));
    expect(transform(tester, 'rotation', 1).abs(), greaterThan(.02));
    await tester.pumpAndSettle();

    await tester.tap(avatar);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 70));
    expect(transform(tester, 'scale', 0), greaterThan(1.05));
    await tester.pump(const Duration(milliseconds: 230));
    expect(transform(tester, 'translation', 13), lessThan(-6));
    await tester.pumpAndSettle();
    expect(transform(tester, 'translation', 13), closeTo(0, .001));
    expect(transform(tester, 'scale', 0), closeTo(1, .001));
  });

  testWidgets('reduced motion retains the still assistant avatar',
      (tester) async {
    await pumpAvatar(tester, reducedMotion: true);
    await tester.tap(find.bySemanticsLabel('和个人助手打招呼'));
    await tester.pump(const Duration(milliseconds: 110));
    expect(transform(tester, 'translation', 13), 0);
    expect(transform(tester, 'rotation', 1), 0);
    expect(transform(tester, 'scale', 0), 1);
  });
}

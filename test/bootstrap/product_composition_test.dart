import 'dart:async';
import 'dart:convert';

import 'package:ai_chat/bootstrap/app_bootstrap_scope.dart';
import 'package:ai_chat/bootstrap/product_composition.dart';
import 'package:ai_chat/labs/dsh/dsh_connection_providers.dart';
import 'package:ai_chat/labs/labs_product.dart';
import 'package:ai_chat/models/chat_group.dart';
import 'package:ai_chat/providers/chat_providers.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  for (final labs in [false, true]) {
    testWidgets(
        'bootstrap shares product with first frame and runtime (labs=$labs)',
        (tester) async {
      late ProviderContainer ui;
      late ProviderContainer runtime;
      await tester.pumpWidget(AppBootstrapScope<bool>(
        overrides: labs ? labsOverrides() : const [],
        initializeRuntime: (container) async {
          runtime = container;
          return true;
        },
        child: Builder(builder: (context) {
          ui = ProviderScope.containerOf(context, listen: false);
          expect(ui.read(isLabsProductProvider), labs);
          expect(ui.read(productSettingsProvider) != null, labs);
          return const SizedBox();
        }),
      ));
      await tester.pump();
      expect(runtime, same(ui));
      final registry = runtime.read(chatSessionBackendRegistryProvider);
      expect(registry.supports(dshBackendId), labs);
      expect(registry.lookup(dshBackendId), isNull);
      expect(
          registry.availability(ChatGroup(
              title: 'old',
              id: 4,
              backendId: dshBackendId,
              backendSessionId: 'opaque')),
          labs
              ? ChatBackendAvailability.disconnected
              : ChatBackendAvailability.unsupported);
      expect(runtime.read(defaultChatBackendIdProvider), localAgentBackendId);
      expect(registry.availability(ChatGroup(title: 'local')),
          ChatBackendAvailability.ready);
    });
  }

  test(
      'host verification, switching and disconnect update one registry and retire old sinks',
      () async {
    var verify = Completer<void>();
    final container = ProviderContainer(overrides: [
      ...labsOverrides(),
      dshConnectionVerificationProvider.overrideWith((ref) {
        ref.watch(dshDebugConnectionProvider);
        return verify.future;
      }),
    ]);
    addTearDown(container.dispose);
    final group = ChatGroup(
        title: 'test',
        id: 42,
        backendId: dshBackendId,
        backendSessionId: jsonEncode(['https://one.test', 's']));
    container.read(groupsProvider.notifier).addGroup(group);
    container.read(currentGroupProvider.notifier).state = group;
    final registry = container.read(chatSessionBackendRegistryProvider);
    final listener =
        container.listen(sessionAvailabilityProvider(group), (_, __) {});
    final connection = container.read(dshDebugConnectionProvider.notifier);
    connection.replace(
        DshDebugConnection.fromLaunchUrl('https://one.test/?token=test'));
    expect(listener.read(), ChatBackendAvailability.disconnected);
    verify.complete();
    await container.read(dshConnectionVerificationProvider.future);
    expect(listener.read(), ChatBackendAvailability.ready);
    expect(container.read(chatBackendCapabilitiesProvider).canConfirmTools,
        isTrue);
    expect(registry.availability(group.copyWith(backendSessionId: 'bad')),
        ChatBackendAvailability.invalid);
    final oldSink = container.read(
        chatBackendPresentationSinkProvider(chatBackendSessionFor(group)));
    container.read(dshDefaultForNewChatsProvider.notifier).state = true;
    expect(container.read(defaultChatBackendIdProvider), dshBackendId);
    verify = Completer<void>();
    container.invalidate(dshConnectionVerificationProvider);
    expect(listener.read(), ChatBackendAvailability.disconnected);
    expect(container.read(defaultChatBackendIdProvider), localAgentBackendId);
    verify.complete();
    await container.read(dshConnectionVerificationProvider.future);
    expect(listener.read(), ChatBackendAvailability.ready);
    connection.replace(
        DshDebugConnection.fromLaunchUrl('https://two.test/?token=test'));
    await container.read(dshConnectionVerificationProvider.future);
    expect(container.read(chatSessionBackendRegistryProvider), same(registry));
    expect(registry.hostIdentity(dshBackendId), 'https://two.test');
    expect(listener.read(), ChatBackendAvailability.disconnected);
    expect(container.read(chatBackendCapabilitiesProvider).canConfirmTools,
        isFalse);
    oldSink.setExecutionState(ChatBackendExecutionState.streaming);
    expect(container.read(chatSendStateForGroupProvider(42)).isGenerating,
        isFalse);
    expect(container.read(defaultChatBackendIdProvider), localAgentBackendId);
    connection.replace(null);
    expect(registry.lookup(dshBackendId), isNull);
  });
}

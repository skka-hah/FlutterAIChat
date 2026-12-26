import 'package:ai_chat/models/chat_turn.dart';
import 'package:ai_chat/providers/task_notifications.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('test/task_notifications');
  late SharedPreferences preferences;
  late TaskNotifications notifications;
  late List<MethodCall> calls;
  var authorized = true;
  int? pending;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    preferences = await SharedPreferences.getInstance();
    notifications = TaskNotifications(preferences, channel: channel);
    calls = [];
    authorized = true;
    pending = null;
    binding.defaultBinaryMessenger.setMockMethodCallHandler(channel,
        (call) async {
      calls.add(call);
      if (call.method == 'authorize') return authorized;
      if (call.method == 'takeOpen') {
        final id = pending;
        pending = null;
        return id;
      }
      return null;
    });
    addTearDown(() {
      notifications.dispose();
      binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, null);
    });
  });

  Future<void> report(ChatTurnStatus status,
          {AppLifecycleState state = AppLifecycleState.paused}) =>
      notifications.report(8, status, lifecycle: state);

  test('defaults off, denial does not enable, and foreground stays quiet',
      () async {
    await report(ChatTurnStatus.completed);
    expect(calls, isEmpty);
    authorized = false;
    expect(await notifications.enable(true), isFalse);
    await report(ChatTurnStatus.completed);
    expect(calls.map((call) => call.method), ['authorize']);
    authorized = true;
    expect(await notifications.enable(true), isTrue);
    await report(ChatTurnStatus.completed, state: AppLifecycleState.resumed);
    await report(ChatTurnStatus.awaitingToolConfirmation,
        state: AppLifecycleState.inactive);
    await report(ChatTurnStatus.cancelled);
    await report(ChatTurnStatus.failed);
    expect(calls.where((call) => call.method == 'show'), isEmpty);
  });

  test('only opaque session and checkpoint metadata cross the channel',
      () async {
    expect(await notifications.enable(true), isTrue);
    notifications.dispose();
    notifications = TaskNotifications(preferences, channel: channel);
    await report(ChatTurnStatus.completed);
    await report(ChatTurnStatus.awaitingUserInteraction,
        state: AppLifecycleState.hidden);
    await report(ChatTurnStatus.awaitingToolConfirmation);
    expect(
        calls
            .where((call) => call.method == 'show')
            .map((call) => call.arguments),
        [
          {'groupId': 8, 'kind': 'completed'},
          {'groupId': 8, 'kind': 'question'},
          {'groupId': 8, 'kind': 'confirmation'},
        ]);
    expect(await notifications.enable(false), isTrue);
    await report(ChatTurnStatus.completed);
    expect(calls.last.method, 'clear');
  });

  test('a tap after cold start is delivered once and only while opted in',
      () async {
    final opened = <int>[];
    await notifications.enable(true);
    pending = 3;
    await notifications.listenForTaps((id) async => opened.add(id));
    await notifications.listenForTaps((id) async => opened.add(id));
    expect(opened, [3]);
    await notifications.enable(false);
    pending = 8;
    await notifications.listenForTaps((id) async => opened.add(id));
    expect(opened, [3]);
  });
}

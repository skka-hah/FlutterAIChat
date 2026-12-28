import 'package:ai_chat/labs/dsh/dsh_connection_providers.dart';
import 'package:ai_chat/labs/dsh/gateway_transport.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('ai_chat/dsh_android_host');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  test('remote plaintext credentials are rejected by parsing and transport',
      () {
    expect(
        () => DshDebugConnection.fromLaunchUrl(
            'http://remote.example/?token=test'),
        throwsFormatException);
    expect(
        () => DshGatewayTransport(
            origin: Uri.parse('http://remote.example'), token: 'test'),
        throwsArgumentError);
    expect(
        DshDebugConnection.fromLaunchUrl('http://127.0.0.1:1234/?token=test')
            .origin
            .host,
        '127.0.0.1');
    expect(
        DshDebugConnection.fromLaunchUrl('https://remote.example/?token=test')
            .origin
            .scheme,
        'https');
  });

  test('migrates credentials only after secure storage succeeds', () async {
    SharedPreferences.setMockInitialValues({'dsh.api_key': 'legacy'});
    final preferences = await SharedPreferences.getInstance();
    final repository = DshSettingsRepository(preferences);
    String secure = '';
    bool fail = true;
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'readCredential') return secure;
      if (fail) throw PlatformException(code: 'credential_failed');
      secure = call.arguments as String;
      return null;
    });
    await expectLater(
        repository.getDshApiKey(), throwsA(isA<PlatformException>()));
    expect(preferences.getString('dsh.api_key'), 'legacy');
    fail = false;
    expect(await repository.getDshApiKey(), 'legacy');
    expect(secure, 'legacy');
    expect(preferences.containsKey('dsh.api_key'), isFalse);
    await repository.setDshApiKey(' replacement ');
    expect(secure, 'replacement');
    await repository.setDshApiKey('');
    expect(secure, isEmpty);
  });

  test('only the current host run can invalidate its connection', () async {
    messenger.setMockMethodCallHandler(
        channel,
        (call) async => {
              'launchUrl': 'http://127.0.0.1:1234/?token=test',
              'hostId': 'host',
              'runId': 'current-run',
            });
    final scope = ProviderContainer();
    addTearDown(scope.dispose);
    final controller = scope.read(dshDebugConnectionProvider.notifier);
    final connection = await startAndroidDshHost('');
    controller.replace(connection);
    Future<void> exit(String runId) async {
      await messenger.handlePlatformMessage(
          channel.name,
          const StandardMethodCodec()
              .encodeMethodCall(MethodCall('hostExited', runId)),
          (_) {});
    }

    await exit('old-run');
    expect(scope.read(dshDebugConnectionProvider), same(connection));
    await exit('current-run');
    expect(scope.read(dshDebugConnectionProvider), isNull);
    expect(scope.read(dshHostExitedProvider), isTrue);
    controller.replace(connection);
    expect(scope.read(dshDebugConnectionProvider), isNull);
  });
}

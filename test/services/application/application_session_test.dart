import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:ai_chat/models/artifact/application_display.dart';
import 'package:ai_chat/models/chat_message.dart';
import 'package:ai_chat/models/response/message_content_type.dart';
import 'package:ai_chat/models/tool/tool_result.dart';
import 'package:ai_chat/services/application/application_document.dart';
import 'package:ai_chat/services/application/application_session.dart';
import 'package:ai_chat/services/application/application_store.dart';
import 'package:ai_chat/services/application/capabilities.dart';
import 'package:ai_chat/services/artifact/artifact_host_style_builder.dart';
import 'package:ai_chat/services/artifact/artifact_turn_resolver.dart';
import 'package:ai_chat/services/file_tools/file_tool_root_service.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:html/parser.dart';

void main() {
  late Directory temp;
  late ApplicationStore store;
  late ApplicationSession session;
  const instance = '0123456789abcdef0123456789abcdef';
  var next = 0;
  var active = true;
  final denied = <String>{};
  final prompts = <String>[];
  final previews = <String>[];
  final actions = <String>[];
  final status = <String>[];
  final errors = <ApplicationRuntimeError>[];
  Future<bool> Function()? onPrompt;
  Future<Object?> Function()? onDevice;

  ApplicationSession open({
    int group = 1,
    String id = instance,
    Set<String>? modules,
    ApplicationStore? customStore,
  }) =>
      ApplicationSession(
        groupId: group,
        instanceId: id,
        modules: modules ?? ApplicationCapabilities.modules,
        store: customStore ?? store,
        active: () => active,
        blocked: () async => denied,
        confirm: (method, args) async {
          prompts.add(method);
          if (args['text'] case final String text) previews.add(text);
          return onPrompt == null ? true : await onPrompt!();
        },
        perform: (method, args) async {
          actions.add(method);
          return onDevice == null ? args : await onDevice!();
        },
        onStatus: status.add,
        onError: errors.add,
      );

  String rpc(String method, List<Object?> args) => jsonEncode({
        'session': session.token,
        'request': {'id': ++next, 'method': method, 'args': args}
      });

  Future<Object?> call(String method, [List<Object?> args = const []]) async {
    final response = await session.receive(rpc(method, args));
    expect(response, isNotNull);
    return response!['error'] ?? response['result'];
  }

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('app-store-');
    store = ApplicationStore.forHost(
        FileToolRootService(rootDirectory: Directory('${temp.path}/agent')));
    active = true;
    denied.clear();
    actions.clear();
    prompts.clear();
    previews.clear();
    status.clear();
    errors.clear();
    onPrompt = null;
    onDevice = null;
    session = open();
  });
  tearDown(() async {
    session.dispose();
    await temp.delete(recursive: true);
  });

  test('a host reset clears only saved values of the confirmed instance',
      () async {
    const other = 'fedcba9876543210fedcba9876543210';
    Future<Object?> value(int group, String id) => store
        .invoke(group, id, 'storage.get', {'key': 'note'}, active: () => true);
    for (final (group, id) in [(1, instance), (1, other), (2, instance)]) {
      await store.invoke(
          group, id, 'storage.set', {'key': 'note', 'value': 'saved'},
          active: () => true);
    }
    await store.saveBuild(1, instance, 'runtime', 'source', 'compiled',
        active: () => true);
    await expectLater(store.clearValues(1, instance, active: () => false),
        throwsA(isA<PlatformException>()));
    await expectLater(store.clearValues(1, '../bad', active: () => true),
        throwsArgumentError);
    expect(await value(1, instance), 'saved');
    expect(await call('storage.clear'), 'denied');
    expect(await value(1, instance), 'saved');
    await store.clearValues(1, instance, active: () => true);
    await store.clearValues(1, instance, active: () => true);
    expect(await value(1, instance), isNull);
    expect(await value(1, other), 'saved');
    expect(await value(2, instance), 'saved');
    expect(await store.readBuild(1, instance, 'runtime', 'source'), 'compiled');
  });

  test('concurrent edits, new loads, instances, and conversation deletion',
      () async {
    await Future.wait([
      call('storage.set', [
        '../../key',
        {'name': '周日'}
      ]),
      call('storage.set', [
        'beta',
        [1, 2]
      ]),
    ]);
    final first = session;
    session = open();
    expect(first.token, isNot(session.token));
    expect(await call('storage.get', ['../../key']), {'name': '周日'});
    expect(await call('storage.get', ['beta']), [1, 2]);
    expect(await call('storage.remove', ['beta']), isNull);
    expect(await call('storage.get', ['beta']), isNull);
    session = open(id: 'a' * 32);
    expect(await call('storage.get', ['../../key']), isNull);
    session = open(group: 2);
    expect(await call('storage.get', ['../../key']), isNull);
    await call('storage.set', ['beta', 3]);
    await store.removeGroup(1);
    expect(await call('storage.get', ['beta']), 3);
    session = open();
    expect(await call('storage.get', ['../../key']), isNull);
    expect(await Directory('${temp.path}/agent').exists(), isFalse);
  });

  test('quota counts UTF-8 bytes and unsuccessful writes leave state intact',
      () async {
    expect(ApplicationStore.defaultMaxBytes, 4 * 1024 * 1024);
    expect(ApplicationStore.maxBytes, 4 * 1024 * 1024);
    // Default 4 MiB store comfortably holds > 256 KiB saves.
    final medium = '字' * 100000;
    expect(await call('storage.set', ['save', medium]), isNull);
    expect(await call('storage.get', ['save']), medium);

    // Custom small quota deterministically tests UTF-8 byte enforcement.
    final limitedStore = ApplicationStore(
      Directory('${temp.path}/limited-data'),
      maxBytes: 1024,
    );
    session = open(customStore: limitedStore);
    await call('storage.set', ['draft', 'initial']);
    expect(await call('storage.set', ['draft', '字' * 400]), 'quota_exceeded');
    expect(await call('storage.get', ['draft']), 'initial');
    expect(await call('storage.set', ['', 1]), 'invalid_argument');
    session = open(id: '../bad', customStore: limitedStore);
    expect(await call('storage.set', ['x', 1]), 'invalid_argument');
  });

  test(
      'foreign envelopes, stale callbacks, and replayed requests have no effect',
      () async {
    expect(await session.receive('not JSON'), isNull);
    final prior = rpc('storage.set', ['x', 1]);
    session = open();
    expect(await session.receive(prior), isNull);
    expect(await call('storage.get', ['x']), isNull);
    final msg = rpc('chat.attach', [
      {'text': 'hello'}
    ]);
    session.userGesture();
    expect((await session.receive(msg))!['result'], {'text': 'hello'});
    expect(await session.receive(msg), isNull);
    expect(actions, ['chat.attach']);
    session.dispose();
    expect(await session.receive(rpc('photo.capture', [])), isNull);
    expect(prompts, ['chat.attach']);
  });

  test('only declared, active operations with valid arguments are dispatched',
      () async {
    session = open(modules: {'chat', 'share'});
    expect(await call('photo.pick'), 'denied');
    expect(
        await call('chat.attach', [
          {'text': 'ok', 'groupId': 29}
        ]),
        'invalid_argument');
    expect(
        await call('chat.attach', [
          {'text': 'x' * 24001}
        ]),
        'invalid_argument');
    expect(await call('share.text', [' ']), 'invalid_argument');
    expect(
        await call('chat.attach', [
          {'text': 'invisible'}
        ]),
        'denied');
    expect(await call('Write', ['file']), 'denied');
    expect(await call('haptics.tap'), isNull);
    expect(actions, isEmpty);
    session.userGesture();
    await call('haptics.tap');
    await call('haptics.tap');
    expect(actions, ['haptics.tap']);
    denied.add('share_result');
    expect(await call('share.text', ['hi']), 'denied');
    denied.add('create_application');
    expect(await call('storage.get', ['a']), 'denied');
    active = false;
    expect(
        await call('chat.attach', [
          {'text': 'hi'}
        ]),
        'unavailable');
    expect(prompts, isEmpty);
  });

  test('copy requires its own grant, a fresh gesture and confirmed exact text',
      () async {
    const method = 'clipboard.writeText';
    const text = '  First line\n第二行\n';
    session = open(modules: {'share'});
    session.userGesture();
    expect(await call(method, [text]), 'denied');
    session = open(modules: {'clipboard'});
    denied.add('share_result');
    expect(await call(method, [text]), 'denied');
    expect(await call('clipboard.readText'), 'denied');
    for (final args in [
      [],
      [null],
      ['  '],
      ['x' * 24001],
      [text, 'extra'],
    ]) {
      expect(await call(method, args), 'invalid_argument');
    }
    expect(prompts, isEmpty);
    expect(actions, isEmpty);
    session.userGesture();
    onPrompt = () async => false;
    expect(await call(method, [text]), isNull);
    expect(await call(method, [text]), 'denied');
    expect(actions, isEmpty);
    session.userGesture();
    onPrompt = () async => true;
    expect(await call(method, [text]), {'text': text});
    expect(await call(method, [text]), 'denied');
    expect(previews, [text, text]);
    expect(prompts, [method, method]);
    expect(actions, [method]);
  });

  test('copy rechecks ownership and policy before writing after confirmation',
      () async {
    const method = 'clipboard.writeText';
    onPrompt = () async {
      denied.add('create_application__guideline');
      return true;
    };
    session.userGesture();
    expect(await call(method, ['草稿']), 'denied');
    denied.clear();
    onPrompt = () async {
      active = false;
      return true;
    };
    session.userGesture();
    expect(await call(method, ['草稿']), 'denied');
    expect(prompts, [method, method]);
    expect(actions, isEmpty);
  });

  test('saved and forged module names never extend the native HTML SDK',
      () async {
    const supported = {
      'storage',
      'photo',
      'ocr',
      'scan',
      'haptics',
      'clipboard',
      'share',
      'chat',
    };
    expect(ApplicationCapabilities.available({}), supported);
    const extra = {'shell', 'host', 'device', 'dsh'};
    final saved = ArtifactTurnResolver.savedApplication(
      groupId: 1,
      turnId: 't1',
      message: ChatMessage(
        role: MessageRole.assistant,
        text: '已创建笔记',
        contentType: MessageContentType.toolResult,
      ),
      result: const ToolResult(
        toolName: 'create_application',
        status: ToolExecutionStatus.success,
        data: {
          'instanceId': instance,
          'artifactId': 'notes',
          'sourcePath': '/workspaces/.default/artifacts/notes.html',
          'title': '笔记',
          'type': 'html',
          'uses': ['chat', ...extra, 5],
        },
      ),
    );
    expect(saved?.uses, ['chat']);
    final declared = {'chat', ...extra};
    session = open(modules: declared);
    declared.add('photo');
    expect(session.modules, {'chat'});
    final forged = {...supported, ...extra};
    expect(ApplicationCapabilities.enabled(forged, {}), supported);
    expect(
        ApplicationCapabilities.methods(forged),
        unorderedEquals([
          'storage.get',
          'storage.set',
          'storage.remove',
          'photo.capture',
          'photo.pick',
          'ocr.read',
          'scan.code',
          'haptics.tap',
          'haptics.impact',
          'haptics.selection',
          'haptics.notification',
          'clipboard.writeText',
          'share.text',
          'chat.attach',
        ]));
    final document = buildApplicationDocument(
        source: '<p>笔记</p>',
        session: session.token,
        modules: forged,
        theme: {},
        reducedMotion: true);
    final sdk = parse(document).querySelector('iframe')!.attributes['srcdoc']!;
    expect(
        sdk,
        contains(
            'const modules = new Set(${jsonEncode(supported.toList())});'));
    for (final method in [
      'shell.run',
      'host.invokeMethod',
      'device.tap',
      'dsh.start',
      'chat.send',
      'photo.pick',
      'launchHostIntent',
    ]) {
      session.userGesture();
      expect(await call(method), 'denied', reason: method);
    }
    expect(prompts, isEmpty);
    expect(actions, isEmpty);
  });

  test('a policy change during a native operation withholds the late result',
      () async {
    onDevice = () async {
      denied.add('create_application');
      return 'private result';
    };
    session.userGesture();
    expect(await call('scan.code'), 'denied');
    expect(await call('scan.code'), 'denied');
    expect(prompts, ['scan.code']);
    expect(actions, ['scan.code']);
  });

  test(
      'foreground, confirmation, cancellation, policy changes and one use per gesture',
      () async {
    onPrompt = () async => false;
    session.userGesture();
    expect(await call('photo.capture'), isNull);
    expect(await call('photo.pick'), 'denied');
    onPrompt = () async {
      denied.add('share_result');
      return true;
    };
    session.userGesture();
    expect(await call('share.text', ['ok']), 'denied');
    onPrompt = () async {
      active = false;
      return true;
    };
    session.userGesture();
    expect(
        await call('scan.code', [
          {'source': 'gallery'}
        ]),
        'denied');
    expect(prompts, ['photo.capture', 'share.text', 'scan.code']);
    expect(actions, isEmpty);
  });

  test('a single gesture can give feedback and confirm exactly one action',
      () async {
    final feedback = Completer<Object?>();
    final entered = Completer<void>();
    onDevice = () {
      entered.complete();
      return feedback.future;
    };
    session.userGesture();
    final tap = call('haptics.tap');
    await entered.future;
    onDevice = () async => 'selection';
    expect(await call('photo.pick'), 'selection');
    expect(await call('share.text', ['next']), 'denied');
    expect(prompts, ['photo.pick']);
    expect(actions, ['haptics.tap', 'photo.pick']);
    feedback.complete(null);
    expect(await tap, isNull);
  });

  test('one native request at a time and no late values or platform messages',
      () async {
    final result = Completer<Object?>();
    final entered = Completer<void>();
    onDevice = () {
      entered.complete();
      return result.future;
    };
    session.userGesture();
    final response = call('photo.pick');
    await entered.future;
    expect(await call('photo.capture'), 'busy');
    active = false;
    result.complete('private-data');
    expect(await response, 'unavailable');
    active = true;
    onDevice = () async =>
        throw PlatformException(code: 'private', message: 'internal');
    expect(await call('ocr.read', ['imageRef']), 'failed');
    expect(prompts, ['photo.pick']);
    onDevice = () async => throw PlatformException(code: 'not_found');
    expect(await call('ocr.read', ['imageRef']), 'not_found');
  });

  test(
      'opaque HTML fragment, independent theme, SDK module set and channel boundary',
      () {
    final html = buildApplicationDocument(
        source: '<p title="a &amp; b">书摘</p><script>void 0</script>',
        session: session.token,
        modules: {'storage', 'chat'},
        theme: {'--ink': '#333'},
        reducedMotion: true);
    final frame = parse(html).querySelector('iframe')!;
    expect(frame.attributes['sandbox'], 'allow-scripts');
    expect(frame.attributes['allow'], contains("clipboard-read 'none'"));
    expect(frame.attributes['allow'], contains("clipboard-write 'none'"));
    final source = frame.attributes['srcdoc']!;
    expect(source, isNot(contains(session.token)));
    expect(source, contains("connect-src 'none'"));
    expect(source, contains('--ink: #333'));
    expect(source, contains('chat.attach'));
    expect(source, isNot(contains('clipboard.writeText')));
    expect(source, isNot(contains('share.text')));
    expect(source, contains('worker-src blob:'));
    expect(source, contains('--app-safe-top: 0px'));
    expect(source, contains('window.__artifactLucideReact'));
    expect(source, contains(ArtifactHostStyleBuilder.applicationStyle));
    expect(
        source, contains(ArtifactHostStyleBuilder.applicationUtilityClasses));
    expect(parse(source).querySelector('#artifact-root p')!.attributes['title'],
        'a & b');
  });

  test('structured runtime errors are sanitized, bounded and forwarded',
      () async {
    final hostUri = ['fi', 'le:///Us', 'ers/alice/app.js'].join();
    final hostPath = ['', 'private', 'var', 'mobile', 'secret.js'].join('/');
    final wireError = jsonEncode({
      'session': session.token,
      'request': {
        'event': 'error',
        'kind': 'error',
        'message': 'ReferenceError at $hostUri and $hostPath',
        'line': 14,
        'column': 7,
      },
    });
    expect(await session.receive(wireError), isNull);
    expect(status, ['error']);
    expect(errors, hasLength(1));
    final first = errors.single;
    expect(first.kind, 'error');
    expect(first.line, 14);
    expect(first.column, 7);
    expect(first.message, isNot(contains('alice/app.js')));
    expect(first.message, isNot(contains('mobile/secret.js')));
    expect(first.message, contains('<sandbox>'));
    expect(first.formatForUser(), endsWith(' (L14:7)'));
    expect(
      first.formatForAssistant(
          title: '俄罗斯方块', sourcePath: '/workspaces/w/artifacts/t.app.jsx'),
      contains('第 14 行第 7 列'),
    );

    final rejection = jsonEncode({
      'session': session.token,
      'request': {
        'event': 'error',
        'kind': 'unhandledrejection',
        'message': 'x' * 500,
        'line': 0,
        'column': -1,
      },
    });
    expect(await session.receive(rejection), isNull);
    expect(errors, hasLength(2));
    expect(errors.last.kind, 'unhandledrejection');
    expect(errors.last.line, isNull);
    expect(errors.last.column, isNull);
    expect(
      errors.last.message.length,
      lessThanOrEqualTo(ApplicationRuntimeError.maxMessageLength),
    );
  });

  test('rich haptics validate arguments, require gestures and throttle',
      () async {
    expect(await call('haptics.impact', ['ultra']), 'invalid_argument');
    expect(
        await call('haptics.impact', ['light', 'extra']), 'invalid_argument');
    expect(await call('haptics.selection', ['x']), 'invalid_argument');
    expect(await call('haptics.notification', []), 'invalid_argument');
    expect(await call('haptics.notification', ['info']), 'invalid_argument');

    // Without a gesture, valid haptics no-op silently without calling perform.
    expect(await call('haptics.impact', ['medium']), isNull);
    expect(await call('haptics.selection'), isNull);
    expect(await call('haptics.notification', ['success']), isNull);
    expect(actions, isEmpty);

    // Default impact style is 'light' and immediate duplicate is throttled.
    session.userGesture();
    expect(await call('haptics.impact'), {'style': 'light'});
    expect(await call('haptics.impact', ['heavy']), isNull);
    expect(actions, ['haptics.impact']);

    // Distinct sessions exercise selection and notification cleanly.
    session = open();
    session.userGesture();
    expect(await call('haptics.selection'), isEmpty);
    expect(actions.last, 'haptics.selection');

    session = open();
    session.userGesture();
    expect(
        await call('haptics.notification', ['warning']), {'type': 'warning'});
    expect(actions.last, 'haptics.notification');
  });

  test('immersive display mode, safeArea, blob workers and react+three', () {
    final html = buildApplicationDocument(
      source: '',
      session: session.token,
      modules: const {'storage'},
      theme: const {'--app-artifact-action': '#123456'},
      reducedMotion: false,
      react: (runtime: '/*react*/', script: '/*app*/'),
      three: '/*three*/',
      displayMode: ApplicationDisplayMode.immersive,
      safeArea: (top: 44, right: 0, bottom: 34.5, left: 0),
    );
    expect(html, contains('worker-src blob:'));
    expect(html, contains("connect-src 'none'"));
    expect(html, contains('__setArtifactVisibility'));
    final frame = parse(html).querySelector('iframe')!;
    final inner = frame.attributes['srcdoc']!;
    expect(inner, contains('worker-src blob:'));
    expect(inner, contains('viewport-fit=cover'));
    expect(inner, contains('--app-safe-top: 44px;'));
    expect(inner, contains('--app-safe-bottom: 34.5px;'));
    expect(inner, contains('--app-safe-left: 0px;'));
    expect(inner, contains('--app-capsule-width: 108px;'));
    expect(inner, contains('--app-capsule-height: 48px;'));
    expect(inner, contains(ArtifactHostStyleBuilder.immersiveApplicationStyle));
    expect(inner, isNot(contains(ArtifactHostStyleBuilder.applicationStyle)));
    expect(inner, contains(ArtifactHostStyleBuilder.applicationUtilityClasses));
    expect(inner, contains('MutationObserver(ready)'));
    // Three.js loads before React runtime and compiled app script.
    final threeIdx = inner.indexOf('<script>/*three*/</script>');
    final reactIdx = inner.indexOf('<script>/*react*/</script>');
    final appIdx = inner.indexOf('<script>/*app*/</script>');
    expect(threeIdx, greaterThan(0));
    expect(reactIdx, greaterThan(threeIdx));
    expect(appIdx, greaterThan(reactIdx));

    expect(
      () => buildApplicationDocument(
        source: '',
        session: session.token,
        modules: const {},
        theme: const {},
        reducedMotion: false,
        three: '</script><script>evil()</script>',
      ),
      throwsFormatException,
    );
  });
}

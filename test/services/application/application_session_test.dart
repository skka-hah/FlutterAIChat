import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:ai_chat/models/chat_message.dart';
import 'package:ai_chat/models/response/message_content_type.dart';
import 'package:ai_chat/models/tool/tool_result.dart';
import 'package:ai_chat/services/application/application_document.dart';
import 'package:ai_chat/services/application/application_session.dart';
import 'package:ai_chat/services/application/application_store.dart';
import 'package:ai_chat/services/application/capabilities.dart';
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
  Future<bool> Function()? onPrompt;
  Future<Object?> Function()? onDevice;

  ApplicationSession open(
          {int group = 1, String id = instance, Set<String>? modules}) =>
      ApplicationSession(
        groupId: group,
        instanceId: id,
        modules: modules ?? ApplicationCapabilities.modules,
        store: store,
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
    await call('storage.set', ['draft', 'initial']);
    expect(await call('storage.set', ['draft', '字' * 90000]), 'quota_exceeded');
    expect(await call('storage.get', ['draft']), 'initial');
    expect(await call('storage.set', ['', 1]), 'invalid_argument');
    session = open(id: '../bad');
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
    expect(parse(source).querySelector('#artifact-root p')!.attributes['title'],
        'a & b');
  });
}

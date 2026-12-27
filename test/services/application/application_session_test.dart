import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:ai_chat/services/application/application_document.dart';
import 'package:ai_chat/services/application/application_session.dart';
import 'package:ai_chat/services/application/application_store.dart';
import 'package:ai_chat/services/application/capabilities.dart';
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
    status.clear();
    onPrompt = null;
    onDevice = null;
    session = open();
  });
  tearDown(() async {
    session.dispose();
    await temp.delete(recursive: true);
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
    final source = frame.attributes['srcdoc']!;
    expect(source, isNot(contains(session.token)));
    expect(source, contains("connect-src 'none'"));
    expect(source, contains('--ink: #333'));
    expect(source, contains('chat.attach'));
    expect(source, isNot(contains('share.text')));
    expect(parse(source).querySelector('#artifact-root p')!.attributes['title'],
        'a & b');
  });
}

import 'dart:convert';
import 'dart:io';

import 'package:ai_chat/services/assistant_profile_store.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as path;

void main() {
  late Directory root;
  late AssistantProfileStore store;
  late File file;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('assistant-profile-test-');
    store = AssistantProfileStore(rootDirectoryProvider: () async => root);
    file =
        File(path.join(root.path, 'assistant', AssistantProfileStore.fileName));
  });

  tearDown(() => root.delete(recursive: true));

  test('roundtrips exact Markdown and an explicit empty profile from disk',
      () async {
    final defaults = await store.read();
    expect(defaults.text, isNotEmpty);
    expect(await file.exists(), false);

    const markdown = '\ufeff# 简洁 📝\r\n\r\n  保留空格  \r\n';
    final saved =
        await store.save(markdown, expectedRevision: defaults.revision);
    final reopened =
        AssistantProfileStore(rootDirectoryProvider: () async => root);
    final read = await reopened.read();
    expect(read.text, markdown);
    expect(read.revision, saved.revision);
    expect(await file.readAsBytes(), utf8.encode(markdown));

    final emptied = await reopened.save('', expectedRevision: saved.revision);
    expect(emptied.text, isEmpty);
    expect(emptied.revision, isNot(defaults.revision));
    expect(await file.length(), 0);
    expect((await store.read()).revision, emptied.revision);
    expect((await store.read()).text, isEmpty);
  });

  test('only one concurrent replacement of the same revision succeeds',
      () async {
    final revision = (await store.read()).revision;
    final other =
        AssistantProfileStore(rootDirectoryProvider: () async => root);
    final first = store.save('第一项', expectedRevision: revision);
    final second = other.save('第二项', expectedRevision: revision);

    await expectLater(second, throwsA(isA<AssistantProfileConflict>()));
    final committed = await first;
    expect((await other.read()).text, '第一项');
    expect((await other.read()).revision, committed.revision);
  });

  test('an earlier approval stays stale after text changes and changes back',
      () async {
    final original =
        await store.save('原稿', expectedRevision: (await store.read()).revision);
    final change = await store.save('改稿', expectedRevision: original.revision);
    final restored = await store.save('原稿', expectedRevision: change.revision);
    expect(restored.revision, isNot(original.revision));
    await expectLater(
      store.save('过期的修改', expectedRevision: original.revision),
      throwsA(isA<AssistantProfileConflict>()),
    );
    expect((await store.read()).text, original.text);
  });

  test('rechecks authorization immediately before replacing the file',
      () async {
    final original = await store.save('保留原稿',
        expectedRevision: (await store.read()).revision);
    var checks = 0;
    await expectLater(
      store.save('未获准的修改',
          expectedRevision: original.revision, canWrite: () => checks++ == 0),
      throwsA(isA<AssistantProfileOwnerUnavailable>()),
    );
    expect(checks, 2);
    expect((await store.read()).revision, original.revision);
    expect(await file.readAsString(), original.text);
    expect(await file.parent.list().toList(), hasLength(1));
  });

  test('rejects an oversized or invalid document before writing', () async {
    final revision = (await store.read()).revision;
    await expectLater(
      store.save('x' * (AssistantProfileStore.maxTextLength + 1),
          expectedRevision: revision),
      throwsArgumentError,
    );
    await expectLater(
      store.save(String.fromCharCode(0xd800), expectedRevision: revision),
      throwsArgumentError,
    );
    expect(await file.exists(), false);
  });

  test('does not follow a directory or profile symlink out of its folder',
      () async {
    final elsewhere = await Directory(path.join(root.path, 'other')).create();
    final unrelated =
        await File(path.join(elsewhere.path, AssistantProfileStore.fileName))
            .writeAsString('unrelated');
    final parentLink = await Link(file.parent.path).create(elsewhere.path);
    await expectLater(store.read(), throwsA(isA<FileSystemException>()));
    await parentLink.delete();
    final original = await store.read();
    await file.parent.create();
    await Link(file.path).create(unrelated.path);

    await expectLater(store.read(), throwsA(isA<FileSystemException>()));
    await expectLater(
      store.save('must stay private', expectedRevision: original.revision),
      throwsA(isA<FileSystemException>()),
    );
    expect(await unrelated.readAsString(), 'unrelated');
  });
}

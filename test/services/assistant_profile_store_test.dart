import 'dart:convert';
import 'dart:io';

import 'package:ai_chat/services/assistant_profile_store.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as path;
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  for (final web in [false, true]) {
    group(web ? 'Web AssistantProfileStore' : 'Native AssistantProfileStore',
        () {
      Directory? root;
      SharedPreferences? preferences;
      late AssistantProfileStore store;

      AssistantProfileStore reopen() => web
          ? AssistantProfileStore.preferences(preferences!)
          : AssistantProfileStore(rootDirectoryProvider: () async => root!);

      setUp(() async {
        if (web) {
          SharedPreferences.setMockInitialValues({});
          preferences = await SharedPreferences.getInstance();
          store = AssistantProfileStore.preferences(preferences!);
        } else {
          root =
              await Directory.systemTemp.createTemp('assistant-profile-test-');
          store =
              AssistantProfileStore(rootDirectoryProvider: () async => root!);
        }
      });

      tearDown(() async {
        if (root != null && await root!.exists()) {
          await root!.delete(recursive: true);
        }
      });

      test('roundtrips exact Markdown and an explicit empty profile', () async {
        final defaults = await store.read();
        expect(defaults.text, isNotEmpty);
        if (web) {
          expect(
            preferences!.getString(AssistantProfileStore.preferencesKey),
            isNull,
          );
        } else {
          final file = File(
              path.join(root!.path, 'assistant', AssistantProfileStore.fileName));
          expect(await file.exists(), false);
        }

        const markdown = '\ufeff# 简洁 📝\r\n\r\n  保留空格  \r\n';
        final saved =
            await store.save(markdown, expectedRevision: defaults.revision);
        final reopened = reopen();
        final read = await reopened.read();
        expect(read.text, markdown);
        expect(read.revision, saved.revision);
        if (!web) {
          final file = File(
              path.join(root!.path, 'assistant', AssistantProfileStore.fileName));
          expect(await file.readAsBytes(), utf8.encode(markdown));
        }

        final emptied =
            await reopened.save('', expectedRevision: saved.revision);
        expect(emptied.text, isEmpty);
        expect(emptied.revision, isNot(defaults.revision));
        expect((await store.read()).revision, emptied.revision);
        expect((await store.read()).text, isEmpty);
      });

      test('only one concurrent replacement of the same revision succeeds',
          () async {
        final revision = (await store.read()).revision;
        final other = reopen();
        final first = store.save('第一项', expectedRevision: revision);
        final second = other.save('第二项', expectedRevision: revision);

        await expectLater(second, throwsA(isA<AssistantProfileConflict>()));
        final committed = await first;
        expect((await other.read()).text, '第一项');
        expect((await other.read()).revision, committed.revision);
      });

      test('an earlier approval stays stale after text changes and changes back',
          () async {
        final original = await store.save('原稿',
            expectedRevision: (await store.read()).revision);
        final change =
            await store.save('改稿', expectedRevision: original.revision);
        final restored =
            await store.save('原稿', expectedRevision: change.revision);
        expect(restored.revision, isNot(original.revision));
        await expectLater(
          store.save('过期的修改', expectedRevision: original.revision),
          throwsA(isA<AssistantProfileConflict>()),
        );
        expect((await store.read()).text, original.text);
      });

      test('rechecks authorization immediately before replacing the profile',
          () async {
        final original = await store.save('保留原稿',
            expectedRevision: (await store.read()).revision);
        var checks = 0;
        await expectLater(
          store.save('未获准的修改',
              expectedRevision: original.revision,
              canWrite: () => checks++ == 0),
          throwsA(isA<AssistantProfileOwnerUnavailable>()),
        );
        expect(checks, 2);
        expect((await store.read()).revision, original.revision);
        expect((await store.read()).text, original.text);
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
        if (web) {
          expect(
            preferences!.getString(AssistantProfileStore.preferencesKey),
            isNull,
          );
        } else {
          final file = File(
              path.join(root!.path, 'assistant', AssistantProfileStore.fileName));
          expect(await file.exists(), false);
        }
      });
    });
  }

  test('does not follow a directory or profile symlink out of its folder',
      () async {
    final root =
        await Directory.systemTemp.createTemp('assistant-profile-symlink-');
    addTearDown(() => root.delete(recursive: true));
    final store = AssistantProfileStore(rootDirectoryProvider: () async => root);
    final file =
        File(path.join(root.path, 'assistant', AssistantProfileStore.fileName));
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

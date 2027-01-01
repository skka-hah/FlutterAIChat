import 'package:ai_chat/models/chat/chat_attachment.dart';
import 'package:ai_chat/models/chat_group.dart';
import 'package:ai_chat/providers/chat_collection_providers.dart';
import 'package:ai_chat/providers/chat_dependency_providers.dart';
import 'package:ai_chat/providers/composer_draft_providers.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  late ProviderContainer container;
  final group = ChatGroup(id: 1, title: 'A');
  final other = group.copyWith(id: 2, title: 'B');
  final photo = ChatAttachment.image(
    localId: '1',
    fileName: '1.png',
    mimeType: 'image/png',
    status: ChatAttachmentStatus.ready,
  );

  void select(ChatGroup value) =>
      container.read(currentGroupProvider.notifier).state = value;

  setUp(() {
    container = ProviderContainer();
    addTearDown(container.dispose);
  });

  test('text, selection, document and media follow the session ID', () {
    select(group);
    final text = container.read(textControllerProvider);
    text.value = const TextEditingValue(
        text: '草稿', selection: TextSelection.collapsed(offset: 1));
    container.read(composerDocumentControllerProvider)
      ..setPlainText('草稿')
      ..insertCommand('/plan');
    final photos = container.read(composerAttachmentsProvider.notifier);
    photos.state = [photo];
    select(other);
    expect(container.read(textControllerProvider).text, isEmpty);
    expect(container.read(composerDocumentControllerProvider).nodes, isEmpty);
    expect(container.read(composerAttachmentsProvider), isEmpty);
    container.read(textControllerProvider).text = '另一条';
    select(ChatGroup.fromMap(group.toMap()));
    expect(container.read(textControllerProvider), same(text));
    expect(text.selection.baseOffset, 1);
    expect(container.read(composerDocumentControllerProvider).exportPlainText(),
        '/plan 草稿');
    expect(container.read(composerAttachmentsProvider), [photo]);
    expect(container.read(composerAttachmentsProvider.notifier),
        isNot(same(photos)));
    select(other);
    expect(container.read(textControllerProvider).text, '另一条');
    container.read(composerDraftStoreProvider).remove(1);
    select(group);
    expect(container.read(textControllerProvider).text, isEmpty);
    expect(container.read(composerAttachmentsProvider), isEmpty);
  });

  test(
      'promotion keeps the active picker, leaving makes unfinished media retryable',
      () {
    final draft = ChatGroup(title: 'draft');
    select(draft);
    final text = container.read(textControllerProvider)..text = '下一条';
    final photos = container.read(composerAttachmentsProvider.notifier);
    photos.state = [photo.copyWith(status: ChatAttachmentStatus.preparing)];
    select(draft.copyWith(id: 3));
    expect(container.read(textControllerProvider), same(text));
    expect(container.read(composerAttachmentsProvider.notifier), same(photos));
    select(other);
    expect(container.read(composerAttachmentsProvider), isEmpty);
    select(draft.copyWith(id: 3));
    expect(container.read(composerAttachmentsProvider).single.status,
        ChatAttachmentStatus.failed);
  });

  test('new unsaved conversations never inherit a previous draft', () {
    select(ChatGroup(title: 'A', createdAt: DateTime(2025)));
    container.read(textControllerProvider).text = ' A ';
    container.read(composerAttachmentsProvider.notifier).state = [photo];
    select(ChatGroup(title: 'B', createdAt: DateTime(2026)));
    expect(container.read(textControllerProvider).text, isEmpty);
    expect(container.read(composerAttachmentsProvider), isEmpty);
  });

  test('a replacement draft can resolve inside a text selection notification',
      () async {
    select(ChatGroup(title: 'local'));
    final original = container.read(activeComposerDraftProvider);
    original.text.text = 'draft';
    final submission = original.beginSubmission();
    TextEditingController? replacement;
    original.text.addListener(() {
      // Focus changes can force Riverpod to resolve the new editor while the
      // original is still delivering its selection to the input widget.
      replacement = container.read(textControllerProvider);
    });
    select(ChatGroup(
        title: 'external', backendId: 'hosted', draftHostIdentity: 'A'));
    original.text.selection = const TextSelection.collapsed(offset: 2);
    expect(replacement, isNotNull);
    expect(replacement, isNot(same(original.text)));
    expect(submission.isLatest, isFalse);
    await Future<void>.value();
    expect(() => original.text.addListener(() {}), throwsFlutterError);
    expect(() => original.document.addListener(() {}), throwsFlutterError);
    expect(replacement!.text, isEmpty);
  });

  test('a later submission or a deleted conversation rejects late failures',
      () {
    select(group);
    final draft = container.read(activeComposerDraftProvider);
    draft.text.text = 'older';
    final older = draft.beginSubmission();
    draft.text.text = 'newer';
    final newer = draft.beginSubmission();
    draft.text.clear();
    older.restoreIfEmpty();
    expect(draft.text.text, isEmpty);
    select(other);
    container.read(textControllerProvider);
    container.read(composerDraftStoreProvider).remove(1);
    newer.restoreIfEmpty();
    expect(newer.isLatest, isFalse);
    select(group);
    expect(container.read(textControllerProvider).text, isEmpty);
  });

  test('a new photo protects an otherwise empty draft from a late failure', () {
    select(group);
    final draft = container.read(activeComposerDraftProvider);
    draft.text.text = 'old';
    final send = draft.beginSubmission();
    draft.text.clear();
    container.read(composerAttachmentsProvider.notifier).state = [photo];
    send.restoreIfEmpty();
    expect(draft.text.text, isEmpty);
    expect(container.read(composerAttachmentsProvider), [photo]);
  });

  test('throttles rapid burst saves and skips selection-only cursor moves',
      () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final scoped = ProviderContainer(overrides: [
      sharedPreferencesProvider.overrideWithValue(prefs),
    ]);
    addTearDown(scoped.dispose);
    scoped.read(currentGroupProvider.notifier).state = group;

    final draft = scoped.read(activeComposerDraftProvider);
    final recovery = scoped.read(chatRecoveryRepositoryProvider);
    // Leading-edge edit persists immediately for crash durability.
    draft.text.value = const TextEditingValue(
      text: 'hello',
      selection: TextSelection.collapsed(offset: 5),
    );
    expect(recovery.read(1, 'draft')?['text'], 'hello');
    expect(recovery.read(1, 'draft')?['base'], 5);

    // Immediate burst edits within the throttle window coalesce until flushed.
    draft.text.value = const TextEditingValue(
      text: 'hello world',
      selection: TextSelection.collapsed(offset: 11),
    );
    expect(recovery.read(1, 'draft')?['text'], 'hello');

    draft.flushSave();
    expect(recovery.read(1, 'draft')?['text'], 'hello world');
    expect(recovery.read(1, 'draft')?['base'], 11);

    // Selection-only cursor move does not overwrite persisted selection.
    draft.text.selection = const TextSelection.collapsed(offset: 2);
    draft.flushSave();
    expect(recovery.read(1, 'draft')?['base'], 11);

    // Clearing flushes immediately.
    draft.text.clear();
    expect(recovery.read(1, 'draft'), isNull);
  });
}

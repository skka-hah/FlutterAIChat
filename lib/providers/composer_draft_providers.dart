import 'package:ai_chat/controllers/composer_document_controller.dart';
import 'package:ai_chat/controllers/composer_text_editing_controller.dart';
import 'package:ai_chat/models/chat/chat_attachment.dart';
import 'package:ai_chat/providers/chat_collection_providers.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// In-memory state only. Drafts never enter the transcript until submitted.
class ComposerDraft {
  /// Plain input and cursor selection for this draft.
  final text = ComposerTextEditingController();

  /// Command and speech nodes used by the active composer.
  final document = ComposerDocumentController();
  List<ChatAttachment> _photos = const [];
  StateController<List<ChatAttachment>>? _visiblePhotos;
  int _submission = 0;
  bool _disposed = false;

  /// Capture the untrimmed input before handing the request to the controller.
  ComposerSubmission beginSubmission() =>
      ComposerSubmission._(this, ++_submission, text.value, _photos);

  /// Discard a partial recording without changing subsequently edited text.
  void discardSpeech(TextEditingValue original, String preview) {
    if (_disposed) return;
    document.clearSpeechNode();
    text.updateSpeechDraftRange(start: null, end: null);
    if (text.text == preview) text.value = original;
    document.setPlainText(text.text);
  }

  /// A deleted draft must reject late send failures even if its ID is reused.
  void _dispose() {
    _disposed = true;
    text.dispose();
    document.dispose();
  }
}

/// One send attempt, tied to the original editor even after a session switch.
class ComposerSubmission {
  ComposerSubmission._(this._draft, this._version, this._value, this._photos);

  final ComposerDraft _draft;
  final int _version;
  final TextEditingValue _value;
  final List<ChatAttachment> _photos;

  /// False after deletion or a subsequent send in this conversation.
  bool get isLatest => !_draft._disposed && _draft._submission == _version;

  /// Restore only an untouched, empty composer. Never resubmit a request here.
  void restoreIfEmpty() {
    if (!isLatest ||
        _draft.text.text.isNotEmpty ||
        _draft.document.nodes.isNotEmpty ||
        _draft._photos.isNotEmpty) {
      return;
    }
    _draft.text.value = _value;
    _draft.document.setPlainText(_value.text);
    _draft._photos = _photos;
    _draft._visiblePhotos?.state = _photos;
  }
}

/// Keeps the same editing session when the first send assigns a database ID.
class ComposerDraftStore {
  final _groups = <int, ComposerDraft>{};
  DateTime? _newGroupCreatedAt;
  ComposerDraft? _newGroup;

  ComposerDraft _resolve(int? id, DateTime? createdAt) {
    if (id == null) {
      if (_newGroupCreatedAt != createdAt) {
        _newGroup?._dispose();
        _newGroup = null;
        _newGroupCreatedAt = createdAt;
      }
      return _newGroup ??= ComposerDraft();
    }
    return _groups.putIfAbsent(id, () {
      final draft = _newGroup;
      if (draft != null &&
          createdAt != null &&
          createdAt == _newGroupCreatedAt) {
        _newGroup = null;
        return draft;
      }
      return ComposerDraft();
    });
  }

  /// Release a deleted session, including any unsent attachments.
  void remove(int id) => _groups.remove(id)?._dispose();

  void _dispose() {
    _newGroup?._dispose();
    for (final draft in _groups.values) {
      draft._dispose();
    }
  }
}

/// Shared by the composer and session deletion lifecycle.
final composerDraftStoreProvider = Provider<ComposerDraftStore>((ref) {
  final store = ComposerDraftStore();
  ref.onDispose(store._dispose);
  return store;
});

/// The current editing session, including its submission lifecycle.
final activeComposerDraftProvider = Provider<ComposerDraft>((ref) {
  final (id, createdAt) = ref.watch(
    currentGroupProvider.select((group) => (group?.id, group?.createdAt)),
  );
  return ref.watch(composerDraftStoreProvider)._resolve(id, createdAt);
});

/// Text and cursor selection belong to the active conversation.
final textControllerProvider = Provider<TextEditingController>(
  (ref) => ref.watch(activeComposerDraftProvider).text,
);

/// Composer nodes are scoped with their corresponding plain text.
final composerDocumentControllerProvider = Provider<ComposerDocumentController>(
  (ref) => ref.watch(activeComposerDraftProvider).document,
);

/// A new notifier fences off late picker/preparation callbacks after a switch.
final composerAttachmentsProvider = StateNotifierProvider<
    StateController<List<ChatAttachment>>, List<ChatAttachment>>((ref) {
  final draft = ref.watch(activeComposerDraftProvider);
  final photos = StateController<List<ChatAttachment>>([
    for (final photo in draft._photos)
      if (photo.status == ChatAttachmentStatus.preparing)
        photo.copyWith(status: ChatAttachmentStatus.failed)
      else
        photo,
  ]);
  draft._visiblePhotos = photos;
  final unsubscribe = photos.addListener((next) => draft._photos = next);
  ref.onDispose(() {
    unsubscribe();
    if (identical(draft._visiblePhotos, photos)) draft._visiblePhotos = null;
  });
  return photos;
});

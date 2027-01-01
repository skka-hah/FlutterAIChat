import 'dart:async';
import 'dart:convert';

import 'package:ai_chat/controllers/composer_document_controller.dart';
import 'package:ai_chat/controllers/composer_text_editing_controller.dart';
import 'package:ai_chat/models/chat/chat_attachment.dart';
import 'package:ai_chat/providers/chat_collection_providers.dart';
import 'package:ai_chat/providers/chat_dependency_providers.dart';
import 'package:ai_chat/models/chat_group.dart';
import 'package:ai_chat/models/composer/composer_node.dart';
import 'package:ai_chat/repositories/chat_recovery_repository.dart';
import 'package:ai_chat/services/attachments/mobile_input.dart';
import 'package:ai_chat/services/session_runtime_config_service.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// Local editing state. Checkpoints never enter the transcript until submitted.
class ComposerDraft {
  static const Duration saveDebounceDuration = Duration(milliseconds: 300);

  ComposerDraft._(this._recovery, this._groupId) {
    final groupId = _groupId;
    if (groupId == null) return;
    final snapshot = _recovery.read(groupId, 'draft');
    if (snapshot != null) {
      final content = snapshot['text'];
      if (content is String) {
        int offset(dynamic value) =>
            value is int ? value.clamp(0, content.length) : content.length;
        text.value = TextEditingValue(
          text: content,
          selection: TextSelection(
            baseOffset: offset(snapshot['base']),
            extentOffset: offset(snapshot['extent']),
          ),
        );
        document.setPlainText(content);
      }
      final commands = snapshot['commands'];
      if (commands is List) {
        for (final command in commands.whereType<String>()) {
          document.insertCommand(command);
        }
      }
      _photos = ChatRecoveryRepository.readPhotos(snapshot);
    }
    _lastContentSignature = _computeContentSignature(
      text.text,
      _currentCommands(),
      ChatRecoveryRepository.photos(_photos),
    );
    text.addListener(_scheduleSave);
    document.addListener(_scheduleSave);
  }

  final ChatRecoveryRepository _recovery;
  int? _groupId;
  Timer? _saveTimer;
  DateTime? _lastWriteAt;
  String? _lastContentSignature;
  bool _hasPendingSnapshot = false;
  Map<String, Object?>? _pendingSnapshot;

  List<String> _currentCommands() => document.nodes
      .whereType<CommandComposerNode>()
      .map((node) => node.commandText)
      .toList(growable: false);

  static String _computeContentSignature(
    String textValue,
    List<String> commands,
    List<Map<String, Object?>> photos,
  ) =>
      jsonEncode([textValue, commands, photos]);

  void _scheduleSave() {
    final id = _groupId;
    if (id == null || _disposed) {
      return;
    }
    if (document.nodes.whereType<SpeechComposerNode>().isNotEmpty) {
      // Preserve any queued pre-speech snapshot before interim speech mutates
      // the text controller, while still ignoring interim speech deltas.
      if (_hasPendingSnapshot) {
        _writePendingSnapshot(id);
      }
      return;
    }
    final commands = _currentCommands();
    final photos = ChatRecoveryRepository.photos(_photos);
    final signature = _computeContentSignature(text.text, commands, photos);
    if (signature == _lastContentSignature) {
      // Selection-only cursor movement with unchanged content: skip persistence.
      return;
    }
    _lastContentSignature = signature;
    if (text.text.isEmpty && commands.isEmpty && photos.isEmpty) {
      _saveTimer?.cancel();
      _saveTimer = null;
      _hasPendingSnapshot = false;
      _pendingSnapshot = null;
      _recovery.write(id, 'draft', null);
      return;
    }
    _pendingSnapshot = {
      'text': text.text,
      'base': text.selection.baseOffset,
      'extent': text.selection.extentOffset,
      'commands': commands,
      'photos': photos,
    };
    _hasPendingSnapshot = true;
    final now = DateTime.now();
    final elapsed = _lastWriteAt == null ? null : now.difference(_lastWriteAt!);
    if (elapsed == null || elapsed >= saveDebounceDuration) {
      _writePendingSnapshot(id);
      return;
    }
    if (_saveTimer == null) {
      _saveTimer = Timer(saveDebounceDuration - elapsed, () {
        _saveTimer = null;
        if (_disposed || _groupId == null || !_hasPendingSnapshot) return;
        _writePendingSnapshot(_groupId!);
      });
    }
  }

  void _writePendingSnapshot(int id) {
    _saveTimer?.cancel();
    _saveTimer = null;
    if (!_hasPendingSnapshot) return;
    final snapshot = _pendingSnapshot;
    _hasPendingSnapshot = false;
    _pendingSnapshot = null;
    _lastWriteAt = DateTime.now();
    _recovery.write(id, 'draft', snapshot);
  }

  /// Flushes any debounced draft checkpoint immediately.
  void flushSave() {
    final id = _groupId;
    if (id == null || _disposed) return;
    if (_hasPendingSnapshot) {
      _writePendingSnapshot(id);
      return;
    }
    if (document.nodes.whereType<SpeechComposerNode>().isNotEmpty) {
      return;
    }
    final commands = _currentCommands();
    final photos = ChatRecoveryRepository.photos(_photos);
    final signature = _computeContentSignature(text.text, commands, photos);
    if (signature == _lastContentSignature) {
      return;
    }
    _lastContentSignature = signature;
    if (text.text.isEmpty && commands.isEmpty && photos.isEmpty) {
      _recovery.write(id, 'draft', null);
      return;
    }
    _recovery.write(id, 'draft', {
      'text': text.text,
      'base': text.selection.baseOffset,
      'extent': text.selection.extentOffset,
      'commands': commands,
      'photos': photos,
    });
  }

  void _promote(int id) {
    if (_groupId == null) return;
    _saveTimer?.cancel();
    _saveTimer = null;
    _hasPendingSnapshot = false;
    _pendingSnapshot = null;
    _recovery.write(_groupId!, 'draft', null);
    _groupId = id;
    _lastContentSignature = null;
    flushSave();
  }

  /// Plain input and cursor selection for this draft.
  final text = ComposerTextEditingController();

  /// Command and speech nodes used by the active composer.
  final document = ComposerDocumentController();
  List<ChatAttachment> _photos = const [];
  StateController<List<ChatAttachment>>? _visiblePhotos;
  int _submission = 0;
  int _mountedEditors = 0;
  bool _disposed = false;

  /// Includes transient speech, commands and attachments still being prepared.
  bool get hasContent =>
      text.text.isNotEmpty ||
      document.plainText.isNotEmpty ||
      document.nodes.isNotEmpty ||
      _photos.isNotEmpty;

  /// Keep the controllers alive until the input replaces its TextField or
  /// unmounts. Focus notifications can arrive between selection and rebuild.
  VoidCallback attachEditor() {
    _mountedEditors++;
    return () {
      _mountedEditors--;
      if (_mountedEditors == 0) {
        if (!_disposed) {
          flushSave();
        } else {
          _releaseControllers();
        }
      }
    };
  }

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
  void _dispose({bool flush = true}) {
    if (_disposed) return;
    if (flush) {
      flushSave();
    } else {
      _saveTimer?.cancel();
      _saveTimer = null;
      _hasPendingSnapshot = false;
      _pendingSnapshot = null;
    }
    _disposed = true;
    for (final photo in _photos) {
      unawaited(MobileInput.releaseTemporaryImage(photo));
    }
    if (_mountedEditors == 0) _releaseControllers();
  }

  void _releaseControllers() {
    // A focus change may resolve the replacement draft inside this editor's
    // notification. Retire it now, then dispose after both listener stacks exit.
    scheduleMicrotask(() {
      text.dispose();
      document.dispose();
    });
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
    _draft.flushSave();
  }
}

/// Keeps the same editing session when the first send assigns a database ID.
class ComposerDraftStore {
  ComposerDraftStore(this._recovery);
  final ChatRecoveryRepository _recovery;
  final _groups = <int, ComposerDraft>{};
  ChatGroup? _newGroupOwner;
  ComposerDraft? _newGroup;

  /// Opening a fresh conversation would replace the one unassigned editor.
  /// It can belong to another backend or exist only as a recovery checkpoint.
  bool get hasUnassignedInput =>
      (_newGroup?.hasContent ?? false) ||
      _recovery.latestOpeningDraft != null ||
      _recovery.read(SessionRuntimeConfigService.draftGroupId, 'draft') != null;

  ComposerDraft _resolve(ChatGroup? group) {
    final id = group?.id;
    if (id == null) {
      if (_newGroupOwner?.createdAt != group?.createdAt ||
          _newGroupOwner?.backendId != group?.backendId ||
          _newGroupOwner?.draftHostIdentity != group?.draftHostIdentity) {
        if (_newGroupOwner?.isLocal == true && _newGroup != null) {
          _recovery.write(
              SessionRuntimeConfigService.draftGroupId, 'draft', null);
        }
        _newGroup?._dispose(flush: false);
        _newGroup = null;
        _newGroupOwner = group;
      }
      return _newGroup ??= ComposerDraft._(
        _recovery,
        group?.isLocal == true
            ? SessionRuntimeConfigService.draftGroupId
            : null,
      );
    }
    return _groups.putIfAbsent(id, () {
      // External editors survive navigation in memory only. Never take local
      // recovery data or an unsaved draft based on an analogous timestamp.
      if (!group!.isLocal) return ComposerDraft._(_recovery, null);
      final draft = _newGroup;
      if (draft != null &&
          _newGroupOwner?.isLocal == true &&
          group.createdAt == _newGroupOwner?.createdAt &&
          _recovery.read(id, 'draft') == null) {
        _newGroup = null;
        draft._promote(id);
        return draft;
      }
      return ComposerDraft._(_recovery, id);
    });
  }

  /// The backend allocated the ID for this exact draft, even if the user
  /// navigated away during creation. Never promote an unrelated editor.
  void bindExternalDraft(ChatGroup draft, int id) {
    if (draft.isLocal || !identical(draft, _newGroupOwner)) return;
    final editor = _newGroup;
    if (editor == null) return;
    _groups[id] = editor;
    _newGroup = null;
    _newGroupOwner = null;
  }

  /// Release a deleted session, including any unsent attachments.
  void remove(int id) {
    _groups.remove(id)?._dispose(flush: false);
    _recovery.write(id, 'draft', null);
  }

  void _dispose() {
    _newGroup?._dispose(flush: true);
    for (final draft in _groups.values) {
      draft._dispose(flush: true);
    }
  }
}

/// Shared by the composer and session deletion lifecycle.
final composerDraftStoreProvider = Provider<ComposerDraftStore>((ref) {
  final store = ComposerDraftStore(ref.watch(chatRecoveryRepositoryProvider));
  ref.onDispose(store._dispose);
  return store;
});

/// The current editing session, including its submission lifecycle.
final activeComposerDraftProvider = Provider<ComposerDraft>((ref) {
  final group = ref.watch(currentGroupProvider);
  return ref.watch(composerDraftStoreProvider)._resolve(group);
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
  final unsubscribe = photos.addListener((next) {
    draft._photos = next;
    draft._scheduleSave();
  });
  ref.onDispose(() {
    unsubscribe();
    if (identical(draft._visiblePhotos, photos)) draft._visiblePhotos = null;
  });
  return photos;
});

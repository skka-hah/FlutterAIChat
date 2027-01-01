import 'dart:async';
import 'dart:math' as math;

import 'package:ai_chat/controllers/composer_text_editing_controller.dart';
import 'package:ai_chat/controllers/composer_voice_sync_controller.dart';
import 'package:ai_chat/controllers/voice_input_controller.dart';
import 'package:ai_chat/models/composer/composer_node.dart';
import 'package:ai_chat/theme/app_control_style.dart';
import 'package:ai_chat/theme/app_radius.dart';
import 'package:ai_chat/theme/app_spacing.dart';
import 'package:ai_chat/theme/app_theme_spec.dart';
import 'package:ai_chat/theme/app_typography.dart';
import 'package:ai_chat/widgets/animations/action_mark.dart';
import 'package:ai_chat/widgets/shared/app_command.dart';
import 'package:ai_chat/widgets/shared/app_menu.dart';
import 'package:flutter/gestures.dart' show kDoubleTapTimeout;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show KeyDownEvent, LogicalKeyboardKey;
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../constants/route_constant.dart';
import '../models/chat/chat_attachment.dart';
import '../models/chat/send_message_request.dart';
import '../models/chat_group.dart';
import '../models/skill/skill_catalog_entry.dart';
import '../models/speech/speech_input_state.dart';
import '../providers/chat_model_selection_provider.dart';
import '../providers/chat_providers.dart';
import '../providers/pending_decision_providers.dart';
import '../providers/speech_output_provider.dart';
import '../services/attachments/mobile_input.dart';
import '../utils/logger.dart';
import 'chat_follow_up_strip.dart';
import 'chat_input_attachment_strip.dart';
import 'chat_photo_sheet.dart';
import 'composer_primary_button.dart';
import 'composer_voice_button.dart';
import 'interaction/pending_decisions.dart';
import 'shared/app_press_feedback.dart';
import 'shared/app_chat_icons.dart';
import 'shared/app_icon.dart';

class ChatInput extends ConsumerStatefulWidget {
  const ChatInput({super.key});

  @override
  ConsumerState<ChatInput> createState() => _ChatInputState();
}

class _ChatInputState extends ConsumerState<ChatInput>
    with WidgetsBindingObserver {
  static _ChatInputState? _activeMobileInputOwner;
  final GlobalKey _composerShellKey = GlobalKey();
  DateTime? _lastSubmitted;
  int _editRevision = 0;
  static const List<_SlashSuggestionItem> _slashCommandSuggestions = [
    _SlashSuggestionItem(
      title: '/compact',
      subtitle: '压缩当前会话的历史上下文。',
      insertText: '/compact',
      promotesToCommandNode: true,
    ),
  ];
  TextEditingController? _listenedController;
  final _documentReads =
      <Object, ({TextEditingController draft, bool started})>{};
  final _choosingAttachments = <TextEditingController>{};
  late VoidCallback _releaseEditor;
  ChangeNotifier? _listenedVoiceController;
  FocusNode? _listenedFocusNode;
  OverlayEntry? _slashSuggestionsOverlayEntry;
  List<_SlashSuggestionItem> _activeSlashSuggestions =
      const <_SlashSuggestionItem>[];
  String? _slashSuggestionsDismissedText;
  bool _didLogComposerEditable = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _listenedController = ref.read(textControllerProvider);
    _releaseEditor = ref.read(activeComposerDraftProvider).attachEditor();
    if (_listenedController != null) {
      ref
          .read(composerDocumentControllerProvider)
          .setPlainText(_listenedController!.text);
    }
    _listenedController?.addListener(_handleTextChanged);
    _listenedVoiceController = ref.read(voiceInputControllerProvider);
    _listenedVoiceController?.addListener(_handleVoiceStateChanged);
    _listenedFocusNode = ref.read(focusNodeProvider);
    _listenedFocusNode?.addListener(_handleFocusChanged);
    if (MobileInput.supported) {
      _activeMobileInputOwner = this;
      MobileInput.listen(() => _acceptSharedFiles(incoming: true));
      WidgetsBinding.instance.addPostFrameCallback((_) => _acceptSharedFiles());
    }
  }

  Future<void> _acceptSharedFiles({bool incoming = false}) async {
    if (!mounted ||
        !ref.read(appBootstrapStateProvider).isReady ||
        ref.read(isInitializingProvider) ||
        ref.read(currentGroupProvider) == null) {
      return;
    }
    final draft = ref.read(textControllerProvider);
    final operation = Object();
    bool ownsDraft() => identical(draft, ref.read(textControllerProvider));
    try {
      final canAttachFiles =
          ref.read(chatBackendCapabilitiesProvider).canAttachFiles &&
              _isLocalBackend(ref.read(currentGroupProvider));
      if (MobileInput.reportsDocumentReads || !canAttachFiles) {
        // Initialization can also check for a cold share. Only a received
        // share or a confirmed pending item should reserve this draft.
        if (!incoming && !await MobileInput.hasShared) return;
        if (!mounted || !ownsDraft()) return;
        if (MobileInput.reportsDocumentReads && canAttachFiles) {
          _trackDocumentRead(operation, draft, started: false);
        }
      }
      final result = await MobileInput.readWithDraft(
        'takeShared',
        onDocumentReadStarted: canAttachFiles
            ? () => _trackDocumentRead(operation, draft, started: true)
            : null,
        onSkipped: (count) {
          if (mounted && ownsDraft()) {
            ScaffoldMessenger.of(context).showSnackBar(SnackBar(
              content: Text('有 $count 个文件未添加。一次最多分享 4 个文件，单个不超过 12 MB'),
            ));
          }
        },
      );
      if (result.isEmpty) return;
      if (!mounted || !ownsDraft()) {
        if (result.attachments.isNotEmpty) {
          await _discardUnownedAttachments(
            result.attachments,
            showFeedback: true,
          );
        }
        return;
      }
      if (result.draftTexts.isNotEmpty) {
        _applyIncomingDraftTexts(
          draft,
          result.draftTexts,
          truncated: result.draftTextTruncated,
        );
      }
      if (result.attachments.isNotEmpty) {
        if (!canAttachFiles) {
          for (final item in result.attachments) {
            await MobileInput.releaseTemporaryImage(item);
          }
          if (mounted && ownsDraft()) {
            throw const FormatException('当前会话不支持附件，请切换到本地会话接收分享');
          }
          return;
        }
        await _prepareAttachments(result.attachments);
      }
    } catch (e) {
      if (!mounted || !ownsDraft()) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(e is FormatException ? e.message : '无法读取分享的文件，请检查格式和大小'),
      ));
    } finally {
      _finishDocumentRead(operation);
    }
  }

  void _applyIncomingDraftTexts(
    TextEditingController draft,
    List<String> incomingTexts, {
    required bool truncated,
  }) {
    final mergedIncoming = incomingTexts
        .map((text) => text.trim())
        .where((text) => text.isNotEmpty)
        .join('\n\n');
    if (mergedIncoming.isEmpty) return;
    final current = draft.text;
    final nextText = current.trim().isEmpty
        ? mergedIncoming
        : '$current\n\n$mergedIncoming';
    draft.value = TextEditingValue(
      text: nextText,
      selection: TextSelection.collapsed(offset: nextText.length),
    );
    ref.read(composerDocumentControllerProvider).setPlainText(nextText);
    if (truncated && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('选中文本较长，已截取前 24000 字填入草稿'),
        ),
      );
    }
  }

  bool _hasDocumentImport(TextEditingController draft) =>
      _documentReads.values.any((read) => identical(read.draft, draft));

  void _trackDocumentRead(Object operation, TextEditingController draft,
      {required bool started}) {
    if (mounted) {
      setState(
          () => _documentReads[operation] = (draft: draft, started: started));
    }
  }

  void _finishDocumentRead(Object operation) {
    if (!mounted || !_documentReads.containsKey(operation)) return;
    setState(() => _documentReads.remove(operation));
  }

  Future<void> _discardUnownedAttachments(List<ChatAttachment> items,
      {required bool showFeedback}) async {
    for (final item in items) {
      await MobileInput.releaseTemporaryImage(item);
    }
    if (mounted && showFeedback) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
        content: Text('会话已切换，请在目标会话重新添加文件'),
      ));
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final voice = _listenedVoiceController;
    if (voice is! VoiceInputController || !voice.state.isSessionActive) return;
    if (state == AppLifecycleState.resumed ||
        (state == AppLifecycleState.inactive &&
            (voice.state.phase == SpeechInputPhase.requestingPermission ||
                voice.state.phase == SpeechInputPhase.connecting))) {
      return;
    }
    unawaited(voice.releaseStop());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    if (identical(_activeMobileInputOwner, this)) {
      _activeMobileInputOwner = null;
      MobileInput.listen(null);
    }
    _removeSlashSuggestionsOverlay();
    _listenedController?.removeListener(_handleTextChanged);
    _listenedVoiceController?.removeListener(_handleVoiceStateChanged);
    _listenedFocusNode?.removeListener(_handleFocusChanged);
    _releaseEditor();
    super.dispose();
  }

  void _handleTextChanged() {
    final controller = _listenedController;
    if (!mounted || !identical(controller, ref.read(textControllerProvider))) {
      return;
    }
    if (controller != null) {
      final voiceController = _listenedVoiceController;
      final isVoiceSessionActive = voiceController is VoiceInputController
          ? voiceController.state.isSessionActive
          : false;
      if (!isVoiceSessionActive) {
        ref
            .read(composerDocumentControllerProvider)
            .setPlainText(controller.text);
      }
      _activeSlashSuggestions = _resolveActiveSlashSuggestions(
        text: controller.text,
        isVoiceSessionActive: isVoiceSessionActive,
      );
      if (_slashSuggestionsDismissedText != controller.text) {
        _slashSuggestionsDismissedText = null;
      }
    }
    if (mounted) {
      setState(() {});
    }
    _syncSlashSuggestionsOverlay();
  }

  void _handleVoiceStateChanged() {
    final controller = _listenedController;
    if (!mounted ||
        !identical(controller, ref.read(textControllerProvider)) ||
        !identical(
            _listenedVoiceController, ref.read(voiceInputControllerProvider))) {
      return;
    }
    if (controller is ComposerTextEditingController) {
      final voiceController = _listenedVoiceController;
      if (voiceController is VoiceInputController) {
        ComposerVoiceSyncController(
          composerController: ref.read(composerDocumentControllerProvider),
          textController: controller,
          voiceController: voiceController,
        ).syncFromVoiceState();
        final notice =
            voiceInputFailureMessage(voiceController.state.errorMessage);
        if (notice != null) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text(notice)),
          );
        }
      }
    }
    if (mounted) {
      setState(() {});
    }
  }

  void _handleFocusChanged() {
    final controller = _listenedController;
    final voiceController = _listenedVoiceController;
    final isVoiceSessionActive = voiceController is VoiceInputController
        ? voiceController.state.isSessionActive
        : false;
    _activeSlashSuggestions = _resolveActiveSlashSuggestions(
      text: controller?.text ?? '',
      isVoiceSessionActive: isVoiceSessionActive,
    );
    if (_listenedFocusNode?.hasFocus == true && isVoiceSessionActive) {
      _editRevision++;
      unawaited(voiceController.stopForEditing());
    }
    if (mounted) setState(() {});
    _syncSlashSuggestionsOverlay();
  }

  Future<void> _prepareAttachments(List<ChatAttachment> items,
      {bool retry = false}) async {
    final media = ref.read(chatAttachmentStorageServiceProvider);
    final workspace = ref.read(currentGroupProvider)?.workspaceId;
    final storage =
        workspace == null ? media : media?.forWorkspace(() async => workspace);
    final draft = ref.read(composerAttachmentsProvider.notifier);
    ChatAttachment pending(ChatAttachment p) =>
        storage == null || p.kind == ChatAttachmentKind.document
            ? p
            : p.copyWith(status: ChatAttachmentStatus.preparing);
    draft.state = retry
        ? [
            for (final item in draft.state)
              if (item.localId == items.first.localId) pending(item) else item
          ]
        : [...draft.state, ...items.map(pending)];
    if (storage == null) return;
    // A draft can acquire its database ID while a photo is being prepared.
    bool stillPreparing() =>
        mounted &&
        identical(draft, ref.read(composerAttachmentsProvider.notifier));
    for (final item in items) {
      if (item.kind == ChatAttachmentKind.document) continue;
      if (!stillPreparing()) return;
      if (!draft.state.any((p) => p.localId == item.localId)) continue;
      ChatAttachment result;
      try {
        result = await storage.persistSelectedImage(attachment: item);
      } catch (error) {
        Logger.w('ChatInput', 'Failed to prepare photo: ${error.runtimeType}');
        result = item.copyWith(status: ChatAttachmentStatus.failed);
      }
      if (!stillPreparing()) return;
      draft.state = [
        for (final photo in draft.state)
          if (photo.localId == item.localId) result else photo
      ];
      // Switching editors keeps the original draft retryable. Only release
      // the bridge file once this draft actually owns its durable copy.
      if (result.status == ChatAttachmentStatus.ready) {
        await MobileInput.releaseTemporaryImage(item);
      }
    }
  }

  bool _isLocalBackend(ChatGroup? group) => group == null || group.isLocal;

  void _removeSlashSuggestionsOverlay() {
    _slashSuggestionsOverlayEntry?.remove();
    _slashSuggestionsOverlayEntry = null;
  }

  void _dismissSlashSuggestions({bool keepFocus = false}) {
    _slashSuggestionsDismissedText = _listenedController?.text;
    if (!keepFocus) _listenedFocusNode?.unfocus();
    _removeSlashSuggestionsOverlay();
  }

  void _syncSlashSuggestionsOverlay() {
    if (!mounted) {
      return;
    }
    final focusNode = _listenedFocusNode;
    final shouldShow = _isLocalBackend(ref.read(currentGroupProvider)) &&
        _activeSlashSuggestions.isNotEmpty &&
        _slashSuggestionsDismissedText != (_listenedController?.text ?? '') &&
        ((focusNode?.hasFocus == true) ||
            _extractSlashQuery(_listenedController?.text ?? '') != null);
    if (!shouldShow) {
      _removeSlashSuggestionsOverlay();
      return;
    }

    final composerRenderObject =
        _composerShellKey.currentContext?.findRenderObject() as RenderBox?;
    final overlay =
        Overlay.of(context).context.findRenderObject() as RenderBox?;
    if (composerRenderObject == null || overlay == null) {
      _removeSlashSuggestionsOverlay();
      return;
    }

    if (_slashSuggestionsOverlayEntry == null) {
      late final OverlayEntry entry;
      entry = OverlayEntry(builder: (_) {
        final owner = _listenedController;
        final query = owner?.text;
        // A retained row or delayed tap must not edit a new query or owner.
        bool current() =>
            mounted &&
            identical(entry, _slashSuggestionsOverlayEntry) &&
            identical(owner, ref.read(textControllerProvider)) &&
            owner?.text == query;
        return AppCommand<_SlashSuggestionItem>(
          key: const ValueKey('chat-input-skill-suggestions'),
          semanticLabel: '命令和技能建议',
          anchorBuilder: () => _resolveSlashSuggestionsAnchorRect(
            composerRenderObject: composerRenderObject,
            overlay: overlay,
          ),
          items: [
            for (final item in _activeSlashSuggestions)
              AppMenuItem(
                key: ValueKey(
                    (owner, item.insertText, item.promotesToCommandNode)),
                value: item,
                label: item.title,
                description: item.subtitle,
              ),
          ],
          onSelected: (item) {
            if (current()) _handleSlashSuggestionSelected(item);
          },
          onDismiss: () {
            if (current()) _dismissSlashSuggestions();
          },
        );
      });
      _slashSuggestionsOverlayEntry = entry;
      Overlay.of(context).insert(entry);
      return;
    }

    _slashSuggestionsOverlayEntry!.markNeedsBuild();
  }

  Rect _resolveSlashSuggestionsAnchorRect({
    required RenderBox composerRenderObject,
    required RenderBox overlay,
  }) {
    final offset =
        composerRenderObject.localToGlobal(Offset.zero, ancestor: overlay);
    return offset & composerRenderObject.size;
  }

  void _handleSlashSuggestionSelected(_SlashSuggestionItem item) {
    final controller = _listenedController;
    if (controller == null ||
        !_isLocalBackend(ref.read(currentGroupProvider))) {
      return;
    }
    if (item.promotesToCommandNode) {
      ref
          .read(composerDocumentControllerProvider)
          .insertCommand(item.insertText);
      controller.clear();
    } else {
      final selection = '${item.insertText} ';
      controller.value = TextEditingValue(
        text: selection,
        selection: TextSelection.collapsed(offset: selection.length),
      );
    }
    _removeSlashSuggestionsOverlay();
  }

  void _rebindTextController(
    TextEditingController textController, {
    required bool deferDocumentSync,
  }) {
    if (identical(textController, _listenedController)) return;
    _listenedController?.removeListener(_handleTextChanged);
    _releaseEditor();
    _releaseEditor = ref.read(activeComposerDraftProvider).attachEditor();
    _listenedController = textController..addListener(_handleTextChanged);
    _slashSuggestionsDismissedText = null;
    void syncDocument() {
      if (!mounted || !identical(textController, _listenedController)) return;
      final voice = _listenedVoiceController;
      if (voice is VoiceInputController && voice.state.isSessionActive) return;
      ref
          .read(composerDocumentControllerProvider)
          .setPlainText(textController.text);
    }

    if (deferDocumentSync) {
      WidgetsBinding.instance.addPostFrameCallback((_) => syncDocument());
    } else {
      syncDocument();
    }
  }

  @override
  Widget build(BuildContext context) {
    final sendPhase = ref.watch(sendPhaseProvider);
    final bootstrapState = ref.watch(appBootstrapStateProvider);
    if (MobileInput.supported) {
      ref.listen(isInitializingProvider, (previous, next) {
        if (previous == true && !next) _acceptSharedFiles();
      });
      ref.listen(appBootstrapStateProvider, (previous, next) {
        if (next.isReady && previous?.isReady != true) _acceptSharedFiles();
      });
    }
    final textController = ref.watch(textControllerProvider);
    final importingDocument = _hasDocumentImport(textController);
    final readingDocument = _documentReads.values
        .any((read) => identical(read.draft, textController) && read.started);
    final focusNode = ref.watch(focusNodeProvider);
    final chatController = ref.read(chatControllerProvider);
    final voiceInputController = ref.watch(voiceInputControllerProvider);
    final composerDocumentController =
        ref.watch(composerDocumentControllerProvider);
    if (!identical(textController, _listenedController)) {
      _rebindTextController(textController, deferDocumentSync: true);
    }
    final attachmentPicker = ref.watch(chatAttachmentPickerServiceProvider);

    final composerAttachments = ref.watch(composerAttachmentsProvider);
    final spacing = Theme.of(context).extension<AppSpacing>()!;
    final radius = Theme.of(context).extension<AppRadius>()!;
    final colors = Theme.of(context).extension<AppThemeSpec>()!;
    final group = ref.watch(currentGroupProvider);
    final isLocalBackend = _isLocalBackend(group);
    final backendReady = group == null ||
        ref.watch(sessionAvailabilityProvider(group)) ==
            ChatBackendAvailability.ready;
    final backendCapabilities = ref.watch(chatBackendCapabilitiesProvider);
    final skillCatalog =
        isLocalBackend ? ref.watch(enabledSkillCatalogProvider) : null;
    final voiceState = voiceInputController?.state;
    final isVoiceSessionActive = voiceState?.isSessionActive ?? false;
    final voiceActivity = switch (voiceState?.phase) {
      SpeechInputPhase.connecting => ActionGlyph.process,
      SpeechInputPhase.finalizing => ActionGlyph.writing,
      _ => null,
    };

    // Scaffold already tracks the keyboard. The uncovered safe area changes
    // with it, so keep the same gap above both resting surfaces.
    final bottomGap = MediaQuery.paddingOf(context).bottom + spacing.xs;
    final view = View.of(context);
    final keyboardHeight = math.max(MediaQuery.viewInsetsOf(context).bottom,
        view.viewInsets.bottom / view.devicePixelRatio);
    final isAwaitingConfirmation =
        sendPhase == ChatSendPhase.awaitingConfirmation ||
            ref.watch(activePendingToolConfirmationProvider) != null ||
            ref.watch(activeChatBackendPendingInteractionProvider) != null;
    final isBackendBusy = sendPhase != ChatSendPhase.idle;
    final isCancellablePhase = backendReady &&
        backendCapabilities.canStop &&
        isBackendBusy &&
        !isAwaitingConfirmation;
    final isBootstrapReady = bootstrapState.isReady;
    final startupProbe = ref.read(bootstrapStartupProbeProvider);
    final composerPreviewText = composerDocumentController.exportPlainText();
    final hasDraft = composerPreviewText.trim().isNotEmpty ||
        textController.text.trim().isNotEmpty ||
        composerAttachments.isNotEmpty;
    final canFollowUp = isLocalBackend &&
        isBackendBusy &&
        !isAwaitingConfirmation &&
        (backendCapabilities.canSteer || backendCapabilities.canQueueInput) &&
        _extractSlashCommand(composerPreviewText) != '/compact';
    final preferred = ref.watch(followUpModeProvider);
    final followUpMode = !canFollowUp
        ? null
        : backendCapabilities.canSteer &&
                (!backendCapabilities.canQueueInput ||
                    preferred == SendMessageDispatchMode.steer)
            ? SendMessageDispatchMode.steer
            : SendMessageDispatchMode.queue;
    final showStop = !hasDraft && isCancellablePhase;
    final canSend = isBootstrapReady &&
        backendReady &&
        hasDraft &&
        !importingDocument &&
        !isAwaitingConfirmation &&
        (!isBackendBusy || canFollowUp) &&
        (!isVoiceSessionActive || voiceState!.isListening);
    final imageUnsupported = isLocalBackend &&
        composerAttachments.any((a) => a.kind == ChatAttachmentKind.image) &&
        ref.watch(chatModelImageUnsupportedProvider);
    _activeSlashSuggestions = isLocalBackend
        ? _resolveActiveSlashSuggestions(
            text: textController.text,
            isVoiceSessionActive: isVoiceSessionActive,
            skillCatalog: skillCatalog,
          )
        : const [];
    if (!identical(_listenedVoiceController, voiceInputController)) {
      if (_listenedVoiceController == null && voiceInputController != null) {
        Logger.i('ChatInput', 'speech.dictation.available');
      }
      _listenedVoiceController?.removeListener(_handleVoiceStateChanged);
      _listenedVoiceController = voiceInputController;
      _listenedVoiceController?.addListener(_handleVoiceStateChanged);
    }
    if (!identical(_listenedFocusNode, focusNode)) {
      _listenedFocusNode?.removeListener(_handleFocusChanged);
      _listenedFocusNode = focusNode;
      _listenedFocusNode?.addListener(_handleFocusChanged);
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _syncSlashSuggestionsOverlay();
    });
    if (!_didLogComposerEditable) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || _didLogComposerEditable) {
          return;
        }
        startupProbe.mark('bootstrap.composer_editable');
        _didLogComposerEditable = true;
      });
    }

    Future<bool> handleSlashCommand() async {
      final command =
          _extractSlashCommand(composerDocumentController.exportPlainText());
      if (command == null) {
        return false;
      }
      if (command != '/compact') {
        return false;
      }
      if (composerAttachments.isNotEmpty) {
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(
            const SnackBar(
              content: Text('压缩历史上下文前请先移除附件。'),
              behavior: SnackBarBehavior.floating,
            ),
          );
        return true;
      }
      composerDocumentController.removeCommand(command);
      textController.clear();
      ref.read(composerDocumentControllerProvider).setPlainText('');
      try {
        await chatController.compactCurrentSession();
      } catch (error) {
        if (!context.mounted) {
          return true;
        }
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(
            SnackBar(
              content: Text('压缩失败：$error'),
              behavior: SnackBarBehavior.floating,
            ),
          );
      }
      return true;
    }

    Future<void> submitCurrentInput({SendMessageDispatchMode? followUp}) async {
      // Recheck after asynchronous validation. A popup can outlive a turn.
      final sendingGroup = ref.read(currentGroupProvider);
      bool ownsDraft() =>
          mounted &&
          (sendingGroup?.id == null ||
              ref.read(currentGroupProvider)?.id == sendingGroup!.id) &&
          identical(ref.read(textControllerProvider), textController);
      bool canSubmit() {
        if (!ownsDraft() || _hasDocumentImport(textController)) {
          return false;
        }
        final current = ref.read(currentGroupProvider);
        if ((current != null &&
                ref.read(sessionAvailabilityProvider(current)) !=
                    ChatBackendAvailability.ready) ||
            !ref.read(appBootstrapStateProvider).isReady ||
            (ref.read(voiceInputControllerProvider)?.state.isSessionActive ??
                false) ||
            ref.read(activePendingToolConfirmationProvider) != null ||
            ref.read(activeChatBackendPendingInteractionProvider) != null) {
          return false;
        }
        if (deferIfTurnStopping(context, ref, hasDraft: true)) return false;
        final phase = ref.read(sendPhaseProvider);
        if (followUp == null) return phase == ChatSendPhase.idle;
        if (!canFollowUp ||
            phase == ChatSendPhase.idle ||
            phase == ChatSendPhase.awaitingConfirmation ||
            !_isLocalBackend(ref.read(currentGroupProvider))) {
          return false;
        }
        final capabilities = ref.read(chatBackendCapabilitiesProvider);
        return followUp == SendMessageDispatchMode.steer
            ? capabilities.canSteer
            : capabilities.canQueueInput;
      }

      if (!canSend || !ownsDraft()) return;
      if (voiceInputController != null &&
          voiceInputController.state.isSessionActive) {
        if (!voiceInputController.state.isListening) return;
        final editing = _editRevision;
        await voiceInputController.releaseStop();
        if (!ownsDraft() ||
            editing != _editRevision ||
            !identical(
                ref.read(voiceInputControllerProvider), voiceInputController) ||
            voiceInputController.state.errorMessage != null ||
            voiceInputController.state.committedText.isEmpty) {
          return;
        }
      }
      if (!context.mounted || !canSubmit()) return;
      final isRemote = !_isLocalBackend(sendingGroup);
      final pendingText = composerDocumentController.exportPlainText();
      final pendingAttachments = List<ChatAttachment>.from(composerAttachments);
      final messenger = ScaffoldMessenger.of(context);
      Logger.runtime(
        'ChatInput',
        'submitCurrentInput invoked',
        data: {
          'textLength': pendingText.length,
          'trimmedTextLength': pendingText.trim().length,
          'attachmentCount': pendingAttachments.length,
          'attachmentLocalIds': pendingAttachments
              .map((attachment) => attachment.localId)
              .join(','),
          'attachmentStatuses': pendingAttachments
              .map((attachment) => attachment.status.name)
              .join(','),
          'attachmentPaths': pendingAttachments
              .map((attachment) => attachment.localPath ?? '')
              .join(','),
          'attachmentDataUrlLengths': pendingAttachments
              .map(
                (attachment) =>
                    (attachment.providerFileRefJson?['data_url'] as String?)
                        ?.length ??
                    0,
              )
              .join(','),
        },
      );
      if (pendingText.trim().isEmpty && composerAttachments.isEmpty) {
        Logger.w(
          'ChatInput',
          'submitCurrentInput ignored because text and attachments are both empty',
        );
        return;
      }
      if (pendingAttachments.any((a) =>
          a.status != ChatAttachmentStatus.ready &&
          a.status != ChatAttachmentStatus.selected)) {
        final failed = pendingAttachments
            .any((p) => p.status == ChatAttachmentStatus.failed);
        messenger
          ..hideCurrentSnackBar()
          ..showSnackBar(
              SnackBar(content: Text(failed ? '有图片准备失败，请重试或移除' : '图片准备中，请稍候')));
        return;
      }
      if (pendingAttachments.isNotEmpty &&
          !backendCapabilities.canAttachFiles) {
        messenger
          ..hideCurrentSnackBar()
          ..showSnackBar(
            const SnackBar(
              content: Text('当前会话后端不支持附件。'),
              behavior: SnackBarBehavior.floating,
            ),
          );
        return;
      }
      final handledSlashCommand =
          !isRemote && followUp == null && await handleSlashCommand();
      if (handledSlashCommand || !context.mounted) {
        return;
      }
      final allowUnsupportedImageInputAttempt =
          await _confirmUnsupportedImageInputIfNeeded(
        context: context,
        attachments: pendingAttachments,
      );
      if (allowUnsupportedImageInputAttempt == null ||
          !canSubmit() ||
          composerDocumentController.exportPlainText() != pendingText ||
          !identical(
              ref.read(composerAttachmentsProvider), composerAttachments)) {
        return;
      }

      _lastSubmitted = DateTime.now();
      final submission =
          ref.read(activeComposerDraftProvider).beginSubmission();
      final request = SendMessageRequest(
        text: pendingText,
        attachments: pendingAttachments,
        dispatchMode: followUp ?? SendMessageDispatchMode.steer,
        allowUnsupportedImageInputAttempt: allowUnsupportedImageInputAttempt,
      );
      try {
        // Local sends checkpoint the input before the first database await,
        // including while a new conversation is still waiting for its ID.
        final reserved = !isRemote && sendingGroup != null
            ? chatController.sendMessageRequest(request)
            : null;
        textController.clear();
        ref.read(composerDocumentControllerProvider).setPlainText('');
        ref.read(composerAttachmentsProvider.notifier).state =
            const <ChatAttachment>[];
        await (reserved ?? chatController.sendMessageRequest(request));
        Logger.runtime(
          'ChatInput',
          'sendMessageRequest completed',
          data: {
            'textLength': pendingText.length,
            'attachmentCount': pendingAttachments.length,
            'followUp': followUp?.name,
          },
        );
      } catch (error, stackTrace) {
        Logger.e('ChatInput', 'send message request failed', error);
        Logger.e('ChatInput', 'send message request stack trace', stackTrace);
        final retained = ownsDraft() &&
            sendingGroup != null &&
            sendingGroup.isLocal &&
            sendingGroup.id == null &&
            ref
                .read(
                    draftFollowUpDispatchQueueProvider(sendingGroup.createdAt))
                .entriesForGroup(null)
                .any((item) => identical(item.request, request));
        if (!retained) submission.restoreIfEmpty();
        if (!ownsDraft() || !submission.isLatest) return;
        messenger
          ..hideCurrentSnackBar()
          ..showSnackBar(
            SnackBar(
              content: Text('发送失败：$error'),
              behavior: SnackBarBehavior.floating,
            ),
          );
      }
    }

    Future<void> toggleDictation() async {
      if (voiceInputController == null) return;
      if (voiceInputController.state.isSessionActive) {
        await voiceInputController.releaseStop();
        return;
      }
      focusNode.unfocus();
      await ref.read(speechOutputProvider).stop();
      if (!mounted ||
          !identical(
              voiceInputController, ref.read(voiceInputControllerProvider))) {
        return;
      }
      await voiceInputController.pressStart();
    }

    final canAttach = backendReady &&
        attachmentPicker != null &&
        backendCapabilities.canAttachFiles;
    final moreActions = hasDraft && (isCancellablePhase || canFollowUp);
    final expanded = focusNode.hasFocus ||
        isVoiceSessionActive ||
        importingDocument ||
        hasDraft ||
        textController.text.isNotEmpty;
    final motion = colors.core.motion;
    final duration = context.motionDuration(motion.quick);
    final corner =
        BorderRadius.circular(expanded ? radius.lg + spacing.xs : 28);
    final hasPending = ref.watch(pendingDecisionCountProvider) > 0;
    // Opening a decision covers the recording indicator. A new request by
    // itself must never interrupt someone who is still dictating.
    ref.listen(pendingDecisionExpandedProvider, (_, isOpen) {
      if (isOpen && voiceInputController != null) {
        unawaited(voiceInputController.releaseStop());
      }
    });
    const fieldKey = ValueKey('chat-input-field');
    final readyForStop = isCancellablePhase && isBootstrapReady;
    bool sameDraft() =>
        mounted && identical(ref.read(textControllerProvider), textController);

    void stopAnswer() {
      if (!sameDraft() ||
          !readyForStop ||
          ref.read(sendPhaseProvider) == ChatSendPhase.idle ||
          ref.read(sendPhaseProvider) == ChatSendPhase.awaitingConfirmation ||
          ref.read(activePendingToolConfirmationProvider) != null ||
          ref.read(activeChatBackendPendingInteractionProvider) != null) {
        return;
      }
      if (deferIfTurnStopping(context, ref)) return;
      chatController.cancelStreamSubscription();
    }

    Future<void> openActions() async {
      if (_hasDocumentImport(textController) ||
          !_choosingAttachments.add(textController)) {
        return;
      }
      final operation = Object();
      final mobile = {TargetPlatform.android, TargetPlatform.iOS}
          .contains(Theme.of(context).platform);
      final wasEditing = focusNode.hasFocus && (!mobile || keyboardHeight > 0);
      final previous = textController.value;
      final owner = ref.read(currentGroupProvider)?.id;
      Object? currentExecution() => isLocalBackend && owner != null
          ? ref.read(agentRunManagerProvider).mainTurnForGroup(owner)
          : ref.read(activeSendCancellationProvider);
      final execution = currentExecution();
      var shouldRestore = wasEditing;
      focusNode.unfocus();

      try {
        if (isVoiceSessionActive) await voiceInputController?.releaseStop();
        if (!context.mounted || !sameDraft()) return;
        final result = await chooseComposerAction(
          context,
          canAttach ? attachmentPicker : null,
          onPasteRequested: MobileInput.reportsDocumentReads
              ? () =>
                  _trackDocumentRead(operation, textController, started: false)
              : null,
          onDocumentReadStarted: () =>
              _trackDocumentRead(operation, textController, started: true),
          allowStop: moreActions && readyForStop,
          alternate: canFollowUp &&
                  hasDraft &&
                  backendCapabilities.canSteer &&
                  backendCapabilities.canQueueInput
              ? followUpMode == SendMessageDispatchMode.queue
                  ? ComposerAction.steer
                  : ComposerAction.queue
              : null,
        );
        if (!context.mounted || !sameDraft()) {
          await _discardUnownedAttachments(result.items,
              showFeedback: result.items
                  .any((item) => item.kind == ChatAttachmentKind.document));
          return;
        }
        if (result.items.isNotEmpty) {
          await _prepareAttachments(result.items);
          return;
        }
        final action = result.action;
        if (action == null) return;
        if (action == ComposerAction.settings) {
          shouldRestore = false;
          await Navigator.of(context).pushNamed(RouteConstant.settingsPage);
          return;
        }
        if (!identical(execution, currentExecution())) return;
        if (action == ComposerAction.stop) {
          stopAnswer();
        } else if (textController.text == previous.text) {
          shouldRestore = false;
          unawaited(submitCurrentInput(
              followUp: action == ComposerAction.steer
                  ? SendMessageDispatchMode.steer
                  : SendMessageDispatchMode.queue));
        }
      } catch (error) {
        if (!context.mounted || !sameDraft()) return;
        final reason =
            error is FormatException ? error.message : '无法读取附件，请检查格式、大小或访问权限';
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(reason)));
      } finally {
        _finishDocumentRead(operation);
        _choosingAttachments.remove(textController);
        if (mounted &&
            shouldRestore &&
            sameDraft() &&
            previous.text == textController.text &&
            previous.selection.isValid &&
            ModalRoute.of(this.context)?.isCurrent == true) {
          textController.selection = previous.selection;
          focusNode.requestFocus();
        }
      }
    }

    void submitDraft() {
      if (canSend && sameDraft()) {
        unawaited(submitCurrentInput(followUp: followUpMode));
      }
    }

    void activatePrimary() {
      if (!showStop) return submitDraft();
      // A second tap on the just-cleared arrow must not cancel its own send.
      if (_lastSubmitted != null &&
          DateTime.now().difference(_lastSubmitted!) < kDoubleTapTimeout) {
        return;
      }
      if (textController.text.trim().isEmpty &&
          ref.read(composerAttachmentsProvider).isEmpty) {
        stopAnswer();
      }
    }

    final showPlus = canAttach || moreActions;
    final primaryEnabled = showStop ? readyForStop : canSend;
    final showPrimary = hasDraft || showStop;
    final bar = Row(
      key: const ValueKey('chat-input-bottom-bar'),
      children: [
        if (showPlus)
          AppPressFeedback(
              enabled: !importingDocument,
              shape: const CircleBorder(),
              child: IconButton(
                  key: const ValueKey('chat-input-add-image'),
                  style: ButtonStyle(
                      overlayColor:
                          AppPressFeedback.inklessOverlay(colors.primaryText)),
                  tooltip: moreActions
                      ? AppChatIcon.more.label
                      : AppChatIcon.attach.label,
                  onPressed: importingDocument ? null : openActions,
                  constraints:
                      const BoxConstraints.tightFor(width: 44, height: 44),
                  padding: EdgeInsets.zero,
                  icon: AppIcon(AppChatIcon.attach.icon,
                      size: AppChatIcon.attach.size,
                      optical: AppChatIcon.attach.optical,
                      color: importingDocument
                          ? colors.secondaryText
                          : colors.primaryText))),
        if (expanded) const PendingDecisionButton(),
        const Spacer(),
        if (!expanded) const PendingDecisionButton(),
        if (voiceInputController != null)
          ComposerVoiceButton(
              key: const ValueKey('chat-input-voice-button'),
              phase: voiceState!.phase,
              level: voiceInputController.inputLevel,
              quiet: expanded || showStop,
              onPressed: toggleDictation),
        if (showPrimary)
          ComposerPrimaryButton(
            showStop: showStop,
            onPressed: primaryEnabled ? activatePrimary : null,
          ),
      ],
    );
    final field = TextField(
      key: fieldKey,
      focusNode: focusNode,
      controller: textController,
      enabled: true,
      minLines: 1,
      maxLines: 4,
      textAlignVertical: TextAlignVertical.center,
      textInputAction: TextInputAction.newline,
      keyboardType: TextInputType.multiline,
      style: context.uiType(16).copyWith(height: 1.5),
      decoration: InputDecoration(
        hintText: isVoiceSessionActive
            ? null
            : ref.watch(messagesProvider.select((m) => m.isEmpty))
                ? '输入消息'
                : '继续追问',
        hintStyle: context.uiType(16, color: colors.secondaryText),
        hintMaxLines: 1,
        isDense: true,
        filled: false,
        border: InputBorder.none,
        enabledBorder: InputBorder.none,
        focusedBorder: InputBorder.none,
        disabledBorder: InputBorder.none,
        errorBorder: InputBorder.none,
        focusedErrorBorder: InputBorder.none,
        contentPadding: EdgeInsets.symmetric(vertical: spacing.xxs),
      ),
      onSubmitted: (_) {
        final composing = textController.value.composing;
        if (composing.isValid && !composing.isCollapsed) return;
        submitDraft();
      },
    );
    KeyEventResult dismissSuggestions(FocusNode _, KeyEvent event) {
      final composing = textController.value.composing;
      if (event is! KeyDownEvent ||
          event.logicalKey != LogicalKeyboardKey.escape ||
          _slashSuggestionsOverlayEntry == null ||
          !sameDraft() ||
          (composing.isValid && !composing.isCollapsed)) {
        return KeyEventResult.ignored;
      }
      _dismissSlashSuggestions(keepFocus: true);
      return KeyEventResult.handled;
    }

    final commands =
        composerDocumentController.nodes.whereType<CommandComposerNode>();
    final dock = DecoratedBox(
      key: const ValueKey('chat-input-dock'),
      decoration: BoxDecoration(
        color: colors.paper,
        borderRadius: corner,
        boxShadow: [
          BoxShadow(
              color: colors.core.elevation.shadowColor.withValues(alpha: .065),
              blurRadius: 24,
              offset: const Offset(0, 6)),
          BoxShadow(
              color: colors.core.elevation.shadowColor.withValues(alpha: .045),
              blurRadius: 6,
              offset: const Offset(0, 1)),
        ],
      ),
      child: AnimatedContainer(
        duration: duration,
        curve: motion.easeOut,
        decoration: BoxDecoration(
          borderRadius: corner,
          border: Border.all(
              color: isVoiceSessionActive
                  ? colors.workflowRunning.withValues(alpha: .52)
                  : focusNode.hasFocus
                      ? colors.semantic.interaction.border
                      : colors.divider,
              width: colors.core.stroke.thin),
        ),
        child: GestureDetector(
          key: const ValueKey('chat-input-focus-surface'),
          behavior: HitTestBehavior.opaque,
          onTap: isVoiceSessionActive ? null : focusNode.requestFocus,
          child: Padding(
            padding: EdgeInsets.symmetric(
                horizontal: spacing.xxs, vertical: spacing.xxs),
            child: Stack(
              alignment: Alignment.bottomCenter,
              key: const ValueKey('chat-input-panel'),
              children: [
                AnimatedPadding(
                  padding: EdgeInsets.fromLTRB(
                      expanded || !showPlus ? spacing.md : 44 + spacing.xxs,
                      expanded ? spacing.xs : 6,
                      expanded
                          ? spacing.md
                          : spacing.xxs +
                              (hasPending ? 58 : 0) +
                              (voiceInputController != null ? 44 : 0) +
                              (showPrimary ? 44 : 0),
                      expanded ? 44 + spacing.xxs : 6),
                  duration: duration,
                  curve: motion.easeOut,
                  child: SingleChildScrollView(
                      primary: false,
                      child: KeyedSubtree(
                        key: _composerShellKey,
                        child: Container(
                          key: const ValueKey('chat-input-composer-shell'),
                          // The animated insets above also center this line
                          // in the 44-point toolbar when the field collapses.
                          constraints: const BoxConstraints(minHeight: 32),
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              if (commands.isNotEmpty)
                                Wrap(
                                    spacing: spacing.xs,
                                    runSpacing: spacing.xs,
                                    children: [
                                      for (final node in commands)
                                        _CommandChip(
                                            commandText: node.commandText,
                                            onDeleted: () =>
                                                composerDocumentController
                                                    .removeCommand(
                                                        node.commandText))
                                    ]),
                              if (isVoiceSessionActive &&
                                  (!voiceState!.isListening ||
                                      textController.text.isEmpty))
                                Row(
                                    key: const ValueKey(
                                        'chat-input-voice-status'),
                                    children: [
                                      if (voiceActivity != null) ...[
                                        ActionMark(
                                            glyph: voiceActivity,
                                            running: true,
                                            size: 14),
                                        SizedBox(width: spacing.xs)
                                      ],
                                      Flexible(
                                          child: Text(
                                              switch (voiceState.phase) {
                                                SpeechInputPhase
                                                      .requestingPermission =>
                                                  '等待麦克风授权',
                                                SpeechInputPhase.connecting =>
                                                  '正在连接',
                                                SpeechInputPhase.finalizing =>
                                                  '正在整理文字',
                                                _ => '正在聆听',
                                              },
                                              style: context.uiType(13,
                                                  color:
                                                      colors.workflowRunning))),
                                    ]),
                              Focus(
                                canRequestFocus: false,
                                onKeyEvent: dismissSuggestions,
                                child: Semantics(label: '聊天输入框', child: field),
                              ),
                              if (importingDocument) ...[
                                SizedBox(height: spacing.xxs),
                                Semantics(
                                  liveRegion: true,
                                  child: Row(children: [
                                    if (readingDocument) ...[
                                      const ActionMark(
                                          glyph: ActionGlyph.read,
                                          running: true,
                                          size: 14),
                                      SizedBox(width: spacing.xs),
                                    ],
                                    Flexible(
                                      child: Text(
                                          readingDocument ? '正在读取文档' : '等待添加附件',
                                          style: context.uiType(13,
                                              color: colors.secondaryText)),
                                    ),
                                  ]),
                                ),
                              ],
                              if (composerAttachments.isNotEmpty) ...[
                                if (imageUnsupported)
                                  TextButton(
                                      onPressed: () => ref
                                          .read(modelPickerRequestProvider(ref
                                                  .read(currentGroupProvider)
                                                  ?.id)
                                              .notifier)
                                          .state++,
                                      child: const Text('当前模型可能不支持图片，切换模型')),
                                SizedBox(height: spacing.xxs),
                                ChatInputAttachmentStrip(
                                  attachments: composerAttachments,
                                  onRetry: (item) =>
                                      _prepareAttachments([item], retry: true),
                                  onReorder: (from, to) {
                                    final photos = [
                                      ...ref.read(composerAttachmentsProvider)
                                    ];
                                    if (from < to) to--;
                                    photos.insert(to, photos.removeAt(from));
                                    ref
                                        .read(composerAttachmentsProvider
                                            .notifier)
                                        .state = photos;
                                  },
                                  onRemove: (attachment) {
                                    final next = [
                                      ...ref.read(composerAttachmentsProvider)
                                    ]..removeWhere((item) =>
                                        item.localId == attachment.localId);
                                    ref
                                        .read(composerAttachmentsProvider
                                            .notifier)
                                        .state = next;
                                    unawaited(MobileInput.releaseTemporaryImage(
                                        attachment));
                                  },
                                ),
                              ],
                            ],
                          ),
                        ),
                      )),
                ),
                bar,
              ],
            ),
          ),
        ),
      ),
    );
    return Semantics(
      container: true,
      label: '聊天输入停靠区',
      child: Padding(
        padding:
            EdgeInsets.fromLTRB(spacing.md, spacing.xxs, spacing.md, bottomGap),
        child: LayoutBuilder(builder: (context, constraints) {
          // Always leave a full tap target for the newest queued message
          // when a small keyboard and attachments compete for vertical space.
          final reserve = isLocalBackend && constraints.maxHeight >= 148
              ? 44 + spacing.xxs
              : 0.0;
          return Column(mainAxisSize: MainAxisSize.min, children: [
            if (isLocalBackend) const Flexible(child: ChatFollowUpStrip()),
            ConstrainedBox(
                constraints: BoxConstraints(
                    maxHeight: math.max(0, constraints.maxHeight - reserve)),
                child: dock),
          ]);
        }),
      ),
    );
  }

  String? _extractSlashQuery(String text) {
    final trimmedLeft = text.trimLeft();
    if (!trimmedLeft.startsWith('/')) {
      return null;
    }
    final afterSlash = trimmedLeft.substring(1);
    if (RegExp(r'\s').hasMatch(afterSlash)) {
      return null;
    }
    return afterSlash;
  }

  String? _extractSlashCommand(String text) {
    final trimmed = text.trim();
    if (!trimmed.startsWith('/')) {
      return null;
    }
    return trimmed.split(RegExp(r'\s+')).first;
  }

  List<_SlashSuggestionItem> _resolveSlashCommandSuggestions(
    String? slashQuery,
  ) {
    if (slashQuery == null) {
      return const <_SlashSuggestionItem>[];
    }
    final normalizedQuery = '/${slashQuery.toLowerCase()}';
    return _slashCommandSuggestions
        .where(
          (suggestion) =>
              suggestion.title.toLowerCase().contains(normalizedQuery),
        )
        .toList(growable: false);
  }

  List<_SlashSuggestionItem> _resolveActiveSlashSuggestions({
    required String text,
    required bool isVoiceSessionActive,
    AsyncValue<List<SkillCatalogEntry>>? skillCatalog,
  }) {
    if (!_isLocalBackend(ref.read(currentGroupProvider))) {
      return const [];
    }
    final AsyncValue<List<SkillCatalogEntry>> resolvedSkillCatalog =
        skillCatalog ?? ref.read(enabledSkillCatalogProvider);
    final slashQuery = isVoiceSessionActive ? null : _extractSlashQuery(text);
    final commandSuggestions = _resolveSlashCommandSuggestions(slashQuery);
    final slashSuggestions =
        resolvedSkillCatalog.maybeWhen<List<_SlashSuggestionItem>>(
      data: (skills) {
        if (slashQuery == null) {
          return const <_SlashSuggestionItem>[];
        }
        return skills
            .where((skill) {
              final query = slashQuery.toLowerCase();
              return skill.id.toLowerCase().contains(query) ||
                  skill.name.toLowerCase().contains(query) ||
                  skill.description.toLowerCase().contains(query);
            })
            .take(5)
            .map(
              (skill) => _SlashSuggestionItem.skill(
                title: skill.id,
                subtitle: skill.description,
                insertText: '/${skill.id}',
              ),
            )
            .toList(growable: false);
      },
      orElse: () => const <_SlashSuggestionItem>[],
    );
    return <_SlashSuggestionItem>[
      ...commandSuggestions,
      ...slashSuggestions,
    ];
  }

  Future<bool?> _confirmUnsupportedImageInputIfNeeded({
    required BuildContext context,
    required List<ChatAttachment> attachments,
  }) async {
    if (!attachments.any((a) => a.kind == ChatAttachmentKind.image)) {
      return false;
    }

    final runtime = ref.read(currentSessionRuntimeConfigProvider);
    if (runtime == null) {
      return false;
    }
    final config =
        await ref.read(sessionLlmConfigResolverProvider).resolve(runtime);
    final providerId =
        config.additionalConfig['llm.selected_provider_id'] as String?;
    final modelId = config.additionalConfig['llm.selected_model_id'] as String?;
    final runtimeSupport = config
            .additionalConfig['llm.runtime_selected_model_supports_image_input']
        as bool?;
    final staticSupport = config
        .additionalConfig['llm.selected_model_supports_image_input'] as bool?;
    final resolvedSupport = runtimeSupport ?? staticSupport;

    Logger.runtime(
      'ChatInput',
      'image input support evaluated before send',
      data: {
        'providerId': providerId ?? '',
        'modelId': modelId ?? '',
        'runtimeSupport': runtimeSupport,
        'staticSupport': staticSupport,
        'resolvedSupport': resolvedSupport,
      },
    );

    if (resolvedSupport != false) {
      return false;
    }

    if (!context.mounted) {
      return null;
    }
    final shouldContinue = await showDialog<bool>(
      context: context,
      builder: (dialogContext) {
        return AlertDialog(
          title: const Text('发送图片前确认'),
          content: const Text('当前模型可能不支持图片输入，仍然尝试发送？'),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(false),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.of(dialogContext).pop(true),
              child: const Text('仍然发送'),
            ),
          ],
        );
      },
    );
    return shouldContinue == true ? true : null;
  }
}

class _SlashSuggestionItem {
  const _SlashSuggestionItem({
    required this.title,
    required this.subtitle,
    required this.insertText,
    this.promotesToCommandNode = false,
  });

  const _SlashSuggestionItem.skill({
    required String title,
    required String subtitle,
    required String insertText,
  }) : this(
          title: title,
          subtitle: subtitle,
          insertText: insertText,
        );

  final String title;
  final String subtitle;
  final String insertText;
  final bool promotesToCommandNode;
}

class _CommandChip extends StatelessWidget {
  const _CommandChip({
    required this.commandText,
    required this.onDeleted,
  });

  final String commandText;
  final VoidCallback onDeleted;

  @override
  Widget build(BuildContext context) {
    final spacing = Theme.of(context).extension<AppSpacing>()!;
    final colors = Theme.of(context).extension<AppThemeSpec>()!;
    final radius = Theme.of(context).extension<AppRadius>()!;
    return Container(
      key: ValueKey('chat-input-command-chip-$commandText'),
      padding: EdgeInsets.symmetric(
        horizontal: spacing.xs,
        vertical: spacing.xxs + 1,
      ),
      decoration: BoxDecoration(
        color: colors.chatBackground.withValues(alpha: 0.72),
        borderRadius: BorderRadius.circular(radius.pill),
        border: Border.all(
          color: colors.semantic.text.inverse.withValues(alpha: 0.16),
        ),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            commandText,
            style: AppTypography.uiStyle(
              color: colors.primaryText,
              fontSize: 12,
              fontWeight: FontWeight.w500,
              height: 1.2,
            ),
          ),
          SizedBox(width: spacing.xxs + 1),
          Semantics(
            button: true,
            label: '移除 $commandText',
            child: AppPressFeedback(
              pressedScale: 1,
              shape: const CircleBorder(),
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: onDeleted,
                child: SizedBox.square(
                  dimension: 20,
                  child: Icon(
                    LucideIcons.x,
                    size: 14,
                    color: colors.secondaryText,
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

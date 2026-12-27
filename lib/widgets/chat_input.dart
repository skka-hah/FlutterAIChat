import 'dart:async';
import 'dart:math' as math;

import 'package:ai_chat/widgets/animations/action_mark.dart';
import 'package:ai_chat/widgets/shared/app_surface.dart';
import 'package:ai_chat/theme/app_control_style.dart';
import 'shared/app_menu.dart';
import 'shared/app_press_feedback.dart';

import 'package:ai_chat/models/composer/composer_node.dart';
import 'package:ai_chat/controllers/composer_text_editing_controller.dart';
import 'package:ai_chat/controllers/composer_voice_sync_controller.dart';
import 'package:ai_chat/controllers/voice_input_controller.dart';
import 'package:ai_chat/theme/app_theme_spec.dart';
import 'package:ai_chat/theme/app_radius.dart';
import 'package:ai_chat/theme/app_spacing.dart';
import 'package:ai_chat/theme/app_typography.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../providers/chat_providers.dart';
import 'chat_follow_up_strip.dart';
import 'chat_input_attachment_strip.dart';
import 'chat_photo_sheet.dart';
import 'voice_conversation_sheet.dart';
import '../providers/speech_output_provider.dart';
import '../services/attachments/mobile_input.dart';
import '../models/speech/speech_input_state.dart';
import 'context_window/context_window_usage_indicator.dart';
import '../models/chat/send_message_request.dart';
import '../models/chat/chat_attachment.dart';
import '../models/chat_group.dart';
import '../models/llm/llm_provider_config.dart';
import '../models/llm/llm_provider_model.dart';
import '../models/skill/skill_catalog_entry.dart';
import '../repositories/app_settings_repository.dart';
import '../services/session_runtime_config_service.dart';
import '../utils/logger.dart';
import '../pages/model_management_page.dart';

class ChatInput extends ConsumerStatefulWidget {
  const ChatInput({
    super.key,
    this.onContextWindowPressed,
  });

  final VoidCallback? onContextWindowPressed;

  @override
  ConsumerState<ChatInput> createState() => _ChatInputState();
}

class _ChatInputState extends ConsumerState<ChatInput>
    with WidgetsBindingObserver {
  final GlobalKey _modelChipKey = GlobalKey();
  final GlobalKey _composerShellKey = GlobalKey();
  static const double _modelChipFontSize = 12.2;
  static const List<_SlashSuggestionItem> _slashCommandSuggestions = [
    _SlashSuggestionItem(
      title: '/compact',
      subtitle: '压缩当前会话的历史上下文。',
      insertText: '/compact',
      promotesToCommandNode: true,
    ),
  ];
  TextEditingController? _listenedController;
  ChangeNotifier? _listenedVoiceController;
  FocusNode? _listenedFocusNode;
  OverlayEntry? _slashSuggestionsOverlayEntry;
  List<_SlashSuggestionItem> _activeSlashSuggestions =
      const <_SlashSuggestionItem>[];
  String? _selectedModelChipLabel;
  bool _imageUnsupported = false;
  bool _choosingPhotos = false;
  String? _slashSuggestionsDismissedText;
  bool _didLogComposerEditable = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _listenedController = ref.read(textControllerProvider);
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
      MobileInput.listen(_acceptSharedFiles);
      WidgetsBinding.instance.addPostFrameCallback((_) => _acceptSharedFiles());
    }
  }

  Future<void> _acceptSharedFiles() async {
    if (!mounted ||
        !ref.read(appBootstrapStateProvider).isReady ||
        ref.read(isInitializingProvider) ||
        ref.read(currentGroupProvider) == null) {
      return;
    }
    final draft = ref.read(textControllerProvider);
    try {
      if (!ref.read(chatBackendCapabilitiesProvider).canAttachFiles) {
        if (await MobileInput.hasShared && mounted) {
          throw const FormatException('当前会话不支持附件，请切换到本地会话接收分享');
        }
        return;
      }
      final items = await MobileInput.read('takeShared', onSkipped: (count) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text('有 $count 个文件未添加。一次最多分享 4 个文件，单个不超过 12 MB'),
          ));
        }
      });
      if (items.isEmpty) return;
      if (!mounted || !identical(draft, ref.read(textControllerProvider))) {
        for (final item in items) {
          await MobileInput.releaseTemporaryImage(item);
        }
        throw const FormatException('会话已切换，请在目标会话重新添加文件');
      }
      await _prepareAttachments(items);
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(e is FormatException ? e.message : '无法读取分享的文件，请检查格式和大小'),
      ));
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final voice = _listenedVoiceController;
    if (voice is! VoiceInputController || !voice.state.isSessionActive) return;
    if (state == AppLifecycleState.resumed ||
        (state == AppLifecycleState.inactive &&
            voice.state.phase == SpeechInputPhase.requestingPermission)) {
      return;
    }
    unawaited(voice.releaseStop());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    MobileInput.listen(null);
    _removeSlashSuggestionsOverlay();
    _listenedController?.removeListener(_handleTextChanged);
    _listenedVoiceController?.removeListener(_handleVoiceStateChanged);
    _listenedFocusNode?.removeListener(_handleFocusChanged);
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
        final notice = switch (voiceController.state.errorMessage) {
          'microphone_permission_denied' => '未获得麦克风权限，请检查系统设置',
          'speech_connection_failed' => '连接语音识别服务失败，请检查网络后重试',
          'speech_capture_failed' => '录音中断，请检查麦克风或耳机后重试',
          'speech_no_audio' => '没有收到声音，请检查麦克风或耳机后重试',
          'speech_no_match' => '未识别出文字，请等显示「正在聆听」后再说话',
          'speech_input_failed' => '听写中断，请检查草稿后重试',
          'speech_input_incomplete' => '已保留听写草稿，请核对后再发送',
          _ => null,
        };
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
    _syncSlashSuggestionsOverlay();
  }

  Future<void> _prepareAttachments(List<ChatAttachment> items,
      {bool retry = false}) async {
    final media = ref.read(chatAttachmentStorageServiceProvider);
    final workspace = ref.read(currentGroupProvider)?.workspaceId;
    final storage =
        workspace == null ? media : media?.forWorkspace(() async => workspace);
    final draft = ref.read(composerAttachmentsProvider.notifier);
    ChatAttachment pending(ChatAttachment p) => storage == null || p.kind == ChatAttachmentKind.document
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
        await MobileInput.releaseTemporaryImage(item);
      } catch (error) {
        Logger.w('ChatInput', 'Failed to prepare photo: ${error.runtimeType}');
        result = item.copyWith(status: ChatAttachmentStatus.failed);
      }
      if (!stillPreparing()) return;
      draft.state = [
        for (final photo in draft.state)
          if (photo.localId == item.localId) result else photo
      ];
    }
  }

  // The chip and popup must agree even before a draft has a session runtime.
  (LlmProviderConfig, LlmProviderModel?)? _displaySelection(
      List<LlmProviderConfig> providers, String? providerId, String? modelId) {
    if (providers.isEmpty) return null;
    final provider = providers.firstWhere((item) => item.id == providerId,
        orElse: () => providers.first);
    final model =
        provider.models.where((item) => item.id == modelId).firstOrNull ??
            provider.models.firstOrNull;
    return (provider, model);
  }

  Future<void> _refreshModelChipLabel(AppSettingsRepository repository) async {
    if (!mounted) return;
    final modelGroup = ref.read(currentGroupProvider);
    if (!_isLocalBackend(modelGroup)) return;
    final runtime = ref.read(currentSessionRuntimeConfigProvider);
    final providers = await repository.getProviders();
    final saved = runtime == null ? await repository.getSelectionState() : null;
    final selection = _displaySelection(
            providers,
            runtime?.providerId ?? saved?.selectedProviderId,
            runtime?.modelId ?? saved?.selectedModelId);
    // An existing session keeps its model until the user changes it. Do not
    // show a fallback model as active after a provider or model was removed.
    final missing = runtime != null && (selection?.$1.id != runtime.providerId ||
        selection?.$2?.id != runtime.modelId);
    final displayedModel = missing ? null : selection?.$2;
    final nextLabel = missing ? '${runtime.modelId} · 不可用' : displayedModel?.displayName;
    if (!mounted ||
        !identical(ref.read(currentGroupProvider), modelGroup) ||
        ref.read(currentSessionRuntimeConfigProvider) != runtime) {
      return;
    }
    final resolvedLabel = nextLabel ?? '未配置模型';
    final unsupported = displayedModel?.supportsImageInput == false;
    if (_selectedModelChipLabel == resolvedLabel &&
        unsupported == _imageUnsupported) {
      return;
    }
    setState(() {
      _selectedModelChipLabel = resolvedLabel;
      _imageUnsupported = unsupported;
    });
  }

  bool _isLocalBackend(ChatGroup? group) =>
      group == null || group.backendId == localAgentBackendId;

  void _removeSlashSuggestionsOverlay() {
    _slashSuggestionsOverlayEntry?.remove();
    _slashSuggestionsOverlayEntry = null;
  }

  void _dismissSlashSuggestions() {
    _slashSuggestionsDismissedText = _listenedController?.text;
    _listenedFocusNode?.unfocus();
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
      _slashSuggestionsOverlayEntry = OverlayEntry(
        builder: (context) => _AnchoredSlashSuggestionsOverlay(
          anchorRect: _resolveSlashSuggestionsAnchorRect(
            composerRenderObject: composerRenderObject,
            overlay: overlay,
          ),
          suggestions: _activeSlashSuggestions,
          onSelected: _handleSlashSuggestionSelected,
          onDismiss: _dismissSlashSuggestions,
        ),
      );
      Overlay.of(context).insert(_slashSuggestionsOverlayEntry!);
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
    final focusNode = ref.watch(focusNodeProvider);
    final chatController = ref.read(chatControllerProvider);
    final voiceInputController = ref.watch(voiceInputControllerProvider);
    final composerDocumentController =
        ref.watch(composerDocumentControllerProvider);
    if (!identical(textController, _listenedController)) {
      _listenedController?.removeListener(_handleTextChanged);
      _listenedController = textController..addListener(_handleTextChanged);
      composerDocumentController.setPlainText(textController.text);
      _slashSuggestionsDismissedText = null;
      _selectedModelChipLabel = null;
      _imageUnsupported = false;
    }
    final attachmentPicker = ref.watch(chatAttachmentPickerServiceProvider);

    Future<void> pickPhotos() async {
      if (_choosingPhotos || attachmentPicker == null) return;
      _choosingPhotos = true;
      focusNode.unfocus();
      try {
        final picked = await chooseChatPhotos(context, attachmentPicker);
        if (!mounted ||
            picked.isEmpty ||
            !identical(textController, ref.read(textControllerProvider))) {
          return;
        }
        await _prepareAttachments(picked);
      } catch (error) {
        if (!context.mounted) return;
        final reason =
            error is FormatException ? error.message : '无法读取附件，请检查格式、大小或访问权限';
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(reason)));
      } finally {
        _choosingPhotos = false;
      }
    }

    final composerAttachments = ref.watch(composerAttachmentsProvider);
    final spacing = Theme.of(context).extension<AppSpacing>()!;
    final radius = Theme.of(context).extension<AppRadius>()!;
    final colors = Theme.of(context).extension<AppThemeSpec>()!;
    final backendId = ref.watch(
      currentGroupProvider.select((group) => group?.backendId),
    );
    final isLocalBackend =
        backendId == null || backendId == localAgentBackendId;
    final contextWindowSnapshot =
        isLocalBackend ? ref.watch(contextWindowSnapshotProvider) : null;
    final backendCapabilities = ref.watch(chatBackendCapabilitiesProvider);
    final skillCatalog =
        isLocalBackend ? ref.watch(enabledSkillCatalogProvider) : null;
    AppSettingsRepository? settingsRepository;
    if (isLocalBackend) {
      try {
        settingsRepository = ref.read(appSettingsRepositoryProvider);
      } on UnimplementedError {
        settingsRepository = null;
      }
    }
    if (settingsRepository != null) {
      final repository = settingsRepository;
      // Session selection loads the persisted model after the group changes.
      ref.watch(currentSessionRuntimeConfigProvider);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          _refreshModelChipLabel(repository);
        }
      });
    }
    final voiceState = voiceInputController?.state;
    final hasVoiceInput = voiceInputController != null;
    final voiceConfig = ref.watch(speechInputConfigProvider).valueOrNull;
    final isVoiceListening = voiceState?.isListening ?? false;
    final isVoiceSessionActive = voiceState?.isSessionActive ?? false;
    final voiceActivity = switch (voiceState?.phase) {
      SpeechInputPhase.connecting => ActionGlyph.process,
      SpeechInputPhase.finalizing => ActionGlyph.writing,
      _ => null,
    };

    final bottomSafeArea = MediaQuery.of(context).padding.bottom;
    final keyboardHeight = MediaQuery.of(context).viewInsets.bottom;
    final isAwaitingConfirmation =
        sendPhase == ChatSendPhase.awaitingConfirmation ||
            ref.watch(activePendingToolConfirmationProvider) != null ||
            ref.watch(activeChatBackendPendingInteractionProvider) != null;
    final isBackendBusy = sendPhase != ChatSendPhase.idle;
    final isCancellablePhase =
        backendCapabilities.canStop && isBackendBusy && !isAwaitingConfirmation;
    final isBlockingPhase =
        isBackendBusy && !isCancellablePhase && !isAwaitingConfirmation;
    final isBootstrapReady = bootstrapState.isReady;
    final isComposerLocked = isVoiceSessionActive;
    final isComposerEditable = !isComposerLocked;
    final startupProbe = ref.read(bootstrapStartupProbeProvider);
    final composerPreviewText = composerDocumentController.exportPlainText();
    final showFollowUp = isLocalBackend &&
        isBackendBusy &&
        isBootstrapReady &&
        isComposerEditable &&
        !isAwaitingConfirmation &&
        (backendCapabilities.canSteer || backendCapabilities.canQueueInput) &&
        (composerPreviewText.isNotEmpty || composerAttachments.isNotEmpty) &&
        _extractSlashCommand(composerPreviewText) != '/compact';
    final composerValue =
        composerPreviewText.trim().isEmpty ? '空白' : composerPreviewText;
    final sendButtonLabel = isCancellablePhase
        ? '停止生成'
        : isAwaitingConfirmation
            ? '等待工具确认'
            : '发送消息';
    final isSendButtonEnabled = isBootstrapReady &&
        (isCancellablePhase ||
            (isComposerEditable && !isBlockingPhase && !isAwaitingConfirmation));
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
    if (isComposerEditable && !_didLogComposerEditable) {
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
        if (!ownsDraft() ||
            !ref.read(appBootstrapStateProvider).isReady ||
            (ref.read(voiceInputControllerProvider)?.state.isSessionActive ??
                false) ||
            ref.read(activePendingToolConfirmationProvider) != null ||
            ref.read(activeChatBackendPendingInteractionProvider) != null) {
          return false;
        }
        final phase = ref.read(sendPhaseProvider);
        if (followUp == null) return phase == ChatSendPhase.idle;
        if (!showFollowUp ||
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

      if (!canSubmit()) return;
      final isRemote =
          sendingGroup != null && sendingGroup.backendId != localAgentBackendId;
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
      if (!isComposerEditable) {
        Logger.w(
          'ChatInput',
          'submitCurrentInput ignored because composer is locked',
        );
        return;
      }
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

      final submission =
          ref.read(activeComposerDraftProvider).beginSubmission();
      try {
        textController.clear();
        ref.read(composerDocumentControllerProvider).setPlainText('');
        ref.read(composerAttachmentsProvider.notifier).state =
            const <ChatAttachment>[];
        await chatController.sendMessageRequest(
          SendMessageRequest(
            text: pendingText,
            attachments: pendingAttachments,
            dispatchMode: followUp ?? SendMessageDispatchMode.steer,
            allowUnsupportedImageInputAttempt:
                allowUnsupportedImageInputAttempt,
          ),
        );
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
        submission.restoreIfEmpty();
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

    void requestComposerFocus() {
      if (!isComposerEditable) {
        return;
      }
      FocusScope.of(context).requestFocus(focusNode);
    }

    Future<void> openModelPicker() async {
      final repository = settingsRepository;
      final modelGroup = ref.read(currentGroupProvider);
      if (repository == null || !_isLocalBackend(modelGroup)) {
        return;
      }
      // Android can leave the editor focused after Back hides the keyboard.
      // Restoring that focus when the popup closes would reopen the keyboard.
      if (keyboardHeight == 0 && focusNode.hasFocus) {
        focusNode.unfocus();
      }
      bool stillSelected() =>
          mounted && identical(ref.read(currentGroupProvider), modelGroup);
      final navigator = Navigator.of(context);
      final overlayState = Overlay.of(context);
      final providers = await repository.getProviders();
      if (!context.mounted || !overlayState.mounted || !stillSelected()) {
        return;
      }
      final runtime = ref.read(currentSessionRuntimeConfigProvider);
      if (providers.isEmpty) {
        await navigator.push(
          MaterialPageRoute(
            builder: (_) => ModelManagementPage(repository: repository),
          ),
        );
        return;
      }

      final saved =
          runtime == null ? await repository.getSelectionState() : null;
      if (!context.mounted ||
          !overlayState.mounted ||
          !stillSelected() ||
          ref.read(currentSessionRuntimeConfigProvider) != runtime) {
        return;
      }
      final (provider, model) = _displaySelection(
          providers,
          runtime?.providerId ?? saved?.selectedProviderId,
          runtime?.modelId ?? saved?.selectedModelId)!;
      final renderObject =
          _modelChipKey.currentContext?.findRenderObject() as RenderBox?;
      final overlay = overlayState.context.findRenderObject() as RenderBox?;
      if (renderObject == null || overlay == null) {
        return;
      }
      final offset = renderObject.localToGlobal(Offset.zero, ancestor: overlay);
      final anchorRect = offset & renderObject.size;

      final result = await showGeneralDialog<_ModelSelectionResult>(
        context: context,
        barrierDismissible: true,
        barrierLabel: 'dismiss-model-menu',
        barrierColor: Colors.transparent,
        transitionDuration: context.motionDuration(colors.core.motion.quick),
        pageBuilder: (context, _, __) => _AnchoredModelMenuDialog(
          anchorRect: anchorRect,
          providers: providers,
          initialProviderId: provider.id,
          selectedModelId: model?.id,
        ),
        transitionBuilder: (context, animation, _, child) => FadeTransition(
            opacity:
                animation.drive(CurveTween(curve: colors.core.motion.easeOut)),
            child: child),
      );

      if (!stillSelected() || result == null) {
        return;
      }

      final runtimeGroupId =
          modelGroup?.id ?? SessionRuntimeConfigService.draftGroupId;
      final updatedRuntime =
          await ref.read(sessionRuntimeConfigServiceProvider).updateRuntime(
                groupId: runtimeGroupId,
                providerId: result.providerId,
                modelId: result.modelId,
              );
      if (!stillSelected()) return;
      ref.read(currentSessionRuntimeConfigProvider.notifier).state =
          updatedRuntime;
      await repository.selectProviderAndModel(
        providerId: result.providerId,
        modelId: result.modelId,
      );
      await _refreshModelChipLabel(repository);
    }

    ref.listen(modelPickerRequestProvider(ref.watch(currentGroupProvider)?.id),
        (_, __) {
      if (mounted && isLocalBackend) unawaited(openModelPicker());
    });

    final modelChipLabel = !isLocalBackend
        ? backendId.toUpperCase()
        : settingsRepository == null
            ? '未配置模型'
            : (_selectedModelChipLabel ?? '未配置模型');
    final modelPicker = Padding(
      padding: EdgeInsets.only(right: spacing.xxs + 2),
      child: KeyedSubtree(
        key: _modelChipKey,
        child: AppPressFeedback(
          enabled: settingsRepository != null,
          pressedScale: 0.97,
          child: OutlinedButton(
            key: const ValueKey('chat-input-model-chip'),
            onPressed: settingsRepository == null ? null : openModelPicker,
            style: OutlinedButton.styleFrom(
              minimumSize: const Size(0, 44),
              foregroundColor: colors.primaryText,
              padding: EdgeInsets.symmetric(horizontal: spacing.xs),
              side: BorderSide.none,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(radius.md),
              ),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Flexible(
                  child: Text(
                    modelChipLabel,
                    overflow: TextOverflow.ellipsis,
                    style: AppTypography.uiStyle(
                      color: colors.primaryText,
                      fontSize: _modelChipFontSize,
                      fontWeight: FontWeight.w400,
                      height: 1.2,
                    ),
                  ),
                ),
                if (isLocalBackend) ...[
                  SizedBox(width: spacing.xxs),
                  Icon(Icons.keyboard_arrow_down_rounded,
                      size: 16, color: colors.secondaryText),
                ],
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
        padding: EdgeInsets.fromLTRB(
          spacing.md - 2,
          spacing.xxs,
          spacing.md - 2,
          keyboardHeight > 0 ? spacing.xxs : spacing.xs + bottomSafeArea,
        ),
        child: DecoratedBox(
          key: const ValueKey('chat-input-dock'),
          // 阴影承载层：必须位于 ClipRRect 之外，否则会被裁剪掉，
          // 失去悬浮感（这正是之前“贴在背景上”的根因）。
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [
                // Keep the composer legible over text and photos without
                // re-filtering the scrolling timeline on every frame.
                colors.paper.withValues(alpha: 0.96),
                colors.paper.withValues(alpha: 0.98),
                colors.paper.withValues(alpha: 0.99),
              ],
              stops: const [0, 0.42, 1],
            ),
            borderRadius: BorderRadius.circular(radius.lg + 8),
            boxShadow: [
              // 远环境阴影：大范围柔和，营造漂浮高度
              BoxShadow(
                color:
                    colors.core.elevation.shadowColor.withValues(alpha: 0.055),
                blurRadius: 32,
                spreadRadius: 1,
                offset: const Offset(0, 10),
              ),
              // 近接触阴影：定义底部边界、增加厚度
              BoxShadow(
                color:
                    colors.core.elevation.shadowColor.withValues(alpha: 0.08),
                blurRadius: 18,
                spreadRadius: -4,
                offset: const Offset(0, 9),
              ),
              // 顶部内白光高亮：表面上缘提亮一道，模拟玻璃凸起反光
              BoxShadow(
                color: colors.semantic.text.inverse.withValues(alpha: 0.26),
                blurRadius: 8,
                offset: const Offset(0, -3),
              ),
            ],
          ),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(radius.lg + 8),
            child: RepaintBoundary(
              child: AnimatedContainer(
                duration: context.motionDuration(colors.core.motion.quick),
                curve: colors.core.motion.easeOut,
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(radius.lg + 8),
                  border: Border.all(
                    color: focusNode.hasFocus
                        ? colors.semantic.interaction.border
                        : colors.divider,
                    width: colors.core.stroke.thin,
                  ),
                ),
                child: GestureDetector(
                  key: const ValueKey('chat-input-focus-surface'),
                  behavior: HitTestBehavior.opaque,
                  onTap: requestComposerFocus,
                  child: Padding(
                    padding: EdgeInsets.fromLTRB(
                      spacing.sm,
                      spacing.xxs + 3,
                      spacing.xs,
                      spacing.xxs + 3,
                    ),
                    child: Semantics(
                      container: true,
                      label: '聊天输入主面板',
                      child: Column(
                        key: const ValueKey('chat-input-panel'),
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (isLocalBackend) const ChatFollowUpStrip(),
                          Semantics(
                            container: true,
                            textField: true,
                            enabled: isComposerEditable,
                            focused: focusNode.hasFocus,
                            label: '聊天输入框',
                            hint: '输入消息',
                            value: composerValue,
                            child: KeyedSubtree(
                              key: _composerShellKey,
                              child: Container(
                                key:
                                    const ValueKey('chat-input-composer-shell'),
                                child: Column(
                                  mainAxisSize: MainAxisSize.min,
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    if (composerDocumentController.nodes
                                        .whereType<CommandComposerNode>()
                                        .isNotEmpty)
                                      Padding(
                                        padding: EdgeInsets.fromLTRB(
                                          spacing.xs,
                                          spacing.xxs + 2,
                                          spacing.xs,
                                          0,
                                        ),
                                        child: Wrap(
                                          spacing: spacing.xxs + 2,
                                          runSpacing: spacing.xxs + 2,
                                          children: composerDocumentController
                                              .nodes
                                              .whereType<CommandComposerNode>()
                                              .map(
                                                (node) => _CommandChip(
                                                  commandText: node.commandText,
                                                  onDeleted: () {
                                                    ref
                                                        .read(
                                                          composerDocumentControllerProvider,
                                                        )
                                                        .removeCommand(
                                                          node.commandText,
                                                        );
                                                  },
                                                ),
                                              )
                                              .toList(growable: false),
                                        ),
                                      ),
                                    if (isVoiceSessionActive)
                                      Padding(
                                        padding: EdgeInsets.fromLTRB(
                                          spacing.xs,
                                          spacing.xxs + 2,
                                          spacing.xs,
                                          0,
                                        ),
                                        child: Row(
                                          key: const ValueKey(
                                              'chat-input-voice-status'),
                                          mainAxisSize: MainAxisSize.min,
                                          children: [
                                            if (voiceActivity != null)
                                              ActionMark(
                                                glyph: voiceActivity,
                                                running: true,
                                                size: 14,
                                              )
                                            else
                                              Container(
                                                key: const ValueKey(
                                                  'chat-input-voice-status-dot',
                                                ),
                                                width: 8,
                                                height: 8,
                                                margin: const EdgeInsets.all(3),
                                                decoration: BoxDecoration(
                                                  color: colors.workflowRunning,
                                                  shape: BoxShape.circle,
                                                ),
                                              ),
                                            SizedBox(width: spacing.xxs + 2),
                                            Text(
                                              switch (voiceState?.phase) {
                                                SpeechInputPhase
                                                      .requestingPermission =>
                                                  '等待麦克风授权',
                                                SpeechInputPhase.connecting =>
                                                  '正在连接',
                                                SpeechInputPhase.finalizing =>
                                                  '正在整理文字',
                                                _ => '正在聆听',
                                              },
                                              style: AppTypography.uiStyle(
                                                color: colors.workflowRunning,
                                                fontSize: 11.8,
                                                height: 1.2,
                                              ),
                                            ),
                                          ],
                                        ),
                                      ),
                                    ConstrainedBox(
                                      constraints:
                                          const BoxConstraints(minHeight: 36),
                                      child: TextField(
                                        key: const ValueKey('chat-input-field'),
                                        focusNode: focusNode,
                                        controller: textController,
                                        enabled: isComposerEditable,
                                        minLines: 1,
                                        maxLines: 4,
                                        textAlignVertical:
                                            TextAlignVertical.center,
                                        textInputAction:
                                            TextInputAction.newline,
                                        keyboardType: TextInputType.multiline,
                                        style: AppTypography.uiStyle(
                                          color: colors.primaryText,
                                          fontSize: 15,
                                          height: 1.34,
                                        ),
                                        decoration: InputDecoration(
                                          hintText: '继续追问，或补充你的要求',
                                          hintStyle: AppTypography.uiStyle(
                                            color:
                                                colors.secondaryText.withValues(
                                              alpha: 0.66,
                                            ),
                                            fontSize: 14,
                                            height: 1.28,
                                          ),
                                          isDense: true,
                                          filled: false,
                                          border: InputBorder.none,
                                          enabledBorder: InputBorder.none,
                                          focusedBorder: InputBorder.none,
                                          disabledBorder: InputBorder.none,
                                          errorBorder: InputBorder.none,
                                          focusedErrorBorder: InputBorder.none,
                                          contentPadding: EdgeInsets.fromLTRB(
                                            spacing.xs,
                                            spacing.xxs + 2,
                                            spacing.xs,
                                            spacing.xxs + 2,
                                          ),
                                        ),
                                        onSubmitted: (_) {
                                          submitCurrentInput();
                                        },
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                          if (composerAttachments.isNotEmpty) ...[
                            if (isLocalBackend && _imageUnsupported)
                              TextButton.icon(
                                  onPressed: openModelPicker,
                                  icon:
                                      const Icon(Icons.info_outline, size: 16),
                                  label: const Text('当前模型可能不支持图片，切换模型')),
                            SizedBox(height: spacing.xxs + 2),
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
                                    .read(composerAttachmentsProvider.notifier)
                                    .state = photos;
                              },
                              onRemove: (attachment) {
                                final nextAttachments = [
                                  ...ref.read(composerAttachmentsProvider)
                                ]..removeWhere(
                                    (item) =>
                                        item.localId == attachment.localId,
                                  );
                                ref
                                    .read(composerAttachmentsProvider.notifier)
                                    .state = nextAttachments;
                              },
                            ),
                          ],
                          SizedBox(height: spacing.xxs + 2),
                          Semantics(
                            container: true,
                            label: '输入辅助操作栏',
                            child: Row(
                              key: const ValueKey('chat-input-bottom-bar'),
                              crossAxisAlignment: CrossAxisAlignment.center,
                              children: [
                                if (attachmentPicker != null &&
                                    backendCapabilities.canAttachFiles)
                                  Padding(
                                    padding:
                                        EdgeInsets.only(right: spacing.xxs + 2),
                                    child: AppPressFeedback(
                                      enabled: isComposerEditable,
                                      child: IconButton(
                                        key: const ValueKey(
                                            'chat-input-add-image'),
                                        tooltip: '添加图片',
                                        onPressed: isComposerLocked
                                            ? null
                                            : pickPhotos,
                                        icon: const Icon(Icons.add_rounded),
                                      ),
                                    ),
                                  ),
                                if (hasVoiceInput)
                                  Padding(
                                    padding:
                                        EdgeInsets.only(right: spacing.xxs + 2),
                                    child: GestureDetector(
                                      key: const ValueKey(
                                          'chat-input-voice-button'),
                                      onTap: () async {
                                        if (isVoiceSessionActive) {
                                          await voiceInputController
                                              .releaseStop();
                                          return;
                                        }
                                        if (isComposerLocked) {
                                          return;
                                        }
                                        await ref.read(speechOutputProvider).stop();
                                        if (!mounted || !identical(voiceInputController,
                                            ref.read(voiceInputControllerProvider))) {
                                          return;
                                        }
                                        await voiceInputController.pressStart();
                                      },
                                      child: AppPressFeedback(
                                        enabled: !isComposerLocked ||
                                            isVoiceSessionActive,
                                        child: Container(
                                          key: const ValueKey(
                                              'chat-input-voice-button-shell'),
                                          width: 40,
                                          height: 40,
                                          decoration: BoxDecoration(
                                            shape: BoxShape.circle,
                                            color: isVoiceListening
                                                ? colors.workflowRunning
                                                    .withValues(alpha: 0.16)
                                                : colors
                                                    .settingsPanelBackground,
                                            border: Border.all(
                                              color: isVoiceListening
                                                  ? colors.workflowRunning
                                                      .withValues(alpha: 0.48)
                                                  : colors.divider,
                                            ),
                                          ),
                                          child: Tooltip(
                                            message: isVoiceSessionActive
                                                ? '停止听写'
                                                : '开始听写',
                                            child: Icon(
                                              Icons.mic_none_rounded,
                                              size: 18,
                                              color: isVoiceListening
                                                  ? colors.workflowRunning
                                                  : colors.secondaryText,
                                            ),
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                                Expanded(
                                  child: Align(
                                    alignment: Alignment.centerLeft,
                                    child: modelPicker,
                                  ),
                                ),
                                if (showFollowUp)
                                  AppPressFeedback(
                                    child: PopupMenuButton<
                                        SendMessageDispatchMode>(
                                      key: ObjectKey(textController),
                                      tooltip: '追加要求',
                                      popUpAnimationStyle:
                                          appMenuAnimation(context),
                                      onSelected: (mode) =>
                                          submitCurrentInput(followUp: mode),
                                      itemBuilder: (context) => [
                                        if (backendCapabilities.canSteer)
                                          appMenuItem(
                                            context,
                                            value:
                                                SendMessageDispatchMode.steer,
                                            icon: Icons.add_comment_outlined,
                                            label: '补充本轮',
                                          ),
                                        if (backendCapabilities.canQueueInput)
                                          appMenuItem(
                                            context,
                                            value:
                                                SendMessageDispatchMode.queue,
                                            icon: Icons.playlist_add_rounded,
                                            label: '排到下一轮',
                                          ),
                                      ],
                                      child: SizedBox.square(
                                        key: const ValueKey(
                                            'chat-input-follow-up'),
                                        dimension: 44,
                                        child: Icon(Icons.add_comment_outlined,
                                            size: 20, color: colors.actionInk),
                                      ),
                                    ),
                                  )
                                else if (contextWindowSnapshot != null)
                                  contextWindowSnapshot.maybeWhen(
                                    data: (snapshot) {
                                      if (snapshot == null) {
                                        return const SizedBox.shrink();
                                      }
                                      return Padding(
                                        padding: EdgeInsets.only(
                                            right: spacing.xxs + 2),
                                        child: ContextWindowUsageIndicator(
                                          snapshot: snapshot,
                                          onTap:
                                              widget.onContextWindowPressed ??
                                                  () {},
                                        ),
                                      );
                                    },
                                    orElse: () => const SizedBox.shrink(),
                                  ),
                                if (voiceConfig != null &&
                                    voiceConfig.isValid &&
                                    hasVoiceInput &&
                                    isLocalBackend &&
                                    isBootstrapReady &&
                                    !isBackendBusy &&
                                    !isVoiceSessionActive &&
                                    !isAwaitingConfirmation &&
                                    composerPreviewText.isEmpty &&
                                    composerAttachments.isEmpty)
                                  VoiceConversationButton(config: voiceConfig)
                                else
                                Semantics(
                                  container: true,
                                  button: true,
                                  enabled: isSendButtonEnabled,
                                  label: sendButtonLabel,
                                  child: AppPressFeedback(
                                    child: SizedBox(
                                      width: 40,
                                      height: 40,
                                      child: FilledButton(
                                        style: FilledButton.styleFrom(
                                          padding: EdgeInsets.zero,
                                          shape: const CircleBorder(),
                                          backgroundColor:
                                              isAwaitingConfirmation
                                                  ? colors.secondaryText
                                                      .withValues(alpha: 0.82)
                                                  : colors.workflowRunning
                                                      .withValues(alpha: 0.88),
                                          foregroundColor:
                                              colors.semantic.text.inverse,
                                          elevation: 0,
                                          shadowColor: Colors.transparent,
                                        ),
                                        key: const ValueKey(
                                          'chat-input-send-button',
                                        ),
                                        onPressed: isSendButtonEnabled
                                            ? () {
                                                Logger.i(
                                                  'ChatInput',
                                                  'send button pressed',
                                                );
                                                if (isCancellablePhase) {
                                                  Logger.i('ChatInput',
                                                      'send button mapped to cancel active stream');
                                                  chatController
                                                      .cancelStreamSubscription();
                                                  return;
                                                }

                                                if (isBlockingPhase ||
                                                    isAwaitingConfirmation) {
                                                  Logger.w(
                                                    'ChatInput',
                                                    'send button ignored because send is blocked',
                                                  );
                                                  return;
                                                }

                                                submitCurrentInput();
                                              }
                                            : null,
                                        child: AnimatedSwitcher(
                                          duration: context.motionDuration(
                                              colors.core.motion.quick),
                                          child: isCancellablePhase
                                              ? const Icon(
                                                  Icons.stop_rounded,
                                                  key: ValueKey(
                                                      'chat-input-stop-icon'),
                                                  size: 18,
                                                )
                                              : isBlockingPhase
                                                  ? SizedBox(
                                                      width: 16,
                                                      height: 16,
                                                      child:
                                                          CircularProgressIndicator(
                                                        strokeWidth: 2,
                                                        valueColor:
                                                            AlwaysStoppedAnimation<
                                                                Color>(
                                                          colors.semantic.text
                                                              .inverse,
                                                        ),
                                                      ),
                                                    )
                                                  : Icon(
                                                      Icons
                                                          .arrow_upward_rounded,
                                                      key: ValueKey(
                                                          sendButtonLabel),
                                                      size: 18,
                                                    ),
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  String? _extractSlashQuery(String text) {
    final trimmedLeft = text.trimLeft();
    if (!trimmedLeft.startsWith('/')) {
      return null;
    }
    final firstLine = trimmedLeft.split('\n').first;
    final afterSlash = firstLine.substring(1);
    if (afterSlash.contains(' ')) {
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
    final backendId = ref.read(currentGroupProvider)?.backendId;
    if (backendId != null && backendId != localAgentBackendId) {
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

class _ModelSelectionResult {
  const _ModelSelectionResult({
    required this.providerId,
    required this.modelId,
  });

  final String providerId;
  final String modelId;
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
          GestureDetector(
            onTap: onDeleted,
            child: Icon(
              Icons.close_rounded,
              size: 14,
              color: colors.secondaryText,
            ),
          ),
        ],
      ),
    );
  }
}

class _AnchoredModelMenuDialog extends StatefulWidget {
  const _AnchoredModelMenuDialog({
    required this.anchorRect,
    required this.providers,
    required this.initialProviderId,
    required this.selectedModelId,
  });

  final Rect anchorRect;
  final List<LlmProviderConfig> providers;
  final String initialProviderId;
  final String? selectedModelId;

  @override
  State<_AnchoredModelMenuDialog> createState() =>
      _AnchoredModelMenuDialogState();
}

class _AnchoredModelMenuDialogState extends State<_AnchoredModelMenuDialog> {
  late String _activeProviderId;
  bool _showProviderPanel = false;

  @override
  void initState() {
    super.initState();
    _activeProviderId = widget.initialProviderId;
  }

  LlmProviderConfig get _activeProvider {
    return widget.providers.firstWhere(
      (provider) => provider.id == _activeProviderId,
      orElse: () => widget.providers.first,
    );
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).extension<AppThemeSpec>()!;
    final gap = colors.core.spacing;
    final provider = _activeProvider;
    return _AnchoredMenuPanel(
      key: const ValueKey('chat-input-model-menu'),
      anchor: widget.anchorRect,
      onDismiss: () => Navigator.of(context).pop(),
      header: Column(mainAxisSize: MainAxisSize.min, children: [
        _PickerActionTile(
          title: _showProviderPanel ? '切换 Provider' : provider.name,
          leading: Icons.hub_outlined,
          trailing: AnimatedRotation(
            duration: context.motionDuration(colors.core.motion.quick),
            curve: colors.core.motion.easeOut,
            turns: _showProviderPanel ? .5 : 0,
            child: Icon(Icons.keyboard_arrow_down_rounded,
                size: 18, color: colors.secondaryText),
          ),
          onTap: () => setState(() => _showProviderPanel = !_showProviderPanel),
        ),
        Divider(height: gap.sm, indent: gap.sm, endIndent: gap.sm),
      ]),
      listKey: ValueKey((_showProviderPanel, provider.id)),
      children: [
        if (_showProviderPanel)
          for (final item in widget.providers)
            _PickerActionTile(
              title: item.name,
              selected: item.id == provider.id,
              onTap: () => setState(() {
                _activeProviderId = item.id;
                _showProviderPanel = false;
              }),
            )
        else if (provider.models.isEmpty)
          Padding(
              padding: EdgeInsets.all(gap.md),
              child: Text('还没有可选模型', style: context.captionStyle))
        else
          for (final model in provider.models)
            _PickerActionTile(
              title: model.displayName,
              selected: provider.id == widget.initialProviderId &&
                  model.id == widget.selectedModelId,
              onTap: () => Navigator.of(context).pop(
                _ModelSelectionResult(
                    providerId: provider.id, modelId: model.id),
              ),
            ),
      ],
    );
  }
}

/// Keep both composer menus attached to their trigger, including above the IME.
class _AnchoredMenuPanel extends StatelessWidget {
  const _AnchoredMenuPanel({
    super.key,
    required this.anchor,
    required this.onDismiss,
    required this.children,
    this.header,
    this.listKey,
  });
  final Rect anchor;
  final VoidCallback onDismiss;
  final Widget? header;
  final Key? listKey;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).extension<AppThemeSpec>()!;
    final gap = colors.core.spacing;
    final motion = colors.core.motion;
    final media = MediaQuery.of(context);
    final width = math.min(
        media.size.width < 700 ? 300.0 : 340.0,
        math.max(
            0.0, media.size.width - 2 * gap.md - media.padding.horizontal));
    final left = anchor.left.clamp(
        media.padding.left + gap.md,
        math.max(media.padding.left + gap.md,
            media.size.width - media.padding.right - gap.md - width));
    final above = anchor.top - media.padding.top - gap.lg;
    final below = media.size.height -
        anchor.bottom -
        gap.lg -
        math.max(media.padding.bottom, media.viewInsets.bottom);
    final up = above >= below;
    final height = math.max(0.0, math.max(above, below));
    final alignment = up ? Alignment.bottomLeft : Alignment.topLeft;
    final duration = context.motionDuration(motion.quick);
    final pinHeader = header != null && height > media.textScaler.scale(140);
    return Material(
      type: MaterialType.transparency,
      child: Stack(children: [
        Positioned.fill(
            child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: onDismiss,
                excludeFromSemantics: true)),
        Positioned(
          left: left.toDouble(),
          width: width,
          top: up ? null : anchor.bottom + gap.xs,
          bottom: up ? media.size.height - anchor.top + gap.xs : null,
          child: TweenAnimationBuilder<double>(
            tween: Tween(begin: 0, end: 1),
            duration: duration,
            curve: motion.easeOut,
            builder: (context, value, child) => Transform.scale(
                scale: .965 + .035 * value, alignment: alignment, child: child),
            child: ConstrainedBox(
              constraints: BoxConstraints(maxHeight: height),
              child: AppSurface(
                role: AppSurfaceRole.menu,
                padding: EdgeInsets.all(gap.xs),
                child: AnimatedSize(
                  alignment: alignment,
                  duration: duration,
                  curve: motion.easeOut,
                  child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        if (pinHeader) header!,
                        Flexible(
                            child: SingleChildScrollView(
                          key: listKey,
                          child: Column(children: [
                            if (!pinHeader && header != null) header!,
                            ...children,
                          ]),
                        )),
                      ]),
                ),
              ),
            ),
          ),
        ),
      ]),
    );
  }
}

class _PickerActionTile extends StatelessWidget {
  const _PickerActionTile({
    required this.title,
    required this.onTap,
    this.selected = false,
    this.subtitle,
    this.leading,
    this.trailing,
  });
  final String title;
  final bool selected;
  final String? subtitle;
  final VoidCallback onTap;
  final IconData? leading;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).extension<AppThemeSpec>()!;
    final gap = colors.core.spacing;
    final radius = BorderRadius.circular(colors.core.radius.md);
    return Semantics(
      button: true,
      selected: selected,
      child: Material(
        color: selected ? colors.structuredSurface : colors.paper,
        borderRadius: radius,
        child: InkWell(
          borderRadius: radius,
          onTap: onTap,
          child: Container(
            constraints: const BoxConstraints(minHeight: 44),
            padding: EdgeInsets.symmetric(horizontal: gap.sm, vertical: gap.xs),
            child: Row(children: [
              if (leading != null) ...[
                Icon(leading, size: 17, color: colors.secondaryText),
                SizedBox(width: gap.xs),
              ],
              Expanded(
                  child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: context.uiType(14,
                          weight: selected || leading != null
                              ? FontWeight.w500
                              : FontWeight.w400)),
                  if (subtitle?.trim().isNotEmpty == true)
                    Text(subtitle!,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: context.captionStyle),
                ],
              )),
              if (trailing != null || selected) ...[
                SizedBox(width: gap.xs),
                trailing ??
                    Icon(Icons.check_rounded,
                        size: 18, color: colors.workflowRunning),
              ],
            ]),
          ),
        ),
      ),
    );
  }
}

class _AnchoredSlashSuggestionsOverlay extends StatelessWidget {
  const _AnchoredSlashSuggestionsOverlay({
    required this.anchorRect,
    required this.suggestions,
    required this.onSelected,
    required this.onDismiss,
  });

  final Rect anchorRect;
  final List<_SlashSuggestionItem> suggestions;
  final ValueChanged<_SlashSuggestionItem> onSelected;
  final VoidCallback onDismiss;

  @override
  Widget build(BuildContext context) {
    return _AnchoredMenuPanel(
      key: const ValueKey('chat-input-skill-suggestions'),
      anchor: anchorRect,
      onDismiss: onDismiss,
      children: [
        for (final item in suggestions)
          _PickerActionTile(
            title: item.title,
            subtitle: item.subtitle,
            onTap: () => onSelected(item),
          ),
      ],
    );
  }
}

import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:webview_flutter/webview_flutter.dart';
import 'package:webview_flutter_android/webview_flutter_android.dart';

import '../models/artifact/application_display.dart';
import '../models/artifact/artifact_turn_projection.dart';
import '../models/chat/chat_attachment.dart';
import '../models/composer/composer_node.dart';
import '../providers/chat_collection_providers.dart';
import '../providers/chat_dependency_providers.dart';
import '../providers/composer_draft_providers.dart';
import '../services/application/application_document.dart';
import '../services/application/application_inspection.dart';
import '../services/application/application_session.dart';
import '../services/application/application_snapshot_service.dart';
import '../services/application/application_source_path.dart';
import '../services/application/application_store.dart';
import '../services/application/capabilities.dart';
import '../services/application/device_actions.dart';
import '../services/artifact/artifact_source_sanitizer.dart';
import '../services/artifact/artifact_theme_token_mapper.dart';
import '../services/conversation_files.dart';
import '../services/workspace/workspace_display_path.dart';
import '../storage/local_chat_history.dart';
import '../theme/app_control_style.dart';
import '../theme/app_theme_context.dart';
import '../theme/app_typography.dart';
import '../utils/logger.dart';
import '../widgets/animations/action_mark.dart';
import '../widgets/application/draggable_immersive_capsule.dart';
import '../widgets/confirm_dialog.dart';
import '../widgets/shared/app_bottom_sheet.dart';
import '../widgets/shared/app_chat_icons.dart';
import '../widgets/shared/app_menu.dart';
import '../widgets/shared/app_press_feedback.dart';
import '../widgets/shared/app_toolbar_button.dart';
import '../widgets/technical_content_surface.dart';

enum _AppPageAction {
  reload,
  editWithAssistant,
  toggleSource,
  clearData,
}

/// Full-screen host. Only an explicit open reads or executes the saved file.
class ApplicationPage extends ConsumerStatefulWidget {
  const ApplicationPage({
    super.key,
    required this.projection,
    this.onDraftAttached,
    this.snapshotService,
  });

  /// Reference from the launch card. Revalidated against saved tool results.
  final ArtifactTurnProjection projection;

  /// Returns to the owning chat after the user confirms adding a draft.
  /// Regular back navigation stays with the entry point that opened the app.
  final VoidCallback? onDraftAttached;

  /// Optional native WebView snapshot bridge override for testing.
  final ApplicationSnapshotService? snapshotService;

  @override
  ConsumerState<ApplicationPage> createState() => _ApplicationPageState();
}

class _ApplicationPageState extends ConsumerState<ApplicationPage> {
  WebViewController? _controller;
  ApplicationSession? _session;
  DeviceActions? _actions;
  Timer? _deadline;
  Completer<void>? _returning;
  late final AppLifecycleListener _lifecycle;
  String? _failure;
  String? _source;
  ApplicationRuntimeError? _runtimeError;
  bool _runtimeBannerDismissed = false;
  String? _dismissedErrorKey;
  ArtifactTurnProjection? _loadedApp;
  int _openEpoch = 0;
  bool _ready = false;
  bool _showSource = false;
  bool _usesThree = false;
  bool? _threeVisible;
  EdgeInsets? _lastSafeArea;
  ({double width, double height})? _lastCapsuleClearance;
  Rect? _capsuleRect;
  bool _capsuleIsTopRight = true;
  bool _orientationLocked = false;
  bool _busyAction = false;
  String? _pendingInspectId;
  Completer<ApplicationInspectionReport?>? _pendingInspect;
  late final ApplicationSnapshotService _snapshotService =
      widget.snapshotService ?? ApplicationSnapshotService();

  ArtifactTurnProjection get _activeApp => _loadedApp ?? widget.projection;

  ApplicationDisplayMode get _displayMode => _activeApp.applicationDisplayMode;

  ApplicationOrientation get _orientation => _activeApp.applicationOrientation;

  bool get _isImmersive =>
      _displayMode == ApplicationDisplayMode.immersive &&
      !_showSource &&
      _failure == null;

  bool get _isAppForeground {
    final state = WidgetsBinding.instance.lifecycleState;
    return state == null || state == AppLifecycleState.resumed;
  }

  @override
  void initState() {
    super.initState();
    _lifecycle = AppLifecycleListener(onStateChange: (state) {
      if (state == AppLifecycleState.resumed) _finishReturn();
      _syncThreeVisibility();
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(_open());
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _syncThreeVisibility();
    _syncSafeArea();
  }

  void _syncSafeArea({bool force = false}) {
    final controller = _controller;
    final session = _session;
    if (controller == null || session == null) return;
    final padding =
        _isImmersive ? MediaQuery.paddingOf(context) : EdgeInsets.zero;
    final viewportSize = MediaQuery.sizeOf(context);
    final capsule = _isImmersive && _capsuleIsTopRight
        ? (
            width: _capsuleRect != null && _capsuleRect!.width > 0
                ? (((viewportSize.width - _capsuleRect!.left - padding.right)
                            .clamp(_capsuleRect!.width, viewportSize.width)) *
                        10)
                    .round() /
                    10
                : 124.0,
            height: _capsuleRect != null && _capsuleRect!.height > 0
                ? (((_capsuleRect!.bottom - padding.top)
                            .clamp(_capsuleRect!.height, viewportSize.height)) *
                        10)
                    .round() /
                    10
                : 52.0,
          )
        : (width: 0.0, height: 0.0);
    if (!force && padding == _lastSafeArea && capsule == _lastCapsuleClearance) {
      return;
    }
    _lastSafeArea = padding;
    _lastCapsuleClearance = capsule;
    final payload = jsonEncode({
      'top': padding.top,
      'right': padding.right,
      'bottom': padding.bottom,
      'left': padding.left,
      'capsuleWidth': capsule.width,
      'capsuleHeight': capsule.height,
    });
    unawaited(controller
        .runJavaScript(
            'window.__setArtifactSafeArea?.(${jsonEncode(session.token)},$payload);')
        .catchError((Object _) {}));
  }

  void _handleCapsuleDockChanged(Rect capsuleRect, bool isTopRight) {
    _capsuleRect = capsuleRect;
    _capsuleIsTopRight = isTopRight;
    _syncSafeArea();
  }

  void _syncOrientation() {
    final shouldLock = !_showSource && _failure == null;
    final target = shouldLock ? _orientation : ApplicationOrientation.auto;
    if (target == ApplicationOrientation.auto) {
      _restoreOrientation();
      return;
    }
    final orientations = switch (target) {
      ApplicationOrientation.portrait => const [DeviceOrientation.portraitUp],
      ApplicationOrientation.landscape => const [
          DeviceOrientation.landscapeLeft,
          DeviceOrientation.landscapeRight,
        ],
      ApplicationOrientation.auto => const <DeviceOrientation>[],
    };
    _orientationLocked = true;
    unawaited(SystemChrome.setPreferredOrientations(orientations));
  }

  void _restoreOrientation() {
    if (!_orientationLocked) return;
    _orientationLocked = false;
    unawaited(SystemChrome.setPreferredOrientations(const []));
  }

  void _syncThreeVisibility({bool force = false}) {
    if (!_usesThree || _controller == null) return;
    final routeCurrent = ModalRoute.of(context)?.isCurrent == true;
    final visible = routeCurrent && !_showSource && _isAppForeground;
    if (!force && visible == _threeVisible) return;
    _threeVisible = visible;
    _sendThreeVisibility(visible ? 'show' : 'hide');
  }

  void _sendThreeVisibility(String command) {
    final controller = _controller;
    final session = _session;
    if (controller == null || session == null) return;
    unawaited(controller
        .runJavaScript(
            'window.__setArtifactVisibility?.(${jsonEncode(session.token)},${jsonEncode(command)});')
        .catchError((Object _) {}));
  }

  void _finishReturn() {
    _returning?.complete();
    _returning = null;
  }

  // On Android a picker result can precede the lifecycle resume notification.
  // A short wait also covers cancellation. The session still checks ownership
  // and visibility before replying, including after a timeout.
  Future<Object?> _deviceAction(
      DeviceActions actions, String method, Map<String, dynamic> args) async {
    final value = await actions.invoke(method, args);
    if (_actions == actions &&
        !_isAppForeground &&
        const {'photo.pick', 'photo.capture', 'scan.code', 'share.text'}
            .contains(method)) {
      final returning = _returning = Completer<void>();
      await returning.future
          .timeout(const Duration(seconds: 2), onTimeout: () {});
      if (returning == _returning) _returning = null;
    }
    return value;
  }

  void _close() {
    if (_usesThree) _sendThreeVisibility('close');
    _usesThree = false;
    _threeVisible = null;
    _finishReturn();
    _deadline?.cancel();
    _pendingInspectId = null;
    if (_pendingInspect != null && !_pendingInspect!.isCompleted) {
      _pendingInspect!.complete(null);
    }
    _pendingInspect = null;
    _session?.dispose();
    _actions?.dispose();
    _session = null;
    _controller = null;
    _actions = null;
  }

  @override
  void dispose() {
    _restoreOrientation();
    _close();
    _lifecycle.dispose();
    super.dispose();
  }

  bool _ensureOwningConversationActive({bool throwOnMismatch = false}) {
    final owner = _activeApp.groupId ?? widget.projection.groupId;
    if (owner != null && ref.read(currentGroupProvider)?.id == owner) {
      return true;
    }
    if (throwOnMismatch) {
      throw PlatformException(code: 'unavailable');
    }
    ScaffoldMessenger.of(context)
      ..removeCurrentSnackBar()
      ..showSnackBar(
        const SnackBar(content: Text('原对话已切换，请返回该应用所属对话后重试')),
      );
    return false;
  }

  bool _attachDraftToComposer(
    String text, {
    bool throwOnBusy = false,
    ChatAttachment? attachment,
  }) {
    if (!_ensureOwningConversationActive(throwOnMismatch: throwOnBusy)) {
      return false;
    }
    final draft = ref.read(activeComposerDraftProvider);
    if (draft.document.nodes.whereType<SpeechComposerNode>().isNotEmpty) {
      if (throwOnBusy) throw PlatformException(code: 'busy');
      ScaffoldMessenger.of(context)
        ..removeCurrentSnackBar()
        ..showSnackBar(
          const SnackBar(content: Text('当前输入框正在语音输入，请完成后重试')),
        );
      return false;
    }
    if (attachment != null) {
      final notifier = ref.read(composerAttachmentsProvider.notifier);
      final existing = notifier.state;
      if (existing.length < 4) {
        notifier.state = [...existing, attachment];
      }
    }
    final current = draft.text.text;
    final content = current.isEmpty ? text : '$current\n$text';
    draft.text.value = TextEditingValue(
      text: content,
      selection: TextSelection.collapsed(offset: content.length),
    );
    draft.document.setPlainText(content);
    draft.flushSave();
    _restoreOrientation();
    _session?.dispose();
    if (widget.onDraftAttached case final onDraftAttached?) {
      onDraftAttached();
    } else {
      Navigator.of(context).pop();
    }
    return true;
  }

  static String _generateInspectNonce() {
    final random = Random.secure();
    return base64Url.encode(List<int>.generate(16, (_) => random.nextInt(256)));
  }

  Future<ApplicationInspectionReport?> _inspectCurrentView() async {
    final controller = _controller;
    final session = _session;
    if (controller == null ||
        session == null ||
        !_ready ||
        _showSource ||
        _failure != null) {
      return null;
    }
    if (_pendingInspect != null && !_pendingInspect!.isCompleted) {
      _pendingInspect!.complete(null);
    }
    final requestId = _generateInspectNonce();
    final completer = Completer<ApplicationInspectionReport?>();
    _pendingInspectId = requestId;
    _pendingInspect = completer;

    final capsule = _isImmersive ? _capsuleRect : null;
    final capsuleArg = capsule == null
        ? 'null'
        : jsonEncode({
            'x': (capsule.left * 10).round() / 10,
            'y': (capsule.top * 10).round() / 10,
            'w': (capsule.width * 10).round() / 10,
            'h': (capsule.height * 10).round() / 10,
          });
    try {
      await controller.runJavaScript(
        'window.__inspectArtifact?.(${jsonEncode(session.token)},${jsonEncode(requestId)},$capsuleArg);',
      );
      return await completer.future
          .timeout(const Duration(milliseconds: 1200), onTimeout: () => null);
    } catch (_) {
      return null;
    } finally {
      if (_pendingInspectId == requestId) {
        _pendingInspectId = null;
        _pendingInspect = null;
      }
    }
  }

  Future<void> _editWithAssistant() async {
    if (_busyAction) return;
    if (!_ensureOwningConversationActive()) return;
    final draft = ref.read(activeComposerDraftProvider);
    if (draft.document.nodes.whereType<SpeechComposerNode>().isNotEmpty) {
      ScaffoldMessenger.of(context)
        ..removeCurrentSnackBar()
        ..showSnackBar(
          const SnackBar(content: Text('当前输入框正在语音输入，请完成后重试')),
        );
      return;
    }
    final app = _activeApp;
    final owner = app.groupId ?? widget.projection.groupId;
    final canCaptureVisuals = mounted &&
        _controller != null &&
        _ready &&
        !_showSource &&
        _failure == null &&
        ModalRoute.of(context)?.isCurrent == true &&
        _isAppForeground &&
        owner != null &&
        ref.read(currentGroupProvider)?.id == owner;

    ChatAttachment? snapshotAttachment;
    ApplicationInspectionReport? report;

    if (canCaptureVisuals) {
      setState(() => _busyAction = true);
      try {
        final storage = ref.read(chatAttachmentStorageServiceProvider);
        final activeGroup = ref.read(currentGroupProvider);
        final hasAttachmentRoom =
            ref.read(composerAttachmentsProvider).length < 4;
        final scopedStorage = hasAttachmentRoom
            ? storage?.forWorkspace(() async => activeGroup?.workspaceId)
            : null;
        final platformController = _controller?.platform;
        final int? webViewIdentifier =
            platformController is AndroidWebViewController
                ? platformController.webViewIdentifier
                : null;

        final results = await Future.wait<Object?>([
          _inspectCurrentView(),
          if (scopedStorage != null)
            _snapshotService.captureAsAttachment(
              storage: scopedStorage,
              artifactId: app.artifactId,
              webViewIdentifier: webViewIdentifier,
            )
          else
            Future<ChatAttachment?>.value(null),
        ]);
        report = results[0] as ApplicationInspectionReport?;
        snapshotAttachment = results[1] as ChatAttachment?;
      } catch (_) {
        // Fallback gracefully to the plain text prompt when snapshot/inspection fails.
      } finally {
        if (mounted) setState(() => _busyAction = false);
      }
    }
    if (!mounted) return;
    if (!_ensureOwningConversationActive()) {
      // Never mutate an unrelated conversation's composer or attach a snapshot to it.
      return;
    }
    final canAttachSnapshot = snapshotAttachment != null &&
        ref.read(composerAttachmentsProvider).length < 4;

    final prompt = report != null
        ? report.formatForAssistant(
            title: app.title,
            sourcePath: app.sourcePath,
            includeScreenshotHint: canAttachSnapshot,
          )
        : canAttachSnapshot
            ? '请结合我附带的应用截图，帮我优化应用「${app.title}」（${app.sourcePath}）：'
            : '请帮我优化应用「${app.title}」（${app.sourcePath}）：';
    _attachDraftToComposer(
      prompt,
      attachment: canAttachSnapshot ? snapshotAttachment : null,
    );
  }

  void _fixWithAssistant() {
    if (!_ensureOwningConversationActive()) return;
    final app = _activeApp;
    final error = _runtimeError;
    final prompt = error != null
        ? error.formatForAssistant(
            title: app.title,
            sourcePath: app.sourcePath,
          )
        : '应用「${app.title}」（${app.sourcePath}）无法正常运行（${_failure ?? '未知错误'}）。\n请先 Read 检查源码并 Edit 修复这个问题。';
    _attachDraftToComposer(prompt);
  }

  void _toggleSource() {
    setState(() => _showSource = !_showSource);
    _syncOrientation();
    _syncThreeVisibility();
  }

  Future<void> _copySource() async {
    final source = _source;
    if (source == null || source.trim().isEmpty) return;
    var message = '已复制源码';
    try {
      await Clipboard.setData(ClipboardData(text: source));
    } on PlatformException {
      message = '复制失败，请选中源码后重试';
    }
    if (!mounted || ModalRoute.isCurrentOf(context) != true) return;
    ScaffoldMessenger.of(context)
      ..removeCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _clearData() async {
    if (_busyAction || !mounted) return;
    final app = _activeApp;
    final owner = app.groupId ?? widget.projection.groupId;
    final instanceId = app.instanceId;
    final root = ref.read(fileToolRootServiceProvider);
    if (owner == null ||
        root == null ||
        !ApplicationCapabilities.isValidInstanceId(instanceId)) {
      return;
    }
    final motion = context.appThemeSpec.core.motion;
    var confirmed = false;
    await showDialog<void>(
      context: context,
      animationStyle: AnimationStyle(
        duration: context.motionDuration(motion.standard),
        reverseDuration: context.motionDuration(motion.quick),
      ),
      builder: (_) => ConfirmDialog(
        title: '清空应用数据',
        content: '将永久清空「${app.title}」保存的本机数据。小应用和原对话会保留。',
        confirmText: '清空',
        onConfirm: () => confirmed = true,
      ),
    );
    if (!confirmed || !mounted) return;
    setState(() => _busyAction = true);
    try {
      await ApplicationStore.forHost(root).clearValues(
        owner,
        instanceId!,
        active: () =>
            mounted && identical(root, ref.read(fileToolRootServiceProvider)),
      );
      if (!mounted) return;
      ScaffoldMessenger.of(context)
        ..removeCurrentSnackBar()
        ..showSnackBar(const SnackBar(content: Text('已清空应用数据')));
      unawaited(_open());
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
        ..removeCurrentSnackBar()
        ..showSnackBar(const SnackBar(content: Text('无法清空应用数据，请重试')));
    } finally {
      if (mounted) setState(() => _busyAction = false);
    }
  }

  void _handleMenuAction(_AppPageAction action) {
    switch (action) {
      case _AppPageAction.reload:
        unawaited(_open());
      case _AppPageAction.editWithAssistant:
        unawaited(_editWithAssistant());
      case _AppPageAction.toggleSource:
        _toggleSource();
      case _AppPageAction.clearData:
        unawaited(_clearData());
    }
  }

  List<AppMenuItem<_AppPageAction>> _menuItems({required bool includeSource}) {
    final app = _activeApp;
    final hasOwner = (app.groupId ?? widget.projection.groupId) != null;
    final canClear = hasOwner &&
        ApplicationCapabilities.isValidInstanceId(app.instanceId) &&
        ref.read(fileToolRootServiceProvider) != null;
    return [
      const AppMenuItem(
        value: _AppPageAction.reload,
        label: '重新加载',
        icon: LucideIcons.refreshCw,
      ),
      if (hasOwner)
        const AppMenuItem(
          value: _AppPageAction.editWithAssistant,
          label: '让助手修改',
          icon: LucideIcons.filePenLine,
        ),
      if (includeSource && _source != null && (_ready || _failure != null))
        AppMenuItem(
          value: _AppPageAction.toggleSource,
          label: _showSource ? '返回应用' : '查看源码',
          icon: _showSource ? LucideIcons.eye : LucideIcons.code,
        ),
      if (canClear)
        AppMenuItem(
          value: _AppPageAction.clearData,
          label: '清空应用数据',
          icon: LucideIcons.trash2,
          enabled: !_busyAction,
          destructive: true,
        ),
    ];
  }

  Future<void> _open() async {
    final epoch = ++_openEpoch;
    _close();
    setState(() {
      _failure = null;
      _runtimeError = null;
      _runtimeBannerDismissed = false;
      _dismissedErrorKey = null;
      _ready = false;
      _showSource = false;
      _source = null;
    });
    try {
      final projection = widget.projection;
      final owner = projection.groupId;
      final root = ref.read(fileToolRootServiceProvider);
      final history = ref.read(databaseProvider);
      if (!ApplicationCapabilities.platformSupported ||
          root == null ||
          owner == null ||
          history is! LocalChatHistory ||
          !ApplicationCapabilities.isValidInstanceId(projection.instanceId)) {
        throw StateError('Unavailable application');
      }
      final blocked =
          ref.read(appSettingsRepositoryProvider).getBlockedToolNames;
      final file = await loadConversationApplication(
        history,
        groupId: owner,
        sourcePath: projection.sourcePath,
        instanceId: projection.instanceId!,
        cancelled: () => !mounted || _openEpoch != epoch,
      );
      if (!mounted || _openEpoch != epoch) return;
      if (file == null) throw StateError('Unavailable application source');
      final saved = file.application!;
      _loadedApp = saved;
      _syncOrientation();
      final modules =
          ApplicationCapabilities.enabled(saved.uses, await blocked());
      if (!mounted || _openEpoch != epoch) return;
      if (modules.isEmpty) {
        _fail('应用功能已停用。');
        return;
      }
      final bytes = await file.readBytes(root,
          maxBytes: ArtifactSourceSanitizer.defaultMaxBytes);
      if (bytes.length > ArtifactSourceSanitizer.defaultMaxBytes) {
        throw const FormatException('Application source exceeds size limit');
      }
      final source = utf8.decode(bytes);
      if (!mounted || _openEpoch != epoch) return;
      _source = source;
      final store = ApplicationStore.forHost(root);
      ({String runtime, String script})? react;
      final usesThree = saved.applicationRuntime.usesThree;
      final usesReact = saved.applicationRuntime.usesReact;
      final three = usesThree ? await loadApplicationThreeRuntime() : null;
      if (!mounted || _openEpoch != epoch) return;
      if (usesReact) {
        final companionFiles = await readApplicationCompanionFiles(
          root.rootDirectory,
          file.agentPath ?? saved.sourcePath,
        );
        if (!mounted || _openEpoch != epoch) return;
        final buildKey = applicationBuildSourceKey(source, companionFiles);
        final script = await store.readBuild(
          owner,
          saved.instanceId!,
          saved.applicationRuntime.wireValue,
          buildKey,
        );
        if (!mounted || _openEpoch != epoch) return;
        if (script == null) {
          _fail('找不到此版本的编译结果。请让助手重新编译应用源码。');
          return;
        }
        react = (runtime: await loadApplicationReactRuntime(), script: script);
        if (!mounted || _openEpoch != epoch) return;
      }
      final controller = WebViewController(
        onPermissionRequest: (request) => unawaited(request.deny()),
      );
      final actions = _actions = DeviceActions();
      final session = _session = ApplicationSession(
        groupId: owner,
        instanceId: saved.instanceId!,
        modules: modules,
        store: store,
        active: () =>
            mounted &&
            _controller == controller &&
            !_showSource &&
            _isAppForeground &&
            ModalRoute.of(context)?.isCurrent == true &&
            ref.read(currentGroupProvider)?.id == owner,
        blocked: blocked,
        confirm: _confirm,
        perform: (method, args) async {
          if (method != 'chat.attach') {
            return _deviceAction(actions, method, args);
          }
          _attachDraftToComposer(args['text'] as String, throwOnBusy: true);
          return null;
        },
        onInspectResult: (requestId, rawReport) {
          if (!mounted ||
              _controller != controller ||
              _pendingInspectId != requestId) {
            return;
          }
          final completer = _pendingInspect;
          _pendingInspectId = null;
          _pendingInspect = null;
          if (completer != null && !completer.isCompleted) {
            completer.complete(ApplicationInspectionReport.fromJson(rawReport));
          }
        },
        onError: (error) {
          if (!mounted || _openEpoch != epoch) return;
          _deadline?.cancel();
          if (!_ready) {
            if (_controller == controller) {
              _fail('应用脚本运行出错，请检查源码或让助手修复。', runtimeError: error);
            } else if (_failure != null) {
              setState(() => _runtimeError = error);
            }
          } else if (_controller == controller) {
            final errorKey =
                '${error.kind}:${error.message}:${error.line}:${error.column}';
            if (_runtimeBannerDismissed && _dismissedErrorKey == errorKey) {
              return;
            }
            if (!_runtimeBannerDismissed &&
                _runtimeError != null &&
                '${_runtimeError!.kind}:${_runtimeError!.message}:${_runtimeError!.line}:${_runtimeError!.column}' ==
                    errorKey) {
              return;
            }
            ScaffoldMessenger.of(context).removeCurrentSnackBar();
            setState(() {
              _runtimeError = error;
              _runtimeBannerDismissed = false;
              _dismissedErrorKey = null;
            });
          }
        },
        onStatus: (status) {
          if (!mounted || _controller != controller) return;
          final threeStatus =
              status == 'threeReady' || status == 'threeFallback';
          if ((threeStatus && !usesThree) ||
              (status == 'ready' && usesThree && !usesReact)) {
            return;
          }
          _deadline?.cancel();
          if (status == 'ready' || threeStatus) {
            if (threeStatus) Logger.i('ApplicationPage', status);
            if (!_ready) setState(() => _ready = true);
          } else if (!_ready) {
            _fail('应用脚本运行出错，请检查源码或让助手修复。');
          } else if (ModalRoute.of(context)?.isCurrent == true &&
              !_showSource &&
              _runtimeError == null) {
            // Keep unsaved input when just one operation fails.
            ScaffoldMessenger.of(context)
              ..removeCurrentSnackBar()
              ..showSnackBar(
                  const SnackBar(content: Text('这次操作遇到问题，可以重试或请助手修改应用。')));
          }
        },
      );
      final padding =
          saved.applicationDisplayMode == ApplicationDisplayMode.immersive
              ? MediaQuery.paddingOf(context)
              : EdgeInsets.zero;
      _lastSafeArea = padding;
      final document = buildApplicationDocument(
        source: source,
        session: session.token,
        modules: modules,
        theme: ArtifactThemeTokenMapper.fromSpec(context.appThemeSpec),
        reducedMotion: MediaQuery.disableAnimationsOf(context),
        react: react,
        three: three,
        displayMode: saved.applicationDisplayMode,
        safeArea: (
          top: padding.top,
          right: padding.right,
          bottom: padding.bottom,
          left: padding.left,
        ),
      );
      await controller.setJavaScriptMode(JavaScriptMode.unrestricted);
      await controller.setNavigationDelegate(NavigationDelegate(
        onPageFinished: (_) {
          if (mounted && _controller == controller) {
            if (usesThree) _syncThreeVisibility(force: true);
            _syncSafeArea(force: true);
          }
        },
        onNavigationRequest: (request) =>
            const {'about:blank', 'about:srcdoc'}.contains(request.url)
                ? NavigationDecision.navigate
                : NavigationDecision.prevent,
      ));
      await controller.addJavaScriptChannel(
        'ApplicationBridge',
        onMessageReceived: (message) =>
            unawaited(_receive(session, controller, message.message)),
      );
      if (!mounted || _openEpoch != epoch) return;
      _usesThree = usesThree;
      setState(() => _controller = controller);
      _deadline = Timer(const Duration(seconds: 15), () {
        if (mounted && _openEpoch == epoch && !_ready) {
          _fail('应用启动超时。');
        }
      });
      await controller.loadHtmlString(document);
    } catch (_) {
      if (mounted && _openEpoch == epoch) {
        _fail('暂时无法打开应用，请检查源文件是否可用。');
      }
    }
  }

  Future<void> _receive(ApplicationSession session,
      WebViewController controller, String raw) async {
    final reply = await session.receive(raw);
    if (!mounted || _session != session || reply == null) return;
    try {
      await controller.runJavaScript(
          'window.__deliver(${jsonEncode(session.token)},${jsonEncode(jsonEncode(reply))});');
    } catch (_) {
      if (mounted && _session == session) _fail('应用连接已中断。');
    }
  }

  void _fail(String reason, {ApplicationRuntimeError? runtimeError}) {
    _restoreOrientation();
    _close();
    setState(() {
      _failure = reason;
      if (runtimeError != null) _runtimeError = runtimeError;
    });
  }

  Future<bool> _confirm(String method, Map<String, dynamic> args) async {
    final (title, action) = switch (method) {
      'photo.pick' => ('选择照片供应用在本机识别', '选择照片'),
      'photo.capture' => ('拍照供应用在本机识别', '打开相机'),
      'scan.code' when args['source'] == 'gallery' => ('从照片中识别条码或二维码', '选择照片'),
      'scan.code' => ('拍摄照片识别条码或二维码', '打开相机'),
      'clipboard.writeText' => ('将以下文字复制到剪贴板', '复制'),
      'share.text' => ('通过系统分享以下文字', '打开分享'),
      'chat.attach' => ('将以下文字追加到当前对话草稿', '加入草稿'),
      _ => throw PlatformException(code: 'denied'),
    };
    final text = args['text'] as String?;
    return await showAppBottomSheet<bool>(
          context: context,
          mode: AppBottomSheetMode.adaptive,
          title: title,
          subtitle: method == 'chat.attach' ? '保留已有内容，由你编辑和发送。' : null,
          bodyPadding: EdgeInsets.all(context.appThemeSpec.core.spacing.md),
          body: Builder(
              builder: (sheet) => Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        if (text != null)
                          Flexible(
                              child: SingleChildScrollView(
                            child: SizedBox(
                                width: double.infinity, child: Text(text)),
                          )),
                        SizedBox(height: context.appThemeSpec.core.spacing.md),
                        Wrap(
                            alignment: WrapAlignment.end,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            spacing: context.appThemeSpec.core.spacing.sm,
                            children: [
                              TextButton(
                                  onPressed: () =>
                                      Navigator.of(sheet).pop(false),
                                  child: const Text('取消')),
                              FilledButton(
                                  onPressed: () =>
                                      Navigator.of(sheet).pop(true),
                                  child: Text(action)),
                            ]),
                      ])),
        ) ??
        false;
  }

  Widget _buildImmersiveCapsule(BuildContext context) {
    return DraggableImmersiveCapsule<_AppPageAction>(
      menuItems: _menuItems(includeSource: true),
      onMenuSelected: _handleMenuAction,
      onClose: () => Navigator.of(context).maybePop(),
      onDockChanged: _handleCapsuleDockChanged,
    );
  }

  Widget _buildRuntimeErrorBanner(BuildContext context) {
    final error = _runtimeError!;
    final spec = context.appThemeSpec;
    final spacing = spec.core.spacing;
    final hasOwner = (_activeApp.groupId ?? widget.projection.groupId) != null;
    return Positioned(
      left: spacing.md,
      right: spacing.md,
      bottom: spacing.md,
      child: SafeArea(
        top: false,
        child: Semantics(
          liveRegion: true,
          child: Material(
            key: const Key('application-runtime-error-banner'),
            color: spec.paper,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(spec.core.radius.lg),
              side: BorderSide(
                color: spec.semantic.state.error.withValues(alpha: 0.35),
                width: spec.core.stroke.thin,
              ),
            ),
            clipBehavior: Clip.antiAlias,
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: spec.toolExceptionSurface.withValues(alpha: 0.65),
              ),
              child: Padding(
                padding: EdgeInsets.fromLTRB(
                  spacing.md,
                  spacing.sm,
                  spacing.xs,
                  spacing.sm,
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Padding(
                          padding: EdgeInsets.only(top: spacing.xxs),
                          child: Icon(
                            LucideIcons.circleAlert,
                            size: 18,
                            color: spec.semantic.state.error,
                          ),
                        ),
                        SizedBox(width: spacing.xs),
                        Expanded(
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                '运行遇到错误',
                                style: context.uiType(
                                  14,
                                  weight: FontWeight.w600,
                                  color: spec.primaryText,
                                ),
                              ),
                              SizedBox(height: spacing.xxs),
                              Text(
                                error.formatForUser(),
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: context.uiType(
                                  13,
                                  color: spec.secondaryText,
                                ),
                              ),
                            ],
                          ),
                        ),
                        AppPressFeedback(
                          shape: const CircleBorder(),
                          tintColor: spec.primaryText,
                          child: IconButton(
                            tooltip: '关闭错误提示',
                            onPressed: () => setState(() {
                              _runtimeBannerDismissed = true;
                              _dismissedErrorKey =
                                  '${error.kind}:${error.message}:${error.line}:${error.column}';
                            }),
                            style: IconButton.styleFrom(
                              minimumSize: const Size.square(44),
                            ).copyWith(
                              overlayColor: AppPressFeedback.inklessOverlay(
                                  spec.primaryText),
                            ),
                            icon: Icon(
                              LucideIcons.x,
                              size: 18,
                              color: spec.secondaryText,
                            ),
                          ),
                        ),
                      ],
                    ),
                    if (hasOwner) ...[
                      SizedBox(height: spacing.xs),
                      Align(
                        alignment: AlignmentDirectional.centerEnd,
                        child: Padding(
                          padding: EdgeInsets.only(right: spacing.xs),
                          child: FilledButton.tonal(
                            onPressed: _fixWithAssistant,
                            style: FilledButton.styleFrom(
                              minimumSize: const Size(44, 44),
                              backgroundColor: spec.paper,
                              foregroundColor: spec.actionInk,
                              side: BorderSide(
                                color: spec.semantic.interaction.border,
                              ),
                            ),
                            child: const Text('让助手修复'),
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildFailureView(BuildContext context) {
    final spec = context.appThemeSpec;
    final spacing = spec.core.spacing;
    final hasOwner = (_activeApp.groupId ?? widget.projection.groupId) != null;
    final canOfferFix = hasOwner && (_runtimeError != null || _source != null);
    return Center(
      child: SingleChildScrollView(
        padding: EdgeInsets.all(spacing.lg),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 420),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Semantics(
                liveRegion: true,
                child: Text(
                  _failure!,
                  style: context.uiType(15),
                  textAlign: TextAlign.center,
                ),
              ),
              if (_runtimeError != null) ...[
                SizedBox(height: spacing.md),
                Container(
                  width: double.infinity,
                  padding: EdgeInsets.all(spacing.sm),
                  decoration: BoxDecoration(
                    color: spec.structuredSurface,
                    borderRadius: BorderRadius.circular(spec.core.radius.md),
                    border: Border.all(color: spec.divider),
                  ),
                  child: SelectableText(
                    _runtimeError!.formatForUser(),
                    style: AppTypography.codeStyle(
                      color: spec.primaryText,
                      fontSize: 12,
                      height: 18 / 12,
                    ),
                  ),
                ),
              ],
              SizedBox(height: spacing.sm),
              Wrap(
                alignment: WrapAlignment.center,
                crossAxisAlignment: WrapCrossAlignment.center,
                spacing: spacing.sm,
                runSpacing: spacing.xs,
                children: [
                  if (canOfferFix)
                    FilledButton(
                      onPressed: _fixWithAssistant,
                      child: const Text('让助手修复'),
                    ),
                  TextButton(onPressed: _open, child: const Text('重试')),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final spacing = context.appThemeSpec.core.spacing;
    final controller = _controller;
    final immersive = _isImmersive;
    final showMenu = _source != null || _ready || _failure != null;
    final body = IndexedStack(
      index: _showSource ? 1 : 0,
      sizing: StackFit.expand,
      children: [
        Stack(fit: StackFit.expand, children: [
          if (controller != null)
            Listener(
              onPointerDown: (_) => _session?.userGesture(),
              child: WebViewWidget(controller: controller),
            ),
          if (_failure != null)
            _buildFailureView(context)
          else if (!_ready)
            ColoredBox(
              color: Theme.of(context).scaffoldBackgroundColor,
              child: Center(
                child: Semantics(
                  label: '正在打开应用',
                  child: const ActionMark(
                    glyph: ActionGlyph.artifact,
                    running: true,
                    size: 36,
                  ),
                ),
              ),
            ),
          if (_ready &&
              _runtimeError != null &&
              !_runtimeBannerDismissed &&
              !_showSource)
            _buildRuntimeErrorBanner(context),
          if (immersive) _buildImmersiveCapsule(context),
        ]),
        if (_showSource)
          Padding(
            padding: EdgeInsets.all(spacing.md),
            child: SourceCodeView(
              source: _source!,
              fileLabel: workspaceDisplayPath(_activeApp.sourcePath),
            ),
          ),
      ],
    );
    return Scaffold(
      appBar: immersive
          ? null
          : AppBar(
              systemOverlayStyle:
                  Theme.of(context).brightness == Brightness.dark
                      ? SystemUiOverlayStyle.light
                      : SystemUiOverlayStyle.dark,
              titleSpacing:
                  Navigator.of(context).canPop() ? spacing.xxs : spacing.lg,
              title: Text(_activeApp.title,
                  style: context.uiType(17, weight: FontWeight.w600),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis),
              actions: [
                if (_showSource && (_source?.trim().isNotEmpty ?? false))
                  AppToolbarButton(
                    tooltip: '复制源码',
                    icon: AppChatIcon.copy.icon,
                    onPressed: _copySource,
                  ),
                if (_source != null && (_ready || _failure != null))
                  SourceViewToggle(
                    showingSource: _showSource,
                    returnLabel: '返回应用',
                    onToggle: _toggleSource,
                  ),
                if (showMenu)
                  AppMenuButton<_AppPageAction>(
                    tooltip: '更多操作',
                    icon: Icon(
                      AppChatIcon.more.icon,
                      size: AppChatIcon.more.size,
                    ),
                    items: _menuItems(includeSource: false),
                    onSelected: _handleMenuAction,
                  ),
                SizedBox(width: spacing.xxs),
              ],
            ),
      body: SafeArea(
        top: !immersive,
        bottom: !immersive,
        left: !immersive,
        right: !immersive,
        child: body,
      ),
    );
  }
}

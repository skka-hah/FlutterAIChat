import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:webview_flutter/webview_flutter.dart';

import '../models/artifact/application_runtime.dart';
import '../models/artifact/artifact_turn_projection.dart';
import '../models/composer/composer_node.dart';
import '../providers/chat_collection_providers.dart';
import '../providers/chat_dependency_providers.dart';
import '../providers/composer_draft_providers.dart';
import '../services/application/application_document.dart';
import '../services/application/application_session.dart';
import '../services/application/application_store.dart';
import '../services/application/capabilities.dart';
import '../services/application/device_actions.dart';
import '../services/artifact/artifact_source_sanitizer.dart';
import '../services/artifact/artifact_theme_token_mapper.dart';
import '../services/conversation_files.dart';
import '../storage/local_chat_history.dart';
import '../theme/app_control_style.dart';
import '../theme/app_theme_context.dart';
import '../utils/logger.dart';
import '../widgets/animations/action_mark.dart';
import '../widgets/shared/app_bottom_sheet.dart';
import '../widgets/technical_content_surface.dart';

/// Full-screen host. Only an explicit open reads or executes the saved file.
class ApplicationPage extends ConsumerStatefulWidget {
  const ApplicationPage(
      {super.key, required this.projection, this.onDraftAttached});

  /// Reference from the launch card. Revalidated against saved tool results.
  final ArtifactTurnProjection projection;

  /// Returns to the owning chat after the user confirms adding a draft.
  /// Regular back navigation stays with the entry point that opened the app.
  final VoidCallback? onDraftAttached;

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
  bool _ready = false;
  bool _showSource = false;
  bool _usesThree = false;
  bool? _threeVisible;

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
  }

  void _syncThreeVisibility({bool force = false}) {
    if (!_usesThree || _controller == null) return;
    final routeCurrent = ModalRoute.of(context)?.isCurrent == true;
    final visible = routeCurrent &&
        !_showSource &&
        WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;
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
        WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed &&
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
    _session?.dispose();
    _actions?.dispose();
    _session = null;
    _controller = null;
    _actions = null;
  }

  @override
  void dispose() {
    _close();
    _lifecycle.dispose();
    super.dispose();
  }

  Future<void> _open() async {
    _close();
    setState(() {
      _failure = null;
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
        cancelled: () => !mounted,
      );
      if (!mounted) return;
      if (file == null) throw StateError('Unavailable application source');
      final saved = file.application!;
      final modules =
          ApplicationCapabilities.enabled(saved.uses, await blocked());
      if (!mounted) return;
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
      if (!mounted) return;
      _source = source;
      final store = ApplicationStore.forHost(root);
      ({String runtime, String script})? react;
      final usesThree = saved.applicationRuntime == ApplicationRuntime.three180;
      final three = usesThree ? await loadApplicationThreeRuntime() : null;
      if (!mounted) return;
      if (saved.applicationRuntime == ApplicationRuntime.react18) {
        final script = await store.readBuild(owner, saved.instanceId!,
            saved.applicationRuntime.wireValue, source);
        if (!mounted) return;
        if (script == null) {
          _fail('找不到此版本的编译结果。请让助手重新编译应用源码。');
          return;
        }
        react = (runtime: await loadApplicationReactRuntime(), script: script);
        if (!mounted) return;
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
            WidgetsBinding.instance.lifecycleState ==
                AppLifecycleState.resumed &&
            ModalRoute.of(context)?.isCurrent == true &&
            ref.read(currentGroupProvider)?.id == owner,
        blocked: blocked,
        confirm: _confirm,
        perform: (method, args) async {
          if (method != 'chat.attach') {
            return _deviceAction(actions, method, args);
          }
          final draft = ref.read(activeComposerDraftProvider);
          if (draft.document.nodes.whereType<SpeechComposerNode>().isNotEmpty) {
            throw PlatformException(code: 'busy');
          }
          final text = args['text'] as String;
          final current = draft.text.text;
          final content = current.isEmpty ? text : '$current\n$text';
          draft.text.value = TextEditingValue(
            text: content,
            selection: TextSelection.collapsed(offset: content.length),
          );
          draft.document.setPlainText(content);
          _session?.dispose();
          if (widget.onDraftAttached case final onDraftAttached?) {
            onDraftAttached();
          } else {
            Navigator.of(context).pop();
          }
          return null;
        },
        onStatus: (status) {
          if (!mounted || _controller != controller) return;
          final threeStatus =
              status == 'threeReady' || status == 'threeFallback';
          if ((threeStatus && !usesThree) || (status == 'ready' && usesThree)) {
            return;
          }
          _deadline?.cancel();
          if (status == 'ready' || threeStatus) {
            if (threeStatus) Logger.i('ApplicationPage', status);
            if (!_ready) setState(() => _ready = true);
          } else if (!_ready) {
            _fail('应用脚本运行出错，请检查源码或请助手修改。');
          } else if (ModalRoute.of(context)?.isCurrent == true &&
              !_showSource) {
            // Keep unsaved input when just one operation fails.
            ScaffoldMessenger.of(context)
              ..removeCurrentSnackBar()
              ..showSnackBar(
                  const SnackBar(content: Text('这次操作遇到问题，可以重试或请助手修改应用。')));
          }
        },
      );
      final document = buildApplicationDocument(
        source: source,
        session: session.token,
        modules: modules,
        theme: ArtifactThemeTokenMapper.fromSpec(context.appThemeSpec),
        reducedMotion: MediaQuery.disableAnimationsOf(context),
        react: react,
        three: three,
      );
      await controller.setJavaScriptMode(JavaScriptMode.unrestricted);
      await controller.setNavigationDelegate(NavigationDelegate(
        onPageFinished: usesThree
            ? (_) {
                if (mounted && _controller == controller) {
                  _syncThreeVisibility(force: true);
                }
              }
            : null,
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
      if (!mounted) return;
      _usesThree = usesThree;
      setState(() => _controller = controller);
      _deadline = Timer(const Duration(seconds: 15), () {
        if (mounted && !_ready) _fail('应用启动超时。');
      });
      await controller.loadHtmlString(document);
    } catch (_) {
      if (mounted) _fail('暂时无法打开应用，请检查源文件是否可用。');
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

  void _fail(String reason) {
    _close();
    setState(() => _failure = reason);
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

  @override
  Widget build(BuildContext context) {
    final spacing = context.appThemeSpec.core.spacing;
    final controller = _controller;
    return Scaffold(
      appBar: AppBar(
        systemOverlayStyle: Theme.of(context).brightness == Brightness.dark
            ? SystemUiOverlayStyle.light
            : SystemUiOverlayStyle.dark,
        titleSpacing: Navigator.of(context).canPop() ? spacing.xxs : spacing.lg,
        title: Text(widget.projection.title,
            style: context.uiType(17, weight: FontWeight.w600),
            maxLines: 1,
            overflow: TextOverflow.ellipsis),
        actions: [
          if (_source != null && (_ready || _failure != null))
            SourceViewToggle(
              showingSource: _showSource,
              returnLabel: '返回应用',
              onToggle: () {
                setState(() => _showSource = !_showSource);
                _syncThreeVisibility();
              },
            ),
          SizedBox(width: spacing.xxs),
        ],
      ),
      body: SafeArea(
          child: IndexedStack(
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
                Center(
                    child: SingleChildScrollView(
                  padding: EdgeInsets.all(spacing.lg),
                  child: Column(mainAxisSize: MainAxisSize.min, children: [
                    Semantics(
                      liveRegion: true,
                      child: Text(_failure!,
                          style: context.uiType(15),
                          textAlign: TextAlign.center),
                    ),
                    SizedBox(height: spacing.sm),
                    TextButton(onPressed: _open, child: const Text('重试')),
                  ]),
                ))
              else if (!_ready)
                ColoredBox(
                  color: Theme.of(context).scaffoldBackgroundColor,
                  child: Center(
                      child: Semantics(
                          label: '正在打开应用',
                          child: const ActionMark(
                              glyph: ActionGlyph.artifact,
                              running: true,
                              size: 36))),
                ),
            ]),
            if (_showSource)
              Padding(
                  padding: EdgeInsets.all(spacing.md),
                  child: SourceCodeView(source: _source!)),
          ])),
    );
  }
}

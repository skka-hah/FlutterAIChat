part of 'dsh_settings.dart';

enum _Editor { remote, apiKey, replacementKey }

/// Connection, credential entry and verification share one sheet. The editor
/// owns only its draft and leaves both the connection and preference untouched
/// until the user explicitly submits it.
class _ManagementSheet extends ConsumerStatefulWidget {
  const _ManagementSheet();

  @override
  ConsumerState<_ManagementSheet> createState() => _ManagementSheetState();
}

class _ManagementSheetState extends ConsumerState<_ManagementSheet> {
  _Editor? _editor;

  void _edit(_Editor? editor) => setState(() => _editor = editor);

  @override
  Widget build(BuildContext context) {
    final status = ref.watch(_statusProvider);
    final actions = ref.read(dshSettingsControllerProvider.notifier);
    final spec = context.appThemeSpec;
    final gap = spec.core.spacing;
    final motion = spec.core.motion;
    final active = status.connection;
    final credential = status.host.valueOrNull == DshHostStatus.ready
        ? ref.watch(dshApiKeyProvider)
        : null;
    final canChoose = status.verified && !status.action.pending;
    final editor = _editor;
    final editing = editor != null && active == null;
    final content = editing
        ? _CredentialForm(
            editor: editor,
            initial:
                editor == _Editor.apiKey ? credential?.valueOrNull ?? '' : '',
            onCancel: () => _edit(null),
            onConnect: (connection) {
              _edit(null);
              actions.connect(connection);
            },
            onSaveKey: actions.saveKey,
          )
        : Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (active == null)
                ..._availableHosts(status, actions, credential)
              else
                _activeHost(status, actions, active),
              SizedBox(height: gap.xs),
              AppSettingsRow.toggle(
                title: '新对话使用 DSH',
                description: status.verified ? '断开连接后自动关闭' : '验证通过后可开启',
                trailing: AppCompactSwitch(
                  key: const ValueKey('dsh-new-chat-switch'),
                  value: status.verified &&
                      ref.watch(dshDefaultForNewChatsProvider),
                  onChanged: canChoose ? actions.useForNewChats : null,
                ),
              ),
              if (active != null) _disconnect(status, actions),
            ],
          );
    // Back and the shell close control leave editing before closing the
    // management view. Keep the credential field stable as the keyboard opens.
    final duration = context.motionDuration(motion.quick);
    return PopScope<void>(
      canPop: !editing,
      onPopInvokedWithResult: (popped, _) {
        if (!popped && editing) _edit(null);
      },
      child: SingleChildScrollView(
        key: ValueKey(editor),
        padding: EdgeInsets.fromLTRB(gap.lg, gap.xs, gap.lg, gap.xl),
        child: editing || duration == Duration.zero
            ? content
            : AnimatedSize(
                alignment: Alignment.topCenter,
                duration: duration,
                curve: motion.easeOut,
                child: content,
              ),
      ),
    );
  }

  List<Widget> _availableHosts(_Status status, DshSettingsController actions,
      AsyncValue<String>? credential) {
    final spec = context.appThemeSpec;
    final gap = spec.core.spacing;
    final available = !status.action.pending;
    final readingKey = credential?.isLoading == true;
    final keyUnreadable = credential?.hasError == true && !readingKey;
    final keyMessage = status.action == DshSettingsAction.saving ||
        status.action == DshSettingsAction.saveFailed;
    return [
      _Group(
        color: spec.semantic.interaction.focus.withValues(alpha: .07),
        children: [
          AppSettingsRow(
            title: 'DSH 调试连接',
            description: '对话存于远端',
            onTap: available ? () => _edit(_Editor.remote) : null,
          ),
        ],
      ),
      SizedBox(height: gap.xs),
      _Group(
        children: [
          AppSettingsRow(
            title: '端内 DSH',
            description: status.hostIssue ??
                (keyMessage ? null : status.actionMessage) ??
                '使用云端模型时，内容会发给服务商',
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              spacing: gap.xs,
              children: [
                if (status.host.isLoading ||
                    status.action == DshSettingsAction.starting)
                  _working,
                if (status.hostIssue == null)
                  TextButton(
                    key: const ValueKey('dsh-embedded-start'),
                    onPressed: status.action == DshSettingsAction.starting
                        ? actions.cancelStart
                        : available && !readingKey && credential?.asData != null
                            ? actions.start
                            : null,
                    style: TextButton.styleFrom(
                      foregroundColor: spec.semantic.interaction.focus,
                      backgroundColor: spec.paper,
                    ),
                    child: Text(status.action == DshSettingsAction.starting
                        ? '取消'
                        : '启动'),
                  ),
              ],
            ),
          ),
          if (status.hostIssue == null)
            AppSettingsRow(
              title: 'DeepSeek API Key',
              description: keyMessage ? status.actionMessage : null,
              trailing: Row(
                mainAxisSize: MainAxisSize.min,
                spacing: gap.xs,
                children: [
                  if (status.action == DshSettingsAction.saving || readingKey)
                    _working,
                  Text(
                      readingKey
                          ? '读取中'
                          : keyUnreadable
                              ? '读取失败'
                              : (credential?.valueOrNull ?? '').isEmpty
                                  ? '未设置'
                                  : '已设置',
                      style: context.captionStyle),
                ],
              ),
              onTap: !available || readingKey || keyUnreadable
                  ? null
                  : () => _edit(_Editor.apiKey),
            ),
          if (keyUnreadable)
            Padding(
              padding: EdgeInsets.fromLTRB(gap.lg, 0, gap.lg, gap.xs),
              child: Align(
                alignment: AlignmentDirectional.centerStart,
                child: Wrap(
                  spacing: gap.xs,
                  children: [
                    TextButton(
                      onPressed: available
                          ? () => ref.invalidate(dshApiKeyProvider)
                          : null,
                      child: const Text('重试读取'),
                    ),
                    TextButton(
                      onPressed: available
                          ? () => _edit(_Editor.replacementKey)
                          : null,
                      child: const Text('重新输入密钥'),
                    ),
                  ],
                ),
              ),
            ),
        ],
      ),
    ];
  }

  Widget _activeHost(_Status status, DshSettingsController actions,
      DshDebugConnection connection) {
    final spec = context.appThemeSpec;
    final color = status.verifying
        ? spec.workflowRunning
        : status.verified
            ? spec.workflowSuccess
            : spec.semantic.state.error;
    return Semantics(
      liveRegion: true,
      child: _Group(
        color: color.withValues(alpha: .08),
        children: [
          AppSettingsRow(
            title: status.verificationLabel,
            description: status.embedded
                ? connection.usedFallback
                    ? '端内 DSH · 已回退版本'
                    : '端内 DSH'
                : connection.origin.toString(),
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              spacing: spec.core.spacing.xs,
              children: [
                if (status.verifying &&
                    status.action != DshSettingsAction.stopping)
                  _working
                else
                  AppIcon(
                    status.verified
                        ? LucideIcons.circleCheck
                        : LucideIcons.circleAlert,
                    size: AppIconSize.md,
                    color: color,
                  ),
                if (status.verification?.hasError == true && !status.verifying)
                  TextButton(
                    onPressed: status.action.pending ? null : actions.retry,
                    child: const Text('重试'),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _disconnect(_Status status, DshSettingsController actions) {
    final spec = context.appThemeSpec;
    final busy = ref.watch(dshHostBusyProvider);
    final stopping = status.action == DshSettingsAction.stopping;
    return AppSettingsRow(
      title: status.embedded ? '端内服务' : '远端连接',
      description:
          busy ? '请先结束 DSH 任务并处理待办。' : status.actionMessage ?? '原对话需重连此宿主才能继续。',
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        spacing: spec.core.spacing.xs,
        children: [
          if (stopping) _working,
          TextButton(
            key: const ValueKey('dsh-disconnect'),
            onPressed: busy || status.action.pending ? null : actions.disconnect,
            style:
                TextButton.styleFrom(foregroundColor: spec.semantic.state.error),
            child: Text(status.embedded ? '停止' : '断开'),
          ),
        ],
      ),
    );
  }
}

class _Group extends StatelessWidget {
  const _Group({this.color, required this.children});

  final Color? color;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final spec = context.appThemeSpec;
    final gap = spec.core.spacing;
    return Material(
      color: color ?? spec.structuredSurface.withValues(alpha: .68),
      borderRadius: BorderRadius.circular(spec.core.radius.lg),
      child: Padding(
        padding: EdgeInsets.symmetric(horizontal: gap.lg, vertical: gap.xs),
        child: Column(children: children),
      ),
    );
  }
}

class _CredentialForm extends StatefulWidget {
  const _CredentialForm({
    required this.editor,
    required this.initial,
    required this.onCancel,
    required this.onConnect,
    required this.onSaveKey,
  });

  final _Editor editor;
  final String initial;
  final VoidCallback onCancel;
  final ValueChanged<DshDebugConnection> onConnect;
  final Future<bool> Function(String) onSaveKey;

  @override
  State<_CredentialForm> createState() => _CredentialFormState();
}

class _CredentialFormState extends State<_CredentialForm> {
  late final _input = TextEditingController(text: widget.initial);
  final _focus = FocusNode();
  String? _error;
  String? _origin;
  bool _saving = false;
  bool get _remote => widget.editor == _Editor.remote;
  bool get _replacing => widget.editor == _Editor.replacementKey;

  @override
  void initState() {
    super.initState();
    _focus.requestFocus();
  }

  @override
  void dispose() {
    _input.dispose();
    _focus.dispose();
    super.dispose();
  }

  // Never render the launch URL or its parse exception. Only the normalized
  // origin of a successfully parsed address is safe to show for confirmation.
  void _preview(String value) {
    String? origin;
    try {
      origin = DshDebugConnection.fromLaunchUrl(value).origin.toString();
    } on FormatException {
      // An incomplete draft only becomes an error on submit.
    }
    if (origin == _origin && _error == null) return;
    setState(() {
      _origin = origin;
      _error = null;
    });
  }

  Future<void> _apply() async {
    if (_saving || ModalRoute.isCurrentOf(context) != true) return;
    if (!_remote) {
      final value = _input.text.trim();
      if (_replacing && value.isEmpty) {
        setState(() => _error = '请输入新密钥');
        return;
      }
      setState(() {
        _saving = true;
        _error = null;
      });
      final saved = await widget.onSaveKey(value);
      if (!mounted) return;
      if (saved) {
        widget.onCancel();
      } else {
        setState(() {
          _saving = false;
          _error = '密钥保存失败，请重试';
        });
      }
      return;
    }
    try {
      widget.onConnect(DshDebugConnection.fromLaunchUrl(_input.text));
    } on FormatException {
      setState(() => _error = '请输入含启动令牌的 DSH 地址');
      _focus.requestFocus();
    }
  }

  @override
  Widget build(BuildContext context) {
    final spec = context.appThemeSpec;
    final gap = spec.core.spacing;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        AppTextInputField(
          label: _remote ? 'DSH 启动地址' : 'DeepSeek API Key',
          hintText: _remote ? '粘贴含令牌的启动地址' : '输入密钥',
          controller: _input,
          focusNode: _focus,
          enabled: !_saving,
          obscureText: true,
          onChanged: _remote ? _preview : null,
          textInputAction: TextInputAction.done,
          onFieldSubmitted: (_) => _apply(),
          errorText: _error,
        ),
        SizedBox(height: gap.sm),
        if (_origin != null)
          Padding(
            padding: EdgeInsets.only(bottom: gap.xs),
            child: Text(_origin!,
                style: context.uiType(14, weight: FontWeight.w600)),
          ),
        Text(
          _remote
              ? '仅连接可信宿主，对话将保存在远端。'
              : _replacing
                  ? '保存后替换无法读取的密钥，仅用于端内 DSH。'
                  : '仅用于端内 DSH。留空使用宿主已有凭据。',
          style: context.captionStyle,
        ),
        SizedBox(height: gap.lg),
        Row(
          children: [
            Expanded(
                child: TextButton(
                    onPressed: _saving ? null : widget.onCancel,
                    child: const Text('取消'))),
            SizedBox(width: gap.xs),
            Expanded(
                child: FilledButton(
                    onPressed: _saving ? null : _apply,
                    child: _saving
                        ? const SettingsActivity(label: '正在保存密钥')
                        : Text(_remote ? '应用' : '保存'))),
          ],
        ),
      ],
    );
  }
}

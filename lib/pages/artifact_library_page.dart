import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../constants/route_constant.dart';
import '../models/artifact/application_display.dart';
import '../models/artifact/artifact_turn_projection.dart';
import '../providers/chat_history_providers.dart';
import '../providers/chat_providers.dart';
import '../services/application/application_store.dart';
import '../services/application/capabilities.dart';
import '../services/artifact/artifact_library.dart';
import '../storage/local_chat_history.dart';
import '../theme/app_control_style.dart';
import '../theme/app_theme_context.dart';
import '../widgets/animations/action_mark.dart';
import '../widgets/confirm_dialog.dart';
import '../widgets/settings/immersive_settings_scaffold.dart';
import '../widgets/shared/app_alert.dart';
import '../widgets/shared/app_chat_icons.dart';
import '../widgets/shared/app_empty.dart';
import '../widgets/shared/app_menu.dart';
import '../widgets/shared/app_status_indicator.dart';
import '../widgets/shared/app_toolbar_button.dart';
import '../widgets/shared/model_search_field.dart';
import 'application_page.dart';
import 'artifact_detail_page.dart';

/// Only advertise the library where both local history and the file host exist.
final artifactLibraryAvailableProvider = Provider<bool>((ref) =>
    ApplicationCapabilities.platformSupported &&
    ref.watch(fileToolRootServiceProvider) != null &&
    ref.watch(databaseProvider) is LocalChatHistory);

final _library = Provider.autoDispose((ref) => ArtifactLibrary(
      ref.watch(databaseProvider) as LocalChatHistory,
      ref.watch(sharedPreferencesProvider),
    ));

final _entries = FutureProvider.autoDispose((ref) {
  var cancelled = false;
  ref.onDispose(() => cancelled = true);
  return ref.watch(_library).list(cancelled: () => cancelled);
});

enum _Filter {
  recent('最近', Icons.history_rounded),
  favorites('收藏', Icons.star_outline_rounded),
  visuals('作品', Icons.insert_chart_outlined_rounded),
  apps('小应用', Icons.grid_view_rounded);

  const _Filter(this.label, this.icon);
  final String label;
  final IconData icon;
}

enum _Action { open, favorite, conversation, clearData }

/// A metadata-only catalog. Opening an item is always an explicit action.
class ArtifactLibraryPage extends ConsumerStatefulWidget {
  const ArtifactLibraryPage({super.key});

  @override
  ConsumerState<ArtifactLibraryPage> createState() =>
      _ArtifactLibraryPageState();
}

class _ArtifactLibraryPageState extends ConsumerState<ArtifactLibraryPage> {
  final _searchFocus = FocusNode();
  var _filter = _Filter.recent;
  var _query = '';
  String? _busy;
  bool _awaitingConfirmation = false;

  bool get _active => mounted && ModalRoute.isCurrentOf(context) == true;

  bool _isChatRoute(Route<dynamic> route) =>
      route.isFirst || route.settings.name == RouteConstant.chatPage;

  String _timeLabel(DateTime value) {
    final time = value.toLocal();
    final hour = time.hour.toString().padLeft(2, '0');
    final minute = time.minute.toString().padLeft(2, '0');
    return '${time.month}月${time.day}日 $hour:$minute';
  }

  Map<String, String> _distinguishingLabels(List<LibraryEntry> entries) {
    // Use the complete, sorted catalog so search and favorites keep the same
    // identity and order as the confirmation, even with only one match shown.
    final byLabel = <(String, String, bool), List<LibraryEntry>>{};
    for (final item in entries) {
      final label =
          (item.title, item.owner.title, item.file.application != null);
      (byLabel[label] ??= []).add(item);
    }
    final labels = <String, String>{};
    for (final siblings in byLabel.values.where((items) => items.length > 1)) {
      final byTime = <String, List<LibraryEntry>>{};
      for (final item in siblings) {
        (byTime[_timeLabel(item.file.updatedAt)] ??= []).add(item);
      }
      for (final MapEntry(key: time, value: matches) in byTime.entries) {
        for (final (index, item) in matches.indexed) {
          labels[item.key] =
              matches.length == 1 ? time : '同名第 ${index + 1} 项 · $time';
        }
      }
    }
    return labels;
  }

  IconData _applicationIcon(ArtifactTurnProjection app) {
    if (app.applicationRuntime.usesThree) {
      return Icons.view_in_ar_rounded;
    }
    if (app.applicationDisplayMode == ApplicationDisplayMode.immersive) {
      return Icons.play_circle_outline_rounded;
    }
    return Icons.grid_view_rounded;
  }

  String _applicationKindLabel(ArtifactTurnProjection app) {
    final usesThree = app.applicationRuntime.usesThree;
    final immersive =
        app.applicationDisplayMode == ApplicationDisplayMode.immersive;
    if (usesThree && immersive) return '3D 沉浸小应用';
    if (usesThree) return '3D 小应用';
    if (immersive) return '沉浸小应用';
    if (app.applicationRuntime.usesReact) return 'React 小应用';
    return '小应用';
  }

  @override
  void dispose() {
    _searchFocus.dispose();
    super.dispose();
  }

  Future<void> _act(LibraryEntry item, _Action action,
      {String? distinguishingLabel}) async {
    if (!_active || _busy != null) return;
    final restoreSearch = action == _Action.open &&
        _searchFocus.hasFocus &&
        MediaQuery.viewInsetsOf(context).bottom > 0;
    FocusScope.of(context).unfocus();
    setState(() => _busy = item.key);
    final library = ref.read(_library);
    final initial = ref.read(currentGroupProvider);
    final navigator = Navigator.of(context);
    final messenger = ScaffoldMessenger.of(context);
    try {
      final current = await library.resolve(item);
      if (!mounted || !_active) return;
      if (current == null) throw StateError('Stale entry');
      if (action == _Action.clearData) {
        setState(() => _awaitingConfirmation = true);
        var confirmed = false;
        final motion = context.appThemeSpec.core.motion;
        final purpose = current.file.application?.description?.trim();
        final target = [
          '「${current.title}」 · ${current.owner.title}',
          if (distinguishingLabel != null) distinguishingLabel,
          if (purpose != null && purpose.isNotEmpty) purpose,
        ].join('\n');
        await showDialog<void>(
          context: context,
          animationStyle: AnimationStyle(
            duration: context.motionDuration(motion.standard),
            reverseDuration: context.motionDuration(motion.quick),
          ),
          builder: (_) => ConfirmDialog(
            title: '清空小应用数据',
            content: '$target\n\n将永久清空这个小应用保存的本机数据。小应用和原对话会保留。',
            confirmText: '清空',
            onConfirm: () => confirmed = true,
          ),
        );
        if (!confirmed || !_active) return;
        setState(() => _awaitingConfirmation = false);
        final verified = await library.resolve(current);
        if (!_active) return;
        final root = ref.read(fileToolRootServiceProvider);
        final instance = verified?.file.application?.instanceId;
        if (verified == null || root == null || instance == null) {
          throw StateError('Missing application');
        }
        await ApplicationStore.forHost(root).clearValues(
            verified.owner.id!, instance,
            active: () =>
                _active &&
                identical(root, ref.read(fileToolRootServiceProvider)));
        if (_active) {
          messenger.showSnackBar(const SnackBar(content: Text('已清空小应用数据')));
        }
        return;
      }
      if (action == _Action.favorite) {
        if (!await library.setFavorite(current, !library.isFavorite(current))) {
          throw StateError('Favorite not saved');
        }
        return;
      }
      if (action == _Action.open && current.file.visual != null) {
        final visual =
            await current.readVisual(ref.read(fileToolRootServiceProvider)!);
        if (await library.resolve(current) == null) {
          throw StateError('Visual changed during open');
        }
        if (!_active) return;
        setState(() => _busy = null);
        await navigator.push<void>(MaterialPageRoute(
          builder: (_) => ArtifactDetailPage(projection: visual),
        ));
        return;
      }

      // Application SDK calls remain bound to the original chat while the
      // catalog stays on the back stack.
      if (ref.read(currentGroupProvider)?.id != initial?.id) return;
      final found = await ref
          .read(chatHistoryLocatorProvider)
          .openMessage(current.owner, current.file.messageId);
      if (!_active) return;
      if (!found) throw StateError('Missing message');
      final verified = await library.resolve(current);
      if (!_active) return;
      final selected = ref.read(currentGroupProvider);
      if (verified == null ||
          selected?.isLocal != true ||
          selected?.id != current.owner.id) {
        throw StateError('Owner changed');
      }
      if (action == _Action.conversation) {
        navigator.popUntil(_isChatRoute);
        return;
      }
      setState(() => _busy = null);
      await navigator.push<void>(MaterialPageRoute(
        builder: (_) => ApplicationPage(
          projection: verified.file.application!,
          onDraftAttached: () => navigator.popUntil(_isChatRoute),
        ),
      ));
    } catch (_) {
      if (!_active) return;
      ref.invalidate(_entries);
      messenger.showSnackBar(SnackBar(
          content: Text(switch (action) {
        _Action.favorite => '无法更新收藏，请重试',
        _Action.clearData => '无法清空，内容可能已更新或移除',
        _ => '无法打开，内容可能已更新或移除',
      })));
    } finally {
      if (mounted) {
        setState(() {
          _busy = null;
          _awaitingConfirmation = false;
        });
        if (_active && restoreSearch) _searchFocus.requestFocus();
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final entries = ref.watch(_entries);
    final gap = context.appThemeSpec.core.spacing;
    return ImmersiveSettingsScaffold(
      title: AppChatIcon.library.label,
      headerStyle: SettingsHeaderStyle.nested,
      trailing: AppToolbarButton(
        tooltip: '刷新目录',
        icon: Icons.refresh_rounded,
        onPressed: _busy != null || entries.isLoading
            ? null
            : () => ref.invalidate(_entries),
      ),
      body: SafeArea(
        top: false,
        child: Column(children: [
          SizedBox(height: gap.md),
          Row(children: [
            Expanded(
                child: AppSearchField(
              hintText: '搜索名称或对话',
              focusNode: _searchFocus,
              onChanged: (value) => setState(() => _query = value),
            )),
            SizedBox(width: gap.sm),
            AppMenuButton<_Filter>(
              tooltip: '筛选作品与小应用',
              alignEnd: true,
              selectedValue: _filter,
              onSelected: (filter) => setState(() => _filter = filter),
              items: [
                for (final option in _Filter.values)
                  AppMenuItem(
                      value: option, label: option.label, icon: option.icon),
              ],
              child: Padding(
                padding: EdgeInsets.symmetric(horizontal: gap.xs),
                child: Row(children: [
                  Text(_filter.label,
                      style: context.uiType(15, weight: FontWeight.w500)),
                  const Icon(Icons.keyboard_arrow_down_rounded, size: 18),
                ]),
              ),
            ),
          ]),
          SizedBox(height: gap.sm),
          Expanded(
              child: entries.when(
            skipLoadingOnRefresh: false,
            loading: () => const Center(
              child: AppStatusIndicator(
                  phase: AppStatusPhase.running, label: '正在读取目录'),
            ),
            error: (_, __) => Center(
              child: SingleChildScrollView(
                child: AppAlert(
                  message: '目录读取失败',
                  action: TextButton(
                    onPressed: () => ref.invalidate(_entries),
                    child: const Text('重试'),
                  ),
                ),
              ),
            ),
            data: _list,
          )),
        ]),
      ),
    );
  }

  Widget _list(List<LibraryEntry> entries) {
    final library = ref.watch(_library);
    final visible = entries
        .where((item) =>
            item.matches(_query) &&
            switch (_filter) {
              _Filter.recent => true,
              _Filter.favorites => library.isFavorite(item),
              _Filter.visuals => item.file.visual != null,
              _Filter.apps => item.file.application != null,
            })
        .toList();
    if (visible.isEmpty) {
      final searching = _query.trim().isNotEmpty;
      return Center(
        child: SingleChildScrollView(
          child: AppEmpty(
            icon: searching ? Icons.search_rounded : _filter.icon,
            title: searching
                ? '没有符合条件的结果'
                : _filter == _Filter.favorites
                    ? '还没有收藏'
                    : _filter == _Filter.recent
                        ? '本地对话中还没有作品或小应用'
                        : '还没有${_filter.label}',
            description: searching
                ? '试试其他名称或对话标题。'
                : _filter == _Filter.favorites
                    ? '从作品或小应用的更多菜单中选择「收藏」。'
                    : null,
          ),
        ),
      );
    }
    final spec = context.appThemeSpec;
    final gap = spec.core.spacing;
    final distinguishingLabels = _distinguishingLabels(entries);
    return ListView.builder(
      key: ValueKey((_filter, _query)),
      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
      itemCount: visible.length,
      itemBuilder: (context, index) {
        final item = visible[index];
        final favorite = library.isFavorite(item);
        final application = item.file.application;
        final icon = application != null
            ? _applicationIcon(application)
            : _Filter.visuals.icon;
        final kindLabel = application != null
            ? _applicationKindLabel(application)
            : _Filter.visuals.label;
        final date = item.file.updatedAt.toLocal();
        final when = '${date.month}月${date.day}日';
        final distinguishingLabel = distinguishingLabels[item.key];
        final description = application?.description?.trim() ?? '';
        return ListTile(
          key: ValueKey('library-item-${item.key}'),
          contentPadding: EdgeInsetsDirectional.only(start: gap.xs),
          minLeadingWidth: 20,
          horizontalTitleGap: gap.sm,
          leading: Icon(icon, size: 20, color: spec.secondaryText),
          title: Text(item.title,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: context.uiType(15, weight: FontWeight.w500)),
          subtitle: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (description.isNotEmpty) ...[
                Text(description,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: context.uiType(13, color: spec.secondaryText)),
                SizedBox(height: gap.xxs),
              ],
              Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                if (favorite) ...[
                  Icon(Icons.star_rounded,
                      size: 15,
                      color: spec.workflowRunning,
                      semanticLabel: '已收藏'),
                  SizedBox(width: gap.xxs),
                ],
                Expanded(
                    child: Text(
                        distinguishingLabel ??
                            '$kindLabel · $when · ${item.owner.title}',
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: context.captionStyle)),
              ]),
              if (distinguishingLabel != null)
                Text('$kindLabel · ${item.owner.title}',
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: context.captionStyle),
            ],
          ),
          onTap: _busy == null ? () => _act(item, _Action.open) : null,
          trailing: _busy == item.key && !_awaitingConfirmation
              ? Semantics(
                  label: '处理中',
                  child: const SizedBox.square(
                    dimension: 44,
                    child: Center(
                        child: ActionMark(
                            glyph: ActionGlyph.process, running: true)),
                  ),
                )
              : AppMenuButton<_Action>(
                  tooltip: distinguishingLabel == null
                      ? '${item.title}的操作'
                      : '${item.title}的操作（$distinguishingLabel）',
                  icon:
                      Icon(AppChatIcon.more.icon, size: AppChatIcon.more.size),
                  onSelected: _busy == null
                      ? (action) => _act(item, action,
                          distinguishingLabel: distinguishingLabel)
                      : null,
                  items: [
                    AppMenuItem(
                        value: _Action.favorite,
                        label: favorite ? '取消收藏' : '收藏',
                        icon: favorite
                            ? Icons.star_rounded
                            : Icons.star_outline_rounded),
                    const AppMenuItem(
                        value: _Action.conversation,
                        label: '回到原对话',
                        icon: Icons.chat_bubble_outline_rounded),
                    if (item.file.application != null)
                      const AppMenuItem(
                        value: _Action.clearData,
                        label: '清空数据',
                        icon: Icons.delete_outline_rounded,
                        destructive: true,
                      ),
                  ],
                ),
        );
      },
    );
  }
}

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../constants/route_constant.dart';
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
import '../widgets/settings/settings_activity.dart';
import '../widgets/shared/app_chat_icons.dart';
import '../widgets/shared/app_menu.dart';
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
  var _filter = _Filter.recent;
  var _query = '';
  String? _busy;

  bool get _active => mounted && ModalRoute.isCurrentOf(context) == true;

  Future<void> _act(LibraryEntry item, _Action action) async {
    if (!_active || _busy != null) return;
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
        var confirmed = false;
        await showDialog<void>(
          context: context,
          builder: (_) => ConfirmDialog(
            title: '清空小应用数据',
            content:
                '将删除「${current.owner.title}」中「${current.title}」保存的本机数据，无法恢复。小应用和原对话会保留。',
            confirmText: '清空',
            onConfirm: () => confirmed = true,
          ),
        );
        if (!confirmed || !_active) return;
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

      // Application SDK calls, including attaching an editable draft, belong
      // to the original chat. Return to that chat when the application closes.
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
      navigator.popUntil((route) =>
          route.isFirst || route.settings.name == RouteConstant.chatPage);
      if (action == _Action.open) {
        await navigator.push<void>(MaterialPageRoute(
          builder: (_) =>
              ApplicationPage(projection: verified.file.application!),
        ));
      }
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
      if (mounted) setState(() => _busy = null);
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
            loading: () =>
                const Center(child: SettingsActivity(label: '正在读取目录')),
            error: (_, __) => Center(
                child: TextButton(
              onPressed: () => ref.invalidate(_entries),
              child: const Text('目录读取失败，点此重试'),
            )),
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
      return Center(
          child: Text(
        _query.trim().isNotEmpty
            ? '没有符合条件的结果'
            : _filter == _Filter.favorites
                ? '还没有收藏'
                : _filter == _Filter.recent
                    ? '本地对话中还没有作品或小应用'
                    : '还没有${_filter.label}',
        style: context.captionStyle,
      ));
    }
    final spec = context.appThemeSpec;
    final gap = spec.core.spacing;
    return ListView.builder(
      key: ValueKey((_filter, _query)),
      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
      itemCount: visible.length,
      itemBuilder: (context, index) {
        final item = visible[index];
        final favorite = library.isFavorite(item);
        final app = item.file.application != null;
        final kind = app ? _Filter.apps : _Filter.visuals;
        final date = item.file.updatedAt.toLocal();
        final when = '${date.month}月${date.day}日';
        return ListTile(
          key: ValueKey('library-item-${item.key}'),
          contentPadding: EdgeInsetsDirectional.only(start: gap.xs),
          minLeadingWidth: 20,
          horizontalTitleGap: gap.sm,
          leading: Icon(kind.icon, size: 20, color: spec.secondaryText),
          title: Text(item.title,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: context.uiType(15, weight: FontWeight.w500)),
          subtitle: Row(children: [
            if (favorite) ...[
              Icon(Icons.star_rounded,
                  size: 15, color: spec.workflowRunning, semanticLabel: '已收藏'),
              SizedBox(width: gap.xxs),
            ],
            Expanded(
                child: Text('${kind.label} · $when · ${item.owner.title}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: context.captionStyle)),
          ]),
          onTap: _busy == null ? () => _act(item, _Action.open) : null,
          trailing: _busy == item.key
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
                  tooltip: '${item.title}的操作',
                  icon:
                      Icon(AppChatIcon.more.icon, size: AppChatIcon.more.size),
                  onSelected:
                      _busy == null ? (action) => _act(item, action) : null,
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

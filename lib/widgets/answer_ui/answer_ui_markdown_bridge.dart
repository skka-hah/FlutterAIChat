import 'dart:convert';

import 'package:answer_ui/answer_ui.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:markdown/markdown.dart' as md;

import '../../models/chat/answer_geo.dart';
import '../../models/chat/answer_math_block_syntax.dart';
import '../../models/chat/answer_media.dart';
import '../../models/chat/answer_ui_fence_syntax.dart';
import '../../services/answer_ui/host_answer_ui_engine.dart';
import '../../services/host/host_action_launcher.dart';
import '../../services/location/geo_coord_transform.dart';
import '../../theme/app_theme_context.dart';
import '../../theme/app_typography.dart';
import '../animations/action_mark.dart';
import '../chat_blocks/answer_media_block.dart';
import '../chat_blocks/artifact_block.dart';
import '../markdown/callout_block_syntax.dart';
import '../markdown/reader_link.dart';

export '../../models/chat/answer_ui_fence_syntax.dart';

/// Reconciles cross-block visualization ownership for one answer so duplicate
/// `EmbedVisualization(id)` calls never mount two `ArtifactBlock`s with the
/// same `GlobalKey`, while line-number shifts during streaming release old
/// block claims on unmount and immediately let the shifted slot re-claim.
class AnswerUiVisualizationClaimRegistry extends ChangeNotifier {
  final Map<String, ({String blockKey, String slotKey})> _claims =
      <String, ({String blockKey, String slotKey})>{};
  final Set<String> _mountedBlocks = <String>{};
  bool _notifyScheduled = false;
  bool _disposed = false;

  void attachBlock(String blockKey) {
    _mountedBlocks.add(blockKey);
  }

  /// Releases claims owned by [blockKey] and schedules a post-frame notification
  /// so any waiting shifted slot can re-claim the visualization.
  void releaseBlock(String blockKey, {bool notify = true}) {
    _mountedBlocks.remove(blockKey);
    var released = false;
    _claims.removeWhere((_, claim) {
      if (claim.blockKey == blockKey) {
        released = true;
        return true;
      }
      return false;
    });
    if (released && notify) {
      _scheduleNotify();
    }
  }

  /// Releases claims previously owned by [blockKey] that were not claimed in
  /// [activeArtifactIds] during [blockKey]'s latest build pass.
  void reconcileBlock(String blockKey, Set<String> activeArtifactIds) {
    var released = false;
    _claims.removeWhere((artifactId, claim) {
      if (claim.blockKey == blockKey &&
          !activeArtifactIds.contains(artifactId)) {
        released = true;
        return true;
      }
      return false;
    });
    if (released) {
      _scheduleNotify();
    }
  }

  bool tryClaim({
    required String artifactId,
    required String blockKey,
    required String slotKey,
    required Set<String> claimedInCurrentBuild,
  }) {
    // Reject duplicate embeds within the same block in the same build pass.
    if (claimedInCurrentBuild.contains(artifactId)) {
      return false;
    }
    final existing = _claims[artifactId];
    if (existing != null &&
        existing.blockKey != blockKey &&
        _mountedBlocks.contains(existing.blockKey)) {
      return false;
    }
    _claims[artifactId] = (blockKey: blockKey, slotKey: slotKey);
    claimedInCurrentBuild.add(artifactId);
    return true;
  }

  void clear() {
    _claims.clear();
    _mountedBlocks.clear();
  }

  void _scheduleNotify() {
    if (_disposed || _notifyScheduled || !hasListeners) return;
    _notifyScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _notifyScheduled = false;
      if (!_disposed) {
        notifyListeners();
      }
    });
  }

  @override
  void dispose() {
    _disposed = true;
    _claims.clear();
    _mountedBlocks.clear();
    super.dispose();
  }
}

/// Carries streaming phase, stable answer identity, and explicit draft callback
/// into Markdown subtrees without breaking [MarkdownBody] caching.
class AnswerUiPhase extends InheritedWidget {
  const AnswerUiPhase({
    super.key,
    required this.streaming,
    this.answerId = '',
    this.engine,
    this.sessionStore,
    this.visualizationClaims,
    this.visualizationClaimRegistry,
    this.onInsertDraft,
    this.actionPort,
    required super.child,
  });

  final bool streaming;
  final String answerId;
  final AnswerUiEngine? engine;
  final AnswerUiSessionStore? sessionStore;
  final Map<String, String>? visualizationClaims;
  final AnswerUiVisualizationClaimRegistry? visualizationClaimRegistry;
  final ValueChanged<String>? onInsertDraft;
  final AnswerUiActionPort? actionPort;

  @override
  bool updateShouldNotify(AnswerUiPhase oldWidget) =>
      streaming != oldWidget.streaming ||
      answerId != oldWidget.answerId ||
      engine != oldWidget.engine ||
      sessionStore != oldWidget.sessionStore ||
      visualizationClaims != oldWidget.visualizationClaims ||
      visualizationClaimRegistry != oldWidget.visualizationClaimRegistry ||
      onInsertDraft != oldWidget.onInsertDraft ||
      actionPort != oldWidget.actionPort;
}

/// Shared indicator for a streamed `answer-media` fence still awaiting closure.
class PendingAnswerBlock extends StatelessWidget {
  const PendingAnswerBlock({super.key});

  @override
  Widget build(BuildContext context) {
    final phase = context.dependOnInheritedWidgetOfExactType<AnswerUiPhase>();
    if (phase?.streaming != true) return const Text('内容未生成完整');
    return const Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        ActionMark(glyph: ActionGlyph.write, running: true),
        SizedBox(width: 8),
        Flexible(child: Text('正在生成…')),
      ],
    );
  }
}

/// Port 3: Renders `answer-ui` elements through the active [AnswerUiEngine].
class AnswerUiMarkdownBuilder extends MarkdownElementBuilder {
  AnswerUiMarkdownBuilder({
    required this.markdown,
    this.lineOffset = 0,
    AnswerUiEngine? engine,
  }) : _engine = engine ?? defaultHostAnswerUiEngine;

  final Widget Function(BuildContext context, String text) markdown;
  final int lineOffset;
  final AnswerUiEngine _engine;

  @override
  bool isBlockElement() => true;

  @override
  Widget visitElementAfter(md.Element element, TextStyle? preferredStyle) {
    final source = element.attributes['source'] ?? '';
    final closed = element.attributes['closed'] == 'true';
    final localLine = int.tryParse(element.attributes['line'] ?? '0') ?? 0;
    final absoluteLine = localLine + lineOffset;
    return _AnswerUiSlot(
      key: ValueKey('answer-ui-slot:$absoluteLine'),
      absoluteLine: absoluteLine,
      source: source,
      fenceClosed: closed,
      engine: _engine,
      markdown: markdown,
    );
  }
}

class _AnswerUiSlot extends StatefulWidget {
  const _AnswerUiSlot({
    super.key,
    required this.absoluteLine,
    required this.source,
    required this.fenceClosed,
    required this.engine,
    required this.markdown,
  });

  final int absoluteLine;
  final String source;
  final bool fenceClosed;
  final AnswerUiEngine engine;
  final Widget Function(BuildContext context, String text) markdown;

  @override
  State<_AnswerUiSlot> createState() => _AnswerUiSlotState();
}

class _AnswerUiSlotState extends State<_AnswerUiSlot> {
  AnswerUiVisualizationClaimRegistry? _registry;
  String? _registeredBlockKey;
  bool _hasBlockedVisualization = false;

  void _handleRegistryChanged() {
    if (mounted && _hasBlockedVisualization) {
      setState(() {});
    }
  }

  void _syncRegistration(
    AnswerUiVisualizationClaimRegistry? registry,
    String blockKey,
  ) {
    if (identical(_registry, registry) && _registeredBlockKey == blockKey) {
      registry?.attachBlock(blockKey);
      return;
    }
    if (_registry != null && _registeredBlockKey != null) {
      _registry!.releaseBlock(_registeredBlockKey!);
    }
    if (!identical(_registry, registry)) {
      _registry?.removeListener(_handleRegistryChanged);
      _registry = registry;
      _registry?.addListener(_handleRegistryChanged);
    }
    _registeredBlockKey = blockKey;
    _registry?.attachBlock(blockKey);
  }

  @override
  void dispose() {
    _registry?.removeListener(_handleRegistryChanged);
    if (_registry != null && _registeredBlockKey != null) {
      _registry!.releaseBlock(_registeredBlockKey!);
    }
    _registry = null;
    _registeredBlockKey = null;
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final phase = context.dependOnInheritedWidgetOfExactType<AnswerUiPhase>();
    final mediaScope =
        context.dependOnInheritedWidgetOfExactType<AnswerMediaScope>();
    final geoScope =
        context.dependOnInheritedWidgetOfExactType<AnswerGeoScope>();
    final resolvedGeo = geoScope?.geo ?? ResolvedAnswerGeo.empty;
    final isStreaming = (phase?.streaming ?? false) && !widget.fenceClosed;
    final activeEngine = phase?.engine ?? widget.engine;
    final blockKey = '${phase?.answerId ?? ''}:${widget.absoluteLine}';
    final registry = phase?.visualizationClaimRegistry;
    _syncRegistration(registry, blockKey);

    final claimedInThisBuild = <String>{};
    _hasBlockedVisualization = false;

    final built = activeEngine.buildBlock(
      blockKey: blockKey,
      source: widget.source,
      streaming: isStreaming,
      host: AnswerUiHostServices(
        media: HostAnswerUiMediaPort(
          mediaScope?.byId ?? const {},
          claimedVisualizations: phase?.visualizationClaims,
          claimRegistry: registry,
          ownerBlockKey: blockKey,
          claimedInCurrentBuild: claimedInThisBuild,
          onVisualizationBlocked: () => _hasBlockedVisualization = true,
        ),
        geoResolver:
            resolvedGeo.isEmpty ? null : HostAnswerUiGeoPort(resolvedGeo),
        actions: phase?.actionPort ??
            HostAnswerUiActionPort(onInsertDraft: phase?.onInsertDraft),
        markdownBuilder: widget.markdown,
        sessionStore: phase?.sessionStore,
      ),
    );
    registry?.reconcileBlock(blockKey, claimedInThisBuild);

    return AnswerUiTheme(
      data: answerUiThemeFromAppSpec(context),
      child: built,
    );
  }
}

/// Port 4: Bridges host turn-verified media receipts into [AnswerUiMediaPort].
///
/// Tracks visualization ownership by `(artifactId -> slotKey)` across the whole
/// answer so the owning node survives interactive rebuilds (`$state` / local UI
/// updates) while duplicate `EmbedVisualization(id)` calls in the same or
/// another `ui` block cannot mount a second `ArtifactBlock` with the same
/// process-global `GlobalKey`.
class HostAnswerUiMediaPort implements AnswerUiMediaPort {
  HostAnswerUiMediaPort(
    this._mediaById, {
    Map<String, String>? claimedVisualizations,
    AnswerUiVisualizationClaimRegistry? claimRegistry,
    String? ownerBlockKey,
    Set<String>? claimedInCurrentBuild,
    VoidCallback? onVisualizationBlocked,
  })  : _claimedVisualizations = claimedVisualizations ?? <String, String>{},
        _claimRegistry = claimRegistry,
        _ownerBlockKey = ownerBlockKey,
        _claimedInCurrentBuild = claimedInCurrentBuild ?? <String>{},
        _onVisualizationBlocked = onVisualizationBlocked;

  final Map<String, ResolvedAnswerMedia> _mediaById;
  final Map<String, String> _claimedVisualizations;
  final AnswerUiVisualizationClaimRegistry? _claimRegistry;
  final String? _ownerBlockKey;
  final Set<String> _claimedInCurrentBuild;
  final VoidCallback? _onVisualizationBlocked;

  @override
  AnswerUiPhotoAsset? resolvePhoto(String photoId) {
    final item = _mediaById[photoId];
    if (item is! ResolvedAnswerPhoto) return null;
    final uri = readerWebDestination(item.url);
    if (uri == null) return null;
    return AnswerUiPhotoAsset(
      id: photoId,
      url: item.url,
      description: item.description,
      sourceLabel: uri.host,
    );
  }

  @override
  AnswerUiVisualizationAsset? resolveVisualization(
    String artifactId, {
    String? slotKey,
  }) {
    final item = _mediaById[artifactId];
    if (item is! ResolvedAnswerVisualization) return null;
    final effectiveOwner = slotKey ?? artifactId;
    final registry = _claimRegistry;
    final blockKey = _ownerBlockKey;
    if (registry != null && blockKey != null) {
      final claimed = registry.tryClaim(
        artifactId: artifactId,
        blockKey: blockKey,
        slotKey: effectiveOwner,
        claimedInCurrentBuild: _claimedInCurrentBuild,
      );
      if (!claimed) {
        _onVisualizationBlocked?.call();
        return null;
      }
    } else {
      final existingOwner = _claimedVisualizations[artifactId];
      if (existingOwner != null && existingOwner != effectiveOwner) {
        return null;
      }
      _claimedVisualizations[artifactId] = effectiveOwner;
    }
    return AnswerUiVisualizationAsset(
      id: artifactId,
      title: item.projection.title,
      builder: (_) => ArtifactBlock(
        projection: item.projection,
        logicalId: item.logicalId,
      ),
    );
  }
}

/// Bridges turn-verified geographic receipts into [AnswerUiGeoPort].
class HostAnswerUiGeoPort implements AnswerUiGeoPort {
  const HostAnswerUiGeoPort(this._geo);

  final ResolvedAnswerGeo _geo;

  @override
  AnswerUiPlaceAsset? resolvePlace(String placeId) =>
      _geo.resolvePlace(placeId);

  @override
  AnswerUiRouteAsset? resolveRoute(String routeId) =>
      _geo.resolveRoute(routeId);
}

/// Port 5: Handles explicit user actions from Answer UI blocks safely.
class HostAnswerUiActionPort implements AnswerUiActionPort {
  HostAnswerUiActionPort({
    this.onInsertDraft,
    HostActionLauncher? actionLauncher,
  }) : _actionLauncher = actionLauncher ?? HostActionLauncher();

  final ValueChanged<String>? onInsertDraft;
  final HostActionLauncher _actionLauncher;

  @override
  void handleAction(BuildContext context, AnswerUiHostAction action) {
    switch (action) {
      case AnswerUiCopyAction(:final text):
        _copyText(context, text);
      case AnswerUiInsertDraftAction(:final text):
        final insert = onInsertDraft;
        if (insert != null) {
          insert(text);
        } else {
          _copyText(context, text);
        }
      case AnswerUiOpenPhotoAction(:final photo):
        final uri = readerWebDestination(photo.url);
        if (uri != null) {
          _showPhotoDialog(context, photo, uri);
        }
      case AnswerUiOpenLinkAction(:final uri):
        openReaderLink(context, uri);
      case AnswerUiOpenMapAction():
        _launchExternal(
          context,
          _actionLauncher.openMapNavigation(
            label: action.name,
            address: action.address.isNotEmpty
                ? action.address
                : action.place?.address,
            coordinate: action.hasVerifiedCoordinates
                ? GeoCoordinate(
                    latitude: action.effectiveLat!,
                    longitude: action.effectiveLng!,
                    coordSystem:
                        _mapCoordSystem(action.effectiveCoordSystem),
                  )
                : null,
            mode: _mapNavigationMode(action.mode),
          ),
        );
      case AnswerUiOpenPlaceAction():
        final hasVerified = action.place != null
            ? (action.place!.verified && action.place!.hasValidCoordinates)
            : (action.lat != null &&
                action.lng != null &&
                action.lat!.isFinite &&
                action.lng!.isFinite);
        final lat =
            action.place?.verified == true ? action.place!.lat : action.lat;
        final lng =
            action.place?.verified == true ? action.place!.lng : action.lng;
        final coordSystem = action.place?.verified == true
            ? action.place!.coordSystem
            : action.coordSystem;
        _launchExternal(
          context,
          _actionLauncher.openMapPlace(
            label: action.name,
            address: action.address.isNotEmpty
                ? action.address
                : action.place?.address,
            coordinate: hasVerified && lat != null && lng != null
                ? GeoCoordinate(
                    latitude: lat,
                    longitude: lng,
                    coordSystem: _mapCoordSystem(coordSystem),
                  )
                : null,
          ),
        );
      case AnswerUiHostExternalAction(:final kind, :final payload):
        _handleExternalAction(context, kind, payload);
    }
  }

  void _handleExternalAction(
    BuildContext context,
    AnswerUiExternalActionKind kind,
    Map<String, Object?> payload,
  ) {
    String? str(String key) {
      final value = payload[key];
      if (value is String && value.trim().isNotEmpty) return value.trim();
      return null;
    }

    int? integer(String key) {
      final value = payload[key];
      if (value is int) return value;
      if (value is num && value.isFinite) return value.round();
      if (value is String) return int.tryParse(value.trim());
      return null;
    }

    switch (kind) {
      case AnswerUiExternalActionKind.tel:
        final phone = str('phone') ?? str('number') ?? str('tel') ?? '';
        _launchExternal(context, _actionLauncher.openPhoneDialer(phone));
      case AnswerUiExternalActionKind.mailto:
        final to = str('to') ?? str('email') ?? '';
        _launchExternal(
          context,
          _actionLauncher.openEmailComposer(
            to: to,
            subject: str('subject'),
            body: str('body'),
          ),
        );
      case AnswerUiExternalActionKind.sms:
        final phone = str('phone') ?? str('number') ?? str('to') ?? '';
        _launchExternal(
          context,
          _actionLauncher.openSmsComposer(phone: phone, body: str('body')),
        );
      case AnswerUiExternalActionKind.timer:
        final seconds = integer('seconds') ??
            integer('durationSeconds') ??
            ((integer('minutes') ?? 0) * 60);
        _launchExternal(
          context,
          _actionLauncher.setCountdownTimer(
            seconds: seconds,
            label: str('label') ?? str('title'),
          ),
        );
      case AnswerUiExternalActionKind.calendarIcs:
        final title = str('title') ?? '';
        final rawStart = str('startAt') ?? str('start');
        final startAt = rawStart == null ? null : DateTime.tryParse(rawStart);
        if (title.isEmpty || startAt == null) {
          _showActionFeedback(context, '日程参数不完整，无法导出');
          return;
        }
        final rawEnd = str('endAt') ?? str('end');
        final endAt = rawEnd == null ? null : DateTime.tryParse(rawEnd);
        _launchExternal(
          context,
          _actionLauncher.shareIcsEvents(
            [
              IcsCalendarEvent(
                title: title,
                startAt: startAt,
                endAt: endAt,
                location: str('location'),
                description: str('description') ?? str('notes'),
                allDay: payload['allDay'] == true,
              ),
            ],
            subject: title,
          ),
        );
      case AnswerUiExternalActionKind.mapNavigation:
        final label = str('name') ?? str('label') ?? str('query') ?? '';
        _launchExternal(
          context,
          _actionLauncher.openMapNavigation(
            label: label,
            address: str('address'),
            query: str('query'),
            mode: _parseNavigationMode(str('mode')),
          ),
        );
    }
  }

  void _launchExternal(
    BuildContext context,
    Future<HostActionResult> future,
  ) {
    future.then((result) {
      if (!context.mounted) return;
      if (result.isLaunched || result.status == HostActionStatus.cancelled) {
        return;
      }
      final message = result.userMessage?.trim();
      _showActionFeedback(
        context,
        message != null && message.isNotEmpty
            ? message
            : switch (result.status) {
                HostActionStatus.unsupported => '当前设备暂不支持此系统操作',
                HostActionStatus.invalidInput => '操作参数无效，无法启动',
                _ => '未能打开目标应用，请稍后重试',
              },
      );
    }).catchError((_) {
      if (!context.mounted) return;
      _showActionFeedback(context, '未能打开目标应用，请稍后重试');
    });
  }

  void _showActionFeedback(BuildContext context, String message) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(message),
          behavior: SnackBarBehavior.floating,
          duration: const Duration(milliseconds: 1800),
        ),
      );
  }

  static GeoCoordSystem _mapCoordSystem(AnswerUiCoordSystem system) =>
      switch (system) {
        AnswerUiCoordSystem.wgs84 => GeoCoordSystem.wgs84,
        AnswerUiCoordSystem.gcj02 => GeoCoordSystem.gcj02,
        AnswerUiCoordSystem.bd09 => GeoCoordSystem.bd09,
      };

  static MapNavigationMode _mapNavigationMode(AnswerUiNavigationMode mode) =>
      switch (mode) {
        AnswerUiNavigationMode.auto => MapNavigationMode.auto,
        AnswerUiNavigationMode.driving => MapNavigationMode.driving,
        AnswerUiNavigationMode.walking => MapNavigationMode.walking,
        AnswerUiNavigationMode.transit => MapNavigationMode.transit,
        AnswerUiNavigationMode.cycling => MapNavigationMode.cycling,
      };

  static MapNavigationMode _parseNavigationMode(String? raw) =>
      switch (raw?.toLowerCase()) {
        'driving' || 'drive' || 'car' => MapNavigationMode.driving,
        'walking' || 'walk' => MapNavigationMode.walking,
        'transit' || 'bus' || 'subway' => MapNavigationMode.transit,
        'cycling' || 'bike' || 'ride' => MapNavigationMode.cycling,
        _ => MapNavigationMode.auto,
      };

  void _copyText(BuildContext context, String text) {
    Clipboard.setData(ClipboardData(text: text)).then((_) {
      if (!context.mounted) return;
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          const SnackBar(
            content: Text('已复制到剪贴板'),
            behavior: SnackBarBehavior.floating,
            duration: Duration(milliseconds: 1400),
          ),
        );
    }).catchError((_) {});
  }

  void _showPhotoDialog(
    BuildContext context,
    AnswerUiPhotoAsset photo,
    Uri uri,
  ) {
    showDialog<void>(
      context: context,
      builder: (dialogContext) {
        final spec = dialogContext.appThemeSpec;
        return Dialog(
          backgroundColor: spec.paper,
          insetPadding: const EdgeInsets.all(16),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(spec.core.radius.lg),
          ),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(spec.core.radius.lg),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                ConstrainedBox(
                  constraints: BoxConstraints(
                    maxHeight: MediaQuery.sizeOf(dialogContext).height * 0.65,
                  ),
                  child: InteractiveViewer(
                    child: Image.network(
                      photo.url,
                      fit: BoxFit.contain,
                      gaplessPlayback: true,
                      webHtmlElementStrategy: WebHtmlElementStrategy.fallback,
                      cacheWidth: (MediaQuery.sizeOf(dialogContext).width *
                              MediaQuery.devicePixelRatioOf(dialogContext))
                          .ceil()
                          .clamp(1, 1600),
                      semanticLabel: photo.description,
                      loadingBuilder: (_, child, progress) {
                        if (progress == null) return child;
                        return const SizedBox(
                          height: 180,
                          child: Center(child: CircularProgressIndicator()),
                        );
                      },
                      errorBuilder: (_, __, ___) => SizedBox(
                        height: 140,
                        child: Center(
                          child: Text(
                            '图片暂不可用',
                            style: TextStyle(
                              fontSize: 13,
                              color: spec.secondaryText,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 10, 12, 10),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          photo.description.isNotEmpty
                              ? photo.description
                              : '图片来源 · ${uri.host}',
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 13,
                            color: spec.secondaryText,
                          ),
                        ),
                      ),
                      TextButton(
                        onPressed: () {
                          Navigator.of(dialogContext).pop();
                          if (context.mounted) {
                            openReaderLink(context, uri);
                          }
                        },
                        child: const Text('查看来源'),
                      ),
                      IconButton(
                        tooltip: '关闭',
                        onPressed: () => Navigator.of(dialogContext).pop(),
                        icon: const Icon(LucideIcons.x),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

/// Theme Bridge: maps host [AppThemeSpec] 1:1 into [AnswerUiThemeData].
AnswerUiThemeData answerUiThemeFromAppSpec(BuildContext context) {
  final spec = context.appThemeSpec;
  final s = spec.semantic;
  final c = spec.core;
  return AnswerUiThemeData(
    brightness: spec.brightness,
    paper: s.surfaces.panelBackground,
    surfaceSubtle: s.surfaces.structuralSurface,
    surfaceMuted: s.surfaces.toolResultSurface,
    textPrimary: s.text.primary,
    textSecondary: s.text.secondary,
    textTertiary: s.text.tertiary,
    textInverse: s.text.inverse,
    border: s.interaction.border,
    subtleBorder: s.interaction.subtleBorder,
    accent: s.interaction.focus,
    positive: s.state.success,
    warning: s.state.warning,
    danger: s.state.error,
    info: s.state.info,
    chartPalette: [
      s.chart.series1,
      s.chart.series2,
      s.chart.series3,
      s.chart.series4,
      s.chart.series5,
    ],
    chartGrid: s.chart.grid,
    chartAxis: s.chart.axis,
    spacingXs: c.spacing.xs,
    spacingSm: c.spacing.sm,
    spacingMd: c.spacing.md,
    spacingLg: c.spacing.lg,
    spacingXl: c.spacing.xl,
    radiusSm: c.radius.sm,
    radiusMd: c.radius.md,
    radiusLg: c.radius.lg,
    motionInstant: c.motion.instant,
    motionQuick: c.motion.quick,
    motionStandard: c.motion.standard,
    uiFontFamily: c.typography.uiFontFamily,
    documentFontFamily: c.typography.documentFontFamily,
    codeFontFamily: c.typography.codeFontFamily,
    fontFallback: AppTypography.documentFontFallback,
  );
}

/// Port 6: Replaces rendered Answer UI and answer-media blocks with readable text.
String readableAnswer(
  String text, {
  bool components = true,
  Map<int, ResolvedAnswerMedia>? mediaByLine,
  Map<String, ResolvedAnswerMedia>? mediaById,
  AnswerUiGeoResolver? geoResolver,
  AnswerUiEngine? engine,
}) {
  final activeEngine = engine ?? defaultHostAnswerUiEngine;
  final hasUi = components && activeEngine.mayContainBlock(text);
  final hasMedia = mediaByLine != null && text.contains(answerMediaFence);
  if (!hasUi && !hasMedia) {
    return text;
  }
  final lines = const LineSplitter().convert(text);
  final document = md.Document(
    extensionSet: md.ExtensionSet.gitHubFlavored,
    blockSyntaxes: [
      if (components) AnswerUiFenceSyntax(fenceTag: activeEngine.fenceTag),
      if (hasMedia) const AnswerMediaSyntax(),
      const MathBlockSyntax(),
      const CalloutBlockSyntax(),
    ],
  );
  final nodes = document.parseLines(lines);
  var changed = false;
  final mediaPort = mediaById == null ? null : HostAnswerUiMediaPort(mediaById);
  for (final node in nodes.reversed.whereType<md.Element>()) {
    if (node.tag != 'answer-ui' && node.tag != answerMediaFence) {
      continue;
    }
    final start = int.parse(node.attributes['line']!);
    final length = int.parse(node.attributes['length']!);
    final source = node.attributes['source']!;
    final closed = node.attributes['closed'] == 'true';
    final description = node.tag == answerMediaFence
        ? _readableMedia(
            closed ? AnswerMediaReference.parse(source) : null,
            closed ? (mediaByLine?[start]) : null,
          )
        : activeEngine.projectReadableText(
            source,
            media: mediaPort,
            geo: geoResolver,
          );
    lines.replaceRange(start, start + length, [description]);
    changed = true;
  }
  return changed ? lines.join('\n') : text;
}

String _readableMedia(
  AnswerMediaReference? reference,
  ResolvedAnswerMedia? media,
) {
  if (reference == null) return '媒体内容不可用';
  final caption = reference.caption;
  return switch (media) {
    ResolvedAnswerPhoto(:final url) =>
      '$caption\n图片来源：[${Uri.parse(url).host}](<$url>)',
    _ => caption,
  };
}

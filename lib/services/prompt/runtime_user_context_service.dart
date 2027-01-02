import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

import '../../models/skill/skill_catalog_entry.dart';
import '../../models/prompt/runtime_user_context_snapshot.dart';
import '../workspace/workspace_binding_service.dart';
import '../skills/skill_context_formatter.dart';
import 'prompt_locale.dart';

typedef RuntimeNowProvider = DateTime Function();
typedef AgentsMdProvider = Future<String> Function();
typedef RuntimePlatformContextProvider = List<String> Function();
typedef RuntimeSkillCatalogProvider = Future<List<SkillCatalogEntry>>
    Function();
typedef RuntimeWorkspaceIdResolver = Future<String?> Function(int? groupId);
typedef RuntimeDeferredToolSummaryProvider = Future<String?> Function(
  int? groupId,
);
typedef RuntimeAdditionalSectionsProvider = Future<List<String>> Function(
  int? groupId,
);

class RuntimeUserContextService {
  RuntimeUserContextService({
    RuntimeNowProvider? nowProvider,
    AgentsMdProvider? agentsMdProvider,
    RuntimePlatformContextProvider? platformContextProvider,
    RuntimeSkillCatalogProvider? skillCatalogProvider,
    RuntimeWorkspaceIdResolver? workspaceIdResolver,
    RuntimeDeferredToolSummaryProvider? deferredToolSummaryProvider,
    RuntimeAdditionalSectionsProvider? additionalSectionsProvider,
    WorkspaceBindingService? workspaceBindingService,
    SkillContextFormatter skillContextFormatter = const SkillContextFormatter(),
  })  : _nowProvider = nowProvider ?? DateTime.now,
        _agentsMdProvider = agentsMdProvider ?? _defaultAgentsMdProvider,
        _platformContextProvider =
            platformContextProvider ?? _defaultPlatformContextProvider,
        _skillCatalogProvider =
            skillCatalogProvider ?? _defaultSkillCatalogProvider,
        _workspaceIdResolver =
            workspaceIdResolver ?? _defaultWorkspaceIdResolver,
        _deferredToolSummaryProvider = deferredToolSummaryProvider ??
            _defaultDeferredToolSummaryProvider,
        _additionalSectionsProvider =
            additionalSectionsProvider ?? _defaultAdditionalSectionsProvider,
        _workspaceBindingService =
            workspaceBindingService ?? WorkspaceBindingService(),
        _skillContextFormatter = skillContextFormatter;

  final RuntimeNowProvider _nowProvider;
  final AgentsMdProvider _agentsMdProvider;
  final RuntimePlatformContextProvider _platformContextProvider;
  final RuntimeSkillCatalogProvider _skillCatalogProvider;
  final RuntimeWorkspaceIdResolver _workspaceIdResolver;
  final RuntimeDeferredToolSummaryProvider _deferredToolSummaryProvider;
  final RuntimeAdditionalSectionsProvider _additionalSectionsProvider;
  final WorkspaceBindingService _workspaceBindingService;
  final SkillContextFormatter _skillContextFormatter;

  /// Returns a derived service bound to a turn-scoped deferred-tool summary
  /// callback without mutating the shared provider instance.
  RuntimeUserContextService withDeferredToolSummaryProvider(
    RuntimeDeferredToolSummaryProvider? deferredToolSummaryProvider,
  ) {
    return RuntimeUserContextService(
      nowProvider: _nowProvider,
      agentsMdProvider: _agentsMdProvider,
      platformContextProvider: _platformContextProvider,
      skillCatalogProvider: _skillCatalogProvider,
      workspaceIdResolver: _workspaceIdResolver,
      deferredToolSummaryProvider: deferredToolSummaryProvider,
      additionalSectionsProvider: _additionalSectionsProvider,
      workspaceBindingService: _workspaceBindingService,
      skillContextFormatter: _skillContextFormatter,
    );
  }

  /// Samples the device clock for one ephemeral planner context.
  Future<RuntimeUserContextSnapshot> buildSnapshot({
    int? groupId,
    PromptLocale locale = PromptLocale.english,
  }) async {
    final platformSections = _platformContextProvider();
    final skillCatalog = await _skillCatalogProvider();
    final workspaceId = await _workspaceIdResolver(groupId);
    final resolvedWorkspace =
        _workspaceBindingService.resolveWorkspaceId(workspaceId);
    final agentsMd = (await _agentsMdProvider()).trim();
    final deferredSummary =
        (await _deferredToolSummaryProvider(groupId))?.trim();
    final extraSections = (await _additionalSectionsProvider(groupId))
        .map((section) => section.trim())
        .where((section) => section.isNotEmpty)
        .toList(growable: false);
    final localTime = _formatIsoDateTime(_nowProvider());
    return RuntimeUserContextSnapshot(
      currentDateText: switch (locale) {
        PromptLocale.english =>
          'The current local date and time is $localTime.',
        PromptLocale.chinese => '设备当前本地日期和时间为 $localTime。',
      },
      agentsMdText: agentsMd,
      skillsSectionText:
          _skillContextFormatter.formatCatalogReminder(skillCatalog),
      additionalSections: [
        '# currentWorkspace\n'
            'Current workspace: ${resolvedWorkspace.workspaceId}'
            '${resolvedWorkspace.isDefault ? ' (default workspace)' : ''}.\n'
            'File root: ${resolvedWorkspace.fileRoot}',
        if (platformSections.isNotEmpty)
          '# runtimePlatform\n${platformSections.join('\n')}',
        if (deferredSummary != null && deferredSummary.isNotEmpty)
          deferredSummary.startsWith('# deferredTools')
              ? deferredSummary
              : '# deferredTools\n$deferredSummary',
        ...extraSections,
      ],
    );
  }

  String buildCurrentMonthYearLabel() {
    final now = _nowProvider();
    return '${_englishMonthName(now.month)} ${now.year}';
  }

  static Future<String> _defaultAgentsMdProvider() async {
    return '';
  }

  static Future<List<SkillCatalogEntry>> _defaultSkillCatalogProvider() async {
    return const [];
  }

  static Future<String?> _defaultWorkspaceIdResolver(int? groupId) async {
    return null;
  }

  static Future<String?> _defaultDeferredToolSummaryProvider(
    int? groupId,
  ) async {
    return null;
  }

  static Future<List<String>> _defaultAdditionalSectionsProvider(
    int? groupId,
  ) async {
    return const <String>[];
  }

  static List<String> _defaultPlatformContextProvider() {
    final platformLabel = _resolvePlatformLabel();
    final formFactorLabel = _resolveFormFactorLabel();
    return <String>[
      'Current runtime platform: $platformLabel.',
      if (formFactorLabel != null)
        'Current device form factor: $formFactorLabel.',
      if (formFactorLabel == 'phone')
        'Prefer compact, touch-friendly layouts that fit narrow mobile screens without horizontal scrolling.',
      if (formFactorLabel == 'tablet')
        'Prefer touch-friendly layouts with stronger section spacing and a centered composition that still works comfortably in portrait.',
      if (platformLabel == 'macOS app')
        'You may use a wider centered layout, but keep text readable and avoid edge-to-edge content.',
    ];
  }

  static String _resolvePlatformLabel() {
    if (kIsWeb) {
      return 'web app';
    }
    switch (defaultTargetPlatform) {
      case TargetPlatform.android:
        return 'Android app';
      case TargetPlatform.iOS:
        return 'iOS app';
      case TargetPlatform.macOS:
        return 'macOS app';
      case TargetPlatform.windows:
        return 'Windows app';
      case TargetPlatform.linux:
        return 'Linux app';
      case TargetPlatform.fuchsia:
        return 'Android-like app';
    }
  }

  static String? _resolveFormFactorLabel() {
    try {
      final view = WidgetsBinding.instance.platformDispatcher.views.firstOrNull;
      if (view == null) {
        return null;
      }
      final logicalWidth = view.physicalSize.width / view.devicePixelRatio;
      final logicalHeight = view.physicalSize.height / view.devicePixelRatio;
      final shortestSide =
          logicalWidth < logicalHeight ? logicalWidth : logicalHeight;
      if (shortestSide >= 600) {
        return 'tablet';
      }
      if (shortestSide > 0) {
        return 'phone';
      }
      return null;
    } catch (_) {
      return null;
    }
  }

  static String _formatIsoDateTime(DateTime value) {
    final year = value.year.toString().padLeft(4, '0');
    String twoDigits(int component) => component.toString().padLeft(2, '0');
    final date = '$year-${twoDigits(value.month)}-${twoDigits(value.day)}';
    final time = '${twoDigits(value.hour)}:${twoDigits(value.minute)}:'
        '${twoDigits(value.second)}';
    final offset = value.timeZoneOffset.inMinutes;
    final minutes = offset.abs();
    final sign = offset < 0 ? '-' : '+';
    return '${date}T$time$sign${twoDigits(minutes ~/ 60)}:'
        '${twoDigits(minutes % 60)}';
  }

  static String _englishMonthName(int month) {
    const months = <String>[
      'January',
      'February',
      'March',
      'April',
      'May',
      'June',
      'July',
      'August',
      'September',
      'October',
      'November',
      'December',
    ];
    if (month < 1 || month > months.length) {
      return 'Unknown';
    }
    return months[month - 1];
  }
}

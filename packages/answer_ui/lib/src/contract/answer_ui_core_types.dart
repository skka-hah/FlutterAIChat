// Pure-Dart core contract types (zero Flutter dependency) so CLI validators,
// headless benchmarks, and non-UI runtimes can use `answer_ui_core.dart`.

/// User-selectable visual density preference for model answers.
enum AnswerUiDensity {
  /// Automatically compose rich native UI when it improves clarity or actionability.
  autoRich,

  /// Prefer plain Markdown prose unless the user explicitly asks for visuals or tools.
  simpleText,
}

/// Supported prompt locales for engine-generated model instructions.
enum AnswerUiLocale {
  english,
  chinese,
}

/// DSL argument syntax preference (evaluated empirically in Stage 1).
enum UiSyntaxStyle {
  /// Pure positional arguments aligned with OpenUI Lang (e.g. `Slider($x, "Days", 1, 14, 1, "d")`).
  positional,

  /// Core required arguments positional, optional arguments named (e.g. `Slider($x, "Days", min: 1, max: 14, unit: "d")`).
  mixedNamed,
}

/// Controlled media asset resolved strictly by the host for the owning turn.
abstract class AnswerUiMediaAsset {
  const AnswerUiMediaAsset();
}

/// Verified photo reference returned by a tool in the same turn.
final class AnswerUiPhotoAsset extends AnswerUiMediaAsset {
  const AnswerUiPhotoAsset({
    required this.id,
    required this.url,
    this.description = '',
    this.sourceLabel = '',
  });

  final String id;
  final String url;
  final String description;
  final String sourceLabel;
}

/// Geographic coordinate reference systems used across host location & map sources.
enum AnswerUiCoordSystem {
  wgs84,
  gcj02,
  bd09,
}

/// Preferred travel mode for map navigation actions and route rendering.
enum AnswerUiNavigationMode {
  auto,
  driving,
  walking,
  transit,
  cycling;

  static AnswerUiNavigationMode parse(Object? raw) {
    final normalized = raw?.toString().trim().toLowerCase() ?? '';
    return switch (normalized) {
      'driving' || 'drive' || 'car' => AnswerUiNavigationMode.driving,
      'walking' || 'walk' || 'foot' => AnswerUiNavigationMode.walking,
      'transit' || 'bus' || 'subway' || 'public' =>
        AnswerUiNavigationMode.transit,
      'cycling' || 'bike' || 'bicycle' || 'ride' =>
        AnswerUiNavigationMode.cycling,
      _ => AnswerUiNavigationMode.auto,
    };
  }
}

/// Immutable geographic coordinate tagged with its coordinate system.
final class AnswerUiGeoPoint {
  const AnswerUiGeoPoint({
    required this.lat,
    required this.lng,
    this.coordSystem = AnswerUiCoordSystem.wgs84,
  });

  final double lat;
  final double lng;
  final AnswerUiCoordSystem coordSystem;

  bool get isValid =>
      lat.isFinite &&
      lng.isFinite &&
      lat >= -90 &&
      lat <= 90 &&
      lng >= -180 &&
      lng <= 180;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is AnswerUiGeoPoint &&
          other.lat == lat &&
          other.lng == lng &&
          other.coordSystem == coordSystem;

  @override
  int get hashCode => Object.hash(lat, lng, coordSystem);
}

/// Turn-verified (or host-resolved) geographic place entity referenced by `placeId`.
final class AnswerUiPlaceAsset {
  const AnswerUiPlaceAsset({
    required this.id,
    required this.name,
    this.lat,
    this.lng,
    this.coordSystem = AnswerUiCoordSystem.wgs84,
    this.address = '',
    this.category = '',
    this.rating = '',
    this.openHours = '',
    this.phone = '',
    this.day = '',
    this.note = '',
    this.sourceLabel = '',
    this.verified = true,
  });

  final String id;
  final String name;
  final double? lat;
  final double? lng;
  final AnswerUiCoordSystem coordSystem;
  final String address;
  final String category;
  final String rating;
  final String openHours;
  final String phone;
  final String day;
  final String note;
  final String sourceLabel;
  final bool verified;

  bool get hasValidCoordinates =>
      lat != null &&
      lng != null &&
      lat!.isFinite &&
      lng!.isFinite &&
      lat! >= -90 &&
      lat! <= 90 &&
      lng! >= -180 &&
      lng! <= 180;

  AnswerUiGeoPoint? get point => hasValidCoordinates
      ? AnswerUiGeoPoint(lat: lat!, lng: lng!, coordSystem: coordSystem)
      : null;
}

/// Turn-verified route polyline connecting places in the owning turn.
final class AnswerUiRouteAsset {
  const AnswerUiRouteAsset({
    required this.id,
    this.label = '',
    this.day = '',
    this.mode = AnswerUiNavigationMode.auto,
    this.distanceMeters,
    this.durationSeconds,
    this.points = const <AnswerUiGeoPoint>[],
    this.stopIds = const <String>[],
    this.sourceLabel = '',
  });

  final String id;
  final String label;
  final String day;
  final AnswerUiNavigationMode mode;
  final int? distanceMeters;
  final int? durationSeconds;
  final List<AnswerUiGeoPoint> points;
  final List<String> stopIds;
  final String sourceLabel;
}

/// Pure-Dart geo resolver subset used by text projection and Flutter renderers.
abstract interface class AnswerUiGeoResolver {
  AnswerUiPlaceAsset? resolvePlace(String placeId);
  AnswerUiRouteAsset? resolveRoute(String routeId);
}

/// Allowed real-world external action kinds forwarded to the host launcher.
enum AnswerUiExternalActionKind {
  tel,
  mailto,
  sms,
  timer,
  calendarIcs,
  mapNavigation;

  /// Aliases aligned with `HostActionRequest` naming in the host capability spec.
  static const dial = AnswerUiExternalActionKind.tel;
  static const email = AnswerUiExternalActionKind.mailto;
  static const startTimer = AnswerUiExternalActionKind.timer;
  static const exportIcs = AnswerUiExternalActionKind.calendarIcs;
}

/// Explicit, user-triggered action emitted by an Answer UI block.
///
/// Engines must never send messages implicitly; host apps handle these explicitly.
sealed class AnswerUiHostAction {
  const AnswerUiHostAction();
}

/// Copy formatted result text to clipboard.
final class AnswerUiCopyAction extends AnswerUiHostAction {
  const AnswerUiCopyAction(this.text);
  final String text;
}

/// Populate the composer draft without auto-sending.
final class AnswerUiInsertDraftAction extends AnswerUiHostAction {
  const AnswerUiInsertDraftAction(this.text);
  final String text;
}

/// Open a full-screen preview for a verified photo.
final class AnswerUiOpenPhotoAction extends AnswerUiHostAction {
  const AnswerUiOpenPhotoAction(this.photo);
  final AnswerUiPhotoAsset photo;
}

/// Open a host-approved link destination.
final class AnswerUiOpenLinkAction extends AnswerUiHostAction {
  const AnswerUiOpenLinkAction(this.uri);
  final Uri uri;
}

/// Explicit user request to launch turn-by-turn or route navigation in an external map app.
final class AnswerUiOpenMapAction extends AnswerUiHostAction {
  const AnswerUiOpenMapAction({
    required this.name,
    this.placeId,
    this.address = '',
    this.lat,
    this.lng,
    this.coordSystem = AnswerUiCoordSystem.wgs84,
    this.mode = AnswerUiNavigationMode.auto,
    this.place,
  });

  final String name;
  final String? placeId;
  final String address;
  final double? lat;
  final double? lng;
  final AnswerUiCoordSystem coordSystem;
  final AnswerUiNavigationMode mode;

  /// Non-null when resolved against a turn-verified geo receipt.
  final AnswerUiPlaceAsset? place;

  /// Alias matching spec terminology.
  String get label => name;

  double? get effectiveLat =>
      place?.verified == true && place!.hasValidCoordinates ? place!.lat : lat;

  double? get effectiveLng =>
      place?.verified == true && place!.hasValidCoordinates ? place!.lng : lng;

  AnswerUiCoordSystem get effectiveCoordSystem =>
      place?.verified == true && place!.hasValidCoordinates
          ? place!.coordSystem
          : coordSystem;

  bool get hasVerifiedCoordinates {
    if (place != null) {
      return place!.verified && place!.hasValidCoordinates;
    }
    return lat != null &&
        lng != null &&
        lat!.isFinite &&
        lng!.isFinite &&
        lat! >= -90 &&
        lat! <= 90 &&
        lng! >= -180 &&
        lng! <= 180;
  }
}

/// Explicit user request to inspect a place pin in an external map app.
final class AnswerUiOpenPlaceAction extends AnswerUiHostAction {
  const AnswerUiOpenPlaceAction({
    required this.name,
    this.placeId,
    this.address = '',
    this.lat,
    this.lng,
    this.coordSystem = AnswerUiCoordSystem.wgs84,
    this.place,
  });

  final String name;
  final String? placeId;
  final String address;
  final double? lat;
  final double? lng;
  final AnswerUiCoordSystem coordSystem;

  /// Non-null when resolved against a turn-verified geo receipt.
  final AnswerUiPlaceAsset? place;

  /// Alias matching spec terminology.
  String get label => name;
}

/// Explicit user request to invoke a host-sanitized external action
/// (`tel`, `mailto`, `sms`, `timer`, `calendarIcs`, `mapNavigation`).
final class AnswerUiHostExternalAction extends AnswerUiHostAction {
  const AnswerUiHostExternalAction({
    required this.kind,
    this.payload = const <String, Object?>{},
  });

  /// Builds an external action with an unmodifiable, scalar-only payload map.
  factory AnswerUiHostExternalAction.sanitized({
    required AnswerUiExternalActionKind kind,
    Map<String, Object?> payload = const <String, Object?>{},
  }) {
    final safe = <String, Object?>{};
    for (final entry in payload.entries) {
      final key = entry.key.trim();
      final val = entry.value;
      if (key.isEmpty || val == null) continue;
      if (val is String) {
        final trimmed = val.trim();
        if (trimmed.isNotEmpty) safe[key] = trimmed;
      } else if (val is num) {
        if (val.isFinite) safe[key] = val;
      } else if (val is bool) {
        safe[key] = val;
      }
    }
    return AnswerUiHostExternalAction(
      kind: kind,
      payload: Map<String, Object?>.unmodifiable(safe),
    );
  }

  final AnswerUiExternalActionKind kind;

  /// Read-only safe scalar payload describing the external action parameters.
  final Map<String, Object?> payload;
}

/// Port 1: Provides system-prompt fragments derived from the engine's catalog.
abstract interface class AnswerUiPromptPort {
  String buildSystemPrompt({
    required AnswerUiLocale locale,
    required AnswerUiDensity density,
  });
}

/// Port 2: Identifies fenced Answer UI blocks in Markdown without leaking DSL internals.
abstract interface class AnswerUiFencePort {
  /// Fence info tag, e.g. `ui`.
  String get fenceTag;

  /// Fast check before invoking full parsing.
  bool mayContainBlock(String markdown);
}

/// Pure-Dart photo resolver subset used by text projection and non-UI runtimes.
abstract interface class AnswerUiPhotoResolver {
  AnswerUiPhotoAsset? resolvePhoto(String photoId);
}

/// Localizable UI and plain-text projection strings for `packages/answer_ui`.
///
/// Ships with built-in Chinese ([AnswerUiStrings.zh]) and English
/// ([AnswerUiStrings.en]) presets so the package can run standalone or adapt
/// to any host locale without hardcoding UI copy inside renderers.
class AnswerUiStrings {
  const AnswerUiStrings({
    required this.buildingBlock,
    required this.unavailableBlock,
    required this.photoSourcePrefix,
    required this.checklistCompletedSuffix,
    required this.doneLabel,
    required this.notDoneLabel,
    required this.expandedLabel,
    required this.collapsedLabel,
    required this.quizCorrect,
    required this.quizIncorrectPrefix,
    required this.quizRetryLabel,
    required this.quizRetrySemantic,
    required this.quizOptionPrefix,
    required this.flashcardFrontBadge,
    required this.flashcardBackBadge,
    required this.flashcardHintPrefix,
    required this.flashcardFlipToBack,
    required this.flashcardFlipToFront,
    required this.flashcardFrontSemanticPrefix,
    required this.flashcardBackSemanticPrefix,
    required this.stepDecreasePrefix,
    required this.stepIncreasePrefix,
    required this.selectPlaceholder,
    required this.selectCurrentPrefix,
    required this.emptyBarChart,
    required this.emptyLineChart,
    required this.emptyDonutChart,
    required this.emptyTimeline,
    required this.emptyFlowchart,
    required this.lineChartSemanticFallback,
    required this.baselinePrefix,
    required this.parallelStageLabel,
    required this.sharePrefix,
    required this.rankPrefix,
    required this.rankSuffix,
    required this.highestValueLabel,
    required this.belowHighestPrefix,
    this.mapDefaultTitle = '地点分布',
    this.emptyMap = '暂无可展示的地点数据',
    this.mapNavigateLabel = '导航',
    this.mapSearchInMapsLabel = '去地图搜索',
    this.mapOpenPlaceLabel = '查看地点',
    this.mapCopyAddressLabel = '复制地址',
    this.mapResetViewLabel = '重置视角',
    this.mapListViewLabel = '列表视图',
    this.mapCanvasViewLabel = '地图视图',
    this.mapTopologyFallbackNotice = '未接入实时坐标 · 按顺序列出站点，可按地名搜索导航',
    this.mapAddressPrefix = '地址：',
    this.mapHoursPrefix = '营业：',
    this.mapRoutePrefix = '[路线] ',
    this.placeSourcePrefix = '地点来源：',
    this.mapTruncatedNotice = '已截断超出上限的地点',
    this.navModeWalking = '步行',
    this.navModeDriving = '驾车',
    this.navModeTransit = '公交',
    this.navModeCycling = '骑行',
    this.mapPlacesUnit = '个地点',
    this.mapRoutesUnit = '条路线',
    this.mapMinuteUnit = '分钟',
    this.mapHourUnit = '小时',
    this.mapSelectedLabel = '已选中',
  });

  const AnswerUiStrings.zh()
      : buildingBlock = '正在构建界面…',
        unavailableBlock = '这部分内容暂时无法显示',
        photoSourcePrefix = '图片来源：',
        checklistCompletedSuffix = '已完成',
        doneLabel = '已完成',
        notDoneLabel = '未完成',
        expandedLabel = '已展开',
        collapsedLabel = '已收起',
        quizCorrect = '回答正确',
        quizIncorrectPrefix = '回答有误 · 正确答案：',
        quizRetryLabel = '重做',
        quizRetrySemantic = '重做此题',
        quizOptionPrefix = '选项 ',
        flashcardFrontBadge = '问题 / 概念',
        flashcardBackBadge = '解析 / 答案',
        flashcardHintPrefix = '提示：',
        flashcardFlipToBack = '点击查看背面',
        flashcardFlipToFront = '点击翻回正面',
        flashcardFrontSemanticPrefix = '记忆卡正面：',
        flashcardBackSemanticPrefix = '记忆卡背面：',
        stepDecreasePrefix = '减少 ',
        stepIncreasePrefix = '增加 ',
        selectPlaceholder = '请选择',
        selectCurrentPrefix = '当前：',
        emptyBarChart = '暂无可展示的条形图数据',
        emptyLineChart = '暂无可展示的趋势图数据',
        emptyDonutChart = '暂无有效的占比数据',
        emptyTimeline = '暂无时间线节点',
        emptyFlowchart = '暂无流程图步骤',
        lineChartSemanticFallback = '趋势折线图',
        baselinePrefix = '基准 ',
        parallelStageLabel = '同时进行',
        sharePrefix = '占比 ',
        rankPrefix = '第 ',
        rankSuffix = ' 名',
        highestValueLabel = '最高值',
        belowHighestPrefix = '比最高值少 ',
        mapDefaultTitle = '地点分布',
        emptyMap = '暂无可展示的地点数据',
        mapNavigateLabel = '导航',
        mapSearchInMapsLabel = '去地图搜索',
        mapOpenPlaceLabel = '查看地点',
        mapCopyAddressLabel = '复制地址',
        mapResetViewLabel = '重置视角',
        mapListViewLabel = '列表视图',
        mapCanvasViewLabel = '地图视图',
        mapTopologyFallbackNotice = '未接入实时坐标 · 按顺序列出站点，可按地名搜索导航',
        mapAddressPrefix = '地址：',
        mapHoursPrefix = '营业：',
        mapRoutePrefix = '[路线] ',
        placeSourcePrefix = '地点来源：',
        mapTruncatedNotice = '已截断超出上限的地点',
        navModeWalking = '步行',
        navModeDriving = '驾车',
        navModeTransit = '公交',
        navModeCycling = '骑行',
        mapPlacesUnit = '个地点',
        mapRoutesUnit = '条路线',
        mapMinuteUnit = '分钟',
        mapHourUnit = '小时',
        mapSelectedLabel = '已选中';

  const AnswerUiStrings.en()
      : buildingBlock = 'Building view…',
        unavailableBlock = 'This section cannot be displayed right now',
        photoSourcePrefix = 'Source: ',
        checklistCompletedSuffix = 'done',
        doneLabel = 'completed',
        notDoneLabel = 'incomplete',
        expandedLabel = 'expanded',
        collapsedLabel = 'collapsed',
        quizCorrect = 'Correct',
        quizIncorrectPrefix = 'Incorrect · Answer: ',
        quizRetryLabel = 'Try again',
        quizRetrySemantic = 'Retry question',
        quizOptionPrefix = 'Option ',
        flashcardFrontBadge = 'Prompt',
        flashcardBackBadge = 'Answer',
        flashcardHintPrefix = 'Hint: ',
        flashcardFlipToBack = 'Tap to reveal answer',
        flashcardFlipToFront = 'Tap to flip back',
        flashcardFrontSemanticPrefix = 'Flashcard front: ',
        flashcardBackSemanticPrefix = 'Flashcard back: ',
        stepDecreasePrefix = 'Decrease ',
        stepIncreasePrefix = 'Increase ',
        selectPlaceholder = 'Select',
        selectCurrentPrefix = 'Current: ',
        emptyBarChart = 'No bar chart data to display',
        emptyLineChart = 'No trend chart data to display',
        emptyDonutChart = 'No valid breakdown data',
        emptyTimeline = 'No timeline entries',
        emptyFlowchart = 'No flowchart steps',
        lineChartSemanticFallback = 'Line chart',
        baselinePrefix = 'Baseline ',
        parallelStageLabel = 'In parallel',
        sharePrefix = 'Share ',
        rankPrefix = '#',
        rankSuffix = '',
        highestValueLabel = 'Highest',
        belowHighestPrefix = 'Below highest by ',
        mapDefaultTitle = 'Locations',
        emptyMap = 'No locations to display',
        mapNavigateLabel = 'Navigate',
        mapSearchInMapsLabel = 'Search in Maps',
        mapOpenPlaceLabel = 'View place',
        mapCopyAddressLabel = 'Copy address',
        mapResetViewLabel = 'Reset view',
        mapListViewLabel = 'List view',
        mapCanvasViewLabel = 'Map view',
        mapTopologyFallbackNotice =
            'No verified coordinates · Stops listed in order; search by name in Maps',
        mapAddressPrefix = 'Address: ',
        mapHoursPrefix = 'Hours: ',
        mapRoutePrefix = '[Route] ',
        placeSourcePrefix = 'Place source: ',
        mapTruncatedNotice = 'Additional locations omitted',
        navModeWalking = 'Walking',
        navModeDriving = 'Driving',
        navModeTransit = 'Transit',
        navModeCycling = 'Cycling',
        mapPlacesUnit = 'places',
        mapRoutesUnit = 'routes',
        mapMinuteUnit = 'min',
        mapHourUnit = 'hr',
        mapSelectedLabel = 'selected';

  final String buildingBlock;
  final String unavailableBlock;
  final String photoSourcePrefix;
  final String checklistCompletedSuffix;
  final String doneLabel;
  final String notDoneLabel;
  final String expandedLabel;
  final String collapsedLabel;
  final String quizCorrect;
  final String quizIncorrectPrefix;
  final String quizRetryLabel;
  final String quizRetrySemantic;
  final String quizOptionPrefix;
  final String flashcardFrontBadge;
  final String flashcardBackBadge;
  final String flashcardHintPrefix;
  final String flashcardFlipToBack;
  final String flashcardFlipToFront;
  final String flashcardFrontSemanticPrefix;
  final String flashcardBackSemanticPrefix;
  final String stepDecreasePrefix;
  final String stepIncreasePrefix;
  final String selectPlaceholder;
  final String selectCurrentPrefix;
  final String emptyBarChart;
  final String emptyLineChart;
  final String emptyDonutChart;
  final String emptyTimeline;
  final String emptyFlowchart;
  final String lineChartSemanticFallback;
  final String baselinePrefix;
  final String parallelStageLabel;
  final String sharePrefix;
  final String rankPrefix;
  final String rankSuffix;
  final String highestValueLabel;
  final String belowHighestPrefix;
  final String mapDefaultTitle;
  final String emptyMap;
  final String mapNavigateLabel;
  final String mapSearchInMapsLabel;
  final String mapOpenPlaceLabel;
  final String mapCopyAddressLabel;
  final String mapResetViewLabel;
  final String mapListViewLabel;
  final String mapCanvasViewLabel;
  final String mapTopologyFallbackNotice;
  final String mapAddressPrefix;
  final String mapHoursPrefix;
  final String mapRoutePrefix;
  final String placeSourcePrefix;
  final String mapTruncatedNotice;
  final String navModeWalking;
  final String navModeDriving;
  final String navModeTransit;
  final String navModeCycling;
  final String mapPlacesUnit;
  final String mapRoutesUnit;
  final String mapMinuteUnit;
  final String mapHourUnit;
  final String mapSelectedLabel;

  String formatNavMode(AnswerUiNavigationMode mode) => switch (mode) {
        AnswerUiNavigationMode.walking => navModeWalking,
        AnswerUiNavigationMode.driving => navModeDriving,
        AnswerUiNavigationMode.transit => navModeTransit,
        AnswerUiNavigationMode.cycling => navModeCycling,
        AnswerUiNavigationMode.auto => '',
      };

  String formatDistance(int? meters) {
    if (meters == null || meters <= 0) return '';
    if (meters < 1000) return '$meters m';
    final km = meters / 1000.0;
    final formatted = km >= 10
        ? km.round().toString()
        : km.toStringAsFixed(1).replaceFirst(RegExp(r'\.0$'), '');
    return '$formatted km';
  }

  String formatDuration(int? seconds) {
    if (seconds == null || seconds <= 0) return '';
    final totalMinutes = (seconds / 60).round().clamp(1, 100000);
    if (totalMinutes < 60) {
      return '$totalMinutes $mapMinuteUnit';
    }
    final hours = totalMinutes ~/ 60;
    final rem = totalMinutes % 60;
    if (rem == 0) return '$hours $mapHourUnit';
    return '$hours $mapHourUnit $rem $mapMinuteUnit';
  }

  String mapSummarySemantic(String title, int placeCount, int routeCount) {
    final parts = <String>[
      if (title.trim().isNotEmpty) title.trim() else mapDefaultTitle,
      '$placeCount $mapPlacesUnit',
      if (routeCount > 0) '$routeCount $mapRoutesUnit',
    ];
    return parts.join(', ');
  }

  String mapPinSemantic(
    String tag,
    String name, {
    String? day,
    bool selected = false,
  }) {
    final parts = <String>[
      if (tag.isNotEmpty) '$tag. $name' else name,
      if (day != null && day.isNotEmpty) day,
      if (selected) mapSelectedLabel,
    ];
    return parts.join(', ');
  }

  String checklistProgress(int completed, int total) =>
      '$completed / $total $checklistCompletedSuffix';

  String checklistItemSemantic(String label, bool done) =>
      '$label，${done ? doneLabel : notDoneLabel}';

  String accordionSemantic(String title, bool expanded) =>
      '$title，${expanded ? expandedLabel : collapsedLabel}';

  String quizIncorrect(String answerLetter) =>
      '$quizIncorrectPrefix$answerLetter';

  String quizOptionSemantic(String letter, String text) =>
      '$quizOptionPrefix$letter：$text';

  String flashcardSemantic({
    required bool flipped,
    required String front,
    required String back,
  }) =>
      flipped
          ? '$flashcardBackSemanticPrefix$back，$flashcardFlipToFront'
          : '$flashcardFrontSemanticPrefix$front，$flashcardFlipToBack';

  String barInsightHighest(String label, int place) =>
      '$label · $rankPrefix$place$rankSuffix · $highestValueLabel';

  String barInsightBehind(String label, int place, String diff) =>
      '$label · $rankPrefix$place$rankSuffix · $belowHighestPrefix$diff';

  String donutLegendSemantic(String label, String value, String share) =>
      '$label，$value，$sharePrefix$share';

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is AnswerUiStrings &&
        other.buildingBlock == buildingBlock &&
        other.unavailableBlock == unavailableBlock &&
        other.photoSourcePrefix == photoSourcePrefix &&
        other.checklistCompletedSuffix == checklistCompletedSuffix &&
        other.quizCorrect == quizCorrect &&
        other.flashcardFrontBadge == flashcardFrontBadge &&
        other.selectPlaceholder == selectPlaceholder &&
        other.emptyBarChart == emptyBarChart &&
        other.parallelStageLabel == parallelStageLabel &&
        other.mapDefaultTitle == mapDefaultTitle &&
        other.mapNavigateLabel == mapNavigateLabel;
  }

  @override
  int get hashCode => Object.hash(
        buildingBlock,
        unavailableBlock,
        photoSourcePrefix,
        checklistCompletedSuffix,
        quizCorrect,
        flashcardFrontBadge,
        selectPlaceholder,
        emptyBarChart,
        parallelStageLabel,
        mapDefaultTitle,
        mapNavigateLabel,
      );
}

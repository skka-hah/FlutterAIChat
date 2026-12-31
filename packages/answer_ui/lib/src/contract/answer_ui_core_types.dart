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
        belowHighestPrefix = '比最高值少 ';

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
        belowHighestPrefix = 'Below highest by ';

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
        other.parallelStageLabel == parallelStageLabel;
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
      );
}

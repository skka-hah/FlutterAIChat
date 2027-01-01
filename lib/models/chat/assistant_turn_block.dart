import 'package:ai_chat/models/interaction/ask_user_question_request.dart';
import 'package:ai_chat/models/interaction/ask_user_question_response.dart';
import 'package:ai_chat/models/artifact/artifact_turn_projection.dart';
import 'package:ai_chat/models/chat/answer_geo.dart';
import 'package:ai_chat/models/chat/answer_media.dart';
import 'package:ai_chat/models/chat/tool_workflow_step.dart';
import 'package:ai_chat/models/tool/tool_result.dart';

/// Supported block types rendered inside one assistant turn.
enum AssistantTurnBlockType {
  analysis,
  toolWorkflow,
  toolResultSummary,
  artifact,
  structuredOutput,
  finalResponse,
}

/// UI-facing block model used to render one assistant turn in document style.
class AssistantTurnBlock {
  /// Stable block id in the current runtime timeline.
  ///
  /// Identifies one block instance (preview-origin and truth-origin blocks
  /// describing the same logical entity intentionally use different ids so
  /// they can coexist as separate render nodes until dedup runs).
  final String id;

  /// Cross-source logical identity shared by preview-origin and truth-origin
  /// blocks that describe the same conceptual entity.
  ///
  /// Used by [ChatTimelineProjectionService] to drop a preview block once the
  /// truth block carrying the same logical id has landed. Null when no
  /// stable cross-source identity is available (e.g. analysis blocks that
  /// only ever come from one source).
  ///
  /// Conventional values:
  ///   - tool workflow / result: `tool:<providerCallId>` (fallback `tool:<turnId>:<stepId>`)
  ///   - final response text:    `final:<turnId>` (and `final:preview:<messageId>` for transient ids)
  final String? logicalId;

  /// Assistant turn owner id.
  final String turnId;

  /// Semantic block type, never inferred at render time from free text.
  final AssistantTurnBlockType type;

  /// Order within the current assistant turn.
  final int sequence;

  /// When the block first became visible.
  final DateTime createdAt;

  /// Last update time for streaming or workflow refresh.
  final DateTime updatedAt;

  /// Optional status, mainly for workflow-like blocks.
  final String? status;

  /// Optional user-facing title.
  final String? title;

  /// Main body text.
  final String? text;

  /// Provider-returned reasoning/thinking text shown as secondary UI content.
  final String? reasoningText;

  /// Structured block payload for future renderers.
  final Map<String, dynamic>? payload;

  /// Typed workflow projection for tool workflow rendering.
  final List<ToolWorkflowStep>? workflowSteps;

  /// Typed tool result projection for result rendering.
  final ToolResult? toolResult;

  /// Typed artifact projection for inline artifact rendering.
  final ArtifactTurnProjection? artifactProjection;

  /// Same-turn media resolved for top-level reference lines in this answer.
  final Map<int, ResolvedAnswerMedia> answerMediaByLine;

  /// Same-turn verified photos and visualizations indexed by exact ID for Answer UI blocks.
  final Map<String, ResolvedAnswerMedia> answerMediaById;

  /// Same-turn verified places and routes extracted from local tool receipts.
  final ResolvedAnswerGeo answerGeo;

  /// Typed ask-user-question request projection for active prompt rendering.
  final AskUserQuestionRequest? askUserQuestionRequest;

  /// Typed ask-user-question result projection for submitted answers.
  final AskUserQuestionResponse? askUserQuestionResponse;

  const AssistantTurnBlock({
    required this.id,
    required this.turnId,
    required this.type,
    required this.sequence,
    required this.createdAt,
    required this.updatedAt,
    this.logicalId,
    this.status,
    this.title,
    this.text,
    this.reasoningText,
    this.payload,
    this.workflowSteps,
    this.toolResult,
    this.artifactProjection,
    this.answerMediaByLine = const {},
    this.answerMediaById = const {},
    this.answerGeo = ResolvedAnswerGeo.empty,
    this.askUserQuestionRequest,
    this.askUserQuestionResponse,
  });

  AssistantTurnBlock copyWith({
    String? id,
    String? turnId,
    AssistantTurnBlockType? type,
    int? sequence,
    DateTime? createdAt,
    DateTime? updatedAt,
    String? logicalId,
    String? status,
    String? title,
    String? text,
    String? reasoningText,
    Map<String, dynamic>? payload,
    List<ToolWorkflowStep>? workflowSteps,
    ToolResult? toolResult,
    ArtifactTurnProjection? artifactProjection,
    Map<int, ResolvedAnswerMedia>? answerMediaByLine,
    Map<String, ResolvedAnswerMedia>? answerMediaById,
    ResolvedAnswerGeo? answerGeo,
    AskUserQuestionRequest? askUserQuestionRequest,
    AskUserQuestionResponse? askUserQuestionResponse,
  }) {
    return AssistantTurnBlock(
      id: id ?? this.id,
      turnId: turnId ?? this.turnId,
      type: type ?? this.type,
      sequence: sequence ?? this.sequence,
      createdAt: createdAt ?? this.createdAt,
      updatedAt: updatedAt ?? this.updatedAt,
      logicalId: logicalId ?? this.logicalId,
      status: status ?? this.status,
      title: title ?? this.title,
      text: text ?? this.text,
      reasoningText: reasoningText ?? this.reasoningText,
      payload: payload ?? this.payload,
      workflowSteps: workflowSteps ?? this.workflowSteps,
      toolResult: toolResult ?? this.toolResult,
      artifactProjection: artifactProjection ?? this.artifactProjection,
      answerMediaByLine: answerMediaByLine ?? this.answerMediaByLine,
      answerMediaById: answerMediaById ?? this.answerMediaById,
      answerGeo: answerGeo ?? this.answerGeo,
      askUserQuestionRequest:
          askUserQuestionRequest ?? this.askUserQuestionRequest,
      askUserQuestionResponse:
          askUserQuestionResponse ?? this.askUserQuestionResponse,
    );
  }
}

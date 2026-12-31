#!/usr/bin/env python3
"""Read structured Flutter AI Chat diagnostics from Axiom as JSON Lines."""

import argparse
import json
import re
import sys
from datetime import datetime, timedelta, timezone
from pathlib import Path
from urllib.error import HTTPError
from urllib.request import HTTPRedirectHandler, Request, build_opener


QUERY_URL = "https://us-east-1.aws.edge.axiom.co/v1/query/_apl?format=tabular"
DATASET = "flutter-ai-chat"
MAX_ROWS = 10000
MAX_RESPONSE_BYTES = 16 * 1024 * 1024

# Keep this reader's allowlists aligned with DiagnosticEvent.capture.
MODULES = frozenset("""
    AgentRunManager ArtifactRenderSessionRecorder
    AppRun BootstrapStartup DatabaseHelper WebChatStorage ChatRecovery ChatInput
    ChatController ChatTrace ChatService ChatSendCoordinator ChatSessionCoordinator
    ChatSummaryController ChatEventRepository ChatGroupTitleController
    ModelRecommendationRecovery ChatAttachmentStorageService ChatListPlacement
    MessagesNotifier FollowUpMode TaskNotifications MemorySession MemoryPause
    SessionContextService SessionContextProjector ModelContextItemEncoder
    SpeechInput SpeechOutput TurnHarness AgentPlannerService DecisionToolCallExecutor
    DefaultToolAdapters ToolPolicyService ToolFailureGuard ToolOrchestratorService LocalAgentSessionBackend
    ApplicationPage ArtifactPreviewSurface ArtifactWebViewLease StableArtifactBlock
    StreamingTraceRecorder StreamingDecisionAccumulator ConfigurableHttpLLM
    SdkResponsesAdapter OpenAiResponsesRuntime OpenAiChatCompletionsRuntime
    AnthropicMessagesRuntime DshHost other
""".split())

EVENTS = frozenset("""
    run.queued run.started run.cancelled run.suspended run.completed run.failed
    app_run.start bootstrap.start bootstrap.first_frame bootstrap.composer_editable
    bootstrap.ready bootstrap.failed turn.start turn.done turn.failed
    turn.terminal_response_ready turn.verifier_retry planner.start planner.done
    planner.sanitized planner.steered planner.retry_scheduled tools.steered
    tool.start tool.done tool.failed tool.paused
    tool.awaiting_confirmation interaction.awaiting_user interaction.resume_confirmation
    interaction.resumed llm.request.start llm.first_chunk llm.request.done llm.request.failed
    streaming.trace.stage streaming.trace.lifecycle responses.replay_item_skipped
    responses.stream.normalized_event responses.stream.raw_event webpage.content
    attachments.context_item_encoded attachments.event_projected_to_context
    attachments.responses_input_item_built attachments.runtime_context_staged
    attachments.turn_runtime_context_extracted attachments.turn_runtime_context_missing
    attachments.user_event_appended speech.input.failed speech.input.offline_handoff
    speech.input.stopped artifact.preview.anomaly artifact.preview.dom_commit
    artifact.preview.final_controller_prepared artifact.preview.final_takeover
    artifact.preview.height_applied artifact.preview.height_sampled
    artifact.preview.runtime_apply_completed artifact.preview.runtime_apply_started
    artifact.preview.session_done artifact.preview.session_started
    artifact.preview.source_progressed artifact.preview.surface_lifecycle
    host.start.ready host.start.failed host.exited gateway.verify.failed
    gateway.verify.ready unstructured
""".split()) | {
    f"{stage}.{status}"
    for stage in (
        "sendStart", "sendDone", "sendFailed", "contextSelected", "llmRequestStart",
        "llmFirstToken", "llmDone", "toolExecuteDone", "toolContextBuilt",
        "toolConfirmationAction",
    )
    for status in ("started", "inProgress", "success", "failure")
}

CHOICES = {
    "buildMode": frozenset(("debug", "profile", "release")),
    "buildSource": frozenset(("clean", "dirty", "unknown")),
    "platform": frozenset("android iOS fuchsia linux macOS windows".split()),
    "product": frozenset(("standard", "labs")),
    "kind": frozenset(("runtime", "trace", "temp", "unknown")),
    "level": frozenset(("debug", "info", "warning", "error", "unknown")),
    "module": MODULES,
    "event": EVENTS,
    "errorType": frozenset("timeout format state argument stack other".split()),
    "apiStyle": frozenset("chatCompletions responses anthropicMessages".split()),
    "purpose": frozenset("planner summary webpageProcessing sideTask".split()),
    "failureReason": frozenset("""
        invalid_arguments tool_blocked tool_cancelled tool_execution_failed
        tool_failure_limit_reached max_duration_reached max_iterations_reached
        max_tool_calls_reached
    """.split()),
    "stage": frozenset("""
        turnStarted modelRequestStarted modelFirstChunk modelRequestCompleted
        toolCallStreamStarted toolCallStreamCompleted waitingForConfirmation
        waitingForInput interactionResumed toolCallStarted toolCallCompleted
        toolCallFailed uiFirstVisible finalTakeover
    """.split()),
    "toolName": frozenset("""
        Read Write Edit Delete LS Glob Grep ask_user_question search_chat_history
        generate_image web_search image_search fetch_webpage delegate_readonly skill
        create_skill create_personal_task deepwiki_read_structure
        create_visualization__guideline create_visualization
        create_application__guideline create_application create_reminder
        create_calendar_event share_result
    """.split()),
}
MEASUREMENTS = frozenset("""
    stepId iteration toolCalls originalToolCalls retainedToolCalls filteredDuplicates
    filteredUnsupported transcriptEvents questionCount elapsedMsSinceStart
    elapsedMsFromStart elapsedMs processingMs idleMs firstChunkMs totalMs messageCount
    payloadBytes chunkCount attachmentCount inputTokens estimatedInputTokens
    outputTokens cachedInputTokens cacheReadInputTokens cacheWriteInputTokens
    cacheMissInputTokens statusCode assistantChars reasoningChars webRoundsUsed
    webRoundsRemaining attempt retryDelayMs
""".split())
NUMERIC_IDS = frozenset(("conversationId", "turnId", "runId"))
STRING_IDS = {
    "buildRevision": re.compile(r"[0-9a-f]{40}"),
    "sessionId": re.compile(r"run_[0-9]{1,20}"),
    "eventId": re.compile(r"[0-9]{1,20}-[0-9]{1,20}"),
    "requestId": re.compile(r"planner_[0-9]+_[0-9]+_[0-9]+"),
}
TIMESTAMP = re.compile(
    r"[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}"
    r"(?:\.[0-9]{1,9})?(?:Z|[+-][0-9]{2}:[0-9]{2})"
)


class QueryError(Exception):
    """A fixed message safe to display without response details."""


class NoRedirect(HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        return None


def credential_path():
    return Path.home() / ".config" / "flutteraichat" / "axiom" / "query.json"


def load_token():
    try:
        data = json.loads(credential_path().read_text(encoding="utf-8"))
    except (OSError, ValueError):
        raise QueryError("Cannot read the Axiom query credentials.") from None
    token = data.get("token") if isinstance(data, dict) else None
    if not isinstance(token, str) or not re.fullmatch(r"[!-~]+", token):
        raise QueryError("The Axiom query credentials need a valid token.")
    return token


def timestamp(value):
    if not TIMESTAMP.fullmatch(value):
        raise argparse.ArgumentTypeError("Use an ISO 8601 time with Z or a UTC offset.")
    try:
        return datetime.fromisoformat(value.replace("Z", "+00:00")).astimezone(timezone.utc)
    except (ValueError, OverflowError):
        raise argparse.ArgumentTypeError("Use a valid ISO 8601 time.") from None


def integer_id(value):
    try:
        result = int(value)
    except ValueError:
        raise argparse.ArgumentTypeError("Use a positive integer.") from None
    if not 0 < result <= 2**63 - 1:
        raise argparse.ArgumentTypeError("Use a positive 64-bit integer.")
    return result


def string_id(field):
    def parse(value):
        if len(value) >= 80 or not STRING_IDS[field].fullmatch(value):
            raise argparse.ArgumentTypeError(f"Invalid {field}.")
        return value

    return parse


def enum_filter(field):
    def parse(value):
        if value not in CHOICES[field]:
            raise argparse.ArgumentTypeError(f"Unknown diagnostic {field}.")
        return value

    return parse


def arguments(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--start", type=timestamp, help="Start time including a UTC offset")
    parser.add_argument("--end", type=timestamp, help="End time including a UTC offset")
    parser.add_argument("--conversation", type=integer_id, help="Conversation ID")
    parser.add_argument("--turn", type=integer_id, help="Persisted turn ID")
    parser.add_argument("--run", type=integer_id, help="Attempt ID within an app session")
    parser.add_argument("--request", type=string_id("requestId"), help="Planner request ID")
    parser.add_argument("--session", type=string_id("sessionId"), help="App startup session ID")
    for name in ("product", "platform", "kind", "level", "event", "module"):
        parser.add_argument(f"--{name}", type=enum_filter(name))
    parser.add_argument("--failure-reason", type=enum_filter("failureReason"))
    parser.add_argument("--build-mode", type=enum_filter("buildMode"))
    parser.add_argument("--build-source", type=enum_filter("buildSource"))
    parser.add_argument("--build-revision", type=string_id("buildRevision"))
    parser.add_argument("--limit", type=integer_id, default=100, help="Maximum rows (default: 100)")
    parser.add_argument("--include-synthetic", action="store_true", help="Include diagnostic probes")
    parser.add_argument("--include-duplicates", action="store_true", help="Keep duplicate event IDs")
    args = parser.parse_args(argv)
    if args.limit > MAX_ROWS:
        parser.error(f"--limit must be at most {MAX_ROWS}")
    return args


def query_payload(args, now):
    end = args.end if args.end is not None else now
    start = args.start if args.start is not None else end - timedelta(hours=1)
    if start >= end:
        raise QueryError("Start time must precede end time.")
    stages = [f"['{DATASET}']"]
    filters = {
        "conversationId": args.conversation,
        "turnId": args.turn,
        "runId": args.run,
        "requestId": args.request,
        "sessionId": args.session,
        "product": args.product,
        "platform": args.platform,
        "kind": args.kind,
        "level": args.level,
        "event": args.event,
        "module": args.module,
    }
    for field, value in filters.items():
        if value is not None:
            stages.append(f"where {field} == {json.dumps(value)}")
    for field, value in (("buildMode", args.build_mode),
                         ("buildSource", args.build_source),
                         ("buildRevision", args.build_revision)):
        if value is not None:
            stages.append(f"where column_ifexists('{field}', '') == {json.dumps(value)}")
    if args.failure_reason is not None:
        stages.append(
            "where column_ifexists('failureReason', '') == "
            + json.dumps(args.failure_reason)
        )
    if not args.include_synthetic:
        stages.append("where coalesce(column_ifexists('synthetic', false), false) != true")
    stages.extend(("order by _time asc", f"take {args.limit}"))
    return {
        "apl": " | ".join(stages),
        "startTime": start.isoformat(timespec="milliseconds").replace("+00:00", "Z"),
        "endTime": end.isoformat(timespec="milliseconds").replace("+00:00", "Z"),
    }


def fetch_rows(payload, token):
    request = Request(
        QUERY_URL,
        data=json.dumps(payload).encode("utf-8"),
        headers={"Authorization": f"Bearer {token}", "Content-Type": "application/json"},
        method="POST",
    )
    try:
        with build_opener(NoRedirect()).open(request, timeout=15) as response:
            body = response.read(MAX_RESPONSE_BYTES + 1)
    except HTTPError as error:
        code = error.code
        error.close()
        raise QueryError(f"Axiom query failed (HTTP {code}).") from None
    except OSError:
        raise QueryError("Could not connect to Axiom.") from None
    if len(body) > MAX_RESPONSE_BYTES:
        raise QueryError("Axiom response is too large. Narrow the time range or limit.")
    try:
        return decode_table(json.loads(body))
    except ValueError:
        raise QueryError("Axiom returned an invalid response.") from None


def decode_table(data):
    invalid = QueryError("Axiom returned an invalid table.")
    if not isinstance(data, dict) or not isinstance(data.get("tables"), list):
        raise invalid
    if not data["tables"]:
        return []
    table = data["tables"][0]
    if not isinstance(table, dict):
        raise invalid
    fields = table.get("fields")
    columns = table.get("columns")
    if not isinstance(fields, list) or not isinstance(columns, list) or len(fields) != len(columns):
        raise invalid
    names = []
    for field in fields:
        if not isinstance(field, dict) or not isinstance(field.get("name"), str):
            raise invalid
        names.append(field["name"])
    if len(set(names)) != len(names) or any(not isinstance(column, list) for column in columns):
        raise invalid
    if len({len(column) for column in columns}) > 1:
        raise invalid
    return [dict(zip(names, values)) for values in zip(*columns)]


def safe_value(field, value):
    if field in CHOICES:
        return isinstance(value, str) and value in CHOICES[field]
    if field in STRING_IDS:
        return isinstance(value, str) and len(value) < 80 and STRING_IDS[field].fullmatch(value)
    if field in NUMERIC_IDS:
        return type(value) is int and 0 < value <= 2**63 - 1
    if field in MEASUREMENTS:
        return type(value) is int and 0 <= value <= 2**31 - 1
    if field == "synthetic":
        return type(value) is bool
    if field == "_time" and isinstance(value, str) and TIMESTAMP.fullmatch(value):
        try:
            timestamp(value)
        except argparse.ArgumentTypeError:
            return False
        return True
    return False


def safe_rows(rows, *, include_synthetic=False, include_duplicates=False):
    seen = set()
    for row in rows:
        if not include_synthetic and row.get("synthetic") is True:
            continue
        clean = {field: value for field, value in row.items() if safe_value(field, value)}
        event_id = clean.get("eventId")
        if not include_duplicates and event_id is not None:
            if event_id in seen:
                continue
            seen.add(event_id)
        if clean:
            yield clean


def main(argv=None):
    args = arguments(argv)
    try:
        payload = query_payload(args, datetime.now(timezone.utc))
        rows = fetch_rows(payload, load_token())
    except QueryError as error:
        print(error, file=sys.stderr)
        return 1
    for row in safe_rows(
        rows,
        include_synthetic=args.include_synthetic,
        include_duplicates=args.include_duplicates,
    ):
        print(json.dumps(row, separators=(",", ":")))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())

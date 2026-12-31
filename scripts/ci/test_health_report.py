"""Generate test-suite health reports and enforce ratchet guardrails.

Zero-dependency Python 3 script that combines static analysis of the Dart test
tree with optional runtime metrics from ``flutter test --file-reporter json:...``.
Reporting mode exits 0 on valid input; ``--check-baseline`` enforces non-regression
ratchet guardrails against a committed JSON baseline so new test debt fails CI.
"""

from __future__ import annotations

import argparse
from collections import defaultdict
import json
from pathlib import Path, PurePosixPath
import re
import sys
from typing import Iterable
from urllib.parse import unquote


DEFAULT_MAX_LINES = 800
DEFAULT_TOP_SLOW = 10
MAX_OVERSIZED_LIST = 15
MAX_DELAYED_FILES = 10
BASELINE_SCHEMA_VERSION = 1
SHARED_TESTING_PREFIX = 'test/testing/'
GOLDEN_DIR_PREFIX = 'test/golden/'

TRACKED_TEST_DOUBLE_BASES = (
    'BaseLLM',
    'ChatStorage',
    'WebChatStorage',
    'http.BaseClient',
    'ChatSendCoordinator',
    'ChatSessionCoordinator',
    'ChatSummaryController',
    'ChatEventRepository',
    'ChatTurnRepository',
)

_WINDOWS_DRIVE_RE = re.compile(r'^[A-Za-z]:/')
_FILE_URI_RE = re.compile(r'^file://(?:localhost)?', re.IGNORECASE)
_PRIMARY_ANCHOR_RE = re.compile(r'(?:^|/)(test|integration_test)/')
_SECONDARY_ANCHOR_RE = re.compile(
    r'(?:^|/)(lib|scripts|tool|docs|packages|android|ios|web)/'
)

# Match Dart strings (raw/triple/single/double) or comments so comment stripping
# never corrupts string literals containing "//" or "/*".
_DART_TOKEN_RE = re.compile(
    r"r?'''[\s\S]*?'''"
    r'|r?"""[\s\S]*?"""'
    r"|r?'(?:\\.|[^'\\\n])*'"
    r'|r?"(?:\\.|[^"\\\n])*"'
    r'|//[^\n]*'
    r'|/\*[\s\S]*?\*/'
)

_CLASS_HEADER_RE = re.compile(
    r'\b(?:(?:abstract|base|final|interface|sealed|mixin)\s+)*'
    r'class\s+([A-Za-z_][A-Za-z0-9_]*)\b([^{;]*)\{',
    re.MULTILINE,
)

_INHERITANCE_CLAUSE_RE = re.compile(r'\b(?:extends|implements|with)\b')

_BASE_TYPE_PATTERNS = {
    base: (
        re.compile(r'(?<![A-Za-z0-9_.])(?:http\.)?BaseClient\b')
        if base == 'http.BaseClient'
        else re.compile(r'(?<![A-Za-z0-9_.])' + re.escape(base) + r'\b')
    )
    for base in TRACKED_TEST_DOUBLE_BASES
}

_FUTURE_DELAYED_RE = re.compile(r'\bFuture(?:\s*<[^>]+>)?\.delayed\b')
_ALLOW_REAL_DELAY_RE = re.compile(r'//\s*allow-real-delay\s*:\s*\S')
_GOLDEN_TAG_RE = re.compile(
    r"""@Tags\s*\(\s*\[[^\]]*['"]golden['"][^\]]*\]\s*\)""",
    re.MULTILINE,
)


def _strip_leading_dot_slashes(posix_path: str) -> str:
    cleaned = re.sub(r'/+', '/', posix_path).strip()
    while cleaned.startswith('./'):
        cleaned = cleaned[2:]
    return cleaned


def sanitize_path(raw_path: str | Path, repo_root: Path | None = None) -> str:
    """Convert any path or file URI into a portable repository-relative POSIX path.

    Never returns a machine-local absolute path, drive letter, or ``file://`` URI.
    """
    text = str(raw_path).strip()
    if not text:
        return ''
    if _FILE_URI_RE.match(text):
        text = unquote(_FILE_URI_RE.sub('', text))
        # Handle Windows file URI form like /C:/repo/test/...
        if len(text) >= 3 and text[0] == '/' and text[2] == ':':
            text = text[1:]

    normalized = text.replace('\\', '/')
    is_abs = normalized.startswith('/') or bool(_WINDOWS_DRIVE_RE.match(normalized))
    if not is_abs:
        return _strip_leading_dot_slashes(normalized)

    roots: list[Path] = []
    if repo_root is not None:
        roots.append(repo_root)
    roots.append(Path.cwd())

    # 1. Try direct relative_to against repo_root / cwd (resolved and raw).
    for root in roots:
        for candidate_root in (root, root.resolve()):
            prefix = candidate_root.as_posix().rstrip('/') + '/'
            if normalized.startswith(prefix):
                return _strip_leading_dot_slashes(normalized[len(prefix):])
        if Path(normalized).is_absolute():
            try:
                rel = Path(normalized).resolve().relative_to(root.resolve())
                return _strip_leading_dot_slashes(rel.as_posix())
            except (OSError, ValueError):
                pass

    # 2. Extract from known repository root directories (handles CI artifacts
    #    downloaded from another runner OS or workspace layout).
    primary_matches = list(_PRIMARY_ANCHOR_RE.finditer(normalized))
    if primary_matches:
        start = primary_matches[-1].start(1)
        return _strip_leading_dot_slashes(normalized[start:])

    secondary_matches = list(_SECONDARY_ANCHOR_RE.finditer(normalized))
    if secondary_matches:
        start = secondary_matches[-1].start(1)
        return _strip_leading_dot_slashes(normalized[start:])

    # 3. Last resort: strip all directory components so no machine path leaks.
    name = PurePosixPath(normalized).name
    return name or 'unknown'


def strip_dart_comments(source: str) -> str:
    """Remove Dart line and block comments while keeping string literals intact."""

    def _replace(match: re.Match[str]) -> str:
        token = match.group(0)
        if token.startswith('//'):
            return ''
        if token.startswith('/*'):
            return '\n' * token.count('\n')
        return token

    return _DART_TOKEN_RE.sub(_replace, source)


def _format_duration_ms(ms: int) -> str:
    if ms < 1000:
        return f'{ms} ms'
    seconds = ms / 1000.0
    if seconds < 60:
        return f'{seconds:.2f} s'
    minutes, rem = divmod(seconds, 60)
    return f'{int(minutes)}m {rem:05.2f}s'


def _escape_md_cell(text: str) -> str:
    return text.replace('|', '\\|').replace('\n', ' ').strip()


def parse_flutter_report(
    lines: Iterable[str],
    *,
    repo_root: Path | None = None,
    top_slow: int = DEFAULT_TOP_SLOW,
) -> dict:
    """Parse Flutter ``--file-reporter json:...`` NDJSON lines into timing stats."""
    suites: dict[int, str] = {}
    active_cases: dict[int, dict] = {}
    suite_stats: dict[str, dict] = {}
    cases: list[dict] = []

    passed = 0
    skipped = 0
    failed = 0
    hidden_failed = 0
    max_time = 0
    done_time: int | None = None
    run_success: bool | None = None

    def _ensure_suite(suite_path: str) -> dict:
        if suite_path not in suite_stats:
            suite_stats[suite_path] = {
                'suite': suite_path,
                'duration_ms': 0,
                'cases': 0,
                'passed': 0,
                'skipped': 0,
                'failed': 0,
            }
        return suite_stats[suite_path]

    for line_no, raw_line in enumerate(lines, 1):
        stripped = raw_line.strip()
        if not stripped:
            continue
        try:
            event = json.loads(stripped)
        except json.JSONDecodeError as exc:
            raise ValueError(f'Invalid JSON on line {line_no}: {exc.msg}') from exc
        if not isinstance(event, dict):
            raise ValueError(f'Expected JSON object on line {line_no}')

        event_time = event.get('time')
        if isinstance(event_time, (int, float)) and not isinstance(event_time, bool):
            time_ms = max(0, int(event_time))
            if time_ms > max_time:
                max_time = time_ms
        else:
            time_ms = None

        kind = event.get('type')
        if kind == 'suite':
            suite = event.get('suite') or {}
            suite_id = suite.get('id')
            raw_suite_path = suite.get('path') or ''
            if suite_id is not None:
                sanitized = sanitize_path(raw_suite_path, repo_root=repo_root)
                suites[suite_id] = sanitized or f'suite-{suite_id}'
                _ensure_suite(suites[suite_id])
        elif kind == 'testStart':
            test = event.get('test') or {}
            test_id = test.get('id')
            if test_id is not None:
                metadata = test.get('metadata') or {}
                active_cases[test_id] = {
                    'suite_id': test.get('suiteID'),
                    'name': str(test.get('name') or ''),
                    'start_ms': time_ms,
                    'meta_skip': bool(metadata.get('skip')),
                }
        elif kind == 'testDone':
            test_id = event.get('testID')
            case = active_cases.pop(test_id, None)
            if case is None:
                continue

            suite_id = case['suite_id']
            suite_path = suites.get(suite_id, f'suite-{suite_id}')
            result = str(event.get('result') or 'success')
            is_hidden = bool(event.get('hidden'))
            is_lifecycle = case['name'] in ('(setUpAll)', '(tearDownAll)')
            is_skipped = bool(event.get('skipped')) or case['meta_skip']

            start_ms = case['start_ms']
            if start_ms is not None and time_ms is not None:
                duration_ms = max(0, time_ms - start_ms)
            else:
                duration_ms = 0

            if is_hidden or is_lifecycle:
                if result != 'success':
                    hidden_failed += 1
                    failed += 1
                    entry = _ensure_suite(suite_path)
                    entry['failed'] += 1
                continue

            entry = _ensure_suite(suite_path)
            entry['cases'] += 1
            entry['duration_ms'] += duration_ms

            if is_skipped:
                skipped += 1
                entry['skipped'] += 1
            elif result == 'success':
                passed += 1
                entry['passed'] += 1
            else:
                failed += 1
                entry['failed'] += 1

            cases.append({
                'suite': suite_path,
                'name': case['name'],
                'duration_ms': duration_ms,
                'result': result,
                'skipped': is_skipped,
            })
        elif kind == 'done':
            if isinstance(event.get('success'), bool):
                run_success = event['success']
            if time_ms is not None:
                done_time = time_ms

    total_duration_ms = done_time if done_time is not None else max_time
    if run_success is None:
        run_success = failed == 0

    slowest_suites = sorted(
        suite_stats.values(),
        key=lambda item: (-item['duration_ms'], item['suite']),
    )[:top_slow]

    slowest_cases = sorted(
        cases,
        key=lambda item: (-item['duration_ms'], item['suite'], item['name']),
    )[:top_slow]

    return {
        'success': run_success,
        'suite_count': len(suite_stats),
        'case_count': len(cases),
        'passed': passed,
        'skipped': skipped,
        'failed': failed,
        'hidden_failed': hidden_failed,
        'total_duration_ms': total_duration_ms,
        'slowest_suites': slowest_suites,
        'slowest_cases': slowest_cases,
    }


def _count_unexempted_future_delayed(raw_text: str, stripped_code: str) -> int:
    """Count Future.delayed calls not exempted by `// allow-real-delay: <reason>`."""
    raw_lines = raw_text.splitlines()
    code_lines = stripped_code.splitlines()
    total = 0
    for idx, code_line in enumerate(code_lines):
        hits = len(_FUTURE_DELAYED_RE.findall(code_line))
        if not hits:
            continue
        raw_line = raw_lines[idx] if idx < len(raw_lines) else ''
        if _ALLOW_REAL_DELAY_RE.search(raw_line):
            continue
        prev_idx = idx - 1
        while prev_idx >= 0 and not raw_lines[prev_idx].strip():
            prev_idx -= 1
        if prev_idx >= 0 and _ALLOW_REAL_DELAY_RE.search(raw_lines[prev_idx]):
            continue
        total += hits
    return total


def scan_test_dir(
    test_dir: Path,
    *,
    max_lines: int = DEFAULT_MAX_LINES,
    repo_root: Path | None = None,
) -> dict:
    """Scan a Dart test directory for static health signals."""
    if not test_dir.exists() or not test_dir.is_dir():
        raise ValueError(f'Test directory does not exist: {sanitize_path(test_dir, repo_root=repo_root)}')

    resolved_dir = test_dir.resolve()
    effective_root = repo_root if repo_root is not None else Path.cwd()
    try:
        resolved_dir.relative_to(effective_root.resolve())
        base_root = effective_root
    except ValueError:
        base_root = resolved_dir.parent

    test_file_count = 0
    test_total_lines = 0
    support_file_count = 0
    support_total_lines = 0
    oversized_all: list[dict] = []
    oversized_files_map: dict[str, int] = {}

    double_counts: dict[str, int] = {base: 0 for base in TRACKED_TEST_DOUBLE_BASES}
    double_files: dict[str, set[str]] = {
        base: set() for base in TRACKED_TEST_DOUBLE_BASES
    }
    test_doubles_by_file: dict[str, dict[str, int]] = {}

    delayed_total = 0
    delayed_by_file: dict[str, int] = defaultdict(int)
    untagged_golden_files: list[str] = []

    for dart_file in sorted(resolved_dir.rglob('*.dart')):
        if not dart_file.is_file():
            continue
        rel_path = sanitize_path(dart_file, repo_root=base_root)
        text = dart_file.read_text(encoding='utf-8', errors='replace')
        line_count = len(text.splitlines())

        is_test_file = dart_file.name.endswith('_test.dart')
        if is_test_file:
            test_file_count += 1
            test_total_lines += line_count
            if line_count > max_lines:
                oversized_all.append({'path': rel_path, 'lines': line_count})
                oversized_files_map[rel_path] = line_count
        else:
            support_file_count += 1
            support_total_lines += line_count

        code = strip_dart_comments(text)

        if is_test_file and rel_path.startswith(GOLDEN_DIR_PREFIX):
            if not _GOLDEN_TAG_RE.search(code):
                untagged_golden_files.append(rel_path)

        is_shared_testing = rel_path.startswith(SHARED_TESTING_PREFIX)
        if not is_shared_testing:
            file_double_counts: dict[str, int] = {}
            for match in _CLASS_HEADER_RE.finditer(code):
                header = match.group(2)
                if not _INHERITANCE_CLAUSE_RE.search(header):
                    continue
                for base, pattern in _BASE_TYPE_PATTERNS.items():
                    if pattern.search(header):
                        double_counts[base] += 1
                        double_files[base].add(rel_path)
                        file_double_counts[base] = file_double_counts.get(base, 0) + 1
            if file_double_counts:
                test_doubles_by_file[rel_path] = dict(sorted(file_double_counts.items()))

        delayed_hits = _count_unexempted_future_delayed(text, code)
        if delayed_hits:
            delayed_total += delayed_hits
            delayed_by_file[rel_path] += delayed_hits

    oversized_all.sort(key=lambda item: (-item['lines'], item['path']))

    duplicate_test_doubles = {
        base: {
            'count': double_counts[base],
            'files': len(double_files[base]),
        }
        for base in TRACKED_TEST_DOUBLE_BASES
    }

    delayed_top_files = [
        {'path': path, 'count': count}
        for path, count in sorted(
            delayed_by_file.items(),
            key=lambda item: (-item[1], item[0]),
        )[:MAX_DELAYED_FILES]
    ]

    return {
        'test_dir': sanitize_path(resolved_dir, repo_root=base_root),
        'max_lines_threshold': max_lines,
        'test_file_count': test_file_count,
        'test_total_lines': test_total_lines,
        'support_file_count': support_file_count,
        'support_total_lines': support_total_lines,
        'oversized_total_count': len(oversized_all),
        'oversized_files': oversized_all[:MAX_OVERSIZED_LIST],
        'oversized_files_map': dict(sorted(oversized_files_map.items())),
        'duplicate_test_doubles': duplicate_test_doubles,
        'test_doubles_by_file': dict(sorted(test_doubles_by_file.items())),
        'future_delayed': {
            'total_occurrences': delayed_total,
            'file_count': len(delayed_by_file),
            'top_files': delayed_top_files,
        },
        'future_delayed_by_file': dict(sorted(delayed_by_file.items())),
        'untagged_golden_files': sorted(untagged_golden_files),
    }


def build_baseline(static_stats: dict) -> dict:
    """Build a deterministic ratchet baseline payload from static health stats."""
    return {
        'schema_version': BASELINE_SCHEMA_VERSION,
        'max_lines': static_stats['max_lines_threshold'],
        'oversized_files': dict(sorted(static_stats['oversized_files_map'].items())),
        'test_doubles': {
            path: dict(sorted(counts.items()))
            for path, counts in sorted(static_stats['test_doubles_by_file'].items())
        },
        'future_delayed': dict(sorted(static_stats['future_delayed_by_file'].items())),
    }


def load_baseline(path: Path) -> dict:
    """Load and validate a committed test-health ratchet baseline JSON file."""
    data = json.loads(path.read_text(encoding='utf-8'))
    if not isinstance(data, dict):
        raise ValueError(f'Baseline must be a JSON object: {path}')
    if data.get('schema_version') != BASELINE_SCHEMA_VERSION:
        raise ValueError(
            f'Unsupported baseline schema_version: {data.get("schema_version")!r}'
        )
    max_lines = data.get('max_lines')
    if not isinstance(max_lines, int) or max_lines < 1:
        raise ValueError(f'Invalid baseline max_lines: {max_lines!r}')
    for key in ('oversized_files', 'test_doubles', 'future_delayed'):
        if not isinstance(data.get(key), dict):
            raise ValueError(f'Baseline missing mapping "{key}"')
    return data


def check_baseline(static_stats: dict, baseline: dict) -> tuple[list[str], int]:
    """Check static test-suite health against a ratchet baseline.

    Returns ``(violations, ratchet_opportunities)``. Any non-empty violations
    list indicates a guardrail regression (new debt or grown legacy debt).
    """
    violations: list[str] = []
    ratchet_opportunities = 0

    max_lines = baseline['max_lines']
    allowed_oversized: dict[str, int] = baseline['oversized_files']
    current_oversized: dict[str, int] = static_stats['oversized_files_map']

    for path, lines in sorted(current_oversized.items()):
        if path not in allowed_oversized:
            violations.append(
                f'[oversized] {path}: {lines} lines exceeds limit {max_lines}. '
                'Split by domain per docs/testing/README.md.'
            )
        elif lines > allowed_oversized[path]:
            violations.append(
                f'[oversized] {path}: grew to {lines} lines '
                f'(baseline {allowed_oversized[path]}). Split instead of growing legacy file.'
            )

    for path, allowed_lines in allowed_oversized.items():
        current_lines = current_oversized.get(path)
        if current_lines is None or current_lines < allowed_lines:
            ratchet_opportunities += 1

    allowed_doubles: dict[str, dict[str, int]] = baseline['test_doubles']
    current_doubles: dict[str, dict[str, int]] = static_stats['test_doubles_by_file']

    for path, base_counts in sorted(current_doubles.items()):
        allowed_for_file = allowed_doubles.get(path, {})
        for base, count in sorted(base_counts.items()):
            allowed = allowed_for_file.get(base, 0)
            if count > allowed:
                violations.append(
                    f'[test-double] {path}: {count} {base} subclass(es) '
                    f'(baseline {allowed}). Reuse shared fakes in test/testing/testing.dart.'
                )

    for path, allowed_for_file in allowed_doubles.items():
        current_for_file = current_doubles.get(path, {})
        for base, allowed in allowed_for_file.items():
            if current_for_file.get(base, 0) < allowed:
                ratchet_opportunities += 1

    allowed_delayed: dict[str, int] = baseline['future_delayed']
    current_delayed: dict[str, int] = static_stats['future_delayed_by_file']

    for path, count in sorted(current_delayed.items()):
        allowed = allowed_delayed.get(path, 0)
        if count > allowed:
            violations.append(
                f'[future-delayed] {path}: {count} unexempted Future.delayed call(s) '
                f'(baseline {allowed}). Use Completer/pumpEventQueue/listeners, '
                'or annotate genuine timer tests with // allow-real-delay: <reason>.'
            )

    for path, allowed in allowed_delayed.items():
        if current_delayed.get(path, 0) < allowed:
            ratchet_opportunities += 1

    for path in static_stats.get('untagged_golden_files', []):
        violations.append(
            f"[golden-tag] {path}: missing @Tags(['golden']). "
            'Tag golden tests so Linux verify-dart and macOS verify-ios stay aligned.'
        )

    return violations, ratchet_opportunities


def format_markdown(payload: dict) -> str:
    """Format combined static and optional runtime health report as Markdown."""
    static = payload['static']
    runtime = payload.get('runtime')
    max_lines = static['max_lines_threshold']
    total_doubles = sum(
        entry['count'] for entry in static['duplicate_test_doubles'].values()
    )

    lines: list[str] = [
        '## Test Health Report',
        '',
        '### Static Suite Health',
        '',
        '| Metric | Value |',
        '| --- | ---: |',
        f"| Test directory | `{static['test_dir']}` |",
        f"| Test files (`*_test.dart`) | {static['test_file_count']} |",
        f"| Test lines (`*_test.dart`) | {static['test_total_lines']} |",
        f"| Support Dart files | {static['support_file_count']} |",
        f"| Oversized test files (> {max_lines} lines) | {static['oversized_total_count']} |",
        f'| Tracked test-double subclasses | {total_doubles} |',
        (
            f"| `Future.delayed` occurrences (flakiness signal) | "
            f"{static['future_delayed']['total_occurrences']} "
            f"({static['future_delayed']['file_count']} files) |"
        ),
    ]

    if runtime is not None:
        status = 'passed' if runtime['success'] else 'failed'
        lines.extend([
            '',
            '### Runtime Execution Summary',
            '',
            '| Metric | Value |',
            '| --- | ---: |',
            f'| Run status | `{status}` |',
            f"| Suites | {runtime['suite_count']} |",
            f"| Test cases | {runtime['case_count']} |",
            f"| Passed | {runtime['passed']} |",
            f"| Skipped | {runtime['skipped']} |",
            f"| Failed | {runtime['failed']} |",
            f"| Total duration | {_format_duration_ms(runtime['total_duration_ms'])} |",
        ])

        if runtime['slowest_suites']:
            lines.extend([
                '',
                f"#### Top {len(runtime['slowest_suites'])} Slowest Suites",
                '',
                '| Suite | Cases | Duration |',
                '| --- | ---: | ---: |',
            ])
            for suite in runtime['slowest_suites']:
                lines.append(
                    f"| `{_escape_md_cell(suite['suite'])}` | "
                    f"{suite['cases']} | "
                    f"{_format_duration_ms(suite['duration_ms'])} |"
                )

        if runtime['slowest_cases']:
            lines.extend([
                '',
                f"#### Top {len(runtime['slowest_cases'])} Slowest Test Cases",
                '',
                '| Test Case | Suite | Duration |',
                '| --- | --- | ---: |',
            ])
            for case in runtime['slowest_cases']:
                lines.append(
                    f"| {_escape_md_cell(case['name'])} | "
                    f"`{_escape_md_cell(case['suite'])}` | "
                    f"{_format_duration_ms(case['duration_ms'])} |"
                )

    lines.extend([
        '',
        f"### Oversized Test Files (> {max_lines} lines, Top {MAX_OVERSIZED_LIST})",
        '',
    ])
    if static['oversized_files']:
        lines.extend([
            '| File | Lines |',
            '| --- | ---: |',
        ])
        for entry in static['oversized_files']:
            lines.append(f"| `{_escape_md_cell(entry['path'])}` | {entry['lines']} |")
    else:
        lines.append(f'None (all test files are <= {max_lines} lines).')

    lines.extend([
        '',
        '### Tracked Test-Double Subclasses',
        '',
        '| Base Type | Subclasses | Files |',
        '| --- | ---: | ---: |',
    ])
    sorted_doubles = sorted(
        static['duplicate_test_doubles'].items(),
        key=lambda item: (-item[1]['count'], item[0]),
    )
    for base, stats in sorted_doubles:
        lines.append(f"| `{base}` | {stats['count']} | {stats['files']} |")

    if static['future_delayed']['top_files']:
        lines.extend([
            '',
            '### `Future.delayed` Hotspots',
            '',
            '| File | Occurrences |',
            '| --- | ---: |',
        ])
        for entry in static['future_delayed']['top_files']:
            lines.append(
                f"| `{_escape_md_cell(entry['path'])}` | {entry['count']} |"
            )

    return '\n'.join(lines) + '\n'


def write_markdown_output(path: Path, markdown: str) -> None:
    """Append Markdown cleanly so ``--markdown-out "$GITHUB_STEP_SUMMARY"`` works."""
    path.parent.mkdir(parents=True, exist_ok=True)
    prefix = ''
    if path.exists() and path.stat().st_size > 0:
        existing = path.read_bytes()
        if existing.endswith(b'\n\n'):
            prefix = ''
        elif existing.endswith(b'\n'):
            prefix = '\n'
        else:
            prefix = '\n\n'
    with path.open('a', encoding='utf-8') as stream:
        stream.write(prefix + markdown)


def build_report(
    *,
    test_dir: Path,
    report_path: Path | None = None,
    max_lines: int = DEFAULT_MAX_LINES,
    top_slow: int = DEFAULT_TOP_SLOW,
    repo_root: Path | None = None,
) -> dict:
    """Build the full observability payload from static scan and optional NDJSON."""
    static_stats = scan_test_dir(
        test_dir,
        max_lines=max_lines,
        repo_root=repo_root,
    )
    runtime_stats = None
    if report_path is not None:
        if not report_path.exists() or not report_path.is_file():
            raise ValueError(
                f'Report file does not exist: '
                f'{sanitize_path(report_path, repo_root=repo_root)}'
            )
        with report_path.open(encoding='utf-8') as stream:
            runtime_stats = parse_flutter_report(
                stream,
                repo_root=repo_root,
                top_slow=top_slow,
            )
    return {
        'static': static_stats,
        'runtime': runtime_stats,
    }


def _build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        description='Generate Flutter test-suite health and timing report.',
    )
    parser.add_argument(
        'report',
        nargs='?',
        type=Path,
        default=None,
        help='Optional path to flutter test --file-reporter json NDJSON output.',
    )
    parser.add_argument(
        '--report',
        dest='report_flag',
        type=Path,
        default=None,
        help='Optional path to flutter test --file-reporter json NDJSON output.',
    )
    parser.add_argument(
        '--test-dir',
        type=Path,
        default=Path('test'),
        help='Dart test directory to scan (default: test).',
    )
    parser.add_argument(
        '--max-lines',
        type=int,
        default=DEFAULT_MAX_LINES,
        help=f'Oversized file threshold in lines (default: {DEFAULT_MAX_LINES}).',
    )
    parser.add_argument(
        '--top-slow',
        type=int,
        default=DEFAULT_TOP_SLOW,
        help=f'Number of slowest suites/cases to list (default: {DEFAULT_TOP_SLOW}).',
    )
    parser.add_argument(
        '--markdown-out',
        type=Path,
        default=None,
        help='Optional file path to append/write Markdown summary.',
    )
    parser.add_argument(
        '--json-out',
        type=Path,
        default=None,
        help='Optional file path to write structured JSON report.',
    )
    parser.add_argument(
        '--check-baseline',
        type=Path,
        default=None,
        help='Enforce ratchet guardrails against the given JSON baseline file.',
    )
    parser.add_argument(
        '--update-baseline',
        type=Path,
        default=None,
        help='Write an updated ratchet baseline JSON file from the current test tree.',
    )
    return parser


def main(argv: list[str] | None = None) -> int:
    parser = _build_parser()
    args = parser.parse_args(argv)

    if args.report is not None and args.report_flag is not None:
        if args.report != args.report_flag:
            parser.error('Pass either positional report or --report, not two different paths.')
        report_path = args.report
    else:
        report_path = args.report or args.report_flag

    if args.check_baseline is not None and args.update_baseline is not None:
        parser.error('Pass either --check-baseline or --update-baseline, not both.')
    if args.max_lines < 1:
        parser.error('--max-lines must be >= 1')
    if args.top_slow < 1:
        parser.error('--top-slow must be >= 1')

    try:
        effective_max_lines = args.max_lines
        baseline_data: dict | None = None
        if args.check_baseline is not None:
            baseline_data = load_baseline(args.check_baseline)
            effective_max_lines = baseline_data['max_lines']

        payload = build_report(
            test_dir=args.test_dir,
            report_path=report_path,
            max_lines=effective_max_lines,
            top_slow=args.top_slow,
        )

        if args.update_baseline is not None:
            baseline = build_baseline(payload['static'])
            args.update_baseline.parent.mkdir(parents=True, exist_ok=True)
            args.update_baseline.write_text(
                json.dumps(baseline, indent=2, ensure_ascii=False) + '\n',
                encoding='utf-8',
            )
            sys.stdout.write(
                f'Updated test health baseline: {sanitize_path(args.update_baseline)} '
                f'(oversized={len(baseline["oversized_files"])}, '
                f'test_double_files={len(baseline["test_doubles"])}, '
                f'future_delayed_files={len(baseline["future_delayed"])})\n'
            )
            return 0

        if baseline_data is not None:
            violations, opportunities = check_baseline(payload['static'], baseline_data)
            if violations:
                sys.stderr.write(
                    f'Test health guardrail failed with {len(violations)} violation(s):\n'
                )
                for item in violations:
                    sys.stderr.write(f'  - {item}\n')
                return 1
            msg = (
                'Test health guardrail passed '
                f'(oversized={payload["static"]["oversized_total_count"]}, '
                f'future_delayed={payload["static"]["future_delayed"]["total_occurrences"]})'
            )
            if opportunities:
                msg += (
                    f'; {opportunities} baseline entry/entries can be tightened via '
                    '--update-baseline'
                )
            sys.stdout.write(msg + '\n')
            return 0

        markdown = format_markdown(payload)
        if args.markdown_out is not None:
            write_markdown_output(args.markdown_out, markdown)
        if args.json_out is not None:
            args.json_out.parent.mkdir(parents=True, exist_ok=True)
            args.json_out.write_text(
                json.dumps(payload, indent=2, ensure_ascii=False) + '\n',
                encoding='utf-8',
            )
    except (OSError, ValueError) as exc:
        sys.exit(f'Test health report failed: {exc}')

    sys.stdout.write(markdown)
    return 0


if __name__ == '__main__':
    raise SystemExit(main())

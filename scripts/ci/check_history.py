"""Check the historical fault inventory against the JSON events from Flutter."""

import argparse
from collections import defaultdict
import json
from pathlib import Path
import re
import sys


# The snapshot at 513f713 is a floor. Deleting examples must not improve the ratio.
BASELINE = {'app': 22, 'chat': 57, 'runtime': 83, 'visuals': 47}
CHECKS = {'analyze', 'android', 'paths', 'lockfile'}
MIN_PERCENT = 90


def completed_tests(lines):
    """Collect successful, non-skipped test cases, ignoring hidden suite loaders."""
    suites = {}
    cases = {}
    passed = defaultdict(set)
    done = False
    for line in lines:
        event = json.loads(line)
        kind = event['type']
        if done:
            raise ValueError('Unexpected records after test run completion')
        if kind == 'suite':
            suite = event['suite']
            suites[suite['id']] = Path(suite['path']).resolve().relative_to(
                Path.cwd().resolve()).as_posix()
        elif kind == 'testStart':
            case = event['test']
            cases[case['id']] = case
        elif kind == 'testDone':
            case = cases.pop(event['testID'])
            if event['result'] != 'success':
                raise ValueError(f"Unsuccessful test: {case['name']}")
            if (not event.get('hidden')
                    and not event.get('skipped') and not case.get('metadata', {}).get('skip')
                    and case['name'] not in ('(setUpAll)', '(tearDownAll)')):
                passed[suites[case['suiteID']]].add(case['name'])
        elif kind == 'done':
            if event['success'] is not True or cases:
                raise ValueError('Unsuccessful or incomplete Flutter test run')
            done = True
    if not done or cases or not passed:
        raise ValueError('Missing, incomplete or failing Flutter test report')
    return passed


def check_prerequisites(results):
    """Require successful job steps before counting non-test protections."""
    expected = {f'{step}=success' for step in CHECKS}
    if set(results) != expected or len(results) != len(expected):
        raise ValueError(f'Expected successful checks: {", ".join(sorted(CHECKS))}')


def audit(directory, passed, baseline=BASELINE):
    """Return covered and total root causes. Stale mappings always fail."""
    seen = set()
    gaps = 0
    errors = []
    for name, minimum in baseline.items():
        path = directory / f'{name}.tsv'
        lines = path.read_text(encoding='utf8').splitlines()
        if len(lines) < minimum:
            raise ValueError(f'{path}: expected at least {minimum} historical faults')
        for number, line in enumerate(lines, 1):
            fields = line.split('\t')
            where = f'{path}:{number}'
            if len(fields) != 5 or not all(v.strip() for v in fields):
                raise ValueError(f'{where}: expected five nonempty TSV fields')
            revisions, defect, target, title, _ = fields
            if not re.fullmatch(r'[a-f0-9]{7,40}(,[a-f0-9]{7,40})*', revisions):
                raise ValueError(f'{where}: invalid revision list')
            if defect in seen:
                raise ValueError(f'{where}: duplicate defect {defect}')
            seen.add(defect)
            if target == '-' and title == '-':
                gaps += 1
            elif target in {'@' + step for step in CHECKS} and title == '-':
                continue
            elif (not target.startswith('test/') or not target.endswith('_test.dart')
                  or title == '-' or title not in passed.get(target, ())):
                errors.append(f'{where}: no passing test for {target} / {title}')
    if errors:
        raise ValueError('\n'.join(errors))
    total = len(seen)
    if not total or (total - gaps) * 100 < MIN_PERCENT * total:
        raise ValueError(f'Only {total - gaps}/{total} mapped, need {MIN_PERCENT}%')
    return total - gaps, total


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('report', type=Path)
    parser.add_argument('--checks', nargs='+', required=True, metavar='STEP=OUTCOME')
    args = parser.parse_args()
    try:
        check_prerequisites(args.checks)
        with args.report.open(encoding='utf8') as stream:
            passed = completed_tests(stream)
        directory = Path('docs/ci/history')
        covered, total = audit(directory, passed)
    except (KeyError, OSError, ValueError) as error:
        sys.exit(f'Regression audit failed: {error}')
    print(f'Historical faults with a CI check: {covered}/{total} ({covered / total:.1%})')


if __name__ == '__main__':
    main()

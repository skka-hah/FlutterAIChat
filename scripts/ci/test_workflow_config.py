"""Validate GitHub Actions workflow structure, security pinning, and CI contracts."""

import json
from pathlib import Path
import re
import shutil
import subprocess
import sys
import unittest

HERE = Path(__file__).resolve().parent
if str(HERE) not in sys.path:
    sys.path.insert(0, str(HERE))

import check_history

try:
    import yaml  # type: ignore
except ModuleNotFoundError:  # pragma: no cover - fallback uses Ruby stdlib Psych
    yaml = None


ROOT = Path(__file__).resolve().parents[2]
REGRESSION_WORKFLOW = ROOT / '.github/workflows/regression.yml'
NIGHTLY_WORKFLOW = ROOT / '.github/workflows/nightly-deep-checks.yml'
ANDROID_TARGETS = ROOT / 'scripts/android_targets.json'
SHA_PIN_PATTERN = re.compile(r'^[A-Za-z0-9_.-]+/[A-Za-z0-9_./-]+@[0-9a-f]{40}$')
INTEGRATION_TEST_PATTERN = re.compile(r'integration_test/[A-Za-z0-9_./-]+_test\.dart')


def load_yaml(path):
    """Parse a workflow YAML file via PyYAML or Ruby's stdlib Psych parser."""
    text = path.read_text(encoding='utf-8')
    if yaml is not None:
        data = yaml.safe_load(text)
    else:
        ruby = shutil.which('ruby')
        if not ruby:
            raise RuntimeError('Either PyYAML or ruby is required to parse workflow YAML')
        output = subprocess.check_output(
            [ruby, '-ryaml', '-rjson', '-e',
             'puts JSON.generate(YAML.safe_load(File.read(ARGV[0]), aliases: true))',
             str(path)],
            text=True,
        )
        data = json.loads(output)
    if not isinstance(data, dict):
        raise ValueError(f'{path.relative_to(ROOT)} must parse as a YAML mapping')
    # Normalize YAML 1.1 unquoted `on:` if parsed as boolean true.
    if True in data and 'on' not in data:
        data['on'] = data.pop(True)
    if 'true' in data and 'on' not in data:
        data['on'] = data.pop('true')
    return data


def iter_uses(workflow):
    """Yield (job_id, step_label, uses_value) for every step using an action."""
    for job_id, job in workflow.get('jobs', {}).items():
        if not isinstance(job, dict):
            continue
        for index, step in enumerate(job.get('steps', []) or []):
            if isinstance(step, dict) and 'uses' in step:
                label = step.get('name') or step.get('id') or f'step[{index}]'
                yield job_id, label, step['uses']


def as_list(value):
    if value is None:
        return []
    return list(value) if isinstance(value, list) else [value]


class WorkflowConfigTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.regression = load_yaml(REGRESSION_WORKFLOW)
        cls.nightly = load_yaml(NIGHTLY_WORKFLOW)
        cls.android_targets = json.loads(ANDROID_TARGETS.read_text(encoding='utf-8'))

    def test_workflows_parse_with_required_top_level_fields_and_permissions(self):
        for label, workflow in [('regression.yml', self.regression),
                                ('nightly-deep-checks.yml', self.nightly)]:
            with self.subTest(workflow=label):
                self.assertIn('name', workflow)
                self.assertIn('on', workflow)
                self.assertEqual(workflow.get('permissions'), {'contents': 'read'})
                self.assertIsInstance(workflow.get('jobs'), dict)
                self.assertTrue(workflow['jobs'])

    def test_all_third_party_actions_are_pinned_to_40_char_commit_shas(self):
        for label, workflow in [('regression.yml', self.regression),
                                ('nightly-deep-checks.yml', self.nightly)]:
            uses_entries = list(iter_uses(workflow))
            self.assertTrue(uses_entries, f'{label} has no action steps')
            for job_id, step_label, uses_value in uses_entries:
                with self.subTest(workflow=label, job=job_id, step=step_label):
                    if uses_value.startswith('./'):
                        continue
                    self.assertRegex(
                        uses_value,
                        SHA_PIN_PATTERN,
                        f'Action {uses_value!r} in {label} ({job_id}/{step_label}) '
                        'must be pinned to a 40-char commit SHA',
                    )

    def test_regression_required_jobs_dependencies_and_permissions(self):
        jobs = self.regression['jobs']
        expected_jobs = {
            'detect-scope',
            'verify-dart',
            'verify-android',
            'verify-ios',
            'verify-web',
            'verify-history',
            'deliver-preview',
            'release',
        }
        self.assertTrue(expected_jobs.issubset(jobs.keys()),
                        f'Missing regression jobs: {sorted(expected_jobs - set(jobs.keys()))}')

        scope = jobs['detect-scope']
        self.assertIn('full_android', scope.get('outputs', {}))
        self.assertIn('run_ios', scope.get('outputs', {}))

        self.assertIn('detect-scope', as_list(jobs['verify-android'].get('needs')))
        self.assertIn('detect-scope', as_list(jobs['verify-ios'].get('needs')))
        self.assertEqual(jobs['verify-ios'].get('runs-on'), 'macos-15')
        self.assertIn("needs.detect-scope.outputs.run_ios == 'true'",
                      str(jobs['verify-ios'].get('if', '')))

        self.assertEqual(set(as_list(jobs['verify-history'].get('needs'))),
                         {'verify-dart', 'verify-android'})

        for delivery_job in ('deliver-preview', 'release'):
            self.assertTrue(
                {'verify-dart', 'verify-android', 'verify-web', 'verify-history'}.issubset(
                    set(as_list(jobs[delivery_job].get('needs')))
                ),
                f'{delivery_job} must depend on core verification jobs',
            )
        self.assertEqual(jobs['release'].get('environment'), 'android-release')
        self.assertEqual(jobs['release'].get('permissions'),
                         {'actions': 'read', 'contents': 'write'})

    def test_regression_verify_dart_excludes_live_and_golden_and_reports_health(self):
        steps = self.regression['jobs']['verify-dart']['steps']
        test_runs = [step['run'] for step in steps
                     if isinstance(step, dict) and 'flutter test' in str(step.get('run', ''))]
        self.assertEqual(len(test_runs), 1)
        cmd = test_runs[0]
        self.assertIn('--file-reporter json:build/ci/tests.json', cmd)
        match = re.search(r'--exclude-tags\s+(\S+)', cmd)
        self.assertIsNotNone(match, 'verify-dart must specify --exclude-tags')
        excluded_tags = set(match.group(1).split(','))
        self.assertTrue({'live-headless-agent', 'golden'}.issubset(excluded_tags),
                        f'Expected live-headless-agent and golden in excluded tags, got {excluded_tags}')

        baseline_steps = [
            step for step in steps
            if isinstance(step, dict)
            and '--check-baseline scripts/ci/test_health_baseline.json'
            in str(step.get('run', ''))
        ]
        self.assertEqual(
            len(baseline_steps),
            1,
            'verify-dart must enforce the test health ratchet baseline once in L0 checks',
        )
        baseline_path = ROOT / 'scripts/ci/test_health_baseline.json'
        self.assertTrue(baseline_path.is_file(), 'test_health_baseline.json must exist')
        baseline_data = json.loads(baseline_path.read_text(encoding='utf-8'))
        self.assertEqual(baseline_data.get('schema_version'), 1)

        summary_steps = [
            step for step in steps
            if isinstance(step, dict)
            and 'scripts/ci/test_health_report.py' in str(step.get('run', ''))
            and '--markdown-out "$GITHUB_STEP_SUMMARY"' in str(step.get('run', ''))
        ]
        self.assertEqual(len(summary_steps), 1)

    def test_regression_verify_android_always_runs_standard_debug_and_gates_heavy_steps(self):
        job = self.regression['jobs']['verify-android']
        self.assertEqual(job.get('outputs', {}).get('android'), '${{ steps.android.outcome }}')
        steps = job['steps']
        android_step = next(
            (s for s in steps if isinstance(s, dict) and s.get('id') == 'android'),
            None,
        )
        self.assertIsNotNone(android_step, 'verify-android must keep id: android step')
        self.assertNotIn('if', android_step,
                         'Standard Debug step (id: android) must run unconditionally for verify-history')

        gated_names = {
            'Compile and inspect Labs without a payload in the same checkout',
            'Reject wrong entry points and Labs delivery tasks',
            'Reject incomplete and corrupt Labs payloads',
            'Inspect Standard store bundle and delivery APK after Labs',
        }
        found_gated = {}
        for step in steps:
            if isinstance(step, dict) and step.get('name') in gated_names:
                found_gated[step['name']] = str(step.get('if', ''))
        self.assertEqual(set(found_gated.keys()), gated_names)
        for name, condition in found_gated.items():
            with self.subTest(step=name):
                self.assertIn("needs.detect-scope.outputs.full_android == 'true'", condition)

    def test_regression_verify_ios_runs_golden_release_audit_and_runner_tests(self):
        steps = self.regression['jobs']['verify-ios']['steps']
        combined = '\n'.join(str(s.get('run', '')) for s in steps if isinstance(s, dict))
        self.assertIn('flutter test --no-pub --tags golden test/golden', combined)
        self.assertIn('bash scripts/build_ios_release.sh', combined)
        self.assertIn('xcodebuild test', combined)
        self.assertIn('-only-testing:RunnerTests', combined)
        self.assertIn('xcrun', combined)
        self.assertIn('simctl', combined)

    def test_regression_verify_history_passes_all_required_checks(self):
        steps = self.regression['jobs']['verify-history']['steps']
        history_runs = [s['run'] for s in steps
                        if isinstance(s, dict) and 'check_history.py' in str(s.get('run', ''))]
        self.assertEqual(len(history_runs), 1)
        cmd = history_runs[0]
        self.assertIn('build/ci/tests.json', cmd)
        passed_checks = set(re.findall(r'\b([a-z]+)=\$\{\{\s*needs\.[^}]+\s*\}\}', cmd))
        self.assertEqual(passed_checks, check_history.CHECKS)

    def test_nightly_triggers_jobs_and_secret_handling(self):
        triggers = self.nightly['on']
        self.assertIn('schedule', triggers)
        self.assertTrue(any('cron' in entry for entry in triggers['schedule']))
        inputs = triggers.get('workflow_dispatch', {}).get('inputs', {})
        for expected_input in ('run_android_e2e', 'run_ios_e2e', 'run_live_contracts'):
            self.assertIn(expected_input, inputs)

        jobs = self.nightly['jobs']
        for expected_job in ('android-integration-smoke', 'ios-integration-smoke', 'live-llm-contracts'):
            self.assertIn(expected_job, jobs)

        live_steps = jobs['live-llm-contracts']['steps']
        live_text = '\n'.join(str(s.get('run', '')) for s in live_steps if isinstance(s, dict))
        self.assertIn('LIVE_LLM_LOCAL_DEFAULTS_JSON', live_text)
        self.assertIn('mktemp', live_text)
        self.assertIn('chmod 600', live_text)
        self.assertIn('trap', live_text)
        self.assertIn('LIVE_LLM_LOCAL_DEFAULTS_PATH', live_text)
        self.assertIn('scripts/run_live_llm_contract_tests.sh', live_text)

    def test_nightly_referenced_integration_tests_exist_and_are_registered(self):
        raw_nightly = NIGHTLY_WORKFLOW.read_text(encoding='utf-8')
        referenced = sorted(set(INTEGRATION_TEST_PATTERN.findall(raw_nightly)))
        self.assertTrue(referenced, 'nightly-deep-checks.yml must reference integration_test/*.dart targets')
        registered_standard = set(self.android_targets['standard']['tests'])
        for target in referenced:
            with self.subTest(target=target):
                self.assertTrue((ROOT / target).is_file(), f'Missing integration test file: {target}')
                self.assertIn(target, registered_standard,
                              f'{target} must be registered in scripts/android_targets.json under standard.tests')

    def test_workflow_shell_blocks_pass_bash_syntax_check(self):
        bash = shutil.which('bash')
        self.assertIsNotNone(bash, 'bash is required to syntax-check workflow run blocks')
        expr = re.compile(r'\$\{\{.*?\}\}', re.DOTALL)
        for label, workflow in [('regression.yml', self.regression),
                                ('nightly-deep-checks.yml', self.nightly)]:
            for job_id, job in workflow['jobs'].items():
                for index, step in enumerate(job.get('steps', []) or []):
                    if not isinstance(step, dict):
                        continue
                    scripts = []
                    if 'run' in step:
                        scripts.append(('run', str(step['run'])))
                    if isinstance(step.get('with'), dict) and 'script' in step['with']:
                        scripts.append(('script', str(step['with']['script'])))
                    for kind, body in scripts:
                        with self.subTest(workflow=label, job=job_id, step=index, kind=kind):
                            sanitized = expr.sub('PLACEHOLDER', body)
                            result = subprocess.run(
                                [bash, '-n'],
                                input=sanitized,
                                text=True,
                                capture_output=True,
                            )
                            self.assertEqual(result.returncode, 0, result.stderr)


if __name__ == '__main__':
    unittest.main()

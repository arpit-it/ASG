# SPDX-License-Identifier: MPL-2.0
# Copyright 2026 Arpit Sinha
import unittest
import itertools
import os
from pathlib import Path
import subprocess
from unittest.mock import Mock
import ci_scope as scope


class ScopeTests(unittest.TestCase):
    def test_only_exact_modified_history_paths_take_fast_path(self):
        for path in scope.SAFE_HISTORY:
            self.assertTrue(scope.history_only(b'M\0' + path.encode() + b'\0'))
        self.assertTrue(scope.history_only(b''.join(b'M\0' + p.encode() + b'\0' for p in scope.SAFE_HISTORY)))

    def test_source_workflow_unknown_add_delete_rename_and_malformed_are_full(self):
        for raw in [b'', b'M\0', b'M\0README.md\0', b'A\0asg/docs/REQUIREMENTS.md\0',
                    b'D\0asg/docs/history/PROGRESS.md\0', b'R100\0old\0new\0',
                    b'M\0asg/lib/main.dart\0', b'M\0.github/workflows/ci.yml\0',
                    b'M\0asg/docs/development/acceptance_inventory.json\0',
                    b'M\0asg/docs/history/../history/PROGRESS.md\0', b'M\0\xff\0']:
            with self.subTest(raw=raw): self.assertFalse(scope.history_only(raw))

    def test_mixed_history_and_code_requires_full(self):
        self.assertFalse(scope.history_only(b'M\0asg/docs/REQUIREMENTS.md\0M\0asg/test/a_test.dart\0'))

    def test_manual_unknown_missing_base_never_invokes_diff(self):
        run = Mock()
        for event, data in [('workflow_dispatch', {}), ('push', {}), ('pull_request', {}),
                            ('pull_request', {'pull_request': {'base': {'sha': '--option'}}})]:
            self.assertTrue(scope.requires_full(event, data, run=run))
        run.assert_not_called()

    def test_exact_base_argv_and_diff_failure_are_conservative(self):
        event = {'pull_request': {'base': {'sha': 'a' * 40}}}
        run = Mock(return_value=Mock(returncode=0, stdout=b'M\0asg/docs/REQUIREMENTS.md\0'))
        self.assertFalse(scope.requires_full('pull_request', event, run=run))
        run.assert_called_once_with(['git', 'diff', '--no-renames', '--name-status', '-z', 'a' * 40, 'HEAD'], capture_output=True, check=False)
        run.return_value.returncode = 128
        self.assertTrue(scope.requires_full('pull_request', event, run=run))


class GateTests(unittest.TestCase):
    @staticmethod
    def guard(name):
        workflow = (Path(__file__).resolve().parents[1] / 'workflows/ci.yml').read_text()
        after = workflow.split('name: ' + name + '\n', 1)[1]
        body = after.split('        run: |\n', 1)[1]
        lines = []
        for line in body.splitlines():
            if not line.startswith('          '): break
            lines.append(line[10:])
        return '\n'.join(lines)

    def test_real_flutter_guard_rejects_failures_and_unexpected_skips(self):
        guard = self.guard('Require every Flutter check')
        states = ['success', 'failure', 'cancelled', 'skipped']
        for event, validation, status, full, unit, checks, focused in itertools.product(
                ['pull_request', 'workflow_dispatch', 'unknown'], ['', 'full', 'focused', 'invalid'], states,
                ['true', 'false', 'invalid'], states, states, states):
            env = {**os.environ, 'EVENT_NAME': event, 'SCOPE_RESULT': status,
                   'FULL': full, 'UNIT_RESULT': unit, 'CHECK_RESULT': checks,
                   'PR_RESULT': focused, 'VALIDATION': validation}
            result = subprocess.run(['/bin/sh', '-c', guard], env=env, capture_output=True)
            expected = status == 'success' and (
                (event == 'pull_request' and full == 'true' and focused == 'success'
                 and unit == checks == 'skipped') or
                (event == 'workflow_dispatch' and validation == 'full' and full == 'true' and focused == 'skipped'
                 and unit == checks == 'success') or
                (event == 'pull_request' and full == 'false' and
                 focused == unit == checks == 'skipped') or
                (event == 'workflow_dispatch' and validation == 'focused' and full == 'true'
                 and focused == 'success' and unit == checks == 'skipped'))
            self.assertEqual(result.returncode == 0, expected,
                             (event, validation, status, full, unit, checks, focused))

    def test_real_python_guard_requires_selected_checks_or_valid_manual_mode(self):
        guard = self.guard('Require successful scope policy')
        for event, validation, status, full, focused in itertools.product(
                ['pull_request', 'workflow_dispatch', 'unknown'], ['', 'full', 'focused', 'invalid'],
                ['success', 'failure', 'cancelled', 'skipped'],
                ['true', 'false', 'invalid', ''],
                ['success', 'failure', 'cancelled', 'skipped']):
            result = subprocess.run(['/bin/sh', '-c', guard], env={
                **os.environ, 'EVENT_NAME': event, 'SCOPE_RESULT': status,
                'FULL': full, 'PR_RESULT': focused, 'VALIDATION': validation}, capture_output=True)
            expected = status == 'success' and (
                (event == 'pull_request' and full == 'true' and focused == 'success') or
                (event == 'pull_request' and full == 'false' and focused == 'skipped') or
                (event == 'workflow_dispatch' and validation == 'full' and full == 'true' and focused == 'skipped') or
                (event == 'workflow_dispatch' and validation == 'focused' and full == 'true' and focused == 'success'))
            self.assertEqual(result.returncode == 0, expected)

    def test_pr_jobs_use_focused_plan_and_builds_are_separate(self):
        workflow = (Path(__file__).resolve().parents[1] / 'workflows/ci.yml').read_text()
        self.assertIn('name: Focused implemented regressions', workflow)
        self.assertIn('pr_test_plan.py --run', workflow)
        self.assertIn('flutter: ${{ steps.plan.outputs.flutter }}', workflow)
        self.assertIn("if: (github.event_name == 'pull_request' || (github.event_name == 'workflow_dispatch' && github.actor == github.repository_owner && inputs.validation == 'focused')) && needs.scope.outputs.full == 'true'", workflow)
        self.assertNotIn('flutter build ', workflow)
        self.assertNotIn('ASG_REAL_GENERATION=true', workflow)
        self.assertNotIn('  builds:', workflow)
        for job in ['flutter_unit:', 'flutter_checks:']:
            body = workflow.split('  ' + job, 1)[1].split('    name:', 1)[0]
            self.assertIn("github.event_name == 'workflow_dispatch' && inputs.validation == 'full'", body)


class FocusedManualWorkflowTests(unittest.TestCase):
    @staticmethod
    def workflow():
        return (Path(__file__).resolve().parents[1] / 'workflows/ci.yml').read_text()

    def test_every_runner_selector_requires_owner_manual_and_explicit_opt_in(self):
        workflow = self.workflow()
        predicate = "github.event_name == 'workflow_dispatch' && github.actor == github.repository_owner && inputs.local_runner"
        selectors = [line.strip() for line in workflow.splitlines() if line.strip().startswith('runs-on:')]
        self.assertEqual(len(selectors), 6)
        expected = "runs-on: ${{ " + predicate + " && fromJSON('[\"self-hosted\", \"macOS\", \"ARM64\", \"asg-single-use\"]') || 'ubuntu-latest' }}"
        self.assertEqual(selectors, [expected] * 6)
        expression = predicate.replace('&&', ' and ').replace('github.event_name', 'event').replace('github.actor', 'actor').replace('github.repository_owner', 'owner').replace('inputs.local_runner', 'opt_in')
        for event, actor, opt_in in itertools.product(['pull_request', 'push', 'workflow_dispatch'], ['owner', 'other'], [True, False]):
            actual = eval(expression, {'__builtins__': {}}, {'event': event, 'actor': actor, 'owner': 'owner', 'opt_in': opt_in})
            self.assertEqual(actual, event == 'workflow_dispatch' and actor == 'owner' and opt_in)
        self.assertIn('type: boolean\n        default: false', workflow)
        self.assertIn("if: github.event_name != 'workflow_dispatch' || github.actor == github.repository_owner", workflow)

    def test_focused_dispatch_is_explicit_exact_and_cannot_select_full_jobs(self):
        workflow = self.workflow()
        self.assertIn('options: [full, focused]\n        default: full', workflow)
        for key in ['reviewed_head', 'reviewed_base']:
            self.assertIn('      ' + key + ':\n', workflow)
        self.assertIn('case "$VALIDATION" in full|focused) ;; *) exit 1 ;; esac', workflow)
        scope_body = workflow.split('  scope:', 1)[1].split('  pr_checks:', 1)[0]
        self.assertIn("if: github.event_name == 'pull_request' || inputs.validation == 'focused'", scope_body)
        self.assertLess(scope_body.index('- id: plan'), scope_body.index('name: Verify conservative scope policy'))
        self.assertIn('fetch-depth: 0', scope_body)
        focused = workflow.split('  pr_checks:', 1)[1].split('  flutter_unit:', 1)[0]
        self.assertIn('fetch-depth: 0', focused)
        self.assertIn('pr_test_plan.py --run', focused)
        self.assertNotIn('flutter_test_shard.py', focused)
        self.assertNotIn('flutter build', focused)
        self.assertIn("if: needs.scope.outputs.flutter == 'true' && !inputs.local_runner\n        uses: subosito/", focused)
        self.assertIn('if: ${{ !inputs.local_runner }}\n        uses: actions/setup-python@', focused)
        for line in workflow.splitlines():
            if "- if: github.event_name == 'workflow_dispatch' && needs.scope.outputs.full" in line:
                self.fail('A full-suite step is reachable without explicit full mode')
        self.assertIn('permissions:\n  contents: read\nconcurrency:', workflow)
        self.assertNotIn('write-all', workflow)

    def test_every_ci_local_runner_route_requires_owner_manual_opt_in(self):
        workflow = (Path(__file__).resolve().parents[1] / 'workflows/ci.yml').read_text()
        routes = [line.split('runs-on:', 1)[1].strip() for line in workflow.splitlines()
                  if line.lstrip().startswith('runs-on:')]
        approved = (
            "${{ github.event_name == 'workflow_dispatch' && "
            "github.actor == github.repository_owner && inputs.local_runner && "
            "fromJSON('[\"self-hosted\", \"macOS\", \"ARM64\", \"asg-single-use\"]') "
            "|| 'ubuntu-latest' }}")
        self.assertEqual(len(routes), 6)
        self.assertEqual(routes.count('ubuntu-latest'), 0)
        self.assertEqual(routes.count(approved), 6,
                         'Every Mac selector, including always-run gates, needs its own owner/event guard')
        self.assertTrue(all(route in ('ubuntu-latest', approved) for route in routes))


class MainBuildContractTests(unittest.TestCase):
    """Closed dispatch authority and build-only contract, not CI attestation."""
    @staticmethod
    def workflow():
        return (Path(__file__).resolve().parents[1] / 'workflows/builds.yml').read_text()

    def test_owner_manual_fallback_is_opt_in_and_push_stays_hosted(self):
        workflow = self.workflow()
        self.assertIn("workflow_dispatch:\n    inputs:\n      local_runner:", workflow)
        self.assertIn('type: boolean\n        default: false', workflow)
        self.assertIn("if: github.event_name != 'workflow_dispatch' || (github.actor == github.repository_owner && github.ref == 'refs/heads/main')", workflow)
        self.assertIn("github.event_name == 'workflow_dispatch' && inputs.local_runner && fromJSON", workflow)
        self.assertIn("|| 'ubuntu-latest'", workflow)
        self.assertIn("fromJSON('[\"self-hosted\", \"macOS\", \"ARM64\", \"asg-single-use\"]')", workflow)
        self.assertIn('push:\n    branches: [main]', workflow)
        self.assertNotIn('pull_request:', workflow)
        self.assertEqual(workflow.count('runs-on:'), 1)

    def test_existing_local_tools_are_verified_without_setup_downloads(self):
        workflow = self.workflow()
        self.assertIn('name: Verify approved local toolchain\n        if: inputs.local_runner', workflow)
        self.assertIn('flutter --version --machine', workflow)
        self.assertIn('frameworkVersion', workflow)
        self.assertIn('3.47.6', workflow)
        self.assertIn('sys.version_info[:2] == (3, 12)', workflow)
        self.assertIn('test -x "$CHROME_EXECUTABLE"', workflow)
        self.assertIn('- if: ${{ !inputs.local_runner }}\n        uses: subosito/flutter-action@1a449444c387b1966244ae4d4f8c696479add0b2', workflow)

    def test_build_only_scope_and_read_only_permissions_are_retained(self):
        workflow = self.workflow()
        self.assertIn('permissions:\n  contents: read\nconcurrency:', workflow)
        self.assertIn('persist-credentials: false', workflow)
        self.assertIn('flutter build web --no-pub', workflow)
        test_lines = [line.strip() for line in workflow.splitlines() if 'flutter test ' in line]
        self.assertEqual(test_lines, ["run: flutter test --no-pub test/source_generation_test.dart --dart-define=ASG_REAL_GENERATION=true --plain-name 'real independent generated Flutter project'"])
        self.assertNotIn('flutter_test_shard.py', workflow)
        self.assertNotIn('workflow_call:', workflow)


if __name__ == '__main__': unittest.main()

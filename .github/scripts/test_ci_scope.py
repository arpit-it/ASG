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

    def test_real_flutter_guard_rejects_failed_cancelled_or_unexpected_skips(self):
        guard = self.guard('Require every Flutter check')
        states = ['success', 'failure', 'cancelled', 'skipped']
        for status, full, unit, checks in itertools.product(states, ['true','false','invalid'], states, states):
            result = subprocess.run(['/bin/sh', '-c', guard], env={**os.environ, 'SCOPE_RESULT':status,'FULL':full,'UNIT_RESULT':unit,'CHECK_RESULT':checks}, capture_output=True)
            expected = status == 'success' and ((full == 'true' and unit == checks == 'success') or (full == 'false' and unit == checks == 'skipped'))
            self.assertEqual(result.returncode == 0, expected, (status,full,unit,checks))

    def test_real_python_guard_requires_scope_success_and_valid_boolean(self):
        guard = self.guard('Require successful scope policy')
        for status, full in itertools.product(['success','failure','cancelled','skipped'], ['true','false','invalid','']):
            result = subprocess.run(['/bin/sh','-c',guard],env={**os.environ,'SCOPE_RESULT':status,'FULL':full},capture_output=True)
            self.assertEqual(result.returncode == 0,status=='success' and full in ['true','false'])


if __name__ == '__main__': unittest.main()

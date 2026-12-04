# SPDX-License-Identifier: MPL-2.0
# Copyright 2026 Arpit Sinha
import contextlib
import io
import json
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

import html_container_owner_inspect as inspect
import html_container_ownership as ownership
import html_container_worker_probe as worker
from test_html_container_worker_probe import Daemon, ID, NONCE


class InspectionTests(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory(prefix='asg-owner-inspect-')
        self.addCleanup(self.temporary.cleanup)
        self.root = Path(self.temporary.name).resolve()
        ownership.publish(self.root, ownership.identity('unix:///local.sock', ID, NONCE))
        self.daemon = Daemon()

    def observe(self):
        return inspect.observe(self.root, '/fixture-docker', run=self.daemon)

    def assert_read_only(self):
        allowed = {('context', 'inspect'), ('version',), ('info',),
                   ('image', 'inspect'), ('container', 'inspect')}
        for call in self.daemon.calls:
            key = tuple(call[:2]) if call[0] in ('context', 'image', 'container') else (call[0],)
            self.assertIn(key, allowed)

    def test_observes_created_running_exited_without_action_or_cleanup_grant(self):
        for state in [{'Status': 'created', 'Running': False, 'Pid': 0},
                      {'Status': 'running', 'Running': True, 'Pid': 1},
                      {'Status': 'running', 'Running': True, 'Pid': 2147483647},
                      {'Status': 'exited', 'Running': False, 'Pid': 0, 'ExitCode': 0},
                      {'Status': 'exited', 'Running': False, 'Pid': 0, 'ExitCode': 255},
                      {'Status': 'exited', 'Running': False, 'Pid': 0, 'ExitCode': 137}]:
            self.daemon.value['State'] = state
            result = self.observe()
            self.assertEqual(result['state'], state['Status'])
            self.assertFalse(result['executed'])
            self.assertFalse(result['lifecycle_authority'])
            self.assertEqual(result['cleanup'], 'unknown')
            self.assertNotIn('Pid', result)
            self.assert_read_only()

    def test_residue_still_blocks_launch_but_does_not_block_read_only_identity(self):
        self.daemon.prior_probe = True
        with self.assertRaisesRegex(worker.Refused, 'prior-probe-needs-reconciliation'):
            worker.Probe('/fixture-docker', run=self.daemon).preflight()
        self.daemon.calls.clear()
        self.assertTrue(self.observe()['observed'])
        self.assert_read_only()

    def test_unsafe_missing_record_refuses_before_any_daemon_call(self):
        (self.root / ownership.NAME).unlink()
        with self.assertRaises(OSError):
            self.observe()
        self.assertEqual(self.daemon.calls, [])

    def test_changed_endpoint_refuses_before_container_lookup(self):
        (self.root / ownership.NAME).unlink()
        ownership.publish(self.root, ownership.identity('unix:///other.sock', ID, NONCE))
        with self.assertRaisesRegex(worker.Refused, 'saved-daemon-changed'):
            self.observe()
        self.assertFalse(any(c[:2] == ['container', 'inspect'] for c in self.daemon.calls))
        self.assert_read_only()

    def test_foreign_or_unsupported_daemon_refuses(self):
        for flag in ['nonlocal_host', 'missing_seccomp']:
            self.daemon = Daemon()
            setattr(self.daemon, flag, True)
            with self.assertRaises(worker.Refused):
                self.observe()
            self.assert_read_only()

    def test_changed_label_script_image_and_policy_refuse(self):
        for change in [lambda d: d.__setitem__('Id', 'c' * 64),
                       lambda d: d['Config']['Labels'].__setitem__(worker.LABEL, 'foreign'),
                       lambda d: d['Config'].__setitem__('Cmd', ['-e', 'other']),
                       lambda d: d.__setitem__('Image', 'other'),
                       lambda d: d['HostConfig'].__setitem__('NetworkMode', 'host')]:
            self.daemon = Daemon()
            change(self.daemon.value)
            with self.assertRaises(worker.Refused):
                self.observe()
            self.assert_read_only()

    def test_malformed_or_unsettled_state_refuses(self):
        for state in [{'Status': 'running', 'Running': True, 'Pid': True},
                      {'Status': 'created', 'Running': False, 'Pid': False},
                      {'Status': 'running', 'Running': False, 'Pid': 12},
                      {'Status': 'running', 'Running': True, 'Pid': 2147483648},
                      {'Status': 'paused', 'Running': True, 'Pid': 12},
                      {'Status': 'exited', 'Running': False, 'Pid': 0, 'ExitCode': True},
                      {'Status': 'exited', 'Running': False, 'Pid': 0, 'ExitCode': 256},
                      {'Status': 'exited', 'Running': False, 'Pid': 0}]:
            self.daemon.value['State'] = state
            with self.assertRaises(worker.Refused):
                self.observe()
            self.assert_read_only()

    def test_absent_or_malformed_container_response_refuses(self):
        original = self.daemon
        def run(argv):
            if argv[-3:-1] == ['container', 'inspect']:
                return '[]'
            return original(argv)
        with self.assertRaises(worker.Refused):
            inspect.observe(self.root, '/fixture-docker', run=run)
        self.assert_read_only()

    def test_cli_has_no_execute_flag_and_sanitizes_refusal(self):
        with contextlib.redirect_stderr(io.StringIO()), self.assertRaises(SystemExit):
            inspect.main(['--record', str(self.root), '--execute'])
        output = io.StringIO()
        with patch.object(inspect.shutil, 'which', return_value='/fixture-docker'), \
                patch.object(inspect, 'observe', side_effect=OSError('private fixture path')), \
                contextlib.redirect_stdout(output):
            self.assertEqual(inspect.main(['--record', str(self.root)]), 1)
        result = json.loads(output.getvalue())
        self.assertFalse(result['observed'])
        self.assertFalse(result['lifecycle_authority'])
        self.assertNotIn('private fixture', output.getvalue())


if __name__ == '__main__':
    unittest.main()

# SPDX-License-Identifier: MPL-2.0
# Copyright 2026 Arpit Sinha
import contextlib
import io
import json
import os
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

import html_container_recorded_probe as recorded
import html_container_ownership as ownership
import html_container_worker_probe as worker
from test_html_container_worker_probe import Daemon, ID, NONCE


class RecordedTests(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory(prefix='asg-recorded-inert-')
        self.addCleanup(self.temporary.cleanup)
        self.root = Path(self.temporary.name).resolve()
        self.daemon = Daemon()
        self.probe = recorded.RecordedInertProbe('/fixture-docker', self.root, run=self.daemon)

    def execute(self):
        with patch.object(worker.secrets, 'token_hex', return_value=NONCE):
            return self.probe.execute()

    def starts(self):
        return sum(c[0] == 'start' for c in self.daemon.calls)

    def test_publication_and_reinspection_precede_start_and_record_survives_cleanup(self):
        original = self.daemon
        def run(argv):
            args = argv[3:] if argv[1:2] == ['--host'] else argv[1:]
            if args[0] == 'start':
                self.assertEqual(ownership.read(self.root),
                                 ownership.identity('unix:///local.sock', ID, NONCE))
                self.assertEqual(sum(c[:2] == ['container', 'inspect']
                                     for c in original.calls), 2)
            return original(argv)
        self.probe.run = run
        result = self.execute()
        self.assertTrue(result['passed'])
        self.assertEqual(result['ownership_publication'], 'confirmed')
        self.assertEqual(result['cleanup'], 'own-container-removed')
        self.assertEqual(ownership.read(self.root)['containerId'], ID)
        self.assertNotIn('cleanup', ownership.read(self.root))

    def test_plan_and_default_cli_do_not_publish_or_launch(self):
        output = io.StringIO()
        with patch.object(recorded.shutil, 'which', return_value='/fixture-docker'), \
                patch.object(recorded, 'RecordedInertProbe', return_value=self.probe), \
                contextlib.redirect_stdout(output):
            self.assertEqual(recorded.main(['--record', str(self.root)]), 0)
        self.assertFalse(json.loads(output.getvalue())['executed'])
        self.assertEqual(list(self.root.iterdir()), [])
        self.assertFalse(any(c[0] in ('create', 'start', 'stop', 'rm') for c in self.daemon.calls))

    def test_nonempty_or_public_directory_refuses_before_daemon_calls(self):
        marker = self.root / 'retained'
        marker.write_text('preserved')
        with self.assertRaises(ValueError):
            self.execute()
        self.assertEqual(marker.read_text(), 'preserved')
        self.assertEqual(self.daemon.calls, [])
        marker.unlink()
        self.root.chmod(0o755)
        with self.assertRaises(ValueError):
            self.execute()
        self.root.chmod(0o700)
        self.assertEqual(self.daemon.calls, [])

    def test_linked_directory_and_noninert_script_refuse_before_effects(self):
        link = self.root / 'linked'
        link.symlink_to(self.root, target_is_directory=True)
        self.probe.directory = link
        with self.assertRaises(ValueError):
            self.execute()
        self.probe.directory = self.root
        self.probe.script = 'other'
        with self.assertRaises(worker.Refused):
            self.execute()
        self.assertEqual(self.daemon.calls, [])

    def test_file_sync_failure_blocks_start_and_cleans_created_owner(self):
        with patch.object(ownership.os, 'fsync', side_effect=OSError('fixture')):
            result = self.execute()
        self.assertFalse(result['passed'])
        self.assertEqual(self.starts(), 0)
        self.assertEqual(result['cleanup'], 'own-container-removed')
        self.assertEqual(result['ownership_publication'], 'unconfirmed')
        self.assertFalse((self.root / ownership.NAME).exists())

    def test_directory_sync_failure_preserves_uncertain_record_without_start(self):
        original = os.fsync
        calls = 0
        def sync(fd):
            nonlocal calls
            calls += 1
            if calls == 2:
                raise OSError('fixture directory sync')
            original(fd)
        with patch.object(ownership.os, 'fsync', side_effect=sync):
            result = self.execute()
        self.assertFalse(result['passed'])
        self.assertEqual(self.starts(), 0)
        self.assertEqual(result['ownership_publication'], 'unconfirmed')
        self.assertEqual(ownership.read(self.root)['containerId'], ID)
        calls_before = len(self.daemon.calls)
        with self.assertRaises(ValueError):
            self.execute()
        self.assertEqual(len(self.daemon.calls), calls_before)

    def test_readback_failure_retains_record_and_blocks_start(self):
        with patch.object(ownership, 'read', side_effect=OSError('fixture')):
            result = self.execute()
        self.assertFalse(result['passed'])
        self.assertEqual(self.starts(), 0)
        self.assertEqual(result['ownership_publication'], 'unconfirmed')
        self.assertTrue((self.root / ownership.NAME).exists())

    def test_changed_identity_after_publication_blocks_start_and_unknown_cleanup(self):
        original = ownership.publish
        def publish(directory, value):
            original(directory, value)
            self.daemon.changed_label = True
        with patch.object(ownership, 'publish', side_effect=publish):
            result = self.execute()
        self.assertFalse(result['passed'])
        self.assertEqual(self.starts(), 0)
        self.assertEqual(result['cleanup'], 'unknown')
        self.assertFalse(any(c[0] in ('stop', 'rm') for c in self.daemon.calls))
        self.assertTrue((self.root / ownership.NAME).exists())

    def test_created_pid_change_blocks_start(self):
        original = ownership.publish
        for index, pid in enumerate([True, False, 0.0]):
            with self.subTest(pid=pid):
                directory = self.root / str(index)
                directory.mkdir(mode=0o700)
                self.daemon = Daemon()
                self.probe = recorded.RecordedInertProbe('/fixture-docker', directory,
                                                         run=self.daemon)
                def publish(directory, value):
                    original(directory, value)
                    self.daemon.value['State']['Pid'] = pid
                with patch.object(ownership, 'publish', side_effect=publish):
                    result = self.execute()
                self.assertFalse(result['passed'])
                self.assertEqual(self.starts(), 0)
                self.assertEqual(result['cleanup'], 'unknown')
                self.assertFalse(any(c[0] in ('stop', 'rm') for c in self.daemon.calls))

    def test_uncertain_create_never_records_starts_or_signals_by_name(self):
        self.daemon.malformed_id = True
        result = self.execute()
        self.assertFalse(result['passed'])
        self.assertEqual(result['cleanup'], 'unknown')
        self.assertEqual(list(self.root.iterdir()), [])
        self.assertFalse(any(c[0] in ('start', 'stop', 'rm') for c in self.daemon.calls))

    def test_uncertain_start_retains_record_and_revalidates_owned_cleanup(self):
        self.daemon.start_timeout = True
        result = self.execute()
        self.assertFalse(result['passed'])
        self.assertEqual(result['ownership_publication'], 'confirmed')
        self.assertEqual(result['cleanup'], 'own-container-removed')
        self.assertEqual(ownership.read(self.root)['nonce'], NONCE)

    def test_ambiguous_current_endpoint_refuses_before_create(self):
        original = self.daemon
        def run(argv):
            if argv[1:3] == ['context', 'inspect']:
                return json.dumps('unix:////ambiguous')
            return original(argv)
        self.probe.run = run
        with self.assertRaises(ValueError):
            self.execute()
        self.assertFalse(any(c[0] in ('create', 'start', 'stop', 'rm') for c in self.daemon.calls))

    def test_cli_refusal_hides_private_errors(self):
        output = io.StringIO()
        with patch.object(recorded.shutil, 'which', return_value='/fixture-docker'), \
                patch.object(recorded.RecordedInertProbe, 'execute', side_effect=OSError('private fixture')), \
                contextlib.redirect_stdout(output):
            self.assertEqual(recorded.main(['--record', str(self.root), '--execute']), 1)
        self.assertNotIn('private fixture', output.getvalue())
        self.assertEqual(json.loads(output.getvalue())['cleanup'], 'unknown')


if __name__ == '__main__':
    unittest.main()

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
from test_html_container_worker_probe import (Daemon, ID, NONCE,
                                               StateObservationDaemon, STATE_OBSERVATION_CASES,
                                               ReadyChildDaemon, READY_CHILD_CASES, ReadyDeadlineDaemon)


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
            if args[0] == 'create':
                self.assertEqual(ownership.read_intent(self.root),
                                 ownership.creation_intent('unix:///local.sock', NONCE))
                self.assertFalse((self.root / ownership.NAME).exists())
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

    def test_intent_file_sync_failure_prevents_create(self):
        with patch.object(ownership.os, 'fsync', side_effect=OSError('fixture')):
            result = self.execute()
        self.assertFalse(result['passed'])
        self.assertEqual(result['cleanup'], 'unknown')
        self.assertEqual(result['creation_intent_publication'], 'unconfirmed')
        self.assertEqual(list(self.root.iterdir()), [])
        self.assertFalse(any(c[0] in ('create', 'start', 'stop', 'rm') for c in self.daemon.calls))

    def test_intent_directory_sync_failure_preserves_uncertain_intent_without_create(self):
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
        self.assertEqual(result['creation_intent_publication'], 'unconfirmed')
        self.assertEqual(ownership.read_intent(self.root)['nonce'], NONCE)
        self.assertFalse(any(c[0] in ('create', 'stop', 'rm') for c in self.daemon.calls))
        calls_before = len(self.daemon.calls)
        with self.assertRaises(ValueError):
            self.execute()
        self.assertEqual(len(self.daemon.calls), calls_before)

    def test_owner_sync_failures_after_intent_block_start_and_settle_known_created_id(self):
        original = os.fsync
        for index, fail_at in enumerate([3, 4]):
            with self.subTest(fail_at=fail_at):
                directory = self.root / str(index)
                directory.mkdir(mode=0o700)
                self.daemon = Daemon()
                self.probe = recorded.RecordedInertProbe('/fixture-docker', directory,
                                                         run=self.daemon)
                calls = 0
                def sync(fd):
                    nonlocal calls
                    calls += 1
                    if calls == fail_at:
                        raise OSError('fixture ownership sync')
                    original(fd)
                with patch.object(ownership.os, 'fsync', side_effect=sync):
                    result = self.execute()
                self.assertFalse(result['passed'])
                self.assertEqual(self.starts(), 0)
                self.assertEqual(result['creation_intent_publication'], 'confirmed')
                self.assertEqual(result['ownership_publication'], 'unconfirmed')
                self.assertEqual(result['cleanup'], 'own-container-removed')
                self.assertEqual(ownership.read_intent(directory)['nonce'], NONCE)
                self.assertEqual((directory / ownership.NAME).exists(), fail_at == 4)

    def test_intent_readback_failure_prevents_create(self):
        with patch.object(ownership, 'read_intent', side_effect=OSError('fixture')):
            result = self.execute()
        self.assertFalse(result['passed'])
        self.assertEqual(result['creation_intent_publication'], 'unconfirmed')
        self.assertTrue((self.root / ownership.INTENT_NAME).exists())
        self.assertFalse(any(c[0] in ('create', 'start', 'stop', 'rm') for c in self.daemon.calls))

    def test_changed_intent_after_create_blocks_owner_publication_and_start(self):
        original = self.daemon
        def run(argv):
            result = original(argv)
            args = argv[3:] if argv[1:2] == ['--host'] else argv[1:]
            if args[0] == 'create':
                intent = ownership.read_intent(self.root)
                intent['nonce'] = 'c' * 32
                (self.root / ownership.INTENT_NAME).write_text(json.dumps(intent))
            return result
        self.probe.run = run
        result = self.execute()
        self.assertFalse(result['passed'])
        self.assertEqual(self.starts(), 0)
        self.assertFalse((self.root / ownership.NAME).exists())
        self.assertEqual(result['cleanup'], 'own-container-removed')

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

    def test_uncertain_create_retains_only_intent_without_owner_authority(self):
        self.daemon.malformed_id = True
        result = self.execute()
        self.assertFalse(result['passed'])
        self.assertEqual(result['cleanup'], 'unknown')
        self.assertEqual(ownership.read_intent(self.root)['nonce'], NONCE)
        with self.assertRaises(FileNotFoundError):
            ownership.read(self.root)
        self.assertEqual(result['creation_intent_publication'], 'confirmed')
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


class RecordedStdioPolicyTests(unittest.TestCase):
    def execute(self, root, daemon):
        with patch.object(worker.secrets, 'token_hex', return_value=NONCE):
            return recorded.RecordedInertProbe('/fixture-docker', root, run=daemon).execute()

    def test_explicit_false_preserves_actual_private_publication_control(self):
        with tempfile.TemporaryDirectory(prefix='asg406-recorded-stdio-') as folder:
            root = Path(folder).resolve()
            result = self.execute(root, Daemon())
            self.assertTrue(result['passed'])
            self.assertEqual(result['ownership_publication'], 'confirmed')
            self.assertEqual(result['creation_intent_publication'], 'confirmed')
            self.assertEqual(set(p.name for p in root.iterdir()),
                             {ownership.INTENT_NAME, ownership.NAME})
            self.assertEqual(ownership.read_intent(root),
                             ownership.creation_intent('unix:///local.sock', NONCE))
            self.assertEqual(ownership.read(root)['nonce'], NONCE)

    def test_missing_or_null_stdio_policy_retains_intent_without_owner_or_lifecycle(self):
        for field in ('OpenStdin', 'Tty'):
            for missing in (True, False):
                with self.subTest(field=field, missing=missing), \
                        tempfile.TemporaryDirectory(prefix='asg406-recorded-stdio-') as folder:
                    root = Path(folder).resolve()
                    daemon = Daemon()
                    if missing:
                        daemon.value['Config'].pop(field)
                    else:
                        daemon.value['Config'][field] = None
                    result = self.execute(root, daemon)
                    actual = {'passed': result['passed'], 'cleanup': result['cleanup'],
                              'ownership': result['ownership_publication'],
                              'intent': result['creation_intent_publication'],
                              'files': sorted(p.name for p in root.iterdir()),
                              'actions': [c[0] for c in daemon.calls
                                          if c[0] in ('start', 'stop', 'rm')]}
                    self.assertEqual(actual, {'passed': False, 'cleanup': 'unknown',
                                              'ownership': 'unconfirmed', 'intent': 'confirmed',
                                              'files': [ownership.INTENT_NAME], 'actions': []})
                    self.assertEqual(ownership.read_intent(root),
                                     ownership.creation_intent('unix:///local.sock', NONCE))
                    self.assertNotIn('observed_exit_code', result)


class RecordedLifecycleStateTests(unittest.TestCase):
    def test_recorded_phase_refusal_preserves_exact_publication_boundary(self):
        for name, phase, state in [('normal', None, None)] + STATE_OBSERVATION_CASES:
            with self.subTest(case=name), tempfile.TemporaryDirectory(prefix='asg406-state-') as folder:
                root = Path(folder).resolve()
                daemon = StateObservationDaemon(phase, state)
                with patch.object(worker.secrets, 'token_hex', return_value=NONCE):
                    result = recorded.RecordedInertProbe('/fixture-docker', root, run=daemon).execute()
                actions = [c[0] for c in daemon.calls if c[0] in ('start', 'stop', 'rm')]
                expected_actions = {'created': [], 'running': ['start'], 'exited': ['start', 'stop'],
                                    None: ['start', 'stop', 'rm']}[phase]
                files = [ownership.INTENT_NAME]
                if phase != 'created':
                    files.append(ownership.NAME)
                self.assertEqual({'passed': result['passed'], 'cleanup': result['cleanup'],
                                  'actions': actions, 'files': sorted(p.name for p in root.iterdir()),
                                  'creation': result['creation_intent_publication'],
                                  'ownership': result['ownership_publication']},
                                 {'passed': phase is None,
                                  'cleanup': 'own-container-removed' if phase is None else 'unknown',
                                  'actions': expected_actions, 'files': sorted(files),
                                  'creation': 'confirmed',
                                  'ownership': 'unconfirmed' if phase == 'created' else 'confirmed'})
                self.assertEqual(ownership.read_intent(root),
                                 ownership.creation_intent('unix:///local.sock', NONCE))
                if phase != 'created':
                    self.assertEqual(ownership.read(root),
                                     ownership.identity('unix:///local.sock', ID, NONCE))
                if phase is not None:
                    self.assertNotIn('observed_exit_code', result)


class RecordedReadyChildTests(unittest.TestCase):
    def test_invalid_child_retains_private_records_without_ready_or_pass(self):
        for child, accepted in READY_CHILD_CASES:
            with self.subTest(child=child, kind=type(child).__name__), \
                    tempfile.TemporaryDirectory(prefix='asg406-ready-child-') as folder:
                root = Path(folder).resolve()
                daemon = ReadyChildDaemon(child)
                with patch.object(worker.secrets, 'token_hex', return_value=NONCE):
                    result = recorded.RecordedInertProbe('/fixture-docker', root,
                                                         run=daemon).execute()
                self.assertEqual(result['passed'], accepted)
                self.assertEqual(result.get('ready', False), accepted)
                self.assertEqual(result['cleanup'], 'own-container-removed')
                self.assertEqual(result['ownership_publication'], 'confirmed')
                self.assertEqual(ownership.read(root),
                                 ownership.identity('unix:///local.sock', ID, NONCE))
                self.assertEqual(ownership.read_intent(root),
                                 ownership.creation_intent('unix:///local.sock', NONCE))


class RecordedReadyDeadlineTests(unittest.TestCase):
    def test_deadline_refusal_keeps_records_and_verified_cleanup(self):
        for phase, logs in [('normal', 1), ('pause', 1), ('inspection', 0), ('late-marker', 1)]:
            with self.subTest(phase=phase), tempfile.TemporaryDirectory(prefix='asg406-ready-budget-') as folder:
                root = Path(folder).resolve()
                daemon = ReadyDeadlineDaemon(phase)
                with patch.object(worker.secrets, 'token_hex', return_value=NONCE):
                    result = recorded.RecordedInertProbe('/fixture-docker', root, run=daemon,
                                                         now=daemon.now, pause=daemon.pause).execute()
                self.assertEqual(daemon.logs, logs)
                self.assertEqual(result['passed'], phase == 'normal')
                self.assertEqual(result.get('ready', False), phase == 'normal')
                self.assertEqual(result['cleanup'], 'own-container-removed')
                self.assertEqual(ownership.read(root),
                                 ownership.identity('unix:///local.sock', ID, NONCE))
                self.assertEqual(ownership.read_intent(root),
                                 ownership.creation_intent('unix:///local.sock', NONCE))


if __name__ == '__main__':
    unittest.main()

# SPDX-License-Identifier: MPL-2.0
# Copyright 2026 Arpit Sinha
import json
import unittest
from unittest.mock import patch

import html_container_pid_probe as quota
import html_container_worker_probe as worker
from test_html_container_worker_probe import Daemon, ID, NONCE


class QuotaDaemon(Daemon):
    def __init__(self, observed=True):
        super().__init__()
        self.value['Config']['Cmd'] = ['-e', quota.SCRIPT]
        self.observed = observed

    def __call__(self, argv):
        args = argv[3:] if len(argv) > 1 and argv[1] == '--host' else argv[1:]
        if args[0] == 'logs':
            self.calls.append(args)
            return json.dumps({'kind': 'ASG_PID_QUOTA_READY', 'child': 2}
                              if self.observed else {'kind': 'ASG_PID_QUOTA_REFUSED'})
        return super().__call__(argv)


class PidProbeTests(unittest.TestCase):
    def execute(self, daemon):
        with patch.object(worker.secrets, 'token_hex', return_value=NONCE):
            return quota.PidProbe('/docker', run=daemon).execute()

    def test_only_fixed_bounded_command_changes(self):
        self.assertEqual(worker.create_arguments(NONCE, script=quota.SCRIPT)[:-1],
                         worker.create_arguments(NONCE)[:-1])
        self.assertIn('i>=40', quota.SCRIPT)
        self.assertIn("e.code==='EAGAIN'&&counter()>before", quota.SCRIPT)
        self.assertIn("pids.max','utf8').trim()!=='32'", quota.SCRIPT)

    def test_positive_observation_requires_owned_cleanup(self):
        daemon = QuotaDaemon()
        result = self.execute(daemon)
        self.assertTrue(result['passed'])
        self.assertEqual(result['cleanup'], 'own-container-removed')
        self.assertIn('not memory', result['limitations'])
        daemon = QuotaDaemon()
        daemon.stop_fails = True
        self.assertFalse(self.execute(daemon)['passed'])
        self.assertFalse(any(x[0] == 'rm' for x in daemon.calls))

    def test_missing_quota_observation_never_passes(self):
        daemon = QuotaDaemon(observed=False)
        result = self.execute(daemon)
        self.assertFalse(result['passed'])
        self.assertEqual(result['cleanup'], 'own-container-removed')

    def test_changed_quota_or_command_prevents_start_and_cleanup(self):
        for change in ['quota', 'command']:
            daemon = QuotaDaemon()
            if change == 'quota':
                daemon.value['HostConfig']['PidsLimit'] = 4096
            else:
                daemon.value['Config']['Cmd'] = ['-e', worker.SCRIPT]
            result = self.execute(daemon)
            self.assertFalse(result['passed'])
            self.assertFalse(any(x[0] in ('start', 'stop', 'rm') for x in daemon.calls))

    def test_cli_refuses_size_path_and_source_inputs(self):
        for option in ['--size', '--path', '--source', '--image']:
            with self.subTest(option=option), patch('sys.stderr'), self.assertRaises(SystemExit):
                quota.main([option, 'untrusted'])


if __name__ == '__main__':
    unittest.main()

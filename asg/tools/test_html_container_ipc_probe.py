# SPDX-License-Identifier: MPL-2.0
# Copyright 2026 Arpit Sinha
import errno
import json
import unittest
from unittest.mock import patch

import html_container_ipc_probe as ipc
import html_container_worker_probe as worker
from test_html_container_worker_probe import Daemon, NONCE


def evidence():
    return {'kind': 'ASG_IPC_RESULT', 'child': 2, 'proof': {'limits': [0, 0],
            'nofile': [64, 64], 'open_fds': 4, 'attempts': 1, 'errno': errno.EMFILE,
            'created': False, 'cleared': True}}


class IpcDaemon(Daemon):
    def __init__(self):
        super().__init__()
        self.value['Config']['Cmd'] = ['-e', ipc.SCRIPT]
        self.evidence = evidence()

    def __call__(self, argv):
        args = argv[3:] if len(argv) > 1 and argv[1] == '--host' else argv[1:]
        if args[0] == 'logs':
            self.calls.append(args)
            return json.dumps(self.evidence)
        return super().__call__(argv)


class IpcProbeTests(unittest.TestCase):
    def execute(self, daemon):
        with patch.object(worker.secrets, 'token_hex', return_value=NONCE):
            return ipc.IpcProbe('/docker', run=daemon).execute()

    def test_strict_limit_descriptor_and_error_proof(self):
        self.assertTrue(ipc.observed(evidence()))
        for key, bad in [('limits', [819200, 819200]), ('limits', [False, 0]),
                         ('nofile', [4, 4]), ('open_fds', 64), ('open_fds', True),
                         ('attempts', 2), ('attempts', True), ('errno', errno.EACCES),
                         ('errno', errno.ENOSPC), ('errno', None), ('created', True),
                         ('cleared', False)]:
            value = evidence(); value['proof'][key] = bad
            self.assertFalse(ipc.observed(value), (key, bad))

    def test_missing_extra_and_malformed_shape_never_pass(self):
        for value in [None, [], {}, {'kind': 'ASG_IPC_RESULT'}]:
            self.assertFalse(ipc.observed(value))
        value = evidence(); value['proof']['extra'] = 'private'
        self.assertFalse(ipc.observed(value))
        value = evidence(); value['proof'] = []
        self.assertFalse(ipc.observed(value))

    def test_observation_cannot_replace_confirmed_cleanup(self):
        daemon = IpcDaemon(); result = self.execute(daemon)
        self.assertTrue(result['passed'])
        self.assertEqual(result['ipc_observation'], evidence())
        daemon = IpcDaemon(); daemon.stop_fails = True
        result = self.execute(daemon)
        self.assertFalse(result['passed'])
        self.assertFalse(any(x[0] == 'rm' for x in daemon.calls))

    def test_unrelated_refusal_is_cleaned_but_never_passes(self):
        daemon = IpcDaemon(); daemon.evidence['proof']['errno'] = errno.EPERM
        result = self.execute(daemon)
        self.assertFalse(result['passed'])
        self.assertEqual(result['cleanup'], 'own-container-removed')
        self.assertNotIn('ipc_observation', result)

    def test_wrong_command_denies_start_stop_and_removal(self):
        daemon = IpcDaemon(); daemon.value['Config']['Cmd'] = ['-e', worker.SCRIPT]
        self.assertFalse(self.execute(daemon)['passed'])
        self.assertFalse(any(x[0] in ('start', 'stop', 'rm') for x in daemon.calls))

    def test_fixed_command_has_no_shared_budget_exhaustion_loop(self):
        self.assertEqual(worker.create_arguments(NONCE, script=ipc.SCRIPT)[:-1],
                         worker.create_arguments(NONCE)[:-1])
        self.assertIn('RLIMIT_MSGQUEUE,(0,0)', ipc.CHILD)
        self.assertIn('os.O_EXCL', ipc.CHILD)
        self.assertIn("['-I','-S','-B','-c'", ipc.SCRIPT)
        for option in ['--name', '--size', '--source', '--image']:
            with patch('sys.stderr'), self.assertRaises(SystemExit): ipc.main([option, 'untrusted'])


if __name__ == '__main__':
    unittest.main()

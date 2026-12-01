# SPDX-License-Identifier: MPL-2.0
# Copyright 2026 Arpit Sinha
import json
import unittest
from unittest.mock import patch

import html_container_memory_probe as memory
import html_container_worker_probe as worker
from test_html_container_worker_probe import Daemon, NONCE


def evidence():
    return {'kind': 'ASG_MEMORY_RESULT', 'child': 2, 'signal': 'SIGKILL',
            'limits': {'memory': worker.MEMORY, 'swap': 0, 'group': 0},
            'before': {'max': 0, 'oom': 0, 'oom_kill': 0},
            'after': {'max': 2, 'oom': 1, 'oom_kill': 1}}


class MemoryDaemon(Daemon):
    def __init__(self):
        super().__init__()
        self.value['Config']['Cmd'] = ['-e', memory.SCRIPT]
        self.evidence = evidence()

    def __call__(self, argv):
        args = argv[3:] if len(argv) > 1 and argv[1] == '--host' else argv[1:]
        if args[0] == 'logs':
            self.calls.append(args)
            return json.dumps(self.evidence)
        return super().__call__(argv)


class MemoryProbeTests(unittest.TestCase):
    def execute(self, daemon):
        with patch.object(worker.secrets, 'token_hex', return_value=NONCE):
            return memory.MemoryProbe('/docker', run=daemon).execute()

    def test_all_kernel_events_and_child_termination_required(self):
        self.assertTrue(memory.observed(evidence()))
        for signal in ['SIGABRT', 'SIGTERM', None, 137]:
            value = evidence(); value['signal'] = signal
            self.assertFalse(memory.observed(value))
        for key in memory.COUNTERS:
            value = evidence(); value['after'][key] = value['before'][key]
            self.assertFalse(memory.observed(value))

    def test_limits_types_shape_and_counts_are_strict(self):
        for invalid in [None, [], {}, {'kind': 'ASG_MEMORY_RESULT'}]:
            self.assertFalse(memory.observed(invalid))
        for key, bad in [('memory', worker.MEMORY + 1), ('swap', True), ('group', 1)]:
            value = evidence(); value['limits'][key] = bad
            self.assertFalse(memory.observed(value))
        for bad in [-1, True, '1', 9007199254740992, None]:
            value = evidence(); value['after']['oom_kill'] = bad
            self.assertFalse(memory.observed(value))
        value = evidence(); value['before']['extra'] = 0
        self.assertFalse(memory.observed(value))

    def test_success_keeps_evidence_separate_from_cleanup(self):
        daemon = MemoryDaemon()
        result = self.execute(daemon)
        self.assertTrue(result['passed'])
        self.assertEqual(result['memory_observation'], evidence())
        daemon = MemoryDaemon(); daemon.stop_fails = True
        result = self.execute(daemon)
        self.assertFalse(result['passed'])
        self.assertEqual(result['cleanup'], 'unknown')
        self.assertFalse(any(x[0] == 'rm' for x in daemon.calls))

    def test_unrelated_crash_is_removed_but_cannot_pass(self):
        daemon = MemoryDaemon(); daemon.evidence['signal'] = 'SIGABRT'
        result = self.execute(daemon)
        self.assertFalse(result['passed'])
        self.assertEqual(result['cleanup'], 'own-container-removed')
        self.assertNotIn('memory_observation', result)

    def test_changed_command_or_memory_policy_denies_actions(self):
        for change in ['command', 'memory']:
            daemon = MemoryDaemon()
            if change == 'command': daemon.value['Config']['Cmd'] = ['-e', worker.SCRIPT]
            else: daemon.value['HostConfig']['Memory'] *= 2
            self.assertFalse(self.execute(daemon)['passed'])
            self.assertFalse(any(x[0] in ('start', 'stop', 'rm') for x in daemon.calls))

    def test_fixed_command_retains_limits_and_finite_allocation(self):
        self.assertEqual(worker.create_arguments(NONCE, script=memory.SCRIPT)[:-1],
                         worker.create_arguments(NONCE)[:-1])
        self.assertIn('i<40', memory.CHILD)
        self.assertIn('8388608', memory.CHILD)
        self.assertIn('15000', memory.SCRIPT)
        for option in ['--size', '--source', '--path', '--image']:
            with patch('sys.stderr'), self.assertRaises(SystemExit): memory.main([option, 'untrusted'])


if __name__ == '__main__':
    unittest.main()

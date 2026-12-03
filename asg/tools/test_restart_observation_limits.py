# SPDX-License-Identifier: MPL-2.0
# Copyright 2026 Arpit Sinha
"""Passive-observation counterexamples only; never process-control authority.

Fixed fixture children have a five-second self deadline. The harness signals
only its own Popen root on failure, never a discovered descendant PID/PGID.
A child terminal file is a fixture handshake, not kernel exit/cleanup proof.
"""
import json
from pathlib import Path
import secrets
import subprocess
import sys
import tempfile
import time
import unittest

CHILD = r'''
import json, os, sys, time
from pathlib import Path
folder = Path(sys.argv[1])
config = json.loads((folder / 'config.json').read_text())
nonce = config['nonce']
deadline = time.monotonic() + 5

def publish(name, value):
    temporary = folder / (name + '.pending')
    temporary.write_text(json.dumps(value))
    os.replace(temporary, folder / name)

outcome = 'expired'
try:
    publish('ready.json', {'nonce': nonce})
    while time.monotonic() < deadline:
        try:
            released = json.loads((folder / 'gate.json').read_text()).get('nonce') == nonce
        except (FileNotFoundError, ValueError):
            released = False
        if released:
            if config['mode'] == 'write':
                publish('marker.json', {'nonce': nonce})
                outcome = 'wrote'
            else:
                outcome = 'no-write'
            break
        time.sleep(.005)
finally:
    publish('terminal.json', {'nonce': nonce, 'outcome': outcome})
raise SystemExit(0 if outcome in ('wrote', 'no-write') else 2)
'''

ROOT = r'''
import json, os, subprocess, sys, time
from pathlib import Path
folder = Path(sys.argv[1])
nonce = json.loads((folder / 'config.json').read_text())['nonce']
# The closed-pipe descendant is deliberately not the harness's direct child.
subprocess.Popen([sys.executable, '-I', '-B', str(folder / 'child.py'), str(folder)],
                 stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
                 stderr=subprocess.DEVNULL, close_fds=True)
deadline = time.monotonic() + 3
while time.monotonic() < deadline:
    try:
        ready = json.loads((folder / 'ready.json').read_text()).get('nonce') == nonce
    except (FileNotFoundError, ValueError):
        ready = False
    if ready:
        os.write(1, b'fixed-root-complete\n')
        os._exit(0)
    time.sleep(.005)
os._exit(2)
'''


class FixtureFailure(AssertionError):
    def __init__(self, message, evidence=None):
        super().__init__(message)
        self.evidence = evidence


def require(condition, message):
    if not condition:
        raise FixtureFailure(message)


def wait_terminal(folder, nonce, timeout=5.5):
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        try:
            value = json.loads((folder / 'terminal.json').read_text())
        except (FileNotFoundError, ValueError):
            value = None
        if value is not None:
            require(value.get('nonce') == nonce, 'Fixture terminal identity differs.')
            return value
        time.sleep(.005)
    raise FixtureFailure('Bounded fixture terminal handshake was unavailable.')


def observe(mode='write', fail_observer=False):
    require(mode in ('write', 'no-write'), 'Unsupported fixed fixture mode.')
    evidence = {'mode': mode, 'root_exit_observed': False, 'stdio_eof_observed': False,
                'marker_before_gate': None, 'child_terminal_before_gate': None,
                'gate_released_in_finally': False, 'discovered_process_signals': 0,
                'kernel_descendant_exit_verified': False}
    failure = None
    with tempfile.TemporaryDirectory(prefix='asg-passive-observation-') as temporary:
        folder = Path(temporary)
        nonce = secrets.token_hex(16)
        (folder / 'config.json').write_text(json.dumps({'nonce': nonce, 'mode': mode}))
        (folder / 'child.py').write_text(CHILD)
        (folder / 'root.py').write_text(ROOT)
        root = None
        try:
            root = subprocess.Popen([sys.executable, '-I', '-B', str(folder / 'root.py'), str(folder)],
                                    stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                                    stderr=subprocess.PIPE, close_fds=True)
            stdout, stderr = root.communicate(timeout=4)
            require(root.returncode == 0, 'Fixed fixture root did not complete.')
            require(stdout == b'fixed-root-complete\n' and stderr == b'',
                    'Fixed fixture root output differs.')
            evidence['root_exit_observed'] = True
            evidence['stdio_eof_observed'] = True
            evidence['marker_before_gate'] = (folder / 'marker.json').exists()
            evidence['child_terminal_before_gate'] = (folder / 'terminal.json').exists()
            require(not evidence['marker_before_gate'], 'Fixture wrote before gate release.')
            require(not evidence['child_terminal_before_gate'], 'Fixture ended before observation.')
            if fail_observer:
                raise FixtureFailure('Injected observer assertion failed.')
        except (OSError, subprocess.SubprocessError, FixtureFailure):
            # Never print subprocess argv, temporary paths or nonce data.
            failure = 'Passive fixture observation failed.'
        finally:
            try:
                (folder / 'gate.json').write_text(json.dumps({'nonce': nonce}))
                evidence['gate_released_in_finally'] = True
            except OSError:
                # A failed gate write must not skip the owned root cleanup or
                # leak filesystem diagnostics; the child keeps its self deadline.
                failure = 'Passive fixture gate release was unavailable.'
            try:
                if root is not None:
                    if root.poll() is None:
                        root.kill()  # Only this owned Popen root, never the orphan.
                    root.communicate(timeout=2)
                terminal = wait_terminal(folder, nonce)
                evidence['child_terminal_outcome'] = terminal['outcome']
                marker = folder / 'marker.json'
                evidence['marker_after_gate'] = marker.exists()
                if marker.exists():
                    value = json.loads(marker.read_text())
                    require(value.get('nonce') == nonce, 'Fixture marker identity differs.')
                require(terminal['outcome'] == ('wrote' if mode == 'write' else 'no-write'),
                        'Fixed fixture did not complete its selected gated action.')
            except (OSError, ValueError, subprocess.SubprocessError, FixtureFailure):
                failure = 'Passive fixture cleanup handshake was unavailable.'
    if failure is not None:
        raise FixtureFailure(failure, evidence)
    return evidence


class RestartObservationLimitsTests(unittest.TestCase):
    def test_root_exit_and_eof_do_not_prevent_gated_descendant_write(self):
        value = observe()
        self.assertTrue(value['root_exit_observed'] and value['stdio_eof_observed'])
        self.assertFalse(value['marker_before_gate'])
        self.assertFalse(value['child_terminal_before_gate'])
        self.assertTrue(value['marker_after_gate'])
        self.assertEqual(value['child_terminal_outcome'], 'wrote')
        self.assertEqual(value['discovered_process_signals'], 0)
        self.assertFalse(value['kernel_descendant_exit_verified'])

    def test_absent_marker_alone_cannot_distinguish_pending_write_from_no_write(self):
        value = observe('no-write')
        self.assertTrue(value['root_exit_observed'] and value['stdio_eof_observed'])
        self.assertFalse(value['marker_before_gate'])
        self.assertFalse(value['child_terminal_before_gate'])
        self.assertFalse(value['marker_after_gate'])
        self.assertEqual(value['child_terminal_outcome'], 'no-write')

    def test_observer_failure_still_releases_gate_and_waits_for_terminal_handshake(self):
        with self.assertRaises(FixtureFailure) as caught:
            observe(fail_observer=True)
        value = caught.exception.evidence
        self.assertTrue(value['gate_released_in_finally'])
        self.assertEqual(value['child_terminal_outcome'], 'wrote')
        self.assertTrue(value['marker_after_gate'])
        self.assertNotIn('nonce', str(caught.exception))
        self.assertNotIn('asg-passive-observation-', str(caught.exception))


if __name__ == '__main__':
    unittest.main()

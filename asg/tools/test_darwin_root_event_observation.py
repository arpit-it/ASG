# SPDX-License-Identifier: MPL-2.0
# Copyright 2026 Arpit Sinha
"""Specified-root events only, not complete descendant tracking or authority.

Local primary evidence: macOS SDK 27 sys/event.h says NOTE_TRACK, NOTE_TRACKERR
and NOTE_CHILD have been unsupported since 10.5, although constants remain.
It also says NOTE_FORK does not pass the child PID through the actual kevent.
The dispatch process-source contract describes forks as "one or more" children.
Neither constant presence nor an event without EV_ERROR proves tracking loss
would be reported. This fixture does not use those unsupported tracking flags.

All processes are fixed disposable fixtures. The root owns/reaps its immediate
children; the harness watches only its Popen root and never scans processes or
signals a discovered PID/PGID. Gates and bounded waits are not an OS-enforced
hard runtime guarantee. No surviving observer authentication, arbitrary tree
cleanup, receipt mutation or automatic reconciliation is established here.
"""
import os
import select
import subprocess
import sys
import unittest


_ROOT = r'''
import os, signal, sys
signal.alarm(3)
if sys.stdin.buffer.read(1) != b'x':
    raise SystemExit(2)
children = []
for _ in range(int(sys.argv[1])):
    child = os.fork()
    if child == 0:
        os._exit(0)
    children.append(child)
for child in children:
    os.waitpid(child, 0)
os.write(1, b'fixed-forks-finished\n')
if sys.stdin.buffer.read(1) != b'x':
    raise SystemExit(2)
'''
_READY = b'fixed-forks-finished\n'
_API = all(hasattr(select, name) for name in (
    'kqueue', 'kevent', 'KQ_FILTER_PROC', 'KQ_EV_ADD', 'KQ_EV_ENABLE',
    'KQ_EV_CLEAR', 'KQ_NOTE_FORK', 'KQ_NOTE_EXIT'))


class ObservationFailure(AssertionError):
    def __init__(self, evidence):
        # No subprocess argv, private output, process identifiers or paths.
        super().__init__('Fixed owned-root observation failed; no broader claim.')
        self.evidence = evidence


def observe_root(forks, *, fail_before_registration=False, fail_after_fork=False):
    if forks not in (1, 2):
        raise ValueError('Only the fixed one- or two-fork fixture is supported.')
    evidence = {'registered_before_release': False, 'fork_observed': False,
                'root_alive_at_fork': False, 'exit_observed': False,
                'root_only_event_identities': True, 'fork_data_zero': True,
                'release_requested': False, 'owned_root_reaped': False}
    root, queue = None, None
    released = False
    failed = False
    try:
        root = subprocess.Popen([sys.executable, '-I', '-B', '-c', _ROOT, str(forks)],
                                stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                                stderr=subprocess.PIPE, close_fds=True)
        queue = select.kqueue()
        if fail_before_registration:
            raise RuntimeError('Fixed observer failure.')
        registration = select.kevent(root.pid, filter=select.KQ_FILTER_PROC,
                                     flags=select.KQ_EV_ADD | select.KQ_EV_ENABLE | select.KQ_EV_CLEAR,
                                     fflags=select.KQ_NOTE_FORK | select.KQ_NOTE_EXIT)
        queue.control([registration], 0, 0)
        evidence['registered_before_release'] = True
        root.stdin.write(b'x')
        root.stdin.flush()
        released = True
        # The root reports completion of all its fixed forks before we read
        # events. Coalescing may report one or more, never an exact child census.
        readable, _, _ = select.select([root.stdout], [], [], 1)
        if not readable or os.read(root.stdout.fileno(), len(_READY)) != _READY:
            raise RuntimeError('Fixed fork handshake unavailable.')
        events = queue.control(None, 8, 1)
        evidence['root_only_event_identities'] = all(e.ident == root.pid for e in events)
        fork_events = [e for e in events if e.fflags & select.KQ_NOTE_FORK]
        evidence['fork_observed'] = bool(fork_events)
        evidence['fork_data_zero'] = all(e.data == 0 for e in fork_events)
        evidence['root_alive_at_fork'] = root.poll() is None
        if fail_after_fork:
            raise RuntimeError('Fixed observer failure.')
        root.stdin.write(b'x')
        root.stdin.flush()
        events = queue.control(None, 8, 1)
        evidence['root_only_event_identities'] &= all(e.ident == root.pid for e in events)
        evidence['exit_observed'] = any(e.fflags & select.KQ_NOTE_EXIT for e in events)
    except (OSError, subprocess.SubprocessError, RuntimeError):
        failed = True
    finally:
        if root is not None:
            evidence['release_requested'] = True
            try:
                # EOF before the first gate launches no child. After release,
                # request the final gate too, even when observation has failed.
                stdout, stderr = root.communicate(input=b'x' if released else b'', timeout=2)
                evidence['owned_root_reaped'] = root.returncode is not None
                evidence['owned_root_succeeded'] = root.returncode == 0
                if stderr or (released and stdout not in (b'', _READY)):
                    failed = True
            except (OSError, subprocess.SubprocessError):
                failed = True
                try:
                    if root.poll() is None:
                        root.kill()  # Only this Popen root, never a discovered PID.
                    root.communicate(timeout=2)
                    evidence['owned_root_reaped'] = root.returncode is not None
                except (OSError, subprocess.SubprocessError):
                    pass  # Refuse; do not claim cleanup was confirmed.
        if queue is not None:
            try:
                queue.close()
            except OSError:
                failed = True
    if failed:
        raise ObservationFailure(evidence)
    return evidence


@unittest.skipUnless(sys.platform == 'darwin' and _API,
                     'Darwin specified-root kqueue API is unavailable; no Mac evidence.')
class DarwinRootEventObservationTests(unittest.TestCase):
    def test_owned_root_fork_and_exit_events(self):
        value = observe_root(1)
        for key in ('registered_before_release', 'fork_observed', 'fork_data_zero',
                    'root_alive_at_fork', 'root_only_event_identities', 'exit_observed',
                    'release_requested', 'owned_root_reaped', 'owned_root_succeeded'):
            self.assertTrue(value[key], key)

    def test_two_forks_before_read_provide_one_or_more_not_a_child_census(self):
        value = observe_root(2)
        self.assertTrue(value['fork_observed'])
        self.assertTrue(value['fork_data_zero'])
        self.assertTrue(value['root_only_event_identities'])
        self.assertTrue(value['exit_observed'])
        self.assertTrue(value['owned_root_succeeded'])

    def test_observer_failure_after_fork_releases_and_reaps_own_root(self):
        with self.assertRaises(ObservationFailure) as caught:
            observe_root(2, fail_after_fork=True)
        value = caught.exception.evidence
        self.assertTrue(value['registered_before_release'])
        self.assertTrue(value['fork_observed'])
        self.assertTrue(value['release_requested'])
        self.assertTrue(value['owned_root_reaped'])
        self.assertTrue(value['owned_root_succeeded'])

    def test_failure_before_registration_closes_gate_without_forking(self):
        with self.assertRaises(ObservationFailure) as caught:
            observe_root(1, fail_before_registration=True)
        value = caught.exception.evidence
        self.assertFalse(value['registered_before_release'])
        self.assertFalse(value['fork_observed'])
        self.assertTrue(value['release_requested'])
        self.assertTrue(value['owned_root_reaped'])
        self.assertFalse(value['owned_root_succeeded'])


if __name__ == '__main__':
    unittest.main()

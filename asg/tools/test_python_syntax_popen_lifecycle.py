# SPDX-License-Identifier: MPL-2.0
# Copyright 2026 Arpit Sinha
"""Installed CPython lifecycle logic on plain memory harnesses, never children.

No Popen instance is constructed. Unbound methods receive fake locks, explicit
fake wait functions, local warning capture and an isolated _active list. The
constructor fixture runs real __init__ with fake handles/execution only; it does
not exercise fork/exec or prove native launch, containment or cleanup behavior.
"""
import errno
import os
import subprocess
import sys
import unittest
from unittest import mock

import python_syntax_child_guard as guard
from python_syntax_supervisor_core import ChildState
from test_python_syntax_child_guard import Context, Kernel

_POPEN = subprocess.Popen


class MemoryLock(guard.ReaperLock):
    def __init__(self):
        self.held = False
        self.calls = []

    def acquire(self, blocking=True):
        if blocking is not False:
            raise AssertionError("Only nonblocking fake lock acquisition is allowed")
        self.calls.append("acquire")
        if self.held:
            return False
        self.held = True
        return True

    def try_acquire(self):
        return self.acquire(False)

    def release(self):
        if not self.held:
            raise AssertionError("Cannot release an unowned lock")
        self.calls.append("release")
        self.held = False


class FakeWait:
    def __init__(self, *responses):
        self.responses = list(responses)
        self.calls = []

    def __call__(self, pid, options):
        if pid != 12345 or options != os.WNOHANG:
            raise AssertionError("Unexpected fake wait identity/options")
        self.calls.append((pid, options))
        if not self.responses:
            raise AssertionError("Unexpected extra child wait")
        result = self.responses.pop(0)
        if isinstance(result, BaseException):
            raise result
        return result


class PopenMemoryHarness:
    """A plain object: Python garbage collection cannot invoke Popen.__del__."""
    def __init__(self, *, wait, lock=None, returncode=None):
        self.pid = 12345
        self.returncode = returncode
        self._child_created = True
        self._waitpid_lock = lock if lock is not None else MemoryLock()
        self.wait = wait
        self.warnings = []
        self.handle_calls = []
        self.simulate_created = True

    def _internal_poll(self, _deadstate=None):
        # CPython captures its native waitpid in a DEFAULT argument. Passing the
        # fake explicitly is essential; patching os.waitpid alone is inadequate.
        return _POPEN._internal_poll(self, _deadstate=_deadstate, _waitpid=self.wait,
                                     _WNOHANG=os.WNOHANG, _ECHILD=errno.ECHILD)

    def _handle_exitstatus(self, status):
        # The default status decoders only decode an integer in memory.
        return _POPEN._handle_exitstatus(self, status)

    def finalize(self):
        def warn(message, category, *, source):
            self.warnings.append((message, category, source is self))
        _POPEN.__del__(self, _warn=warn)

    def _get_handles(self, stdin, stdout, stderr):
        if (stdin, stdout, stderr) != (None, None, None):
            raise AssertionError("Fixture must not request OS handles")
        self.handle_calls.append("fake-handles")
        return (-1,) * 6

    def _execute_child(self, *args, **kwargs):
        self.handle_calls.append("fake-execute")
        if self.simulate_created:
            self.pid = 12345
            self._child_created = True
        raise RuntimeError("Simulated constructor error; no native child exists")


@unittest.skipUnless(sys.implementation.name == "cpython" and sys.version_info[:2] == (3, 12)
                     and os.name == "posix", "CPython 3.12 POSIX lifecycle required")
class PopenLifecycleTests(unittest.TestCase):
    def setUp(self):
        self.active = []
        patch = mock.patch.object(subprocess, "_active", self.active)
        patch.start(); self.addCleanup(patch.stop)
        forbidden = "Real process/library/wait/signal/pipe operation is forbidden"
        boundaries = [(subprocess, "Popen"), (subprocess, "_cleanup"),
                      (subprocess, "_fork_exec")]
        boundaries += [(os, name) for name in (
            "posix_spawn", "posix_spawnp", "fork", "forkpty", "execv", "execve",
            "execvp", "execvpe", "execl", "execle", "execlp", "execlpe",
            "wait", "wait3", "wait4", "waitpid", "waitid", "kill", "killpg",
            "pipe", "pipe2", "read", "write", "close")]
        for target, name in boundaries:
            patch = mock.patch.object(target, name, side_effect=AssertionError(forbidden), create=True)
            patch.start(); self.addCleanup(patch.stop)
        # Defense in depth: even accidental omission of the explicit fake wait
        # cannot reach the native function captured by CPython at definition.
        defaults = _POPEN._internal_poll.__defaults__
        self.assertEqual(len(defaults), 4)
        trap = mock.Mock(side_effect=AssertionError("Captured native wait default is forbidden"))
        patch = mock.patch.object(_POPEN._internal_poll, "__defaults__",
                                  (defaults[0], trap, defaults[2], defaults[3]))
        patch.start(); self.addCleanup(patch.stop)

    def test_unmarked_handle_finalizer_uses_explicit_fake_wait_and_actual_status_decode(self):
        for raw, code in ((0, 0), (7 << 8, 7), (15, -15)):
            with self.subTest(code=code):
                wait = FakeWait((12345, raw))
                handle = PopenMemoryHarness(wait=wait)
                handle.finalize()
                self.assertEqual(handle.returncode, code)
                self.assertEqual(wait.calls, [(12345, os.WNOHANG)])
                self.assertEqual(len(handle.warnings), 1)
                self.assertTrue(handle.warnings[0][2])
                self.assertEqual(self.active, [])
                self.assertFalse(handle._waitpid_lock.held)

    def test_no_created_child_flag_prevents_any_finalizer_poll(self):
        wait = FakeWait()
        handle = PopenMemoryHarness(wait=wait)
        handle._child_created = False
        handle.finalize()
        self.assertEqual(wait.calls, [])
        self.assertEqual(handle.warnings, [])
        self.assertEqual(self.active, [])

    def test_actual_marked_zero_nonzero_signal_status_prevents_finalizer_wait(self):
        for code in (0, 17, -9):
            with self.subTest(code=code):
                wait = FakeWait()
                handle = PopenMemoryHarness(wait=wait, returncode=code)
                handle.finalize()
                self.assertEqual(handle.returncode, code)
                self.assertEqual(wait.calls, [])
                self.assertEqual(handle.warnings, [])
                self.assertEqual(handle._waitpid_lock.calls, [])
                self.assertEqual(self.active, [])

    def test_held_sole_reaper_lock_blocks_competing_finalizer_wait(self):
        wait, lock = FakeWait(), MemoryLock()
        handle = PopenMemoryHarness(wait=wait, lock=lock)
        self.assertTrue(lock.try_acquire())
        handle.finalize()
        self.assertEqual(wait.calls, [])
        self.assertIsNone(handle.returncode)
        self.assertTrue(lock.held)
        self.assertEqual(self.active, [handle])
        lock.release()
        self.active.clear()  # Local fake list only; never invoke subprocess cleanup.

    def test_echild_poll_fallback_is_synthetic_not_confirmed_exit(self):
        wait = FakeWait(ChildProcessError(errno.ECHILD, "fake child unavailable"))
        handle = PopenMemoryHarness(wait=wait)
        self.assertEqual(handle._internal_poll(), 0)
        self.assertEqual(handle.returncode, 0)
        self.assertEqual(len(wait.calls), 1)
        # No fake wait ever returned an exit event, much less a reap receipt.
        self.assertFalse(wait.responses)
        self.assertEqual(self.active, [])

    def test_synthetic_echild_returncode_cannot_be_adopted_as_guard_exit_evidence(self):
        lock, context = MemoryLock(), Context()
        kernel = Kernel(lock)
        wait = FakeWait(ChildProcessError(errno.ECHILD, "fake child unavailable"))
        original = PopenMemoryHarness(wait=wait, lock=lock)
        kernel.handle = original
        self.assertEqual(original._internal_poll(), 0)  # CPython fallback, not an exit event.
        kernel.state, kernel.code = ChildState.EXITED, 0
        capability = guard.FixedLaunchAuthority(kernel=kernel, context=context, reaper_lock=lock).issue()
        value = guard.ChildGuard(capability)
        with self.assertRaises(guard.OwnershipLost):
            value.bind()
        self.assertTrue(value.ownership_lost)
        self.assertTrue(value.retains_handle)
        self.assertIsNone(value.receipt)
        self.assertNotIn("term", kernel.events)
        self.assertNotIn("reap", kernel.events)
        self.assertEqual(len(wait.calls), 1)
        self.assertIs(kernel.handle, original)

    def test_finalizer_deadstate_fallback_is_not_actual_exit_or_cleanup(self):
        wait = FakeWait(ChildProcessError(errno.ECHILD, "fake child unavailable"))
        handle = PopenMemoryHarness(wait=wait)
        handle.finalize()
        self.assertEqual(handle.returncode, sys.maxsize)
        self.assertEqual(len(wait.calls), 1)
        self.assertEqual(len(handle.warnings), 1)
        self.assertEqual(self.active, [])

    def test_pending_finalizer_registers_only_the_local_fake_handle(self):
        wait = FakeWait((0, 0))
        handle = PopenMemoryHarness(wait=wait)
        handle.finalize()
        self.assertIsNone(handle.returncode)
        self.assertEqual(self.active, [handle])
        self.assertEqual(len(wait.calls), 1)
        self.active.clear()

    def test_real_constructor_logic_with_fake_creation_can_throw_after_handle_identity_exists(self):
        handle = PopenMemoryHarness(wait=FakeWait())
        handle._child_created = False
        lock = MemoryLock()
        # The original constructor calls only fake _get_handles/_execute_child;
        # no fds are supplied, so its exception cleanup has no OS handles to close.
        with mock.patch.object(subprocess, "_cleanup", return_value=None) as cleanup, \
                mock.patch.object(subprocess.threading, "Lock", return_value=lock):
            with self.assertRaisesRegex(RuntimeError, "Simulated constructor error"):
                _POPEN.__init__(handle, ["fixed-fixture-never-executed"],
                                stdin=None, stdout=None, stderr=None, text=False)
            cleanup.assert_called_once_with()
        self.assertEqual(handle.handle_calls, ["fake-handles", "fake-execute"])
        self.assertTrue(handle._child_created)
        self.assertEqual(handle.pid, 12345)
        self.assertIsNone(handle.returncode)
        self.assertIs(handle._waitpid_lock, lock)
        self.assertEqual(handle.wait.calls, [])
        self.assertEqual(self.active, [])
        # A real constructor exception alone would not justify "no child".

    def make_guard(self, code):
        lock, context = MemoryLock(), Context()
        kernel = Kernel(lock)
        wait = FakeWait()
        kernel.handle = PopenMemoryHarness(wait=wait, lock=lock)
        kernel.state, kernel.code = ChildState.EXITED, code
        capability = guard.FixedLaunchAuthority(kernel=kernel, context=context, reaper_lock=lock).issue()
        value = guard.ChildGuard(capability)
        value.bind()
        value.signal_term(value.observe())
        value.signal_final(value.observe())
        return value, kernel, wait

    def test_guard_marks_actual_exit_before_unbound_cpython_finalizer(self):
        for code in (0, 17, -15):
            with self.subTest(code=code):
                value, kernel, wait = self.make_guard(code)
                original = kernel.handle
                self.assertIsNotNone(value.reap(value.observe()))
                self.assertEqual(value.confirmed_exit_code, code)
                self.assertIs(kernel.handle, original)
                original.finalize()
                self.assertEqual(original.returncode, code)
                self.assertEqual(wait.calls, [])
                self.assertEqual(kernel.events.count("reap"), 1)
                self.assertFalse(value.retains_handle)

    def test_guard_mark_failure_keeps_original_handle_and_recovery_never_waits_again(self):
        for code in (0, 17, -9):
            with self.subTest(code=code):
                value, kernel, wait = self.make_guard(code)
                original = kernel.handle
                kernel.failures["mark"] = RuntimeError("mark unavailable")
                with self.assertRaises(guard.GuardRefused): value.reap(value.observe())
                self.assertTrue(value.reap_confirmed)
                self.assertTrue(value.retains_handle)
                self.assertIsNone(original.returncode)
                self.assertIs(kernel.handle, original)
                before = list(kernel.events)
                kernel.failures.clear()
                self.assertIsNotNone(value.retry_mark())
                self.assertTrue(all(event in ("mark", "readmark") for event in kernel.events[len(before):]))
                original.finalize()
                self.assertEqual(wait.calls, [])
                self.assertEqual(kernel.events.count("reap"), 1)
                self.assertEqual(original.returncode, code)

    def test_guard_readback_failure_recovers_by_readback_only_and_no_finalizer_wait(self):
        value, kernel, wait = self.make_guard(0)
        original = kernel.handle
        def fail_readback():
            kernel.failures["readmark"] = RuntimeError("readback unavailable")
        kernel.hooks["mark"] = fail_readback
        with self.assertRaises(guard.GuardRefused): value.reap(value.observe())
        self.assertTrue(value.retains_handle)
        self.assertEqual(original.returncode, 0)
        before = list(kernel.events)
        kernel.failures.clear(); kernel.hooks.clear()
        self.assertIsNotNone(value.retry_mark())
        self.assertEqual(kernel.events[len(before):], ["readmark"])
        original.finalize()
        self.assertEqual(wait.calls, [])
        self.assertEqual(kernel.events.count("mark"), 1)
        self.assertEqual(kernel.events.count("reap"), 1)

    def test_unbound_finalizer_during_guard_mark_cannot_become_second_reaper(self):
        value, kernel, wait = self.make_guard(7)
        kernel.hooks["mark"] = kernel.handle.finalize
        self.assertIsNotNone(value.reap(value.observe()))
        self.assertEqual(wait.calls, [])
        self.assertEqual(kernel.handle.returncode, 7)
        self.assertEqual(kernel.events.count("reap"), 1)
        self.assertEqual(self.active, [kernel.handle])
        self.active.clear()


if __name__ == "__main__":
    unittest.main()

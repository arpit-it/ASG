# SPDX-License-Identifier: MPL-2.0
# Copyright 2026 Arpit Sinha
"""Installed CPython lifecycle logic on plain memory harnesses, never children.

No Popen instance is constructed. Unbound methods receive fake locks, explicit
fake wait functions, local warning capture and an isolated _active list. The
constructor fixtures run real __init__ and exec-error control flow with fake
creation/descriptors/reads/waits/audit only; they do not exercise native fork/exec
or prove launch, containment or cleanup behavior.
"""
import contextlib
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

    def exec_error_constructor(self, response, *, lock_held=False,
                               payload=b"OSError:2:", expected_error=FileNotFoundError,
                               io_failure=None):
        handle = PopenMemoryHarness(wait=FakeWait())
        handle._child_created = False
        lock = MemoryLock()
        lock.held = lock_held
        executable = "/fixed/asg-error-pipe-never-executed"
        waits, closes = [], []
        def fake_fork(*args):
            self.assertEqual(args[0], [executable])
            self.assertEqual(args[1], (executable.encode(),))
            self.assertEqual(args[5], [])  # Explicit empty environment, not inherited.
            self.assertFalse(handle._child_created)
            return 12345
        def fake_wait(pid, flags):
            waits.append((pid, flags, lock.held))
            self.assertEqual((pid, flags), (12345, 0))
            if isinstance(response, BaseException):
                raise response
            return response
        def fake_close(fd):
            self.assertIn(fd, (100, 101))
            closes.append(fd)
            if ((io_failure == "close" and fd == 100)
                    or (io_failure == "write_close" and fd == 101)):
                raise OSError(errno.EIO, "fixture close failure")
        def fake_close_child_pipes(*args):
            if io_failure == "child_pipe_close":
                raise OSError(errno.EIO, "fixture child-pipe close failure")
            handle._closed_child_pipe_fds = True
        read_effects = [payload, b""]
        if io_failure == "read":
            read_effects = [OSError(errno.EIO, "fixture read failure")]
        elif io_failure == "partial_read":
            read_effects = [payload, OSError(errno.EIO, "fixture partial read failure")]
        with contextlib.ExitStack() as stack:
            cleanup = stack.enter_context(mock.patch.object(subprocess, "_cleanup", return_value=None))
            stack.enter_context(mock.patch.object(subprocess.threading, "Lock", return_value=lock))
            stack.enter_context(mock.patch.object(subprocess, "_USE_POSIX_SPAWN", False))
            fork = stack.enter_context(mock.patch.object(subprocess, "_fork_exec", side_effect=fake_fork))
            audit = stack.enter_context(mock.patch.object(subprocess.sys, "audit", return_value=None))
            stack.enter_context(mock.patch.object(os, "pipe", return_value=(100, 101)))
            read = stack.enter_context(mock.patch.object(os, "read", side_effect=read_effects))
            stack.enter_context(mock.patch.object(os, "close", side_effect=fake_close))
            stack.enter_context(mock.patch.object(os, "waitpid", side_effect=fake_wait))
            stack.enter_context(mock.patch.object(os, "dup", side_effect=AssertionError("No fd duplication")))
            stack.enter_context(mock.patch.object(handle, "_close_pipe_fds", create=True,
                side_effect=fake_close_child_pipes))
            stack.enter_context(mock.patch.object(handle, "_execute_child",
                side_effect=lambda *args, **kwargs: _POPEN._execute_child(handle, *args, **kwargs)))
            decoded = stack.enter_context(mock.patch.object(handle, "_handle_exitstatus",
                                                              wraps=handle._handle_exitstatus))
            expectation = (self.assertRaises(expected_error) if expected_error is not None
                           else contextlib.nullcontext())
            with expectation:
                _POPEN.__init__(handle, [executable], executable=executable,
                                stdin=None, stdout=None, stderr=None, env={},
                                text=False, close_fds=True, start_new_session=True)
            cleanup.assert_called_once_with()
            fork.assert_called_once()
            audit.assert_called_once_with("subprocess.Popen", executable, [executable], None, {})
            read_count = (0 if io_failure in ("write_close", "child_pipe_close")
                          else 1 if io_failure == "read" or not payload else 2)
            self.assertEqual(read.call_args_list, [mock.call(100, 50000)] * read_count)
        self.assertTrue(handle._child_created)
        self.assertEqual(handle.pid, 12345)
        self.assertEqual(waits, [] if io_failure or not payload else [(12345, 0, lock_held)])
        self.assertEqual(lock.calls, [])
        self.assertEqual(closes, [101, 100])
        self.assertEqual(self.active, [])
        return handle, lock, list(decoded.call_args_list)

    def test_constructor_success_still_requires_independent_child_authority(self):
        for state in (ChildState.LOST, ChildState.LIVE):
            with self.subTest(state=state):
                handle, unused, decoded = self.exec_error_constructor(
                    AssertionError("Empty error pipe must not wait"),
                    payload=b"", expected_error=None)
                self.assertTrue(handle._child_created)
                self.assertIsNone(handle.returncode)
                self.assertEqual(decoded, [])
                memory_lock = MemoryLock()
                kernel = Kernel(memory_lock)
                kernel.handle, kernel.state = handle, state
                capability = guard.FixedLaunchAuthority(
                    kernel=kernel, context=Context(), reaper_lock=memory_lock).issue()
                value = guard.ChildGuard(capability)
                if state is ChildState.LOST:
                    with self.assertRaises(guard.OwnershipLost):
                        value.bind()
                else:
                    # Only explicit memory kernel evidence grants this fake proof.
                    value.bind()
                    self.assertIs(value.observe().state, ChildState.LIVE)
                self.assertIsNone(value.receipt)
                self.assertFalse(any(event in kernel.events for event in
                                     ("term", "final", "reap")))

    def test_error_pipe_io_failure_retains_unobserved_created_handle(self):
        for failure in ("read", "partial_read", "close", "write_close", "child_pipe_close"):
            with self.subTest(failure=failure):
                handle, unused, decoded = self.exec_error_constructor(
                    AssertionError("No private wait is allowed after IO failure"),
                    io_failure=failure, expected_error=OSError)
                self.assertTrue(handle._child_created)
                self.assertIsNone(handle.returncode)
                self.assertEqual(decoded, [])
                # None is not proof of no child or of owned unreaped identity.
                memory_lock = MemoryLock()
                kernel = Kernel(memory_lock)
                kernel.handle = handle
                kernel.state = ChildState.LOST  # Independently supplied fake evidence.
                capability = guard.FixedLaunchAuthority(
                    kernel=kernel, context=Context(), reaper_lock=memory_lock).issue()
                value = guard.ChildGuard(capability)
                with self.assertRaises(guard.OwnershipLost):
                    value.bind()
                self.assertIsNone(value.receipt)
                self.assertFalse(any(event in kernel.events for event in
                                     ("term", "final", "reap")))

    def test_exec_error_diagnostic_failure_does_not_undo_private_wait(self):
        for payload, expected_error in (
                (b"malformed", subprocess.SubprocessError),
                (b"OSError:2:\xff", subprocess.SubprocessError),
                (b"OSError:not-hex:", ValueError),
                (b"UnknownError:0:fixture", subprocess.SubprocessError)):
            with self.subTest(payload=payload):
                handle, unused, decoded = self.exec_error_constructor(
                    (12345, 17 << 8), payload=payload, expected_error=expected_error)
                self.assertEqual(handle.returncode, 17)
                self.assertEqual(decoded, [mock.call(17 << 8)])
                # The diagnostic failure cannot restore unreaped ownership.
                memory_lock = MemoryLock()
                kernel = Kernel(memory_lock)
                kernel.handle = handle
                kernel.state, kernel.code = ChildState.EXITED, 17
                capability = guard.FixedLaunchAuthority(
                    kernel=kernel, context=Context(), reaper_lock=memory_lock).issue()
                value = guard.ChildGuard(capability)
                with self.assertRaises(guard.OwnershipLost):
                    value.bind()
                self.assertIsNone(value.receipt)
                self.assertFalse(any(event in kernel.events for event in
                                     ("term", "final", "reap")))

    def test_real_exec_error_path_waits_and_decodes_before_constructor_failure(self):
        handle, unused, decoded = self.exec_error_constructor((12345, 17 << 8))
        self.assertEqual(handle.returncode, 17)
        self.assertEqual(decoded, [mock.call(17 << 8)])
        # Memory status demonstrates control flow, not a kernel/cleanup receipt.

    def test_preheld_reaper_lock_does_not_fence_constructor_private_wait(self):
        handle, lock, decoded = self.exec_error_constructor((12345, 17 << 8), lock_held=True)
        try:
            self.assertTrue(lock.held)
            self.assertEqual(lock.calls, [])
            self.assertEqual(handle.returncode, 17)
            self.assertEqual(decoded, [mock.call(17 << 8)])
        finally:
            lock.release()  # Memory fixture lease only, never a kernel operation.

    def test_exec_error_foreign_wait_result_synthesizes_unknown_returncode(self):
        handle, unused, decoded = self.exec_error_constructor((99999, 17 << 8))
        self.assertEqual(handle.returncode, sys.maxsize)
        self.assertEqual(decoded, [])

    def test_exec_error_echild_keeps_missing_status_while_constructor_still_raises(self):
        handle, unused, decoded = self.exec_error_constructor(
            ChildProcessError(errno.ECHILD, "fake child unavailable"))
        self.assertIsNone(handle.returncode)
        self.assertEqual(decoded, [])

    def test_constructor_error_handles_never_supply_unreaped_guard_authority(self):
        cases = [((12345, 17 << 8), ChildState.EXITED),
                 ((99999, 17 << 8), ChildState.EXITED),
                 (ChildProcessError(errno.ECHILD, "fake child unavailable"), ChildState.LOST)]
        for response, state in cases:
            with self.subTest(state=state, response=type(response).__name__):
                original, lock, unused = self.exec_error_constructor(response)
                kernel, context = Kernel(lock), Context()
                kernel.handle = original
                # ECHILD is explicit lost kernel evidence, not inferred from None.
                kernel.state, kernel.code = state, 17
                capability = guard.FixedLaunchAuthority(
                    kernel=kernel, context=context, reaper_lock=lock).issue()
                value = guard.ChildGuard(capability)
                with self.assertRaises(guard.OwnershipLost):
                    value.bind()
                self.assertTrue(value.ownership_lost)
                self.assertTrue(value.retains_handle)
                self.assertIsNone(value.receipt)
                self.assertNotIn("term", kernel.events)
                self.assertNotIn("final", kernel.events)
                self.assertNotIn("reap", kernel.events)
                self.assertIs(kernel.handle, original)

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

# SPDX-License-Identifier: MPL-2.0
# Copyright 2026 Arpit Sinha
"""Pure guard/core composition with an injected pipe fake; no launched worker."""
import dataclasses
import sys
import unittest

import python_syntax_child_bridge as bridge
import python_syntax_child_guard as guard
import python_syntax_supervisor_core as core
from test_python_syntax_child_guard import Context, Kernel, Lock
from test_python_syntax_supervisor_core import (Clock, ConstructorProvider, CreationLane,
                                                frame, request)


class PipePort(core.FixedWorkerPort):
    """Fixture port: child receipt and independent pipe/resource release differ."""
    def __init__(self):
        super().__init__()
        self.lock, self.context = Lock(), Context()
        self.kernel = Kernel(self.lock)
        self.child = None
        self.starts = self.releases = 0
        self.written = bytearray()
        self.out, self.err = [], []
        self.pipes_released = True
        self.app_owner = core.OwnerState.CURRENT

    def owner_state(self):
        return self.app_owner

    def start(self):
        self.starts += 1
        capability = guard.FixedLaunchAuthority(kernel=self.kernel, context=self.context,
                                               reaper_lock=self.lock).issue()
        self.child = bridge.ChildOperationBridge(capability, owner=self._owner)
        self.child.bind()

    def startup_ready(self):
        return True

    def write_input(self, data):
        self.written.extend(data)
        return len(data)

    def close_input(self):
        return True

    @staticmethod
    def read(queue, limit):
        if not queue:
            return None
        data = queue.pop(0)
        head, rest = data[:limit], data[limit:]
        if rest:
            queue.insert(0, rest)
        return head

    def read_stdout(self, limit):
        return self.read(self.out, limit)

    def read_stderr(self, limit):
        return self.read(self.err, limit)

    def observe_owned_child(self):
        return self.child.observe_owned_child()

    def signal_owned_group(self, proof, *, final):
        return self.child.signal_owned_group(proof, final=final)

    def reap_owned_child(self, proof):
        return self.child.reap_owned_child(proof)

    def release(self):
        self.releases += 1
        # Before fake startup there is no handoff/child to release. Even then
        # this independent resource gate must confirm release for the core.
        if self.child is not None:
            self.child.release_child()
        return self.pipes_released

    def exited(self, code=0):
        self.kernel.state, self.kernel.code = core.ChildState.EXITED, code
        self.out.extend([b'{"status":"parsed"}\n', b""])
        self.err.append(b"")


class DeferredPipePort(PipePort):
    """The same fixed child reservation hands off later; no launch is retried."""
    def start(self):
        self.starts += 1
        self.capability = guard.FixedLaunchAuthority(kernel=self.kernel, context=self.context,
                                                    reaper_lock=self.lock).issue()

    def startup_ready(self):
        return self.child is not None

    def observe_owned_child(self):
        if self.child is None:
            return core.StartupPending(self._owner)
        return super().observe_owned_child()

    def handoff(self):
        if self.child is not None:
            raise AssertionError("Cannot replace an already owned child")
        self.child = bridge.ChildOperationBridge(self.capability, owner=self._owner)
        self.child.bind()

    def release(self):
        if self.starts and self.child is None:
            raise AssertionError("Pending startup is not independently released")
        return super().release()


class ConstructorPipePort(PipePort):
    """Memory-only constructor allocation, then the same guard handoff."""
    def __init__(self):
        super().__init__()
        self.lane, self.provider = CreationLane(), ConstructorProvider()
        self.provider.allocate = self.allocate_original
        self.attempt = self.configure_constructor_attempt(self.provider, self.lane)

    def allocate_original(self):
        self.provider.allocations += 1
        self.provider.original = self.kernel.handle
        return self.kernel.handle

    def start(self):
        self.starts += 1
        self.attempt.start()

    def startup_ready(self):
        if self.attempt.failed and self.child is None:
            raise RuntimeError("Entered constructor outcome is uncertain")
        return self.attempt.initialized and self.child is not None

    def observe_owned_child(self):
        return (self.attempt.observation() if self.child is None
                else super().observe_owned_child())

    def handoff_original(self):
        if self.child is not None or self.attempt.original_handle is not self.kernel.handle:
            raise AssertionError("Only the original retained allocation may hand off")
        capability = guard.FixedLaunchAuthority(kernel=self.kernel, context=self.context,
                                               reaper_lock=self.lock).issue()
        self.child = bridge.ChildOperationBridge(capability, owner=self._owner)
        self.child.bind()

    def release(self):
        if not self.attempt.settled:
            raise AssertionError("Constructor callback has not drained")
        return super().release()


class BridgeTests(unittest.TestCase):
    def make(self):
        port, clock = PipePort(), Clock()
        value = core.OwnershipCore(port, clock=clock, deadline=20)
        value.feed(request() + frame("eof"))
        value.advance()
        return value, port, clock

    def ticks(self, value, count=10):
        for unused in range(count):
            value.advance()

    def finalize_child(self, port):
        child = port.child
        port.kernel.state = core.ChildState.EXITED
        child.signal_owned_group(child.observe_owned_child(), final=False)
        child.signal_owned_group(child.observe_owned_child(), final=True)

    def test_initialized_constructor_release_ownership_loss_is_not_retryable(self):
        class LostReleasePort(ConstructorPipePort):
            release_exception = None

            def release(self):
                released = super().release()
                if self.release_exception is not None:
                    raise self.release_exception
                return released

        for recovering in (False, True):
            for error_type in (core.OwnershipLost, ChildProcessError):
                with self.subTest(recovering=recovering, error_type=error_type):
                    port, clock = LostReleasePort(), Clock()
                    loss = error_type("PRIVATE release ownership fixture")
                    port.release_exception = RuntimeError("PRIVATE recoverable fixture") if recovering else loss
                    value = core.OwnershipCore(port, clock=clock, deadline=20)
                    value.feed(request() + frame("eof")); value.advance()
                    port.lane.drain(); port.handoff_original(); value.advance()
                    port.exited(); self.ticks(value)
                    if recovering:
                        self.assertTrue(value.cleanup_failed and value.owns_resources)
                        self.assertFalse(value.ownership_lost)
                        before_retry = list(port.kernel.events)
                        port.release_exception = loss
                        self.assertTrue(value.retry_cleanup())
                        self.ticks(value)
                        self.assertEqual(port.kernel.events, before_retry)
                    self.assertTrue(value.ownership_lost and value.owns_resources)
                    self.assertIs(port.attempt.original_handle, port.kernel.handle)
                    self.assertIsNotNone(port.child.child_receipt)
                    self.assertIsNone(value.cleanup)
                    self.assertIsNone(value.completed_payload)
                    self.assertEqual(value.reason, "worker boundary refused" if recovering
                                     else "ownership lost")
                    before = list(port.kernel.events)
                    written = bytes(port.written)
                    releases = port.releases
                    port.release_exception = None
                    self.assertFalse(value.retry_cleanup())
                    self.ticks(value)
                    self.assertEqual(port.releases, releases)
                    self.assertEqual(port.kernel.events, before)
                    self.assertEqual(bytes(port.written), written)
                    self.assertIsNone(value.cleanup)
                    self.assertIsNone(value.completed_payload)
                    self.assertEqual(port.kernel.events.count("reap"), 1)
                    self.assertEqual((port.starts, port.provider.allocations,
                                      port.provider.initializations), (1, 1, 1))

    def test_initialized_constructor_release_callback_cannot_publish_or_reenter(self):
        class CallbackReleasePort(ConstructorPipePort):
            on_release = None

            def release(self):
                released = super().release()
                callback, self.on_release = self.on_release, None
                if callback is not None:
                    callback()
                return released

        for action in ("advance", "stop", "deadline", "owner_loss"):
            with self.subTest(action=action):
                port, clock = CallbackReleasePort(), Clock()
                value = core.OwnershipCore(port, clock=clock, deadline=20)
                value.feed(request() + frame("eof")); value.advance()
                port.lane.drain(); port.handoff_original(); value.advance()
                calls = []

                def during_release():
                    calls.append(action)
                    self.assertTrue(value.owns_resources)
                    self.assertIsNone(value.cleanup)
                    self.assertIsNone(value.completed_payload)
                    before = list(port.kernel.events)
                    value.advance()
                    self.assertFalse(value.retry_cleanup())
                    self.assertEqual(port.kernel.events, before)
                    if action == "stop":
                        value.stop()
                    elif action == "deadline":
                        clock.value = 20.0
                    elif action == "owner_loss":
                        port.app_owner = core.OwnerState.LOST

                port.on_release = during_release
                clock.value = 19.0
                port.exited(); self.ticks(value)
                self.assertEqual(calls, [action])
                self.assertEqual(port.releases, 1)
                self.assertIsNotNone(value.cleanup)
                self.assertFalse(value.owns_resources)
                self.assertEqual(value.completed_payload is not None, action == "advance")
                self.assertEqual(port.kernel.events.count("take"), 1)
                self.assertEqual(port.kernel.events.count("reap"), 1)
                self.assertIs(port.attempt.original_handle, port.kernel.handle)
                self.assertEqual((port.starts, port.provider.allocations,
                                  port.provider.initializations), (1, 1, 1))

    def test_initialized_constructor_uncertain_release_requires_explicit_retry(self):
        class UncertainReleasePort(ConstructorPipePort):
            release_uncertain = True

            def release(self):
                released = super().release()
                if self.release_uncertain:
                    raise RuntimeError("PRIVATE release fixture")
                return released

        port, clock = UncertainReleasePort(), Clock()
        value = core.OwnershipCore(port, clock=clock, deadline=20)
        value.feed(request() + frame("eof")); value.advance()
        port.lane.drain(); port.handoff_original(); value.advance()
        port.exited(); self.ticks(value)
        self.assertTrue(value.cleanup_failed and value.owns_resources)
        self.assertIs(port.attempt.original_handle, port.kernel.handle)
        self.assertIsNotNone(port.child.child_receipt)
        self.assertIsNone(value.cleanup)
        self.assertIsNone(value.completed_payload)
        self.assertEqual(value.reason, "worker boundary refused")
        before = list(port.kernel.events)
        written = bytes(port.written)
        releases = port.releases
        port.release_uncertain = False
        self.ticks(value)
        self.assertIsNone(value.cleanup)
        self.assertEqual(port.releases, releases)
        self.assertTrue(value.retry_cleanup())
        self.ticks(value)
        self.assertIsNotNone(value.cleanup)
        self.assertFalse(value.owns_resources)
        self.assertIsNone(value.completed_payload)
        self.assertEqual(port.kernel.events, before)
        self.assertEqual(bytes(port.written), written)
        self.assertEqual(port.kernel.events.count("reap"), 1)
        self.assertEqual((port.starts, port.provider.allocations,
                          port.provider.initializations), (1, 1, 1))

    def test_initialized_constructor_report_waits_for_binding_and_resource_release(self):
        for cancellation in (None, "stop", "deadline", "owner_loss", "cleanup_timeout"):
            with self.subTest(cancellation=cancellation):
                port, clock = ConstructorPipePort(), Clock()
                port.pipes_released = False
                value = core.OwnershipCore(port, clock=clock, deadline=20)
                value.feed(request() + frame("eof")); value.advance()
                port.lane.drain()
                self.assertTrue(port.attempt.initialized and port.attempt.settled)
                self.assertIs(port.attempt.original_handle, port.kernel.handle)
                self.ticks(value, 3)
                self.assertEqual(port.written, bytearray())
                self.assertEqual(port.kernel.events, [])
                self.assertIsNone(port.child)
                port.handoff_original()
                value.advance()
                self.assertTrue(port.written)
                self.assertIsNone(value.completed_payload)
                clock.value = 19.0  # Keep cleanup grace separate from job deadline.
                port.exited(); self.ticks(value)
                self.assertIsNotNone(port.child.child_receipt)
                self.assertTrue(value.owns_resources)
                self.assertIsNone(value.cleanup)
                self.assertIsNone(value.completed_payload)
                self.assertEqual(port.kernel.events.count("take"), 1)
                self.assertEqual(port.kernel.events.count("reap"), 1)
                before = list(port.kernel.events)
                written = bytes(port.written)
                if cancellation == "stop":
                    value.stop()
                elif cancellation == "deadline":
                    clock.value = 20.0
                elif cancellation == "cleanup_timeout":
                    clock.value = 26.0
                elif cancellation == "owner_loss":
                    port.app_owner = core.OwnerState.LOST
                port.pipes_released = True
                value.advance()
                if cancellation == "cleanup_timeout":
                    self.assertTrue(value.cleanup_failed and value.owns_resources)
                    self.assertIsNone(value.cleanup)
                    self.assertIsNone(value.completed_payload)
                    self.assertEqual(port.kernel.events, before)
                    value.advance()  # No automatic recovery after grace expires.
                    self.assertIsNone(value.cleanup)
                    self.assertTrue(value.retry_cleanup())
                    value.advance()
                self.assertIsNotNone(value.cleanup)
                self.assertEqual(value.completed_payload is not None, cancellation is None)
                self.assertFalse(value.owns_resources)
                self.assertEqual(port.kernel.events, before)
                self.assertEqual(bytes(port.written), written)
                self.assertEqual((port.starts, port.provider.allocations,
                                  port.provider.initializations), (1, 1, 1))

    def test_initialized_constructor_cannot_dispatch_before_independent_binding(self):
        for failure in ("lost", "foreign_identity", "nonexclusive"):
            with self.subTest(failure=failure):
                port, clock = ConstructorPipePort(), Clock()
                value = core.OwnershipCore(port, clock=clock, deadline=20)
                value.feed(request() + frame("eof")); value.advance()
                port.lane.drain()
                self.assertTrue(port.attempt.initialized and port.attempt.settled)
                self.assertFalse(port.attempt.failed or port.attempt.aborted)
                self.assertIs(port.attempt.original_handle, port.kernel.handle)
                self.ticks(value, 3)
                self.assertEqual(port.written, bytearray())
                self.assertEqual(port.kernel.events, [])
                if failure == "lost":
                    port.kernel.state = core.ChildState.LOST
                elif failure == "foreign_identity":
                    port.kernel.foreign_identity = True
                else:
                    port.kernel.exclusive = False
                with self.assertRaises(core.OwnershipLost):
                    port.handoff_original()
                self.ticks(value)
                self.assertTrue(value.ownership_lost and value.owns_resources)
                self.assertIsNone(value.cleanup)
                self.assertIsNone(value.completed_payload)
                self.assertEqual(port.written, bytearray())
                self.assertEqual(port.releases, 0)
                self.assertEqual((port.starts, port.provider.allocations,
                                  port.provider.initializations), (1, 1, 1))
                before = list(port.kernel.events)
                self.assertFalse(any(event in before for event in
                                     ("term", "final", "reap", "mark")))
                port.kernel.state = core.ChildState.LIVE
                port.kernel.foreign_identity = False
                port.kernel.exclusive = True
                self.assertFalse(port.child.retry_operation())
                self.assertFalse(value.retry_cleanup())
                self.ticks(value)
                self.assertIs(port.attempt.original_handle, port.kernel.handle)
                self.assertEqual(port.kernel.events, before)
                self.assertEqual(port.written, bytearray())
                self.assertEqual(port.releases, 0)
                self.assertIsNone(port.child.child_receipt)
                self.assertIsNone(value.cleanup)
                self.assertIsNone(value.completed_payload)

    def test_consumed_constructor_status_cannot_recover_child_authority(self):
        for cancellation in ("stop", "owner_loss", "deadline"):
            for marker, state in ((17, core.ChildState.EXITED),
                                  (sys.maxsize, core.ChildState.EXITED),
                                  (None, core.ChildState.LOST)):
                with self.subTest(cancellation=cancellation, marker=marker, state=state):
                    port, clock = ConstructorPipePort(), Clock()
                    value = core.OwnershipCore(port, clock=clock, deadline=20)
                    value.feed(request() + frame("eof")); value.advance()

                    def fail_after_wait():
                        port.kernel.handle.returncode = marker
                        # LOST is explicit fake kernel evidence, not inferred from None.
                        port.kernel.state = state
                        if cancellation == "stop":
                            value.stop()
                        elif cancellation == "owner_loss":
                            port.app_owner = core.OwnerState.LOST
                        else:
                            clock.value = 20.0

                    port.provider.on_initialize = fail_after_wait
                    port.provider.failure = True
                    port.lane.drain()
                    self.assertTrue(port.attempt.failed and port.attempt.settled)
                    self.assertFalse(port.attempt.aborted)
                    self.assertIs(port.attempt.original_handle, port.kernel.handle)
                    self.assertIsInstance(port.attempt.observation(), core.StartupPending)
                    value.advance()
                    self.assertEqual(port.kernel.events, [])
                    with self.assertRaises(core.OwnershipLost):
                        port.handoff_original()
                    self.ticks(value)
                    self.assertTrue(value.ownership_lost and value.owns_resources)
                    self.assertIsNone(value.cleanup)
                    self.assertIsNone(value.completed_payload)
                    self.assertEqual(port.written, bytearray())
                    self.assertEqual(port.releases, 0)
                    self.assertEqual((port.starts, port.provider.allocations,
                                      port.provider.initializations), (1, 1, 1))
                    original_bridge = port.child
                    before = list(port.kernel.events)
                    self.assertFalse(any(event in before for event in
                                         ("term", "final", "reap", "mark")))
                    port.kernel.handle.returncode = None
                    port.kernel.state = core.ChildState.LIVE
                    with self.assertRaises(AssertionError):
                        port.handoff_original()
                    self.assertIs(port.child, original_bridge)
                    self.assertIs(port.attempt.original_handle, port.kernel.handle)
                    self.assertFalse(port.child.retry_operation())
                    self.assertFalse(value.retry_cleanup())
                    self.ticks(value)
                    self.assertEqual(port.kernel.events, before)
                    self.assertEqual(port.written, bytearray())
                    self.assertIsNone(value.completed_payload)
                    self.assertIsNone(port.child.child_receipt)
                    self.assertIsNone(value.cleanup)
                    self.assertEqual(port.releases, 0)

    def test_entered_constructor_failure_retains_original_through_guard_mark_recovery(self):
        port, clock = ConstructorPipePort(), Clock()
        value = core.OwnershipCore(port, clock=clock, deadline=20)
        value.feed(request() + frame("eof")); value.advance()
        port.provider.on_initialize = value.stop
        port.provider.failure = True
        port.lane.drain()
        self.assertIs(port.attempt.original_handle, port.kernel.handle)
        self.assertTrue(port.attempt.failed)
        self.assertFalse(port.attempt.aborted)
        value.advance()
        self.assertFalse(value.cleanup_failed)
        self.assertIsNone(value.cleanup)
        self.assertEqual(port.kernel.events, [])
        port.handoff_original(); port.exited(); port.kernel.mark_writes = False
        self.ticks(value)
        self.assertTrue(value.cleanup_failed)
        self.assertEqual(port.kernel.events.count("reap"), 1)
        before = list(port.kernel.events)
        port.kernel.mark_writes = True
        self.assertTrue(port.child.retry_mark())
        self.assertTrue(value.retry_cleanup()); self.ticks(value)
        self.assertIsNotNone(value.cleanup)
        self.assertIsNone(value.completed_payload)
        self.assertEqual(port.written, bytearray())
        self.assertEqual(port.starts, 1)
        self.assertEqual(port.provider.allocations, 1)
        self.assertEqual(port.provider.initializations, 1)
        self.assertEqual(port.kernel.events.count("take"), 1)
        self.assertEqual(port.kernel.events.count("reap"), 1)
        self.assertTrue(all(event in ("mark", "readmark")
                            for event in port.kernel.events[len(before):]))

    def test_deferred_handoff_does_not_borrow_child_authority_before_creation_settles(self):
        port, clock = DeferredPipePort(), Clock()
        value = core.OwnershipCore(port, clock=clock, deadline=20)
        value.feed(request() + frame("eof"))
        self.ticks(value, 3)
        self.assertFalse(value.cleanup_failed or value.ownership_lost)
        self.assertEqual(port.kernel.events, [])
        self.assertEqual(port.written, bytearray())
        self.assertEqual(port.releases, 0)
        self.assertIsNone(value.cleanup)
        port.handoff()
        value.advance()
        self.assertTrue(port.written)
        port.exited(); self.ticks(value)
        self.assertIsNotNone(value.cleanup)
        self.assertIsNotNone(value.completed_payload)
        self.assertEqual(port.starts, 1)
        self.assertEqual(port.kernel.events.count("take"), 1)
        self.assertEqual(port.kernel.events.count("reap"), 1)

    def test_owner_loss_before_handoff_retains_same_attempt_through_mark_recovery(self):
        port, clock = DeferredPipePort(), Clock()
        value = core.OwnershipCore(port, clock=clock, deadline=20)
        value.feed(request() + frame("eof")); value.advance()
        port.app_owner = core.OwnerState.LOST
        self.ticks(value, 2)
        self.assertTrue(value.owner_lost)
        self.assertFalse(value.ownership_lost or value.cleanup_failed)
        self.assertEqual(port.kernel.events, [])
        self.assertEqual(port.releases, 0)
        port.handoff(); port.exited(); port.kernel.mark_writes = False
        self.ticks(value)
        self.assertTrue(value.cleanup_failed)
        self.assertEqual(port.child.confirmed_exit_code, 0)
        before = list(port.kernel.events)
        port.kernel.mark_writes = True
        self.assertTrue(port.child.retry_mark())
        self.assertTrue(value.retry_cleanup())
        self.ticks(value)
        self.assertIsNotNone(value.cleanup)
        self.assertIsNone(value.completed_payload)
        self.assertEqual(port.written, bytearray())
        self.assertEqual(port.starts, 1)
        self.assertEqual(port.kernel.events.count("take"), 1)
        self.assertEqual(port.kernel.events.count("reap"), 1)
        self.assertTrue(all(event in ("mark", "readmark") for event in port.kernel.events[len(before):]))

    def test_lost_app_owner_preserves_owned_child_mark_recovery(self):
        value, port, unused = self.make()
        port.app_owner = core.OwnerState.LOST
        port.kernel.mark_writes = False
        port.exited()
        self.ticks(value)
        self.assertTrue(value.owner_lost)
        self.assertFalse(value.ownership_lost)
        self.assertTrue(value.cleanup_failed)
        self.assertEqual(port.kernel.events.count("reap"), 1)
        self.assertIsNone(value.cleanup)
        before = list(port.kernel.events)
        port.app_owner = core.OwnerState.CURRENT
        port.kernel.mark_writes = True
        self.assertTrue(port.child.retry_mark())
        self.assertTrue(value.retry_cleanup())
        self.ticks(value)
        self.assertIsNotNone(value.cleanup)
        self.assertIsNone(value.completed_payload)
        self.assertTrue(value.owner_lost)
        self.assertEqual(port.starts, 1)
        self.assertTrue(all(e in ("readmark", "mark") for e in port.kernel.events[len(before):]))
        self.assertEqual(port.kernel.events.count("reap"), 1)

    def test_end_to_end_core_and_guard_zero_nonzero_signal_exit(self):
        for code in (0, 7, -15):
            with self.subTest(code=code):
                value, port, unused = self.make()
                port.exited(code)
                self.ticks(value)
                self.assertIsNotNone(value.cleanup)
                self.assertEqual(value.observation.exit_code, code)
                self.assertEqual(port.child.confirmed_exit_code, code)
                self.assertIsNotNone(port.child.child_receipt)
                self.assertEqual(value.completed_payload is not None, code == 0)
                self.assertFalse(value.cleanup.native_verified or value.cleanup.grants_execution)
                self.assertEqual(port.kernel.events.count("reap"), 1)
                self.assertEqual(port.starts, 1)
                port.kernel.handle.finalize()
                self.assertEqual(port.kernel.handle.finalizer_waits, 0)

    def test_pending_reap_is_not_confirmed_reap_or_mark(self):
        value, port, unused = self.make()
        port.exited(); port.kernel.pending.add("reap")
        self.ticks(value)
        self.assertIsNone(value.cleanup)
        self.assertIsNone(port.child.confirmed_exit_code)
        self.assertNotIn("mark", port.kernel.events)
        self.assertFalse(value.cleanup_failed)
        port.kernel.pending.clear()
        self.ticks(value)
        self.assertIsNotNone(value.cleanup)
        self.assertEqual(port.kernel.events.count("mark"), 1)

    def test_confirmed_reap_pending_mark_is_never_reported_would_block(self):
        value, port, unused = self.make()
        port.exited(); port.kernel.mark_writes = False
        self.ticks(value)
        self.assertEqual(port.child.confirmed_exit_code, 0)
        self.assertTrue(value.cleanup_failed)
        self.assertTrue(value.owns_resources)
        self.assertIsNone(value.cleanup)
        self.assertTrue(port.child.requires_mark_recovery)
        before = list(port.kernel.events)
        self.assertTrue(value.retry_cleanup())  # Core alone cannot retry guard.
        value.advance()
        self.assertTrue(value.cleanup_failed)
        self.assertEqual(port.kernel.events, before)
        port.kernel.mark_writes = True
        self.assertTrue(port.child.retry_mark())
        self.assertTrue(value.retry_cleanup())
        self.ticks(value)
        self.assertIsNotNone(value.cleanup)
        self.assertTrue(all(e in ("readmark", "mark") for e in port.kernel.events[len(before):]))
        self.assertEqual(port.kernel.events.count("reap"), 1)

    def test_mark_and_read_errors_after_reap_require_only_mark_recovery(self):
        for failure in ("mark", "readmark"):
            for code in (0, 3, -9):
                with self.subTest(failure=failure, code=code):
                    value, port, unused = self.make()
                    port.exited(code)
                    port.kernel.failures[failure] = RuntimeError("PRIVATE")
                    self.ticks(value)
                    self.assertTrue(value.cleanup_failed)
                    self.assertEqual(port.child.confirmed_exit_code, code)
                    self.assertFalse(value.ownership_lost)
                    before = list(port.kernel.events)
                    port.kernel.failures.clear()
                    self.assertTrue(port.child.retry_mark())
                    self.assertTrue(value.retry_cleanup())
                    self.ticks(value)
                    self.assertIsNotNone(value.cleanup)
                    self.assertTrue(all(e in ("readmark", "mark") for e in port.kernel.events[len(before):]))
                    self.assertEqual(port.kernel.events.count("reap"), 1)

    def test_postmark_readback_error_is_not_another_reap(self):
        value, port, unused = self.make()
        port.exited()
        def fail_readback():
            port.kernel.failures["readmark"] = RuntimeError("readback failed")
        port.kernel.hooks["mark"] = fail_readback
        self.ticks(value)
        self.assertTrue(value.cleanup_failed)
        self.assertEqual(port.child.confirmed_exit_code, 0)
        before = list(port.kernel.events)
        port.kernel.failures.clear(); port.kernel.hooks.clear()
        self.assertTrue(port.child.retry_mark())
        self.assertEqual(port.kernel.events[len(before):], ["readmark"])
        self.assertTrue(value.retry_cleanup())
        self.ticks(value)
        self.assertIsNotNone(value.cleanup)

    def test_child_receipt_does_not_confirm_pipe_or_supervisor_release(self):
        value, port, unused = self.make()
        port.pipes_released = False
        port.exited(); self.ticks(value)
        self.assertIsNotNone(port.child.child_receipt)
        self.assertIsNone(value.cleanup)
        self.assertTrue(value.owns_resources)
        self.assertIsNone(value.completed_payload)
        before = list(port.kernel.events)
        port.pipes_released = True
        value.advance()
        self.assertIsNotNone(value.cleanup)
        self.assertEqual(port.kernel.events, before)

    def test_failed_signal_requires_bridge_retry_before_core_retry(self):
        value, port, unused = self.make()
        port.exited(); port.kernel.failures["term"] = RuntimeError("uncertain TERM")
        value.advance()
        self.assertTrue(value.cleanup_failed)
        before = list(port.kernel.events)
        port.kernel.failures.clear()
        self.assertTrue(value.retry_cleanup())
        value.advance()
        self.assertTrue(value.cleanup_failed)
        self.assertEqual(port.kernel.events, before)
        self.assertTrue(port.child.retry_operation())
        self.assertTrue(value.retry_cleanup())
        self.ticks(value)
        self.assertIsNotNone(value.cleanup)
        self.assertEqual(port.kernel.events.count("reap"), 1)

    def test_final_signal_error_and_pending_ack_do_not_reap_early(self):
        for error in (False, True):
            value, port, unused = self.make()
            port.exited()
            if error: port.kernel.failures["final"] = RuntimeError("uncertain final")
            else: port.kernel.pending.add("final")
            self.ticks(value)
            self.assertNotIn("reap", port.kernel.events)
            self.assertIsNone(value.cleanup)
            if error:
                self.assertTrue(value.cleanup_failed)
                port.kernel.failures.clear()
                self.assertTrue(port.child.retry_operation())
                self.assertTrue(value.retry_cleanup())
            else:
                self.assertFalse(value.cleanup_failed)
                port.kernel.pending.clear()
            self.ticks(value)
            self.assertIsNotNone(value.cleanup)
            self.assertEqual(port.kernel.events.count("reap"), 1)

    def test_pending_explicit_mark_retry_does_not_resume_core_or_query_child(self):
        value, port, unused = self.make()
        port.exited(); port.kernel.mark_writes = False
        self.ticks(value)
        before = list(port.kernel.events)
        self.assertFalse(port.child.retry_mark())
        self.assertTrue(value.cleanup_failed)
        self.assertTrue(port.child.requires_mark_recovery)
        self.assertTrue(all(e in ("mark", "readmark") for e in port.kernel.events[len(before):]))
        self.assertEqual(port.kernel.events.count("reap"), 1)
        port.kernel.mark_writes = True
        self.assertTrue(port.child.retry_mark())
        self.assertTrue(value.retry_cleanup())
        self.ticks(value)
        self.assertIsNotNone(value.cleanup)

    def test_loss_after_confirmed_reap_has_priority_over_actual_exit(self):
        value, port, unused = self.make()
        port.exited()
        port.kernel.hooks["mark"] = lambda: setattr(port.context, "thread", object())
        self.ticks(value)
        self.assertTrue(port.kernel.reaped)
        self.assertTrue(value.ownership_lost)
        self.assertTrue(port.child.ownership_lost)
        self.assertIsNone(value.cleanup)
        self.assertIsNone(port.child.child_receipt)
        self.assertFalse(port.child.retry_operation())
        self.assertFalse(value.retry_cleanup())
        before = list(port.kernel.events)
        with self.assertRaises(core.OwnershipLost): port.child.retry_mark()
        self.assertEqual(port.kernel.events, before)

    def test_foreign_stale_copied_or_reused_proof_never_dispatches(self):
        for mode in ("foreign", "stale", "copy", "reuse"):
            value, port, unused = self.make()
            child = port.child
            proof = child.observe_owned_child()
            if mode == "foreign": proof = core.OwnedProof(object(), proof.state, proof.exit_code)
            if mode == "stale": child.observe_owned_child()
            if mode == "copy": proof = dataclasses.replace(proof)
            if mode == "reuse": child.signal_owned_group(proof, final=False)
            before = list(port.kernel.events)
            with self.assertRaises(core.OwnershipLost): child.signal_owned_group(proof, final=False)
            self.assertEqual(port.kernel.events, before)
            self.assertTrue(child.ownership_lost)
            self.assertFalse(child.retry_operation())

    def test_pending_signal_consumes_proof_requires_fresh_observation(self):
        value, port, unused = self.make()
        port.kernel.pending.add("term")
        child = port.child
        proof = child.observe_owned_child()
        self.assertFalse(child.signal_owned_group(proof, final=False))
        port.kernel.pending.clear()
        self.assertTrue(child.signal_owned_group(child.observe_owned_child(), final=False))

    def test_reentrant_bridge_call_cannot_duplicate_kernel_authority(self):
        value, port, unused = self.make()
        refused = []
        def reenter():
            try: port.child.observe_owned_child()
            except guard.GuardRefused: refused.append(True)
        for name in ("inspect", "term", "final", "reap", "mark", "readmark"):
            port.kernel.hooks[name] = reenter
        port.exited(); self.ticks(value)
        self.assertTrue(refused)
        self.assertIsNotNone(value.cleanup)
        self.assertEqual(port.kernel.events.count("term"), 1)
        self.assertEqual(port.kernel.events.count("final"), 1)
        self.assertEqual(port.kernel.events.count("reap"), 1)

    def test_uncaught_reentry_is_observed_and_requires_explicit_recovery(self):
        value, port, unused = self.make()
        port.exited(); port.kernel.hooks["term"] = port.child.observe_owned_child
        value.advance()
        self.assertTrue(value.cleanup_failed)
        port.kernel.hooks.clear()
        self.assertTrue(port.child.retry_operation())
        self.assertTrue(value.retry_cleanup())
        self.ticks(value)
        self.assertIsNotNone(value.cleanup)

    def test_prestart_stop_uses_independent_inert_port_release(self):
        port, clock = PipePort(), Clock()
        value = core.OwnershipCore(port, clock=clock, deadline=20)
        value.feed(request() + frame("eof") + frame("stop"))
        port.pipes_released = False
        value.advance()
        self.assertIsNone(value.cleanup)
        self.assertIsNone(port.child)
        self.assertEqual(port.kernel.events, [])
        port.pipes_released = True
        value.advance()
        self.assertIsNotNone(value.cleanup)
        self.assertFalse(value.cleanup.started)
        self.assertEqual(port.starts, 0)

    def test_bridge_cannot_claim_child_release_before_binding(self):
        lock, context = Lock(), Context()
        kernel = Kernel(lock)
        capability = guard.FixedLaunchAuthority(kernel=kernel, context=context, reaper_lock=lock).issue()
        child = bridge.ChildOperationBridge(capability, owner=object())
        with self.assertRaises(guard.GuardRefused): child.release_child()
        self.assertIsNone(child.child_receipt)
        self.assertEqual(kernel.events, [])

    def test_handoff_capability_cannot_be_borrowed_by_another_bridge(self):
        lock, context = Lock(), Context()
        kernel = Kernel(lock)
        capability = guard.FixedLaunchAuthority(kernel=kernel, context=context, reaper_lock=lock).issue()
        bridge.ChildOperationBridge(capability, owner=object())
        with self.assertRaises(guard.GuardRefused):
            bridge.ChildOperationBridge(capability, owner=object())
        self.assertEqual(kernel.events, [])

    def test_busy_prebind_and_postadoption_inspect_error_recover_without_reborrow(self):
        for before_adoption in (True, False):
            port, clock = PipePort(), Clock()
            value = core.OwnershipCore(port, clock=clock, deadline=20)
            value.feed(request() + frame("eof"))
            if before_adoption: port.lock.blocked = True
            else: port.kernel.failures["inspect"] = RuntimeError("temporary inspect")
            value.advance()
            self.assertTrue(value.cleanup_failed)
            before = port.kernel.events.count("take")
            port.lock.blocked = False; port.kernel.failures.clear()
            self.assertTrue(port.child.retry_operation())
            if before_adoption: port.child.bind()
            self.assertEqual(port.kernel.events.count("take"), 1)
            if not before_adoption: self.assertEqual(before, 1)
            port.exited()
            self.assertTrue(value.retry_cleanup())
            self.ticks(value)
            self.assertIsNotNone(value.cleanup)
            self.assertEqual(port.starts, 1)


if __name__ == "__main__":
    unittest.main()

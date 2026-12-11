# SPDX-License-Identifier: MPL-2.0
# Copyright 2026 Arpit Sinha
"""Pure fake kernel/context/lock/finalizer tests. No processes are launched."""
import dataclasses
import unittest

import python_syntax_child_guard as guard
from python_syntax_supervisor_core import ChildState, OwnershipLost


class Context(guard.ExecutionContext):
    def __init__(self):
        self.process, self.thread = object(), object()
        self.hook = None

    def current(self):
        if self.hook:
            self.hook()
        return guard.CreatorContext(self.process, self.thread)


class Lock(guard.ReaperLock):
    def __init__(self):
        self.held = self.blocked = False
        self.events = []
        self.release_error = False

    def try_acquire(self):
        self.events.append("acquire")
        if self.blocked:
            return False
        if self.held:
            raise AssertionError("Reentrant lock acquire")
        self.held = True
        return True

    def release(self):
        self.events.append("unlock")
        if self.release_error:
            raise RuntimeError("uncertain lock")
        self.held = False


class Handle:
    def __init__(self):
        self.returncode = None
        self.finalizer_waits = 0

    def finalize(self):
        if self.returncode is None:
            self.finalizer_waits += 1


class Kernel(guard.FixedChildKernel):
    def __init__(self, lock):
        self.lock = lock
        self.handle, self.identity = Handle(), object()
        self.state, self.code = ChildState.LIVE, 0
        self.group = self.exclusive = True
        self.claimed = self.reaped = False
        self.events = []
        self.failures, self.hooks = {}, {}
        self.pending = set()
        self.mark_writes = True
        self.wrong_reap = None
        self.foreign_identity = False

    def event(self, name, handle=None):
        if not self.lock.held:
            raise AssertionError("Kernel operation outside sole-reaper lock")
        if handle is not None and handle is not self.handle:
            raise AssertionError("Original strong handle was replaced")
        self.events.append(name)
        if name in self.hooks:
            self.hooks[name]()
        if name in self.failures:
            raise self.failures[name]

    def take_fixed_launch(self, owner):
        self.event("take")
        if self.claimed or not self.exclusive:
            raise OwnershipLost("borrowed/reused launch")
        self.claimed = True
        return guard.LaunchBinding(owner, self.handle, self.identity, True)

    def inspect_owned(self, handle):
        self.event("inspect", handle)
        if self.reaped:
            raise AssertionError("Query after reap could target reused identifier")
        return guard.ChildSnapshot(object() if self.foreign_identity else self.identity,
                                   self.state, self.group,
                                   self.code if self.state is ChildState.EXITED else None,
                                   self.handle.returncode)

    def validate(self, snapshot):
        if (self.reaped or self.state is ChildState.LOST or not self.group
                or self.foreign_identity or snapshot.identity is not self.identity):
            raise OwnershipLost("atomic ownership loss")

    def signal_term(self, handle, snapshot):
        self.event("term", handle); self.validate(snapshot)
        return "term" not in self.pending

    def signal_final(self, handle, snapshot):
        self.event("final", handle); self.validate(snapshot)
        return "final" not in self.pending

    def reap_owned(self, handle, snapshot):
        self.event("reap", handle); self.validate(snapshot)
        if "reap" in self.pending:
            return None
        if self.state is not ChildState.EXITED:
            raise OwnershipLost("Not exited")
        self.reaped = True
        if self.wrong_reap is not None:
            return self.wrong_reap
        return guard.ReapConfirmation(self.identity, self.code)

    def read_returncode(self, handle):
        self.event("readmark", handle)
        return handle.returncode

    def mark_returncode(self, handle, code):
        self.event("mark", handle)
        if not self.reaped or code != self.code:
            raise AssertionError("Invented returncode")
        if self.mark_writes:
            handle.returncode = code


class GuardTests(unittest.TestCase):
    def make(self, bind=True):
        lock, context = Lock(), Context()
        kernel = Kernel(lock)
        authority = guard.FixedLaunchAuthority(kernel=kernel, context=context, reaper_lock=lock)
        capability = authority.issue()
        value = guard.ChildGuard(capability)
        if bind:
            value.bind()
        return value, kernel, context, lock, authority, capability

    def final_ready(self, value, kernel):
        kernel.state = ChildState.EXITED
        value.signal_term(value.observe())
        value.signal_final(value.observe())

    def test_known_reap_mark_readback_prevents_finalizer_wait(self):
        value, kernel, unused, lock, _, _ = self.make()
        self.final_ready(value, kernel)
        receipt = value.reap(value.observe())
        self.assertEqual(receipt.exit_code, 0)
        self.assertFalse(receipt.native_verified or receipt.grants_execution)
        self.assertTrue(value.reap_confirmed)
        self.assertFalse(value.retains_handle)
        self.assertLess(kernel.events.index("final"), kernel.events.index("reap"))
        self.assertLess(kernel.events.index("reap"), kernel.events.index("mark"))
        self.assertEqual(kernel.events.count("reap"), 1)
        kernel.handle.finalize()
        self.assertEqual(kernel.handle.finalizer_waits, 0)
        self.assertFalse(lock.held)
        with self.assertRaises(dataclasses.FrozenInstanceError): receipt.exit_code = 2

    def test_confirmed_exit_distinguishes_pending_reap_from_pending_mark(self):
        for code in (0, 7, -9):
            with self.subTest(code=code):
                value, kernel, _, _, _, _ = self.make()
                kernel.code = code
                self.assertIsNone(value.confirmed_exit_code)
                self.final_ready(value, kernel)
                self.assertIsNone(value.confirmed_exit_code)
                kernel.pending.add("reap")
                self.assertIsNone(value.reap(value.observe()))
                self.assertIsNone(value.confirmed_exit_code)
                kernel.pending.clear()
                kernel.mark_writes = False
                self.assertIsNone(value.reap(value.observe()))
                self.assertEqual(value.confirmed_exit_code, code)
                self.assertIsNone(value.receipt)
                self.assertTrue(value.retains_handle)
                before = list(kernel.events)
                self.assertEqual(value.confirmed_exit_code, code)
                self.assertEqual(kernel.events, before)
                with self.assertRaises(AttributeError):
                    value.confirmed_exit_code = 42
                kernel.mark_writes = True
                self.assertEqual(value.retry_mark().exit_code, code)
                self.assertEqual(value.confirmed_exit_code, code)
                self.assertEqual(kernel.events.count("reap"), 2)

    def test_binding_retention_distinguishes_busy_lock_from_adopted_failure(self):
        value, kernel, _, lock, _, _ = self.make(bind=False)
        self.assertFalse(value.has_owned_binding)
        lock.blocked = True
        with self.assertRaises(guard.GuardRefused):
            value.bind()
        self.assertFalse(value.has_owned_binding)
        self.assertNotIn("take", kernel.events)
        lock.blocked = False
        kernel.failures["inspect"] = RuntimeError("temporarily unavailable")
        with self.assertRaises(guard.GuardRefused):
            value.bind()
        self.assertTrue(value.has_owned_binding)
        with self.assertRaises(guard.GuardRefused):
            value.bind()
        kernel.failures.clear()
        self.assertTrue(value.retry_operation())
        value.observe()
        self.assertEqual(kernel.events.count("take"), 1)
        self.final_ready(value, kernel)
        value.reap(value.observe())
        self.assertFalse(value.has_owned_binding)

    def test_mandatory_boundaries_and_capability_issuance(self):
        with self.assertRaises(guard.GuardRefused):
            guard.FixedLaunchAuthority(kernel=None, context=Context(), reaper_lock=Lock())
        with self.assertRaises(guard.GuardRefused): guard.ChildGuard(object())
        value, kernel, _, _, authority, capability = self.make()
        with self.assertRaises(guard.GuardRefused): authority.issue()
        with self.assertRaises(guard.GuardRefused): guard.ChildGuard(capability)
        with self.assertRaises(guard.GuardRefused): value.bind()
        self.assertEqual(kernel.events.count("take"), 1)

    def test_fresh_authority_cannot_borrow_an_already_claimed_kernel(self):
        value, kernel, context, lock, _, _ = self.make()
        other = guard.ChildGuard(guard.FixedLaunchAuthority(kernel=kernel, context=context, reaper_lock=lock).issue())
        with self.assertRaises(OwnershipLost): other.bind()
        self.assertTrue(other.ownership_lost)
        self.assertTrue(value.retains_handle)

    def test_borrowed_launch_refused(self):
        value, kernel, _, _, _, _ = self.make(bind=False)
        kernel.exclusive = False
        with self.assertRaises(OwnershipLost): value.bind()
        self.assertTrue(value.ownership_lost)
        self.assertNotIn("inspect", kernel.events)

    def test_creator_context_checked_before_bind_and_each_authority(self):
        for before_bind in (True, False):
            for attribute in ("process", "thread"):
                value, kernel, context, _, _, _ = self.make(bind=not before_bind)
                setattr(context, attribute, object())
                before = list(kernel.events)
                with self.assertRaises(OwnershipLost):
                    value.bind() if before_bind else value.observe()
                self.assertEqual(kernel.events, before)
                self.assertTrue(value.ownership_lost)

    def test_busy_lock_does_not_dispatch_and_can_retry(self):
        value, kernel, _, lock, _, _ = self.make()
        lock.blocked = True
        before = list(kernel.events)
        with self.assertRaises(guard.GuardRefused): value.observe()
        self.assertEqual(kernel.events, before)
        lock.blocked = False
        self.assertEqual(value.observe().state, ChildState.LIVE)

    def test_invalid_truthy_lock_acknowledgement_never_unlocks_or_calls_kernel(self):
        for acknowledgement in (1, object(), "acquired"):
            value, kernel, _, lock, _, _ = self.make(bind=False)
            lock.try_acquire = lambda: acknowledgement
            with self.assertRaises(OwnershipLost): value.bind()
            self.assertEqual(lock.events, [])
            self.assertEqual(kernel.events, [])
            self.assertTrue(value.ownership_lost)

    def test_stale_foreign_and_forged_proofs_refuse_permanently(self):
        for mode in ("stale", "foreign", "copy"):
            value, kernel, _, _, _, _ = self.make()
            proof = value.observe()
            if mode == "stale": value.observe()
            if mode == "foreign": proof = self.make()[0].observe()
            if mode == "copy": proof = dataclasses.replace(proof)
            before = list(kernel.events)
            with self.assertRaises(OwnershipLost): value.signal_term(proof)
            self.assertEqual(kernel.events, before)
            self.assertFalse(value.retry_operation())
            self.assertTrue(value.ownership_lost)

    def test_fresh_waitability_and_group_check_inside_signalling(self):
        for mode in ("group", "lost", "identity", "marked"):
            value, kernel, _, _, _, _ = self.make()
            proof = value.observe()
            if mode == "group": kernel.group = False
            if mode == "lost": kernel.state = ChildState.LOST
            if mode == "identity": kernel.foreign_identity = True
            if mode == "marked": kernel.handle.returncode = 0
            with self.assertRaises(OwnershipLost): value.signal_term(proof)
            self.assertNotIn("term", kernel.events)
            self.assertTrue(value.ownership_lost)

    def test_atomic_loss_after_fresh_inspection_and_restore_never_resumes(self):
        for boundary in ("term", "final", "reap"):
            value, kernel, _, _, _, _ = self.make()
            kernel.state = ChildState.EXITED
            if boundary in ("final", "reap"): value.signal_term(value.observe())
            if boundary == "reap": value.signal_final(value.observe())
            kernel.hooks[boundary] = lambda: setattr(kernel, "group", False)
            with self.assertRaises(OwnershipLost):
                {"term":value.signal_term,"final":value.signal_final,"reap":value.reap}[boundary](value.observe())
            before = list(kernel.events)
            kernel.hooks.clear(); kernel.group = True
            self.assertFalse(value.retry_operation())
            with self.assertRaises(guard.GuardRefused): value.observe()
            self.assertEqual(kernel.events, before)

    def test_final_acknowledgement_must_precede_reap(self):
        value, kernel, _, _, _, _ = self.make()
        kernel.state = ChildState.EXITED
        with self.assertRaises(guard.GuardRefused): value.reap(value.observe())
        value.signal_term(value.observe())
        kernel.pending.add("final")
        self.assertFalse(value.signal_final(value.observe()))
        with self.assertRaises(guard.GuardRefused): value.reap(value.observe())
        kernel.pending.clear()
        self.assertTrue(value.signal_final(value.observe()))
        self.assertIsNotNone(value.reap(value.observe()))

    def test_live_or_pending_reap_does_not_mark(self):
        value, kernel, _, _, _, _ = self.make()
        value.signal_term(value.observe()); value.signal_final(value.observe())
        self.assertIsNone(value.reap(value.observe()))
        self.assertNotIn("reap", kernel.events)
        kernel.state = ChildState.EXITED; kernel.pending.add("reap")
        self.assertIsNone(value.reap(value.observe()))
        self.assertNotIn("mark", kernel.events)
        self.assertTrue(value.retains_handle)
        kernel.pending.clear()
        self.assertIsNotNone(value.reap(value.observe()))

    def test_signal_error_requires_explicit_retry_and_fresh_proof(self):
        value, kernel, _, _, _, _ = self.make()
        kernel.failures["term"] = RuntimeError("PRIVATE")
        with self.assertRaises(guard.GuardRefused) as error: value.signal_term(value.observe())
        self.assertNotIn("PRIVATE", str(error.exception))
        self.assertTrue(value.operation_failed)
        with self.assertRaises(guard.GuardRefused): value.observe()
        kernel.failures.clear()
        self.assertTrue(value.retry_operation())
        self.assertTrue(value.signal_term(value.observe()))

    def test_reap_exception_and_bad_confirmation_never_retry(self):
        for outcome in ("throw", "wrong-code", "wrong-identity", "malformed"):
            value, kernel, _, _, _, _ = self.make()
            self.final_ready(value, kernel)
            if outcome == "throw": kernel.failures["reap"] = RuntimeError("uncertain reap")
            if outcome == "wrong-code": kernel.wrong_reap = guard.ReapConfirmation(kernel.identity, 7)
            if outcome == "wrong-identity": kernel.wrong_reap = guard.ReapConfirmation(object(), 0)
            if outcome == "malformed": kernel.wrong_reap = True
            with self.assertRaises(OwnershipLost): value.reap(value.observe())
            self.assertTrue(value.ownership_lost)
            self.assertTrue(value.retains_handle)
            before = list(kernel.events)
            self.assertFalse(value.retry_operation())
            with self.assertRaises(guard.GuardRefused): value.observe()
            self.assertEqual(kernel.events, before)
            self.assertNotIn("mark", kernel.events)

    def test_mark_failure_retains_original_and_retry_only_marks(self):
        for failure in ("mark", "readmark"):
            value, kernel, _, _, _, _ = self.make()
            self.final_ready(value, kernel)
            kernel.failures[failure] = RuntimeError("PRIVATE")
            with self.assertRaises(guard.GuardRefused): value.reap(value.observe())
            self.assertTrue(value.reap_confirmed)
            self.assertTrue(value.retains_handle)
            self.assertIsNone(value.receipt)
            before = list(kernel.events)
            self.assertFalse(value.retry_operation())
            with self.assertRaises(guard.GuardRefused): value.observe()
            with self.assertRaises(guard.GuardRefused): value.reap(None)
            self.assertEqual(kernel.events, before)
            kernel.failures.clear()
            self.assertIsNotNone(value.retry_mark())
            self.assertEqual(kernel.events.count("reap"), 1)
            self.assertTrue(all(e in ("mark", "readmark") for e in kernel.events[len(before):]))
            kernel.handle.finalize()
            self.assertEqual(kernel.handle.finalizer_waits, 0)

    def test_mark_after_effect_error_recovers_by_readback_without_second_mark(self):
        value, kernel, _, _, _, _ = self.make()
        self.final_ready(value, kernel)
        def marked_then_failed():
            kernel.handle.returncode = kernel.code
            raise RuntimeError("mark acknowledgment uncertain")
        kernel.hooks["mark"] = marked_then_failed
        with self.assertRaises(guard.GuardRefused): value.reap(value.observe())
        kernel.hooks.clear()
        self.assertIsNotNone(value.retry_mark())
        self.assertEqual(kernel.events.count("mark"), 1)
        self.assertEqual(kernel.events.count("reap"), 1)

    def test_unconfirmed_mark_can_retry_but_wrong_nonempty_status_is_loss(self):
        value, kernel, _, _, _, _ = self.make()
        self.final_ready(value, kernel); kernel.mark_writes = False
        self.assertIsNone(value.reap(value.observe()))
        self.assertTrue(value.reap_confirmed)
        self.assertTrue(value.retains_handle)
        kernel.mark_writes = True
        self.assertIsNotNone(value.retry_mark())
        value, kernel, _, _, _, _ = self.make()
        self.final_ready(value, kernel)
        kernel.hooks["mark"] = lambda: setattr(kernel.handle, "returncode", 9)
        kernel.mark_writes = False
        with self.assertRaises(OwnershipLost): value.reap(value.observe())
        self.assertTrue(value.ownership_lost)
        self.assertTrue(value.retains_handle)

    def test_reentrant_callback_cannot_query_or_duplicate_authority(self):
        value, kernel, _, _, _, _ = self.make()
        refused = []
        def reenter():
            try: value.observe()
            except guard.GuardRefused: refused.append(True)
        for name in ("inspect", "term", "final", "reap", "mark", "readmark"):
            kernel.hooks[name] = reenter
        self.final_ready(value, kernel)
        self.assertIsNotNone(value.reap(value.observe()))
        self.assertTrue(refused)
        self.assertEqual(kernel.events.count("term"), 1)
        self.assertEqual(kernel.events.count("final"), 1)
        self.assertEqual(kernel.events.count("reap"), 1)

    def test_uncaught_reentrant_signal_callback_latches_explicit_retry(self):
        value, kernel, _, _, _, _ = self.make()
        kernel.hooks["term"] = value.observe
        with self.assertRaises(guard.GuardRefused): value.signal_term(value.observe())
        self.assertTrue(value.operation_failed)
        kernel.hooks.clear()
        before = list(kernel.events)
        with self.assertRaises(guard.GuardRefused): value.observe()
        self.assertEqual(kernel.events, before)
        self.assertTrue(value.retry_operation())
        self.assertTrue(value.signal_term(value.observe()))

    def test_creator_change_while_marking_keeps_reaped_handle_without_more_queries(self):
        value, kernel, context, _, _, _ = self.make()
        self.final_ready(value, kernel)
        kernel.hooks["mark"] = lambda: setattr(context, "process", object())
        with self.assertRaises(OwnershipLost): value.reap(value.observe())
        self.assertTrue(value.reap_confirmed)
        self.assertTrue(value.retains_handle)
        before = list(kernel.events)
        with self.assertRaises(guard.GuardRefused): value.retry_mark()
        self.assertEqual(kernel.events, before)
        self.assertIsNone(value.receipt)

    def test_changed_exit_and_malformed_snapshot_are_permanent(self):
        for mode in ("changed-exit", "invalid-code", "nonboolean-group"):
            value, kernel, _, _, _, _ = self.make()
            kernel.state = ChildState.EXITED
            value.observe()
            if mode == "changed-exit": kernel.code = 4
            if mode == "invalid-code": kernel.code = True
            if mode == "nonboolean-group": kernel.group = 1
            with self.assertRaises(OwnershipLost): value.observe()
            self.assertTrue(value.ownership_lost)
            self.assertNotIn("term", kernel.events)

    def test_readback_failure_after_mark_retries_readback_only(self):
        value, kernel, _, _, _, _ = self.make()
        self.final_ready(value, kernel)
        def fail_later_read():
            kernel.failures["readmark"] = RuntimeError("readback unavailable")
        kernel.hooks["mark"] = fail_later_read
        with self.assertRaises(guard.GuardRefused): value.reap(value.observe())
        self.assertTrue(value.reap_confirmed)
        self.assertTrue(value.retains_handle)
        before = list(kernel.events)
        kernel.failures.clear(); kernel.hooks.clear()
        self.assertIsNotNone(value.retry_mark())
        self.assertEqual(kernel.events[len(before):], ["readmark"])
        self.assertEqual(kernel.events.count("mark"), 1)
        self.assertEqual(kernel.events.count("reap"), 1)

    def test_context_loss_during_callback_blocks_later_authority(self):
        value, kernel, context, _, _, _ = self.make()
        kernel.hooks["inspect"] = lambda: setattr(context, "thread", object())
        with self.assertRaises(OwnershipLost): value.observe()
        self.assertNotIn("term", kernel.events)
        self.assertTrue(value.ownership_lost)

    def test_context_change_during_unlock_never_confirms_receipt(self):
        value, kernel, context, lock, _, _ = self.make()
        self.final_ready(value, kernel)
        proof = value.observe()
        original = lock.release
        def switch_context():
            original()
            context.thread = object()
        lock.release = switch_context
        with self.assertRaises(OwnershipLost): value.reap(proof)
        self.assertTrue(value.reap_confirmed)
        self.assertTrue(value.retains_handle)
        self.assertIsNone(value.receipt)
        self.assertEqual(kernel.events.count("reap"), 1)

    def test_unlock_failure_never_confirms_release(self):
        value, kernel, _, lock, _, _ = self.make()
        self.final_ready(value, kernel)
        lock.release_error = True
        with self.assertRaises(OwnershipLost): value.reap(value.observe())
        self.assertIsNone(value.receipt)
        self.assertTrue(value.retains_handle)


if __name__ == "__main__":
    unittest.main()

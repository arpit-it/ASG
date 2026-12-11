# SPDX-License-Identifier: MPL-2.0
# Copyright 2026 Arpit Sinha
"""Pure injected-port fixtures; never launches a worker or supplied source."""
import dataclasses
import hashlib
import json
import unittest

import python_syntax_supervisor_core as core
from python_syntax_supervisor_protocol import ProtocolRefused


def frame(kind, **extra):
    return json.dumps({"version": 1, "kind": kind, **extra}, separators=(",", ":")).encode() + b"\n"


def request(source="x = 1\n"):
    files = {"main.py": source}
    raw = json.dumps({"version": 1, "files": files}, separators=(",", ":")).encode()
    return frame("request", request={"version": 1, "files": files,
                 "requestDigest": hashlib.sha256(raw).hexdigest()})


class Clock:
    value = 0.0

    def __call__(self):
        return self.value


class Port(core.FixedWorkerPort):
    def __init__(self):
        super().__init__()
        self.events = []
        self.ready = True
        self.app_owner = None
        self.owner_calls = 0
        self.write_limit = core.IO_CHUNK
        self.written = bytearray()
        self.out, self.err = [], []
        self.state = core.ChildState.LIVE
        self.code = 0
        self.foreign = self.pending_startup = False
        self.closed = self.released = True
        self.reap_ready = True
        self.failures = set()
        self.hooks = {}
        self.reaped = False

    def event(self, name):
        self.events.append(name)
        if name in self.hooks:
            self.hooks[name]()
        if name in self.failures:
            raise RuntimeError("PRIVATE")

    def owner_state(self):
        self.owner_calls += 1
        if "owner" in self.hooks:
            self.hooks["owner"]()
        if "owner" in self.failures:
            raise RuntimeError("PRIVATE")
        return core.OwnerState.CURRENT if self.app_owner is None else self.app_owner

    def start(self):
        self.event("start")

    def startup_ready(self):
        self.event("ready")
        return self.ready

    def write_input(self, data):
        self.event("write")
        count = min(len(data), self.write_limit)
        self.written.extend(data[:count])
        return count

    def close_input(self):
        self.event("close")
        return self.closed

    def read(self, name, queue, limit):
        self.event(name)
        if not queue:
            return None
        value = queue.pop(0)
        if value is None:
            return None
        data, rest = value[:limit], value[limit:]
        if rest:
            queue.insert(0, rest)
        return data

    def read_stdout(self, limit):
        return self.read("stdout", self.out, limit)

    def read_stderr(self, limit):
        return self.read("stderr", self.err, limit)

    def observe_owned_child(self):
        self.event("proof")
        if self.reaped:
            raise core.OwnershipLost("Cannot query after reap")
        if self.pending_startup:
            return core.StartupPending(object() if self.foreign else self._owner)
        return core.OwnedProof(object() if self.foreign else self._owner,
                               self.state, self.code if self.state is core.ChildState.EXITED else None)

    def signal_owned_group(self, proof, *, final):
        self.event("final" if final else "term")
        # Model the mandatory atomic owner/state revalidation inside the port.
        if proof.owner is not self._owner or self.state is core.ChildState.LOST or self.reaped:
            raise core.OwnershipLost("Ownership changed at authority boundary")
        return True

    def reap_owned_child(self, proof):
        self.event("reap")
        if proof.owner is not self._owner or self.state is not core.ChildState.EXITED:
            raise core.OwnershipLost("No owned exited child")
        if not self.reap_ready:
            return None
        self.reaped = True
        return self.code

    def release(self):
        self.event("release")
        return self.released


class CreationLane(core.OwnedCreationLane):
    def __init__(self, mode="queued"):
        self.mode, self.queue = mode, []
        self.on_submit = None
        self.submissions = 0

    def submit(self, work):
        self.submissions += 1
        if self.on_submit: self.on_submit()
        if self.mode == "inline":
            work(); return True
        if self.mode == "reject": return False
        self.queue.append(work)
        if self.mode == "raise": raise RuntimeError("PRIVATE submit")
        if self.mode == "malformed": return object()
        return True

    def drain(self):
        work, self.queue = self.queue, []
        for callback in work: callback()


class ConstructorProvider(core.FixedConstructorProvider):
    def __init__(self):
        self.allocations = self.initializations = 0
        self.original = None
        self.on_allocate = self.on_initialize = None
        self.failure = False

    def allocate(self):
        self.allocations += 1
        self.original = object()
        if self.on_allocate: self.on_allocate()
        return self.original

    def initialize(self, original):
        if original is not self.original: raise AssertionError("Borrowed allocation")
        self.initializations += 1
        if self.on_initialize: self.on_initialize()
        if self.failure: raise RuntimeError("PRIVATE constructor after effect")


class ConstructorPort(Port):
    def __init__(self, mode="queued"):
        super().__init__()
        self.lane, self.provider = CreationLane(mode), ConstructorProvider()
        self.attempt = self.configure_constructor_attempt(self.provider, self.lane)
        self.adopted = False

    def start(self):
        self.event("start")
        self.attempt.start()

    def startup_ready(self):
        self.event("ready")
        if self.attempt.failed and not self.adopted:
            raise RuntimeError("Startup uncertain")
        return self.attempt.initialized and self.adopted

    def observe_owned_child(self):
        if self.adopted:
            return super().observe_owned_child()
        self.event("startup-observation")
        return self.attempt.observation()

    def release(self):
        if not self.attempt.settled: raise AssertionError("Queue still owns attempt")
        return super().release()


class CoreTests(unittest.TestCase):
    def make(self, source="x = 1\n", eof=True):
        port, clock = Port(), Clock()
        instance = core.OwnershipCore(port, clock=clock, deadline=20)
        instance.feed(request(source) + (frame("eof") if eof else b""))
        return instance, port, clock

    def exited(self, port):
        port.state = core.ChildState.EXITED
        port.out.extend([b'{"status":"parsed"}\n', b""])
        port.err.append(b"")

    def settle(self, instance, count=12):
        for unused in range(count):
            instance.advance()

    def constructor(self, mode="queued"):
        port, clock = ConstructorPort(mode), Clock()
        value = core.OwnershipCore(port, clock=clock, deadline=20)
        value.feed(request() + frame("eof"))
        return value, port, clock

    def test_creation_permit_during_owner_probe_keeps_owner_loop_state(self):
        value, port, clock = self.constructor()
        value._last_time = 1.0
        clock.value = 2.0
        permits = []
        def overlap():
            port.hooks.pop("owner")
            permits.append(value._constructor_permitted())
            self.assertEqual(value._last_time, 1.0)
        port.hooks["owner"] = overlap
        value._check_owner()
        self.assertEqual(permits, [True])
        self.assertFalse(value.owner_lost)
        self.assertIsNone(value.reason)

    def test_creation_permit_refuses_uncertain_owner_clock_and_revocation(self):
        for state in (core.OwnerState.LOST, core.OwnerState.UNAVAILABLE, True):
            with self.subTest(owner=state):
                value, port, clock = self.constructor()
                port.app_owner = state
                self.assertFalse(value._constructor_permitted())
                self.assertIsNone(value.reason)
        for sample in (True, float("nan"), float("inf"), -1.0, 20.0):
            with self.subTest(clock=sample):
                value, port, clock = self.constructor()
                value._last_time = 0.0
                clock.value = sample
                self.assertFalse(value._constructor_permitted())
                self.assertEqual(value._last_time, 0.0)
                self.assertIsNone(value.reason)
        for flag in ("_stopped", "_owner_lost", "_ownership_lost"):
            with self.subTest(flag=flag):
                value, port, clock = self.constructor()
                setattr(value, flag, True)
                self.assertFalse(value._constructor_permitted())
        value, port, clock = self.constructor()
        port.hooks["owner"] = value.stop
        self.assertFalse(value._constructor_permitted())
        self.assertTrue(port.attempt.aborted)

    def test_constructor_attempt_is_inert_and_retains_handle_before_initialize(self):
        value, port, unused = self.constructor()
        self.assertEqual(port.provider.allocations, 0)
        self.assertEqual(port.lane.submissions, 0)
        value.advance()
        self.assertIsNone(port.attempt.original_handle)
        self.assertFalse(port.attempt.settled)
        def during_initialize():
            self.assertIs(port.attempt.original_handle, port.provider.original)
            value.advance()  # Constructor lane interleaving, no real thread.
            self.assertIsNone(value.cleanup)
            self.assertNotIn("term", port.events)
        port.provider.on_initialize = during_initialize
        port.lane.drain()
        self.assertTrue(port.attempt.initialized)
        self.assertTrue(port.attempt.settled)
        port.adopted = True; value.advance()
        self.exited(port); self.settle(value)
        self.assertIsNotNone(value.cleanup)
        self.assertEqual(port.provider.initializations, 1)

    def test_queued_stop_aborts_but_release_waits_for_actual_callback_drain(self):
        value, port, unused = self.constructor()
        value.advance(); value.stop(); value.advance()
        self.assertTrue(port.attempt.aborted)
        marker = port.attempt.observation()
        self.assertIs(type(marker), core.StartupAborted)
        self.assertFalse(marker.grants_execution or marker.confirms_cleanup)
        with self.assertRaises(dataclasses.FrozenInstanceError): marker.owner = object()
        self.assertFalse(port.attempt.settled)
        self.assertNotIn("release", port.events)
        port.lane.drain(); value.advance()
        self.assertIsNotNone(value.cleanup)
        self.assertFalse(value.cleanup.started)
        self.assertEqual(port.provider.allocations, 0)
        self.assertEqual(port.events.count("start"), 1)

    def test_reentrant_submit_stop_and_late_duplicate_callbacks_are_inert(self):
        value, port, unused = self.constructor()
        port.lane.on_submit = value.stop
        value.advance()
        callback = port.lane.queue[0]
        self.assertTrue(port.attempt.aborted)
        self.assertFalse(port.attempt.settled)
        callback(); callback()
        value.advance()
        self.assertIsNotNone(value.cleanup)
        self.assertEqual(port.provider.allocations, 0)
        self.assertEqual(port.provider.initializations, 0)
        self.assertEqual(port.lane.submissions, 1)

    def test_unknown_submit_settlement_is_not_synthetic_completion(self):
        for mode in ("raise", "malformed"):
            value, port, unused = self.constructor(mode)
            value.advance(); self.settle(value, 2)
            self.assertTrue(port.attempt.aborted)
            self.assertFalse(port.attempt.settled)
            self.assertIsNone(value.cleanup)
            self.assertNotIn("release", port.events)
            port.lane.drain(); value.advance()
            self.assertIsNotNone(value.cleanup)
            self.assertEqual(port.provider.allocations, 0)

    def test_inline_before_ack_and_positive_noqueue_rejection_never_initialize(self):
        for mode in ("inline", "reject"):
            value, port, unused = self.constructor(mode)
            value.advance()
            self.assertTrue(port.attempt.aborted and port.attempt.settled)
            self.assertIsNotNone(value.cleanup)
            self.assertEqual(port.provider.allocations, 0)
            self.assertEqual(port.provider.initializations, 0)

    def test_constructor_entry_failure_retains_original_and_is_never_aborted(self):
        value, port, unused = self.constructor()
        value.advance(); port.provider.failure = True; port.lane.drain()
        self.assertTrue(port.attempt.failed and port.attempt.settled)
        self.assertFalse(port.attempt.aborted)
        self.assertIs(port.attempt.original_handle, port.provider.original)
        value.advance()
        self.assertTrue(value.cleanup_failed)
        self.assertIsNone(value.cleanup)
        port.adopted = True; self.exited(port)
        self.assertTrue(value.retry_cleanup()); self.settle(value)
        self.assertIsNotNone(value.cleanup)
        self.assertEqual(port.provider.initializations, 1)
        self.assertEqual(port.events.count("reap"), 1)

    def test_stop_during_initializer_retains_late_success_for_cleanup(self):
        value, port, unused = self.constructor()
        value.advance()
        def stop_inside():
            value.stop(); value.advance()
            self.assertFalse(port.attempt.aborted)
            self.assertFalse(port.attempt.settled)
            self.assertIsNone(value.cleanup)
        port.provider.on_initialize = stop_inside
        port.lane.drain()
        self.assertTrue(port.attempt.initialized)
        port.adopted = True; self.exited(port); self.settle(value)
        self.assertIsNotNone(value.cleanup)
        self.assertIsNone(value.completed_payload)
        self.assertNotIn("write", port.events)

    def test_owner_and_deadline_permit_prevent_entry_even_after_submit_ack(self):
        for phase in ("owner", "deadline", "allocate-stop"):
            value, port, clock = self.constructor()
            value.advance()
            if phase == "owner": port.app_owner = core.OwnerState.LOST
            elif phase == "deadline": clock.value = 20
            else: port.provider.on_allocate = value.stop
            port.lane.drain(); value.advance()
            self.assertTrue(port.attempt.aborted)
            self.assertEqual(port.provider.initializations, 0)
            self.assertIsNotNone(value.cleanup)
            self.assertIsNone(value.completed_payload)

    def test_abort_release_pending_timeout_retry_and_no_child_restart(self):
        value, port, clock = self.constructor("raise")
        value.advance(); clock.value = core.CLEANUP_TIMEOUT; value.advance()
        self.assertTrue(value.cleanup_failed)
        self.assertFalse(port.attempt.settled)
        port.lane.drain(); port.released = False
        self.assertTrue(value.retry_cleanup()); value.advance()
        self.assertIsNone(value.cleanup)
        port.released = True; value.advance()
        self.assertIsNotNone(value.cleanup)
        self.assertEqual(port.events.count("start"), 1)
        self.assertEqual(port.provider.allocations, 0)

    def test_abort_latch_and_owner_cannot_be_replaced_by_child_proof(self):
        value, port, unused = self.constructor("reject")
        port.released = False; value.advance()
        port.adopted = True
        value.advance()
        self.assertTrue(value.ownership_lost)
        self.assertIsNone(value.cleanup)
        self.assertFalse(value.retry_cleanup())

    def pending(self):
        instance, port, clock = self.make()
        port.pending_startup, port.ready = True, False
        return instance, port, clock

    def test_pending_startup_is_immutable_non_authority_and_does_not_dispatch(self):
        instance, port, unused = self.pending()
        for unused in range(3):
            before = len(port.events)
            instance.advance()
            self.assertLessEqual(len(port.events) - before, 10)
            self.assertFalse(instance.cleanup_failed or instance.ownership_lost)
        marker = core.StartupPending(port._owner)
        self.assertFalse(marker.grants_execution or marker.confirms_cleanup)
        with self.assertRaises(dataclasses.FrozenInstanceError): marker.owner = object()
        self.assertTrue(instance.owns_resources)
        self.assertIsNone(instance.cleanup)
        self.assertEqual(port.events.count("start"), 1)
        self.assertFalse(any(event in port.events for event in ("write", "close", "term", "final", "reap", "release")))
        self.assertIn("stdout", port.events)
        self.assertIn("stderr", port.events)

    def test_pending_apparent_result_and_eofs_cannot_publish_or_release(self):
        instance, port, unused = self.pending()
        port.out.extend([b'{"status":"parsed"}\n', b""])
        port.err.append(b"")
        self.settle(instance)
        self.assertIsNone(instance.cleanup)
        self.assertIsNone(instance.completed_payload)
        self.assertIsNone(instance.observation.exit_code)
        self.assertNotIn("release", port.events)
        self.assertFalse(instance.cleanup_failed)

    def test_pending_startup_resolves_to_same_owned_child_then_normal_result(self):
        instance, port, unused = self.pending()
        self.settle(instance, 2)
        port.pending_startup, port.ready = False, True
        instance.advance()
        self.assertIn("write", port.events)
        self.exited(port); self.settle(instance)
        self.assertIsNotNone(instance.cleanup)
        self.assertIsNotNone(instance.completed_payload)
        self.assertEqual(port.events.count("start"), 1)
        self.assertEqual(port.events.count("reap"), 1)

    def test_stop_owner_loss_and_deadline_pending_still_allow_late_owned_cleanup(self):
        for reason in ("stop", "owner", "deadline"):
            instance, port, clock = self.pending()
            instance.advance()
            if reason == "stop": instance.stop()
            elif reason == "owner": port.app_owner = core.OwnerState.LOST
            else: clock.value = 20
            instance.advance()
            self.assertFalse(instance.ownership_lost or instance.cleanup_failed)
            self.assertIsNone(instance.cleanup)
            self.assertFalse(any(event in port.events for event in ("write", "close", "term", "final", "reap", "release")))
            port.pending_startup = False  # Same attempt hands off; readiness stays false.
            self.exited(port); self.settle(instance)
            self.assertIsNotNone(instance.cleanup)
            self.assertIsNone(instance.completed_payload)
            self.assertNotIn("write", port.events)
            self.assertEqual(port.events.count("start"), 1)
            self.assertEqual(port.events.count("reap"), 1)

    def test_pending_timeout_retains_attempt_and_explicit_retry_never_restarts(self):
        instance, port, clock = self.pending()
        instance.advance(); instance.stop(); instance.advance()
        clock.value = core.CLEANUP_TIMEOUT
        instance.advance()
        self.assertTrue(instance.cleanup_failed)
        self.assertFalse(instance.ownership_lost)
        before = list(port.events)
        instance.advance(); self.assertEqual(port.events, before)
        self.assertTrue(instance.retry_cleanup())
        instance.advance()
        self.assertFalse(instance.cleanup_failed)
        self.assertIsNone(instance.cleanup)
        port.pending_startup = False; self.exited(port); self.settle(instance)
        self.assertIsNotNone(instance.cleanup)
        self.assertEqual(port.events.count("start"), 1)
        self.assertNotIn("write", port.events)

    def test_pending_foreign_or_after_readiness_is_permanent_loss_before_write(self):
        for foreign in (False, True):
            instance, port, unused = self.pending()
            if foreign: port.foreign = True
            else: port.ready = True
            instance.advance()
            self.assertTrue(instance.ownership_lost)
            self.assertNotIn("write", port.events)
            self.assertNotIn("term", port.events)
            port.foreign = False; port.pending_startup = False
            self.assertFalse(instance.retry_cleanup())
            self.assertIsNone(instance.cleanup)

    def test_pending_after_owned_proof_and_cleanup_retry_is_irreversible_loss(self):
        instance, port, unused = self.make()
        port.ready = False
        instance.advance()  # A valid child exists even though not ready.
        port.failures.add("stdout")
        instance.advance()
        self.assertTrue(instance.cleanup_failed)
        port.failures.clear(); port.pending_startup = True
        self.assertTrue(instance.retry_cleanup())
        instance.advance()
        self.assertTrue(instance.ownership_lost)
        self.assertNotIn("write", port.events)
        self.assertFalse(instance.retry_cleanup())

    def test_already_exited_before_first_input_never_dispatches_source(self):
        instance, port, unused = self.make()
        self.exited(port); self.settle(instance)
        self.assertNotIn("write", port.events)
        self.assertIsNotNone(instance.cleanup)
        self.assertIsNone(instance.completed_payload)
        self.assertEqual(port.events.count("reap"), 1)

    def test_reentrant_stop_from_pre_input_proof_prevents_dispatch(self):
        instance, port, unused = self.make()
        port.hooks["proof"] = instance.stop
        instance.advance()
        self.assertNotIn("write", port.events)
        self.assertIn("term", port.events)

    def test_malformed_owner_probe_refuses_start_but_releases_inert_resources(self):
        instance, port, unused = self.make()
        port.app_owner = True
        instance.advance()
        self.assertNotIn("start", port.events)
        self.assertNotIn("write", port.events)
        self.assertIsNotNone(instance.cleanup)
        self.assertFalse(instance.cleanup.started)
        self.assertIsNone(instance.completed_payload)

    def test_lost_unavailable_or_throwing_owner_never_starts_or_restores(self):
        for state in (core.OwnerState.LOST, core.OwnerState.UNAVAILABLE, True, "current", object()):
            with self.subTest(state=state):
                instance, port, unused = self.make()
                port.app_owner = state
                instance.advance()
                self.assertTrue(instance.owner_lost)
                self.assertFalse(instance.ownership_lost)
                self.assertNotIn("start", port.events)
                calls = port.owner_calls
                port.app_owner = core.OwnerState.CURRENT
                self.settle(instance)
                self.assertEqual(port.owner_calls, calls)
                self.assertNotIn("start", port.events)
                self.assertIsNone(instance.completed_payload)
        instance, port, unused = self.make()
        port.failures.add("owner")
        instance.advance()
        self.assertTrue(instance.owner_lost)
        self.assertIsNotNone(instance.cleanup)
        self.assertNotIn("start", port.events)

    def test_missing_mandatory_owner_probe_fails_closed(self):
        instance, port, unused = self.make()
        port.owner_state = lambda: core.FixedWorkerPort.owner_state(port)
        instance.advance()
        self.assertTrue(instance.owner_lost)
        self.assertNotIn("start", port.events)
        self.assertIsNotNone(instance.cleanup)

    def test_owner_loss_during_readiness_or_partial_input_stops_dispatch(self):
        for phase in ("ready", "write"):
            with self.subTest(phase=phase):
                instance, port, unused = self.make("x=1\n" * 100)
                port.write_limit = 1
                port.hooks[phase] = lambda: setattr(port, "app_owner", core.OwnerState.LOST)
                instance.advance()
                accepted = len(port.written)
                self.assertEqual(accepted, 0 if phase == "ready" else 1)
                self.assertTrue(instance.owner_lost)
                self.assertFalse(instance.ownership_lost)
                port.app_owner = core.OwnerState.CURRENT
                self.exited(port)
                self.settle(instance)
                self.assertEqual(len(port.written), accepted)
                self.assertEqual(port.events.count("start"), 1)
                self.assertEqual(port.events.count("reap"), 1)
                self.assertLess(port.events.index("final"), port.events.index("reap"))
                self.assertIsNotNone(instance.cleanup)
                self.assertIsNone(instance.completed_payload)

    def test_owner_loss_after_cleanup_suppresses_payload_but_preserves_receipt(self):
        instance, port, unused = self.make()
        instance.advance(); self.exited(port); self.settle(instance)
        receipt = instance.cleanup
        self.assertIsNotNone(instance.completed_payload)
        port.app_owner = core.OwnerState.LOST
        self.assertIsNone(instance.completed_payload)
        self.assertTrue(instance.owner_lost)
        self.assertIs(instance.cleanup, receipt)
        self.assertFalse(instance.owns_resources)
        port.app_owner = core.OwnerState.CURRENT
        self.assertIsNone(instance.completed_payload)

    def test_delayed_probe_crossing_deadline_cannot_start_or_publish(self):
        for publication in (False, True):
            with self.subTest(publication=publication):
                instance, port, clock = self.make()
                if publication:
                    instance.advance(); self.exited(port); self.settle(instance)
                port.hooks["owner"] = lambda: setattr(clock, "value", 21)
                if publication:
                    self.assertIsNone(instance.completed_payload)
                    self.assertIsNotNone(instance.cleanup)
                else:
                    instance.advance()
                    self.assertNotIn("start", port.events)
                self.assertEqual(instance.reason, "deadline")

    def test_reentrant_owner_probe_cannot_duplicate_dispatch_or_publish(self):
        instance, port, unused = self.make()
        port.hooks["owner"] = instance.advance
        instance.advance()
        self.assertEqual(port.events.count("start"), 1)
        self.assertEqual(port.events.count("write"), 1)
        self.exited(port); self.settle(instance)
        port.hooks["owner"] = lambda: self.assertIsNone(instance.completed_payload)
        self.assertIsNone(instance.completed_payload)
        self.assertIsNotNone(instance.cleanup)

    def test_clock_reentry_or_failure_during_publication_preserves_cleanup_fact(self):
        for raises in (False, True):
            with self.subTest(raises=raises):
                instance, port, unused = self.make()
                instance.advance(); self.exited(port); self.settle(instance)
                receipt = instance.cleanup
                def clock():
                    if raises:
                        raise RuntimeError("PRIVATE")
                    self.assertIsNone(instance.completed_payload)
                    return 0.0
                instance._clock = clock
                self.assertIsNone(instance.completed_payload)
                self.assertIs(instance.cleanup, receipt)
                self.assertFalse(instance.owns_resources)

    def test_normal_payload_cleanup_and_immutable_snapshots(self):
        instance, port, unused = self.make()
        instance.advance()
        before = instance.observation
        self.exited(port)
        self.settle(instance)
        self.assertIsNotNone(instance.cleanup)
        self.assertFalse(instance.owns_resources)
        self.assertFalse(instance.cleanup.native_verified or instance.cleanup.grants_execution)
        self.assertIsNotNone(instance.completed_payload)
        self.assertEqual(before.stdout, b"")
        self.assertIn(b"parsed", instance.observation.stdout)
        self.assertEqual(instance.observation.exit_code, 0)
        self.assertLess(port.events.index("term"), port.events.index("final"))
        self.assertLess(port.events.index("final"), port.events.index("reap"))
        self.assertEqual(port.events.count("start"), 1)
        self.assertEqual(port.events.count("reap"), 1)
        with self.assertRaises(dataclasses.FrozenInstanceError):
            instance.cleanup.started = False

    def test_stop_before_dispatch_and_coalesced_stop_never_start(self):
        for mode in ("explicit", "batch", "outer-eof", "deadline"):
            with self.subTest(mode=mode):
                port, clock = Port(), Clock()
                instance = core.OwnershipCore(port, clock=clock, deadline=20)
                if mode == "batch":
                    instance.feed(request() + frame("eof") + frame("stop"))
                else:
                    instance.feed(request())
                    if mode == "explicit": instance.stop()
                    if mode == "outer-eof": instance.finish()
                    if mode == "deadline": clock.value = 20
                instance.advance()
                self.assertEqual(port.events, ["release"])
                self.assertFalse(instance.cleanup.started)

    def test_prestart_stop_requires_independent_pending_or_failed_release(self):
        for failure in (False, True):
            with self.subTest(failure=failure):
                port, clock = Port(), Clock()
                port.released = False
                if failure:
                    port.failures.add("release")
                instance = core.OwnershipCore(port, clock=clock, deadline=20)
                instance.stop()
                instance.advance()
                self.assertIsNone(instance.cleanup)
                self.assertTrue(instance.owns_resources)
                self.assertNotIn("start", port.events)
                self.assertEqual(port.events.count("release"), 1)
                if failure:
                    self.assertTrue(instance.cleanup_failed)
                    instance.advance()
                    self.assertEqual(port.events.count("release"), 1)
                    port.failures.clear()
                    self.assertTrue(instance.retry_cleanup())
                port.released = True
                instance.advance()
                self.assertIsNotNone(instance.cleanup)
                self.assertFalse(instance.cleanup.started)
                self.assertEqual(port.events.count("release"), 2)
                self.assertNotIn("start", port.events)

    def test_lost_or_foreign_proof_cannot_be_restored_by_retry(self):
        for foreign in (False, True):
            with self.subTest(foreign=foreign):
                instance, port, unused = self.make()
                instance.advance()
                port.foreign = foreign
                if not foreign:
                    port.state = core.ChildState.LOST
                instance.stop()
                instance.advance()
                self.assertTrue(instance.cleanup_failed)
                self.assertIsNone(instance.cleanup)
                before = list(port.events)
                port.foreign = False
                self.exited(port)
                instance.retry_cleanup()
                self.settle(instance)
                self.assertIsNone(instance.cleanup)
                self.assertIsNone(instance.completed_payload)
                self.assertEqual(port.events, before)

    def test_changed_exit_restoration_and_atomic_loss_are_permanent(self):
        instance, port, unused = self.make()
        instance.advance()
        self.exited(port)
        instance.advance()
        port.code = 17
        instance.advance()
        self.assertTrue(instance.ownership_lost)
        before = list(port.events)
        port.code = 0
        self.assertFalse(instance.retry_cleanup())
        self.settle(instance)
        self.assertEqual(port.events, before)
        self.assertIsNone(instance.cleanup)
        for boundary in ("term", "final", "reap"):
            with self.subTest(boundary=boundary):
                instance, port, unused = self.make()
                instance.advance()
                self.exited(port)
                def lose():
                    raise core.OwnershipLost("PRIVATE atomic loss")
                port.hooks[boundary] = lose
                self.settle(instance)
                self.assertTrue(instance.ownership_lost)
                before = list(port.events)
                port.hooks.clear()
                self.assertFalse(instance.retry_cleanup())
                self.settle(instance)
                self.assertEqual(port.events, before)
                self.assertIsNone(instance.cleanup)

    def test_malformed_or_contradictory_reap_confirmation_cannot_be_retried(self):
        for result in (17, True, "0"):
            with self.subTest(result=result):
                instance, port, unused = self.make()
                instance.advance()
                self.exited(port)
                original = port.reap_owned_child
                def wrong(proof):
                    port.event("reap")
                    return result
                port.reap_owned_child = wrong
                self.settle(instance)
                self.assertTrue(instance.cleanup_failed)
                self.assertTrue(instance.ownership_lost)
                before = list(port.events)
                port.reap_owned_child = original
                self.assertFalse(instance.retry_cleanup())
                self.settle(instance)
                self.assertEqual(port.events, before)
                self.assertIsNone(instance.cleanup)
                self.assertIsNone(instance.completed_payload)

    def test_pending_inert_release_timeout_retains_owner_for_retry(self):
        port, clock = Port(), Clock()
        port.released = False
        instance = core.OwnershipCore(port, clock=clock, deadline=20)
        instance.stop()
        instance.advance()
        clock.value = core.CLEANUP_TIMEOUT
        instance.advance()
        self.assertTrue(instance.cleanup_failed)
        self.assertIsNone(instance.cleanup)
        port.released = True
        self.assertTrue(instance.retry_cleanup())
        instance.advance()
        self.assertIsNotNone(instance.cleanup)
        self.assertFalse(instance.cleanup.started)
        self.assertNotIn("start", port.events)

    def test_partial_write_backpressure_does_not_close_early(self):
        instance, port, clock = self.make("a" * 9000)
        port.write_limit = 0
        for unused in range(3): instance.advance()
        self.assertNotIn("close", port.events)
        self.assertIn("stdout", port.events)
        port.write_limit = 7
        instance.advance()
        self.assertEqual(len(port.written), 7)
        instance.stop()
        instance.advance()
        self.assertIn("close", port.events)
        self.assertIn("term", port.events)
        clock.value = 2
        instance.advance()
        self.assertIn("final", port.events)

    def test_missing_inner_eof_never_implied_by_outer_control_eof(self):
        instance, port, unused = self.make(eof=False)
        instance.advance()
        self.assertNotIn("close", port.events)
        instance.finish()
        instance.advance()
        self.assertEqual(instance.reason, "control closed")
        self.assertIn("close", port.events)
        self.assertIsNone(instance.cleanup)

    def test_pending_start_stop_and_deadline_do_not_dispatch_input(self):
        for stop in (True, False):
            instance, port, clock = self.make()
            port.ready = False
            instance.advance()
            if stop: instance.stop()
            else: clock.value = 20
            instance.advance()
            self.assertNotIn("write", port.events)
            self.assertIn("term", port.events)
            self.assertEqual(port.events.count("start"), 1)

    def test_deadline_after_callback_prevents_late_write(self):
        instance, port, clock = self.make()
        port.hooks["ready"] = lambda: setattr(clock, "value", 20)
        instance.advance()
        self.assertNotIn("write", port.events)
        self.assertEqual(instance.reason, "deadline")
        self.assertIsNone(instance.cleanup)

    def test_eofs_exit_and_release_are_independent(self):
        instance, port, unused = self.make()
        instance.advance()
        self.exited(port)
        port.err.clear()
        self.settle(instance)
        self.assertTrue(port.reaped)
        self.assertNotIn("release", port.events)
        self.assertIsNone(instance.cleanup)
        port.released = False
        port.err.append(b"")
        instance.advance()
        self.assertIsNone(instance.cleanup)
        port.released = True
        instance.advance()
        self.assertIsNotNone(instance.cleanup)

    def test_output_flood_retention_and_tick_work_bounded(self):
        instance, port, unused = self.make()
        port.out.append(b"x" * (core.MAX_STDOUT + 100))
        port.err.append(b"e" * (core.MAX_STDERR + 100))
        for unused in range(10):
            before = len(port.events)
            instance.advance()
            self.assertLessEqual(len(port.events) - before, 10)
            self.assertLessEqual(len(instance.observation.stdout), core.MAX_STDOUT)
            self.assertLessEqual(len(instance.observation.stderr), core.MAX_STDERR)
        self.assertEqual(instance.reason, "output limit")
        self.assertIsNone(instance.cleanup)

    def test_fast_exit_still_signals_before_only_reap(self):
        instance, port, unused = self.make()
        self.exited(port)
        self.settle(instance)
        self.assertEqual([e for e in port.events if e in ("term", "final", "reap")],
                         ["term", "final", "reap"])

    def test_lost_foreign_and_changed_exit_proofs_fail_closed(self):
        for foreign in (False, True):
            # Exercise proof failure after startup, not the no-start fast path.
            instance, port, unused = self.make()
            instance.advance()
            port.foreign = foreign
            if not foreign: port.state = core.ChildState.LOST
            instance.stop(); instance.advance()
            self.assertTrue(instance.cleanup_failed)
            self.assertIsNone(instance.cleanup)
            self.assertFalse(any(e in port.events for e in ("term", "final", "reap")))
            instance.retry_cleanup(); instance.advance()
            self.assertTrue(instance.cleanup_failed)

    def test_port_atomic_revalidation_refuses_stale_proof(self):
        instance, port, unused = self.make()
        instance.advance(); instance.stop()
        port.hooks["term"] = lambda: setattr(port, "state", core.ChildState.LOST)
        instance.advance()
        self.assertTrue(instance.cleanup_failed)
        self.assertNotIn("reap", port.events)
        self.assertIsNone(instance.cleanup)

    def test_lost_proof_after_each_signal_never_signals_or_reaps_again(self):
        for stage in ("term", "final"):
            instance, port, unused = self.make()
            instance.advance(); self.exited(port)
            while stage not in port.events:
                instance.advance()
            before = [e for e in port.events if e in ("term", "final", "reap")]
            port.state = core.ChildState.LOST
            instance.advance()
            self.assertTrue(instance.cleanup_failed)
            self.assertEqual([e for e in port.events if e in ("term", "final", "reap")], before)
            self.assertIsNone(instance.cleanup)

    def test_pending_close_and_reap_do_not_publish_or_duplicate_effects(self):
        instance, port, unused = self.make()
        port.closed = False
        instance.advance(); self.exited(port)
        port.reap_ready = False
        self.settle(instance)
        self.assertFalse(port.reaped)
        self.assertIsNone(instance.cleanup)
        port.reap_ready = True
        instance.advance()
        self.assertTrue(port.reaped)
        self.assertIsNone(instance.cleanup)
        port.closed = True
        instance.advance()
        self.assertIsNotNone(instance.cleanup)
        self.assertIsNone(instance.completed_payload)
        self.assertEqual(port.events.count("final"), 1)

    def test_read_and_ready_failures_retain_owner_and_observe_after_retry(self):
        for failure in ("stdout", "stderr", "ready"):
            instance, port, unused = self.make()
            port.failures.add(failure)
            instance.advance()
            self.assertTrue(instance.cleanup_failed)
            self.assertIsNone(instance.cleanup)
            port.failures.clear(); self.exited(port)
            instance.retry_cleanup(); self.settle(instance)
            self.assertIsNotNone(instance.cleanup)
            self.assertIsNone(instance.completed_payload)
            self.assertEqual(port.events.count("start"), 1)

    def test_close_signal_reap_release_failures_require_explicit_retry(self):
        for failure in ("close", "term", "final", "reap", "release"):
            with self.subTest(failure=failure):
                instance, port, unused = self.make()
                instance.advance()
                self.exited(port)
                if failure == "close":
                    instance._input_closed = False
                port.failures.add(failure)
                self.settle(instance)
                self.assertTrue(instance.cleanup_failed)
                events = list(port.events)
                self.settle(instance)
                self.assertEqual(port.events, events)
                self.assertTrue(instance.owns_resources)
                self.assertNotIn("PRIVATE", instance.reason)
                port.failures.clear()
                self.assertTrue(instance.retry_cleanup())
                self.settle(instance)
                self.assertIsNotNone(instance.cleanup)
                self.assertEqual(port.events.count("start"), 1)

    def test_start_failure_retains_uncertain_same_owner(self):
        instance, port, unused = self.make()
        port.failures.add("start")
        instance.advance()
        self.assertTrue(instance.cleanup_failed)
        self.assertIsNone(instance.cleanup)
        port.failures.clear()
        self.exited(port)
        instance.retry_cleanup(); self.settle(instance)
        self.assertEqual(port.events.count("start"), 1)
        self.assertIsNotNone(instance.cleanup)

    def test_reentrant_operations_do_not_duplicate_start_or_cleanup(self):
        instance, port, unused = self.make()
        for event in ("start", "ready", "write", "close", "proof", "term", "final", "reap", "release"):
            port.hooks[event] = instance.advance
        instance.advance(); self.exited(port); self.settle(instance)
        self.assertEqual(port.events.count("start"), 1)
        self.assertEqual(port.events.count("term"), 1)
        self.assertEqual(port.events.count("final"), 1)
        self.assertEqual(port.events.count("reap"), 1)

    def test_reentrant_stop_during_start_prevents_write(self):
        instance, port, unused = self.make()
        port.hooks["start"] = instance.stop
        instance.advance()
        self.assertNotIn("write", port.events)
        self.assertIn("term", port.events)

    def test_protocol_refusal_revokes_previous_request(self):
        instance, port, unused = self.make()
        with self.assertRaises(ProtocolRefused): instance.feed(b"bad\n")
        instance.advance()
        self.assertEqual(port.events, ["release"])
        self.assertEqual(instance.reason, "protocol refused")

    def test_no_port_reuse_after_success_or_failure(self):
        instance, port, clock = self.make()
        with self.assertRaises(ValueError):
            core.OwnershipCore(port, clock=clock, deadline=20)
        instance.stop(); instance.advance()
        with self.assertRaises(ValueError):
            core.OwnershipCore(port, clock=clock, deadline=20)

    def test_cleanup_timeout_retains_owner_until_retry(self):
        instance, port, clock = self.make()
        instance.advance(); instance.stop(); instance.advance()
        clock.value = 7
        instance.advance()
        self.assertTrue(instance.cleanup_failed)
        self.assertIsNone(instance.cleanup)
        self.exited(port)
        instance.retry_cleanup(); self.settle(instance)
        self.assertIsNotNone(instance.cleanup)

    def test_reaped_but_pending_eof_times_out_and_retry_keeps_same_port(self):
        instance, port, clock = self.make()
        instance.advance(); self.exited(port); port.err.clear()
        self.settle(instance)
        self.assertTrue(port.reaped)
        clock.value = 7
        instance.advance()
        self.assertTrue(instance.cleanup_failed)
        self.assertTrue(instance.owns_resources)
        port.err.append(b"")
        instance.retry_cleanup(); self.settle(instance)
        self.assertIsNotNone(instance.cleanup)
        self.assertEqual(port.events.count("reap"), 1)

    def test_release_callback_deadline_or_stop_revokes_completed_payload(self):
        for deadline in (False, True):
            instance, port, clock = self.make()
            instance.advance(); self.exited(port)
            port.hooks["release"] = (lambda: setattr(clock, "value", 20)) if deadline else instance.stop
            self.settle(instance)
            self.assertIsNotNone(instance.cleanup)
            self.assertIsNone(instance.completed_payload)

    def test_early_exit_without_logical_eof_never_yields_completed_payload(self):
        instance, port, unused = self.make(eof=False)
        self.exited(port); self.settle(instance)
        self.assertIsNotNone(instance.cleanup)
        self.assertIsNone(instance.completed_payload)
        self.assertEqual(instance.reason, "worker exited before input EOF")

    def test_exit_proof_changes_or_invalid_exit_refuse_before_reap(self):
        for changed in (True, False):
            instance, port, unused = self.make()
            instance.advance(); self.exited(port)
            if changed:
                instance.advance()
                port.code = 2
            else:
                port.code = True
            instance.advance()
            self.assertTrue(instance.cleanup_failed)
            self.assertNotIn("reap", port.events)
            self.assertIsNone(instance.completed_payload)

    def test_invalid_clock_and_invalid_partial_write_refuse(self):
        instance, port, clock = self.make()
        clock.value = float("nan")
        instance.advance()
        self.assertTrue(instance.cleanup_failed)
        self.assertNotIn("start", port.events)
        instance, port, unused = self.make()
        port.write_input = lambda data: True
        instance.advance()
        self.assertTrue(instance.cleanup_failed)
        self.assertIsNone(instance.cleanup)


if __name__ == "__main__":
    unittest.main()

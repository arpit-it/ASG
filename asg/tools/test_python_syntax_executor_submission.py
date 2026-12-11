# SPDX-License-Identifier: MPL-2.0
# Copyright 2026 Arpit Sinha
"""Real CPython submit ordering on plain memory objects, never an executor.

Queue inspection is fixture instrumentation, not a production ownership API.
WorkItem.run executes only the bounded memory callbacks defined in these tests.
No worker thread, constructor, model, process or project source is started.
"""
import concurrent.futures.thread as executor_module
import os
import subprocess
import sys
import threading
import unittest
from unittest import mock

_EXECUTOR = executor_module.ThreadPoolExecutor


class MemoryQueue:
    def __init__(self, events):
        self.events, self.items = events, []

    def put(self, item):
        self.events.append("queued")
        self.items.append(item)


class MemoryExecutor:
    """Not an Executor subclass; only attributes read by unbound submit exist."""
    def __init__(self):
        self.events = []
        self._shutdown_lock = threading.Lock()
        self._broken = False
        self._shutdown = False
        self._work_queue = MemoryQueue(self.events)
        self.on_adjust = None
        self.adjust_error = False

    def _adjust_thread_count(self):
        self.events.append("adjust")
        if self.on_adjust is not None:
            self.on_adjust()
        if self.adjust_error:
            raise RuntimeError("simulated adjustment failure")


@unittest.skipUnless(sys.implementation.name == "cpython" and sys.version_info[:2] == (3, 12),
                     "Installed CPython 3.12 submit contract required")
class ExecutorSubmissionTests(unittest.TestCase):
    def setUp(self):
        forbidden = "Real executor/worker/thread/process invocation is forbidden"
        targets = [(executor_module, "ThreadPoolExecutor"), (executor_module, "_worker"),
                   (threading, "Thread"), (threading, "_start_new_thread"),
                   (subprocess, "Popen")]
        targets += [(os, name) for name in ("fork", "forkpty", "posix_spawn", "posix_spawnp",
                                            "execv", "execve", "waitpid", "waitid", "kill", "killpg")]
        for target, name in targets:
            patch = mock.patch.object(target, name, side_effect=AssertionError(forbidden), create=True)
            patch.start()
            self.addCleanup(patch.stop)

    def test_queue_precedes_adjustment_and_future_return(self):
        owner = MemoryExecutor()
        seen = []
        def inspect_queued():
            self.assertEqual(owner.events, ["queued", "adjust"])
            self.assertEqual(len(owner._work_queue.items), 1)
            self.assertFalse(owner._work_queue.items[0].future.done())
            self.assertEqual(seen, [])
        owner.on_adjust = inspect_queued
        future = _EXECUTOR.submit(owner, lambda value: seen.append(value), "own memory")
        owner.events.append("returned")
        item = owner._work_queue.items[0]
        self.assertIs(future, item.future)
        self.assertEqual(owner.events, ["queued", "adjust", "returned"])
        self.assertFalse(future.done())
        item.run()
        self.assertEqual(seen, ["own memory"])
        self.assertTrue(future.done())
        self.assertIsNone(future.result())

    def test_adjustment_exception_leaves_runnable_work_without_returned_future(self):
        owner = MemoryExecutor()
        owner.adjust_error = True
        calls = []
        with self.assertRaisesRegex(RuntimeError, "simulated adjustment failure"):
            _EXECUTOR.submit(owner, lambda: calls.append("entered"))
        self.assertEqual(owner.events, ["queued", "adjust"])
        self.assertEqual(calls, [])
        item = owner._work_queue.items[0]
        self.assertFalse(item.future.done())
        item.run()  # Explicit fixture drain, never a worker/thread loop.
        self.assertEqual(calls, ["entered"])
        self.assertTrue(item.future.done())

    def test_callback_can_finish_before_submit_returns(self):
        owner = MemoryExecutor()
        def callback():
            owner.events.append("entered")
            return "own memory result"
        owner.on_adjust = lambda: owner._work_queue.items[0].run()
        future = _EXECUTOR.submit(owner, callback)
        owner.events.append("returned")
        self.assertEqual(owner.events, ["queued", "adjust", "entered", "returned"])
        self.assertTrue(future.done())
        self.assertEqual(future.result(), "own memory result")

    def test_submission_exception_can_follow_completed_callback(self):
        owner = MemoryExecutor()
        calls = []
        owner.on_adjust = lambda: owner._work_queue.items[0].run()
        owner.adjust_error = True
        with self.assertRaises(RuntimeError):
            _EXECUTOR.submit(owner, lambda: calls.append("memory effect"))
        self.assertEqual(calls, ["memory effect"])
        self.assertTrue(owner._work_queue.items[0].future.done())
        # A submit exception is not evidence that callback entry never happened.

    def test_retained_future_cancelled_before_drain_prevents_callback_entry(self):
        owner = MemoryExecutor()
        calls = []
        owner.adjust_error = True
        with self.assertRaises(RuntimeError):
            _EXECUTOR.submit(owner, lambda: calls.append("must not run"))
        item = owner._work_queue.items[0]
        # Only the fake queue exposes the otherwise-unreturned Future here.
        self.assertTrue(item.future.cancel())
        item.run()
        self.assertEqual(calls, [])
        self.assertTrue(item.future.cancelled())

    def test_callback_failure_after_entry_is_not_cancellation_or_no_effect(self):
        owner = MemoryExecutor()
        calls = []
        def callback():
            calls.append("entered")
            raise RuntimeError("simulated initializer failure")
        future = _EXECUTOR.submit(owner, callback)
        owner._work_queue.items[0].run()
        self.assertEqual(calls, ["entered"])
        self.assertTrue(future.done())
        self.assertFalse(future.cancel())
        self.assertFalse(future.cancelled())
        self.assertIsInstance(future.exception(), RuntimeError)

    def test_known_shutdown_refuses_before_queue_or_adjustment(self):
        owner = MemoryExecutor()
        owner._shutdown = True
        with self.assertRaises(RuntimeError):
            _EXECUTOR.submit(owner, lambda: self.fail("No callback was accepted"))
        self.assertEqual(owner._work_queue.items, [])
        self.assertEqual(owner.events, [])


if __name__ == "__main__":
    unittest.main()

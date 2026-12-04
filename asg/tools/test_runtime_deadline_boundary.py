# SPDX-License-Identifier: MPL-2.0
# Copyright 2026 Arpit Sinha
"""Deadline contracts using injected APIs only; no model/device evidence."""
from threading import Event
from email.message import Message
import io
import json
import queue
from pathlib import Path
from types import SimpleNamespace
import unittest
from unittest.mock import patch

import qwen_backends as backends
import test_qwen_backends as fixtures
import qwen_server as server


def backend_case(kind, stage):
    fixture = (fixtures.MLXTokenAccountingTests() if kind == 'mlx'
               else fixtures.CPUBackendTests())
    fixture.setUp()
    try:
        clock = [10.0 if stage == 'initial' else 9.0]
        events = []
        if kind == 'mlx':
            backend = fixture.backend
            if stage in ('token', 'empty'):
                if stage == 'empty':
                    fixture.results = []
                def generate(*args, **kwargs):
                    clock[0] = 10.0
                    return iter(fixture.results)
                fixture.stream.side_effect = generate
            calls = lambda: fixture.stream.call_count
        else:
            backend = object.__new__(backends.TorchCPUBackend if kind == 'cpu'
                                     else backends.TorchMPSBackend)
            backend.model, backend.tokenizer = fixture.model, fixture.tokenizer
            fixture.expected_device = backend.device
            if stage == 'token':
                original = fixture.model.generate.side_effect
                def generate(**kwargs):
                    clock[0] = 10.0
                    return original(**kwargs)
                fixture.model.generate.side_effect = generate
            calls = lambda: fixture.model.generate.call_count
        refused = False
        metrics = None
        with patch.object(backends.time, 'monotonic', side_effect=lambda: clock[0]):
            try:
                metrics = backend.generate([], 2, lambda *event: events.append(event),
                                           Event(), 10.0)
            except TimeoutError:
                refused = True
        return refused, calls(), events, metrics
    finally:
        fixture.doCleanups()


def consumer_case(kind, after_get, streaming):
    clock = [0.0]
    frames, responses, waits = [], [], []
    items = [('token', 'timely'), ('finish', {'finish_reason': 'stop'})]
    if kind == 'token':
        items[0] = ('token', 'LATE')

    class Queue:
        def __init__(self, *args, **kwargs):
            self.count = 0

        def get(self, timeout):
            waits.append(timeout)
            index = self.count
            self.count += 1
            if kind == 'token' or index == 1:
                clock[0] = after_get
            return items[index]

    class Executor:
        def submit(self, work):
            self.work = work  # No actual thread or inference is started.

    handler_type = server.create_handler(
        SimpleNamespace(kind='fixture', device='fixture'), Executor(),
        'fixture', Path('/fixture'))
    handler = object.__new__(handler_type)
    handler.path = '/v1/chat/completions'
    handler.headers = Message()
    payload = json.dumps({'model': 'fixture', 'messages': [
        {'role': 'user', 'content': 'fixed'}], 'stream': streaming}).encode()
    handler.headers['Content-Type'] = 'application/json'
    handler.headers['Content-Length'] = str(len(payload))
    handler.rfile = io.BytesIO(payload)
    handler.connection = SimpleNamespace(settimeout=lambda _: None)
    handler.send_headers = lambda *args: None
    handler.sse = lambda name, data: frames.append((name, data))
    handler.respond = lambda code, data: responses.append((code, data))
    with patch.object(server.queue, 'Queue', Queue), patch.object(
            server.time, 'monotonic', side_effect=lambda: clock[0]):
        handler.do_POST()
    late_token = any(name == 'message' and isinstance(data, dict) and
                     any(choice.get('delta', {}).get('content') == 'LATE'
                         for choice in data.get('choices', []))
                     for name, data in frames)
    success = any(name == 'message' and data == '[DONE]'
                  for name, data in frames) or any(code == 200
                                                  for code, _ in responses)
    return late_token, success, frames, responses, waits


class ServerQueueDeadlineTests(unittest.TestCase):
    def test_queue_return_at_or_after_deadline_refuses_publication(self):
        for kind in ('token', 'finish'):
            for after_get in (180.0, 181.0):
                for streaming in (True, False):
                    with self.subTest(kind=kind, after_get=after_get,
                                      streaming=streaming):
                        late, success, frames, responses, _ = consumer_case(
                            kind, after_get, streaming)
                        self.assertFalse(late)
                        self.assertFalse(success)
                        if streaming:
                            self.assertTrue(any(name == 'error'
                                                for name, _ in frames))
                        else:
                            self.assertEqual(responses[-1][0], 504)

    def test_timely_terminal_still_completes(self):
        for streaming in (True, False):
            with self.subTest(streaming=streaming):
                _, success, _, _, _ = consumer_case('finish', 179.9, streaming)
                self.assertTrue(success)


def worker_case(mode):
    clock, frames, responses = [0.0], [], []
    counts = {'backend': 0, 'puts': [], 'gets': [], 'releases': 0}

    class OwnedLock:
        held = False
        def acquire(self, blocking=False):
            if self.held:
                return False
            self.held = True
            return True
        def release(self):
            if not self.held:
                raise AssertionError('Request lock released twice')
            self.held = False
            counts['releases'] += 1

    class Executor:
        started = False
        def submit(self, work):
            self.work = work
        def run(self):
            self.started = True
            self.work()
    executor, owned_lock = Executor(), OwnedLock()

    class Queue:
        def __init__(self, *args, **kwargs):
            self.items, self.gets = [], 0
        def put(self, item, timeout):
            counts['puts'].append(timeout)
            if mode == 'full-publish':
                clock[0] = 180.0
                raise queue.Full()
            self.items.append(item)
            if mode == 'after-put':
                clock[0] = 180.0
        def get(self, timeout):
            counts['gets'].append(timeout)
            self.gets += 1
            if mode in ('deferred-worker', 'full-publish', 'after-put') and self.gets == 1:
                clock[0] = 180.0 if mode == 'deferred-worker' else 179.9
                executor.run()
            if self.items:
                return self.items.pop(0)
            if mode in ('deferred-worker', 'full-publish', 'after-put', 'empty-boundary'):
                clock[0] = 180.0
                raise queue.Empty()
            return (('token', 'text') if self.gets == 1 else
                    ('finish', {'finish_reason': 'stop'}))

    def generate(messages, tokens, publish, cancelled, deadline):
        counts['backend'] += 1
        publish('token', 'text')
        return {'finish_reason': 'stop'}
    backend = SimpleNamespace(kind='fixture', device='cpu', generate=generate)
    with patch.object(server, 'Lock', return_value=owned_lock):
        handler_type = server.create_handler(backend, executor, 'fixture', Path('/fixture'))
    handler = object.__new__(handler_type)
    handler.path = '/v1/chat/completions'
    handler.headers = Message()
    payload = json.dumps({'model': 'fixture', 'messages': [
        {'role': 'user', 'content': 'fixed'}], 'stream': True}).encode()
    handler.headers['Content-Type'] = 'application/json'
    handler.headers['Content-Length'] = str(len(payload))
    handler.rfile = io.BytesIO(payload)
    handler.connection = SimpleNamespace(settimeout=lambda _: None)
    handler.send_headers = lambda *args: None
    handler.respond = lambda code, data: responses.append((code, data))
    def emit(name, data):
        frames.append((name, data))
        if mode == 'empty-boundary' and name == 'status':
            clock[0] = 179.9
        if mode == 'terminal-frame' and isinstance(data, dict) and data.get('choices', [{}])[0].get('finish_reason') == 'stop':
            clock[0] = 180.0
        if mode == 'writing-frame' and name == 'status' and data.get('phase') == 'writing':
            clock[0] = 180.0
    handler.sse = emit
    with patch.object(server.queue, 'Queue', Queue), patch.object(
            server.time, 'monotonic', side_effect=lambda: clock[0]):
        handler.do_POST()
        # A deferred worker still owns its lock until it observes cancellation.
        if not executor.started:
            executor.run()
    return counts, frames, responses, owned_lock.held


class WorkerPublicationDeadlineTests(unittest.TestCase):
    def test_expired_deferred_worker_does_not_dispatch(self):
        counts, frames, _, held = worker_case('deferred-worker')
        self.assertEqual(counts['backend'], 0)
        self.assertEqual(counts['releases'], 1)
        self.assertFalse(held)
        self.assertFalse(any(data == '[DONE]' for _, data in frames))

    def test_publication_wait_uses_only_remaining_budget(self):
        for mode in ('full-publish', 'after-put'):
            with self.subTest(mode=mode):
                counts, frames, _, held = worker_case(mode)
                self.assertEqual(len(counts['puts']), 1)
                self.assertGreater(counts['puts'][0], 0)
                self.assertLessEqual(counts['puts'][0], .100001)
                self.assertEqual(counts['releases'], 1)
                self.assertFalse(held)
                self.assertFalse(any(name == 'message' for name, _ in frames))

    def test_deadline_is_rechecked_between_publication_frames(self):
        for mode in ('terminal-frame', 'writing-frame'):
            with self.subTest(mode=mode):
                counts, frames, _, held = worker_case(mode)
                self.assertFalse(any(data == '[DONE]' for _, data in frames))
                if mode == 'writing-frame':
                    self.assertFalse(any(name == 'message' for name, _ in frames))
                self.assertTrue(any(name == 'error' for name, _ in frames))
                self.assertEqual(counts['backend'], 0)
                self.assertEqual(counts['releases'], 1)
                self.assertFalse(held)

    def test_empty_wait_never_renews_budget_or_publishes_late_ping(self):
        counts, frames, _, held = worker_case('empty-boundary')
        self.assertEqual(len(counts['gets']), 1)
        self.assertLessEqual(counts['gets'][0], .100001)
        self.assertFalse(any(name == 'ping' for name, _ in frames))
        self.assertTrue(any(name == 'error' for name, _ in frames))
        self.assertEqual(counts['backend'], 0)
        self.assertFalse(held)


class RuntimeDeadlineBoundaryTests(unittest.TestCase):
    def test_exact_deadline_refuses_before_dispatch(self):
        for kind in ('mlx', 'cpu', 'mps'):
            with self.subTest(backend=kind):
                refused, calls, events, metrics = backend_case(kind, 'initial')
                self.assertTrue(refused)
                self.assertEqual(calls, 0)
                self.assertEqual(events, [])
                self.assertIsNone(metrics)

    def test_exact_deadline_refuses_token_and_completion(self):
        for kind in ('mlx', 'cpu', 'mps'):
            with self.subTest(backend=kind):
                refused, calls, events, metrics = backend_case(kind, 'token')
                self.assertTrue(refused)
                self.assertEqual(calls, 1)
                self.assertEqual(events, [])
                self.assertIsNone(metrics)

    def test_before_deadline_still_completes(self):
        for kind in ('mlx', 'cpu', 'mps'):
            with self.subTest(backend=kind):
                refused, calls, events, metrics = backend_case(kind, 'before')
                self.assertFalse(refused)
                self.assertEqual(calls, 1)
                self.assertTrue(events)
                self.assertIsInstance(metrics, dict)


    def test_empty_mlx_completion_at_deadline_is_not_success(self):
        refused, calls, events, metrics = backend_case('mlx', 'empty')
        self.assertTrue(refused)
        self.assertEqual(calls, 1)
        self.assertEqual(events, [])
        self.assertIsNone(metrics)

    def test_torch_stopping_criterion_includes_exact_deadline(self):
        for kind in ('cpu', 'mps'):
            with self.subTest(backend=kind):
                fixture = fixtures.CPUBackendTests()
                fixture.setUp()
                try:
                    backend = object.__new__(backends.TorchCPUBackend if kind == 'cpu'
                                             else backends.TorchMPSBackend)
                    backend.model, backend.tokenizer = fixture.model, fixture.tokenizer
                    fixture.expected_device = backend.device
                    clock = [9.0]
                    with patch.object(backends.time, 'monotonic', side_effect=lambda: clock[0]):
                        backend.generate([], 2, lambda *_: None, Event(), 10.0)
                        stopping = fixture.model.generate.call_args.kwargs['stopping_criteria'][0]
                        self.assertFalse(stopping(None, None))
                        clock[0] = 10.0
                        self.assertTrue(stopping(None, None))
                finally:
                    fixture.doCleanups()


if __name__ == '__main__':
    unittest.main()

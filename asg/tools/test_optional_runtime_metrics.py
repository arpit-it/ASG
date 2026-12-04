# SPDX-License-Identifier: MPL-2.0
# Copyright 2026 Arpit Sinha
"""Real response serialization with injected backend/queue; no inference or sockets."""
from email.message import Message
import io
import json
from pathlib import Path
import queue
from types import SimpleNamespace
import unittest
from unittest.mock import patch

import qwen_server as server
import test_qwen_backends as fixtures


def response(metrics, streaming):
    class Executor:
        def submit(self, callback):
            self.callback = callback
    executor = Executor()
    original_queue = queue.Queue
    class Queue(original_queue):
        started = False
        def get(self, *args, **kwargs):
            if not self.started:
                self.started = True
                executor.callback()
            return super().get(*args, **kwargs)
    def generate(messages, tokens, publish, cancelled, deadline):
        publish('token', 'valid answer')
        return metrics
    backend = SimpleNamespace(kind='fixture', device='fixture', generate=generate)
    handler = object.__new__(server.create_handler(backend, executor, 'selected', Path('/fixture')))
    handler.path = '/v1/chat/completions'
    payload = json.dumps({'model': 'selected', 'messages': [{'role': 'user', 'content': 'fixed'}], 'stream': streaming}).encode()
    handler.headers = Message()
    handler.headers['Content-Type'] = 'application/json'
    handler.headers['Content-Length'] = str(len(payload))
    handler.rfile, handler.wfile = io.BytesIO(payload), io.BytesIO()
    handler.connection = SimpleNamespace(settimeout=lambda _: None)
    codes = []
    handler.send_headers = lambda code, *args: codes.append(code)
    with patch.object(server.queue, 'Queue', Queue):
        handler.do_POST()
    wire = handler.wfile.getvalue().decode()
    def reject(value):
        raise AssertionError('Non-JSON numeric constant: ' + value)
    if streaming:
        values = [json.loads(line[6:], parse_constant=reject) for line in wire.splitlines()
                  if line.startswith('data: ') and line != 'data: [DONE]']
    else:
        values = [json.loads(wire, parse_constant=reject)]
    return wire, values, codes


class OptionalRuntimeMetricsTests(unittest.TestCase):
    def test_invalid_optional_fields_preserve_answer_and_required_facts(self):
        for bad in [float('nan'), float('inf'), -float('inf'), -1, 1000000001,
                    True, 'PRIVATE_METRIC', {}, object(), 10**10000]:
            for field in ['tokens_per_second', 'peak_memory_gb']:
                for streaming in [False, True]:
                    with self.subTest(field=field, streaming=streaming, type=type(bad).__name__):
                        metrics = {'finish_reason': 'stop', 'prompt_tokens': 3,
                                   'completion_tokens': 2, 'tokens_per_second': 2.5,
                                   'peak_memory_gb': .1}
                        metrics[field] = bad
                        wire, values, codes = response(metrics, streaming)
                        terminal = next(v for v in values if 'metrics' in v)
                        self.assertIsNone(terminal['metrics'][field])
                        other = 'peak_memory_gb' if field == 'tokens_per_second' else 'tokens_per_second'
                        self.assertEqual(terminal['metrics'][other], metrics[other])
                        self.assertEqual(terminal['metrics']['prompt_tokens'], 3)
                        self.assertEqual(terminal['metrics']['completion_tokens'], 2)
                        self.assertEqual(terminal['choices'][0]['finish_reason'], 'stop')
                        self.assertEqual(terminal['model'], 'selected')
                        self.assertIn('valid answer', wire)
                        self.assertNotIn('PRIVATE_METRIC', wire)
                        self.assertEqual(codes, [200])
                        self.assertIs(metrics[field], bad)

    def test_mocked_mlx_nonfinite_metrics_use_valid_response_wire(self):
        fixture = fixtures.MLXTokenAccountingTests()
        fixture.setUp()
        try:
            fixture.results[0].generation_tps = float('nan')
            fixture.results[0].peak_memory = float('inf')
            metrics = fixture.generate()
            for streaming in [False, True]:
                _, values, _ = response(metrics, streaming)
                terminal = next(v for v in values if 'metrics' in v)
                self.assertIsNone(terminal['metrics']['tokens_per_second'])
                self.assertIsNone(terminal['metrics']['peak_memory_gb'])
        finally:
            fixture.doCleanups()

    def test_finite_metrics_and_absent_optional_fields_remain_unchanged(self):
        for metrics in [{'finish_reason': 'length', 'prompt_tokens': 3, 'completion_tokens': 2},
                        {'finish_reason': 'stop', 'tokens_per_second': 0, 'peak_memory_gb': 1000000000}]:
            for streaming in [False, True]:
                _, values, _ = response(metrics, streaming)
                terminal = next(v for v in values if 'metrics' in v)
                self.assertEqual(terminal['metrics'], metrics)

    def test_essential_serialization_corruption_refuses_privately(self):
        for bad in [float('nan'), object()]:
            for streaming in [False, True]:
                wire, values, codes = response({'finish_reason': 'stop', 'prompt_tokens': bad}, streaming)
                self.assertFalse(any('metrics' in v for v in values))
                self.assertTrue(any(v.get('error') == 'Generation response unavailable' for v in values))
                self.assertNotIn('[DONE]', wire)
                self.assertEqual(codes, [200] if streaming else [500])


if __name__ == '__main__':
    unittest.main()

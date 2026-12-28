# SPDX-License-Identifier: MPL-2.0
# Copyright 2026 Arpit Sinha
"""CLI, identity and deadline fixtures; these never claim live inference."""
from pathlib import Path
import subprocess
import hashlib
import json
import sys
import tempfile
import unittest

SCRIPT = Path(__file__).with_name('live_mlx_profile.py')
INDEX = 'model.safetensors.index.json'
CHECKPOINT_FILES = {
    'config.json': '{}',
    'tokenizer_config.json': '{}',
    INDEX: json.dumps({'weight_map': {'layer': 'weights.safetensors'}}),
    'weights.safetensors': '{}',
}


def write_checkpoint(checkpoint, files=CHECKPOINT_FILES):
    checkpoint.mkdir()
    for name, content in files.items():
        (checkpoint / name).write_text(content)


class ProbeRefusalTest(unittest.TestCase):
    def invoke(self, folder, *extra, optimized=False):
        output = Path(folder) / 'report.json'
        args = [sys.executable, '-B'] + (['-O'] if optimized else [])
        return subprocess.run(args + [str(SCRIPT), '--origin', 'http://127.0.0.1:1',
            '--model', 'synthetic', '--checkpoint', str(Path(folder) / 'PRIVATE-CHECKPOINT'),
            '--source-revision', 'a' * 40, '--output', str(output), *extra],
            capture_output=True, timeout=5), output

    def test_explicit_live_consent_required(self):
        with tempfile.TemporaryDirectory() as folder:
            result, output = self.invoke(folder)
            self.assertEqual(result.returncode, 2)
            self.assertFalse(output.exists())

    def test_existing_report_preserved_before_any_request(self):
        with tempfile.TemporaryDirectory() as folder:
            output = Path(folder) / 'report.json'
            output.write_text('retained evidence')
            result, _ = self.invoke(folder, '--confirm-live')
            self.assertNotEqual(result.returncode, 0)
            self.assertEqual(output.read_text(), 'retained evidence')

    def test_nonlocal_or_credentialed_origins_rejected(self):
        for origin in ('https://127.0.0.1:1', 'http://example.com',
                       'http://user:secret@127.0.0.1', 'http://127.0.0.1/private',
                       'http://127.0.0.1?private=1'):
            with self.subTest(origin=origin), tempfile.TemporaryDirectory() as folder:
                result, output = self.invoke(folder, '--confirm-live', '--origin', origin)
                self.assertNotEqual(result.returncode, 0)
                self.assertFalse(output.exists())
                self.assertNotIn(b'secret', result.stderr)

    def test_failure_has_no_private_diagnostics(self):
        with tempfile.TemporaryDirectory() as folder:
            result, output = self.invoke(folder, '--confirm-live')
            self.assertNotEqual(result.returncode, 0)
            self.assertFalse(output.exists())
            self.assertNotIn(folder.encode(), result.stderr)
            self.assertNotIn(b'Traceback', result.stderr)
            self.assertNotIn(b'PRIVATE-CHECKPOINT', result.stderr)

    def test_optimized_python_cannot_disable_acceptance_checks(self):
        with tempfile.TemporaryDirectory() as folder:
            result, output = self.invoke(folder, '--confirm-live', optimized=True)
            self.assertNotEqual(result.returncode, 0)
            self.assertFalse(output.exists())




class ProbeDeadlineTest(unittest.TestCase):
    def test_absolute_deadline_interrupts_headers_json_and_sse(self):
        import json
        import time
        from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
        from threading import Thread
        for stage, expected_stage in (
            ('headers', 'metadata'), ('json', 'metadata'), ('valid-json', 'metadata'),
            ('near-input', 'near_input_limit'), ('structured-sse', 'structured_sse'),
            ('disconnect-sse', 'disconnect'),
        ):
            with self.subTest(stage=stage), tempfile.TemporaryDirectory() as folder:
                seen = []
                class Handler(BaseHTTPRequestHandler):
                    def log_message(self, *_):
                        pass

                    def drip(self, prefix):
                        self.wfile.write(prefix)
                        self.wfile.flush()
                        for _ in range(400):
                            self.wfile.write(b' ')
                            self.wfile.flush()
                            time.sleep(.01)

                    def respond(self, value):
                        body = json.dumps(value).encode()
                        self.send_response(200)
                        self.send_header('Content-Length', str(len(body)))
                        self.end_headers()
                        self.wfile.write(body)

                    def do_GET(self):
                        seen.append(self.path)
                        try:
                            if stage == 'headers':
                                self.drip(b'HTTP/1.0 200 OK\r\nX-Drip: ')
                            elif stage == 'valid-json':
                                self.send_response(200)
                                self.end_headers()
                                self.drip(json.dumps({'backend': 'mlx', 'device': 'metal',
                                    'phase': 'idle', 'model': 'synthetic'}).encode())
                            elif stage == 'json':
                                self.send_response(200)
                                self.end_headers()
                                self.drip(b'{')
                            elif self.path == '/health':
                                self.respond({'backend': 'mlx', 'device': 'metal',
                                    'phase': 'idle', 'model': 'synthetic',
                                    'bridge_source_sha256': {
                                        name: hashlib.sha256(SCRIPT.with_name(name).read_bytes()).hexdigest()
                                        for name in ('qwen_server.py', 'qwen_backends.py')}})
                            else:
                                self.respond({'data': [{'id': 'synthetic', 'asg_request_limits': {
                                    'schema_version': 1, 'max_input_tokens': 4096,
                                    'max_output_tokens': 4096, 'checkpoint_context_tokens': None}}]})
                        except OSError:
                            pass

                    def do_POST(self):
                        body = json.loads(self.rfile.read(int(self.headers['Content-Length'])))
                        seen.append('stream' if body['stream'] else 'json-request')
                        metric = {'finish_reason': 'stop', 'prompt_tokens': 20,
                            'completion_tokens': 2, 'tokens_per_second': 10,
                            'peak_memory_gb': 5}
                        try:
                            if stage == 'near-input':
                                self.send_response(200)
                                self.end_headers()
                                self.wfile.write(b'{"PRIVATE-MARKER-DETAIL":')
                                self.rfile.read(1)  # Wait until the client closes.
                                return
                            if not body['stream']:
                                self.respond({'choices': [{'finish_reason': 'stop',
                                    'message': {'content': 'READY'}}], 'metrics': metric})
                                return
                            self.send_response(200)
                            self.end_headers()
                            if stage == 'structured-sse' or body['max_tokens'] == 4096:
                                self.drip(b'data: {')
                            else:
                                for part in ('{ "status": "ready",', '"count": 3 }'):
                                    event = {'choices': [{'delta': {'content': part}}]}
                                    self.wfile.write(b'data: ' + json.dumps(event).encode() + b'\n\n')
                                self.wfile.write(b'data: ' + json.dumps({'metrics': metric}).encode() + b'\n\ndata: [DONE]\n\n')
                        except OSError:
                            pass

                server = ThreadingHTTPServer(('127.0.0.1', 0), Handler)
                worker = Thread(target=server.serve_forever, daemon=True)
                worker.start()
                try:
                    checkpoint = Path(folder) / 'checkpoint'
                    write_checkpoint(checkpoint)
                    output = Path(folder) / 'report.json'
                    wrapper = ('import importlib.metadata,runpy,sys; '
                        'importlib.metadata.version=lambda _: "fixture-only"; '
                        'sys.argv=sys.argv[1:];runpy.run_path(sys.argv[0],run_name="__main__")')
                    flags = []
                    if stage == 'near-input':
                        # Exercise a real socket timeout before the absolute timer.
                        # The marker probe restores this idle wait after headers.
                        wrapper = """
import http.client
connect = http.client.HTTPConnection.connect
def short_wait(self):
    connect(self)
    self.timeout = .05
http.client.HTTPConnection.connect = short_wait
""" + wrapper
                        flags = ['--check-near-input-limit', '--require-bridge-source',
                                 '--require-response-model']
                    started = time.monotonic()
                    result = subprocess.run([sys.executable, '-B', '-c', wrapper, str(SCRIPT),
                        '--origin', 'http://127.0.0.1:' + str(server.server_port),
                        '--checkpoint', str(checkpoint), '--model', 'synthetic',
                        '--source-revision', 'a' * 40, '--output', str(output),
                        '--operation-timeout', '5' if flags else '.25', '--confirm-live', *flags],
                        capture_output=True, timeout=2)
                    self.assertLess(time.monotonic() - started, 2)
                    self.assertNotEqual(result.returncode, 0)
                    self.assertFalse(output.exists())
                    self.assertNotIn(b'Traceback', result.stderr)
                    self.assertEqual(result.stdout, b'')
                    self.assertEqual(result.stderr.decode(),
                        f'Live regression timed out at {expected_stage}. No passing report written. '
                        'Check that the owned runtime is healthy and idle before retrying '
                        'with a new output path.\n')
                    if stage == 'near-input':
                        self.assertEqual(seen, ['/health', '/v1/models', 'json-request'])
                    if stage == 'valid-json':
                        self.assertEqual(seen, ['/health'], 'Expired valid JSON must not advance to inventory')
                    if stage == 'structured-sse':
                        self.assertEqual(seen.count('stream'), 1)
                    if stage == 'disconnect-sse':
                        self.assertEqual(seen.count('stream'), 2)
                finally:
                    server.shutdown()
                    server.server_close()
                    worker.join(timeout=1)



class ProbeIdentityTest(unittest.TestCase):
    """Owned synthetic HTTP checks only; never evidence of real inference."""

    def probe(self, folder, stage=None, identity='other-model', omit=False, *, bridge_source=None, require_bridge_source=False,
              input_limit=False, refusal_status=400, require_response_model=False, refusal_body=None, actual_handler=False, near_input_limit=False, marker_failure=None, duplicate_stage=None, duplicate_key="model", duplicate_escaped=False, duplicate_identical=False, metadata_growth=False, metadata_size=None, weight_inventory_change=False, output_mode=None,
              checkpoint_files=CHECKPOINT_FILES, prepare_checkpoint=None, change=None, error_event=None,
              compact_refusal=None, discovery=None, observe_timeouts=False):
        import json
        from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
        from threading import Thread
        seen = []

        class Handler(BaseHTTPRequestHandler):
            def log_message(self, *_):
                pass

            def encoded(self, value, name):
                raw = json.dumps(value)
                if duplicate_stage is not None and name == duplicate_stage:
                    token = json.dumps(duplicate_key) + ':'
                    if duplicate_identical:
                        first = json.dumps(value[duplicate_key])
                    elif duplicate_key == 'bridge_source_sha256':
                        first = '{}'
                    else:
                        first = '"PRIVATE_DUPLICATE"'
                    key = ('"mo\\u0064el"' if duplicate_escaped else json.dumps(duplicate_key))
                    raw = raw.replace(token, key + ':' + first + ',' + token, 1)
                return raw.encode()

            def respond(self, value, name=None):
                status = 200
                if discovery and name in ('health', 'models'):
                    stage = seen[-1] if name == 'health' and seen else name
                    status = discovery(stage, value)
                body = self.encoded(value, name or getattr(self, 'response_stage', None))
                self.send_response(status)
                self.send_header('Content-Length', str(len(body)))
                self.end_headers()
                self.wfile.write(body)

            def do_GET(self):
                if output_mode in ('equal', 'inside', 'relative', 'alias', 'case-alias',
                                   'dangling', 'missing-parent', 'file-parent'):
                    seen.append('unexpected-get-before-refusal')
                if self.path == '/health':
                    health = {'backend': 'mlx', 'device': 'metal',
                              'phase': 'idle', 'model': 'synthetic'}
                    if bridge_source is not None:
                        health['bridge_source_sha256'] = bridge_source
                    self.respond(health, "health")
                else:
                    self.respond({'data': [{'id': 'synthetic', 'asg_request_limits': {
                        'schema_version': 1, 'max_input_tokens': 4096,
                        'max_output_tokens': 4096, 'checkpoint_context_tokens': None}}]}, 'models')

            def identified(self, value, name):
                self.response_stage = name
                if change and name == change[0]:
                    _, field, replacement = change
                    target = value['choices'][0] if field in ('finish_reason', 'index') else value
                    target[field] = replacement
                if not (omit is True or omit == name):
                    value['model'] = identity if stage == name else 'synthetic'
                return value

            def do_POST(self):
                request = json.loads(self.rfile.read(int(self.headers['Content-Length'])))
                if near_input_limit and request['messages'][0]['content'].count('Record ') == 237:
                    seen.append('near-input')
                    metric = {'finish_reason': 'stop', 'prompt_tokens': 4083,
                              'completion_tokens': 12, 'tokens_per_second': 1, 'peak_memory_gb': 1}
                    self.respond(self.identified({'choices': [{'finish_reason': 'stop',
                        'message': {'content': 'RUBY-739|CEDAR-416'}}], 'metrics': metric}, 'near-input'))
                    return
                if input_limit and len(request['messages'][0]['content']) > 12000:
                    seen.append('input-limit')
                    self.send_response(refusal_status)
                    self.end_headers()
                    self.wfile.write(json.dumps(refusal_body if refusal_body is not None else {
                        'error': 'Input exceeds 4096-token limit; shorten the request',
                    }).encode())
                    return
                name = ('retry' if 'json' in seen else 'json') if not request['stream'] else (
                    'disconnect' if request['max_tokens'] == 4096 else 'structured')
                seen.append(name)
                if output_mode in ('retarget', 'retarget-case-alias') and name == 'retry':
                    alias = Path(folder) / 'output-alias'
                    alias.unlink()
                    alias.symlink_to(Path(folder) / ('CHECKPOINT' if output_mode == 'retarget-case-alias' else 'checkpoint'), target_is_directory=True)
                metric = {'finish_reason': 'stop', 'prompt_tokens': 20,
                    'completion_tokens': 2, 'tokens_per_second': 10, 'peak_memory_gb': 5}
                if not request['stream']:
                    self.respond(self.identified({'choices': [{'finish_reason': 'stop',
                        'message': {'content': 'READY'}}], 'metrics': metric}, name))
                    return

                def frame(stage, value):
                    prefix = b''
                    if stage == error_event:
                        prefix = b'event:error\n' if value is None else b'event: error\n'
                    data = (b'[DONE]' if value is None else
                            self.encoded(self.identified(value, stage), stage))
                    return prefix + b'data: ' + data + b'\n\n'

                parts = ('1',) if name == 'disconnect' else ('{"status":', '"ready","count":3}')
                body = b''.join(frame(name + '-late' if index else name,
                    {'choices': [{'delta': {'content': part}}]}) for index, part in enumerate(parts))
                body += frame(name + '-finish', {'choices': [{'delta': {}, 'finish_reason': 'stop'}],
                    'metrics': metric})
                body += frame(name + '-done', None)
                if name == compact_refusal:
                    # A reader that only matches "data: " would skip this refusal.
                    body = b'data:{"model":"synthetic","error":"PRIVATE_DETAIL"}\n\n' + body
                self.send_response(200)
                self.send_header('Content-Length', str(len(body)))
                self.end_headers()
                self.wfile.write(body)

        executor = None
        if actual_handler:
            # Exercise the production framing; this backend/telemetry is wholly
            # synthetic and never loads weights or contacts the owner's bridge.
            from concurrent.futures import ThreadPoolExecutor
            from qwen_server import create_handler
            from qwen_backends import GenerationCancelled, RequestTokenLimitError

            class SyntheticBackend:
                kind = 'mlx'
                device = 'metal'
                declared_context_tokens = 262144

                def generate(self, messages, tokens, publish, cancelled, deadline):
                    import time
                    records = messages[0]['content'].count('Record ')
                    if near_input_limit and records == 237:
                        seen.append('near-input')
                        if marker_failure == 'oversized':
                            raise RequestTokenLimitError()
                        if marker_failure == 'private-error':
                            raise ValueError('PRIVATE-MARKER-DETAIL')
                        publish('token', 'PRIVATE-MARKER-DETAIL' if marker_failure == 'wrong-marker'
                                else 'RUBY-739|CEDAR-416')
                        return {'finish_reason': 'length' if marker_failure == 'truncated' else 'stop',
                                'prompt_tokens': 100 if marker_failure == 'small-count' else 4097
                                if marker_failure == 'over-count' else 4083,
                                'completion_tokens': 12, 'tokens_per_second': 1, 'peak_memory_gb': 1}
                    if len(messages[0]['content']) > 12000:
                        seen.append('input-limit')
                        raise RequestTokenLimitError()
                    name = ('structured' if tokens == 128 else 'disconnect'
                            if tokens == 4096 else 'retry' if 'json' in seen else 'json')
                    seen.append(name)
                    if name == 'structured':
                        # Ensure a real control heartbeat precedes the tokens.
                        time.sleep(1.1)
                        parts = ('{"status":', '"ready","count":3}')
                    else:
                        parts = ('1',) if name == 'disconnect' else ('READY',)
                    for part in parts:
                        publish('token', part)
                    if name == 'disconnect':
                        if not cancelled.wait(5):
                            raise TimeoutError('Synthetic disconnect did not settle')
                        raise GenerationCancelled()
                    return {'finish_reason': 'stop', 'prompt_tokens': 12,
                            'completion_tokens': 8, 'tokens_per_second': 1,
                            'peak_memory_gb': 1}

            executor = ThreadPoolExecutor(max_workers=1)
            Handler = create_handler(SyntheticBackend(), executor, 'synthetic',
                                     Path(folder) / 'checkpoint')
        checkpoint = Path(folder) / 'checkpoint'
        write_checkpoint(checkpoint, checkpoint_files)
        if prepare_checkpoint is not None:
            prepare_checkpoint(checkpoint)
        if metadata_size is not None:
            (checkpoint / 'config.json').write_bytes(b'x' * metadata_size)
        output = Path(folder) / 'report.json'
        if output_mode in ('case-alias', 'retarget-case-alias'):
            case_alias = Path(folder) / 'CHECKPOINT'
            if not case_alias.exists() or not case_alias.samefile(checkpoint):
                raise unittest.SkipTest('Fixture filesystem has distinct case-sensitive paths.')
        if output_mode == 'case-alias':
            output = case_alias / 'new.safetensors'
        elif output_mode == 'equal':
            output = checkpoint
        elif output_mode == 'inside':
            output = checkpoint / 'new.safetensors'
        elif output_mode == 'relative':
            import os
            output = Path(os.path.relpath(checkpoint / 'new.safetensors'))
        elif output_mode in ('alias', 'retarget', 'retarget-case-alias'):
            outside = Path(folder) / 'outside'
            outside.mkdir()
            alias = Path(folder) / 'output-alias'
            alias.symlink_to(checkpoint if output_mode == 'alias' else outside,
                             target_is_directory=True)
            output = alias / 'new.safetensors'
        elif output_mode == 'dangling':
            output.symlink_to(Path(folder) / 'absent-target')
        elif output_mode == 'missing-parent':
            output = Path(folder) / 'absent-parent' / 'report.json'
        elif output_mode == 'file-parent':
            parent_file = Path(folder) / 'parent-file'
            parent_file.write_text('retained parent')
            output = parent_file / 'report.json'
        elif output_mode == 'outside-extension':
            output = Path(folder) / 'report.safetensors'
        server = ThreadingHTTPServer(('127.0.0.1', 0), Handler)
        server.daemon_threads = True
        worker = Thread(target=server.serve_forever, daemon=True)
        worker.start()
        wrapper = ('import importlib.metadata,runpy,sys; '
            'importlib.metadata.version=lambda _: "fixture-only"; '
            'sys.argv=sys.argv[1:];runpy.run_path(sys.argv[0],run_name="__main__")')
        if observe_timeouts:
            # Observe the real socket on both sides of getresponse(), including
            # HTTP/1.0 where the response file retains a detached socket.
            wrapper = """
import http.client
send = http.client.HTTPConnection.request
headers = http.client.HTTPConnection.getresponse

def request(self, method, path, body=None, *args, **kwargs):
    self.marker = (body or '').count('Record ') == 237
    send(self, method, path, body, *args, **kwargs)
    print('sent', self.timeout, self.sock.gettimeout())
    if self.marker:
        # Charge synthetic elapsed time without a multi-second sleep.
        self.deadline -= 3

def getresponse(self):
    sock = self.sock
    print('headers', self.marker, sock.gettimeout())
    response = headers(self)
    if self.marker:
        read = response.read
        def read_marker(*args, **kwargs):
            print('body', sock.gettimeout())
            return read(*args, **kwargs)
        response.read = read_marker
    return response

http.client.HTTPConnection.request = request
http.client.HTTPConnection.getresponse = getresponse
""" + wrapper
        if metadata_growth:
            # Grow only this owned fixture after opening, before the real read.
            wrapper = ("from pathlib import Path\n"
                       "original_open=Path.open\n"
                       "def grow_before_read(self,*a,**k):\n"
                       " stream=original_open(self,*a,**k)\n"
                       " if self.name=='config.json' and a and a[0]=='rb':\n"
                       "  with original_open(self,'wb') as output: output.write(b'x'*1048577)\n"
                       " return stream\n"
                       "Path.open=grow_before_read\n" + wrapper)
        if weight_inventory_change:
            wrapper = ("from pathlib import Path\n"
                       "original_open=Path.open\n"
                       "def guard_open(self,*a,**k):\n"
                       " if self.suffix=='.safetensors': raise AssertionError('weight read')\n"
                       " return original_open(self,*a,**k)\n"
                       "Path.open=guard_open\n"
                       "original_glob=Path.glob\n"
                       "calls=0\n"
                       "def change_inventory(self,pattern,*a,**k):\n"
                       " global calls\n"
                       " if self.name=='checkpoint' and pattern=='*.safetensors':\n"
                       "  calls+=1\n"
                       "  if calls==2:\n"
                       "   for item in original_glob(self,pattern): item.unlink()\n"
                       " return original_glob(self,pattern,*a,**k)\n"
                       "Path.glob=change_inventory\n" + wrapper)
        try:
            result = subprocess.run([sys.executable, '-B', '-c', wrapper, str(SCRIPT),
                '--origin', 'http://127.0.0.1:' + str(server.server_port),
                '--checkpoint', str(checkpoint), '--model', 'synthetic',
                '--source-revision', 'a' * 40, '--output', str(output),
                *(['--operation-timeout', '47'] if observe_timeouts else []),
                '--confirm-live', *(['--require-bridge-source'] if require_bridge_source else []),
                *(['--check-input-limit'] if input_limit else []),
                *(['--check-near-input-limit'] if near_input_limit else []),
                *(['--require-response-model'] if require_response_model else [])],
                capture_output=True, timeout=10 if actual_handler else 5)
            return result, output, seen
        finally:
            server.shutdown()
            server.server_close()
            worker.join(timeout=1)
            if executor is not None:
                executor.shutdown()

    def test_complete_index_counts_distinct_shards_once(self):
        index = json.dumps({'weight_map': {'a': 'weights.safetensors',
                                           'b': 'second.safetensors',
                                           'c': 'weights.safetensors'}})
        with tempfile.TemporaryDirectory() as folder:
            result, output, seen = self.probe(folder, checkpoint_files={
                **CHECKPOINT_FILES, INDEX: index, 'second.safetensors': 'xyz',
                'tokenizer.json': 'PRIVATE tokenizer'})
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertEqual(seen, ['json', 'structured', 'disconnect', 'retry'])
            report = json.loads(output.read_text())
            self.assertEqual(report['metadata_sha256'][INDEX], hashlib.sha256(index.encode()).hexdigest())
            self.assertEqual(report['weights'], {'file_count': 2, 'disk_bytes': 5})

    def test_weight_aliasing_metadata_refuses_before_completions(self):
        files = {**CHECKPOINT_FILES, 'tokenizer.json': 'PRIVATE tokenizer'}
        for name, symbolic in (('config.json', False), ('tokenizer_config.json', False),
                               ('tokenizer.json', False), (INDEX, False), ('tokenizer.json', True)):
            with self.subTest(name=name, symbolic=symbolic), tempfile.TemporaryDirectory() as folder:
                def link_files(checkpoint):
                    weight = checkpoint / 'weights.safetensors'
                    metadata = checkpoint / name
                    if symbolic:
                        metadata.unlink()
                        metadata.symlink_to(weight.name)
                    else:
                        weight.unlink()
                        weight.hardlink_to(metadata)

                retained = Path(folder) / 'previous.json'
                retained.write_text('previous evidence')
                result, output, seen = self.probe(
                    folder, checkpoint_files=files, prepare_checkpoint=link_files)
                self.assertEqual(seen, [])
                self.assertNotEqual(result.returncode, 0)
                self.assertFalse(output.exists())
                self.assertEqual(retained.read_text(), 'previous evidence')
                self.assertIn(b'weight', result.stderr)
                for private in (b'PRIVATE', folder.encode(), name.encode(), b'Traceback'):
                    self.assertNotIn(private, result.stdout + result.stderr)
                checkpoint = Path(folder) / 'checkpoint'
                self.assertTrue((checkpoint / 'weights.safetensors').samefile(checkpoint / name))
                original = 'weights.safetensors' if symbolic else name
                self.assertEqual((checkpoint / original).read_text(), files[original])

    def test_refuse_incomplete_or_ambiguous_weight_inventory(self):
        for change in (
            {INDEX: '{"weight_map":{"a":"weights.safetensors","b":"PRIVATE.safetensors"}}'},
            {INDEX: '{"weight_map":{"a":"PRIVATE.safetensors"}}'},
            {'extra.safetensors': 'extra'},
            {'weights.safetensors': ''},
            {INDEX: '{}'},
            {INDEX: '{"weight_map":{}}'},
            {INDEX: '{"weight_map":{"":"weights.safetensors"}}'},
            {INDEX: '{"weight_map":{"a":false}}'},
            {INDEX: r'{"weight_map":{"a":"PRIVATE.safetensors","\u0061":"weights.safetensors"}}'},
            {INDEX: '{"weight_map":{"a":"../weights.safetensors"}}'},
        ):
            with self.subTest(change=change), tempfile.TemporaryDirectory() as folder:
                result, output, seen = self.probe(
                    folder, checkpoint_files={**CHECKPOINT_FILES, **change})
                self.assertNotEqual(result.returncode, 0)
                self.assertEqual(seen, [])
                self.assertFalse(output.exists())
                self.assertIn(b'weight', result.stderr)
                for private in (b'PRIVATE', folder.encode(), b'Traceback'):
                    self.assertNotIn(private, result.stdout + result.stderr)

    def test_report_uses_the_validated_weight_inventory(self):
        with tempfile.TemporaryDirectory() as folder:
            result, output, _ = self.probe(folder, weight_inventory_change=True)
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertEqual(json.loads(output.read_text())['weights'],
                             {'file_count': 1, 'disk_bytes': 2})

    def test_metadata_growth_after_open_refuses_report(self):
        with tempfile.TemporaryDirectory() as folder:
            result, output, _ = self.probe(folder, metadata_growth=True)
            self.assertNotEqual(result.returncode, 0)
            self.assertFalse(output.exists())
            self.assertEqual((Path(folder) / 'checkpoint/config.json').stat().st_size, 1048577)
            self.assertNotIn(b'PRIVATE', result.stderr)

    def test_exact_metadata_limit_preserves_report(self):
        with tempfile.TemporaryDirectory() as folder:
            result, output, _ = self.probe(folder, metadata_size=1048576)
            self.assertEqual(result.returncode, 0, result.stderr)
            report = json.loads(output.read_text())
            self.assertEqual(report['metadata_sha256']['config.json'], hashlib.sha256(b'x' * 1048576).hexdigest())

    def test_only_near_input_headers_use_remaining_operation_time(self):
        with tempfile.TemporaryDirectory() as folder:
            result, output, seen = self.probe(folder, actual_handler=True,
                require_bridge_source=True, require_response_model=True,
                input_limit=True, near_input_limit=True, observe_timeouts=True)
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertTrue(output.exists())
            self.assertEqual(seen, ['input-limit', 'near-input', 'json', 'structured', 'disconnect', 'retry'])
            lines = result.stdout.decode().splitlines()
            sent = [line.split()[1:] for line in lines if line.startswith('sent ')]
            self.assertGreaterEqual(len(sent), len(seen))
            for connect, after_send in sent:
                self.assertEqual((float(connect), float(after_send)), (30, 30))
            headers = [line.split()[1:] for line in lines if line.startswith('headers ')]
            self.assertEqual(len(headers), len(sent))
            self.assertEqual([flag for flag, _ in headers].count('True'), 1)
            for marker, timeout in headers:
                if marker == 'True':
                    self.assertGreater(float(timeout), 30)
                    self.assertLessEqual(float(timeout), 47 - 3)
                else:
                    self.assertEqual(float(timeout), 30)
            self.assertEqual([float(line.split()[1]) for line in lines if line.startswith('body ')], [30])

    def test_near_input_limit_real_handler_and_failures(self):
        import json

        for failure in (None, 'oversized', 'wrong-marker', 'truncated',
                        'small-count', 'over-count', 'private-error'):
            with self.subTest(failure=failure), tempfile.TemporaryDirectory() as folder:
                result, output, seen = self.probe(folder, actual_handler=True,
                    require_bridge_source=True, require_response_model=True,
                    input_limit=True, near_input_limit=True, marker_failure=failure)
                accepted = failure is None
                self.assertEqual(result.returncode == 0, accepted, result.stderr)
                self.assertEqual(output.exists(), accepted)
                self.assertEqual(seen, ['input-limit', 'near-input', 'json', 'structured', 'disconnect', 'retry']
                                 if accepted else ['input-limit', 'near-input'])
                self.assertNotIn(b'PRIVATE-MARKER-DETAIL', result.stderr + result.stdout)
                if accepted:
                    report = json.loads(output.read_text())
                    check = report['checks']['near_input_limit']
                    self.assertTrue(check['marker_match'])
                    self.assertEqual(check['prompt_sha256'],
                        '69d37e7046f4ba145cf303ddd556b317dcc32dccac67459c12469c135d7cba22')
                    self.assertEqual(check['metrics']['prompt_tokens'], 4083)
                    self.assertEqual(report['dependencies']['mlx'], 'fixture-only')
                    self.assertNotIn('RUBY-739', output.read_text())
                else:
                    self.assertIn(b'failed at near_input_limit;', result.stderr)
                    self.assertNotIn(b'timed out', result.stderr)

    def test_near_input_limit_requires_both_strict_guards_and_exact_identity(self):
        import hashlib

        expected = {name: hashlib.sha256(SCRIPT.with_name(name).read_bytes()).hexdigest()
                    for name in ('qwen_server.py', 'qwen_backends.py')}
        for source, identity in ((False, False), (True, False), (False, True)):
            with self.subTest(source=source, identity=identity), tempfile.TemporaryDirectory() as folder:
                result, output, seen = self.probe(folder, near_input_limit=True,
                    require_bridge_source=source, require_response_model=identity,
                    bridge_source=expected)
                self.assertEqual(result.returncode, 2)
                self.assertEqual(seen, [])
                self.assertFalse(output.exists())
        for kwargs in ({'stage': 'near-input'}, {'omit': 'near-input'}):
            with self.subTest(kwargs=kwargs), tempfile.TemporaryDirectory() as folder:
                result, output, seen = self.probe(folder, near_input_limit=True,
                    require_bridge_source=True, require_response_model=True,
                    bridge_source=expected, **kwargs)
                self.assertNotEqual(result.returncode, 0)
                self.assertEqual(seen, ['near-input'])
                self.assertFalse(output.exists())
                self.assertNotIn(b'other-model', result.stderr + result.stdout)

    def test_unpublishable_destination_refuses_before_requests(self):
        for mode in ('dangling', 'missing-parent', 'file-parent'):
            with self.subTest(mode=mode), tempfile.TemporaryDirectory() as folder:
                result, output, seen = self.probe(folder, output_mode=mode)
                self.assertNotEqual(result.returncode, 0)
                self.assertEqual(seen, [])
                self.assertFalse(output.exists())
                self.assertNotIn(folder.encode(), result.stderr)
                self.assertNotIn(b'Traceback', result.stderr)
                if mode == 'dangling':
                    self.assertTrue(output.is_symlink())
                    self.assertEqual(output.readlink(), Path(folder) / 'absent-target')
                elif mode == 'file-parent':
                    self.assertEqual((Path(folder) / 'parent-file').read_text(), 'retained parent')
                else:
                    self.assertFalse(output.parent.exists())

    def test_report_output_cannot_mutate_checkpoint(self):
        import hashlib
        expected = {name: hashlib.sha256(SCRIPT.with_name(name).read_bytes()).hexdigest()
                    for name in ('qwen_server.py', 'qwen_backends.py')}
        for mode in ('equal', 'inside', 'relative', 'alias', 'retarget'):
            with self.subTest(mode=mode), tempfile.TemporaryDirectory() as folder:
                result, output, seen = self.probe(folder, bridge_source=expected,
                    require_bridge_source=True, require_response_model=True,
                    output_mode=mode)
                self.assertNotEqual(result.returncode, 0)
                if mode == 'equal':
                    self.assertTrue(output.is_dir())
                else:
                    self.assertFalse(output.exists())
                self.assertEqual(seen, ['json', 'structured', 'disconnect', 'retry']
                                 if mode == 'retarget' else [])
                checkpoint = Path(folder) / 'checkpoint'
                self.assertEqual({p.name: p.read_text() for p in checkpoint.iterdir()},
                                 CHECKPOINT_FILES)
                self.assertNotIn(folder.encode(), result.stderr)
                self.assertNotIn(b'Traceback', result.stderr)

    def test_case_alias_output_cannot_mutate_checkpoint(self):
        import hashlib
        expected = {name: hashlib.sha256(SCRIPT.with_name(name).read_bytes()).hexdigest()
                    for name in ('qwen_server.py', 'qwen_backends.py')}
        for mode in ('case-alias', 'retarget-case-alias'):
            with self.subTest(mode=mode), tempfile.TemporaryDirectory() as folder:
                result, output, seen = self.probe(folder, bridge_source=expected,
                    require_bridge_source=True, require_response_model=True,
                    output_mode=mode)
                self.assertNotEqual(result.returncode, 0)
                self.assertFalse(output.exists())
                self.assertEqual(seen, [] if mode == 'case-alias' else
                                 ['json', 'structured', 'disconnect', 'retry'])
                checkpoint = Path(folder) / 'checkpoint'
                self.assertEqual({p.name: p.read_text() for p in checkpoint.iterdir()},
                                 CHECKPOINT_FILES)
                self.assertNotIn(folder.encode(), result.stderr)

    def test_outside_report_extension_does_not_change_checkpoint(self):
        import hashlib
        import json
        expected = {name: hashlib.sha256(SCRIPT.with_name(name).read_bytes()).hexdigest()
                    for name in ('qwen_server.py', 'qwen_backends.py')}
        with tempfile.TemporaryDirectory() as folder:
            result, output, _ = self.probe(folder, bridge_source=expected,
                require_bridge_source=True, require_response_model=True,
                output_mode='outside-extension')
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertEqual(json.loads(output.read_text())['weights']['file_count'], 1)
            checkpoint = Path(folder) / 'checkpoint'
            self.assertEqual(len(list(checkpoint.glob('*.safetensors'))), 1)
            self.assertEqual((checkpoint / 'weights.safetensors').read_text(), '{}')

    def test_failed_discovery_stops_before_request_or_retry(self):
        source = {name: hashlib.sha256(SCRIPT.with_name(name).read_bytes()).hexdigest()
                  for name in ('qwen_server.py', 'qwen_backends.py')}
        posts = ['input-limit', 'json', 'structured', 'disconnect']
        checks = ['health', 'models', 'input-limit', 'models', 'disconnect']
        for target, status, change in (
            ('health', 200, {'model': 'PRIVATE_OTHER'}),
            ('health', 200, {'status': 'loading'}),
            ('health', 200, {'streaming': False}),
            ('health', 200, {'error': False}),
            ('health', 200, {'code': 'request_token_limit'}),
            ('models', 200, {'error': 'PRIVATE_ERROR'}),
            ('models', 200, {'code': 'request_token_limit'}),
            ('models', 200, {'status': 'failed'}),
            ('input-limit', 200, {'error': 'PRIVATE_ERROR'}),
            ('input-limit', 200, {'status': None}),
            ('input-limit', 200, {'streaming': None}),
            ('disconnect', 503, {}),
            ('disconnect', 200, {'streaming': 1}),
            ('disconnect', 200, {'streaming': 'false'}),
            ('disconnect', 200, {'model': 'PRIVATE_OTHER'}),
            ('disconnect', 200, {'device': 'cpu'}),
            ('disconnect', 200, {'backend': 'torch'}),
            ('disconnect', 200, {'code': 'request_token_limit'}),
            ('disconnect', 200, {'bridge_source_sha256': {}}),
        ):
            with self.subTest(target=target, status=status, change=change), tempfile.TemporaryDirectory() as folder:
                observed = []

                def discovery(stage, value):
                    observed.append(stage)
                    if stage == target:
                        value.update(change)
                        return status
                    return 200

                result, output, seen = self.probe(folder, bridge_source=source,
                    require_bridge_source=True, input_limit=True, discovery=discovery)
                self.assertNotEqual(result.returncode, 0)
                self.assertFalse(output.exists())
                self.assertEqual(observed, checks[:checks.index(target) + 1])
                self.assertEqual(seen, posts[:posts.index(target) + 1] if target in posts else [])
                self.assertNotIn(b'PRIVATE', result.stderr + result.stdout)
                self.assertNotIn(b'Traceback', result.stderr)

    def test_recovery_rechecks_model_and_typed_limits_before_retry(self):
        source = {name: hashlib.sha256(SCRIPT.with_name(name).read_bytes()).hexdigest()
                  for name in ('qwen_server.py', 'qwen_backends.py')}
        for target, change, limits in (
            ('input-limit', {'error': 'PRIVATE_FAILURE'}, {}),
            ('input-limit', {}, {'schema_version': True}),
            ('input-limit', {}, {'max_input_tokens': 7}),
            ('disconnect', {'id': 'PRIVATE_OTHER'}, {}),
            ('disconnect', {'status': 'loading'}, {}),
            ('disconnect', {}, {'max_output_tokens': 4096.0}),
            ('disconnect', {}, {'checkpoint_context_tokens': 8192}),
        ):
            with self.subTest(target=target, change=change, limits=limits), tempfile.TemporaryDirectory() as folder:
                observed = []

                def discovery(stage, value):
                    if stage == 'models' and observed[-1] == target:
                        entry = value['data'][0]
                        entry.update(change)
                        entry['asg_request_limits'].update(limits)
                    observed.append(stage)
                    return 200

                result, output, seen = self.probe(folder, bridge_source=source, input_limit=True,
                    require_bridge_source=True, require_response_model=True, discovery=discovery)
                self.assertEqual(seen, ['input-limit'] if target == 'input-limit' else
                                 ['input-limit', 'json', 'structured', 'disconnect'])
                self.assertEqual(observed[-2:], [target, 'models'])
                self.assertNotEqual(result.returncode, 0)
                self.assertFalse(output.exists())
                self.assertIn(f"failed at {target.replace('-', '_')};".encode(), result.stderr)
                for private in (b'PRIVATE', folder.encode(), b'Traceback'):
                    self.assertNotIn(private, result.stdout + result.stderr)

    def test_profile_requires_one_ready_model_before_completions(self):
        def conflicting(entry):
            limits = {**entry['asg_request_limits'], 'max_input_tokens': 7}
            return [entry, {**entry, 'asg_request_limits': limits}]

        for case, inventory in (
            ('conflicting limits', conflicting),
            ('repeated model', lambda entry: [entry, entry]),
            ('additional malformed record', lambda entry: [entry, None]),
            ('missing record', lambda entry: []),
            ('malformed record', lambda entry: [None]),
            ('wrong model', lambda entry: [{**entry, 'id': 'PRIVATE_MODEL'}]),
            ('reported error', lambda entry: [{**entry, 'error': 'PRIVATE_ERROR'}]),
            ('false error', lambda entry: [{**entry, 'error': False}]),
            ('refusal', lambda entry: [{**entry, 'error': None, 'code': 'request_token_limit'}]),
            ('not ready', lambda entry: [{**entry, 'status': 'loading'}]),
            ('null status', lambda entry: [{**entry, 'status': None}]),
        ):
            with self.subTest(case=case), tempfile.TemporaryDirectory() as folder:
                def discovery(stage, value):
                    if stage == 'models':
                        value['data'] = inventory(value['data'][0])
                    return 200

                result, output, seen = self.probe(
                    folder, discovery=discovery, require_response_model=True)
                self.assertEqual(seen, [])
                self.assertNotEqual(result.returncode, 0)
                self.assertFalse(output.exists())
                for private in (b'PRIVATE', folder.encode(), b'Traceback'):
                    self.assertNotIn(private, result.stdout + result.stderr)

    def test_discovery_allows_null_errors_and_waits_for_idle(self):
        observed = []

        def discovery(stage, value):
            observed.append(stage)
            value.update(error=None, status='ready')
            if stage == 'models':
                value['data'][0].update(error=None, status='ready')
            else:
                value['streaming'] = True
            if stage == 'disconnect' and observed.count(stage) == 1:
                value['phase'] = 'writing'
            return 200

        with tempfile.TemporaryDirectory() as folder:
            result, output, seen = self.probe(folder, discovery=discovery)
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertTrue(output.exists())
            self.assertEqual(observed, ['health', 'models', 'disconnect', 'disconnect', 'models'])
            self.assertEqual(seen, ['json', 'structured', 'disconnect', 'retry'])

    def test_contradictory_completions_do_not_publish_profiles(self):
        for options, posts in (
            ({'change': ('json', 'error', 'PRIVATE_DETAIL')}, 1),
            ({'change': ('structured', 'code', 'request_token_limit')}, 2),
            ({'change': ('structured-late', 'finish_reason', 'length')}, 2),
            ({'change': ('structured-finish', 'finish_reason', 'length')}, 2),
            ({'error_event': 'structured-done'}, 2),
            ({'compact_refusal': 'structured'}, 2),
            ({'compact_refusal': 'disconnect'}, 3),
            ({'error_event': 'disconnect'}, 3),
            ({'change': ('disconnect', 'error', False)}, 3),
            ({'change': ('disconnect', 'finish_reason', 'length')}, 3),
            ({'change': ('retry', 'finish_reason', 'length')}, 4),
            ({'change': ('retry', 'code', 'request_token_limit')}, 4),
        ):
            with self.subTest(options=options), tempfile.TemporaryDirectory() as folder:
                result, output, seen = self.probe(folder, require_response_model=True, **options)
                self.assertNotEqual(result.returncode, 0)
                self.assertFalse(output.exists())
                self.assertEqual(seen, ['json', 'structured', 'disconnect', 'retry'][:posts])
                self.assertNotIn(b'PRIVATE_DETAIL', result.stderr + result.stdout)
                self.assertNotIn(b'Traceback', result.stderr)

    def test_ambiguous_choices_do_not_publish_profiles(self):
        ready = {'finish_reason': 'stop', 'message': {'content': 'READY'}}
        # The split answer would match the expected JSON if choice indices
        # were ignored. Neither individual choice supplies the whole answer.
        fragments = [{'index': 0, 'delta': {'content': '{"status"'}},
                     {'index': 1, 'delta': {'content': ':'}}]
        for change, posts in (
            (('json', 'choices', [ready, ready]), 1),
            (('json', 'index', False), 1),
            (('structured', 'choices', fragments), 2),
            (('structured-late', 'index', 1), 2),
            (('structured-finish', 'index', None), 2),
            (('structured-finish', 'choices', {}), 2),
            (('structured-finish', 'choices', None), 2),
            (('disconnect', 'index', -1), 3),
            (('retry', 'index', 0.0), 4),
            (('retry', 'index', 'PRIVATE_INDEX'), 4),
        ):
            with self.subTest(change=change), tempfile.TemporaryDirectory() as folder:
                result, output, seen = self.probe(folder, change=change, require_response_model=True)
                self.assertNotEqual(result.returncode, 0)
                self.assertFalse(output.exists())
                self.assertEqual(seen, ['json', 'structured', 'disconnect', 'retry'][:posts])
                self.assertNotIn(b'PRIVATE_INDEX', result.stderr + result.stdout)
                self.assertNotIn(b'Traceback', result.stderr)

    def test_choice_zero_and_stream_metadata_are_accepted(self):
        for change in (('json', 'index', 0), ('structured-late', 'index', 0),
                       ('structured-finish', 'choices', []), ('retry', 'index', 0)):
            with self.subTest(change=change), tempfile.TemporaryDirectory() as folder:
                result, output, seen = self.probe(folder, change=change, require_response_model=True)
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertTrue(output.exists())
                self.assertEqual(seen, ['json', 'structured', 'disconnect', 'retry'])

    def test_null_errors_and_intermediate_choices_are_accepted(self):
        for change in (('structured', 'error', None),
                       ('structured-finish', 'error', None),
                       ('disconnect', 'finish_reason', None)):
            with self.subTest(change=change), tempfile.TemporaryDirectory() as folder:
                result, output, seen = self.probe(folder, change=change, omit=True)
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertTrue(output.exists())
                self.assertEqual(seen, ['json', 'structured', 'disconnect', 'retry'])

    def test_duplicate_response_members_cannot_publish_strict_profile(self):
        import hashlib
        expected = {name: hashlib.sha256(SCRIPT.with_name(name).read_bytes()).hexdigest()
                    for name in ('qwen_server.py', 'qwen_backends.py')}
        cases = [
            {'duplicate_stage': 'health'},
            {'duplicate_stage': 'health', 'duplicate_key': 'bridge_source_sha256'},
            {'duplicate_stage': 'models', 'duplicate_key': 'data'},
            {'duplicate_stage': 'json'},
            {'duplicate_stage': 'json', 'duplicate_escaped': True},
            {'duplicate_stage': 'json', 'duplicate_identical': True},
            {'duplicate_stage': 'structured'},
            {'duplicate_stage': 'structured-late'},
            {'duplicate_stage': 'structured-finish'},
            {'duplicate_stage': 'disconnect'},
            {'duplicate_stage': 'retry'},
        ]
        for options in cases:
            with self.subTest(options=options), tempfile.TemporaryDirectory() as folder:
                result, output, _ = self.probe(folder, bridge_source=expected,
                    require_bridge_source=True, require_response_model=True, **options)
                self.assertNotEqual(result.returncode, 0)
                self.assertFalse(output.exists())
                self.assertNotIn(b'PRIVATE_DUPLICATE', result.stderr)
                self.assertNotIn(folder.encode(), result.stderr)
                self.assertNotIn(b'Traceback', result.stderr)

    def test_strict_profile_uses_real_bridge_frames(self):
        import json

        with tempfile.TemporaryDirectory() as folder:
            result, output, seen = self.probe(folder, actual_handler=True,
                require_bridge_source=True, require_response_model=True,
                input_limit=True)
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertEqual(seen, ['input-limit', 'json', 'structured', 'disconnect', 'retry'])
            evidence = json.loads(output.read_text())
            self.assertEqual(evidence['response_identity_policy'], 'required-exact')
            self.assertEqual(evidence['dependencies']['mlx'], 'fixture-only')
            self.assertEqual(set(evidence['checks']),
                             {'input_limit', 'json', 'structured_sse', 'disconnect', 'retry'})

    def test_opt_in_input_limit_checks_status_and_exact_retry(self):
        import hashlib
        import json

        expected = {name: hashlib.sha256(SCRIPT.with_name(name).read_bytes()).hexdigest()
                    for name in ('qwen_server.py', 'qwen_backends.py')}
        with tempfile.TemporaryDirectory() as folder:
            result, output, seen = self.probe(folder, bridge_source=expected,
                require_bridge_source=True, input_limit=True)
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertEqual(seen, ['input-limit', 'json', 'structured', 'disconnect', 'retry'])
            evidence = json.loads(output.read_text())['checks']['input_limit']
            self.assertEqual(evidence['http_status'], 400)
            self.assertTrue(evidence['idle_after_refusal'])
            self.assertEqual(evidence['retry_model'], 'synthetic')
        for kwargs, expected_posts in (
            ({'require_bridge_source': False}, []),
            ({'refusal_status': 500}, ['input-limit']),
            ({'omit': True}, ['input-limit', 'json']),
        ):
            with self.subTest(kwargs=kwargs), tempfile.TemporaryDirectory() as folder:
                options = {'bridge_source': expected, 'require_bridge_source': True,
                           'input_limit': True, **kwargs}
                result, output, seen = self.probe(folder, **options)
                self.assertNotEqual(result.returncode, 0)
                self.assertEqual(seen, expected_posts)
                self.assertFalse(output.exists())

    def test_current_and_legacy_input_refusals_are_exact(self):
        import hashlib

        expected = {name: hashlib.sha256(SCRIPT.with_name(name).read_bytes()).hexdigest()
                    for name in ('qwen_server.py', 'qwen_backends.py')}
        legacy = {'error': 'Input exceeds 4096-token limit; shorten the request'}
        current = {**legacy, 'code': 'request_token_limit', 'reason': 'input_ceiling'}
        cases = (
            (legacy, True), (current, True),
            ({**current, 'code': 'other'}, False),
            ({**current, 'reason': 'context_budget'}, False),
            ({**legacy, 'reason': 'input_ceiling'}, False),
            ({**legacy, 'code': 'request_token_limit'}, False),
            ({**current, 'extra': 'PRIVATE-DETAIL'}, False),
            ({**current, 'error': 'PRIVATE-DETAIL'}, False),
        )
        for body, accepted in cases:
            with self.subTest(body=body), tempfile.TemporaryDirectory() as folder:
                result, output, seen = self.probe(folder, bridge_source=expected,
                    require_bridge_source=True, input_limit=True,
                    require_response_model=True, refusal_body=body)
                self.assertEqual(result.returncode == 0, accepted, result.stderr)
                self.assertEqual(output.exists(), accepted)
                self.assertEqual(seen, ['input-limit', 'json', 'structured', 'disconnect', 'retry']
                                 if accepted else ['input-limit'])
                self.assertNotIn(b'PRIVATE-DETAIL', result.stdout + result.stderr)
                if not accepted:
                    self.assertIn(b'failed at input_limit;', result.stderr)

    def test_failure_stage_is_fixed_and_does_not_include_response_details(self):
        for missing, expected_stage in (
            ('json', 'json'), ('structured', 'structured_sse'),
            ('structured-late', 'structured_sse'),
            ('structured-finish', 'structured_sse'),
            ('disconnect', 'disconnect'), ('retry', 'retry'),
        ):
            with self.subTest(missing=missing), tempfile.TemporaryDirectory() as folder:
                result, output, seen = self.probe(folder, omit=missing,
                    require_response_model=True)
                self.assertNotEqual(result.returncode, 0)
                self.assertFalse(output.exists())
                self.assertEqual(result.stderr.decode(),
                    f'Live regression failed at {expected_stage}; no passing report written. '
                    'Check the owned runtime and retry with a new output path.\n')
                self.assertNotIn(folder.encode(), result.stdout + result.stderr)

    def test_required_bridge_source_matches_both_files_before_inference(self):
        import hashlib
        import json

        expected = {name: hashlib.sha256(SCRIPT.with_name(name).read_bytes()).hexdigest()
                    for name in ('qwen_server.py', 'qwen_backends.py')}
        with tempfile.TemporaryDirectory() as folder:
            result, output, seen = self.probe(
                folder, bridge_source=expected, require_bridge_source=True)
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertEqual(seen, ['json', 'structured', 'disconnect', 'retry'])
            self.assertEqual(json.loads(output.read_text())['bridge_source_sha256'], expected)
        invalid_reports = (None, {}, {'qwen_server.py': expected['qwen_server.py']},
                           {**expected, 'qwen_backends.py': 'f' * 64},
                           {**expected, 'extra': 'private fixture value'}, ['private fixture value'])
        for invalid in invalid_reports:
            with self.subTest(bridge_source=invalid), tempfile.TemporaryDirectory() as folder:
                result, output, seen = self.probe(
                    folder, bridge_source=invalid, require_bridge_source=True)
                self.assertNotEqual(result.returncode, 0)
                self.assertIn(b'Bridge source fingerprints did not match', result.stderr)
                self.assertEqual(seen, [])
                self.assertFalse(output.exists())
                self.assertNotIn(b'private fixture value', result.stderr)
                self.assertNotIn(folder.encode(), result.stderr)

    def test_valid_and_legacy_missing_identity_complete_fixture(self):
        for omit in (False, True):
            with self.subTest(omit=omit), tempfile.TemporaryDirectory() as folder:
                result, output, seen = self.probe(folder, omit=omit)
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertTrue(output.exists())
                import json
                report = json.loads(output.read_text())
                self.assertIn('Missing legacy IDs remain unverified', report['response_identity_scope'])
                self.assertEqual(report['requested_model'], 'synthetic')
                self.assertEqual(report['response_identity_policy'], 'legacy-optional')
                self.assertEqual(seen, ['json', 'structured', 'disconnect', 'retry'])

    def test_required_response_identity_accepts_exact_ids_and_records_policy(self):
        import json
        with tempfile.TemporaryDirectory() as folder:
            result, output, seen = self.probe(folder, require_response_model=True)
            self.assertEqual(result.returncode, 0, result.stderr)
            report = json.loads(output.read_text())
            self.assertEqual(report['requested_model'], 'synthetic')
            self.assertEqual(report['response_identity_policy'], 'required-exact')
            self.assertEqual(seen, ['json', 'structured', 'disconnect', 'retry'])
            self.assertNotIn('Missing legacy IDs', report['response_identity_scope'])

    def test_required_response_identity_refuses_missing_id_at_each_observed_stage(self):
        for stage, expected in (('json', 1), ('structured', 2), ('structured-late', 2),
                ('structured-finish', 2), ('disconnect', 3), ('retry', 4)):
            with self.subTest(stage=stage), tempfile.TemporaryDirectory() as folder:
                result, output, seen = self.probe(folder, omit=stage, require_response_model=True)
                self.assertNotEqual(result.returncode, 0)
                self.assertFalse(output.exists())
                self.assertEqual(len(seen), expected)
                self.assertNotIn(b'Traceback', result.stderr)
                self.assertNotIn(folder.encode(), result.stderr)
        with tempfile.TemporaryDirectory() as folder:
            result, output, seen = self.probe(folder, 'structured-late',
                identity='other-model', require_response_model=True)
            self.assertNotEqual(result.returncode, 0)
            self.assertFalse(output.exists())
            self.assertEqual(len(seen), 2)

    def test_contradictory_or_invalid_identity_refuses_report(self):
        for stage, expected in (('json', 1), ('structured', 2), ('structured-late', 2),
                ('structured-finish', 2), ('disconnect', 3), ('retry', 4)):
            for identity in ('other-model', '', None, 7, ['synthetic']):
                with self.subTest(stage=stage, identity=identity), tempfile.TemporaryDirectory() as folder:
                    result, output, seen = self.probe(folder, stage, identity)
                    self.assertNotEqual(result.returncode, 0)
                    self.assertFalse(output.exists())
                    self.assertEqual(len(seen), expected)
                    self.assertNotIn(b'Traceback', result.stderr)
                    self.assertNotIn(b'other-model', result.stderr)
                    self.assertNotIn(folder.encode(), result.stderr)

if __name__ == '__main__':
    unittest.main()

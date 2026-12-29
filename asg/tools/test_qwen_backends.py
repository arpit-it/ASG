# SPDX-License-Identifier: MPL-2.0
# Copyright 2026 Arpit Sinha
"""Dependency-free contract/discovery regressions; no inference claims."""
import json
import os
from pathlib import Path
import subprocess
import tempfile
import shutil
import sys
from threading import Event
import time
import unittest
from unittest.mock import Mock, patch
from types import SimpleNamespace

import qwen_backends as backends

CONFIG = {'architectures': ['Qwen3_5ForConditionalGeneration']}
BLANK_TENSOR_NAMES = (
    '', '   ', '\t\n', '\u00a0', '\ufeff', '\t\u00a0\ufeff\u3000 ',
    '\x1c', '\x1d', '\x1e', '\x1f',
)


class DeclaredContextTests(unittest.TestCase):
    def test_text_config_precedence_unknown_and_no_rope_expansion(self):
        for config, expected in [({}, None),
                ({'max_position_embeddings': 8}, 8),
                ({'max_position_embeddings': 100, 'text_config': {}}, None),
                ({'max_position_embeddings': 100, 'text_config': {'max_position_embeddings': 8}}, 8),
                ({'max_position_embeddings': 8, 'rope_scaling': {'factor': 4}}, 8)]:
            with self.subTest(config=config):
                self.assertEqual(backends.declared_context_limit(config), expected)

    def test_malformed_declarations_refuse_before_loader(self):
        for value in (None, True, False, 0, -1, 8.0, '8', [], {}):
            for config in ({'max_position_embeddings': value},
                           {'text_config': {'max_position_embeddings': value}}):
                with self.subTest(config=config), patch.object(backends, '_load_backend') as load:
                    with self.assertRaisesRegex(ValueError, 'declared context'):
                        backends.load_backend('/unused', 'mlx', model_config={**CONFIG, **config})
                    load.assert_not_called()
                    with self.assertRaises(ValueError):
                        backends.validate_model_config('mlx', {**CONFIG, **config})
        for text in (None, [], 'invalid'):
            with self.assertRaisesRegex(ValueError, 'text context'):
                backends.declared_context_limit({'text_config': text})

    def test_loader_binds_exact_config_declaration_to_every_backend(self):
        for kind in ('mlx', 'torch', 'cpu'):
            backend = SimpleNamespace()
            with patch.object(backends, '_load_backend', return_value=backend) as load:
                self.assertIs(backends.load_backend('/local', kind, experimental_cpu=True,
                    cpu_threads=3, model_config={'text_config': {'max_position_embeddings': 8}}), backend)
                self.assertEqual(backend.declared_context_tokens, 8)
                load.assert_called_once_with('/local', kind, True, 3)


class CPULoadDeadlineTests(unittest.TestCase):
    def run_cli_fixture(self, mode):
        # Execute the real main/worker/watchdog in a dedicated process, replacing
        # only optional loader and HTTP serving. No tensors/inference involved.
        with tempfile.TemporaryDirectory(prefix='PRIVATE CPU load deadline ') as temporary:
            root = Path(temporary)
            for name in ('qwen_server.py', 'qwen_backends.py'):
                shutil.copyfile(Path(__file__).with_name(name), root / name)
            folder = root / 'model with spaces'; folder.mkdir()
            (folder / 'config.json').write_text(json.dumps(CONFIG))
            (folder / 'model.safetensors').write_bytes(b'fixture')
            script = root / 'fixture.py'
            script.write_text("""
import os, sys, time
from types import SimpleNamespace
import qwen_server as server
mode = sys.argv.pop(1)
server.select_backend = lambda *a, **k: 'cpu'
def load(*a, **k):
    if mode == 'gil':
        import ctypes
        ctypes.PyDLL(None).sleep(60)
    if mode == 'hang' or mode == 'full-stderr':
        if mode == 'full-stderr':
            os.set_blocking(2, False)
            try:
                while True: os.write(2, b'x' * 4096)
            except BlockingIOError: pass
        time.sleep(60)
    if mode == 'failure': raise RuntimeError('controlled loader failure')
    return SimpleNamespace(kind='torch', device='cpu')
server.load_backend = load
watchers = []
original_popen = server.subprocess.Popen
def record_watchdog(*a, **k):
    child = original_popen(*a, **k)
    watchers.append(child)
    return child
server.subprocess.Popen = record_watchdog
class HTTP:
    def __init__(self, *a): pass
    def serve_forever(self): time.sleep(.5); print('SERVED_BEYOND_LOAD_DEADLINE', flush=True)
    def server_close(self): pass
server.ThreadingHTTPServer = HTTP
if mode == 'failure':
    try: server.main()
    except RuntimeError:
        time.sleep(.5)
        print('FAILURE_DISARMED', flush=True)
else: server.main()
assert len(watchers) == 1 and watchers[0].returncode == 0
print('WATCHDOG_REAPED', flush=True)
""")
            command = [sys.executable, '-B', '-S', str(script), mode, '--backend', 'cpu', '--experimental-cpu', '--model', str(folder), '--cpu-load-timeout-seconds', '.15']
            start = time.monotonic()
            if mode == 'full-stderr':
                # Deliberately don't consume the pipe until after process exit.
                with subprocess.Popen(command, stdout=subprocess.PIPE, stderr=subprocess.PIPE) as process:
                    process.wait(timeout=8)
                    stdout, stderr = process.communicate(timeout=1)
                    result = subprocess.CompletedProcess(command, process.returncode, stdout.decode(), stderr.decode())
            else:
                result = subprocess.run(command, capture_output=True, text=True, timeout=8)
            self.assertLess(time.monotonic() - start, 8)
            return result

    def test_actual_cli_loader_errors_are_private_and_cleanup_before_exit(self):
        with tempfile.TemporaryDirectory(prefix='PRIVATE CPU loader ') as temporary:
            root = Path(temporary)
            for name in ('qwen_server.py', 'qwen_backends.py'):
                shutil.copyfile(Path(__file__).with_name(name), root / name)
            folder = root / 'PRIVATE checkpoint'; folder.mkdir()
            (folder / 'config.json').write_text(json.dumps(CONFIG))
            (folder / 'model.safetensors').write_bytes(bytes(512))
            script = root / 'fixture.py'
            script.write_text("""
import concurrent.futures, http.server, runpy, subprocess, sys
import qwen_backends
mode = sys.argv.pop(1)
qwen_backends.select_backend = lambda requested, *a, **k: requested
def fail(*a, **k):
    error = {'memory': MemoryError, 'import': ImportError}.get(mode, RuntimeError)
    raise error('PRIVATE /secret/checkpoint TOKEN metadata')
qwen_backends.load_backend = fail
workers, watchers = [], []
original_executor = concurrent.futures.ThreadPoolExecutor
class Worker(original_executor):
    def __init__(self, *a, **k):
        super().__init__(*a, **k); workers.append(self); self.cleaned = False
    def shutdown(self, *a, **k):
        self.cleaned = True; return super().shutdown(*a, **k)
concurrent.futures.ThreadPoolExecutor = Worker
original_popen = subprocess.Popen
def popen(*a, **k):
    child = original_popen(*a, **k); watchers.append(child); return child
subprocess.Popen = popen
def refuse_http(*a, **k): raise AssertionError('HTTP started')
http.server.ThreadingHTTPServer = refuse_http
try:
    runpy.run_path(str(__import__('pathlib').Path(__file__).with_name('qwen_server.py')), run_name='__main__')
finally:
    assert len(workers) == 1 and workers[0].cleaned
    if mode != 'legacy':
        assert len(watchers) == 1 and watchers[0].returncode == 0
        assert watchers[0].stdin.closed and watchers[0].stdout.closed
    print('CLEANUP_VERIFIED', flush=True)
""")
            for mode in ('runtime', 'memory', 'import', 'legacy'):
                with self.subTest(mode=mode):
                    backend = 'mlx' if mode == 'legacy' else 'cpu'
                    flags = [] if mode == 'legacy' else ['--experimental-cpu']
                    result = subprocess.run([sys.executable, '-B', '-S', str(script), mode,
                        '--backend', backend, *flags, '--model', str(folder),
                        '--model-id', 'test-model'], capture_output=True, text=True, timeout=10)
                    self.assertIn('CLEANUP_VERIFIED', result.stdout)
                    if mode == 'legacy':
                        self.assertEqual(result.returncode, 1)
                        self.assertIn('PRIVATE /secret/checkpoint TOKEN metadata', result.stderr)
                        self.assertIn('Traceback', result.stderr)
                    else:
                        self.assertEqual(result.returncode, 2, result.stderr)
                        self.assertIn('CPU startup failed:', result.stderr)
                        self.assertIn('no fallback', result.stderr)
                        self.assertLess(len(result.stderr), 300)
                        expected = {'memory': 'out of memory', 'import': 'dependency', 'runtime': 'local weights'}[mode]
                        self.assertIn(expected, result.stderr)
                        for private in (temporary, 'PRIVATE', 'TOKEN', 'Traceback', 'HTTP started'):
                            self.assertNotIn(private, result.stderr)

    def test_watchdog_startup_failure_refuses_loader_and_reaps_helper(self):
        # Real isolated interpreters cover EOF, invalid output, a partial
        # acknowledgement and an alive helper that never acknowledges.
        for mode in ('exit', 'invalid', 'partial', 'stall', 'launch-error'):
            with self.subTest(mode=mode), tempfile.TemporaryDirectory() as temporary:
                root = Path(temporary)
                for name in ('qwen_server.py', 'qwen_backends.py'):
                    shutil.copyfile(Path(__file__).with_name(name), root / name)
                script = root / 'fixture.py'
                script.write_text("""
import sys, time
import qwen_server as server
mode = sys.argv[1]
server._CPU_LOAD_WATCHDOG = {
    'exit': 'raise SystemExit(3)',
    'invalid': "import os; os.write(1, b'wrong!')",
    'partial': "import os,time; os.write(1, b'ar'); time.sleep(60)",
    'stall': 'import time; time.sleep(60)',
}.get(mode, '')
children = []
original = server.subprocess.Popen
def start(*a, **k):
    if mode == 'launch-error': raise OSError('PRIVATE executable path')
    child = original(*a, **k)
    children.append(child)
    return child
server.subprocess.Popen = start
try:
    with server.cpu_load_deadline(60):
        raise AssertionError('LOADER_REACHED')
except RuntimeError as error:
    print(str(error), flush=True)
else:
    raise AssertionError('watchdog failure was accepted')
assert all(c.returncode is not None and c.stdin.closed and c.stdout.closed for c in children)
assert not any(t.name != 'MainThread' and t.is_alive() for t in __import__('threading').enumerate())
print('HELPER_REAPED_PIPES_CLOSED', flush=True)
""")
                start = time.monotonic()
                result = subprocess.run([sys.executable, '-B', '-S', str(script), mode],
                                        capture_output=True, text=True, timeout=12)
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertLess(time.monotonic() - start, 12)
                self.assertIn('no model was loaded', result.stdout)
                self.assertIn('HELPER_REAPED_PIPES_CLOSED', result.stdout)
                self.assertNotIn('PRIVATE', result.stdout + result.stderr)
                self.assertNotIn('LOADER_REACHED', result.stdout + result.stderr)
                self.assertEqual(result.stderr, '')

    def test_hung_loader_process_exits_and_never_reports_ready(self):
        result = self.run_cli_fixture('hang')
        self.assertNotEqual(result.returncode, 0)
        if os.name == 'posix':
            self.assertEqual(result.returncode, -9, result.stderr)
        self.assertIn('CPU model loading deadline exceeded', result.stderr)
        self.assertNotIn('Ready at', result.stdout)
        self.assertNotIn('PRIVATE', result.stderr)
        self.assertNotIn('Traceback', result.stderr)

    @unittest.skipUnless(os.name == 'posix', 'POSIX native GIL-holding sleep fixture')
    def test_native_gil_holding_loader_is_terminated_by_independent_watchdog(self):
        result = self.run_cli_fixture('gil')
        self.assertEqual(result.returncode, -9, result.stderr)
        self.assertIn('CPU model loading deadline exceeded', result.stderr)
        self.assertNotIn('Ready at', result.stdout)

    def test_full_unread_stderr_does_not_prevent_process_exit(self):
        result = self.run_cli_fixture('full-stderr')
        self.assertNotEqual(result.returncode, 0)
        self.assertNotIn('Ready at', result.stdout)

    def test_success_and_failure_disarm_before_later_activity(self):
        for mode, marker in (('success', 'SERVED_BEYOND_LOAD_DEADLINE'), ('failure', 'FAILURE_DISARMED')):
            with self.subTest(mode=mode):
                result = self.run_cli_fixture(mode)
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertIn(marker, result.stdout)
                self.assertIn('WATCHDOG_REAPED', result.stdout)
                self.assertEqual(result.stderr, '')

    def test_default_explicit_bound_and_legacy_load_guard_selection(self):
        import qwen_server
        from unittest.mock import Mock
        from contextlib import redirect_stdout
        from io import StringIO
        with tempfile.TemporaryDirectory() as temporary:
            folder = Path(temporary)
            (folder / 'config.json').write_text(json.dumps(CONFIG))
            (folder / 'model.safetensors').write_bytes(bytes(512))
            for kind, flags, seconds in (
                    ('cpu', [], 180), ('cpu', ['--cpu-load-timeout-seconds', '3600'], 3600),
                    ('mlx', ['--model-id', 'configured-mlx'], None), ('torch', [], None)):
                with self.subTest(kind=kind, seconds=seconds):
                    backend = Mock(kind=kind)
                    server = Mock()
                    server.serve_forever.side_effect = KeyboardInterrupt()
                    arguments = ['qwen_server.py', '--model', str(folder), '--backend', kind, *flags]
                    if kind == 'cpu': arguments.append('--experimental-cpu')
                    with patch.object(sys, 'argv', arguments), patch.object(qwen_server, 'select_backend', return_value=kind), patch.object(qwen_server, 'load_backend', return_value=backend) as load, patch.object(qwen_server, 'ThreadingHTTPServer', return_value=server), patch.object(qwen_server, 'cpu_load_deadline') as guard, patch.object(qwen_server, 'create_handler') as handler, redirect_stdout(StringIO()):
                        qwen_server.main()
                    self.assertEqual(load.call_args.kwargs['model_config'], CONFIG)
                    expected_id = 'configured-mlx' if kind == 'mlx' else folder.name
                    self.assertEqual(handler.call_args.args[2:], (expected_id, folder.resolve()))
                    if seconds is None: guard.assert_not_called()
                    else: guard.assert_called_once_with(seconds)

    def test_invalid_deadline_options_fail_before_optional_imports_or_model_access(self):
        command = [sys.executable, '-B', '-S', str(Path(__file__).with_name('qwen_server.py'))]
        consent = ['--backend', 'cpu', '--experimental-cpu']
        invalid = [[*consent, '--cpu-load-timeout-seconds', value] for value in ('0', '-1', 'nan', 'inf', '-inf', '3601', 'x')]
        invalid += [['--backend', kind, '--cpu-load-timeout-seconds', '1'] for kind in ('auto', 'mlx', 'torch')]
        invalid += [[*consent, '--cpu-load-timeout-seconds', '1', mode] for mode in ('--capabilities', '--inspect-cpu-checkpoint')]
        for flags in invalid:
            with self.subTest(flags=flags):
                result = subprocess.run([*command, *flags], capture_output=True, text=True, timeout=5)
                self.assertEqual(result.returncode, 2)
                self.assertEqual(result.stdout, '')
                self.assertIn('--cpu-load-timeout-seconds', result.stderr)
                self.assertNotIn('Traceback', result.stderr)


class CPUCheckpointTests(unittest.TestCase):
    def test_cpu_launch_validates_exact_model_id_before_metadata_and_allows_retry(self):
        import qwen_server
        boundary = ' 語' + '🌐' * 2046 + '\ufeff '  # 4096 UTF-16 code units.
        with tempfile.TemporaryDirectory(prefix='PRIVATE ') as temporary:
            folder = Path(temporary) / '\ufeff'
            folder.mkdir()
            alias = Path(temporary) / 'valid-alias'
            alias.symlink_to(folder, target_is_directory=True)
            argv = ['qwen_server.py', '--backend', 'cpu', '--experimental-cpu', '--model', str(alias)]
            with (patch.object(qwen_server, 'validate_cpu_checkpoint', return_value=CONFIG) as metadata,
                  patch.object(qwen_server, 'select_backend', return_value='cpu') as select,
                  patch.object(qwen_server, 'ThreadPoolExecutor') as worker,
                  patch.object(qwen_server, 'cpu_load_deadline') as deadline,
                  patch.object(qwen_server, 'create_handler') as handler,
                  patch.object(qwen_server, 'ThreadingHTTPServer') as http,
                  patch('builtins.print') as log):
                for value in (None, '', ' \u3000\ufeff ', 'PRIVATE\x00', 'PRIVATE\n', 'PRIVATE\x1f',
                              'PRIVATE\x7f', 'PRIVATE\ud800', 'PRIVATE\udcff', 'x' * 4097, boundary + 'x'):
                    flags = [] if value is None else ['--model-id', value]
                    with self.subTest(value=repr(value)[:20]), patch.object(sys, 'argv', argv + flags):
                        with self.assertRaises(qwen_server.CPUCheckpointError) as refusal:
                            qwen_server.main()
                        self.assertEqual(str(refusal.exception), 'Invalid CPU model ID. No model was loaded.')
                for operation in (metadata, select, worker, deadline, handler, http, log):
                    operation.assert_not_called()

                with patch.object(sys, 'argv', [*argv, '--model-id', boundary]):
                    qwen_server.main()
                select.assert_called_once_with('cpu', CONFIG, experimental_cpu=True)
                self.assertEqual(handler.call_args.args[2:], (boundary, folder.resolve()))

    def test_inspection_report_is_private_and_does_not_start_runtime(self):
        import qwen_server
        import contextlib
        import io
        with tempfile.TemporaryDirectory(prefix='PRIVATE CPU inspection ') as temporary:
            folder = Path(temporary)
            (folder / 'config.json').write_text(json.dumps({**CONFIG, 'private': 'SECRET'}))
            (folder / 'model.safetensors').write_bytes(b'12345')
            (folder / 'other.safetensors').write_bytes(b'678')
            (folder / 'alias.safetensors').symlink_to('model.safetensors')
            (folder / 'model.safetensors.index.json').write_text(json.dumps({'weight_map': {
                'SECRET': 'model.safetensors', 'b': 'alias.safetensors', 'c': 'other.safetensors'}}))
            output = io.StringIO()
            with patch.object(qwen_server, 'select_backend') as select, patch.object(qwen_server, 'load_backend') as load, patch.object(qwen_server, 'ThreadPoolExecutor') as worker, patch.object(qwen_server, 'ThreadingHTTPServer') as server, patch.object(qwen_server, 'discover_capabilities') as discover, patch.object(qwen_server, 'Thread') as thread, patch.object(sys, 'argv', ['qwen_server.py', '--inspect-cpu-checkpoint', '--backend', 'cpu', '--experimental-cpu', '--model', str(folder), '--cpu-max-weight-bytes', '8']), contextlib.redirect_stdout(output):
                qwen_server.main()
            for operation in (select, load, worker, server, discover, thread):
                operation.assert_not_called()
            report = json.loads(output.getvalue())
            self.assertEqual((report['schema_version'], report['backend'], report['device']), (1, 'torch', 'cpu'))
            self.assertEqual((report['weight_bytes'], report['weight_file_count']), (8, 2))
            self.assertEqual(report['readiness'], 'unverified')
            self.assertIsNone(report['model_compatible'])
            self.assertIsNone(report['memory_adequate'])
            self.assertFalse(report['inference_verified'])
            self.assertTrue(report['experimental'])
            for private in (temporary, 'SECRET', 'model.safetensors', 'other.safetensors'):
                self.assertNotIn(private, output.getvalue())

    def test_inspection_rejects_incompatible_metadata_without_dependencies(self):
        from qwen_server import inspect_cpu_checkpoint
        with tempfile.TemporaryDirectory() as temporary:
            folder = Path(temporary)
            (folder / 'model.safetensors').write_bytes(b'fixture')
            for config in ({'architectures': ['Other']}, {**CONFIG, 'quantization': {}},
                           {**CONFIG, 'quantization_config': {}},
                           {**CONFIG, 'text_config': {'quantization': {}}},
                           {**CONFIG, 'text_config': {'quantization_config': {'bits': 4}}},
                           {'architectures': ['Qwen3_5ForConditionalGeneration', 'Other']}):
                with self.subTest(config=config):
                    (folder / 'config.json').write_text(json.dumps(config))
                    with patch.object(backends, 'discover_capabilities', side_effect=AssertionError('dependency discovery')), self.assertRaises(ValueError):
                        inspect_cpu_checkpoint(folder)
            (folder / 'config.json').write_text(json.dumps({**CONFIG, 'text_config': {'quantization': None}}))
            self.assertEqual(inspect_cpu_checkpoint(folder)['readiness'], 'unverified')

    def test_isolated_inspection_cli_success_failure_and_option_consent(self):
        with tempfile.TemporaryDirectory(prefix='PRIVATE CPU inspection ') as temporary:
            root = Path(temporary)
            for name in ('qwen_backends.py', 'qwen_server.py'):
                shutil.copyfile(Path(__file__).with_name(name), root / name)
            for name in ('torch', 'transformers', 'safetensors', 'mlx', 'mlx_lm'):
                (root / (name + '.py')).write_text('raise AssertionError("optional import reached")')
            folder = root / 'model with spaces'; folder.mkdir()
            config = folder / 'config.json'
            config.write_text(json.dumps(CONFIG))
            (folder / 'model.safetensors').write_bytes(b'12345')
            command = [sys.executable, '-B', '-S', str(root / 'qwen_server.py'), '--inspect-cpu-checkpoint']
            consent = ['--backend', 'cpu', '--experimental-cpu', '--model', str(folder)]
            result = subprocess.run([*command, *consent, '--cpu-max-weight-bytes', '5'], capture_output=True, text=True, timeout=10)
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertEqual(json.loads(result.stdout)['weight_bytes'], 5)
            self.assertEqual(result.stderr, '')
            invalid = [[], ['--backend', 'cpu'], ['--backend', 'mlx'],
                       ['--backend', 'cpu', '--experimental-cpu'],
                       [*consent, '--capabilities'], [*consent, '--probe-devices'],
                       [*consent, '--parent-pid', '1'], [*consent, '--cpu-threads', '2'],
                       [*consent, '--cpu-max-weight-bytes', '4'],
                       ['--backend', 'cpu', '--experimental-cpu', '--model', str(root / 'missing PRIVATE')]]
            for flags in invalid:
                with self.subTest(flags=flags):
                    result = subprocess.run([*command, *flags], capture_output=True, text=True, timeout=10)
                    self.assertNotEqual(result.returncode, 0)
                    self.assertEqual(result.stdout, '')
                    self.assertNotIn(str(folder), result.stderr)
                    self.assertNotIn('optional import reached', result.stderr)
                    self.assertNotIn('Traceback', result.stderr)
            for contents in ('{', json.dumps({'architectures': ['Other']}), json.dumps({**CONFIG, 'quantization': {}})):
                config.write_text(contents)
                result = subprocess.run([*command, *consent], capture_output=True, text=True, timeout=10)
                self.assertEqual(result.returncode, 2)
                self.assertEqual(result.stdout, '')
                self.assertNotIn(str(folder), result.stderr)
                self.assertNotIn('Traceback', result.stderr)

    def test_valid_single_sharded_and_internal_aliases(self):
        from qwen_server import validate_cpu_checkpoint
        with tempfile.TemporaryDirectory(prefix='CPU checkpoint ') as temporary:
            folder = Path(temporary)
            (folder / 'config.json').write_text(json.dumps(CONFIG))
            (folder / 'model.safetensors').write_bytes(b'fixture only')
            self.assertEqual(validate_cpu_checkpoint(folder), CONFIG)
            (folder / 'alias.safetensors').symlink_to('model.safetensors')
            (folder / 'model.safetensors.index.json').write_text(json.dumps(
                {'weight_map': {'a': 'model.safetensors', 'b': 'alias.safetensors'}}))
            self.assertEqual(validate_cpu_checkpoint(folder), CONFIG)

    def test_blank_tensor_names_refused_before_preflight_or_inspection_and_retry(self):
        from qwen_server import CPUCheckpointError, inspect_cpu_checkpoint, validate_cpu_checkpoint
        with tempfile.TemporaryDirectory(prefix='PRIVATE ') as tmp:
            folder = Path(tmp)
            (folder / 'config.json').write_text(json.dumps(CONFIG))
            (folder / 'one.safetensors').write_bytes(b'12345')
            (folder / 'two.safetensors').write_bytes(b'678')
            index = folder / 'model.safetensors.index.json'

            def write_index(key):
                index.write_text(json.dumps({'weight_map': {
                    'PRIVATE': 'one.safetensors', key: 'two.safetensors'}}))

            for blank in BLANK_TENSOR_NAMES:
                write_index(blank)
                for check in (validate_cpu_checkpoint, inspect_cpu_checkpoint):
                    with self.subTest(blank=blank, check=check.__name__):
                        with self.assertRaisesRegex(CPUCheckpointError, '^Invalid CPU checkpoint') as refusal:
                            check(folder, 8)
                        self.assertNotIn('PRIVATE', str(refusal.exception))

            for name in (' PRIVATE ', '\ufeffPRIVATE\ufeff', 'PRI\ufeffVATE'):
                with self.subTest(name=name):
                    write_index(name)
                    self.assertEqual(validate_cpu_checkpoint(folder, 8), CONFIG)
                    report = inspect_cpu_checkpoint(folder, 8)
                    self.assertEqual((report['weight_bytes'], report['weight_file_count']), (8, 2))
                    self.assertNotIn('PRIVATE', json.dumps(report))

    def test_cpu_metadata_aliases_refused_before_inspection_or_startup_and_retry(self):
        import qwen_server
        cases = [(indexed, name) for indexed in (False, True)
                 for name in ('config.json', 'tokenizer.json', 'tokenizer_config.json')]
        cases.append((True, 'model.safetensors.index.json'))
        for indexed, name in cases:
            for link in (Path.symlink_to, Path.hardlink_to):
                with (self.subTest(indexed=indexed, name=name, link=link.__name__),
                      tempfile.TemporaryDirectory(prefix='PRIVATE ') as tmp):
                    folder = Path(tmp)
                    (folder / 'config.json').write_text(json.dumps(CONFIG))
                    if name.startswith('tokenizer'):
                        (folder / name).write_bytes(b'PRIVATE tokenizer')
                    index = folder / 'model.safetensors.index.json'
                    shard = folder / 'model.safetensors'
                    if indexed:
                        shard = folder / 'PRIVATE.safetensors'
                        index.write_text(json.dumps({'weight_map': {'a': shard.name}}))
                    link(shard, folder / name)
                    with self.subTest(check='inspection'):
                        with self.assertRaises(qwen_server.CPUCheckpointError) as refusal:
                            qwen_server.inspect_cpu_checkpoint(folder)
                        self.assertNotIn('PRIVATE', str(refusal.exception))
                    argv = ['qwen_server.py', '--backend', 'cpu', '--experimental-cpu', '--model', tmp]
                    with (self.subTest(check='startup'), patch.object(sys, 'argv', argv),
                          patch.object(qwen_server, 'select_backend') as select,
                          patch.object(qwen_server, 'ThreadPoolExecutor', side_effect=AssertionError('worker requested'))):
                        with self.assertRaises(qwen_server.CPUCheckpointError) as refusal:
                            qwen_server.main()
                        self.assertNotIn('PRIVATE', str(refusal.exception))
                        select.assert_not_called()

                    shard.unlink()
                    shard.write_bytes(b'12345')
                    self.assertEqual(qwen_server.validate_cpu_checkpoint(folder, 5), CONFIG)
                    report = qwen_server.inspect_cpu_checkpoint(folder, 5)
                    self.assertEqual((report['weight_bytes'], report['weight_file_count']), (5, 1))

    def test_mixed_checkpoint_counts_standalone_and_indexed_canonical_paths(self):
        from qwen_server import inspect_cpu_checkpoint, validate_cpu_checkpoint
        with tempfile.TemporaryDirectory(prefix='PRIVATE CPU ') as tmp:
            folder = Path(tmp)
            (folder / 'config.json').write_text(json.dumps(CONFIG))
            part = folder / 'part.safetensors'
            part.write_bytes(b'12345678')
            (folder / 'model.safetensors.index.json').write_text(json.dumps(
                {'weight_map': {'PRIVATE': part.name}}))
            standalone = folder / 'model.safetensors'
            standalone.write_bytes(b'x' * 4096)

            def check(total, count):
                self.assertEqual(validate_cpu_checkpoint(folder, total), CONFIG)
                report = inspect_cpu_checkpoint(folder, total)
                self.assertEqual((report['weight_bytes'], report['weight_file_count']), (total, count))
                self.assertNotIn('PRIVATE', json.dumps(report))

            check(4104, 2)
            standalone.unlink()
            standalone.hardlink_to(part)
            check(16, 2)
            standalone.unlink()
            standalone.symlink_to(part)
            check(8, 1)

    def test_mixed_checkpoint_refuses_invalid_standalone_before_discovery_and_retries(self):
        import qwen_server
        with tempfile.TemporaryDirectory(prefix='PRIVATE CPU ') as tmp:
            folder = Path(tmp) / 'model'
            folder.mkdir()
            (folder / 'config.json').write_text(json.dumps(CONFIG))
            (folder / 'part.safetensors').write_bytes(b'12345678')
            (folder / 'model.safetensors.index.json').write_text(json.dumps(
                {'weight_map': {'PRIVATE': 'part.safetensors'}}))
            outside = Path(tmp) / 'PRIVATE.safetensors'
            outside.write_bytes(b'external')
            standalone = folder / 'model.safetensors'
            argv = ['qwen_server.py', '--backend', 'cpu', '--experimental-cpu', '--model', str(folder)]
            for case in ('excess', 'empty', 'broken', 'outside', 'metadata'):
                standalone.unlink(missing_ok=True)
                flags = []
                if case == 'excess':
                    standalone.write_bytes(b'x' * 4096)
                    flags = ['--cpu-max-weight-bytes', '8']
                elif case == 'empty':
                    standalone.touch()
                elif case == 'broken':
                    standalone.symlink_to('missing.safetensors')
                elif case == 'outside':
                    standalone.symlink_to(outside)
                else:
                    standalone.hardlink_to(folder / 'config.json')
                message = 'exceeds configured weight byte ceiling' if flags else 'Invalid CPU checkpoint'
                with self.subTest(case=case, check='inspection'):
                    with self.assertRaisesRegex(qwen_server.CPUCheckpointError, message) as refusal:
                        qwen_server.inspect_cpu_checkpoint(folder, 8 if flags else None)
                    self.assertNotIn('PRIVATE', str(refusal.exception))
                with (self.subTest(case=case, check='startup'), patch.object(sys, 'argv', argv + flags),
                      patch.object(qwen_server, 'select_backend', side_effect=AssertionError('discovery reached'))):
                    with self.assertRaisesRegex(qwen_server.CPUCheckpointError, message) as refusal:
                        qwen_server.main()
                    self.assertNotIn('PRIVATE', str(refusal.exception))

            standalone.unlink()
            standalone.write_bytes(b'9')
            self.assertEqual(qwen_server.validate_cpu_checkpoint(folder, 9), CONFIG)

    def test_weight_ceiling_boundary_shards_and_canonical_aliases(self):
        from qwen_server import validate_cpu_checkpoint
        with tempfile.TemporaryDirectory() as temporary:
            folder = Path(temporary)
            (folder / 'config.json').write_text(json.dumps(CONFIG))
            (folder / 'model.safetensors').write_bytes(b'12345')
            self.assertEqual(validate_cpu_checkpoint(folder, 5), CONFIG)
            with self.assertRaisesRegex(ValueError, 'exceeds configured weight byte ceiling'):
                validate_cpu_checkpoint(folder, 4)
            (folder / 'other.safetensors').write_bytes(b'678')
            (folder / 'alias.safetensors').symlink_to('model.safetensors')
            (folder / 'model.safetensors.index.json').write_text(json.dumps({'weight_map': {
                'a': 'model.safetensors', 'b': 'model.safetensors',
                'c': 'alias.safetensors', 'd': 'other.safetensors'}}))
            self.assertEqual(validate_cpu_checkpoint(folder, 8), CONFIG)
            with self.assertRaisesRegex(ValueError, 'exceeds configured weight byte ceiling'):
                validate_cpu_checkpoint(folder, 7)
            self.assertEqual(validate_cpu_checkpoint(folder), CONFIG)
            for limit in (0, -1, True, 1.5, '8'):
                with self.subTest(limit=limit), self.assertRaisesRegex(ValueError, 'positive integer'):
                    validate_cpu_checkpoint(folder, limit)

    def test_weight_ceiling_rejects_before_any_backend_or_startup_side_effect(self):
        import qwen_server
        with tempfile.TemporaryDirectory(prefix='PRIVATE CPU ') as temporary:
            folder = Path(temporary)
            (folder / 'config.json').write_text(json.dumps(CONFIG))
            (folder / 'model.safetensors').write_bytes(b'12345')
            with patch.object(qwen_server, 'select_backend') as select, patch.object(qwen_server, 'load_backend') as load, patch.object(qwen_server, 'ThreadPoolExecutor') as executor, patch.object(qwen_server, 'ThreadingHTTPServer') as http, patch.object(sys, 'argv', ['qwen_server.py', '--backend', 'cpu', '--experimental-cpu', '--cpu-max-weight-bytes', '4', '--model', str(folder)]):
                with self.assertRaisesRegex(ValueError, '^CPU checkpoint exceeds configured weight byte ceiling; no model was loaded$'):
                    qwen_server.main()
            select.assert_not_called(); load.assert_not_called(); executor.assert_not_called(); http.assert_not_called()

    def test_cpu_checkpoint_cli_failures_are_private_and_do_not_start(self):
        with tempfile.TemporaryDirectory(prefix='PRIVATE CPU preflight ') as temporary:
            root = Path(temporary)
            for name in ('qwen_backends.py', 'qwen_server.py'):
                shutil.copyfile(Path(__file__).with_name(name), root / name)
            for name in ('torch', 'transformers', 'safetensors', 'mlx', 'mlx_lm'):
                (root / (name + '.py')).write_text('raise AssertionError("optional import reached")')
            folder = root / 'PRIVATE model'; folder.mkdir()
            command = [sys.executable, '-B', '-S', str(root / 'qwen_server.py'),
                       '--backend', 'cpu', '--experimental-cpu', '--model']
            missing = root / 'PRIVATE missing'
            broken = root / 'PRIVATE broken'; broken.symlink_to(missing)
            loop = root / 'PRIVATE loop'; loop.symlink_to(loop)
            config = folder / 'config.json'
            weights = folder / 'model.safetensors'
            index = folder / 'model.safetensors.index.json'
            for case in ('missing', 'broken', 'loop', 'json', 'weights', 'ceiling',
                         'architecture', 'quantized', 'text-quantized', 'blank-tensor'):
                with self.subTest(case=case):
                    index.unlink(missing_ok=True)
                    if case == 'blank-tensor':
                        index.write_text(json.dumps({'weight_map': {'   ': weights.name}}))
                    config.write_text(json.dumps(CONFIG))
                    weights.write_bytes(b'fixture')
                    selected = {'missing': missing, 'broken': broken, 'loop': loop}.get(case, folder)
                    flags = []
                    if case == 'json':
                        config.write_text('PRIVATE invalid metadata')
                    if case == 'architecture':
                        config.write_text(json.dumps({'architectures': ['PRIVATE architecture']}))
                    if case == 'quantized':
                        config.write_text(json.dumps({**CONFIG, 'quantization': {'PRIVATE': 'metadata'}}))
                    if case == 'text-quantized':
                        config.write_text(json.dumps({
                            **CONFIG, 'text_config': {'quantization_config': {'PRIVATE': 'metadata'}}}))
                    if case == 'weights':
                        weights.unlink()
                    if case == 'ceiling':
                        flags = ['--cpu-max-weight-bytes', '1']
                    result = subprocess.run([*command, str(selected), *flags],
                        capture_output=True, text=True, timeout=10)
                    self.assertEqual(result.returncode, 2, result.stderr)
                    self.assertEqual(result.stdout, '')
                    self.assertIn('CPU checkpoint preflight failed:', result.stderr)
                    self.assertLess(len(result.stderr), 300)
                    for private in (temporary, 'PRIVATE', 'Traceback', 'optional import reached',
                                    'config.json', 'model.safetensors'):
                        self.assertNotIn(private, result.stderr)
            from qwen_server import CPUCheckpointError, validate_cpu_checkpoint
            with self.assertRaisesRegex(CPUCheckpointError, 'folder is unavailable'):
                validate_cpu_checkpoint(missing)

    def test_missing_cpu_folder_rejects_before_startup_and_preserves_legacy(self):
        import qwen_server
        with tempfile.TemporaryDirectory() as temporary:
            missing = Path(temporary) / 'missing'
            for backend in ('cpu', 'auto', 'mlx', 'torch'):
                flags = ['--experimental-cpu'] if backend == 'cpu' else []
                with self.subTest(backend=backend), patch.object(qwen_server, 'select_backend') as select, patch.object(qwen_server, 'load_backend') as load, patch.object(qwen_server, 'ThreadPoolExecutor') as worker, patch.object(qwen_server, 'ThreadingHTTPServer') as server, patch.object(sys, 'argv', ['qwen_server.py', '--backend', backend, *flags, '--model', str(missing)]):
                    expected = qwen_server.CPUCheckpointError if backend == 'cpu' else FileNotFoundError
                    with self.assertRaises(expected):
                        qwen_server.main()
                    for operation in (select, load, worker, server):
                        operation.assert_not_called()

    def test_isolated_cli_weight_ceiling_validation_and_no_optional_imports(self):
        with tempfile.TemporaryDirectory(prefix='CPU byte ceiling ') as temporary:
            root = Path(temporary)
            for name in ('qwen_backends.py', 'qwen_server.py'):
                shutil.copyfile(Path(__file__).with_name(name), root / name)
            for name in ('torch', 'transformers', 'safetensors', 'mlx', 'mlx_lm'):
                (root / (name + '.py')).write_text('raise AssertionError("optional import reached")')
            folder = root / 'model'; folder.mkdir()
            (folder / 'config.json').write_text(json.dumps(CONFIG))
            (folder / 'model.safetensors').write_bytes(b'12345')
            command = [sys.executable, '-B', '-S', str(root / 'qwen_server.py')]
            for backend, flags, limit in [('cpu', ['--experimental-cpu'], '4'),
                                          ('cpu', ['--experimental-cpu'], '0'),
                                          ('cpu', ['--experimental-cpu'], '-1'),
                                          ('cpu', ['--experimental-cpu'], '1.5'),
                                          ('auto', [], '4'), ('mlx', [], '4'), ('torch', [], '4')]:
                with self.subTest(backend=backend, limit=limit):
                    result = subprocess.run([*command, '--backend', backend, *flags,
                        '--cpu-max-weight-bytes', limit, '--model', str(folder)],
                        capture_output=True, text=True, timeout=10)
                    self.assertNotEqual(result.returncode, 0)
                    expected = 'exceeds configured weight byte ceiling' if backend == 'cpu' and limit == '4' else '--cpu-max-weight-bytes'
                    self.assertIn(expected, result.stderr)
                    self.assertNotIn('optional import reached', result.stderr)
                    self.assertNotIn('Loading ', result.stdout)
                    self.assertNotIn('PRIVATE', result.stderr)

    def test_invalid_checkpoints_rejected_before_worker_loader_or_http(self):
        import qwen_server
        cases = ['empty-map', 'list-map', 'null-map', 'bad-value', 'empty-key',
                 'wrong-extension', 'missing', 'empty', 'directory', 'external-shard',
                 'external-config', 'external-index', 'broken-index', 'bad-config',
                 'bad-index', 'parent-shard', 'absolute-shard']
        for case in cases:
            with self.subTest(case=case), tempfile.TemporaryDirectory(prefix='CPU invalid ') as temporary:
                root = Path(temporary); folder = root / 'checkpoint'; folder.mkdir()
                config = folder / 'config.json'; config.write_text(json.dumps(CONFIG))
                shard = folder / 'model.safetensors'; shard.write_bytes(b'fixture only')
                index = folder / 'model.safetensors.index.json'
                weight_map = {'a': 'model.safetensors'}
                if case == 'empty-map': weight_map = {}
                elif case == 'list-map': weight_map = []
                elif case == 'null-map': weight_map = None
                elif case == 'bad-value': weight_map = {'a': 1}
                elif case == 'empty-key': weight_map = {'': 'model.safetensors'}
                elif case == 'wrong-extension': weight_map = {'a': 'weights.bin'}; (folder / 'weights.bin').write_bytes(b'bin')
                elif case == 'parent-shard': weight_map = {'a': '../outside.safetensors'}
                elif case == 'absolute-shard': weight_map = {'a': str(root / 'outside.safetensors')}
                elif case in ('missing', 'empty', 'directory', 'external-shard'):
                    shard.unlink()
                    if case == 'empty': shard.touch()
                    elif case == 'directory': shard.mkdir()
                    elif case == 'external-shard':
                        (root / 'outside.safetensors').write_bytes(b'external')
                        shard.symlink_to(root / 'outside.safetensors')
                elif case == 'bad-config': config.write_text('[]')
                index.write_text(json.dumps({'weight_map': weight_map}))
                if case == 'bad-index': index.write_text('{')
                if case in ('external-config', 'external-index', 'broken-index'):
                    target = config if case == 'external-config' else index
                    outside = root / 'outside.json'
                    if case != 'broken-index': outside.write_bytes(target.read_bytes())
                    target.unlink(); target.symlink_to(outside)
                with patch.object(qwen_server, 'load_backend') as load, patch.object(qwen_server, 'ThreadPoolExecutor') as executor, patch.object(qwen_server, 'ThreadingHTTPServer') as http, patch.object(sys, 'argv', ['qwen_server.py', '--backend', 'cpu', '--experimental-cpu', '--model', str(folder)]):
                    with self.assertRaisesRegex(ValueError, 'Invalid CPU checkpoint'):
                        qwen_server.main()
                load.assert_not_called(); executor.assert_not_called(); http.assert_not_called()

    def test_duplicate_checkpoint_metadata_refuses_literal_escaped_and_nested_keys(self):
        from qwen_server import validate_cpu_checkpoint
        cases = [
            ('config.json', '{"architectures":[],"architectures":["Qwen3_5ForConditionalGeneration"]}'),
            ('config.json', r'{"architectures":[],"architec\u0074ures":["Qwen3_5ForConditionalGeneration"]}'),
            ('config.json', '{"architectures":["Qwen3_5ForConditionalGeneration"],"text_config":{"max_position_embeddings":7,"max_position_embeddings":8}}'),
            ('model.safetensors.index.json', '{"weight_map":{"a":"missing.safetensors","a":"model.safetensors"}}'),
            ('model.safetensors.index.json', r'{"weight_map":{"a":"missing.safetensors","\u0061":"model.safetensors"}}'),
        ]
        for name, raw in cases:
            with self.subTest(name=name), tempfile.TemporaryDirectory() as temporary:
                folder = Path(temporary)
                (folder / 'config.json').write_text(json.dumps(CONFIG))
                (folder / 'model.safetensors').write_bytes(b'fixture')
                (folder / name).write_text(raw)
                with self.assertRaises(ValueError):
                    validate_cpu_checkpoint(folder)
                self.assertEqual((folder / name).read_text(), raw)

    def test_nonfinite_metadata_refused_before_cpu_selection_and_quoted_retry(self):
        import qwen_server
        documents = {
            'config.json': CONFIG,
            'model.safetensors.index.json': {'weight_map': {'a': 'model.safetensors'}},
        }
        with tempfile.TemporaryDirectory(prefix='PRIVATE ') as temporary:
            folder = Path(temporary)
            (folder / 'model.safetensors').write_bytes(b'fixture')
            for name, fields in documents.items():
                (folder / name).write_text(json.dumps(fields))
            argv = ['qwen_server.py', '--backend', 'cpu', '--experimental-cpu', '--model', temporary]
            with (patch.object(sys, 'argv', argv),
                  patch.object(qwen_server, 'select_backend', side_effect=AssertionError('unexpected selection')) as select,
                  patch.object(qwen_server, 'ThreadPoolExecutor') as worker):
                for name, fields in documents.items():
                    for token in ('NaN', 'Infinity', '-Infinity'):
                        path = folder / name
                        raw = json.dumps({**fields, 'PRIVATE': {'values': [float(token)]}})
                        path.write_text(raw)
                        for mode, operation in (
                                ('inspect', lambda: qwen_server.inspect_cpu_checkpoint(folder)),
                                ('start', qwen_server.main)):
                            with self.subTest(name=name, token=token, mode=mode):
                                with self.assertRaisesRegex(qwen_server.CPUCheckpointError, '^Invalid CPU checkpoint') as error:
                                    operation()
                                self.assertNotIn('PRIVATE', str(error.exception))
                                self.assertNotIn(token, str(error.exception))
                                self.assertEqual(path.read_text(), raw)
                        path.write_text(json.dumps({**fields, 'PRIVATE': {'values': [token, 0.5]}}))
                        self.assertEqual(qwen_server.inspect_cpu_checkpoint(folder)['weight_bytes'], 7)
                select.assert_not_called()
                worker.assert_not_called()

    def test_metadata_limits_deep_json_and_invalid_utf8_fail_before_startup(self):
        import qwen_server
        for name, limit in [('config.json', 1024 * 1024),
                            ('model.safetensors.index.json', 8 * 1024 * 1024)]:
            for content in (b' ' * (limit + 1), b'[' * 2000 + b']' * 2000, b'\xff'):
                with self.subTest(name=name, size=len(content)), tempfile.TemporaryDirectory() as temporary:
                    folder = Path(temporary)
                    (folder / 'config.json').write_text(json.dumps(CONFIG))
                    (folder / 'model.safetensors').write_bytes(b'fixture')
                    (folder / name).write_bytes(content)
                    with patch.object(qwen_server, 'load_backend') as load, patch.object(qwen_server, 'ThreadPoolExecutor') as executor, patch.object(qwen_server, 'ThreadingHTTPServer') as http, patch.object(sys, 'argv', ['qwen_server.py', '--backend', 'cpu', '--experimental-cpu', '--model', str(folder)]):
                        with self.assertRaisesRegex(ValueError, '^Invalid CPU checkpoint'):
                            qwen_server.main()
                    load.assert_not_called(); executor.assert_not_called(); http.assert_not_called()

    def test_metadata_exact_limits_and_bounded_binary_reads(self):
        from qwen_server import validate_cpu_checkpoint
        from unittest.mock import Mock
        with tempfile.TemporaryDirectory() as temporary:
            folder = Path(temporary)
            config = json.dumps(CONFIG).encode()
            index = b'{"weight_map":{"a":"part.safetensors"}}'
            (folder / 'part.safetensors').write_bytes(b'indexed fixture')
            (folder / 'config.json').write_bytes(config + b' ' * (1024 * 1024 - len(config)))
            (folder / 'model.safetensors.index.json').write_bytes(index + b' ' * (8 * 1024 * 1024 - len(index)))
            (folder / 'model.safetensors').write_bytes(b'fixture')
            for name in ('tokenizer.json', 'tokenizer_config.json'):
                (folder / name).write_bytes(b'not read during CPU preflight')
            original = Path.open
            readers = []
            def tracked(path, *args, **kwargs):
                source = original(path, *args, **kwargs)
                reader = Mock(wraps=source)
                reader.__enter__ = Mock(return_value=reader)
                reader.__exit__ = Mock(side_effect=lambda *_: source.close())
                readers.append(reader)
                self.assertEqual(args, ('rb',))
                return reader
            with patch.object(Path, 'open', tracked):
                self.assertEqual(validate_cpu_checkpoint(folder), CONFIG)
            self.assertEqual(len(readers), 2)
            readers[0].read.assert_called_once_with(1024 * 1024 + 1)
            readers[1].read.assert_called_once_with(8 * 1024 * 1024 + 1)

    def test_cpu_main_does_not_reread_preflight_metadata(self):
        import qwen_server
        from unittest.mock import Mock
        with tempfile.TemporaryDirectory() as temporary:
            folder = Path(temporary)
            # Preflight owns all CPU metadata reads, unlike legacy startup.
            with patch.object(qwen_server, 'validate_cpu_checkpoint', return_value=CONFIG) as preflight, patch.object(qwen_server, 'select_backend', return_value='cpu'), patch.object(qwen_server, 'ThreadPoolExecutor') as executor, patch.object(qwen_server, 'ThreadingHTTPServer', return_value=Mock()), patch.object(Path, 'read_text', side_effect=AssertionError('metadata reread')), patch.object(sys, 'argv', ['qwen_server.py', '--backend', 'cpu', '--experimental-cpu', '--model', str(folder)]):
                qwen_server.main()
            preflight.assert_called_once_with(folder.resolve(), max_weight_bytes=None)
            executor.assert_called_once()

    def test_isolated_cli_rejects_manifest_without_optional_imports(self):
        with tempfile.TemporaryDirectory(prefix='CPU isolated checkpoint ') as temporary:
            root = Path(temporary)
            for name in ('qwen_backends.py', 'qwen_server.py'):
                shutil.copyfile(Path(__file__).with_name(name), root / name)
            for name in ('torch', 'transformers', 'safetensors', 'mlx', 'mlx_lm'):
                (root / (name + '.py')).write_text('raise AssertionError("optional import reached")')
            folder = root / 'model'; folder.mkdir()
            (folder / 'config.json').write_text(json.dumps(CONFIG))
            (folder / 'model.safetensors.index.json').write_bytes(b' ' * (8 * 1024 * 1024 + 1))
            result = subprocess.run([sys.executable, '-B', '-S', str(root / 'qwen_server.py'), '--backend', 'cpu', '--experimental-cpu', '--model', str(folder)], capture_output=True, text=True, timeout=10)
            self.assertNotEqual(result.returncode, 0)
            self.assertIn('Invalid CPU checkpoint', result.stderr)
            self.assertNotIn('optional import reached', result.stderr)
            self.assertNotIn('Loading ', result.stdout)


class BackendTests(unittest.TestCase):
    def capabilities(self, system='Darwin', machine='arm64', missing=()):
        return backends.discover_capabilities(system, machine, lambda name: name not in missing)

    def test_managed_launch_refuses_invalid_ids_before_access_and_retries_exactly(self):
        import qwen_server
        from io import StringIO
        boundary = ' 語' + '🌐' * 2046 + '\ufeff '
        with tempfile.TemporaryDirectory(prefix='PRIVATE ') as temporary:
            folder = Path(temporary) / '\ufeff'
            folder.mkdir()
            (folder / 'config.json').write_text(json.dumps(CONFIG))
            (folder / 'model.safetensors').write_bytes(bytes(512))
            alias = Path(temporary) / 'valid-alias'
            alias.symlink_to(folder, target_is_directory=True)
            for backend in ('auto', 'mlx', 'torch'):
                argv = ['qwen_server.py', '--backend', backend, '--model', str(alias), '--parent-pid', '1']
                with (self.subTest(backend=backend),
                      patch.object(qwen_server, 'Thread') as monitor,
                      patch.object(qwen_server, 'select_backend', return_value='mlx' if backend == 'auto' else backend) as select,
                      patch.object(qwen_server, 'ThreadPoolExecutor') as worker,
                      patch.object(qwen_server, 'load_backend') as load,
                      patch.object(qwen_server, 'create_handler') as handler,
                      patch.object(qwen_server, 'ThreadingHTTPServer') as http,
                      patch('builtins.print') as log):
                    with patch.object(Path, 'open', side_effect=AssertionError('checkpoint read')) as read:
                        for value in (None, '', ' \ufeff\u3000', 'PRIVATE\n', 'PRIVATE\x7f', 'PRIVATE\udcff', boundary + 'x'):
                            flags = [] if value is None else ['--model-id=' + value]
                            with (self.subTest(value=repr(value)[:16]),
                                  patch.object(sys, 'argv', argv + flags), patch.object(sys, 'stderr', StringIO()) as error):
                                with self.assertRaises(SystemExit) as refusal:
                                    qwen_server.main()
                                self.assertEqual(refusal.exception.code, 2)
                                self.assertIn('Invalid model ID. No model was loaded.', error.getvalue())
                                self.assertNotIn('PRIVATE', error.getvalue())
                    for operation in (read, monitor, select, worker, load, handler, http, log):
                        operation.assert_not_called()

                    for value in ('--help', boundary):
                        with patch.object(sys, 'argv', [*argv, '--model-id=' + value]):
                            qwen_server.main()
                        select.assert_called_once_with(backend, CONFIG, experimental_cpu=False)
                        self.assertEqual(handler.call_args.args[2:], (value, folder.resolve()))
                        select.reset_mock()

    def test_managed_checkpoint_metadata_refused_before_selection_and_retry(self):
        import qwen_server
        config = json.dumps(CONFIG).encode()

        def weight_index(name):
            return json.dumps({'weight_map': {
                'PRIVATE': 'model.safetensors', name: 'model.safetensors'}}).encode()

        index = weight_index(' PRI\ufeffVATE ')
        bad = [
            (config[:-1] + b',"model_file":"PRIVATE","model_\\u0066ile":null}', index),
            (config[:-1] + b',"nested":[{"a":1,"a":2}]}', index),
            (config[:-1] + b',"n":NaN}', index),
            (config, index[:-1] + b',"n":Infinity}'),
            (config, b'{"weight_map":{"t":"missing","\\u0074":"model.safetensors"}}'),
            (config, b'{"weight_map":{" ":"model.safetensors"}}'),
            *((config, weight_index(name)) for name in BLANK_TENSOR_NAMES),
            (config, b'{"weight_map":{}}'), (config, b'{"weight_map":{"x":1}}'),
            (b'[]', index), (config, b'null'), (b'\xff', index), (config, b'\xff'),
            (config.ljust(1024 ** 2 + 1), index), (config, index.ljust(8 * 1024 ** 2 + 1)),
        ]
        with tempfile.TemporaryDirectory(prefix='PRIVATE ') as temporary:
            folder = Path(temporary)
            (folder / 'model.safetensors').write_bytes(bytes(512))
            cfg = folder / 'config.json'
            manifest = folder / 'model.safetensors.index.json'
            for kind in ('auto', 'mlx', 'torch'):
                argv = ['qwen_server.py', '--backend', kind, '--model', temporary, '--parent-pid', '1']
                with (self.subTest(kind=kind), patch.object(sys, 'argv', argv),
                      patch.object(qwen_server, 'Thread') as monitor,
                      patch.object(qwen_server, 'select_backend', return_value='mlx' if kind == 'auto' else kind) as select,
                      patch.object(qwen_server, 'ThreadPoolExecutor') as worker,
                      patch.object(qwen_server, 'load_backend') as load,
                      patch.object(qwen_server, 'ThreadingHTTPServer') as http,
                      patch('builtins.print') as log):
                    for number, (first, second) in enumerate(bad):
                        with self.subTest(case=number):
                            cfg.write_bytes(first)
                            manifest.write_bytes(second)
                            with self.assertRaisesRegex(ValueError, '^Invalid checkpoint') as failure:
                                qwen_server.main()
                            self.assertNotIn('PRIVATE', str(failure.exception))
                            self.assertEqual(cfg.read_bytes(), first)
                            self.assertEqual(manifest.read_bytes(), second)
                    for op in (monitor, select, worker, load, http, log):
                        op.assert_not_called()
                    # Exact byte limits, shared shard and corrected metadata.
                    cfg.write_bytes(config.ljust(1024 ** 2))
                    manifest.write_bytes(index.ljust(8 * 1024 ** 2))
                    qwen_server.main()
                    select.assert_called_once_with(kind, CONFIG, experimental_cpu=False)
                    http.assert_called_once()

    def _check_weight_launch(self, folder, requested='mlx', *, selected='mlx', refuse=False):
        import qwen_server
        missing = ('mlx_lm',) if requested == 'auto' and selected == 'torch' else ()
        caps = backends.discover_capabilities('Darwin', 'arm64', lambda name: name not in missing,
                                             experimental_cpu=selected == 'cpu')
        argv = ['qwen_server.py', '--backend', requested, '--model', str(folder), '--parent-pid', '1']
        if selected == 'cpu':
            argv.extend(['--experimental-cpu', '--cpu-max-weight-bytes', '512'])
        with (patch.object(sys, 'argv', argv), patch.object(backends, 'discover_capabilities', return_value=caps),
              patch.object(qwen_server, 'Thread') as monitor, patch.object(qwen_server, 'cpu_load_deadline'),
              patch.object(qwen_server, 'ThreadPoolExecutor') as worker,
              patch.object(qwen_server, 'load_backend') as load,
              patch.object(qwen_server, 'ThreadingHTTPServer') as server, patch('builtins.print') as log):
            if refuse:
                with self.assertRaises(qwen_server.CheckpointError) as failure:
                    qwen_server.main()
                self.assertNotIn('PRIVATE', str(failure.exception))
                self.assertNotIn(str(folder), str(failure.exception))
                for operation in (monitor, worker, load, server, log):
                    operation.assert_not_called()
            else:
                qwen_server.main()
                self.assertEqual(worker.return_value.submit.call_args.args[2], selected)
                server.assert_called_once()

    def test_mlx_visible_extra_weights_require_512_bytes_and_allow_retry(self):
        for indexed in (False, True):
            with self.subTest(indexed=indexed), tempfile.TemporaryDirectory(prefix='PRIVATE ') as temporary:
                folder = Path(temporary)
                (folder / 'config.json').write_text(json.dumps(CONFIG))
                main = folder / ('model-01.safetensors' if indexed else 'model.safetensors')
                main.write_bytes(bytes(512))
                if indexed:
                    (folder / 'model.safetensors.index.json').write_text(json.dumps(
                        {'weight_map': {'a': main.name, 'b': main.name}}))
                extra = folder / 'model-PRIVATE.safetensors'
                (folder / 'other.safetensors').touch()
                (folder / 'model.safetensors.tmp').touch()
                (folder / 'backup').mkdir()
                (folder / 'backup/model-old.safetensors').touch()
                for backend in ('mlx', 'auto'):
                    with self.subTest(backend=backend):
                        extra.write_bytes(bytes(511))
                        self._check_weight_launch(folder, backend, refuse=True)
                        self.assertEqual(extra.stat().st_size, 511)
                        extra.write_bytes(bytes(512))
                        self._check_weight_launch(folder, backend)
                main.unlink()
                self._check_weight_launch(folder, refuse=True)

    def test_mlx_visible_weights_reject_non_files_and_metadata_aliases(self):
        with tempfile.TemporaryDirectory(prefix='PRIVATE ') as temporary:
            root = Path(temporary)
            folder = root / 'model'
            folder.mkdir()
            (folder / 'config.json').write_text(json.dumps(CONFIG))
            primary = folder / 'model.safetensors'
            primary.write_bytes(bytes(512))
            extra = folder / 'model-PRIVATE.safetensors'
            extra.mkdir()
            self._check_weight_launch(folder, refuse=True)
            extra.rmdir()
            outside = root / 'outside'
            outside.write_bytes(bytes(512))
            tokenizer = folder / 'tokenizer.json'
            tokenizer.write_bytes(bytes(512))
            for target in (outside, folder / 'missing', tokenizer):
                extra.symlink_to(target)
                self._check_weight_launch(folder, refuse=True)
                extra.unlink()
            extra.hardlink_to(tokenizer)
            self._check_weight_launch(folder, refuse=True)
            extra.unlink()
            extra.symlink_to(primary)
            self._check_weight_launch(folder)

    def test_mlx_visible_weights_need_matches_and_literal_folder(self):
        with tempfile.TemporaryDirectory(prefix='PRIVATE ') as temporary:
            folder = Path(temporary)
            (folder / 'config.json').write_text(json.dumps(CONFIG))
            (folder / 'part.safetensors').write_bytes(bytes(512))
            (folder / 'model.safetensors.index.json').write_text('{"weight_map":{"a":"part.safetensors"}}')
            self._check_weight_launch(folder, refuse=True)
            # MLX constructs an unescaped glob from the directory name.
            for name in ('a', '[a]'):
                nested = folder / name
                nested.mkdir()
                (nested / 'config.json').write_text(json.dumps(CONFIG))
                (nested / 'model.safetensors').write_bytes(bytes(512))
            self._check_weight_launch(folder / '[a]', 'auto', refuse=True)

    def test_mlx_visible_weights_bound_listing_only_for_selected_mlx(self):
        with tempfile.TemporaryDirectory(prefix='PRIVATE ') as temporary:
            folder = Path(temporary)
            (folder / 'config.json').write_text(json.dumps(CONFIG))
            (folder / 'model.safetensors').write_bytes(bytes(512))
            for index in range(1998):
                (folder / str(index)).touch()
            self._check_weight_launch(folder)
            (folder / 'one-more').touch()
            self._check_weight_launch(folder, 'auto', refuse=True)
            (folder / 'model-PRIVATE.safetensors').write_bytes(bytes(511))
            for requested, selected in [('auto', 'torch'), ('torch', 'torch'), ('cpu', 'cpu')]:
                with self.subTest(requested=requested):
                    self._check_weight_launch(folder, requested, selected=selected)

    def test_managed_unavailable_folder_cli_is_private_and_allows_retry(self):
        command = [sys.executable, '-B', '-S', str(Path(__file__).with_name('qwen_server.py'))]
        with tempfile.TemporaryDirectory(prefix='PRIVATE ') as temporary:
            root = Path(temporary)
            missing = root / 'PRIVATE removed'
            alias = root / 'PRIVATE broken'
            alias.symlink_to(missing, target_is_directory=True)
            loop = root / 'PRIVATE loop'
            loop.symlink_to(loop, target_is_directory=True)
            for kind in ('auto', 'mlx', 'torch'):
                for folder in (missing, alias, loop):
                    with self.subTest(kind=kind, folder=folder.name):
                        result = subprocess.run([*command, '--backend', kind, '--model', str(folder)],
                                                capture_output=True, text=True, timeout=10)
                        self.assertEqual(result.returncode, 2)
                        self.assertEqual(result.stdout, '')
                        self.assertIn('folder is unavailable', result.stderr)
                        self.assertNotIn(temporary, result.stderr)
                        self.assertNotIn('PRIVATE', result.stderr)
                        self.assertNotIn('Traceback', result.stderr)
            missing.mkdir()
            (missing / 'config.json').write_text(json.dumps(CONFIG))
            (missing / 'model.safetensors').write_bytes(bytes(512))
            for kind in ('auto', 'mlx', 'torch'):
                self._check_weight_launch(alias, kind, selected='mlx' if kind == 'auto' else kind)

    def test_managed_inaccessible_folder_is_private_only_at_cli_boundary(self):
        import qwen_server
        import runpy
        from io import StringIO
        script = str(Path(__file__).with_name('qwen_server.py'))
        # Inject permission denial even on hosts that can read mode-000 folders.
        for kind in ('auto', 'mlx', 'torch'):
            argv = [script, '--backend', kind, '--model', 'PRIVATE', '--parent-pid', '1']
            with (self.subTest(kind=kind), patch.object(sys, 'argv', argv),
                  patch.object(sys, 'path', sys.path.copy()), patch.dict(os.environ),
                  patch.object(Path, 'resolve', side_effect=PermissionError('PRIVATE path')),
                  patch.object(sys, 'stderr', StringIO()) as error,
                  patch.object(backends, 'select_backend') as select,
                  patch.object(backends, 'load_backend') as load,
                  patch('threading.Thread') as monitor,
                  patch('concurrent.futures.ThreadPoolExecutor') as worker,
                  patch('http.server.ThreadingHTTPServer') as server):
                with self.assertRaises(PermissionError):
                    qwen_server.main()
                with self.assertRaises(SystemExit) as refusal:
                    runpy.run_path(script, run_name='__main__')
                self.assertEqual(refusal.exception.code, 2)
                self.assertIn('folder is unavailable', error.getvalue())
                self.assertNotIn('PRIVATE', error.getvalue())
                for operation in (select, load, monitor, worker, server):
                    operation.assert_not_called()

    def test_managed_invalid_metadata_cli_is_private(self):
        command = [sys.executable, '-B', '-S', str(Path(__file__).with_name('qwen_server.py'))]
        with tempfile.TemporaryDirectory(prefix='PRIVATE ') as temporary:
            folder = Path(temporary)
            (folder / 'config.json').write_text(json.dumps(CONFIG))
            (folder / 'model.safetensors.index.json').write_text('{"PRIVATE":')
            for kind in ('auto', 'mlx', 'torch'):
                with self.subTest(kind=kind):
                    result = subprocess.run([*command, '--model', temporary, '--backend', kind],
                                            capture_output=True, text=True, timeout=10)
                    self.assertEqual(result.returncode, 2)
                    self.assertEqual(result.stdout, '')
                    self.assertIn('Invalid checkpoint', result.stderr)
                    self.assertNotIn('PRIVATE', result.stderr)
                    self.assertNotIn('Traceback', result.stderr)

    def test_discovery_never_imports_optional_dependencies(self):
        with patch('builtins.__import__', side_effect=AssertionError('import during discovery')):
            result = self.capabilities()
        self.assertEqual(result['unsupported_devices'], ['cpu', 'cuda'])
        for entry in result['backends']:
            self.assertIsNone(entry['device_ready'])
            self.assertIsNone(entry['model_compatible'])
            self.assertEqual(entry['readiness'], 'unverified')

    def test_host_and_missing_dependencies_are_distinct_from_device_readiness(self):
        for system, machine in [('Linux', 'x86_64'), ('Windows', 'AMD64')]:
            for entry in self.capabilities(system, machine)['backends']:
                self.assertFalse(entry['host_supported'])
                self.assertEqual(entry['readiness'], 'unavailable')
        entries = self.capabilities(machine='x86_64')['backends']
        self.assertFalse(entries[0]['host_supported'])
        self.assertTrue(entries[1]['host_supported'])
        missing = self.capabilities(missing=('mlx_lm',))['backends'][0]
        self.assertEqual(missing['missing_dependencies'], ['mlx_lm'])
        self.assertIsNone(missing['device_ready'])

    def test_opt_in_device_probe_skips_unsupported_and_missing_dependencies(self):
        with patch.object(backends, 'probe_device', side_effect=AssertionError('probe')):
            self.capabilities()
            backends.discover_capabilities('Linux', 'x86_64', lambda _: True, True)
            backends.discover_capabilities('Darwin', 'arm64', lambda _: False, True)

    def test_device_probe_distinguishes_available_unavailable_and_error(self):
        for ready in (True, False, None):
            with self.subTest(ready=ready), patch.object(backends, 'probe_device', return_value=ready) as probe:
                result = backends.discover_capabilities('Darwin', 'arm64', lambda _: True, True)
                self.assertEqual(probe.call_count, 2)
                for entry in result['backends']:
                    self.assertIs(entry['device_ready'], ready)
                    self.assertIsNone(entry['model_compatible'])
                    self.assertEqual(entry['readiness'], 'unavailable' if ready is False else 'unverified')

    def test_device_api_imports_never_load_models_and_suppress_private_output(self):
        from types import SimpleNamespace
        from contextlib import redirect_stdout, redirect_stderr
        from io import StringIO
        def status():
            print('PRIVATE /secret')
            print('PRIVATE token', file=sys.stderr)
            return True
        for kind, module in [('mlx', SimpleNamespace(metal=SimpleNamespace(is_available=status))),
                             ('torch', SimpleNamespace(backends=SimpleNamespace(mps=SimpleNamespace(is_available=status))))]:
            output, error = StringIO(), StringIO()
            with patch.object(backends.importlib, 'import_module', return_value=module) as imported, redirect_stdout(output), redirect_stderr(error):
                self.assertTrue(backends.probe_device(kind))
            imported.assert_called_once_with('mlx.core' if kind == 'mlx' else 'torch')
            self.assertEqual(output.getvalue(), '')
            self.assertEqual(error.getvalue(), '')
        for failure in (ImportError('PRIVATE /secret'), RuntimeError('PRIVATE token')):
            with patch.object(backends.importlib, 'import_module', side_effect=failure):
                self.assertIsNone(backends.probe_device('mlx'))
        with patch.object(backends.importlib, 'import_module', return_value=SimpleNamespace(metal=SimpleNamespace(is_available=lambda: 'PRIVATE'))):
            self.assertIsNone(backends.probe_device('mlx'))

    def test_real_cli_device_probe_is_opt_in_and_needs_no_weights(self):
        command = [sys.executable, '-B', str(Path(__file__).with_name('qwen_server.py'))]
        result = subprocess.run([*command, '--capabilities', '--probe-devices'], capture_output=True, text=True, timeout=10, check=True)
        data = json.loads(result.stdout)
        self.assertEqual(data['schema_version'], 1)
        self.assertEqual(result.stderr, '')
        self.assertTrue(all(entry['model_compatible'] is None for entry in data['backends']))
        invalid = subprocess.run([*command, '--probe-devices'], capture_output=True, text=True, timeout=10)
        self.assertNotEqual(invalid.returncode, 0)
        self.assertIn('--probe-devices requires --capabilities', invalid.stderr)

    def test_explicit_selection_and_auto_do_not_load_or_retry(self):
        caps = self.capabilities()
        with patch.object(backends, 'load_backend', side_effect=AssertionError('load')):
            self.assertEqual(backends.select_backend('auto', CONFIG, caps), 'mlx')
            self.assertEqual(backends.select_backend('torch', CONFIG, caps), 'torch')
        for name in ('cuda', 'other'):
            with self.assertRaisesRegex(ValueError, 'Unsupported backend'):
                backends.select_backend(name, CONFIG, caps)
        with self.assertRaisesRegex(ValueError, 'unavailable on this host'):
            backends.select_backend('mlx', CONFIG, self.capabilities(system='Linux'))
        with self.assertRaisesRegex(ValueError, 'requires installed dependencies'):
            backends.select_backend('mlx', CONFIG, self.capabilities(missing=('mlx',)))

    def test_mlx_custom_model_file_refused_before_startup(self):
        import qwen_server
        caps = self.capabilities()
        with tempfile.TemporaryDirectory() as temporary:
            folder = Path(temporary)
            (folder / 'model.safetensors').write_bytes(b'fixture only')
            (folder / 'config.json').write_text(json.dumps({**CONFIG, 'model_file': 'PRIVATE.py'}))
            for choice in ('mlx', 'auto'):
                args = ['qwen_server.py', '--backend', choice, '--model', str(folder)]
                with (self.subTest(choice=choice), patch.object(sys, 'argv', args),
                      patch.object(backends, 'discover_capabilities', return_value=caps),
                      patch.object(qwen_server, 'ThreadPoolExecutor') as executor,
                      patch.object(qwen_server, 'load_backend') as load,
                      patch.object(qwen_server, 'ThreadingHTTPServer') as server):
                    with self.assertRaisesRegex(ValueError, 'model_file') as error:
                        qwen_server.main()
                    self.assertNotIn('PRIVATE', str(error.exception))
                    executor.assert_not_called()
                    load.assert_not_called()
                    server.assert_not_called()

    def test_mlx_rejects_every_non_null_model_file_and_allows_retry(self):
        caps = self.capabilities()
        for marker in ('PRIVATE.py', '', False, 0, [], {}):
            config = {**CONFIG, 'model_file': marker}
            with self.subTest(marker=marker), patch.object(backends, '_load_backend') as load:
                with self.assertRaisesRegex(ValueError, 'model_file'):
                    backends.load_backend('/unused', 'mlx', model_config=config)
                load.assert_not_called()
                with self.assertRaisesRegex(ValueError, 'model_file'):
                    backends.select_backend('mlx', config, caps)

        for fields in ({}, {'model_file': None}, {'text_config': {'model_file': 'nested'}}):
            config = {**CONFIG, **fields}
            with self.subTest(fields=fields), patch.object(backends, '_load_backend') as load:
                self.assertEqual(backends.select_backend('auto', config, caps), 'mlx')
                backends.load_backend('/unused', 'mlx', model_config=config)
                load.assert_called_once()

    def test_model_file_restriction_is_specific_to_mlx(self):
        config = {**CONFIG, 'model_file': 'custom.py'}
        caps = backends.discover_capabilities('Darwin', 'arm64', lambda _: True, experimental_cpu=True)
        torch_only = self.capabilities(missing=('mlx_lm',))
        for choice, available, kind in (('torch', caps, 'torch'), ('auto', torch_only, 'torch'),
                                        ('cpu', caps, 'cpu')):
            with self.subTest(choice=choice), patch.object(backends, '_load_backend') as load:
                self.assertEqual(backends.select_backend(choice, config, available, experimental_cpu=True), kind)
                backends.load_backend('/unused', kind, model_config=config, experimental_cpu=True)
                load.assert_called_once()

    def test_torch_rejects_quantized_folders_before_load(self):
        for field in ('quantization', 'quantization_config'):
            for quantization in ({'bits': 4}, {}, 'unknown'):
                with self.assertRaisesRegex(ValueError, 'unquantized weights'):
                    backends.select_backend('torch', {**CONFIG, field: quantization}, self.capabilities())
        with self.assertRaisesRegex(ValueError, 'Unsupported model architecture'):
            backends.select_backend('mlx', {'architectures': ['Other']}, self.capabilities())

    def test_text_quantization_preserves_mlx_and_refuses_torch(self):
        apple = backends.discover_capabilities('Darwin', 'arm64', lambda _: True, experimental_cpu=True)
        mps_only = self.capabilities(missing=('mlx_lm',))
        for field in ('quantization', 'quantization_config'):
            config = {**CONFIG, field: None, 'text_config': {field: None}}
            choices = (('cpu', apple, 'cpu'), ('torch', apple, 'torch'), ('auto', mps_only, 'torch'))
            for marker in ({'bits': 4}, {}, False):
                quantized = {**config, 'text_config': {field: marker}}
                self.assertEqual(backends.select_backend('mlx', quantized, apple), 'mlx')
                self.assertEqual(backends.select_backend('auto', quantized, apple), 'mlx')
                for choice, caps, _ in choices:
                    with self.subTest(field=field, marker=marker, choice=choice):
                        with self.assertRaisesRegex(ValueError, 'unquantized weights'):
                            backends.select_backend(choice, quantized, caps, experimental_cpu=True)
            for choice, caps, expected in choices:
                self.assertEqual(backends.select_backend(choice, config, caps, experimental_cpu=True), expected)

    def test_unavailable_devices_fail_before_model_import(self):
        from types import SimpleNamespace
        for kind, cls, modules in (
            ('mlx', backends.MLXBackend, {'mlx': SimpleNamespace(core=SimpleNamespace(metal=SimpleNamespace(is_available=lambda: False))), 'mlx.core': SimpleNamespace(metal=SimpleNamespace(is_available=lambda: False))}),
            ('torch', backends.TorchMPSBackend, {'torch': SimpleNamespace(backends=SimpleNamespace(mps=SimpleNamespace(is_available=lambda: False)))})
        ):
            with self.subTest(kind=kind), patch.dict(sys.modules, modules):
                with self.assertRaisesRegex(RuntimeError, 'unavailable; no fallback'):
                    cls(Path('/nonexistent'))

    def test_both_backends_preserve_early_stop_and_deadline(self):
        for cls in (backends.MLXBackend, backends.TorchMPSBackend, backends.TorchCPUBackend):
            instance = object.__new__(cls)
            cancelled = Event()
            cancelled.set()
            with self.assertRaises(backends.GenerationCancelled):
                instance.generate([], 1, None, cancelled, time.monotonic() + 10)
            with self.assertRaises(TimeoutError):
                instance.generate([], 1, None, Event(), time.monotonic() - 1)

    def test_extracted_sibling_assets_work_in_paths_with_spaces(self):
        with tempfile.TemporaryDirectory(prefix='asg runtime assets ') as temporary:
            root = Path(temporary)
            for name in ('qwen_server.py', 'qwen_backends.py'):
                shutil.copyfile(Path(__file__).with_name(name), root / name)
            result = subprocess.run([sys.executable, '-B', str(root / 'qwen_server.py'), '--capabilities'],
                                    cwd='/', capture_output=True, text=True, timeout=10, check=True)
            self.assertEqual(json.loads(result.stdout)['schema_version'], 1)

    def test_preparation_honors_explicit_backend_and_auto_without_model_load(self):
        from types import SimpleNamespace, ModuleType
        mlx = ModuleType('mlx')
        mlx.__path__ = []
        core = ModuleType('mlx.core')
        core.metal = SimpleNamespace(is_available=lambda: True)
        mlx.core = core
        modules = {'mlx': mlx, 'mlx.core': core,
                   'mlx_lm': SimpleNamespace(load=lambda: self.fail('weight load'), stream_generate=None),
                   'torch': SimpleNamespace(backends=SimpleNamespace(mps=SimpleNamespace(is_available=lambda: True))),
                   'transformers': SimpleNamespace(Qwen3_5ForConditionalGeneration=None)}
        for requested, installed, expected in [('mlx', False, 'mlx'), ('torch', True, 'torch'),
                                                ('auto', True, 'mlx'), ('auto', False, 'torch')]:
            with self.subTest(requested=requested, installed=installed), patch.dict(sys.modules, modules), patch.object(backends.importlib.util, 'find_spec', return_value=installed), patch('subprocess.run') as run:
                self.assertEqual(backends.prepare_backend(requested, '/target with spaces'), expected)
                if expected == 'mlx':
                    run.assert_not_called()
                else:
                    run.assert_called_once_with([sys.executable, '-m', 'pip', 'install', '--no-deps', '--target', '/target with spaces', 'accelerate==1.15.0'], check=True)

    def test_missing_or_unavailable_explicit_backend_never_falls_back_or_installs(self):
        from types import SimpleNamespace
        for requested in ('mlx', 'torch'):
            modules = {'mlx': None, 'mlx.core': None, 'mlx_lm': None} if requested == 'mlx' else {'torch': None}
            with self.subTest(requested=requested), patch.dict(sys.modules, modules), patch('subprocess.run') as run:
                with self.assertRaises(ImportError):
                    backends.prepare_backend(requested, '/target')
                run.assert_not_called()
        with patch.dict(sys.modules, {'torch': SimpleNamespace(backends=SimpleNamespace(mps=SimpleNamespace(is_available=lambda: False))), 'transformers': SimpleNamespace(Qwen3_5ForConditionalGeneration=None)}), patch('subprocess.run') as run:
            with self.assertRaisesRegex(RuntimeError, 'unavailable; no fallback'):
                backends.prepare_backend('torch', '/target')
            run.assert_not_called()
        with patch('subprocess.run') as run:
            with self.assertRaises(ValueError):
                backends.prepare_backend('cuda', '/target')
            run.assert_not_called()

    def test_real_cli_needs_no_model_and_outputs_only_json(self):
        command = [sys.executable, '-B', str(Path(__file__).with_name('qwen_server.py'))]
        result = subprocess.run([*command, '--capabilities'], capture_output=True, text=True, timeout=10, check=True)
        data = json.loads(result.stdout)
        self.assertEqual(data['schema_version'], 1)
        self.assertEqual(result.stderr, '')
        missing = subprocess.run(command, capture_output=True, text=True, timeout=10)
        self.assertNotEqual(missing.returncode, 0)
        self.assertIn('--model is required', missing.stderr)


class CPUPreparationTests(unittest.TestCase):
    """Preparation checks existing APIs; no model or device acceptance claim."""
    def modules(self):
        from types import SimpleNamespace
        from unittest.mock import Mock
        return {
            'torch': SimpleNamespace(set_num_threads=Mock(), device=Mock()),
            'transformers': SimpleNamespace(AutoTokenizer=SimpleNamespace(from_pretrained=Mock()),
                                           Qwen3_5ForConditionalGeneration=SimpleNamespace(from_pretrained=Mock())),
            'safetensors': SimpleNamespace(),
            'safetensors.torch': SimpleNamespace(load_file=Mock()),
            'mlx': None, 'mlx_lm': None, 'accelerate': None,
        }

    def test_cpu_checks_apis_without_load_install_device_or_thread_changes(self):
        modules = self.modules()
        with patch.dict(sys.modules, modules), patch('subprocess.run') as run:
            self.assertEqual(backends.prepare_backend('cpu', experimental_cpu=True), 'cpu')
        run.assert_not_called()
        modules['torch'].set_num_threads.assert_not_called()
        modules['torch'].device.assert_not_called()
        modules['transformers'].AutoTokenizer.from_pretrained.assert_not_called()
        modules['transformers'].Qwen3_5ForConditionalGeneration.from_pretrained.assert_not_called()
        modules['safetensors.torch'].load_file.assert_not_called()

    def test_opt_in_validation_precedes_imports_and_side_effects(self):
        for requested, opt_in in [('cpu', False), ('auto', True), ('mlx', True), ('torch', True)]:
            with self.subTest(requested=requested), patch('builtins.__import__', side_effect=AssertionError('import')):
                with self.assertRaisesRegex(ValueError, 'together'):
                    backends.prepare_backend(requested, experimental_cpu=opt_in)
        with patch('builtins.__import__', side_effect=AssertionError('import')):
            with self.assertRaisesRegex(ValueError, 'helper-target'):
                backends.prepare_backend('torch')

    def test_missing_or_broken_dependencies_fail_without_fallback_or_install(self):
        for missing in ('torch', 'transformers', 'safetensors.torch'):
            modules = self.modules()
            modules[missing] = None
            with self.subTest(missing=missing), patch.dict(sys.modules, modules), patch('subprocess.run') as run:
                with self.assertRaises(ImportError):
                    backends.prepare_backend('cpu', experimental_cpu=True)
                run.assert_not_called()
        modules = self.modules()
        modules['torch'].device = None
        with patch.dict(sys.modules, modules), patch('subprocess.run') as run:
            with self.assertRaisesRegex(RuntimeError, 'loader APIs unavailable'):
                backends.prepare_backend('cpu', experimental_cpu=True)
            run.assert_not_called()

    def test_actual_cli_with_spaced_paths_and_no_model_or_helper_directory(self):
        with tempfile.TemporaryDirectory(prefix='asg cpu preparation ') as temporary:
            root = Path(temporary)
            shutil.copyfile(Path(__file__).with_name('qwen_backends.py'), root / 'qwen_backends.py')
            # Stand-in installed libraries fail if any loading/device action runs.
            (root / 'torch.py').write_text('def forbidden(*a, **k): raise AssertionError("side effect")\nset_num_threads = device = forbidden\n')
            (root / 'transformers.py').write_text('class Loader:\n @staticmethod\n def from_pretrained(*a, **k): raise AssertionError("weight load")\nAutoTokenizer = Qwen3_5ForConditionalGeneration = Loader\n')
            (root / 'safetensors').mkdir()
            (root / 'safetensors' / '__init__.py').write_text('')
            (root / 'safetensors' / 'torch.py').write_text('def load_file(*a, **k): raise AssertionError("weight load")\n')
            command = [sys.executable, '-B', str(root / 'qwen_backends.py')]
            helper = root / 'unused helper'
            for arguments in ([], ['--helper-target', str(helper)]):
                result = subprocess.run([*command, '--prepare', 'cpu', '--experimental-cpu', *arguments], cwd='/', capture_output=True, text=True, timeout=10, check=True)
                self.assertIn('cpu runtime dependencies checked', result.stdout)
                self.assertIn('unverified', result.stdout)
                self.assertEqual(result.stderr, '')
                self.assertFalse(helper.exists())
            for arguments in (['--prepare', 'cpu'], ['--prepare', 'auto', '--experimental-cpu'], ['--prepare', 'torch']):
                result = subprocess.run([*command, *arguments], capture_output=True, text=True, timeout=10)
                self.assertEqual(result.returncode, 2)
                self.assertIn('error:', result.stderr)
                self.assertNotIn('Traceback', result.stderr)
            (root / 'transformers.py').write_text('raise ImportError("broken installed dependency")\n')
            result = subprocess.run([*command, '--prepare', 'cpu', '--experimental-cpu'], capture_output=True, text=True, timeout=10)
            self.assertNotEqual(result.returncode, 0)
            self.assertNotIn('dependencies checked', result.stdout)
            self.assertFalse(helper.exists())

    def test_actual_cpu_preparation_cli_private_failures_and_clean_success(self):
        with tempfile.TemporaryDirectory(prefix='PRIVATE CPU preparation ') as temporary:
            root = Path(temporary)
            shutil.copyfile(Path(__file__).with_name('qwen_backends.py'), root / 'qwen_backends.py')
            (root / 'transformers.py').write_text('class Loader:\n @staticmethod\n def from_pretrained(*a, **k): raise AssertionError("weight load")\nAutoTokenizer = Qwen3_5ForConditionalGeneration = Loader\n')
            (root / 'safetensors').mkdir()
            (root / 'safetensors' / '__init__.py').write_text('')
            (root / 'safetensors' / 'torch.py').write_text('def load_file(*a, **k): raise AssertionError("weight load")\n')
            command = [sys.executable, '-B', '-S', str(root / 'qwen_backends.py')]
            helper = root / 'unused helper'
            noise = 'import sys\nprint("PRIVATE stdout")\nprint("PRIVATE stderr", file=sys.stderr)\n'
            for error, expected in [('ImportError', 'dependency unavailable'), ('OSError', 'dependency check failed'),
                                    ('RuntimeError', 'dependency check failed'), ('MemoryError', 'out of memory'),
                                    (None, 'dependencies checked')]:
                with self.subTest(error=error):
                    body = ('raise ' + error + '("PRIVATE /secret/environment TOKEN")\n') if error else 'def forbidden(*a, **k): raise AssertionError("side effect")\nset_num_threads = device = forbidden\n'
                    (root / 'torch.py').write_text(noise + body)
                    result = subprocess.run([*command, '--prepare', 'cpu', '--experimental-cpu', '--helper-target', str(helper)],
                                            cwd='/', capture_output=True, text=True, timeout=10)
                    self.assertEqual(result.returncode, 2 if error else 0, result.stderr)
                    if error:
                        self.assertEqual(result.stdout, '')
                        self.assertIn('CPU preparation failed:', result.stderr)
                        self.assertIn(expected, result.stderr)
                        self.assertIn('no model was loaded, packages installed or fallback attempted', result.stderr)
                        self.assertLess(len(result.stderr), 350)
                    else:
                        self.assertIn(expected, result.stdout)
                        self.assertIn('unverified', result.stdout)
                        self.assertEqual(result.stderr, '')
                    for private in ('PRIVATE', 'TOKEN', temporary, 'Traceback'):
                        self.assertNotIn(private, result.stdout + result.stderr)
                    self.assertFalse(helper.exists())
            # Legacy preparation still exposes its original exception behavior.
            (root / 'torch.py').write_text('raise RuntimeError("LEGACY_SENTINEL")\n')
            result = subprocess.run([*command, '--prepare', 'torch', '--helper-target', str(helper)],
                                    capture_output=True, text=True, timeout=10)
            self.assertEqual(result.returncode, 1)
            self.assertIn('LEGACY_SENTINEL', result.stderr)
            self.assertIn('Traceback', result.stderr)
            # BaseException interruptions are never converted into dependency failures.
            for interruption, code in [('SystemExit(7)', 7), ('KeyboardInterrupt()', -2 if os.name == 'posix' else None)]:
                (root / 'torch.py').write_text('raise ' + interruption + '\n')
                result = subprocess.run([*command, '--prepare', 'cpu', '--experimental-cpu'],
                                        capture_output=True, text=True, timeout=10)
                if code is not None:
                    self.assertEqual(result.returncode, code)
                else:
                    self.assertNotEqual(result.returncode, 2)
                self.assertNotIn('CPU preparation failed:', result.stderr)


class CPUBackendTests(unittest.TestCase):
    """Execute the real backend against injected tensor/model APIs, not inference."""
    def setUp(self):
        from contextlib import nullcontext
        from types import SimpleNamespace
        from unittest.mock import Mock

        class Batch(dict):
            input_ids = SimpleNamespace(shape=(1, 3))
            def to(self, device):
                self.device = device
                return self
        class Streamer:
            def __init__(self, tokenizer, **kwargs):
                self.tokenizer = tokenizer
                self.options = kwargs
        self.batch = Batch(input_ids=Batch.input_ids)
        self.tokenizer = Mock()
        self.tokenizer.apply_chat_template.return_value = 'prompt'
        self.tokenizer.encode.return_value = [1, 2, 3]
        self.tokenizer.return_value = self.batch
        self.model = Mock()
        self.model.eval.return_value = self.model
        self.model.to.return_value = self.model
        self.expected_device = 'cpu'
        self.output_length = 4
        def generate(**kwargs):
            self.assertEqual(self.batch.device, self.expected_device)
            if kwargs['stopping_criteria'][0](None, None):
                return SimpleNamespace(shape=(1, 3))
            kwargs['streamer'].on_finalized_text('Hello ')
            kwargs['streamer'].on_finalized_text('CPU', stream_end=True)
            return SimpleNamespace(shape=(1, self.output_length))
        self.model.generate.side_effect = generate
        self.torch = SimpleNamespace(float32='float32', set_num_threads=Mock(), inference_mode=nullcontext, device=Mock(side_effect=lambda _: nullcontext()))
        self.transformers = SimpleNamespace(
            AutoTokenizer=SimpleNamespace(from_pretrained=Mock(return_value=self.tokenizer)),
            Qwen3_5ForConditionalGeneration=SimpleNamespace(from_pretrained=Mock(return_value=self.model)),
            TextStreamer=Streamer, StoppingCriteria=type('StoppingCriteria', (), {}),
            StoppingCriteriaList=list)
        self.modules = patch.dict(sys.modules, {'torch': self.torch, 'transformers': self.transformers,
                                               'mlx': None, 'mlx_lm': None, 'accelerate': None})
        self.modules.start()
        self.addCleanup(self.modules.stop)
        self.backend = backends.load_backend(Path('/local model with spaces'), 'cpu', experimental_cpu=True, cpu_threads=3)

    def test_declared_context_refuses_before_transfer_and_retry_on_cpu_and_mps(self):
        for cls in (backends.TorchCPUBackend, backends.TorchMPSBackend):
            backend = object.__new__(cls)
            backend.model, backend.tokenizer = self.model, self.tokenizer
            backend.declared_context_tokens = 7
            self.expected_device = backend.device
            self.model.generate.reset_mock()
            if hasattr(self.batch, 'device'): del self.batch.device
            with self.assertRaisesRegex(ValueError, 'Prompt plus requested output'):
                backend.generate([], 5, lambda *a: self.fail('published'), Event(), time.monotonic()+10)
            self.model.generate.assert_not_called()
            self.assertFalse(hasattr(self.batch, 'device'))
            backend.declared_context_tokens = 8
            result = backend.generate([], 5, lambda *a: None, Event(), time.monotonic()+10)
            self.assertEqual(result['prompt_tokens'], 3)
            self.assertEqual(self.model.generate.call_args.kwargs['max_new_tokens'], 5)

    def caps(self, system='Linux', missing=()):
        return backends.discover_capabilities(system, 'x86_64', lambda name: name not in missing, experimental_cpu=True)

    def test_cpu_discovery_is_opt_in_no_import_or_device_probe_and_unverified(self):
        with patch('builtins.__import__', side_effect=AssertionError('optional import')), patch.object(backends, 'probe_device', side_effect=AssertionError('GPU probe')):
            caps = self.caps(missing=('mlx', 'mlx_lm', 'accelerate'))
        cpu = caps['backends'][-1]
        self.assertEqual((cpu['backend'], cpu['device'], cpu['missing_dependencies']), ('cpu', 'cpu', []))
        self.assertTrue(cpu['host_supported'])
        self.assertIsNone(cpu['device_ready'])
        self.assertEqual(cpu['readiness'], 'unverified')
        self.assertEqual(caps['unsupported_devices'], ['cuda'])
        for system in ('Darwin', 'Linux', 'Windows'):
            self.assertEqual(backends.select_backend('cpu', CONFIG, self.caps(system), experimental_cpu=True), 'cpu')
        with self.assertRaisesRegex(ValueError, 'unavailable on this host'):
            backends.select_backend('cpu', CONFIG, self.caps('Other'), experimental_cpu=True)

    def test_missing_cpu_dependencies_are_reported_before_startup_side_effects(self):
        import qwen_server
        for name in ('torch', 'transformers', 'safetensors'):
            with self.subTest(missing=name):
                caps = self.caps(missing=(name,))
                cpu = caps['backends'][-1]
                self.assertEqual(cpu['missing_dependencies'], [name])
                self.assertEqual(cpu['readiness'], 'unavailable')
                self.assertIsNone(cpu['device_ready'])
                with tempfile.TemporaryDirectory(prefix='cpu missing dependency ') as temporary:
                    folder = Path(temporary)
                    (folder / 'config.json').write_text(json.dumps(CONFIG))
                    (folder / 'model.safetensors').write_bytes(b'not real weights')
                    with patch.object(backends, 'discover_capabilities', return_value=caps), patch.object(qwen_server, 'load_backend') as load, patch.object(qwen_server, 'ThreadPoolExecutor') as executor, patch.object(qwen_server, 'ThreadingHTTPServer') as http, patch.object(sys, 'argv', ['qwen_server.py', '--backend', 'cpu', '--experimental-cpu', '--model', str(folder)]):
                        with self.assertRaisesRegex(ValueError, name):
                            qwen_server.main()
                    load.assert_not_called()
                    executor.assert_not_called()
                    http.assert_not_called()

    def test_isolated_cli_discovers_missing_safetensors_without_optional_imports(self):
        with tempfile.TemporaryDirectory(prefix='cpu dependency CLI ') as temporary:
            root = Path(temporary)
            shutil.copyfile(Path(__file__).with_name('qwen_backends.py'), root / 'qwen_backends.py')
            shutil.copyfile(Path(__file__).with_name('qwen_server.py'), root / 'qwen_server.py')
            # -S excludes site packages; sentinel modules exist but must not run.
            for name in ('torch', 'transformers', 'mlx', 'mlx_lm', 'accelerate'):
                (root / (name + '.py')).write_text('raise AssertionError("optional dependency imported")\n')
            command = [sys.executable, '-B', '-S', str(root / 'qwen_server.py')]
            result = subprocess.run([*command, '--backend', 'cpu', '--experimental-cpu', '--capabilities'], cwd='/', capture_output=True, text=True, timeout=10, check=True)
            cpu = json.loads(result.stdout)['backends'][-1]
            self.assertEqual(cpu['missing_dependencies'], ['safetensors'])
            self.assertEqual(cpu['readiness'], 'unavailable')
            self.assertEqual(result.stderr, '')
            legacy = subprocess.run([*command, '--capabilities'], cwd='/', capture_output=True, text=True, timeout=10, check=True)
            self.assertEqual([entry['backend'] for entry in json.loads(legacy.stdout)['backends']], ['mlx', 'torch'])

    def test_selection_and_loading_require_opt_in_and_do_not_fall_back(self):
        with self.assertRaisesRegex(ValueError, 'experimental'):
            backends.select_backend('cpu', CONFIG, self.caps())
        with self.assertRaisesRegex(ValueError, 'experimental'):
            backends.load_backend(Path('/missing'), 'cpu')
        for name in ('torch', 'transformers', 'safetensors'):
            with self.assertRaisesRegex(ValueError, 'requires installed dependencies'):
                backends.select_backend('cpu', CONFIG, self.caps(missing=(name,)), experimental_cpu=True)
        for field in ('quantization', 'quantization_config'):
            for value in ({}, {'bits': 4}, 'unknown'):
                with self.assertRaisesRegex(ValueError, 'unquantized weights'):
                    backends.select_backend('cpu', {**CONFIG, field: value}, self.caps(), experimental_cpu=True)
        with self.assertRaisesRegex(ValueError, 'architecture'):
            backends.select_backend('cpu', {'architectures': ['Other']}, self.caps(), experimental_cpu=True)
        # Auto never acquires CPU fallback, even if CPU dependencies are present.
        with self.assertRaisesRegex(ValueError, 'unavailable on this host'):
            backends.select_backend('auto', CONFIG, self.caps(missing=('mlx_lm',)), experimental_cpu=True)

    def test_loader_pins_cpu_float32_offline_safe_weights_and_threads(self):
        self.torch.set_num_threads.assert_called_once_with(3)
        folder = Path('/local model with spaces')
        self.transformers.AutoTokenizer.from_pretrained.assert_called_once_with(folder, local_files_only=True, trust_remote_code=False)
        self.transformers.Qwen3_5ForConditionalGeneration.from_pretrained.assert_called_once_with(
            folder, local_files_only=True, trust_remote_code=False, use_safetensors=True,
            dtype='float32', device_map=None, attn_implementation='eager')
        self.torch.device.assert_called_once_with('cpu')
        self.model.to.assert_called_once_with('cpu')
        self.assertEqual((self.backend.kind, self.backend.device), ('torch', 'cpu'))
        for threads in (0, 33, True, '2'):
            with self.assertRaisesRegex(ValueError, 'thread limit'):
                backends.load_backend(folder, 'cpu', experimental_cpu=True, cpu_threads=threads)
        self.torch.set_num_threads.assert_called_once()

    def test_streaming_and_length_are_actual_backend_results(self):
        events = []
        self.assertEqual(self.backend.generate([], 2, lambda *e: events.append(e), Event(), time.monotonic()+10), {'finish_reason': 'stop', 'prompt_tokens': 3, 'completion_tokens': 1})
        self.assertEqual(events, [('token', 'Hello '), ('token', 'CPU')])
        call = self.model.generate.call_args.kwargs
        self.assertEqual(call['max_new_tokens'], 2)
        self.assertFalse(call['do_sample'])
        self.assertEqual(call['streamer'].options, {'skip_prompt': True, 'skip_special_tokens': True})
        self.output_length = 5
        self.assertEqual(self.backend.generate([], 2, lambda *_: None, Event(), time.monotonic()+10), {'finish_reason': 'length', 'prompt_tokens': 3, 'completion_tokens': 2})

    def test_checkpoint_structured_output_default_cannot_break_completion(self):
        from types import SimpleNamespace
        original = self.model.generate.side_effect
        def configured(**kwargs):
            result = original(**kwargs)
            # A checkpoint may persist return_dict_in_generate=True. Model API
            # substitutes must honor the explicit per-request override too.
            return (SimpleNamespace(sequences=result)
                    if kwargs.get('return_dict_in_generate', True) else result)
        self.model.generate.side_effect = configured
        for device in ('cpu', 'mps'):
            for output_length, reason in ((4, 'stop'), (5, 'length')):
                with self.subTest(device=device, reason=reason):
                    backend = self.backend if device == 'cpu' else object.__new__(backends.TorchMPSBackend)
                    backend.model, backend.tokenizer = self.model, self.tokenizer
                    self.expected_device = device
                    self.output_length = output_length
                    events = []
                    self.assertEqual(backend.generate([], 2, lambda *e: events.append(e), Event(), time.monotonic()+10), {'finish_reason': reason, 'prompt_tokens': 3, 'completion_tokens': output_length - 3})
                    self.assertEqual(events, [('token', 'Hello '), ('token', 'CPU')])
                    self.assertEqual(self.batch.device, device)

    def test_checkpoint_beam_search_default_cannot_break_completion(self):
        from types import SimpleNamespace
        original = self.model.generate.side_effect
        def configured(**kwargs):
            # Persisted beam/multiple-sequence defaults are incompatible with
            # the single-completion TextStreamer, even with do_sample=False.
            if kwargs.get('num_beams', 4) != 1:
                raise ValueError('streamer cannot be used with beam search')
            if kwargs.get('num_return_sequences', 2) != 1:
                raise ValueError('greedy generation requires one sequence')
            return original(**kwargs)
        self.model.generate.side_effect = configured
        for device in ('cpu', 'mps'):
            for output_length, reason in ((4, 'stop'), (5, 'length')):
                with self.subTest(device=device, reason=reason):
                    backend = self.backend if device == 'cpu' else object.__new__(backends.TorchMPSBackend)
                    backend.model, backend.tokenizer = self.model, self.tokenizer
                    self.expected_device = device
                    self.output_length = output_length
                    events = []
                    self.assertEqual(backend.generate([], 2, lambda *e: events.append(e), Event(), time.monotonic()+10), {'finish_reason': reason, 'prompt_tokens': 3, 'completion_tokens': output_length - 3})
                    self.assertEqual(events, [('token', 'Hello '), ('token', 'CPU')])
                    self.assertEqual(self.batch.device, device)

    def test_shared_torch_generation_preserves_mps_tensor_placement(self):
        self.expected_device = 'mps'
        mps = object.__new__(backends.TorchMPSBackend)
        mps.model, mps.tokenizer = self.model, self.tokenizer
        events = []
        self.assertEqual(mps.generate([], 2, lambda *e: events.append(e), Event(), time.monotonic()+10), {'finish_reason': 'stop', 'prompt_tokens': 3, 'completion_tokens': 1})
        self.assertEqual(self.batch.device, 'mps')
        self.assertEqual(events, [('token', 'Hello '), ('token', 'CPU')])

    def test_counts_and_limit_use_exact_untruncated_generation_tensors(self):
        from types import SimpleNamespace
        for device in ('cpu', 'mps'):
            backend = self.backend if device == 'cpu' else object.__new__(backends.TorchMPSBackend)
            backend.model, backend.tokenizer = self.model, self.tokenizer
            self.expected_device = device
            # Any separate encode result would misrepresent the real batch.
            self.tokenizer.encode.side_effect = AssertionError('duplicate tokenization')
            for length in (4096, 4097):
                with self.subTest(device=device, length=length):
                    self.model.generate.reset_mock()
                    self.tokenizer.reset_mock()
                    self.batch.pop('input_ids', None)
                    self.batch.input_ids = SimpleNamespace(shape=(1, length))
                    self.batch['input_ids'] = self.batch.input_ids
                    if hasattr(self.batch, 'device'):
                        del self.batch.device
                    if length > 4096:
                        with self.assertRaisesRegex(ValueError, '4096-token'):
                            backend.generate([], 2, lambda *_: None, Event(), time.monotonic()+10)
                        self.model.generate.assert_not_called()
                        self.assertFalse(hasattr(self.batch, 'device'))
                    else:
                        for generated in (0, 1, 2):
                            self.output_length = length + generated
                            metrics = backend.generate([], 2, lambda *_: None, Event(), time.monotonic()+10)
                            self.assertEqual(metrics, {'finish_reason': 'length' if generated == 2 else 'stop',
                                                      'prompt_tokens': length, 'completion_tokens': generated})
                        self.assertIs(self.model.generate.call_args.kwargs['input_ids'], self.batch.input_ids)
                    self.tokenizer.assert_called_with('prompt', return_tensors='pt', truncation=False)
                    self.tokenizer.encode.assert_not_called()
            # A refused request does not poison a later request.
            self.batch.input_ids = SimpleNamespace(shape=(1, 3))
            self.batch['input_ids'] = self.batch.input_ids
            self.output_length = 4
            self.assertEqual(backend.generate([], 2, lambda *_: None, Event(), time.monotonic()+10)['prompt_tokens'], 3)

    def test_input_overflow_and_tokenizer_failures_do_not_generate(self):
        from types import SimpleNamespace
        self.batch.input_ids = SimpleNamespace(shape=(1, 4097))
        self.batch['input_ids'] = self.batch.input_ids
        with self.assertRaisesRegex(ValueError, '4096-token'):
            self.backend.generate([], 2, None, Event(), time.monotonic()+10)
        self.model.generate.assert_not_called()
        self.tokenizer.apply_chat_template.side_effect = RuntimeError('tokenizer failure')
        with self.assertRaisesRegex(RuntimeError, 'tokenizer failure'):
            self.backend.generate([], 2, None, Event(), time.monotonic()+10)
        self.model.generate.assert_not_called()

    def test_stop_and_deadline_during_preprocessing_or_stream_do_not_finish(self):
        for stopped in (True, False):
            for stage in ('preprocessing', 'stream'):
                with self.subTest(stopped=stopped, stage=stage):
                    self.model.generate.reset_mock()
                    cancelled = Event()
                    now = [10.0]
                    def interrupt(*_args, **_kwargs):
                        if stopped:
                            cancelled.set()
                        else:
                            now[0] = 30.0
                        return 'prompt'
                    self.tokenizer.apply_chat_template.side_effect = interrupt if stage == 'preprocessing' else None
                    def generate(**kwargs):
                        interrupt()
                        self.assertTrue(kwargs['stopping_criteria'][0](None, None))
                        kwargs['streamer'].on_finalized_text('must not publish')
                    self.model.generate.side_effect = generate
                    events = []
                    with patch.object(backends.time, 'monotonic', side_effect=lambda: now[0]):
                        with self.assertRaises(backends.GenerationCancelled if stopped else TimeoutError):
                            self.backend.generate([], 2, lambda *e: events.append(e), cancelled, 20.0)
                    self.assertEqual(events, [])
                    if stage == 'preprocessing':
                        self.model.generate.assert_not_called()

    def test_missing_cpu_packages_or_load_failure_never_selects_other_loader(self):
        from unittest.mock import Mock
        for name in ('torch', 'transformers'):
            with patch.dict(sys.modules, {name: None}), patch.object(backends, 'MLXBackend') as mlx, patch.object(backends, 'TorchMPSBackend') as mps:
                with self.assertRaises(ImportError):
                    backends.load_backend(Path('/local'), 'cpu', experimental_cpu=True)
                mlx.assert_not_called()
                mps.assert_not_called()
        self.transformers.Qwen3_5ForConditionalGeneration.from_pretrained.side_effect = RuntimeError('load failure')
        with patch.object(backends, 'MLXBackend') as mlx:
            with self.assertRaisesRegex(RuntimeError, 'load failure'):
                backends.load_backend(Path('/local'), 'cpu', experimental_cpu=True)
            mlx.assert_not_called()

    def test_cli_start_forwards_cpu_opt_in_and_thread_limit_with_spaced_paths(self):
        import qwen_server
        from contextlib import redirect_stdout
        from io import StringIO
        from unittest.mock import Mock
        with tempfile.TemporaryDirectory(prefix='cpu model with spaces ') as temporary:
            folder = Path(temporary)
            (folder / 'config.json').write_text(json.dumps(CONFIG))
            (folder / 'model.safetensors').write_bytes(b'fixture only')
            server = Mock()
            server.serve_forever.side_effect = KeyboardInterrupt()
            caps = self.caps(missing=('mlx', 'mlx_lm', 'accelerate'))
            with patch.object(backends, 'discover_capabilities', return_value=caps), patch.object(qwen_server, 'ThreadingHTTPServer', return_value=server) as http, patch.object(sys, 'argv', ['qwen_server.py', '--backend', 'cpu', '--experimental-cpu', '--cpu-threads', '4', '--model', str(folder), '--port', '18765']), redirect_stdout(StringIO()):
                qwen_server.main()
            self.assertEqual(http.call_args.args[0], ('127.0.0.1', 18765))
            self.torch.set_num_threads.assert_called_with(4)
            self.assertEqual(self.transformers.Qwen3_5ForConditionalGeneration.from_pretrained.call_args.args, (folder.resolve(),))
            server.server_close.assert_called_once()

    def test_cli_opt_in_validation_precedes_weights_and_preserves_default_schema(self):
        command = [sys.executable, '-B', str(Path(__file__).with_name('qwen_server.py'))]
        for arguments in (['--backend', 'cpu'], ['--experimental-cpu'],
                          ['--backend', 'cpu', '--experimental-cpu', '--cpu-threads', '0'],
                          ['--backend', 'cpu', '--experimental-cpu', '--cpu-threads', '33'],
                          ['--cpu-threads', '2']):
            result = subprocess.run([*command, *arguments, '--model', '/not a model'], capture_output=True, text=True, timeout=10)
            self.assertNotEqual(result.returncode, 0)
            self.assertIn('error:', result.stderr)
            self.assertNotIn('Traceback', result.stderr)
        for arguments, count in (([], 2), (['--backend', 'cpu', '--experimental-cpu'], 3)):
            result = subprocess.run([*command, *arguments, '--capabilities'], capture_output=True, text=True, timeout=10, check=True)
            self.assertEqual(len(json.loads(result.stdout)['backends']), count)
            self.assertEqual(result.stderr, '')


@unittest.skipUnless(os.environ.get('ASG_CPU_API_FIXTURE') == '1', 'Opt-in tiny random CPU API fixture; not pretrained/non-Apple acceptance')
class CPUAPIFixtureTests(unittest.TestCase):
    def test_tiny_random_local_safetensors_load_and_generate_on_cpu(self):
        """53,792 random parameters, no downloads or pretrained-model claim."""
        import torch
        from transformers import Qwen3_5Config, Qwen3_5ForConditionalGeneration, PreTrainedTokenizerFast
        from tokenizers import Tokenizer, models, pre_tokenizers
        torch.set_num_threads(2)
        torch.manual_seed(0)
        config=Qwen3_5Config(text_config=dict(vocab_size=32,hidden_size=32,intermediate_size=64,num_hidden_layers=2,num_attention_heads=4,num_key_value_heads=2,head_dim=8,layer_types=['linear_attention','full_attention'],linear_key_head_dim=8,linear_value_head_dim=8,linear_num_key_heads=2,linear_num_value_heads=4,linear_conv_kernel_dim=4,rope_parameters={'rope_type':'default','rope_theta':10000.,'partial_rotary_factor':1.,'mrope_section':[1,1,2]},pad_token_id=0,eos_token_id=31),vision_config=dict(depth=1,hidden_size=32,intermediate_size=64,num_heads=4,out_hidden_size=32,num_position_embeddings=16,patch_size=2,spatial_merge_size=2,temporal_patch_size=2),image_token_id=29,video_token_id=30)
        with tempfile.TemporaryDirectory(prefix='asg tiny cpu API ') as temporary:
         folder=Path(temporary)
         with torch.device('cpu'):
          model=Qwen3_5ForConditionalGeneration(config).float().eval()
         params=sum(p.numel() for p in model.parameters())
         self.assertLess(params,100000)
         model.save_pretrained(folder,safe_serialization=True)
         del model
         vocab={'[PAD]':0,'[UNK]':1,**{f'word{i}':i for i in range(2,32)}}
         tok=Tokenizer(models.WordLevel(vocab,unk_token='[UNK]'));tok.pre_tokenizer=pre_tokenizers.Whitespace()
         tokenizer=PreTrainedTokenizerFast(tokenizer_object=tok,unk_token='[UNK]',pad_token='[PAD]')
         tokenizer.chat_template="{% for message in messages %}{{ message['content'] }} {% endfor %}word3"
         tokenizer.save_pretrained(folder)
         kind=backends.select_backend('cpu',json.loads((folder/'config.json').read_text()),experimental_cpu=True)
         t=time.monotonic();backend=backends.load_backend(folder,kind,experimental_cpu=True,cpu_threads=2)
         self.assertTrue(all(p.device.type=='cpu' and p.dtype==torch.float32 for p in backend.model.parameters()))
         events=[];metrics=backend.generate([{'role':'user','content':'word2'}],2,lambda *e:events.append(e),Event(),time.monotonic()+20)
         self.assertIn(metrics['finish_reason'], ('stop','length'))
         self.assertTrue(events)
         print(json.dumps({'scope':'synthetic tiny random model API fixture; not pretrained CPU acceptance','host':backends.platform.system()+' '+backends.platform.machine(),'torch':torch.__version__,'transformers':__import__('transformers').__version__,'parameters':params,'seconds':round(time.monotonic()-t,3),'events':len(events),'result':metrics,'all_parameters':'cpu/float32'}))


class MLXTokenAccountingTests(unittest.TestCase):
    def setUp(self):
        self.backend = object.__new__(backends.MLXBackend)
        self.backend.model = object()
        self.tokenizer = Mock(bos_token='<bos>')
        self.tokenizer.apply_chat_template.return_value = 'prompt'
        self.ids = [1, 2, 3]
        self.tokenizer.encode.return_value = self.ids
        self.backend.tokenizer = self.tokenizer
        self.cancelled = Event()
        self.deadline = time.monotonic() + 10
        self.events = []
        self.results = [SimpleNamespace(text='answer', finish_reason='stop',
                                       generation_tps=2.5, peak_memory=.1,
                                       generation_tokens=2)]
        self.stream = Mock(side_effect=lambda *a, **kw: iter(self.results))
        self.patch = patch.dict(sys.modules, {
            'mlx_lm': SimpleNamespace(stream_generate=self.stream),
            'mlx_lm.sample_utils': SimpleNamespace(make_sampler=lambda **kw: kw),
        })
        self.patch.start()
        self.addCleanup(self.patch.stop)

    def generate(self):
        return self.backend.generate([], 5, lambda *event: self.events.append(event),
                                     self.cancelled, self.deadline)

    def test_checkpoint_chat_uses_remaining_context_including_template_tokens(self):
        self.ids[:] = [42] * 5001
        self.backend.declared_context_tokens = 16384
        metrics = self.backend.generate([], None, lambda *event: self.events.append(event),
                                        self.cancelled, None)
        self.assertEqual(metrics['prompt_tokens'], len(self.ids))
        self.assertIs(self.stream.call_args.kwargs['prompt'], self.ids)
        self.assertEqual(self.stream.call_args.kwargs['max_tokens'], 16384 - len(self.ids))
        self.assertEqual(self.events, [('token', 'answer')])
        with self.assertRaises(backends.RequestTokenLimitError):
            self.generate()  # Standard calls still enforce their input ceiling.

    def test_checkpoint_chat_rejects_exhausted_context_and_honors_stop(self):
        for limit in (None, True, 2, 3):
            self.backend.declared_context_tokens = limit
            with self.assertRaises(backends.RequestTokenLimitError) as error:
                self.backend.generate([], None, self.fail, self.cancelled, None)
            self.assertEqual(error.exception.reason, 'context_budget')
        self.backend.declared_context_tokens = 4
        self.cancelled.set()
        with self.assertRaises(backends.GenerationCancelled):
            self.backend.generate([], None, self.fail, self.cancelled, None)
        self.stream.assert_not_called()

    def test_declared_context_reserves_full_output_before_dispatch_and_retry(self):
        self.backend.declared_context_tokens = 7
        with self.assertRaisesRegex(ValueError, 'Prompt plus requested output'):
            self.generate()
        self.stream.assert_not_called()
        self.assertEqual(self.events, [])
        self.backend.declared_context_tokens = 8
        self.assertEqual(self.generate()['prompt_tokens'], 3)
        self.assertEqual(self.stream.call_args.kwargs['max_tokens'], 5)

    def test_exact_tokens_follow_helpers_bos_policy_and_never_reencode(self):
        for bos, prompt, special in [(None, 'prompt', True), ('<bos>', 'prompt', True),
                                      ('<bos>', '<bos>prompt', False)]:
            with self.subTest(bos=bos, prompt=prompt):
                self.tokenizer.reset_mock()
                self.tokenizer.bos_token = bos
                self.tokenizer.apply_chat_template.return_value = prompt
                metrics = self.generate()
                self.tokenizer.encode.assert_called_once_with(
                    prompt, add_special_tokens=special, truncation=False)
                self.assertIs(self.stream.call_args.kwargs['prompt'], self.ids)
                self.assertEqual(metrics['prompt_tokens'], 3)
                self.assertEqual(metrics['completion_tokens'], 2)
                self.assertEqual(metrics['tokens_per_second'], 2.5)
                self.assertEqual(metrics['peak_memory_gb'], .1)
                self.assertEqual(metrics['finish_reason'], 'stop')

    def test_input_boundary_refuses_before_stream_and_allows_retry(self):
        self.tokenizer.encode.return_value = list(range(4097))
        with self.assertRaisesRegex(ValueError, '4096-token limit'):
            self.generate()
        self.stream.assert_not_called()
        self.assertEqual(self.events, [])
        self.tokenizer.encode.return_value = list(range(4096))
        self.assertEqual(self.generate()['prompt_tokens'], 4096)
        self.assertEqual(self.stream.call_args.kwargs['max_tokens'], 5)

    def test_final_helper_count_includes_nontext_tokens_and_length_finish(self):
        self.results += [SimpleNamespace(text='', finish_reason='length',
                                        generation_tps=3, peak_memory=.2,
                                        generation_tokens=5)]
        metrics = self.generate()
        self.assertEqual(metrics['completion_tokens'], 5)
        self.assertEqual(metrics['finish_reason'], 'length')
        self.assertEqual(self.events, [('token', 'answer')])

    def test_absent_helper_result_does_not_fabricate_completion_count(self):
        self.results = []
        metrics = self.generate()
        self.assertEqual(metrics['prompt_tokens'], 3)
        self.assertNotIn('completion_tokens', metrics)
        self.assertEqual(self.events, [])

    def test_stop_and_deadline_after_encode_and_final_empty_stream(self):
        for stage in ('encode', 'end'):
            for reason in ('stop', 'deadline'):
                with self.subTest(stage=stage, reason=reason):
                    self.cancelled.clear()
                    self.deadline = time.monotonic() + 10
                    self.stream.reset_mock()
                    self.events.clear()
                    def interrupt():
                        if reason == 'stop':
                            self.cancelled.set()
                        else:
                            pass
                    # Deadline is captured by generate: mock monotonic instead.
                    clock = [0]
                    def action():
                        interrupt()
                        clock[0] = 20 if reason == 'deadline' else 0
                    def encode(*a, **kw):
                        if stage == 'encode': action()
                        return self.ids
                    def stream(*a, **kw):
                        action()
                        return iter(())
                    self.tokenizer.encode.side_effect = encode
                    self.stream.side_effect = stream
                    self.deadline = 10
                    error = backends.GenerationCancelled if reason == 'stop' else TimeoutError
                    with patch.object(backends.time, 'monotonic', side_effect=lambda: clock[0]):
                        with self.assertRaises(error): self.generate()
                    if stage == 'encode': self.stream.assert_not_called()
                    self.assertEqual(self.events, [])



if __name__ == '__main__':
    unittest.main()

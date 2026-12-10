# SPDX-License-Identifier: MPL-2.0
# Copyright 2026 Arpit Sinha
"""Ordinary own-code definitions only; no worker requests or native execution."""
import base64
import builtins
import hashlib
import importlib.machinery
import importlib.util
import importlib._bootstrap_external as import_external
import contextlib
import os
import re
from pathlib import Path
import subprocess
import sys
import threading
import types
import unittest
from unittest import mock

import python_syntax_supervisor_loader as loader


class SupervisorLoaderTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.sources = {key: Path(__file__).parent.parent.joinpath(key).read_bytes()
                       for key in loader._IDENTITIES}

    def setUp(self):
        self.handles = []
        self.paths = list(sys.path)
        self.before = set(sys.modules)
        forbidden = 'Worker/native/file-write execution is forbidden'
        targets = [(subprocess, 'Popen'), (subprocess, '_cleanup'), (subprocess, '_fork_exec'),
                   (threading, 'Thread'), (threading, '_start_new_thread')]
        # Do not import a native-binding module just to trap it. When another
        # selected fixture already imported ctypes, prevent subsequent CDLL use.
        ctypes = sys.modules.get('ctypes')
        if ctypes is not None:
            targets.append((ctypes, 'CDLL'))
        targets += [(os, name) for name in ('fork', 'forkpty', 'posix_spawn', 'posix_spawnp',
                    'execv', 'execve', 'waitpid', 'waitid', 'kill', 'killpg', 'pipe', 'pipe2',
                    'write', 'open', 'mkdir', 'unlink')]
        for target, name in targets:
            patch = mock.patch.object(target, name, side_effect=AssertionError(forbidden), create=True)
            patch.start(); self.addCleanup(patch.stop)
        native_open = builtins.open
        def read_only_open(file, mode='r', *args, **kwargs):
            if any(flag in mode for flag in ('w', 'a', 'x', '+')):
                raise AssertionError(forbidden)
            return native_open(file, mode, *args, **kwargs)
        patch = mock.patch.object(builtins, 'open', side_effect=read_only_open)
        patch.start(); self.addCleanup(patch.stop)
        self.addCleanup(self.close_handles)

    def close_handles(self):
        for handle in reversed(self.handles):
            handle.close()
        self.assertEqual(sys.path, self.paths)
        self.assertFalse(any(key.startswith('_asg_fixed_syntax_') and key not in self.before
                             for key in sys.modules))

    @contextlib.contextmanager
    def no_worker_calls(self):
        previous = sys.gettrace()
        calls = []
        def trace(frame, event, arg):
            name = frame.f_globals.get('__name__', '')
            if (event == 'call' and name.endswith('.python_syntax_worker')
                    and frame.f_code.co_name in ('main', 'review_request', 'decode_request',
                                                '_source_request', 'encode_report')):
                calls.append(frame.f_code.co_name)
                raise AssertionError('Worker request entry must never be called')
            return trace
        sys.settrace(trace)
        try:
            yield
        finally:
            sys.settrace(previous)
            self.assertEqual(calls, [])

    def load(self, sources=None):
        with self.no_worker_calls():
            handle = loader.load_supervisor_sources(self.sources if sources is None else sources)
        self.handles.append(handle)
        return handle

    def assert_safe_refusal(self, sources):
        with mock.patch.object(loader, '_compile', wraps=loader._compile) as compile_source:
            with self.assertRaises(loader.SupervisorLoadError) as error:
                self.load(sources)
            compile_source.assert_not_called()
            self.assertNotIn('PRIVATE', str(error.exception))

    def bootstrap_source(self):
        # Exact repository-owned body; Dart tests independently check actual
        # substitution, with a manual byte-for-byte exported-artifact comparison.
        root = Path(__file__).parent.parent
        dart = (root / 'lib/services/python/python_syntax_supervisor_asset.dart').read_text()
        match = re.search(r"final source\s*=\s*" + "'" * 3 + r"(.*?)" + "'" * 3 + ";", dart, re.S)
        self.assertIsNotNone(match)
        source = match[1]
        raw = (root / 'tools/python_syntax_supervisor_loader.py').read_bytes()
        encode = lambda data: base64.b64encode(data).decode('ascii')
        source = source.replace('${base64Encode(verified.loaderBytes)}', encode(raw))
        source = source.replace('${loader.length}', str(len(raw)))
        source = source.replace('${loader.digest}', hashlib.sha256(raw).hexdigest())
        rows = ["    '" + key + "': base64.b64decode('" + encode(data)
                + "', validate=True)," for key, data in self.sources.items()]
        source = source.replace('$modules', '\n'.join(rows))
        self.assertNotIn('$', source)
        self.assertLess(len(source.encode()), 128 * 1024)
        return source

    def run_bootstrap(self, source=None, flags=None):
        # Memory flags are test inputs, never isolated-interpreter evidence.
        if flags is None:
            flags = types.SimpleNamespace(isolated=1, no_site=1, safe_path=1,
                                          dont_write_bytecode=1)
        namespace = {}
        with mock.patch.object(sys, 'flags', flags), self.no_worker_calls():
            exec(compile(self.bootstrap_source() if source is None else source,
                         '<fixed-bootstrap-fixture>', 'exec'), namespace)
        return namespace

    def test_bootstrap_definitions_only_and_owned_registry_lifetime(self):
        name = '_asg_syntax_bootstrap_loader'
        self.assertNotIn(name, sys.modules)
        value = self.run_bootstrap()
        handle, module = value['_supervisor'], value['_loader']
        try:
            self.assertEqual(len(handle.modules), 5)
            self.assertFalse(handle.grants_execution or handle.native_verified)
            self.assertIs(sys.modules[name], module)
            handle.close()
            self.assertIs(sys.modules[name], module)  # Separate owner obligation.
        finally:
            handle.close()
            if sys.modules.get(name) is module: del sys.modules[name]

    def test_bootstrap_interpreter_guards_refuse(self):
        for field in ('isolated', 'no_site', 'safe_path', 'dont_write_bytecode'):
            flags = types.SimpleNamespace(isolated=1, no_site=1, safe_path=1,
                                          dont_write_bytecode=1)
            setattr(flags, field, 0)
            with self.subTest(flag=field), self.assertRaisesRegex(
                    RuntimeError, '^Fixed isolated interpreter required$'):
                self.run_bootstrap(flags=flags)
        for field, value in [('version_info', (3, 11)),
                             ('implementation', types.SimpleNamespace(name='other'))]:
            with mock.patch.object(sys, field, value), self.assertRaisesRegex(
                    RuntimeError, '^Fixed isolated interpreter required$'):
                self.run_bootstrap()
        self.assertNotIn('_asg_syntax_bootstrap_loader', sys.modules)

    def test_bootstrap_tamper_and_collision_preserve_registry(self):
        name = '_asg_syntax_bootstrap_loader'
        source = self.bootstrap_source().replace(
            "_loader_bytes = base64.b64decode('",
            "_loader_bytes = base64.b64decode('AAAA", 1)
        with self.assertRaisesRegex(RuntimeError, '^Fixed loader unavailable$'):
            self.run_bootstrap(source)
        self.assertNotIn(name, sys.modules)
        foreign = types.ModuleType(name)
        with mock.patch.dict(sys.modules, {name: foreign}):
            with self.assertRaisesRegex(RuntimeError, '^Fixed loader already reserved$'):
                self.run_bootstrap()
            self.assertIs(sys.modules[name], foreign)

    def test_bootstrap_compile_failures_remove_only_owned_loader(self):
        name = '_asg_syntax_bootstrap_loader'
        original = compile
        for target in ('<fixed supervisor loader>', '<asg-fixed:python_syntax_supervisor_core>'):
            def fail(raw, filename, *args, **kwargs):
                if filename == target: raise ValueError('PRIVATE compile')
                return original(raw, filename, *args, **kwargs)
            with mock.patch.object(builtins, 'compile', side_effect=fail):
                with self.assertRaisesRegex(RuntimeError, '^Fixed supervisor unavailable$') as error:
                    self.run_bootstrap()
            self.assertIsNone(error.exception.__cause__)
            self.assertNotIn(name, sys.modules)
        foreign = types.ModuleType(name)
        def replace(raw, filename, *args, **kwargs):
            if filename == '<fixed supervisor loader>':
                sys.modules[name] = foreign
                raise ValueError('PRIVATE replacement')
            return original(raw, filename, *args, **kwargs)
        try:
            with mock.patch.object(builtins, 'compile', side_effect=replace):
                with self.assertRaisesRegex(RuntimeError, '^Fixed supervisor unavailable$'):
                    self.run_bootstrap()
            self.assertIs(sys.modules[name], foreign)
        finally:
            if sys.modules.get(name) is foreign: del sys.modules[name]

    def test_complete_pinned_modules_have_private_consistent_class_identity(self):
        handle = self.load()
        modules = handle.modules
        self.assertEqual(list(modules), [item[0] for item in loader._IDENTITIES.values()])
        worker, protocol, core, guard, bridge = modules.values()
        self.assertIs(protocol.worker, worker)
        self.assertIs(core.ControlDecoder, protocol.ControlDecoder)
        self.assertIs(guard.OwnershipLost, core.OwnershipLost)
        self.assertIs(bridge.ChildGuard, guard.ChildGuard)
        self.assertIs(bridge.OwnedProof, core.OwnedProof)
        self.assertTrue(all(module.__name__.startswith(handle.namespace + '.') for module in modules.values()))
        self.assertFalse(any(module.__name__ == '__main__' for module in modules.values()))
        self.assertFalse(handle.grants_execution or handle.native_verified)
        with self.assertRaises(TypeError): modules['extra'] = worker

    def test_every_source_is_verified_before_any_compile(self):
        for key in self.sources:
            changed = dict(self.sources)
            bad = bytearray(changed[key]); bad[100] ^= 1; changed[key] = bad
            self.assert_safe_refusal(changed)
            self.assert_safe_refusal({**self.sources, key: self.sources[key] + b'\n'})
            self.assert_safe_refusal({**self.sources, key: b''})

    def test_missing_extra_bad_keys_and_types_refuse_without_compilation(self):
        self.assert_safe_refusal({})
        self.assert_safe_refusal({**self.sources, 'tools/extra.py': b'PRIVATE'})
        for key in self.sources:
            missing = dict(self.sources); del missing[key]
            self.assert_safe_refusal(missing)
            for value in ('PRIVATE', [1], 3, None):
                self.assert_safe_refusal({**self.sources, key: value})
        first = next(iter(self.sources))
        bad = dict(self.sources); del bad[first]; bad[123] = self.sources[first]
        self.assert_safe_refusal(bad)

    def test_packaged_loader_is_not_accepted_as_a_sixth_definition(self):
        package = dict(self.sources)
        package['tools/python_syntax_supervisor_loader.py'] = (
            Path(__file__).with_name('python_syntax_supervisor_loader.py').read_bytes())
        self.assert_safe_refusal(package)
        # The five-source module view remains the accepted definition boundary.
        handle = self.load(self.sources)
        self.assertEqual(len(handle.modules), 5)

    def test_nonbuiltin_mapping_is_not_called_or_coerced(self):
        class Hostile(dict):
            def __len__(self): raise AssertionError('PRIVATE mapping callback')
            def items(self): raise AssertionError('PRIVATE mapping callback')
        self.assert_safe_refusal(Hostile(self.sources))

    def test_mutable_sources_are_snapshotted_before_compile_callbacks(self):
        source = {key: bytearray(value) for key, value in self.sources.items()}
        real_compile = loader._compile
        def mutate_after_verification(raw, *args, **kwargs):
            for value in source.values(): value[0] ^= 1
            return real_compile(raw, *args, **kwargs)
        with mock.patch.object(loader, '_compile', side_effect=mutate_after_verification):
            handle = self.load(source)
        self.assertEqual(len(handle.modules), 5)

    def test_offset_views_copy_but_shape_format_stride_and_released_views_refuse(self):
        source = {key: memoryview(b'padding' + value + b'end')[7:7 + len(value)]
                  for key, value in self.sources.items()}
        self.load(source)
        key = next(iter(self.sources)); raw = self.sources[key]
        released = memoryview(raw); released.release()
        doubled = b''.join(bytes((value, value)) for value in raw)
        # Construct the invalid wide view even when the reviewed source has odd length.
        # The signed-byte case separately tests wrong format at exact source length.
        aligned = raw + b'\x00' * (len(raw) % 2)
        for bad in (memoryview(raw).cast('B', shape=[1, len(raw)]), memoryview(raw).cast('b'),
                    memoryview(aligned).cast('H'), memoryview(doubled)[::2], released):
            self.assert_safe_refusal({**self.sources, key: bad})

    def test_compile_all_precedes_evaluation_and_late_compile_error_executes_nothing(self):
        real_compile, real_evaluate = loader._compile, loader._evaluate
        events = []
        def compile_source(*args, **kwargs):
            events.append('compile'); return real_compile(*args, **kwargs)
        def evaluate(*args):
            self.assertEqual(events.count('compile'), 5)
            events.append('evaluate'); return real_evaluate(*args)
        with mock.patch.object(loader, '_compile', side_effect=compile_source), \
                mock.patch.object(loader, '_evaluate', side_effect=evaluate):
            self.load()
        self.assertEqual(events[:5], ['compile'] * 5)
        count = 0
        def broken_compile(*args, **kwargs):
            nonlocal count
            count += 1
            if count == 5: raise SyntaxError('PRIVATE later compiler error')
            return real_compile(*args, **kwargs)
        with mock.patch.object(loader, '_compile', side_effect=broken_compile), \
                mock.patch.object(loader, '_evaluate') as evaluate:
            with self.assertRaises(loader.SupervisorLoadError): self.load()
            evaluate.assert_not_called()

    def test_foreign_public_cache_is_never_borrowed_or_modified(self):
        sentinels = {item[0]: types.ModuleType(item[0]) for item in loader._IDENTITIES.values()}
        with mock.patch.dict(sys.modules, sentinels):
            handle = self.load()
            for name, sentinel in sentinels.items():
                self.assertIs(sys.modules[name], sentinel)
                self.assertIsNot(handle.modules[name], sentinel)
            handle.close()
            for name, sentinel in sentinels.items(): self.assertIs(sys.modules[name], sentinel)

    def test_private_namespace_conflict_refuses_before_compile_and_preserves_foreign(self):
        namespace = '_asg_fixed_syntax_collision'
        sentinel = types.ModuleType(namespace)
        with mock.patch.object(loader, '_namespaces', iter(('collision',))), \
                mock.patch.dict(sys.modules, {namespace: sentinel}), \
                mock.patch.object(loader, '_compile') as compile_source:
            with self.assertRaises(loader.SupervisorLoadError): self.load()
            compile_source.assert_not_called()
            self.assertIs(sys.modules[namespace], sentinel)

    def test_late_private_conflict_never_overwrites_foreign_or_evaluates(self):
        name = '_asg_fixed_syntax_late.python_syntax_child_guard'
        foreign = types.ModuleType(name)
        real_compile = loader._compile
        def introduce_conflict(*args, **kwargs):
            sys.modules[name] = foreign
            return real_compile(*args, **kwargs)
        try:
            with mock.patch.object(loader, '_namespaces', iter(('late',))), \
                    mock.patch.object(loader, '_compile', side_effect=introduce_conflict), \
                    mock.patch.object(loader, '_evaluate') as evaluate:
                with self.assertRaises(loader.SupervisorLoadError): self.load()
                evaluate.assert_not_called()
                self.assertIs(sys.modules[name], foreign)
        finally:
            if sys.modules.get(name) is foreign: del sys.modules[name]

    def test_python_version_policy_refuses_before_compilation(self):
        with mock.patch.object(loader.sys, 'version_info', (3, 11, 0)):
            self.assert_safe_refusal(self.sources)

    def test_two_loaded_handles_never_borrow_or_remove_each_others_modules(self):
        first, second = self.load(), self.load()
        self.assertNotEqual(first.namespace, second.namespace)
        for name in first.modules:
            self.assertIsNot(first.modules[name], second.modules[name])
        first.close()
        for module in second.modules.values():
            self.assertIs(sys.modules[module.__name__], module)
        self.assertFalse(second.closed)

    def test_import_failure_rolls_back_only_owned_private_modules(self):
        real_evaluate = loader._evaluate
        def broken(code, namespace):
            if namespace['__name__'].endswith('.python_syntax_supervisor_core'):
                namespace['__builtins__']['__import__']('PRIVATE.forbidden')
            return real_evaluate(code, namespace)
        with mock.patch.object(loader, '_evaluate', side_effect=broken):
            with self.assertRaises(loader.SupervisorLoadError) as error: self.load()
        self.assertNotIn('PRIVATE', str(error.exception))

    def test_per_module_import_allowlist_has_no_arbitrary_or_project_fallback(self):
        handle = self.load()
        core = handle.modules['python_syntax_supervisor_core']
        checked = core.__dict__['__builtins__']['__import__']
        for name in ('os', 'subprocess', 'ctypes', 'ast', 'project', 'python_syntax_child_bridge', 'json.tool'):
            with self.assertRaises(ImportError): checked(name)
        with self.assertRaises(ImportError): checked('math', level=1)
        self.assertIs(checked('math'), loader._STDLIB['math'])

    def test_reentry_is_refused_before_inner_compilation(self):
        real_compile = loader._compile
        refused = []
        def reenter(*args, **kwargs):
            try: loader.load_supervisor_sources(self.sources)
            except loader.SupervisorLoadError: refused.append(True)
            return real_compile(*args, **kwargs)
        with mock.patch.object(loader, '_compile', side_effect=reenter): self.load()
        self.assertEqual(refused, [True] * 5)

    def test_evaluation_reentry_and_close_during_loading_are_refused(self):
        first = self.load()
        real_evaluate = loader._evaluate
        refused = []
        def reenter(code, namespace):
            for operation in (lambda: loader.load_supervisor_sources(self.sources), first.close):
                try: operation()
                except loader.SupervisorLoadError: refused.append(True)
            return real_evaluate(code, namespace)
        with mock.patch.object(loader, '_evaluate', side_effect=reenter): self.load()
        self.assertEqual(len(refused), 10)
        self.assertFalse(first.closed)
        first.close()
        self.assertTrue(first.closed)

    def test_foreign_replacement_survives_close_and_close_is_idempotent(self):
        handle = self.load()
        own = handle.modules['python_syntax_supervisor_core']
        name = own.__name__; foreign = types.ModuleType(name)
        sys.modules[name] = foreign
        try:
            handle.close(); handle.close()
            self.assertTrue(handle.closed)
            self.assertIs(sys.modules[name], foreign)
            self.assertIs(handle.modules['python_syntax_supervisor_core'], own)
            self.assertFalse(any(value is own for value in sys.modules.values()))
            with self.assertRaises(ImportError): own.__dict__['__builtins__']['__import__']('math')
        finally:
            if sys.modules.get(name) is foreign: del sys.modules[name]

    def test_replacement_during_failure_is_preserved_while_own_entries_roll_back(self):
        real_evaluate = loader._evaluate
        replacement = {}
        def replace_then_fail(code, namespace):
            real_evaluate(code, namespace)
            if namespace['__name__'].endswith('.python_syntax_supervisor_core'):
                name = namespace['__name__']; foreign = types.ModuleType(name)
                replacement[name] = foreign; sys.modules[name] = foreign
                raise ImportError('PRIVATE replacement failure')
        try:
            with mock.patch.object(loader, '_evaluate', side_effect=replace_then_fail):
                with self.assertRaises(loader.SupervisorLoadError): self.load()
            for name, foreign in replacement.items(): self.assertIs(sys.modules[name], foreign)
        finally:
            for name, foreign in replacement.items():
                if sys.modules.get(name) is foreign: del sys.modules[name]


@unittest.skipUnless(sys.implementation.name == 'cpython' and sys.version_info[:2] == (3, 12),
                     'Installed CPython3.12 import implementation required')
class InstalledImportCacheTests(unittest.TestCase):
    """Outer runtime trust prerequisite, not the closed own-module loader."""
    def cached_code(self, *, stale, checked_hash=False, unchecked_hash=False,
                    hash_policy='always'):
        name, path = '_asg_cache_probe_not_imported', '/fixed/asg_cache_probe.py'
        source, cached_source = b'source_marker=1\n', b'cached_marker=1\n'
        self.assertEqual(len(source), len(cached_source))
        cache_path = importlib.util.cache_from_source(path)
        cached = compile(cached_source, path, 'exec')  # Code object only, never executed.
        if checked_hash or unchecked_hash:
            header_source = b'other_marker=1\n' if stale else source
            data = bytes(import_external._code_to_hash_pyc(
                cached, importlib.util.source_hash(header_source), checked=not unchecked_hash))
        else:
            data = bytes(import_external._code_to_timestamp_pyc(
                cached, mtime=1235 if stale else 1234, source_size=len(source)))
        source_loader = importlib.machinery.SourceFileLoader(name, path)

        def memory_data(candidate):
            if candidate == cache_path:
                return data
            if candidate == path:
                return source
            raise AssertionError('Unexpected file read')

        self.assertNotIn(name, sys.modules)
        with contextlib.ExitStack() as stack:
            stats = stack.enter_context(mock.patch.object(source_loader, 'path_stats',
                return_value={'mtime': 1234, 'size': len(source)}))
            reads = stack.enter_context(mock.patch.object(source_loader, 'get_data',
                                                          side_effect=memory_data))
            writes = stack.enter_context(mock.patch.object(source_loader, 'set_data',
                side_effect=AssertionError('No bytecode writes')))
            execute = stack.enter_context(mock.patch.object(source_loader, 'exec_module',
                side_effect=AssertionError('Returned code must not execute')))
            stack.enter_context(mock.patch.object(import_external, '_path_stat',
                side_effect=AssertionError('No native file stat')))
            stack.enter_context(mock.patch.object(sys, 'dont_write_bytecode', True))
            stack.enter_context(mock.patch.object(import_external._imp,
                                                   'check_hash_based_pycs', hash_policy))
            result = source_loader.get_code(name)
            stats.assert_called_once_with(path)
            writes.assert_not_called()
            execute.assert_not_called()
            paths = [call.args[0] for call in reads.call_args_list]
        self.assertNotIn(name, sys.modules)
        return result, paths, cache_path, path

    def test_matching_timestamp_cache_is_read_despite_no_bytecode_write(self):
        code, paths, cache_path, unused = self.cached_code(stale=False)
        self.assertEqual(code.co_names, ('cached_marker',))
        self.assertEqual(paths, [cache_path])

    def test_stale_timestamp_cache_compiles_source_without_writing_or_execution(self):
        code, paths, cache_path, path = self.cached_code(stale=True)
        self.assertEqual(code.co_names, ('source_marker',))
        self.assertEqual(paths, [cache_path, path])

    def test_checked_source_hash_is_not_attestation_of_cached_code_body(self):
        code, paths, cache_path, path = self.cached_code(stale=False, checked_hash=True)
        # Header matches source bytes, but the deliberately distinct cached body
        # is not reconstructed or authenticated against that source by this API.
        self.assertEqual(code.co_names, ('cached_marker',))
        self.assertEqual(paths, [cache_path, path])

    def test_mismatched_checked_hash_falls_back_to_source_without_writing(self):
        code, paths, cache_path, path = self.cached_code(stale=True, checked_hash=True)
        self.assertEqual(code.co_names, ('source_marker',))
        self.assertEqual(paths, [cache_path, path])

    def test_default_unchecked_hash_cache_does_not_read_source_contents(self):
        code, paths, cache_path, unused = self.cached_code(
            stale=True, unchecked_hash=True, hash_policy='default')
        self.assertEqual(code.co_names, ('cached_marker',))
        self.assertEqual(paths, [cache_path])

    def test_forced_check_of_unchecked_hash_cache_falls_back_to_source(self):
        code, paths, cache_path, path = self.cached_code(
            stale=True, unchecked_hash=True, hash_policy='always')
        self.assertEqual(code.co_names, ('source_marker',))
        self.assertEqual(paths, [cache_path, path])


if __name__ == '__main__':
    unittest.main()

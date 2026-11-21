# SPDX-License-Identifier: MPL-2.0
# Copyright 2026 Arpit Sinha
"""Owned literal inventory fixtures. No owner paths, Git or model requests."""
import hashlib
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import time
import unittest
from unittest.mock import patch

import imported_workspace_inventory as subject
import test_imported_index as fixture


def repository(root, scope_paths=None, entries=None):
    git = root / '.git'; git.mkdir()
    raw = fixture.encoded([fixture.entry()] if entries is None else entries)
    (git / 'index').write_bytes(raw)
    (git / 'private-object-data').write_bytes(b'not enumerated or read')
    (root / 'lib').mkdir(); (root / 'lib/main.dart').write_bytes(b'owned source')
    (root / 'README.md').write_bytes(b'not indexed')
    return {'version': 1, 'scope': 'imported-workspace-inventory-request',
            'root': str(root), 'python': str(Path(sys.executable).resolve()), 'inventory_id': 'a' * 32,
            'index_request_sha256': 'b' * 64, 'index_observation_sha256': 'c' * 64,
            'index_sha256': hashlib.sha256(raw).hexdigest(), 'index_byte_length': len(raw),
            'scope_paths': ['lib'] if scope_paths is None else scope_paths}


class InventoryTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix='asg-workspace-inventory-')
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name).resolve(); self.serial = 0
        subject.index._stop_requested = False; subject.index._deadline = None
        self.addCleanup(setattr, subject.index, '_stop_requested', False)
        self.addCleanup(setattr, subject.index, '_deadline', None)

    def fixture(self, **options):
        root = self.root / str(self.serial); self.serial += 1; root.mkdir()
        return root, repository(root, **options)

    def observe(self, root, request):
        inventories = []; original = subject.Inventory
        class TrackedInventory(original):
            def __init__(self, data):
                super().__init__(data); inventories.append(self)
        original_read = os.read; expected = os.stat(root / '.git/index')
        def read(fd, limit):
            held = os.fstat(fd)
            self.assertEqual((held.st_dev, held.st_ino), (expected.st_dev, expected.st_ino))
            return original_read(fd, limit)
        raw = json.dumps(request, separators=(',', ':'))
        with patch.object(subject, 'Inventory', TrackedInventory), patch('os.read', side_effect=read), patch('subprocess.Popen', side_effect=AssertionError('No process')) as process:
            value = subject.observe(raw); process.assert_not_called()
        for inventory in inventories:
            for fd in inventory.reader.fds:
                with self.assertRaises(OSError) as error: os.fstat(fd)
                self.assertEqual(error.exception.errno, 9)
        self.assertEqual(value['request_sha256'], hashlib.sha256(raw.encode()).hexdigest())
        for key in ('git_state_verified', 'repository_authenticated', 'mutation_authorized', 'commit_authorized'):
            self.assertIs(value[key], False)
        for key in ('git_untracked', 'git_ignored', 'git_filters'):
            self.assertEqual(value[key], 'unknown')
        if value['status'] != 'observed':
            self.assertIsNone(value['index_sha256']); self.assertIsNone(value['index_byte_length'])
            for key in ('scope_paths', 'files', 'index_paths_not_seen'): self.assertEqual(value[key], [])
        return value

    def test_reviewed_scope_and_request_are_exact_private_and_bounded(self):
        paths = ['lib']; saved = subject.scopes(paths); paths[0] = '.git'
        self.assertEqual(saved, ('lib',))
        root, request = self.fixture()
        bad = [dict(request, version=True), dict(request, version=2), dict(request, extra=False),
               dict(request, index_byte_length=True), dict(request, index_byte_length=262145),
               dict(request, inventory_id='0' * 32), dict(request, index_sha256='X' * 64)]
        for paths in [[], ['lib', 'lib'], ['LIB', 'lib'], ['test', 'lib'], ['lib', 'lib/sub'], ['LIB/sub', 'lib'],
                      ['.git'], ['/lib'], ['lib/../test'], ['.', 'lib'], [3], ['a', 'b', 'c', 'd', 'e']]:
            bad.append(dict(request, scope_paths=paths))
        for data in bad:
            with self.subTest(data=data), patch.object(subject.BoundedReader, 'root', side_effect=AssertionError('No root')):
                with self.assertRaises(ValueError): subject.observe(json.dumps(data))
        raw = json.dumps(request)
        with self.assertRaises(ValueError): subject.observe('{"version":2,' + raw[1:])

    def test_literal_names_scoped_missing_and_no_content_or_authority(self):
        root, request = self.fixture(scope_paths=['.'], entries=[fixture.entry(), fixture.entry(b'lib/missing.dart')])
        (root / '.gitignore').write_bytes(b'*.bin\n'); (root / 'binary.bin').write_bytes(b'\0\xff')
        before = {p: p.read_bytes() for p in root.rglob('*') if p.is_file()}
        value = self.observe(root, request)
        self.assertEqual(value['status'], 'observed')
        self.assertEqual(value['scope_paths'], ['.'])
        self.assertIn({'path': 'lib/main.dart', 'index_declaration': 'indexed'}, value['files'])
        self.assertIn({'path': 'binary.bin', 'index_declaration': 'not_declared'}, value['files'])
        self.assertEqual(value['index_paths_not_seen'], ['lib/missing.dart'])
        self.assertFalse(any(f['path'].startswith('.git/') for f in value['files']))
        self.assertEqual(before, {p: p.read_bytes() for p in before})

    def test_explicit_scopes_do_not_traverse_unrelated_generated_branch(self):
        root, request = self.fixture(entries=[fixture.entry(), fixture.entry(b'lib/missing.dart'), fixture.entry(b'library/outside.dart')])
        generated = root / '.dart_tool'; generated.mkdir()
        for i in range(257): (generated / str(i)).write_bytes(b'unread')
        value = self.observe(root, request)
        self.assertEqual(value['status'], 'observed')
        self.assertEqual(value['files'], [{'path': 'lib/main.dart', 'index_declaration': 'indexed'}])
        self.assertEqual(value['index_paths_not_seen'], ['lib/missing.dart'])
        request['scope_paths'] = ['.']; self.assertEqual(self.observe(root, request)['reason'], 'bounds')

    def test_index_fingerprint_and_malformed_index_have_no_partial_facts(self):
        root, request = self.fixture()
        request['index_sha256'] = 'd' * 64
        self.assertEqual(self.observe(root, request)['reason'], 'index_changed')
        root, request = self.fixture(); path = root / '.git/index'; raw = b'bad index'; path.write_bytes(raw)
        request.update(index_sha256=hashlib.sha256(raw).hexdigest(), index_byte_length=32)
        self.assertEqual(self.observe(root, request)['reason'], 'index_changed')
        raw = b'x' * 32; path.write_bytes(raw); request['index_sha256'] = hashlib.sha256(raw).hexdigest()
        self.assertEqual(self.observe(root, request)['reason'], 'invalid_index')

    def test_names_links_case_aliases_and_nested_git_refuse(self):
        for kind in ('file-link', 'directory-link', 'hardlink', 'case', 'nested-git', 'scope-link', 'scope-case'):
            root, request = self.fixture()
            if kind == 'file-link': (root / 'lib/alias').symlink_to(root / 'lib/main.dart')
            elif kind == 'directory-link': (root / 'lib/alias').symlink_to(root / 'lib', target_is_directory=True)
            elif kind == 'hardlink': os.link(root / 'lib/main.dart', root / 'lib/alias')
            elif kind == 'case': (root / 'lib/main.dart').rename(root / 'lib/Main.dart')
            elif kind == 'nested-git': (root / 'lib/.git').mkdir()
            elif kind == 'scope-link':
                (root / 'alias').symlink_to(root / 'lib', target_is_directory=True); request['scope_paths'] = ['alias']
            else: request['scope_paths'] = ['LIB']
            with self.subTest(kind=kind): self.assertNotEqual(self.observe(root, request)['status'], 'observed')

    def test_filesystem_and_index_file_directory_collisions_refuse_consistently(self):
        for path in (b'lib', b'lib/main.dart/nested'):
            for scopes in (['lib'], ['.']):
                root, request = self.fixture(entries=[fixture.entry(path)], scope_paths=scopes)
                self.assertEqual(self.observe(root, request)['reason'], 'unsupported_layout')

    def test_entry_file_depth_descriptor_and_result_bounds(self):
        root, request = self.fixture()
        for i in range(128): (root / 'lib' / ('f%03d' % i)).write_bytes(b'x')
        self.assertEqual(self.observe(root, request)['reason'], 'bounds')
        root, request = self.fixture()
        path = root / 'lib'
        for i in range(8): path = path / str(i); path.mkdir()
        self.assertEqual(self.observe(root, request)['reason'], 'bounds')
        root, request = self.fixture()
        for i in range(20): (root / 'lib' / str(i)).write_bytes(b'x')
        with patch.object(subject, 'TOTAL_FDS', 16): self.assertEqual(self.observe(root, request)['reason'], 'bounds')
        root, request = self.fixture(scope_paths=['.'], entries=[fixture.entry(('missing%03d' % i).encode()) for i in range(257)])
        self.assertEqual(self.observe(root, request)['reason'], 'bounds')

    def test_derived_index_namespace_bytes_and_count_are_bounded(self):
        entries = [fixture.entry(('/'.join(['branch%03d' % i] + ['segment%02d' % j + 'x' * 60 for j in range(10)] + ['f.dart'])).encode()) for i in range(80)]
        root, request = self.fixture(entries=entries)
        self.assertLess(request['index_byte_length'], 262144)
        self.assertEqual(self.observe(root, request)['reason'], 'bounds')
        root, request = self.fixture()
        with patch.object(subject, 'INDEX_NAMESPACE_COUNT', 1): self.assertEqual(self.observe(root, request)['reason'], 'bounds')

    def test_final_catalog_and_descriptor_fences_reject_late_changes(self):
        original = subject.Inventory.fence
        for kind in ('file', 'index', 'index-lock'):
            root, request = self.fixture(); count = 0
            def fence(inventory):
                nonlocal count
                original(inventory); count += 1
                if count == 2:
                    if kind == 'file': (root / 'lib/main.dart').write_bytes(b'changed')
                    elif kind == 'index': (root / '.git/index').write_bytes(b'changed')
                    elif kind == 'index-lock': (root / '.git/index.lock').write_bytes(b'lock')
            with self.subTest(kind=kind), patch.object(subject.Inventory, 'fence', fence):
                value = self.observe(root, request)
                self.assertNotEqual(value['status'], 'observed')

    def test_stop_during_result_hashing_final_cleanup_and_before_root_refuses(self):
        root, request = self.fixture(); subject.index._stop_requested = True
        with patch.object(subject.BoundedReader, 'root', side_effect=AssertionError('No root')):
            self.assertEqual(self.observe(root, request)['status'], 'stopped')
        subject.index._stop_requested = False
        original = subject.Inventory.candidate
        def candidate(inventory, *args):
            value = original(inventory, *args); subject.index._stop_requested = True; return value
        with patch.object(subject.Inventory, 'candidate', candidate): self.assertEqual(self.observe(root, request)['status'], 'stopped')
        subject.index._stop_requested = False
        original = subject.index.metadata.Reader.close
        def close(reader): original(reader); subject.index._stop_requested = True
        with patch.object(subject.index.metadata.Reader, 'close', close): self.assertEqual(self.observe(root, request)['status'], 'stopped')
        subject.index._stop_requested = False
        original = subject.Inventory.candidate
        def candidate(inventory, *args):
            value = original(inventory, *args); subject.index._deadline = time.monotonic() - 1; return value
        with patch.object(subject.Inventory, 'candidate', candidate): self.assertEqual(self.observe(root, request)['status'], 'unavailable')

    def test_actual_isolated_three_asset_cli_and_generic_errors(self):
        root, request = self.fixture(); private = self.root / 'private'; private.mkdir()
        for name in ('imported_workspace_inventory.py', 'imported_index.py', 'git_head_metadata.py'):
            shutil.copyfile(Path(subject.__file__).with_name(name), private / name)
        payload = private / 'request.json'; payload.write_text(json.dumps(request, separators=(',', ':')))
        def run():
            return subprocess.run([request['python'], '-I', '-S', '-B', str(private / 'imported_workspace_inventory.py'), str(payload)],
                                  cwd=private, env={}, capture_output=True, text=True, timeout=10)
        result = run(); self.assertEqual(result.returncode, 0, result.stderr)
        value = json.loads(result.stdout); self.assertEqual(value['status'], 'observed')
        self.assertFalse(list(private.rglob('*.pyc')))
        payload.write_text('{"private-label":"do not echo"}')
        result = run(); self.assertEqual(result.returncode, 2); self.assertEqual(result.stdout, '')
        self.assertEqual(result.stderr.strip(), 'Workspace inventory unavailable.')


if __name__ == '__main__':
    unittest.main(verbosity=2)

# SPDX-License-Identifier: MPL-2.0
# Copyright 2026 Arpit Sinha
"""Owned-root fixtures; no owner repository traversal or project commands."""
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

import imported_index as index
import imported_linked_index as linked
import test_imported_index as fixture

MAC = sys.platform == 'darwin' and hasattr(linked.fcntl, 'F_GETPATH')


class LinkedIndexTest(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix='asg-linked-index-')
        self.addCleanup(self.temp.cleanup)
        self.base = Path(self.temp.name).resolve()
        self.root, self.meta = self.base / 'worktree', self.base / 'metadata'
        self.root.mkdir()
        self.meta.mkdir()
        self.gitfile, self.backlink = self.root / '.git', self.meta / 'gitdir'
        self.gitfile.write_text('gitdir: ' + str(self.meta) + '\n')
        self.backlink.write_text(str(self.gitfile) + '\n')
        (self.meta / 'index').write_bytes(fixture.encoded([fixture.entry()]))
        (self.meta / 'commondir').symlink_to(self.base / 'never-open-common')
        (self.meta / 'HEAD').write_bytes(b'never read')
        self.data = dict(version=2, scope='imported-index-read-request', root=str(self.root),
                         python=str(Path(sys.executable).resolve()), read_id='a' * 32,
                         layout_profile=linked.PROFILE, metadata_root=str(self.meta))
        index._stop_requested = False
        index._deadline = None
        self.addCleanup(self.reset)

    def reset(self):
        index._stop_requested = False
        index._deadline = None

    def raw(self):
        return json.dumps(self.data, separators=(',', ':'))

    def observe(self, mutate=None, close_stop=False):
        allowed = set()
        for p in (self.gitfile, self.backlink, self.meta / 'index'):
            if p.exists():
                s = p.stat()
                allowed.add((s.st_dev, s.st_ino))
        original_read = os.read
        original_factory = linked._reader
        held = []

        def read(fd, n):
            s = os.fstat(fd)
            self.assertIn((s.st_dev, s.st_ino), allowed, 'Unconsented content read')
            return original_read(fd, n)

        def factory(module):
            reader = original_factory(module)
            held.append(reader)
            fence, close = reader.fence, reader.close
            changed = False

            def final_fence():
                nonlocal changed
                if mutate is not None and not changed:
                    changed = True
                    mutate()
                return fence()

            def cleanup():
                close()
                if close_stop:
                    index._stop_requested = True
            reader.fence, reader.close = final_fence, cleanup
            return reader

        with patch('os.read', side_effect=read), patch.object(linked, '_reader', side_effect=factory), patch('subprocess.Popen', side_effect=AssertionError('No commands')):
            value = linked.observe(self.raw(), index)
        for reader in held:
            for fd in reader.fds:
                with self.assertRaises(OSError):
                    os.fstat(fd)
        if value['status'] != 'observed':
            self.assertIsNone(value['layout_acquisition'])
            self.assertIsNone(value['index_sha256'])
            self.assertIsNone(value['index_byte_length'])
            self.assertEqual(value['entries'], [])
            self.assertEqual(value['optional_caches'], [])
        self.assertFalse(value['repository_authenticated'])
        self.assertEqual(value['common_objects'], 'unknown')
        return value

    def test_strict_lexical_request_before_root_io(self):
        bad = [dict(version=True), dict(version=1), dict(extra=1), dict(read_id='0' * 32),
               dict(metadata_root=str(self.root)), dict(metadata_root=str(self.root / 'child')),
               dict(root=str(self.root / '..' / 'worktree')), dict(python=str(self.meta / 'python')),
               dict(root='/nonascii-å'), dict(layout_profile='other')]
        for changes in bad:
            with self.subTest(changes=changes), patch.object(linked, '_reader', side_effect=AssertionError('No root IO')):
                original = self.data.copy()
                self.data.update(changes)
                with self.assertRaises(ValueError):
                    linked.observe(self.raw(), index)
                self.data = original
        with self.assertRaises(ValueError):
            linked.request(self.raw().replace('"version":2', '"version":2,"version":2'), index)
        with self.assertRaises(ValueError):
            linked.request(' ' * (index.REQUEST_LIMIT + 1), index)

    def test_non_mac_refuses_before_root_io(self):
        with patch.object(linked.sys, 'platform', 'linux'), patch.object(linked, '_reader', side_effect=AssertionError('No root IO')):
            self.assertEqual(self.observe()['reason'], 'host')

    @unittest.skipUnless(MAC, 'Mac held-root identity profile')
    def test_observed_hashes_and_no_writes(self):
        before = {p: p.read_bytes() for p in (self.gitfile, self.backlink, self.meta / 'index')}
        value = self.observe()
        self.assertEqual(value['status'], 'observed')
        self.assertEqual(value['version'], 2)
        self.assertEqual(value['request_sha256'], hashlib.sha256(self.raw().encode()).hexdigest())
        self.assertEqual(value['entries'], [{'path': 'lib/main.dart', 'mode': '100644', 'oid': '61' * 20}])
        for name, p in [('gitfile', self.gitfile), ('backlink', self.backlink)]:
            self.assertEqual(value['layout_acquisition'][name + '_sha256'], hashlib.sha256(before[p]).hexdigest())
            self.assertEqual(value['layout_acquisition'][name + '_byte_length'], len(before[p]))
        self.assertEqual(before, {p: p.read_bytes() for p in before})
        self.assertTrue((self.meta / 'commondir').is_symlink())

    @unittest.skipUnless(MAC, 'Mac held-root identity profile')
    def test_optional_terminal_lf_and_empty_index(self):
        self.gitfile.write_bytes(self.gitfile.read_bytes().rstrip(b'\n'))
        self.backlink.write_bytes(self.backlink.read_bytes().rstrip(b'\n'))
        (self.meta / 'index').write_bytes(fixture.encoded([]))
        self.assertEqual(self.observe()['status'], 'observed')

    @unittest.skipUnless(MAC, 'Mac held-root identity profile')
    def test_marker_shapes_links_and_bounds(self):
        for p in (self.gitfile, self.backlink):
            raw = p.read_bytes()
            for bad in (b'', b'gitdir: ../relative\n', b'/a/../b', b'/bad\0', b'/bad\nextra', b'x' * 4097):
                with self.subTest(p=p.name, raw=bad[:32]):
                    p.write_bytes(bad)
                    self.assertNotEqual(self.observe()['status'], 'observed')
            p.write_bytes(raw)
            other = self.base / 'link-target'
            p.rename(other)
            p.symlink_to(other)
            self.assertNotEqual(self.observe()['status'], 'observed')
            p.unlink()
            other.rename(p)
            os.link(p, other)
            self.assertNotEqual(self.observe()['status'], 'observed')
            other.unlink()
            p.unlink()
            self.assertNotEqual(self.observe()['status'], 'observed')
            p.mkdir()
            self.assertNotEqual(self.observe()['status'], 'observed')
            p.rmdir()
            p.write_bytes(raw)

    @unittest.skipUnless(MAC, 'Mac held-root identity profile')
    def test_unreviewed_target_never_anchored(self):
        self.gitfile.write_text('gitdir: /unreviewed-root\n')
        roots = []
        original = index.metadata.Reader.root
        def root(reader, path):
            roots.append(path)
            return original(reader, path)
        with patch.object(index.metadata.Reader, 'root', root):
            self.assertNotEqual(self.observe()['status'], 'observed')
        self.assertEqual(roots, [str(self.root)])

    @unittest.skipUnless(MAC, 'Mac held-root identity profile')
    def test_late_marker_and_catalog_changes(self):
        for p in (self.gitfile, self.backlink, self.meta / 'index'):
            raw = p.read_bytes()
            def replace():
                old = p.with_name(p.name + '-old')
                p.rename(old)
                p.write_bytes(raw)
            self.assertNotEqual(self.observe(replace)['status'], 'observed')
            p.with_name(p.name + '-old').unlink()
            self.assertNotEqual(self.observe(lambda: p.write_bytes(b'changed'))['status'], 'observed')
            p.write_bytes(raw)
            link = self.base / 'late-link'
            self.assertNotEqual(self.observe(lambda: os.link(p, link))['status'], 'observed')
            link.unlink()
        for directory in (self.root, self.meta):
            new = directory / 'new'
            self.assertNotEqual(self.observe(lambda: new.write_bytes(b'x'))['status'], 'observed')
            new.unlink()

    @unittest.skipUnless(MAC, 'Mac held-root identity profile')
    def test_root_identity_and_case_aliases(self):
        for key, p in [('root', self.root), ('metadata_root', self.meta)]:
            alias = p.with_name(p.name.title())
            if alias.exists():
                self.data[key] = str(alias)
                self.assertNotEqual(self.observe()['status'], 'observed')
                self.data[key] = str(p)
            link = self.base / 'root-link'
            link.symlink_to(p, target_is_directory=True)
            self.data[key] = str(link)
            self.assertNotEqual(self.observe()['status'], 'observed')
            self.data[key] = str(p)
            link.unlink()
            def replace():
                p.rename(p.with_name(p.name + '-old'))
                p.mkdir()
            self.assertNotEqual(self.observe(replace)['status'], 'observed')
            p.rmdir()
            p.with_name(p.name + '-old').rename(p)
            self.assertNotEqual(self.observe(lambda: p.rename(alias))['status'], 'observed')
            alias.rename(p)

    @unittest.skipUnless(MAC, 'Mac held-root identity profile')
    def test_index_failure_and_lock_readset(self):
        p = self.meta / 'index'
        raw = p.read_bytes()
        for bad in (b'x' * 32, b'x' * (index.INDEX_LIMIT + 1)):
            p.write_bytes(bad)
            self.assertEqual(self.observe()['status'], 'invalid')
        p.write_bytes(raw)
        lock = self.meta / 'index.lock'
        lock.write_bytes(b'')
        self.assertEqual(self.observe()['reason'], 'lock_changed')
        lock.unlink()
        self.assertNotEqual(self.observe(lambda: lock.write_bytes(b''))['status'], 'observed')
        lock.unlink()
        p.unlink()
        self.assertEqual(self.observe()['reason'], 'missing_index')

    @unittest.skipUnless(MAC, 'Mac held-root identity profile')
    def test_cancellation_deadline_and_close(self):
        index._stop_requested = True
        self.assertEqual(self.observe()['status'], 'stopped')
        index._stop_requested = False
        self.assertEqual(self.observe(lambda: setattr(index, '_stop_requested', True))['status'], 'stopped')
        index._stop_requested = False
        self.assertEqual(self.observe(close_stop=True)['status'], 'stopped')
        index._stop_requested = False
        self.assertEqual(self.observe(lambda: setattr(index, '_deadline', time.monotonic() - 1))['status'], 'unavailable')
        original = linked._response
        def hash_stop(*args):
            value = original(*args)
            if args[-2] == 'observed':
                index._stop_requested = True
            return value
        with patch.object(linked, '_response', side_effect=hash_stop):
            self.assertEqual(self.observe()['status'], 'stopped')

    @unittest.skipUnless(MAC, 'Mac held-root identity profile')
    def test_descriptor_catalog_and_output_bounds(self):
        with patch.object(linked, 'DESCRIPTORS', 8):
            self.assertEqual(self.observe()['reason'], 'bounds')
        with patch.object(index, 'RESPONSE_LIMIT', 128):
            self.assertEqual(self.observe()['reason'], 'bounds')
        for i in range(65):
            (self.root / str(i)).write_bytes(b'')
        self.assertEqual(self.observe()['reason'], 'bounds')

    @unittest.skipUnless(MAC, 'Mac held-root identity profile')
    def test_runtime_alias_into_metadata_refuses(self):
        self.data['python'] = str(self.base / 'external-python')
        Path(self.data['python']).symlink_to(self.meta / 'python')
        (self.meta / 'python').write_bytes(b'not executed')
        with patch.object(index.sys, 'executable', str(self.meta / 'python')):
            self.assertEqual(self.observe()['reason'], 'invalid_request')

    @unittest.skipUnless(MAC, 'Mac held-root identity profile')
    def test_index_links_and_marker_spelling(self):
        p = self.meta / 'index'
        other = self.meta / 'index-other'
        p.rename(other)
        p.symlink_to(other)
        self.assertNotEqual(self.observe()['status'], 'observed')
        p.unlink()
        other.rename(p)
        os.link(p, other)
        self.assertNotEqual(self.observe()['status'], 'observed')
        other.unlink()
        for p in (self.gitfile, self.backlink):
            alias = p.with_name(p.name.title())
            p.rename(alias)
            self.assertNotEqual(self.observe()['status'], 'observed')
            alias.rename(p)

    def test_isolated_three_asset_cli_and_legacy_preserved(self):
        private = self.base / 'private'
        private.mkdir()
        source = Path(__file__).parent
        for name in ('imported_linked_index.py', 'imported_index.py', 'git_head_metadata.py'):
            shutil.copyfile(source / name, private / name)
        payload = private / 'payload.json'
        payload.write_text(self.raw())
        result = subprocess.run([sys.executable, '-I', '-S', '-B', str(private / 'imported_linked_index.py'), str(payload)], capture_output=True, text=True, env={})
        self.assertEqual(result.stderr, '')
        value = json.loads(result.stdout)
        self.assertEqual(value['status'], 'observed' if MAC else 'unsupported')
        self.assertEqual(result.returncode, 0 if MAC else 2)
        self.assertFalse((private / '__pycache__').exists())
        legacy = self.data.copy()
        for key in ('layout_profile', 'metadata_root'):
            del legacy[key]
        legacy['version'] = 1
        value = index.observe(json.dumps(legacy))
        self.assertEqual(value['version'], 1)
        self.assertEqual(value['status'], 'unsupported')
        self.assertNotIn('layout_acquisition', value)


if __name__ == '__main__':
    unittest.main()

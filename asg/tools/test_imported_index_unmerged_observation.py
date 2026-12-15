# SPDX-License-Identifier: MPL-2.0
# Copyright 2026 Arpit Sinha
"""Obtained-byte diagnostics through real readers, never current Git-state proof.

Refused decoding precedes final reacquisition fences. These cases prove only the
bounded diagnostic, empty authority surface, and unchanged owner-authored fixture.
"""
import contextlib
import hashlib
import itertools
import json
import os
from pathlib import Path
import stat
import struct
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

import imported_index as index
if os.name == 'posix':
    import imported_linked_index as linked
else:
    linked = None


def entry(stage=0):
    name = b'file.dart'
    raw = struct.pack('!10I', 0, 0, 0, 0, 0, 0, 0o100644, 0, 0, 1)
    raw += b'a' * 20 + struct.pack('!H', (stage << 12) | len(name)) + name + b'\0'
    return raw + b'\0' * (-len(raw) % 8)


def encoded(stages, extra=b''):
    body = b'DIRC' + struct.pack('!II', 2, len(stages))
    body += b''.join(entry(stage) for stage in stages) + extra
    return body + hashlib.sha1(body).digest()


def snapshot(root):
    """Read owned bytes and link text only; never traverse a symlink target."""
    values = {}
    for parent, directories, files in os.walk(root, followlinks=False):
        for name in directories + files:
            path = Path(parent) / name
            relative = str(path.relative_to(root))
            mode = path.lstat().st_mode
            if stat.S_ISLNK(mode):
                values[relative] = ('symlink', os.readlink(path))
            elif stat.S_ISDIR(mode):
                values[relative] = ('directory',)
            else:
                if not stat.S_ISREG(mode):
                    raise AssertionError('Unexpected owned fixture type')
                values[relative] = ('file', path.read_bytes())
    return values


@contextlib.contextmanager
def original_observation_state():
    previous = index._stop_requested, index._deadline
    index._stop_requested, index._deadline = False, None
    try:
        yield
    finally:
        index._stop_requested, index._deadline = previous


class Fixture:
    def __init__(self, base, linked_layout):
        self.base, self.linked_layout = base, linked_layout
        self.root = base / 'work'
        self.root.mkdir()
        (base / 'sentinel').write_bytes(b'owner-authored sentinel unchanged')
        (self.root / 'unrelated-link').symlink_to('../sentinel')
        if linked_layout:
            self.metadata = base / 'metadata'
            self.metadata.mkdir()
            self.gitfile = f'gitdir: {self.metadata}\n'.encode('ascii')
            self.backlink = f'{self.root}/.git\n'.encode('ascii')
            (self.root / '.git').write_bytes(self.gitfile)
            (self.metadata / 'gitdir').write_bytes(self.backlink)
        else:
            self.metadata = self.root / '.git'
            self.metadata.mkdir()
        (self.metadata / 'unrelated').write_bytes(b'not parsed')
        self.path = self.metadata / 'index'
        data = {'version': 2 if linked_layout else 1,
                'scope': 'imported-index-read-request', 'root': str(self.root),
                'python': str(Path(sys.executable).resolve(strict=True)),
                'read_id': 'a' * 32}
        if linked_layout:
            data.update(layout_profile=linked.PROFILE,
                        metadata_root=str(self.metadata))
        self.raw = json.dumps(data, separators=(',', ':'))
        self.request = data

    def observe(self, test, raw_index, routed=False):
        self.path.write_bytes(raw_index)
        before = snapshot(self.base)
        previous_state = index._stop_requested, index._deadline
        with original_observation_state(), patch.object(
                subprocess, 'Popen', side_effect=AssertionError('No process allowed')) as denied:
            value = (index.observe(self.raw) if not self.linked_layout or routed
                     else linked.observe(self.raw, index))
            denied.assert_not_called()
        test.assertEqual((index._stop_requested, index._deadline), previous_state)
        test.assertEqual(snapshot(self.base), before)
        test.assertEqual(value['request_sha256'], hashlib.sha256(self.raw.encode()).hexdigest())
        test.assertEqual(value['read_id'], self.request['read_id'])
        test.assertEqual(value['root'], str(self.root))
        test.assertEqual(value['version'], self.request['version'])
        test.assertEqual(value['scope'], 'imported-index-observation')
        keys = {'version', 'scope', 'request_sha256', 'read_id', 'root',
                'status', 'reason', 'format', 'index_sha256', 'index_byte_length',
                'optional_caches', 'entries', 'git_state_verified', 'working_tree',
                'head_membership', 'commit_authorized', 'mutation_authorized', 'recorded_at'}
        if self.linked_layout:
            keys.update(('layout_profile', 'metadata_root', 'layout_acquisition',
                         'repository_authenticated', 'common_objects'))
        test.assertEqual(set(value), keys)
        test.assertFalse(value['git_state_verified'])
        test.assertFalse(value['commit_authorized'])
        test.assertFalse(value['mutation_authorized'])
        test.assertEqual(value['working_tree'], 'unknown')
        test.assertEqual(value['head_membership'], 'unknown')
        test.assertIsInstance(value['recorded_at'], str)
        if self.linked_layout:
            test.assertEqual(value['layout_profile'], linked.PROFILE)
            test.assertEqual(value['metadata_root'], str(self.metadata))
            test.assertFalse(value['repository_authenticated'])
            test.assertEqual(value['common_objects'], 'unknown')
        return value


def refused(test, value, status, reason, linked_layout):
    test.assertEqual((value['status'], value['reason']), (status, reason))
    for key in ('format', 'index_sha256', 'index_byte_length'):
        test.assertIsNone(value[key])
    test.assertEqual(value['entries'], [])
    test.assertEqual(value['optional_caches'], [])
    if linked_layout:
        test.assertIsNone(value['layout_acquisition'])


class ObservationCases:
    linked_layout = False

    def fixture(self):
        temporary = tempfile.TemporaryDirectory(prefix='asg-unmerged-observation-')
        self.addCleanup(temporary.cleanup)
        return Fixture(Path(temporary.name).resolve(strict=True), self.linked_layout)

    def test_every_valid_nonzero_stage_subset_has_only_refusal_metadata(self):
        fixture = self.fixture()
        for size in (1, 2, 3):
            for stages in itertools.combinations((1, 2, 3), size):
                with self.subTest(stages=stages):
                    value = fixture.observe(self, encoded(stages))
                    refused(self, value, 'unsupported', 'unmerged', self.linked_layout)
                    if self.linked_layout:
                        routed = fixture.observe(self, encoded(stages), routed=True)
                        refused(self, routed, 'unsupported', 'unmerged', True)

    def test_malformed_checksum_and_extension_keep_prior_reason(self):
        fixture = self.fixture()
        corrupt = bytearray(encoded((1, 2, 3)))
        corrupt[-1] ^= 1
        variants = [(bytes(corrupt), 'invalid', 'checksum'),
                    (encoded((1,), b'LINK' + struct.pack('!I', 0)), 'unsupported', 'extension'),
                    (encoded((2,), b'TREE' + struct.pack('!I', 100)), 'invalid', 'bounds')]
        for raw_index, status, reason in variants:
            with self.subTest(reason=reason):
                refused(self, fixture.observe(self, raw_index), status, reason, self.linked_layout)

    def test_supported_stage_zero_control_uses_real_reader(self):
        fixture = self.fixture()
        raw_index = encoded((0,), b'TREE' + struct.pack('!I', 0))
        value = fixture.observe(self, raw_index)
        self.assertEqual(value['status'], 'observed')
        self.assertIsNone(value['reason'])
        self.assertEqual(value['format'], 'index-v2-sha1')
        self.assertEqual(value['index_sha256'], hashlib.sha256(raw_index).hexdigest())
        self.assertEqual(value['index_byte_length'], len(raw_index))
        self.assertEqual(value['optional_caches'], ['TREE'])
        self.assertEqual(value['entries'], [{'path': 'file.dart', 'mode': '100644', 'oid': '61' * 20}])
        if self.linked_layout:
            self.assertEqual(value['layout_acquisition'], {
                'gitfile_sha256': hashlib.sha256(fixture.gitfile).hexdigest(),
                'gitfile_byte_length': len(fixture.gitfile),
                'backlink_sha256': hashlib.sha256(fixture.backlink).hexdigest(),
                'backlink_byte_length': len(fixture.backlink)})


@unittest.skipUnless(index.metadata.SUPPORTED_HOST, 'POSIX no-follow descriptor acceptance unavailable; #400')
class DirectObservationTests(ObservationCases, unittest.TestCase):
    pass


@unittest.skipUnless(sys.platform == 'darwin' and linked is not None
                     and hasattr(linked.fcntl, 'F_GETPATH') and index.metadata.SUPPORTED_HOST,
                     'Explicit linked descriptor profile is Mac-only; #400')
class LinkedObservationTests(ObservationCases, unittest.TestCase):
    linked_layout = True


if __name__ == '__main__':
    unittest.main()

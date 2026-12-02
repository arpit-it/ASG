# SPDX-License-Identifier: MPL-2.0
# Copyright 2026 Arpit Sinha
import json
import os
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

import html_container_ownership as record


class OwnershipTests(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory(prefix='asg-owned-record-')
        self.addCleanup(self.temporary.cleanup)
        self.root = Path(self.temporary.name).resolve()
        self.value = record.identity('unix:///local.sock', 'a' * 64, 'b' * 32)

    def raw(self, data):
        target = self.root / record.NAME
        target.write_bytes(data)
        target.chmod(0o600)
        return target

    def test_private_real_roundtrip_and_exclusive_publication(self):
        record.publish(self.root, self.value)
        self.assertEqual(record.read(self.root), self.value)
        before = (self.root / record.NAME).read_bytes()
        with self.assertRaises(FileExistsError):
            record.publish(self.root, self.value)
        self.assertEqual((self.root / record.NAME).read_bytes(), before)
        self.assertEqual(sorted(p.name for p in self.root.iterdir()), [record.NAME])
        self.assertEqual((self.root / record.NAME).stat().st_mode & 0o777, 0o600)

    def test_remote_ambiguous_or_noncanonical_daemons_refuse(self):
        for endpoint in ['tcp://host', 'ssh://host', 'unix:///', 'unix:///a/../b',
                         'unix:///a//b', 'unix:////a', 'unix:///a/./b', 'unix:///a?x',
                         'unix:///a\n', 'unix:///a%2fb', 'unix:///' + 'a' * 1024]:
            with self.subTest(endpoint=endpoint), self.assertRaises(ValueError):
                record.identity(endpoint, 'a' * 64, 'b' * 32)

    def test_strict_fields_types_and_fixed_policy(self):
        changes = {'version': True, 'kind': 'complete', 'containerId': 'short',
                   'nonce': 'C' * 32, 'image': 'other', 'scriptSha256': 'c' * 64,
                   'policySha256': 'd' * 64, 'daemon': []}
        for key, value in changes.items():
            data = {**self.value, key: value}
            with self.subTest(key=key), self.assertRaises(ValueError):
                record.publish(self.root, data)
        for data in [{**self.value, 'cleanup': 'done'}, {}, [],
                     {k: v for k, v in self.value.items() if k != 'nonce'}]:
            with self.assertRaises(ValueError):
                record.publish(self.root, data)
        self.assertEqual(list(self.root.iterdir()), [])

    def test_linked_or_nonprivate_directory_refuses(self):
        link = self.root / 'link'
        link.symlink_to(self.root, target_is_directory=True)
        with self.assertRaises(ValueError):
            record.publish(link, self.value)
        with self.assertRaises(ValueError):
            record.read(Path('relative'))
        self.root.chmod(0o755)
        with self.assertRaises(ValueError):
            record.publish(self.root, self.value)
        self.root.chmod(0o700)

    def test_wrong_directory_owner_refuses_before_publication(self):
        with patch.object(record.os, 'getuid', return_value=os.getuid() + 1):
            with self.assertRaises(ValueError):
                record.publish(self.root, self.value)
        self.assertEqual(list(self.root.iterdir()), [])

    def test_reader_rejects_links_nonregular_and_public_files(self):
        target = self.root / record.NAME
        target.symlink_to(self.root / 'absent')
        with self.assertRaises(OSError):
            record.read(self.root)
        with self.assertRaises(FileExistsError):
            record.publish(self.root, self.value)
        target.unlink()
        os.mkfifo(target, 0o600)
        with self.assertRaises(ValueError):
            record.read(self.root)
        target.unlink()
        self.raw(json.dumps(self.value).encode()).chmod(0o644)
        with self.assertRaises(ValueError):
            record.read(self.root)

    def test_reader_rejects_oversize_duplicate_malformed_and_changed_policy(self):
        for data in [b'x' * (record.LIMIT + 1), b'{bad', b'\xff',
                     ('{"version":1,' + json.dumps(self.value)[1:]).encode(),
                     json.dumps({**self.value, 'policySha256': 'c' * 64}).encode()]:
            self.raw(data)
            with self.assertRaises((ValueError, UnicodeError)):
                record.read(self.root)

    def test_file_sync_failure_does_not_publish_or_leave_temporary(self):
        with patch.object(record.os, 'fsync', side_effect=OSError('fixture')):
            with self.assertRaises(OSError):
                record.publish(self.root, self.value)
        self.assertEqual(list(self.root.iterdir()), [])

    def test_directory_sync_failure_preserves_exclusive_record_as_uncertain(self):
        original = record.os.fsync
        count = 0
        def sync(descriptor):
            nonlocal count
            count += 1
            if count == 2:
                raise OSError('fixture directory sync')
            original(descriptor)
        with patch.object(record.os, 'fsync', side_effect=sync):
            with self.assertRaises(OSError):
                record.publish(self.root, self.value)
        self.assertEqual(record.read(self.root), self.value)
        with self.assertRaises(FileExistsError):
            record.publish(self.root, self.value)
        self.assertEqual(sorted(p.name for p in self.root.iterdir()), [record.NAME])

    def test_fixed_policy_changes_invalidate_old_records(self):
        record.publish(self.root, self.value)
        with patch.object(record.probe, 'SCRIPT', 'different fixed script'):
            with self.assertRaises(ValueError):
                record.read(self.root)


if __name__ == '__main__':
    unittest.main()

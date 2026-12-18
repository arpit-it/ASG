# SPDX-License-Identifier: MPL-2.0
# Copyright 2026 Arpit Sinha
"""Actual SDK-owner close control flow; supplied slots never prove ownership."""
import errno
import os
import sys
import unittest
from types import SimpleNamespace
from unittest.mock import patch

import imported_linked_commit_copy_recheck as reader
import imported_linked_commit_edit_comparison as comparison
import imported_linked_dart_diagnostics as diagnostics


def info():
    return SimpleNamespace(st_dev=1, st_ino=2, st_mode=0o100600,
                           st_nlink=1, st_size=0, st_mtime_ns=0,
                           st_ctime_ns=0, st_uid=501, st_gid=20)


class SdkOwnerCloseQuarantineTests(unittest.TestCase):
    def owners(self):
        for profile, factory in (
                ('legacy', diagnostics.acquisition_owner_class),
                ('joint-readonly', diagnostics.joint_readonly_acquisition_owner_class)):
            cls = factory(comparison, reader)
            owner = cls.__new__(cls)  # Negative supplied-slot data, not acquisition.
            owner.fds = {}
            owner.scans = set()
            owner.uncertain = False
            owner._closed = False
            owner._sdk_close_attempted = set()
            owner._sdk_close_reentered = set()
            owner._sdk_parent_epochs = {}
            owner._sdk_parent_retirement = None
            owner._sdk_parent_retirement_attempted = False
            owner._sdk_cleanup_running = False
            owner._workspace_manager = owner._bootstrap_transport = None
            yield profile, owner

    def test_unwitnessed_slot_is_quarantined_before_any_syscall(self):
        for profile, owner in self.owners():
            with self.subTest(profile=profile):
                owner.fds[123] = None
                effects = []
                def forbidden(*args):
                    effects.append(args)
                    raise AssertionError('Unwitnessed descriptor must not be touched')
                with patch.object(os, 'fstat', forbidden), patch.object(os, 'close', forbidden):
                    with self.assertRaises(reader.Refusal) as error:
                        owner.close(123)
                    with self.assertRaises(reader.Refusal):
                        owner.close(123)
                self.assertEqual(error.exception.reason, 'cleanup_uncertain')
                self.assertEqual(effects, [])
                self.assertTrue(owner.uncertain)
                self.assertEqual(owner.fds, {123: None})
                self.assertIn(123, owner._sdk_close_attempted)

    def test_lost_close_ack_never_samples_or_retries_old_lifetime(self):
        for profile, owner in self.owners():
            with self.subTest(profile=profile):
                owner.fds[123] = (1, 2)
                effects = []
                def sample(fd):
                    effects.append(('fstat', fd))
                    if len(effects) != 1:
                        raise AssertionError('No post-error probe of possibly reused number')
                    return info()
                def close(fd):
                    effects.append(('close', fd))
                    raise OSError(errno.EIO, 'Close acknowledgement unavailable')
                with patch.object(os, 'fstat', sample), patch.object(os, 'close', close):
                    with self.assertRaises(reader.Refusal):
                        owner.close(123)
                    with self.assertRaises(reader.Refusal):
                        owner.close(123)
                self.assertEqual(effects, [('fstat', 123), ('close', 123)])
                self.assertEqual(owner.fds, {123: (1, 2)})
                self.assertTrue(owner.uncertain)
                self.assertIn(123, owner._sdk_close_attempted)

    def test_cleanup_drains_known_slots_and_retains_unwitnessed_slot(self):
        for profile, owner in self.owners():
            with self.subTest(profile=profile):
                owner.fds = {123: None, 124: (1, 2)}
                effects, closed = [], set()
                def sample(fd):
                    effects.append(('fstat', fd))
                    self.assertEqual(fd, 124, 'Unknown slot must not be sampled')
                    if fd in closed:
                        raise OSError(errno.EBADF, 'Known close completed')
                    return info()
                def close(fd):
                    effects.append(('close', fd))
                    self.assertEqual(fd, 124, 'Unknown slot must not be closed')
                    closed.add(fd)
                with patch.object(os, 'fstat', sample), patch.object(os, 'close', close):
                    with self.assertRaises(reader.Refusal):
                        owner.finish_cleanup()
                    before = list(effects)
                    with self.assertRaises(reader.Refusal):
                        owner.finish_cleanup()
                self.assertEqual(effects, before)
                self.assertEqual(effects, [('fstat', 124), ('close', 124), ('fstat', 124)])
                self.assertEqual(owner.fds, {123: None})
                self.assertTrue(owner.uncertain)
                self.assertTrue(owner._closed)

    def test_known_success_still_requires_ebadf_and_clears_its_epoch(self):
        for profile, owner in self.owners():
            with self.subTest(profile=profile):
                owner.fds[123] = (1, 2)
                owner._sdk_parent_epochs[123] = object()
                closed = []
                def sample(fd):
                    if closed:
                        raise OSError(errno.EBADF, 'Known close completed')
                    return info()
                with patch.object(os, 'fstat', sample), patch.object(os, 'close', closed.append):
                    owner.close(123)
                self.assertEqual(closed, [123])
                self.assertFalse(owner.fds)
                self.assertFalse(owner._sdk_parent_epochs)
                self.assertNotIn(123, owner._sdk_close_attempted)
                self.assertFalse(owner.uncertain)


@unittest.skipUnless(sys.platform == 'darwin' and
                     os.environ.get('ASG_SDK_CLOSE_NATIVE') == 'true',
                     'Explicit owned real-OS SDK-close negative fixture')
class SdkOwnerRealCloseQuarantineTests(unittest.TestCase):
    def test_close_ack_loss_does_not_probe_or_close_new_epoch(self):
        import tempfile
        from pathlib import Path
        # Actual owner.close code and real OS, supplied ownership ledger only:
        # this does not prove ORIGINAL acquisition, grant or execution authority.
        for profile, owner in SdkOwnerCloseQuarantineTests().owners():
            with self.subTest(profile=profile):
                root = Path(tempfile.mkdtemp(prefix='asg-sdk-close-ack-'))
                fd = replacement = None
                retire_attempted = False
                closed_returned = False
                effects = []
                native_close, native_open, native_fstat = os.close, os.open, os.fstat
                try:
                    fd = native_open(root / 'old', os.O_CREAT | os.O_EXCL | os.O_RDWR |
                                     os.O_NOFOLLOW | os.O_CLOEXEC, 0o600)
                    facts = native_fstat(fd)
                    owner.fds[fd] = (facts.st_dev, facts.st_ino)
                    def sample(value):
                        effects.append(('fstat', value))
                        if closed_returned:
                            raise AssertionError('No SDK probe after lost close ACK')
                        return native_fstat(value)
                    def close_then_reuse(value):
                        nonlocal replacement, closed_returned
                        self.assertEqual(value, fd)
                        effects.append(('close', value))
                        native_close(value)
                        closed_returned = True
                        replacement = native_open(root / 'new', os.O_CREAT | os.O_EXCL |
                                                  os.O_RDWR | os.O_NOFOLLOW | os.O_CLOEXEC, 0o600)
                        self.assertEqual(replacement, fd, 'Real descriptor-number reuse required')
                        self.assertEqual(os.write(replacement, b'NEW OWNED EPOCH'), 15)
                        raise OSError(errno.EIO, 'Actual close returned, acknowledgement lost')
                    retire_attempted = True
                    with patch.object(os, 'fstat', sample), patch.object(os, 'close', close_then_reuse):
                        with self.assertRaises(reader.Refusal): owner.close(fd)
                        with self.assertRaises(reader.Refusal): owner.close(fd)
                    self.assertTrue(closed_returned)
                    self.assertEqual(effects, [('fstat', fd), ('close', fd)])
                    self.assertTrue(owner.uncertain)
                    self.assertIn(fd, owner.fds)
                    self.assertEqual(os.pread(replacement, 64, 0), b'NEW OWNED EPOCH')
                    print('SDK close ACK negative:', profile, 'new epoch preserved, old retry syscalls=0')
                finally:
                    if replacement is not None:
                        native_close(replacement)  # Independently owned NEW open only.
                    if fd is not None and not retire_attempted:
                        native_close(fd)
                    print('PRESERVED SDK close ACK fixture', str(root))


if __name__ == '__main__':
    unittest.main()

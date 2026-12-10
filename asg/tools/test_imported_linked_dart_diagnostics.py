# SPDX-License-Identifier: MPL-2.0
# Copyright 2026 Arpit Sinha
"""Bounded supplied-data, SDK acquisition and fixed transport fixtures.

Mac-only identity observations are separate from analyzer execution admission.
"""
import hashlib
import io
import time
import json
import os
from pathlib import Path
import shutil
import stat
import subprocess
import sys
import unittest
from unittest.mock import patch

from imported_linked_dart_diagnostics import fence_readsets
import imported_linked_dart_diagnostics as diagnostics
import imported_linked_commit_edit_comparison as comparison
import imported_linked_commit_copy_recheck as reader
import test_imported_linked_commit_edit_comparison as owned_comparison_fixture


class CompositeFenceTests(unittest.TestCase):
    def fixture(self):
        class Readset:
            def __init__(self):
                self.current = {'catalog': 0, 'entries': 0, 'root': 0}
                self.original = dict(self.current)
                self.hooks = {}

            def verify(self, phase):
                if phase in self.hooks:
                    self.hooks[phase]()
                if self.current[phase] != self.original[phase]:
                    raise ValueError('input_changed')

            def verify_catalogs(self):
                self.verify('catalog')

            def verify_entries(self):
                self.verify('entries')

            def verify_root_metadata(self):
                self.verify('root')

        return tuple(Readset() for _ in range(3))

    def run_fence(self, readsets, **kwargs):
        with patch.object(os, 'open', side_effect=AssertionError('No file acquisition')), \
             patch.object(subprocess, 'Popen', side_effect=AssertionError('No child')):
            fence_readsets(readsets, check=kwargs.get('check', lambda: None),
                           verify_endpoints=kwargs.get('verify_endpoints', lambda: None))

    def test_unchanged_three_or_four_readsets_pass_without_io(self):
        readsets = self.fixture()
        self.run_fence(readsets)
        self.run_fence(readsets + self.fixture()[:1])

    def test_sdk_catalog_mutation_of_already_cataloged_copy_entry_refuses(self):
        original, proposed, sdk = self.fixture()
        sdk.hooks['catalog'] = lambda: original.current.update(entries=1)
        with self.assertRaisesRegex(ValueError, 'input_changed'):
            self.run_fence((original, proposed, sdk))

    def test_sdk_entry_mutation_of_empty_copy_root_refuses(self):
        original, proposed, sdk = self.fixture()
        sdk.hooks['entries'] = lambda: original.current.update(root=1)
        with self.assertRaisesRegex(ValueError, 'input_changed'):
            self.run_fence((original, proposed, sdk))

    def test_late_endpoint_change_is_checked_after_all_roots(self):
        readsets = self.fixture()
        runtime = {'generation': 0}
        readsets[-1].hooks['root'] = lambda: runtime.update(generation=1)
        def endpoints():
            if runtime['generation'] != 0:
                raise ValueError('input_changed')
        with self.assertRaisesRegex(ValueError, 'input_changed'):
            self.run_fence(readsets, verify_endpoints=endpoints)

    def test_cancellation_before_any_readset_does_not_validate_endpoints(self):
        def stopped():
            raise ValueError('stopped')
        with self.assertRaisesRegex(ValueError, 'stopped'):
            self.run_fence(self.fixture(), check=stopped,
                           verify_endpoints=lambda: self.fail('No endpoint work after Stop'))

    def test_internal_participant_bounds_refuse_before_callbacks(self):
        for readsets in ((), self.fixture()[:2], self.fixture() + self.fixture(), list(self.fixture())):
            with self.subTest(count=len(readsets)):
                with self.assertRaisesRegex(ValueError, 'Invalid internal'):
                    self.run_fence(readsets, check=lambda: self.fail('No work on invalid participants'))


class BudgetTests(unittest.TestCase):
    def test_exact_shared_budgets_refuse_overflow_without_reset(self):
        budget = diagnostics.AcquisitionBudget(reader.Refusal)
        for method, constant in ((budget.metadata, 'METADATA_BYTES'), (budget.read, 'SDK_READ_BYTES')):
            with patch.object(diagnostics, constant, 4):
                method(3); method(1)
                with self.assertRaises(reader.Refusal) as failure: method(1)
                self.assertEqual(failure.exception.reason, 'output_limit')
        self.assertEqual((budget.metadata_bytes, budget.read_bytes), (4, 4))

    def test_unsupported_host_does_not_inventory_or_acquire(self):
        cls = diagnostics.acquisition_owner_class(comparison, reader)
        with patch.object(diagnostics.sys, 'platform', 'linux'), patch.object(diagnostics, '_runtime_descriptors', side_effect=AssertionError('No host IO')):
            with self.assertRaises(reader.Refusal) as failure: cls({}, object())
        self.assertEqual(failure.exception.reason, 'unsupported_host')


@unittest.skipUnless(sys.platform == 'darwin', 'Owned Mac descriptor/path identity fixtures')
class SdkAcquisitionTests(unittest.TestCase):
    def setUp(self):
        self.fixture = owned_comparison_fixture.ComparisonTests()
        self.fixture.setUp()
        self.addCleanup(self.fixture.doCleanups)
        self.sdk = self.make_sdk('sdk')
        self.expected_uncertain = set()
        trap = patch.object(subprocess, 'Popen', side_effect=AssertionError('No child execution'))
        trap.start(); self.addCleanup(trap.stop)

    def make_sdk(self, name):
        sdk = self.fixture.f.base / name
        (sdk / 'bin/snapshots').mkdir(parents=True)
        (sdk / 'lib').mkdir()
        (sdk / 'bin/dartaotruntime').write_bytes(b'owned synthetic runtime')
        (sdk / 'bin/dartaotruntime').chmod(0o700)
        (sdk / 'bin/snapshots/analysis_server_aot.dart.snapshot').write_bytes(b'owned snapshot')
        (sdk / 'version').write_bytes(b'3.10.0\n')
        (sdk / 'lib/core.dart').write_bytes(b'library core;\n')
        return sdk

    def owner(self):
        data = self.fixture.data()
        data = comparison.request(comparison.canonical(data), reader)
        owner = diagnostics.acquisition_owner_class(comparison, reader)(data, self.fixture.c)
        def cleanup():
            try:
                owner.finish_cleanup()
            except reader.Refusal as error:
                if id(owner) not in self.expected_uncertain:
                    raise
                self.assertEqual(error.reason, 'cleanup_uncertain')
                self.assertFalse(owner.fds); self.assertFalse(owner.scans)
        self.addCleanup(cleanup)
        owner.acquire_copies_readonly()
        return owner

    def acquire(self, owner, root=None):
        with patch.object(subprocess, 'Popen', side_effect=AssertionError('No child')):
            sdk = diagnostics.SdkAcquisition(owner, str(root or self.sdk))
            sample = sdk.acquire_readonly()
            owner.fence(sdk)
            return sdk, sample

    def test_matching_pair_and_sdk_share_live_ownership_without_writes(self):
        original_open = os.open
        def readonly(name, flags, *args, **kwargs):
            self.assertFalse(flags & (os.O_WRONLY | os.O_RDWR | os.O_CREAT | os.O_TRUNC | os.O_APPEND))
            return original_open(name, flags, *args, **kwargs)
        before = {p: p.read_bytes() for p in self.fixture.f.base.rglob('*') if p.is_file()}
        with patch.object(os, 'open', readonly), patch.object(subprocess, 'Popen', side_effect=AssertionError('No child')):
            owner = self.owner(); sdk, sample = self.acquire(owner)
            self.assertEqual(sample['runtime_sha256'], hashlib.sha256((self.sdk / 'bin/dartaotruntime').read_bytes()).hexdigest())
            self.assertEqual((sample['library_files'], sample['library_bytes']), (1, 14))
            self.assertTrue(owner.fds); self.assertGreater(owner.peak, diagnostics.BASELINE_FDS)
            self.assertLessEqual(owner.peak, 128)
            sample['runtime_sha256'] = 'f' * 64
            self.assertNotEqual(sdk._sample['runtime_sha256'], sample['runtime_sha256'])
            owner.finish_cleanup(); self.assertFalse(owner.fds); self.assertFalse(owner.scans)
        self.assertEqual(before, {p: p.read_bytes() for p in before})

    def test_changed_copy_refuses_before_sdk_root_acquisition(self):
        owner = self.owner()
        (self.fixture.copy / 'data.bin').write_bytes(b'changed')
        with patch.object(owner, 'pin', side_effect=AssertionError('No SDK root IO')):
            with self.assertRaises(reader.Refusal) as failure: diagnostics.SdkAcquisition(owner, str(self.sdk))
        self.assertEqual(failure.exception.reason, 'input_changed')

    def test_late_early_sdk_file_change_is_not_a_recaptured_baseline(self):
        owner = self.owner(); sdk = diagnostics.SdkAcquisition(owner, str(self.sdk))
        original_read = os.read; changed = False
        def read(fd, count):
            nonlocal changed
            value = original_read(fd, count)
            if value == b'3.10.0\n' and not changed:
                (self.sdk / 'bin/dartaotruntime').write_bytes(b'changed runtime'); changed = True
            return value
        with patch.object(os, 'read', read): sample = sdk.acquire_readonly()
        self.assertTrue(changed)
        self.assertNotEqual(sample['runtime_sha256'], hashlib.sha256((self.sdk / 'bin/dartaotruntime').read_bytes()).hexdigest())
        with self.assertRaises(reader.Refusal) as failure: owner.fence(sdk)
        self.assertEqual(failure.exception.reason, 'input_changed')

    def test_sdk_catalog_can_never_hide_later_copy_entry_mutation(self):
        owner = self.owner(); sdk, _ = self.acquire(owner)
        original = sdk.verify_catalogs
        def changed():
            original()
            (self.fixture.f.copy / 'data.bin').write_bytes(b'changed')
        with patch.object(sdk, 'verify_catalogs', changed):
            with self.assertRaises(reader.Refusal) as failure: owner.fence(sdk)
        self.assertEqual(failure.exception.reason, 'input_changed')

    def test_sdk_entry_can_never_hide_empty_copy_root_metadata_change(self):
        (self.fixture.f.copy / 'empty').mkdir(exist_ok=True); (self.fixture.copy / 'empty').mkdir(exist_ok=True)
        owner = self.owner(); sdk, _ = self.acquire(owner)
        original = sdk.verify_entries
        def changed():
            original(); (self.fixture.f.copy / 'empty/late').mkdir()
        with patch.object(sdk, 'verify_entries', changed):
            with self.assertRaises(reader.Refusal) as failure: owner.fence(sdk)
        self.assertEqual(failure.exception.reason, 'input_changed')

    def test_headroom_excess_refuses_before_copy_io(self):
        data = self.fixture.data(); cls = diagnostics.acquisition_owner_class(comparison, reader)
        with patch.object(diagnostics, '_runtime_descriptors', return_value=17), patch.object(os, 'open', side_effect=AssertionError('No root IO')):
            with self.assertRaises(reader.Refusal) as failure: cls(data, self.fixture.c)
        self.assertEqual(failure.exception.reason, 'descriptor_limit')

    def test_sdk_alias_hardlink_and_protected_root_separation_refuse(self):
        owner = self.owner(); alias = self.fixture.f.base / 'alias'; alias.symlink_to(self.sdk, target_is_directory=True)
        with self.assertRaises((reader.Refusal, OSError)): diagnostics.SdkAcquisition(owner, str(alias))
        for path in (owner.intent['root'], owner.intent['metadata_root'], owner.intent['common_root'], owner.intent['original_copy'], owner.intent['proposed_copy'], owner.intent['python']):
            with self.subTest(path=path):
                with self.assertRaises(reader.Refusal): diagnostics.SdkAcquisition(owner, path)
        alias.unlink(); peer = self.fixture.f.base / 'runtime-peer'; os.link(self.sdk / 'bin/dartaotruntime', peer)
        sdk = diagnostics.SdkAcquisition(owner, str(self.sdk))
        with self.assertRaises(reader.Refusal) as failure: sdk.acquire_readonly()
        self.assertEqual(failure.exception.reason, 'invalid_output')

    def test_sdk_and_copies_use_one_exact_descriptor_limit(self):
        owner = self.owner(); sdk, _ = self.acquire(owner); held = []
        try:
            while diagnostics.BASELINE_FDS + len(owner.fds) + len(owner.scans) < 128:
                held.append(owner.open(self.sdk / 'version', os.O_RDONLY | os.O_NOFOLLOW))
            self.assertEqual(owner.peak, 128)
            original = os.open; count = 0
            def opening(*args, **kwargs):
                nonlocal count
                count += 1; return original(*args, **kwargs)
            with patch.object(os, 'open', opening):
                with self.assertRaises(reader.Refusal) as failure: owner.open(self.sdk / 'version', os.O_RDONLY)
            self.assertEqual(failure.exception.reason, 'descriptor_limit'); self.assertEqual(count, 0)
        finally:
            for fd in held: owner.close(fd)
        owner.fence(sdk)


    def test_natural_2048_library_files_and_first_excess_refuse(self):
        (self.sdk / 'lib/core.dart').unlink()
        for index in range(2048): (self.sdk / f'lib/f{index:04}.dart').write_bytes(b'')
        with patch.object(reader.time, 'monotonic', return_value=0):
            owner = self.owner(); _, sample = self.acquire(owner)
            self.assertEqual((sample['library_files'], sample['library_bytes']), (2048, 0))
            owner.finish_cleanup()
            (self.sdk / 'lib/overflow.dart').write_bytes(b'')
            owner = self.owner(); sdk = diagnostics.SdkAcquisition(owner, str(self.sdk))
            with self.assertRaises(reader.Refusal) as failure: sdk.acquire_readonly()
            self.assertEqual(failure.exception.reason, 'output_limit')

    def test_natural_4096_aggregate_catalog_entries_and_first_excess(self):
        # Six entries belong to root/bin/snapshot catalogs, not lib traversal.
        for index in range(4089): (self.sdk / f'lib/d{index:04}').mkdir()
        with patch.object(reader.time, 'monotonic', return_value=0):
            owner = self.owner(); sdk, _ = self.acquire(owner)
            self.assertEqual(sdk._catalog_entries, 4096); owner.finish_cleanup()
            (self.sdk / 'lib/overflow').mkdir()
            owner = self.owner(); sdk = diagnostics.SdkAcquisition(owner, str(self.sdk))
            with self.assertRaises(reader.Refusal) as failure: sdk.acquire_readonly()
            self.assertEqual(failure.exception.reason, 'output_limit')

    def test_independent_scanner_stops_at_first_aggregate_overflow_and_closes(self):
        owner = self.owner(); sdk = diagnostics.SdkAcquisition(owner, str(self.sdk))
        original = os.scandir; identity = (self.sdk / 'lib').stat(); state = {'yielded': 0, 'closed': False}
        class Scan:
            def __iter__(self): return self
            def __next__(self):
                state['yielded'] += 1
                if state['yielded'] > 4091: raise AssertionError('Consumed beyond first aggregate overflow')
                return type('Entry', (), {'name': f'entry-{state["yielded"]:05}'})()
            def close(self): state['closed'] = True
        scan = Scan()
        def scanning(fd):
            if isinstance(fd, int):
                info = os.fstat(fd)
                if (info.st_dev, info.st_ino) == (identity.st_dev, identity.st_ino): return scan
            return original(fd)
        with patch.object(os, 'scandir', scanning), patch.object(reader.time, 'monotonic', return_value=0):
            with self.assertRaises(reader.Refusal) as failure: sdk.acquire_readonly()
        self.assertEqual(failure.exception.reason, 'output_limit')
        self.assertEqual(state, {'yielded': 4091, 'closed': True}); self.assertFalse(owner.scans)

    def test_natural_file_and_library_bytes_are_streamed_and_bounded(self):
        (self.sdk / 'lib/core.dart').unlink()
        files = [self.sdk / f'lib/f{index}.dart' for index in range(4)]
        for file in files:
            with file.open('wb') as stream: stream.truncate(32 * 1024 * 1024)
        with patch.object(reader.time, 'monotonic', return_value=0):
            owner = self.owner(); _, sample = self.acquire(owner)
            self.assertEqual(sample['library_bytes'], 128 * 1024 * 1024)
            self.assertGreater(owner.sdk_budget.read_bytes, sample['library_bytes'])
            owner.finish_cleanup()
            with files[0].open('r+b') as stream: stream.truncate(32 * 1024 * 1024 + 1)
            owner = self.owner(); sdk = diagnostics.SdkAcquisition(owner, str(self.sdk))
            with self.assertRaises(reader.Refusal) as failure: sdk.acquire_readonly()
            self.assertEqual(failure.exception.reason, 'invalid_output'); owner.finish_cleanup()
            with files[0].open('r+b') as stream: stream.truncate(32 * 1024 * 1024)
            (self.sdk / 'lib/overflow.dart').write_bytes(b'x')
            owner = self.owner(); sdk = diagnostics.SdkAcquisition(owner, str(self.sdk))
            with self.assertRaises(reader.Refusal) as failure: sdk.acquire_readonly()
            self.assertEqual(failure.exception.reason, 'output_limit')

    def test_sdk_empty_root_inclusive_levels16_and17(self):
        directory = self.sdk / 'lib'
        for index in range(15): directory = directory / f'd{index}'; directory.mkdir()
        owner = self.owner(); self.acquire(owner); owner.finish_cleanup()
        (directory / 'overflow').mkdir()
        owner = self.owner(); sdk = diagnostics.SdkAcquisition(owner, str(self.sdk))
        with self.assertRaises(reader.Refusal) as failure: sdk.acquire_readonly()
        self.assertEqual(failure.exception.reason, 'invalid_output')

    def test_second_sdk_does_not_reset_shared_read_or_metadata_counters(self):
        second = self.make_sdk('sdk-two'); owner = self.owner(); sdk, _ = self.acquire(owner)
        spent = owner.sdk_budget.read_bytes; metadata = owner.sdk_budget.metadata_bytes
        other = diagnostics.SdkAcquisition(owner, str(second)); self.assertIs(other.budget, sdk.budget)
        self.assertGreater(other.budget.metadata_bytes, metadata)
        with patch.object(diagnostics, 'SDK_READ_BYTES', spent), patch.object(os, 'read', side_effect=AssertionError('No read beyond shared budget')):
            with self.assertRaises(reader.Refusal) as failure: other.acquire_readonly()
        self.assertEqual(failure.exception.reason, 'output_limit'); self.assertEqual(other.budget.read_bytes, spent)

    def test_original_sdk_literal_root_and_empty_directory_metadata_are_retained(self):
        (self.sdk / 'lib/empty').mkdir(); owner = self.owner(); sdk, _ = self.acquire(owner)
        (self.sdk / 'lib/empty/late').mkdir()
        with self.assertRaises(reader.Refusal) as failure: owner.fence(sdk)
        self.assertEqual(failure.exception.reason, 'input_changed'); owner.finish_cleanup()
        owner = self.owner(); sdk, _ = self.acquire(owner); moved = self.sdk.with_name('sdk-moved')
        self.sdk.rename(moved); self.sdk.mkdir()
        with self.assertRaises(reader.Refusal) as failure: owner.fence(sdk)
        self.assertEqual(failure.exception.reason, 'input_changed')

    def test_deadline_and_stop_refuse_before_further_sdk_io(self):
        owner = self.owner(); sdk = diagnostics.SdkAcquisition(owner, str(self.sdk))
        owner.deadline = -1
        with patch.object(os, 'open', side_effect=AssertionError('No expired IO')):
            with self.assertRaises(reader.Refusal) as failure: sdk.acquire_readonly()
        self.assertEqual(failure.exception.reason, 'deadline'); owner.finish_cleanup()
        owner = self.owner(); sdk = diagnostics.SdkAcquisition(owner, str(self.sdk)); self.fixture.c._stop_requested = True
        self.addCleanup(setattr, self.fixture.c, '_stop_requested', False)
        with patch.object(os, 'open', side_effect=AssertionError('No stopped IO')):
            with self.assertRaises(reader.Refusal) as failure: sdk.acquire_readonly()
        self.assertEqual(failure.exception.reason, 'stopped')

    def test_post_open_identity_failure_attempts_all_cleanup_and_dominates_stop(self):
        owner = self.owner(); sdk = diagnostics.SdkAcquisition(owner, str(self.sdk)); original_open, original_stat = os.open, os.fstat
        fault_fd = None; failed = False
        def opening(name, *args, **kwargs):
            nonlocal fault_fd
            fd = original_open(name, *args, **kwargs)
            if name == b'dartaotruntime': fault_fd = fd
            return fd
        def fstat(fd):
            nonlocal failed
            if fd == fault_fd and not failed:
                failed = True; raise OSError('Owned post-open fault')
            return original_stat(fd)
        self.expected_uncertain.add(id(owner))
        with patch.object(os, 'open', opening), patch.object(os, 'fstat', fstat):
            with self.assertRaises(reader.Refusal) as failure: sdk.acquire_readonly()
        self.assertTrue(failed); self.assertEqual(failure.exception.reason, 'cleanup_uncertain')
        self.fixture.c._stop_requested = True; self.addCleanup(setattr, self.fixture.c, '_stop_requested', False)
        for action in (owner.check, sdk.acquire_readonly, lambda: owner.fence(object()), owner.acquire_copies_readonly):
            with self.assertRaises(reader.Refusal) as failure: action()
            self.assertEqual(failure.exception.reason, 'cleanup_uncertain')
        with self.assertRaises(reader.Refusal): owner.finish_cleanup()
        self.assertFalse(owner.fds); self.assertFalse(owner.scans)

    def test_scanner_iteration_and_close_faults_preserve_ownership(self):
        for reason in ('iteration', 'close'):
            with self.subTest(reason=reason):
                owner = self.owner(); sdk = diagnostics.SdkAcquisition(owner, str(self.sdk)); original = os.scandir
                state = {'fault': True}; identity = (self.sdk / 'lib').stat()
                class Scan:
                    def __init__(self, fd): self.scan = original(fd)
                    def __iter__(self): return self
                    def __next__(self):
                        if reason == 'iteration' and state['fault']: raise OSError('Owned iteration fault')
                        return next(self.scan)
                    def close(self):
                        if reason == 'close' and state['fault']: raise OSError('Owned close fault')
                        self.scan.close()
                def scanning(fd):
                    if isinstance(fd, int):
                        info = os.fstat(fd)
                        if (info.st_dev, info.st_ino) == (identity.st_dev, identity.st_ino): return Scan(fd)
                    return original(fd)
                with patch.object(os, 'scandir', scanning):
                    with self.assertRaises((OSError, reader.Refusal)): sdk.acquire_readonly()
                self.assertIsNone(sdk._sample)
                if reason == 'close':
                    self.assertTrue(owner.scans); self.assertTrue(owner.uncertain); self.expected_uncertain.add(id(owner))
                state['fault'] = False
                if reason == 'close':
                    with self.assertRaises(reader.Refusal): owner.finish_cleanup()
                else: owner.finish_cleanup()
                self.assertFalse(owner.fds); self.assertFalse(owner.scans)


    def test_independent_actual_fd_peak_and_scanners_fit_shared_charged_peak(self):
        original_open, original_dup, original_scan = os.open, os.dup, os.scandir
        count = lambda: len(os.listdir('/dev/fd')) - 1
        state = {'peak': count(), 'scans': 0, 'closed': 0}
        def sample(): state['peak'] = max(state['peak'], count())
        def opening(*args, **kwargs):
            fd = original_open(*args, **kwargs); sample(); return fd
        def dup(fd):
            result = original_dup(fd); sample(); return result
        class Scan:
            def __init__(self, value):
                self.scan = original_scan(value); self.closed = False
                state['scans'] += 1; sample()
            def __enter__(self): return self
            def __exit__(self, *_): self.close()
            def __iter__(self): return self
            def __next__(self): return next(self.scan)
            def close(self):
                self.scan.close()
                if not self.closed: self.closed = True; state['closed'] += 1
        before = count()
        with patch.object(os, 'open', opening), patch.object(os, 'dup', dup), patch.object(os, 'scandir', Scan):
            owner = self.owner(); sdk, _ = self.acquire(owner)
            held = []; library = sdk._open(b'lib', True)
            try:
                while diagnostics.BASELINE_FDS + len(owner.fds) + len(owner.scans) < 127:
                    held.append(owner.open(self.sdk / 'version', os.O_RDONLY | os.O_NOFOLLOW))
                sdk._catalog(library, b'lib', False)  # Scanner consumes the final charged slot.
                held.append(owner.open(self.sdk / 'version', os.O_RDONLY | os.O_NOFOLLOW))
                with patch.object(os, 'scandir', side_effect=AssertionError('No over-cap scanner')):
                    with self.assertRaises(reader.Refusal) as failure: sdk._catalog(library, b'lib', False)
                self.assertEqual(failure.exception.reason, 'descriptor_limit')
                self.assertEqual(owner.peak, 128)
            finally:
                for fd in held: owner.close(fd)
                owner.close(library)
            self.assertLessEqual(state['peak'], owner.peak)
            self.assertLessEqual(owner.peak, 128)
            charged = owner.peak; owner.finish_cleanup()
        self.assertEqual(count(), before); self.assertEqual(state['scans'], state['closed'])
        self.fd_evidence = {'actual_peak': state['peak'], 'charged_peak': charged,
                            'scanners_opened': state['scans'], 'scanners_closed': state['closed'],
                            'descriptors_before': before, 'descriptors_after': count()}

    def test_copy_catalog_phase_mutating_sdk_and_late_sdk_directory_metadata_refuse(self):
        (self.sdk / 'lib/empty').mkdir()
        owner = self.owner(); sdk, _ = self.acquire(owner)
        original = owner._copy_fences[-1].verify_catalogs
        def changed():
            original(); (self.sdk / 'bin/dartaotruntime').write_bytes(b'late change')
        with patch.object(owner._copy_fences[-1], 'verify_catalogs', changed):
            with self.assertRaises(reader.Refusal) as failure: owner.fence(sdk)
        self.assertEqual(failure.exception.reason, 'input_changed'); owner.finish_cleanup()
        owner = self.owner(); sdk, _ = self.acquire(owner)
        original = owner._copy_fences[-1].verify_root_metadata
        def late():
            original(); (self.sdk / 'bin/snapshots/new-empty').mkdir()
        with patch.object(owner._copy_fences[-1], 'verify_root_metadata', late):
            with self.assertRaises(reader.Refusal) as failure: owner.fence(sdk)
        self.assertEqual(failure.exception.reason, 'input_changed')


    def test_owner_revalidates_comparison_and_rejects_foreign_sdk_context(self):
        data = self.fixture.data(); cls = diagnostics.acquisition_owner_class(comparison, reader)
        for invalid in ({**data, 'version': True}, {**data, 'extra': 1}):
            with patch.object(diagnostics, '_runtime_descriptors', side_effect=AssertionError('No invalid-input IO')):
                with self.assertRaises(reader.Refusal) as failure: cls(invalid, self.fixture.c)
            self.assertEqual(failure.exception.reason, 'invalid_output')
        owner = self.owner(); sdk, _ = self.acquire(owner); owner.finish_cleanup()
        other = self.owner()
        with patch.object(other, 'verify_endpoints', side_effect=AssertionError('No foreign endpoint IO')):
            with self.assertRaises(reader.Refusal) as failure: other.fence(sdk)
        self.assertEqual(failure.exception.reason, 'invalid_output')
        with self.assertRaises(reader.Refusal) as failure: other.fence(object())
        self.assertEqual(failure.exception.reason, 'invalid_output')


    def test_library_manifest_preserves_sorted_empty_directory_and_zero_file(self):
        (self.sdk / 'lib/empty').mkdir(); (self.sdk / 'lib/zero.dart').write_bytes(b'')
        body = (self.sdk / 'lib/core.dart').read_bytes()
        expected = hashlib.sha256(b'ASG Dart SDK libraries v1\0'
                                  + b'Fcore.dart\0' + hashlib.sha256(body).digest()
                                  + b'Dempty\0'
                                  + b'Fzero.dart\0' + hashlib.sha256(b'').digest()).hexdigest()
        owner = self.owner(); _, sample = self.acquire(owner)
        self.assertEqual(sample['library_manifest_sha256'], expected)
        self.assertEqual((sample['library_files'], sample['library_bytes']), (2, len(body)))


    def test_copy_baselines_are_frozen_even_if_source_record_is_accidentally_recaptured(self):
        owner = self.owner(); sdk, _ = self.acquire(owner)
        file = self.fixture.f.copy / 'data.bin'; file.write_bytes(b'changed')
        # Simulate the forbidden replacement of a live observer's current record.
        owner.groups[0]['sets'][0][0][b'data.bin'] = reader.signature(file.stat())
        original_sdk_entries = dict(sdk._entries)
        with self.assertRaises(reader.Refusal) as failure: owner.fence(sdk)
        self.assertEqual(failure.exception.reason, 'input_changed')
        self.assertEqual(sdk._entries, original_sdk_entries)


    def test_confirmed_cleanup_closes_scope_before_any_future_sdk_io(self):
        owner = self.owner(); sdk, _ = self.acquire(owner); owner.finish_cleanup()
        with patch.object(os, 'open', side_effect=AssertionError('No closed-scope IO')):
            for action in (lambda: owner.fence(sdk), sdk.acquire_readonly,
                           lambda: owner.open(self.sdk / 'version', os.O_RDONLY),
                           lambda: diagnostics.SdkAcquisition(owner, str(self.sdk))):
                with self.assertRaises(reader.Refusal) as failure: action()
                self.assertEqual(failure.exception.reason, 'invalid_output')


    def sdk_wire(self):
        return dict(version=1, scope='imported-linked-dart-sdk-review-request',
                    diagnostics_profile=diagnostics.PROFILE,
                    comparison_request=comparison.canonical(self.fixture.data()),
                    comparison_receipt_sha256='c' * 64, sdk_root=str(self.sdk),
                    review_id='e' * 32, source_verified=False,
                    mutation_authorized=False, execution_authorized=False)

    def test_sdk_review_receipt_is_bound_bounded_and_emitted_after_cleanup(self):
        data = self.sdk_wire(); raw = reader.canonical(data); closed = []
        cls = diagnostics.acquisition_owner_class(comparison, reader)
        base_cleanup = cls.finish_cleanup
        def cleanup(owner):
            base_cleanup(owner); closed.append((not owner.fds, not owner.scans, owner._closed))
        with patch.object(cls, 'finish_cleanup', cleanup), patch.object(diagnostics, 'acquisition_owner_class', return_value=cls):
            value = diagnostics.review_sdk(raw, self.fixture.c, comparison, reader)
        self.assertEqual(closed, [(True, True, True)])
        self.assertEqual(value['status'], 'reviewed'); self.assertIsNone(value['reason'])
        self.assertEqual(value['request_sha256'], hashlib.sha256(raw.encode()).hexdigest())
        self.assertEqual(value['review_id'], data['review_id'])
        self.assertEqual(value['comparison_receipt_sha256'], data['comparison_receipt_sha256'])
        self.assertEqual(json.loads(value['sdk_identity'])['root'], str(self.sdk))
        self.assertLessEqual(value['descriptor_peak'], 128)
        self.assertLessEqual(len(reader.canonical(value).encode()), 32768)
        self.assertFalse(value['source_verified']); self.assertFalse(value['project_verified'])
        self.assertFalse(value['mutation_authorized']); self.assertFalse(value['execution_authorized'])

    def test_sdk_review_protocol_refusal_clears_facts_and_late_stop_cannot_hide_cleanup(self):
        data = self.sdk_wire(); raw = reader.canonical(data)
        for cleanup_uncertain in (False, True):
            with self.subTest(cleanup_uncertain=cleanup_uncertain):
                cls = diagnostics.acquisition_owner_class(comparison, reader); base_cleanup = cls.finish_cleanup
                def cleanup(owner):
                    base_cleanup(owner); self.fixture.c._stop_requested = True
                    if cleanup_uncertain: raise reader.Refusal('cleanup_uncertain')
                try:
                    with patch.object(cls, 'finish_cleanup', cleanup), patch.object(diagnostics, 'acquisition_owner_class', return_value=cls):
                        value = diagnostics.review_sdk(raw, self.fixture.c, comparison, reader)
                finally: self.fixture.c._stop_requested = False
                self.assertEqual(value['status'], 'refused')
                self.assertEqual(value['reason'], 'cleanup_uncertain' if cleanup_uncertain else 'stopped')
                for key in ('sdk_identity', 'descriptor_peak', 'read_bytes', 'metadata_bytes'): self.assertIsNone(value[key])

    def test_final_sdk_serialization_revokes_late_stop_and_deadline(self):
        raw = reader.canonical(self.sdk_wire())
        for late in ('stopped', 'deadline'):
            with self.subTest(late=late):
                cls = diagnostics.acquisition_owner_class(comparison, reader)
                original_cleanup = cls.finish_cleanup
                original_canonical = reader.canonical
                owners = []; calls = [0]; expired = [False]; now = time.monotonic()
                def cleanup(owner):
                    original_cleanup(owner); owners.append(owner)
                def encode(value):
                    result = original_canonical(value)
                    if isinstance(value, dict) and value.get('scope') == 'imported-linked-dart-sdk-review' and value.get('status') == 'reviewed':
                        calls[0] += 1
                        self.assertTrue(owners and owners[-1]._closed)
                        if calls[0] == 1:
                            if late == 'stopped': self.fixture.c._stop_requested = True
                            else: expired[0] = True
                    return result
                try:
                    with patch.object(cls, 'finish_cleanup', cleanup), patch.object(diagnostics, 'acquisition_owner_class', return_value=cls), patch.object(reader, 'canonical', encode), patch.object(time, 'monotonic', side_effect=lambda: now + (1000 if expired[0] else 0)):
                        value = diagnostics.review_sdk(raw, self.fixture.c, comparison, reader)
                finally: self.fixture.c._stop_requested = False
                self.assertGreaterEqual(calls[0], 1)
                self.assertEqual((value['status'], value['reason']), ('refused', late))
                for key in ('sdk_identity', 'descriptor_peak', 'read_bytes', 'metadata_bytes'): self.assertIsNone(value[key])

    def test_final_utf8_size_work_is_inside_the_signal_fence(self):
        raw = reader.canonical(self.sdk_wire())
        value = diagnostics.review_sdk(raw, self.fixture.c, comparison, reader)
        data, compared = diagnostics.sdk_review_request(raw, comparison, reader)
        canonical = reader.canonical
        candidate = self.fixture.c
        class LatePayload(str):
            def encode(self, *args, **kwargs):
                result = super().encode(*args, **kwargs)
                candidate._stop_requested = True
                return result
        def encode(item):
            result = canonical(item)
            return LatePayload(result) if item.get('status') == 'reviewed' else result
        try:
            with patch.object(reader, 'canonical', encode):
                result, payload = diagnostics._final_sdk_review(value, data, compared, value['request_sha256'], reader, candidate, time.monotonic() + 30)
        finally: candidate._stop_requested = False
        self.assertEqual((result['status'], result['reason']), ('refused', 'stopped'))
        self.assertEqual(json.loads(payload), result)
        self.assertIsNone(result['sdk_identity'])

    def test_cli_final_serialization_revokes_late_signals_and_preserves_cleanup(self):
        raw = reader.canonical(self.sdk_wire())
        baseline = diagnostics.review_sdk(raw, self.fixture.c, comparison, reader)
        self.assertEqual(baseline['status'], 'reviewed')
        payload = self.fixture.f.base / 'serialization-request.json'; payload.write_text(raw)
        for late in ('stopped', 'deadline', 'cleanup_uncertain'):
            with self.subTest(late=late):
                value = dict(baseline); clock = [10.0]
                if late == 'cleanup_uncertain':
                    data, compared = diagnostics.sdk_review_request(raw, comparison, reader)
                    value = diagnostics.sdk_review_response(data, compared, baseline['request_sha256'], reader, reason=late)
                canonical = reader.canonical
                def encode(item):
                    result = canonical(item)
                    if isinstance(item, dict) and item.get('scope') == 'imported-linked-dart-sdk-review':
                        if late == 'deadline': clock[0] = 1000.0
                        else: self.fixture.c._stop_requested = True
                    return result
                output, errors = io.StringIO(), io.StringIO()
                modules = {'imported_linked_commit_edit_comparison': comparison, 'imported_linked_commit_copy_recheck': reader, 'prepare_self_candidate': self.fixture.c}
                try:
                    with patch.object(diagnostics, '_bundled', side_effect=lambda name: modules[name]), patch.object(diagnostics, 'review_sdk', return_value=value), patch.object(reader, 'canonical', encode), patch.object(time, 'monotonic', side_effect=lambda: clock[0]), patch('signal.signal'), patch.object(sys, 'stdout', output), patch.object(sys, 'stderr', errors):
                        code = diagnostics.main([str(payload)])
                finally: self.fixture.c._stop_requested = False
                observed = json.loads(output.getvalue())
                self.assertEqual(code, 2); self.assertEqual(errors.getvalue(), '')
                self.assertEqual((observed['status'], observed['reason']), ('refused', late))
                for key in ('sdk_identity', 'descriptor_peak', 'read_bytes', 'metadata_bytes'): self.assertIsNone(observed[key])

    def test_sdk_review_revalidates_sdk_identity_before_returning_labels(self):
        raw = reader.canonical(self.sdk_wire()); original = diagnostics.SdkAcquisition.acquire_readonly
        def changed(sdk):
            value = original(sdk); value['root'] = str(self.sdk) + '-foreign'; return value
        with patch.object(diagnostics.SdkAcquisition, 'acquire_readonly', changed):
            value = diagnostics.review_sdk(raw, self.fixture.c, comparison, reader)
        self.assertEqual(value['status'], 'refused'); self.assertEqual(value['reason'], 'invalid_output')
        self.assertIsNone(value['sdk_identity']); self.assertIsNone(value['descriptor_peak'])

    def test_sdk_review_requests_reject_framing_unknown_types_and_overlap_before_io(self):
        data = self.sdk_wire(); raw = reader.canonical(data)
        self.assertEqual(diagnostics.sdk_review_request(raw, comparison, reader)[0], data)
        variants = [reader.canonical({**data, **change}) for change in
                    ({'version': True}, {'extra': 1}, {'execution_authorized': True},
                     {'review_id': '0' * 32}, {'comparison_receipt_sha256': 'bad'},
                     {'diagnostics_profile': 'legacy'}, {'sdk_root': self.fixture.data()['metadata_root']})]
        variants += [raw + '\n', raw.replace('{', '{"version":1,', 1),
                     reader.canonical(dict(reversed(list(data.items())))), ' ' * 65537]
        with patch.object(os, 'open', side_effect=AssertionError('No malformed-request IO')):
            for invalid in variants:
                with self.subTest(length=len(invalid)):
                    with self.assertRaises((ValueError, TypeError)): diagnostics.sdk_review_request(invalid, comparison, reader)

    def test_sdk_review_unsupported_host_retains_bounded_full_refusal_without_io(self):
        raw = reader.canonical(self.sdk_wire())
        with patch.object(diagnostics.sys, 'platform', 'linux'), patch.object(os, 'open', side_effect=AssertionError('No unsupported-host IO')):
            value = diagnostics.review_sdk(raw, self.fixture.c, comparison, reader)
        self.assertEqual((value['status'], value['reason']), ('refused', 'unsupported_host'))
        self.assertIsNone(value['sdk_identity']); self.assertIsNone(value['read_bytes'])
        self.assertEqual(value['sdk_root'], str(self.sdk))


class SdkWirePureTests(unittest.TestCase):
    def setUp(self):
        self.fixture = owned_comparison_fixture.ComparisonTests(); self.fixture.setUp()
        self.addCleanup(self.fixture.doCleanups)
        self.compared = self.fixture.data()
        self.data = dict(version=1, scope='imported-linked-dart-sdk-review-request',
                         diagnostics_profile=diagnostics.PROFILE,
                         comparison_request=comparison.canonical(self.compared),
                         comparison_receipt_sha256='c' * 64,
                         sdk_root=str(self.fixture.f.base / 'unopened-sdk'), review_id='e' * 32,
                         source_verified=False, mutation_authorized=False, execution_authorized=False)

    def test_canonical_request_is_supplied_data_only_on_every_platform(self):
        raw = reader.canonical(self.data)
        with patch.object(os, 'open', side_effect=AssertionError('No request IO')), patch.object(subprocess, 'Popen', side_effect=AssertionError('No child')):
            data, compared = diagnostics.sdk_review_request(raw, comparison, reader)
        self.assertEqual(data, self.data); self.assertEqual(compared, self.compared)
        digest = hashlib.sha256(raw.encode()).hexdigest()
        refusal = diagnostics.sdk_review_response(data, compared, digest, reader, reason='cleanup_uncertain')
        self.assertEqual(refusal['request_sha256'], digest)
        self.assertEqual(refusal['comparison_request_sha256'], hashlib.sha256(data['comparison_request'].encode()).hexdigest())
        self.assertEqual((refusal['metadata_root'], refusal['common_root']), (compared['metadata_root'], compared['common_root']))
        self.assertTrue(all(refusal[key] is None for key in ('sdk_identity', 'descriptor_peak', 'read_bytes', 'metadata_bytes')))
        self.assertFalse(refusal['execution_authorized']); self.assertLessEqual(len(reader.canonical(refusal).encode()), 32768)

    def test_malformed_and_relabelled_wire_refuse_without_acquisition(self):
        raw = reader.canonical(self.data)
        variants = [raw + '\n', raw.replace('{', '{"review_id":"' + 'f' * 32 + '",', 1),
                    reader.canonical(dict(reversed(list(self.data.items())))), 'x' * 65537]
        variants += [reader.canonical({**self.data, **change}) for change in
                     ({'version': True}, {'extra': 1}, {'review_id': '0' * 32},
                      {'execution_authorized': True}, {'scope': 'imported-dart-sdk-review-request'},
                      {'diagnostics_profile': 'legacy'}, {'comparison_receipt_sha256': 'bad'},
                      {'sdk_root': str(self.fixture.f.base / 'service.xpc/sdk')})]
        with patch.object(os, 'open', side_effect=AssertionError('No invalid request IO')):
            for raw in variants:
                with self.subTest(length=len(raw)):
                    with self.assertRaises((ValueError, TypeError)): diagnostics.sdk_review_request(raw, comparison, reader)

    def test_every_sdk_overlap_direction_refuses_before_any_effect(self):
        protected = [self.compared[key] for key in ('root', 'metadata_root', 'common_root',
                     'original_destination', 'original_copy', 'proposed_destination', 'proposed_copy', 'python')]
        protected.append(os.path.dirname(self.compared['python']))
        with patch.object(os, 'open', side_effect=AssertionError('No overlap IO')):
            for root in protected:
                for value in (root, root + '/nested'):
                    with self.subTest(root=value):
                        with self.assertRaises(ValueError): diagnostics.sdk_review_request(reader.canonical({**self.data, 'sdk_root': value}), comparison, reader)


    def diagnostic_wire(self, empty=False):
        compared = dict(self.compared)
        text = (self.fixture.copy / compared['path']).read_bytes().decode('utf-8')
        if empty:
            text = ''; compared['after_byte_length'] = 0
            compared['after_sha256'] = hashlib.sha256(b'').hexdigest()
            compared['after_git_blob'] = hashlib.sha1(b'blob 0\0').hexdigest()
            compared['proposed_bytes'] = compared['original_bytes'] - compared['before_byte_length']
        reviewed = {**self.data, 'comparison_request': comparison.canonical(compared)}
        sdk = dict(root=reviewed['sdk_root'], version='3.10.0', runtime_sha256='a' * 64,
                   analyzer_sha256='b' * 64, library_manifest_sha256='c' * 64,
                   library_files=1, library_bytes=0)
        data = dict(version=1, scope='imported-linked-dart-diagnostics-request',
                    diagnostics_profile=diagnostics.PROFILE,
                    sdk_review_request=reader.canonical(reviewed), sdk_review_receipt_sha256='d' * 64,
                    sdk_identity=reader.canonical(sdk), replacement=text, run_id='f' * 32,
                    source_verified=False, project_verified=False, mutation_authorized=False, execution_authorized=False)
        return data

    def test_diagnostic_wire_preserves_zero_and_bom_bytes_but_never_dispatches(self):
        for empty in (False, True):
            with self.subTest(empty=empty):
                data = self.diagnostic_wire(empty); raw = reader.canonical(data)
                with patch.object(os, 'open', side_effect=AssertionError('No diagnostic IO')), patch.object(subprocess, 'Popen', side_effect=AssertionError('No analyzer')):
                    parsed, reviewed, compared, _ = diagnostics.diagnostics_request(raw, comparison, reader)
                    value = diagnostics.refuse_unadmitted_diagnostics(raw, comparison, reader)
                self.assertEqual(parsed['replacement'].encode(), data['replacement'].encode())
                self.assertEqual(compared['after_sha256'], hashlib.sha256(data['replacement'].encode()).hexdigest())
                self.assertEqual((value['status'], value['reason']), ('unavailable', 'unavailable'))
                self.assertEqual(value['diagnostics'], []); self.assertIsNone(value['protocol_version'])
                self.assertFalse(value['execution_authorized']); self.assertLessEqual(len(reader.canonical(value).encode()), 32768)
                if not empty: self.assertTrue(data['replacement'].startswith('\ufeff'))

    def test_diagnostic_wire_rejects_tampered_nested_sdk_text_flags_and_frames(self):
        data = self.diagnostic_wire(); raw = reader.canonical(data)
        sdk = json.loads(data['sdk_identity'])
        variants = [reader.canonical({**data, **change}) for change in
                    ({'extra': 1}, {'version': True}, {'replacement': 'changed'},
                     {'project_verified': True}, {'run_id': '0' * 32},
                     {'sdk_review_receipt_sha256': 'bad'}, {'sdk_review_request': data['sdk_review_request'] + '\n'},
                     {'sdk_identity': reader.canonical({**sdk, 'root': sdk['root'] + '-foreign'})},
                     {'sdk_identity': reader.canonical({**sdk, 'runtime_sha256': 'bad'})},
                     {'sdk_identity': json.dumps(sdk, indent=2)})]
        variants += [raw + '\n', raw.replace('{', '{"version":1,', 1),
                     reader.canonical(dict(reversed(list(data.items())))), ' ' * 65537]
        with patch.object(os, 'open', side_effect=AssertionError('No malformed diagnostic IO')):
            for invalid in variants:
                with self.subTest(length=len(invalid)):
                    with self.assertRaises((ValueError, TypeError)): diagnostics.diagnostics_request(invalid, comparison, reader)


class FixedTransportTests(unittest.TestCase):
    def setUp(self):
        self.fixture = owned_comparison_fixture.ComparisonTests(); self.fixture.setUp()
        self.addCleanup(self.fixture.doCleanups)
        tools = self.fixture.f.base / 'fixed-tools'; tools.mkdir(mode=0o700)
        source = Path(diagnostics.__file__).parent
        for name in ('imported_linked_dart_diagnostics', 'imported_linked_commit_edit_comparison',
                     'imported_linked_commit_copy_recheck', 'prepare_self_candidate'):
            shutil.copyfile(source / (name + '.py'), tools / (name + '.py'))
        self.tool = tools / 'imported_linked_dart_diagnostics.py'
        proxy = type('Owned', (), {'fixture': self.fixture})()
        self.sdk = SdkAcquisitionTests.make_sdk(proxy, 'sdk')
        self.payload = self.fixture.f.base / 'fixed-request.json'

    def run_helper(self, data):
        self.payload.write_text(reader.canonical(data)); self.payload.chmod(0o600)
        return subprocess.run([sys.executable, '-I', '-S', '-B', str(self.tool), str(self.payload)],
                              capture_output=True, text=True, timeout=30)

    def test_fixed_readonly_sdk_transport_does_not_execute_synthetic_sdk(self):
        data = dict(version=1, scope='imported-linked-dart-sdk-review-request', diagnostics_profile=diagnostics.PROFILE,
                    comparison_request=comparison.canonical(self.fixture.data()), comparison_receipt_sha256='c' * 64,
                    sdk_root=str(self.sdk), review_id='e' * 32, source_verified=False,
                    mutation_authorized=False, execution_authorized=False)
        before = {p: p.read_bytes() for root in (self.sdk, self.fixture.f.copy, self.fixture.copy)
                  for p in root.rglob('*') if p.is_file()}
        result = self.run_helper(data); value = json.loads(result.stdout)
        if sys.platform == 'darwin':
            self.assertEqual(result.returncode, 0, result.stderr); self.assertEqual(value['status'], 'reviewed')
            self.assertEqual(json.loads(value['sdk_identity'])['runtime_sha256'], hashlib.sha256(b'owned synthetic runtime').hexdigest())
        else:
            self.assertEqual(result.returncode, 2); self.assertEqual(value['reason'], 'unsupported_host')
            self.assertIsNone(value['sdk_identity'])
        self.assertFalse(value['execution_authorized'])
        self.assertEqual(before, {p: p.read_bytes() for p in before})

    def test_fixed_diagnostic_transport_refuses_without_sdk_reads(self):
        proxy = SdkWirePureTests(); proxy.fixture = self.fixture
        proxy.compared = self.fixture.data()
        proxy.data = dict(version=1, scope='imported-linked-dart-sdk-review-request', diagnostics_profile=diagnostics.PROFILE,
                          comparison_request=comparison.canonical(proxy.compared), comparison_receipt_sha256='c' * 64,
                          sdk_root=str(self.fixture.f.base / 'does-not-exist'), review_id='e' * 32,
                          source_verified=False, mutation_authorized=False, execution_authorized=False)
        result = self.run_helper(proxy.diagnostic_wire())
        self.assertEqual(result.returncode, 2, result.stderr); value = json.loads(result.stdout)
        self.assertEqual((value['status'], value['reason']), ('unavailable', 'unavailable'))
        self.assertIsNone(value['protocol_version']); self.assertEqual(value['diagnostics'], [])
        self.assertFalse(value['execution_authorized'])

    def test_request_link_and_malformed_frame_have_no_partial_receipt(self):
        self.payload.write_text('{}'); alias = self.payload.with_name('request-alias'); alias.symlink_to(self.payload)
        for path in (self.payload, alias):
            result = subprocess.run([sys.executable, '-I', '-S', '-B', str(self.tool), str(path)], capture_output=True, text=True, timeout=30)
            self.assertEqual(result.returncode, 2); self.assertEqual(result.stdout, '')
            self.assertEqual(result.stderr, 'Linked SDK review unavailable.\n')


@unittest.skipUnless(sys.platform == 'darwin', 'Mac held-path identity')
class SdkStagingTests(unittest.TestCase):
    setUp = SdkAcquisitionTests.setUp
    make_sdk = SdkAcquisitionTests.make_sdk
    owner = SdkAcquisitionTests.owner
    acquire = SdkAcquisitionTests.acquire

    def preparation(self):
        owner = self.owner()
        sdk, sample = self.acquire(owner)
        parent = self.fixture.f.base / 'owned-job-scratch'
        parent.mkdir(mode=0o700)
        held = owner.directory(str(parent))
        grant = diagnostics.OwnedJobScratchGrant(owner, held_fd=held, path=str(parent),
                    expected_identity=reader.signature(os.fstat(held))[:2])
        expected = diagnostics._sdk_identity_json(sample, str(self.sdk), reader)
        return owner, sdk, grant, expected, parent

    def tearDown(self):
        # Fixture harness owns its entire private tree, unlike the production
        # cleanup API. Restore test-created sealed directories for harness removal.
        for path in self.fixture.f.base.rglob('*'):
            if path.is_dir() and not path.is_symlink(): path.chmod(0o700)

    def test_exact_subset_empty_directories_seal_and_terminal_cleanup(self):
        (self.sdk / 'lib/empty').mkdir()
        (self.sdk / 'lib/zero.dart').write_bytes(b'')
        (self.sdk / 'bin/ignored').write_bytes(b'not copied')
        owner, sdk, grant, expected, parent = self.preparation()
        original_roots = tuple(owner.roots)
        before = {str(p): p.read_bytes() for p in self.fixture.f.base.rglob('*') if p.is_file()}
        clone = diagnostics.stage_sdk(grant, sdk, expected)
        self.assertEqual(tuple(owner.roots), original_roots)
        path = Path(clone.root)
        self.assertEqual((path / 'lib/core.dart').read_bytes(), b'library core;\n')
        self.assertTrue((path / 'lib/empty').is_dir())
        self.assertEqual((path / 'lib/zero.dart').read_bytes(), b'')
        self.assertFalse((path / 'bin/ignored').exists())
        for item in (path, *path.rglob('*')):
            self.assertEqual(item.stat().st_mode & 0o777,
                0o500 if item.is_dir() or item.name == 'dartaotruntime' else 0o400)
        owner.fence(sdk, clone)
        self.assertEqual(owner.sdk_budget.write_bytes, sum(p.stat().st_size for p in path.rglob('*') if p.is_file()))
        grant.cleanup()
        self.assertEqual(list(parent.iterdir()), [])
        after = {str(p): p.read_bytes() for p in self.fixture.f.base.rglob('*') if p.is_file()}
        self.assertEqual(after, before)
        self.assertFalse(owner.fds); self.assertFalse(owner.scans)
        with self.assertRaisesRegex(reader.Refusal, 'invalid_output'): owner.check()

    def test_expected_identity_and_foreign_child_refuse_before_mkdir(self):
        owner, sdk, grant, expected, parent = self.preparation()
        with patch.object(os, 'mkdir', side_effect=AssertionError('No mkdir before reviewed identity')):
            with self.assertRaises(reader.Refusal): diagnostics.stage_sdk(grant, sdk, expected + ' ')
        (parent / 'asg-private-sdk').mkdir()
        with self.assertRaises(reader.Refusal): diagnostics.stage_sdk(grant, sdk, expected)
        self.assertTrue((parent / 'asg-private-sdk').is_dir())

    def test_parent_role_rejects_protected_private_root_and_bad_fd(self):
        owner, sdk, grant, expected, parent = self.preparation()
        with self.assertRaises(reader.Refusal):
            diagnostics.OwnedJobScratchGrant(owner, held_fd=grant.fd, path=str(parent), expected_identity=(0, 0))
        held = owner.directory(str(self.sdk))
        with self.assertRaises(reader.Refusal):
            diagnostics.OwnedJobScratchGrant(owner, held_fd=held, path=str(self.sdk),
                expected_identity=reader.signature(os.fstat(held))[:2])
        with self.assertRaises(ValueError): diagnostics.stage_sdk(str(parent), sdk, expected)

    def test_whole_write_capacity_before_mkdir_and_cumulative_counter(self):
        owner, sdk, grant, expected, parent = self.preparation()
        total = sum(sig[4] for sig in sdk._entries.values() if stat.S_ISREG(sig[2]))
        with patch.object(diagnostics, 'SDK_WRITE_BYTES', total - 1), \
             patch.object(os, 'mkdir', side_effect=AssertionError('No over-budget mkdir')):
            with self.assertRaises(reader.Refusal) as error: diagnostics.stage_sdk(grant, sdk, expected)
            self.assertEqual(error.exception.reason, 'output_limit')
        owner.sdk_budget.write_bytes = 1
        with patch.object(diagnostics, 'SDK_WRITE_BYTES', total):
            with self.assertRaises(reader.Refusal) as error: diagnostics.stage_sdk(grant, sdk, expected)
            self.assertEqual(error.exception.reason, 'output_limit')
        self.assertEqual(owner.sdk_budget.write_bytes, 1)
        self.assertEqual(list(parent.iterdir()), [])

    def test_partial_writes_are_counted_once(self):
        owner, sdk, grant, expected, parent = self.preparation()
        write = os.write
        with patch.object(os, 'write', side_effect=lambda fd, body: write(fd, body[:3])):
            clone = diagnostics.stage_sdk(grant, sdk, expected)
        self.assertEqual((Path(clone.root) / 'lib/core.dart').read_bytes(), b'library core;\n')
        grant.cleanup()

    def test_zero_write_and_write_failure_preserve_inputs_allow_owned_cleanup(self):
        for failure in (0, OSError('write failed')):
            with self.subTest(failure=failure):
                # Independent owned fixture per preparation; rename job parent.
                owner, sdk, grant, expected, parent = self.preparation()
                kwargs = {'return_value': failure} if failure == 0 else {'side_effect': failure}
                with patch.object(os, 'write', **kwargs):
                    with self.assertRaises((reader.Refusal, OSError)):
                        diagnostics.stage_sdk(grant, sdk, expected)
                self.assertEqual((self.sdk / 'lib/core.dart').read_bytes(), b'library core;\n')
                grant.cleanup()
                parent.rmdir()

    def test_stop_cleanup_never_reopens_source_and_closes_entire_owner(self):
        owner, sdk, grant, expected, parent = self.preparation()
        diagnostics.stage_sdk(grant, sdk, expected)
        self.fixture.c._stop_requested = True
        try:
            with patch.object(owner, 'open', side_effect=AssertionError('No normal/input open after Stop')), \
                 patch.object(owner, 'dup', side_effect=AssertionError('No normal/input dup after Stop')):
                grant.cleanup()
        finally: self.fixture.c._stop_requested = False
        self.assertEqual(list(parent.iterdir()), [])
        self.assertFalse(owner.fds)

    def test_foreign_output_is_preserved_and_uncertainty_beats_stop(self):
        owner, sdk, grant, expected, parent = self.preparation()
        clone = diagnostics.stage_sdk(grant, sdk, expected)
        path = Path(clone.root)
        path.chmod(0o700)
        (path / 'foreign').write_bytes(b'keep')
        self.fixture.c._stop_requested = True
        self.expected_uncertain.add(id(owner))
        try:
            with self.assertRaises(reader.Refusal) as error: grant.cleanup()
            self.assertEqual(error.exception.reason, 'cleanup_uncertain')
        finally: self.fixture.c._stop_requested = False
        self.assertEqual((path / 'foreign').read_bytes(), b'keep')
        self.assertTrue((path / 'version').exists())

    def test_cross_copy_and_original_mutations_during_clone_fences_refuse(self):
        owner, sdk, grant, expected, parent = self.preparation()
        acquire = diagnostics._StagedSdkAcquisition.acquire_readonly
        def changed(clone):
            value = acquire(clone)
            (self.sdk / 'lib/core.dart').write_bytes(b'changed')
            return value
        with patch.object(diagnostics._StagedSdkAcquisition, 'acquire_readonly', changed):
            with self.assertRaises(reader.Refusal) as error: diagnostics.stage_sdk(grant, sdk, expected)
            self.assertEqual(error.exception.reason, 'input_changed')
        grant.cleanup()

    def test_unknown_mkdir_and_post_open_identity_failure_latch_preserve(self):
        owner, sdk, grant, expected, parent = self.preparation()
        mkdir = os.mkdir
        def unknown(name, *args, **kwargs):
            mkdir(name, *args, **kwargs)
            raise OSError('unknown completion')
        with patch.object(os, 'mkdir', side_effect=unknown):
            with self.assertRaises(reader.Refusal) as error: diagnostics.stage_sdk(grant, sdk, expected)
            self.assertEqual(error.exception.reason, 'cleanup_uncertain')
        self.expected_uncertain.add(id(owner))
        with self.assertRaises(reader.Refusal): grant.cleanup()
        self.assertTrue((parent / 'asg-private-sdk').is_dir())


    def test_source_descriptor_closed_when_output_parent_acquisition_fails(self):
        owner, sdk, grant, expected, parent = self.preparation()
        source_open, output_open = sdk._open, grant._output_open
        acquired = []
        def source(path, *args, **kwargs):
            fd = source_open(path, *args, **kwargs)
            acquired.append(fd)
            return fd
        def output(*args, **kwargs):
            if acquired: raise OSError('owned parent acquisition failed')
            return output_open(*args, **kwargs)
        with patch.object(sdk, '_open', source), patch.object(grant, '_output_open', output):
            with self.assertRaises(OSError): diagnostics.stage_sdk(grant, sdk, expected)
        self.assertTrue(acquired)
        self.assertTrue(all(fd not in owner.fds for fd in acquired))
        grant.cleanup()

    def test_parent_retarget_or_new_foreign_entry_preserves_everything(self):
        for change in ('entry', 'rename'):
            with self.subTest(change=change):
                owner, sdk, grant, expected, parent = self.preparation()
                clone = diagnostics.stage_sdk(grant, sdk, expected)
                if change == 'entry':
                    (parent / 'foreign').write_bytes(b'keep')
                    retained = parent
                else:
                    retained = parent.with_name('moved-owned-job')
                    parent.rename(retained)
                    parent.mkdir(mode=0o700)
                    (parent / 'foreign').write_bytes(b'keep')
                self.expected_uncertain.add(id(owner))
                with self.assertRaises(reader.Refusal) as error: grant.cleanup()
                self.assertEqual(error.exception.reason, 'cleanup_uncertain')
                self.assertTrue((retained / 'asg-private-sdk/version').exists())
                self.assertTrue((parent / 'foreign').exists())
                # Independent fixture names for next iteration; harness owns both.
                for container in {parent, retained}:
                    for item in container.rglob('*'):
                        if item.is_dir(): item.chmod(0o700)
                    shutil.rmtree(container)

    def test_late_foreign_directory_never_chmodded_or_removed(self):
        owner, sdk, grant, expected, parent = self.preparation()
        clone = diagnostics.stage_sdk(grant, sdk, expected)
        root = Path(clone.root)
        chmod = os.fchmod
        fired = []
        def replace(fd, mode):
            chmod(fd, mode)
            if not fired:
                fired.append(True)
                (root / 'lib').rename(root / 'held-original-lib')
                (root / 'lib').mkdir(mode=0o755)
                (root / 'lib').chmod(0o755)
                (root / 'lib/foreign').write_bytes(b'keep')
        self.expected_uncertain.add(id(owner))
        with patch.object(os, 'fchmod', replace):
            with self.assertRaises(reader.Refusal) as error: grant.cleanup()
            self.assertEqual(error.exception.reason, 'cleanup_uncertain')
        self.assertEqual((root / 'lib').stat().st_mode & 0o777, 0o755)
        self.assertEqual((root / 'lib/foreign').read_bytes(), b'keep')
        self.assertTrue((root / 'held-original-lib/core.dart').exists())

    def test_stop_and_deadline_during_partial_write_cleanup_without_input_io(self):
        for signal in ('stop', 'deadline'):
            with self.subTest(signal=signal):
                owner, sdk, grant, expected, parent = self.preparation()
                write = os.write
                def interrupted(fd, body):
                    count = write(fd, body[:1])
                    if signal == 'stop': self.fixture.c._stop_requested = True
                    else: owner.deadline = 0
                    return count
                try:
                    with patch.object(os, 'write', interrupted):
                        with self.assertRaises(reader.Refusal) as error: diagnostics.stage_sdk(grant, sdk, expected)
                    self.assertEqual(error.exception.reason, 'stopped' if signal == 'stop' else 'deadline')
                    self.assertEqual(owner.sdk_budget.write_bytes, 1)
                    with patch.object(owner, 'open', side_effect=AssertionError('No input open')):
                        grant.cleanup()
                finally: self.fixture.c._stop_requested = False
                self.assertFalse(owner.fds); self.assertEqual(list(parent.iterdir()), [])
                parent.rmdir()

    def test_unknown_acquired_fd_identity_closes_all_and_preserves_partial(self):
        owner, sdk, grant, expected, parent = self.preparation()
        open_, fstat = os.open, os.fstat
        target = []
        def opened(name, flags, *args, **kwargs):
            fd = open_(name, flags, *args, **kwargs)
            if flags & os.O_CREAT: target.append(fd)
            return fd
        def failed(fd):
            if target and fd == target[-1] and owner.fds.get(fd, 'absent') is None:
                raise OSError('identity unavailable after acquisition')
            return fstat(fd)
        self.expected_uncertain.add(id(owner))
        with patch.object(os, 'open', opened), patch.object(os, 'fstat', failed):
            with self.assertRaises(reader.Refusal) as error: diagnostics.stage_sdk(grant, sdk, expected)
            self.assertEqual(error.exception.reason, 'cleanup_uncertain')
        self.assertTrue(target)
        self.fixture.c._stop_requested = True
        try:
            with self.assertRaises(reader.Refusal) as error: grant.cleanup()
            self.assertEqual(error.exception.reason, 'cleanup_uncertain')
        finally: self.fixture.c._stop_requested = False
        self.assertFalse(owner.fds)
        self.assertTrue((parent / 'asg-private-sdk').exists())

    def test_uncertain_close_attempts_all_and_dominates_stop(self):
        owner, sdk, grant, expected, parent = self.preparation()
        diagnostics.stage_sdk(grant, sdk, expected)
        close = os.close
        chosen = next(iter(owner.fds))
        failed = []
        def uncertain(fd):
            if fd == chosen and not failed:
                failed.append(fd)
                close(fd)
                raise OSError('uncertain close, eventually EBADF')
            return close(fd)
        self.expected_uncertain.add(id(owner))
        self.fixture.c._stop_requested = True
        try:
            with patch.object(os, 'close', uncertain):
                with self.assertRaises(reader.Refusal) as error: grant.cleanup()
                self.assertEqual(error.exception.reason, 'cleanup_uncertain')
        finally: self.fixture.c._stop_requested = False
        self.assertTrue(failed); self.assertFalse(owner.fds); self.assertFalse(owner.scans)

    def test_exact_write_capacity_and_known_partial_error_cleanup(self):
        owner, sdk, grant, expected, parent = self.preparation()
        total = sum(sig[4] for sig in sdk._entries.values() if stat.S_ISREG(sig[2]))
        with patch.object(diagnostics, 'SDK_WRITE_BYTES', total):
            diagnostics.stage_sdk(grant, sdk, expected)
            self.assertEqual(owner.sdk_budget.write_bytes, total)
            with self.assertRaises(reader.Refusal) as error: owner.sdk_budget.write(1)
            self.assertEqual(error.exception.reason, 'output_limit')
            self.assertEqual(owner.sdk_budget.write_bytes, total)
        grant.cleanup()
        parent.rmdir()
        owner, sdk, grant, expected, parent = self.preparation()
        write = os.write
        calls = []
        def partial(fd, body):
            calls.append(True)
            if len(calls) == 1: return write(fd, body[:1])
            raise OSError('failed after known partial write')
        with patch.object(os, 'write', partial):
            with self.assertRaises(OSError): diagnostics.stage_sdk(grant, sdk, expected)
        self.assertGreater(owner.sdk_budget.write_bytes, 1)  # Unknown attempt conservatively charged.
        grant.cleanup()
        self.assertFalse(owner.fds); self.assertEqual(list(parent.iterdir()), [])

    def test_sdk_or_copy_mutation_in_last_clone_catalog_has_no_success(self):
        for changed in ('sdk', 'copy'):
            with self.subTest(changed=changed):
                owner, sdk, grant, expected, parent = self.preparation()
                catalog = diagnostics._StagedSdkAcquisition.verify_catalogs
                def mutate(clone):
                    catalog(clone)
                    path = self.sdk / 'lib/core.dart' if changed == 'sdk' else self.fixture.f.copy / 'data.bin'
                    path.write_bytes(b'late mutation')
                with patch.object(diagnostics._StagedSdkAcquisition, 'verify_catalogs', mutate):
                    with self.assertRaises(reader.Refusal) as error: diagnostics.stage_sdk(grant, sdk, expected)
                    self.assertEqual(error.exception.reason, 'input_changed')
                grant.cleanup()
                parent.rmdir()
                # Restore a fresh comparison fixture for the independent case.
                if changed == 'sdk': (self.sdk / 'lib/core.dart').write_bytes(b'library core;\n')

    def test_job_parent_baseline_entries_untouched_and_not_adopted(self):
        owner = self.owner(); sdk, sample = self.acquire(owner)
        parent = self.fixture.f.base / 'known-nonempty-job'
        parent.mkdir(mode=0o700)
        (parent / 'transport-asset').write_bytes(b'caller owned transport')
        held = owner.directory(str(parent))
        grant = diagnostics.OwnedJobScratchGrant(owner, held_fd=held, path=str(parent),
            expected_identity=reader.signature(os.fstat(held))[:2])
        diagnostics.stage_sdk(grant, sdk, diagnostics._sdk_identity_json(sample, str(self.sdk), reader))
        grant.cleanup()
        self.assertEqual((parent / 'transport-asset').read_bytes(), b'caller owned transport')
        self.assertEqual(sorted(p.name for p in parent.iterdir()), ['transport-asset'])



    def test_changed_file_after_cleanup_catalogs_is_preserved_before_unlink(self):
        owner, sdk, grant, expected, parent = self.preparation()
        clone = diagnostics.stage_sdk(grant, sdk, expected)
        target = Path(clone.root) / 'version'
        chmod = os.fchmod
        fired = []
        def changed(fd, mode):
            chmod(fd, mode)
            if not fired:
                fired.append(True)
                target.chmod(0o600)
                target.write_bytes(b'foreign in-place change')
                target.chmod(0o400)
        self.expected_uncertain.add(id(owner))
        with patch.object(os, 'fchmod', changed):
            with self.assertRaises(reader.Refusal) as error: grant.cleanup()
            self.assertEqual(error.exception.reason, 'cleanup_uncertain')
        self.assertEqual(target.read_bytes(), b'foreign in-place change')

    def test_write_side_effect_then_error_conservatively_charges_and_cleans_known_inode(self):
        owner, sdk, grant, expected, parent = self.preparation()
        write = os.write
        attempted = []
        def unknown(fd, body):
            attempted.append(len(body))
            write(fd, body[:1])
            raise OSError('unknown successful prefix')
        with patch.object(os, 'write', unknown):
            with self.assertRaises(OSError): diagnostics.stage_sdk(grant, sdk, expected)
        self.assertEqual(owner.sdk_budget.write_bytes, attempted[0])
        with self.assertRaises(reader.Refusal):
            diagnostics.OwnedJobScratchGrant(owner, held_fd=grant.fd, path=str(parent),
                expected_identity=grant.identity)
        grant.cleanup()
        self.assertFalse(owner.fds); self.assertEqual(list(parent.iterdir()), [])

    def test_actual_descriptors_noninheritable_shared_peak_and_complete_close(self):
        def census():
            with os.scandir('/dev/fd') as scan: return len(tuple(scan)) - 1
        before = census()
        owner, sdk, grant, expected, parent = self.preparation()
        acquired = owner.acquired
        peak = []
        def checked(fd):
            self.assertFalse(os.get_inheritable(fd))
            result = acquired(fd)
            actual = census()
            charged = diagnostics.BASELINE_FDS + len(owner.fds) + len(owner.scans)
            self.assertLessEqual(actual, charged)
            self.assertLessEqual(charged, 128)
            peak.append((actual, charged))
            return result
        with patch.object(owner, 'acquired', checked):
            clone = diagnostics.stage_sdk(grant, sdk, expected)
            owner.fence(sdk, clone)
            grant.cleanup()
        self.assertTrue(peak)
        self.assertEqual(census(), before)
        self.assertFalse(owner.fds); self.assertFalse(owner.scans)


    def test_natural_192mib_plus_256_payload_boundary(self):
        # Sparse owned source files, streamed bounded chunks. No executable SDK
        # is used: the synthetic runtime/snapshot are only inert zero bytes.
        large = 32 * 1024 * 1024
        for path in (self.sdk / 'bin/dartaotruntime',
                     self.sdk / 'bin/snapshots/analysis_server_aot.dart.snapshot',
                     self.sdk / 'lib/core.dart', self.sdk / 'lib/second.dart',
                     self.sdk / 'lib/third.dart', self.sdk / 'lib/fourth.dart'):
            with path.open('wb') as stream: stream.truncate(large)
        (self.sdk / 'version').write_bytes(b'3.10.0' + b' ' * 250)
        owner, sdk, grant, expected, parent = self.preparation()
        clone = diagnostics.stage_sdk(grant, sdk, expected)
        self.assertEqual(owner.sdk_budget.write_bytes, 192 * 1024 * 1024 + 256)
        self.assertEqual(clone._sample['library_bytes'], 128 * 1024 * 1024)
        with self.assertRaises(reader.Refusal) as error: owner.sdk_budget.write(1)
        self.assertEqual(error.exception.reason, 'output_limit')
        grant.cleanup()
        self.assertFalse(owner.fds); self.assertEqual(list(parent.iterdir()), [])


    def test_exact_raw_version_bytes_not_just_trimmed_identity_label(self):
        owner, sdk, grant, expected, parent = self.preparation()
        write = os.write
        def altered(fd, body):
            if body == b'3.10.0\n': body = b'3.10.0 '
            return write(fd, body)
        with patch.object(os, 'write', altered):
            with self.assertRaises(reader.Refusal) as error: diagnostics.stage_sdk(grant, sdk, expected)
            self.assertEqual(error.exception.reason, 'input_changed')
        grant.cleanup()

@unittest.skipUnless(sys.platform == 'darwin', 'Mac held-path identity')
class JobWorkspaceTests(unittest.TestCase):
    setUp = SdkAcquisitionTests.setUp
    tearDown = SdkStagingTests.tearDown
    make_sdk = SdkAcquisitionTests.make_sdk
    owner = SdkAcquisitionTests.owner
    acquire = SdkAcquisitionTests.acquire

    def preparation(self, text=None, *, construct=True):
        if text is not None: (self.fixture.copy / 'lib/main.dart').write_bytes(text.encode('utf-8'))
        owner = self.owner()
        sdk, sample = self.acquire(owner)
        self._case = getattr(self, '_case', 0) + 1
        parent = self.fixture.f.base / ('bootstrap-' + str(self._case))
        parent.mkdir(mode=0o700)
        (parent / 'transport').write_bytes(b'caller-owned transport')
        held = owner.directory(str(parent))
        grant = diagnostics.OwnedJobBootstrapGrant(owner, held_fd=held, path=str(parent),
                    expected_identity=reader.signature(os.fstat(held))[:2])
        reviewed = dict(version=1, scope='imported-linked-dart-sdk-review-request',
            diagnostics_profile=diagnostics.PROFILE, comparison_request=comparison.canonical(owner.intent),
            comparison_receipt_sha256='c' * 64, sdk_root=str(self.sdk), review_id='e' * 32,
            source_verified=False, mutation_authorized=False, execution_authorized=False)
        data = dict(version=1, scope='imported-linked-dart-diagnostics-request',
            diagnostics_profile=diagnostics.PROFILE, sdk_review_request=reader.canonical(reviewed),
            sdk_review_receipt_sha256='d' * 64,
            sdk_identity=diagnostics._sdk_identity_json(sample, str(self.sdk), reader),
            replacement=(self.fixture.copy / 'lib/main.dart').read_bytes().decode('utf-8'),
            run_id='f' * 32, source_verified=False, project_verified=False,
            mutation_authorized=False, execution_authorized=False)
        raw = reader.canonical(data)
        job = (diagnostics.NonexecutingJobWorkspace(grant, sdk, raw, comparison, reader)
               if construct else None)
        return owner, sdk, grant, job, parent, data

    def test_whole_layout_exact_bytes_preservation_and_one_terminal_close(self):
        owner, sdk, grant, job, parent, data = self.preparation()
        before = {str(p): p.read_bytes() for p in self.fixture.f.base.rglob('*') if p.is_file()}
        roots = tuple(owner.roots)
        self.assertIs(job.prepare(), job)
        self.assertEqual(Path(job.source_path).read_bytes(), data['replacement'].encode())
        self.assertEqual(list(Path(job.work_path).iterdir()), [])
        self.assertEqual(owner.sdk_budget.source_bytes, len(data['replacement'].encode()))
        job.fence()
        self.assertEqual(tuple(owner.roots), roots)
        closed = owner.finish_cleanup
        calls = []
        def close(): calls.append(True); return closed()
        with patch.object(owner, 'finish_cleanup', close): job.cleanup()
        self.assertEqual(len(calls), 1)
        self.assertEqual([p.name for p in parent.iterdir()], ['transport'])
        self.assertEqual({str(p): p.read_bytes() for p in self.fixture.f.base.rglob('*') if p.is_file()}, before)
        self.assertEqual({p for p, _ in job._retirements}, set(grant._records))
        self.assertFalse(owner.fds); self.assertFalse(owner.scans)
        with self.assertRaises(reader.Refusal): job.prepare()

    def test_zero_bom_astral_and_exact_16k_source(self):
        for text in ('', '\ufeff//\r\n😀', 'x' * 16384):
            with self.subTest(bytes=len(text.encode())):
                owner, sdk, grant, job, parent, _ = self.preparation(text)
                job.prepare()
                self.assertEqual(Path(job.source_path).read_bytes(), text.encode())
                self.assertEqual(owner.sdk_budget.source_bytes, len(text.encode()))
                job.cleanup(); (parent / 'transport').unlink(); parent.rmdir()

    def test_premkdir_request_sdk_owner_and_capacity_mismatches(self):
        owner, sdk, grant, job, parent, data = self.preparation()
        with patch.object(os, 'mkdir', side_effect=AssertionError('No mismatched mkdir')):
            for changed in ({'replacement': 'altered'}, {'run_id': '0' * 32},
                            {'sdk_identity': data['sdk_identity'] + ' '}, {'extra': True}):
                with self.assertRaises((ValueError, reader.Refusal)):
                    diagnostics.NonexecutingJobWorkspace(grant, sdk, reader.canonical({**data, **changed}), comparison, reader)
            owner.sdk_budget.source_bytes = 16384
            with self.assertRaises(reader.Refusal) as error: job.prepare()
            self.assertEqual(error.exception.reason, 'output_limit')
        job.cleanup()
        self.assertEqual([p.name for p in parent.iterdir()], ['transport'])

    def test_fresh_first_construction_rejects_valid_foreign_comparison_before_mkdir(self):
        owner, sdk, grant, _, parent, data = self.preparation(construct=False)
        before = {p: p.read_bytes() for p in self.fixture.f.base.rglob('*') if p.is_file()}
        reviewed = json.loads(data['sdk_review_request'])
        compared = json.loads(reviewed['comparison_request'])
        compared['comparison_id'] = '1' * 32
        self.assertNotEqual(compared['comparison_id'], owner.intent['comparison_id'])
        reviewed['comparison_request'] = comparison.canonical(compared)
        data['sdk_review_request'] = reader.canonical(reviewed)
        raw = reader.canonical(data)
        _, _, parsed, _ = diagnostics.diagnostics_request(raw, comparison, reader)
        self.assertNotEqual(comparison.canonical(parsed), comparison.canonical(owner.intent))
        self.assertIsNone(owner._workspace_manager)
        with patch.object(os, 'mkdir', side_effect=AssertionError('No first-construction mkdir')):
            with self.assertRaises(reader.Refusal) as error:
                diagnostics.NonexecutingJobWorkspace(grant, sdk, raw, comparison, reader)
        self.assertEqual(error.exception.reason, 'invalid_output')
        self.assertIsNone(owner._workspace_manager)
        self.assertIsNone(grant._child)
        self.assertEqual(sorted(p.name for p in parent.iterdir()), ['transport'])
        self.assertEqual({p: p.read_bytes() for p in before}, before)
        owner.finish_cleanup()

    def test_fresh_first_construction_rejects_valid_foreign_sdk_before_mkdir(self):
        owner, sdk, grant, _, parent, data = self.preparation(construct=False)
        before = {p: p.read_bytes() for p in self.fixture.f.base.rglob('*') if p.is_file()}
        supplied = json.loads(data['sdk_identity'])
        supplied['version'] = '3.10.1'
        self.assertNotEqual(supplied['version'], sdk._sample['version'])
        data['sdk_identity'] = diagnostics._sdk_identity_json(supplied, str(self.sdk), reader)
        raw = reader.canonical(data)
        diagnostics.diagnostics_request(raw, comparison, reader)  # Valid wire, wrong acquired SDK.
        self.assertIsNone(owner._workspace_manager)
        with patch.object(os, 'mkdir', side_effect=AssertionError('No first-construction mkdir')):
            with self.assertRaises(reader.Refusal) as error:
                diagnostics.NonexecutingJobWorkspace(grant, sdk, raw, comparison, reader)
        self.assertEqual(error.exception.reason, 'invalid_output')
        self.assertIsNone(owner._workspace_manager)
        self.assertIsNone(grant._child)
        self.assertEqual(sorted(p.name for p in parent.iterdir()), ['transport'])
        self.assertEqual({p: p.read_bytes() for p in before}, before)
        owner.finish_cleanup()

    def test_fresh_diagnostic_run_label_is_not_comparison_identity_or_creation_authority(self):
        owner, sdk, grant, _, parent, data = self.preparation(construct=False)
        data['run_id'] = '7' * 32
        with patch.object(os, 'mkdir', side_effect=AssertionError('Construction must not create output')):
            job = diagnostics.NonexecutingJobWorkspace(grant, sdk, reader.canonical(data), comparison, reader)
        self.assertFalse(job._started)
        self.assertEqual(sorted(p.name for p in parent.iterdir()), ['transport'])
        job.cleanup()

    def test_foreign_work_and_sdk_slot_changes_preserved_on_stop(self):
        owner, sdk, grant, job, parent, _ = self.preparation()
        job.prepare()
        (Path(job.work_path) / 'foreign').write_bytes(b'keep')
        self.expected_uncertain.add(id(owner))
        self.fixture.c._stop_requested = True
        try:
            with self.assertRaises(reader.Refusal) as error: job.cleanup()
            self.assertEqual(error.exception.reason, 'cleanup_uncertain')
        finally: self.fixture.c._stop_requested = False
        self.assertEqual((Path(job.work_path) / 'foreign').read_bytes(), b'keep')
        self.assertTrue(Path(job.source_path).exists())

    def test_stop_drains_outputs_but_does_not_reopen_inputs_or_report_success(self):
        owner, sdk, grant, job, parent, _ = self.preparation()
        job.prepare()
        self.fixture.c._stop_requested = True
        try:
            with patch.object(owner, 'open', side_effect=AssertionError('No input open on Stop')):
                with self.assertRaises(reader.Refusal) as error: job.cleanup()
            self.assertEqual(error.exception.reason, 'stopped')
        finally: self.fixture.c._stop_requested = False
        self.assertEqual([p.name for p in parent.iterdir()], ['transport'])
        self.assertFalse(owner.fds)

    def test_original_change_during_cleanup_suppresses_success_after_output_absence(self):
        owner, sdk, grant, job, parent, _ = self.preparation()
        job.prepare()
        remove = grant._remove_owned_child
        def changed():
            remove()
            (self.sdk / 'lib/core.dart').write_bytes(b'changed during cleanup')
        with patch.object(grant, '_remove_owned_child', changed):
            with self.assertRaises(reader.Refusal) as error: job.cleanup()
            self.assertEqual(error.exception.reason, 'input_changed')
        self.assertEqual([p.name for p in parent.iterdir()], ['transport'])
        self.assertFalse(owner.fds)

    def test_last_work_catalog_mutation_of_copy_is_globally_fenced(self):
        owner, sdk, grant, job, parent, _ = self.preparation()
        job.prepare()
        catalog = job.verify_catalogs
        def changed():
            catalog()
            (self.fixture.f.copy / 'data.bin').write_bytes(b'late original copy change')
        with patch.object(job, 'verify_catalogs', changed):
            with self.assertRaises(reader.Refusal) as error: job.fence()
            self.assertEqual(error.exception.reason, 'input_changed')
        with self.assertRaises(reader.Refusal): job.cleanup()
        self.assertFalse(owner.fds)


    def test_current_owner_or_sdk_changes_after_construct_refuse_before_mkdir(self):
        for change in ('owner', 'sdk'):
            owner, sdk, grant, job, parent, _ = self.preparation()
            if change == 'owner': owner.intent['comparison_id'] = '9' * 32
            else: sdk._sample['version'] = '0.0.0'
            with patch.object(os, 'mkdir', side_effect=AssertionError('No stale mkdir')):
                with self.assertRaises(reader.Refusal): job.prepare()
            # No output exists; cleanup may refuse stale input labels, but closes.
            try: job.cleanup()
            except reader.Refusal: pass
            self.assertEqual([p.name for p in parent.iterdir()], ['transport'])
            self.assertFalse(owner.fds)

    def test_every_directory_creation_unknown_completion_preserves_partials(self):
        for target in range(1, 10):
            with self.subTest(mkdir=target):
                owner, sdk, grant, job, parent, _ = self.preparation()
                mkdir = os.mkdir
                count = []
                def unknown(*args, **kwargs):
                    mkdir(*args, **kwargs)
                    count.append(True)
                    if len(count) == target: raise OSError('unknown mkdir completion')
                self.expected_uncertain.add(id(owner))
                with patch.object(os, 'mkdir', unknown):
                    with self.assertRaises(reader.Refusal) as error: job.prepare()
                    self.assertEqual(error.exception.reason, 'cleanup_uncertain')
                with self.assertRaises(reader.Refusal) as error: job.cleanup()
                self.assertEqual(error.exception.reason, 'cleanup_uncertain')
                self.assertTrue((parent / 'asg-linked-workspace').exists())
                self.assertEqual((parent / 'transport').read_bytes(), b'caller-owned transport')
                self.assertFalse(owner.fds); self.assertFalse(owner.scans)

    def test_source_short_zero_and_unknown_prefix_writes(self):
        for outcome in ('short', 'zero', 'unknown'):
            with self.subTest(outcome=outcome):
                owner, sdk, grant, job, parent, data = self.preparation()
                body = data['replacement'].encode()
                write = os.write
                def changed(fd, value):
                    if value != body: return write(fd, value)
                    if outcome == 'zero': return 0
                    if outcome == 'short': return write(fd, value[:1])
                    write(fd, value[:1])
                    raise OSError('prefix was written')
                with patch.object(os, 'write', changed):
                    if outcome == 'short':
                        job.prepare()
                        self.assertEqual(Path(job.source_path).read_bytes(), body)
                    else:
                        with self.assertRaises((OSError, reader.Refusal)): job.prepare()
                self.assertEqual(owner.sdk_budget.source_bytes, 0 if outcome == 'zero' else len(body))
                job.cleanup()
                self.assertFalse(owner.fds)
                self.assertEqual([p.name for p in parent.iterdir()], ['transport'])

    def test_stop_and_deadline_at_each_creation_drains_known_outputs(self):
        for signal in ('stop', 'deadline'):
            for target in (1, 3, 5, 6, 9):
                with self.subTest(signal=signal, phase=target):
                    owner, sdk, grant, job, parent, _ = self.preparation()
                    mkdir = os.mkdir
                    count = []
                    def interrupted(*args, **kwargs):
                        mkdir(*args, **kwargs)
                        count.append(True)
                        if len(count) == target:
                            if signal == 'stop': self.fixture.c._stop_requested = True
                            else: owner.deadline = 0
                    # A signal after mkdir but before identity registration is
                    # deliberately uncertain, not a falsely claimed known tree.
                    self.expected_uncertain.add(id(owner))
                    try:
                        with patch.object(os, 'mkdir', interrupted):
                            with self.assertRaises(reader.Refusal) as error: job.prepare()
                        self.assertEqual(error.exception.reason, 'cleanup_uncertain')
                        with self.assertRaises(reader.Refusal) as error: job.cleanup()
                        self.assertEqual(error.exception.reason, 'cleanup_uncertain')
                    finally: self.fixture.c._stop_requested = False
                    self.assertFalse(owner.fds)
                    self.assertTrue((parent / 'asg-linked-workspace').exists())

    def test_removed_role_reappearance_refuses_and_preserves_foreign_replacement(self):
        owner, sdk, grant, job, parent, _ = self.preparation()
        job.prepare()
        rmdir = os.rmdir
        def reappeared(name, *args, **kwargs):
            rmdir(name, *args, **kwargs)
            if name == b'work': os.mkdir(name, 0o700, *args, **kwargs)
        self.expected_uncertain.add(id(owner))
        with patch.object(os, 'rmdir', reappeared):
            with self.assertRaises(reader.Refusal) as error: job.cleanup()
            self.assertEqual(error.exception.reason, 'cleanup_uncertain')
        self.assertTrue(Path(job.work_path).is_dir())
        self.assertFalse(owner.fds)

    def test_bootstrap_retarget_at_last_removal_is_uncertain_even_on_stop(self):
        owner, sdk, grant, job, parent, _ = self.preparation()
        job.prepare()
        rmdir = os.rmdir
        retained = parent.with_name(parent.name + '-held')
        def retarget(name, *args, **kwargs):
            rmdir(name, *args, **kwargs)
            if name == grant._child:
                parent.rename(retained)
                parent.mkdir(mode=0o700)
                (parent / 'foreign').write_bytes(b'keep')
                self.fixture.c._stop_requested = True
        self.expected_uncertain.add(id(owner))
        try:
            with patch.object(os, 'rmdir', retarget):
                with self.assertRaises(reader.Refusal) as error: job.cleanup()
            self.assertEqual(error.exception.reason, 'cleanup_uncertain')
        finally: self.fixture.c._stop_requested = False
        self.assertEqual((parent / 'foreign').read_bytes(), b'keep')
        self.assertEqual((retained / 'transport').read_bytes(), b'caller-owned transport')
        self.assertFalse(owner.fds)

    def test_source_work_slot_and_workspace_replacements_never_adopted(self):
        for relative in ('source/lib/main.dart', 'work', 'sdk-slot', ''):
            with self.subTest(role=relative):
                owner, sdk, grant, job, parent, _ = self.preparation()
                job.prepare()
                original = Path(job.root) / relative
                retained = original.with_name(original.name + '-retained')
                original.parent.chmod(0o700)
                original.rename(retained)
                if relative.endswith('.dart'):
                    original.write_bytes(b'foreign body')
                else:
                    original.mkdir(mode=0o700)
                    (original / 'foreign').write_bytes(b'foreign body')
                self.expected_uncertain.add(id(owner))
                with self.assertRaises(reader.Refusal) as error: job.cleanup()
                self.assertEqual(error.exception.reason, 'cleanup_uncertain')
                self.assertTrue(retained.exists()); self.assertTrue(original.exists())
                self.assertFalse(owner.fds)

    def test_sdk_source_and_work_catalogs_share_global_entry_fences(self):
        for mutation in ('sdk', 'source'):
            owner, sdk, grant, job, parent, _ = self.preparation()
            job.prepare()
            catalog = job.verify_catalogs
            def changed():
                catalog()
                path = self.sdk / 'lib/core.dart' if mutation == 'sdk' else Path(job.source_path)
                path.chmod(0o600)
                path.write_bytes(b'late change')
            with patch.object(job, 'verify_catalogs', changed):
                with self.assertRaises(reader.Refusal): job.fence()
            if mutation == 'source': self.expected_uncertain.add(id(owner))
            with self.assertRaises(reader.Refusal): job.cleanup()
            self.assertFalse(owner.fds)

    def test_source_known_hardlink_refuses_before_any_payload_write(self):
        owner, sdk, grant, job, parent, _ = self.preparation()
        peer = parent / 'source-peer'
        opened, writes = [], []
        original_open, original_write = os.open, os.write
        def linked(name, flags, *args, **kwargs):
            fd = original_open(name, flags, *args, **kwargs)
            if name == b'main.dart' and flags & os.O_CREAT:
                os.link(name, peer, src_dir_fd=kwargs['dir_fd'], follow_symlinks=False)
                opened.append(fd)
            return fd
        def written(fd, body):
            writes.append(len(body))
            return original_write(fd, body)
        self.expected_uncertain.add(id(owner))
        with patch.object(os, 'open', linked), patch.object(os, 'write', written):
            with self.assertRaises(reader.Refusal) as error: job.prepare()
        self.assertEqual(error.exception.reason, 'cleanup_uncertain')
        self.assertTrue(opened)
        self.assertEqual(writes, [])
        self.assertEqual(peer.read_bytes(), b'')
        with self.assertRaises(reader.Refusal): job.cleanup()
        self.assertEqual(peer.read_bytes(), b'')
        self.assertFalse(owner.fds); self.assertFalse(owner.scans)

    def test_source_hardlink_and_symlink_refuse_without_touching_target(self):
        for linked in ('hard', 'symbolic'):
            owner, sdk, grant, job, parent, _ = self.preparation()
            job.prepare()
            path = Path(job.source_path)
            target = parent / 'keep-target'
            target.write_bytes(b'keep')
            path.chmod(0o600)
            if linked == 'hard': os.link(path, parent / 'keep-link')
            else:
                path.parent.chmod(0o700)
                path.unlink()
                path.symlink_to(target)
            self.expected_uncertain.add(id(owner))
            with self.assertRaises(reader.Refusal): job.cleanup()
            self.assertEqual(target.read_bytes(), b'keep')
            self.assertFalse(owner.fds)

    def test_acquired_identity_failure_and_uncertain_close_attempt_all(self):
        for phase in ('source-fstat', 'close'):
            owner, sdk, grant, job, parent, _ = self.preparation()
            self.expected_uncertain.add(id(owner))
            if phase == 'source-fstat':
                open_, fstat = os.open, os.fstat
                target = []
                def opened(name, flags, *args, **kwargs):
                    fd = open_(name, flags, *args, **kwargs)
                    if name == b'main.dart' and flags & os.O_CREAT: target.append(fd)
                    return fd
                def failed(fd):
                    if target and fd == target[0] and owner.fds.get(fd, 'absent') is None:
                        raise OSError('post-acquisition identity failed')
                    return fstat(fd)
                with patch.object(os, 'open', opened), patch.object(os, 'fstat', failed):
                    with self.assertRaises(reader.Refusal) as error: job.prepare()
                self.assertEqual(error.exception.reason, 'cleanup_uncertain')
                with self.assertRaises(reader.Refusal): job.cleanup()
            else:
                job.prepare()
                close = os.close
                chosen, fired = next(iter(owner.fds)), []
                def uncertain(fd):
                    close(fd)
                    if fd == chosen and not fired:
                        fired.append(True); raise OSError('uncertain close')
                with patch.object(os, 'close', uncertain):
                    with self.assertRaises(reader.Refusal) as error: job.cleanup()
                self.assertEqual(error.exception.reason, 'cleanup_uncertain')
            self.assertFalse(owner.fds); self.assertFalse(owner.scans)

    def test_descriptor_census_noninheritance_and_global_128_limit(self):
        def census():
            with os.scandir('/dev/fd') as scan: return len(tuple(scan)) - 1
        baseline = census()
        owner, sdk, grant, job, parent, _ = self.preparation()
        acquired = owner.acquired
        peaks = []
        def checked(fd):
            self.assertFalse(os.get_inheritable(fd))
            result = acquired(fd)
            charge = diagnostics.BASELINE_FDS + len(owner.fds) + len(owner.scans)
            self.assertLessEqual(census(), charge); self.assertLessEqual(charge, 128)
            peaks.append(charge)
            return result
        with patch.object(owner, 'acquired', checked):
            job.prepare(); job.cleanup()
        self.assertTrue(peaks); self.assertEqual(census(), baseline)
        self.assertFalse(owner.fds); self.assertFalse(owner.scans)



    def test_cleanup_signals_every_removal_phase_and_final_clock_clear_success(self):
        for phase in ('chmod', 'unlink', 'rmdir', 'close', 'final-clock'):
            for signal in ('stop', 'deadline'):
                with self.subTest(phase=phase, signal=signal):
                    owner, sdk, grant, job, parent, _ = self.preparation()
                    job.prepare()
                    fired = []
                    def latch():
                        if fired: return
                        fired.append(True)
                        if signal == 'stop': self.fixture.c._stop_requested = True
                        else: owner.deadline = 0
                    if phase == 'final-clock':
                        clock = time.monotonic
                        def late():
                            if owner._closed: latch()
                            return clock()
                        patcher = patch.object(time, 'monotonic', late)
                    elif phase == 'close':
                        close = owner.finish_cleanup
                        def ended(): close(); latch()
                        patcher = patch.object(owner, 'finish_cleanup', ended)
                    else:
                        attribute = {'chmod': 'fchmod', 'unlink': 'unlink', 'rmdir': 'rmdir'}[phase]
                        action = getattr(os, attribute)
                        def action_then_signal(*args, **kwargs):
                            result = action(*args, **kwargs); latch(); return result
                        patcher = patch.object(os, attribute, action_then_signal)
                    try:
                        with patcher:
                            with self.assertRaises(reader.Refusal) as error: job.cleanup()
                        self.assertEqual(error.exception.reason, 'stopped' if signal == 'stop' else 'deadline')
                    finally: self.fixture.c._stop_requested = False
                    self.assertTrue(fired)
                    self.assertEqual([p.name for p in parent.iterdir()], ['transport'])
                    self.assertFalse(owner.fds); self.assertFalse(owner.scans)

    def test_role_cleanup_cannot_close_manager_early(self):
        owner, sdk, grant, job, parent, _ = self.preparation()
        job.prepare()
        with patch.object(owner, 'finish_cleanup', side_effect=AssertionError('No role close')):
            for role in (grant, job._sdk_grant):
                with self.assertRaises(reader.Refusal) as error: role.cleanup()
                self.assertEqual(error.exception.reason, 'invalid_output')
        job.fence(); job.cleanup()
        self.assertFalse(owner.fds)

    def test_source_first_overflow_and_lone_surrogate_are_premkdir(self):
        owner, sdk, grant, job, parent, data = self.preparation()
        with patch.object(os, 'mkdir', side_effect=AssertionError('No invalid-text mkdir')):
            for replacement in ('x' * 16385, '\ud800'):
                with self.assertRaises((ValueError, UnicodeError, reader.Refusal)):
                    diagnostics.NonexecutingJobWorkspace(grant, sdk,
                        reader.canonical({**data, 'replacement': replacement}), comparison, reader)
            owner.sdk_budget.source(16384)
            with self.assertRaises(reader.Refusal) as error: owner.sdk_budget.source(1)
            self.assertEqual(error.exception.reason, 'output_limit')
            self.assertEqual(owner.sdk_budget.source_bytes, 16384)
        job.cleanup()


    def test_actual_128_descriptor_cap_refuses_before_workspace_creation(self):
        owner, sdk, grant, job, parent, _ = self.preparation()
        while True:
            try: owner.open('/dev/null', os.O_RDONLY | os.O_NOFOLLOW)
            except reader.Refusal as error:
                self.assertEqual(error.reason, 'descriptor_limit'); break
        self.assertEqual(diagnostics.BASELINE_FDS + len(owner.fds) + len(owner.scans), 128)
        with os.scandir('/dev/fd') as scan: actual = len(tuple(scan)) - 1
        self.assertLessEqual(actual, 128)
        with patch.object(os, 'mkdir', side_effect=AssertionError('No over-budget mkdir')):
            with self.assertRaises(reader.Refusal) as error: job.prepare()
            self.assertEqual(error.exception.reason, 'descriptor_limit')
        self.expected_uncertain.add(id(owner))
        with self.assertRaises(reader.Refusal) as error: job.cleanup()
        self.assertEqual(error.exception.reason, 'cleanup_uncertain')
        self.assertEqual([p.name for p in parent.iterdir()], ['transport'])
        self.assertFalse(owner.fds); self.assertFalse(owner.scans)


    def test_last_retired_endpoint_stat_retarget_refuses_cleanup_confirmation(self):
        owner, sdk, grant, job, parent, _ = self.preparation()
        job.prepare()
        stat_ = os.stat
        calls = []
        retained = parent.with_name(parent.name + '-last-held')
        def retarget(name, *args, **kwargs):
            try: return stat_(name, *args, **kwargs)
            except FileNotFoundError:
                if name == grant._child and kwargs.get('dir_fd') == grant.fd and job._removed:
                    calls.append(True)
                    if len(calls) == 6:
                        parent.rename(retained)
                        parent.mkdir(mode=0o700)
                        (parent / 'foreign').write_bytes(b'keep')
                raise
        self.expected_uncertain.add(id(owner))
        with patch.object(os, 'stat', retarget):
            with self.assertRaises(reader.Refusal) as error: job.cleanup()
        self.assertEqual(error.exception.reason, 'cleanup_uncertain')
        self.assertEqual(len(calls), 6)
        self.assertEqual((parent / 'foreign').read_bytes(), b'keep')
        self.assertEqual((retained / 'transport').read_bytes(), b'caller-owned transport')
        self.assertFalse(owner.fds)

@unittest.skipUnless(sys.platform == 'darwin', 'Mac retained bootstrap identity')
class BootstrapSnapshotTests(unittest.TestCase):
    setUp = SdkAcquisitionTests.setUp
    make_sdk = SdkAcquisitionTests.make_sdk
    sdk_wire = SdkAcquisitionTests.sdk_wire
    names = ('imported_linked_dart_diagnostics.py', 'imported_linked_commit_edit_comparison.py',
             'imported_linked_commit_copy_recheck.py', 'prepare_self_candidate.py')

    def fixture_launch(self):
        self.case = getattr(self, 'case', 0) + 1
        root = self.fixture.f.base / ('bootstrap-' + str(self.case))
        root.mkdir(mode=0o700)
        sources = {}
        for name in self.names:
            body = Path(__file__).with_name(name).read_bytes()
            (root / name).write_bytes(body)
            sources[name] = body
        raw = reader.canonical(self.sdk_wire()).encode('utf-8')
        (root / 'request.json').write_bytes(raw)
        info = root.stat()
        context = dict(version=1, scope='asg-linked-sdk-bootstrap-launch', root=str(root),
            device=info.st_dev, inode=info.st_ino, nonce='a' * 32,
            request_sha256=hashlib.sha256(raw).hexdigest(), request_byte_length=len(raw),
            assets=[dict(name=name, byte_length=len(body), sha256=hashlib.sha256(body).hexdigest())
                    for name, body in sources.items()], budget_ms=30000)
        return root, context

    def run_launch(self, root, context, *, stage=None, mutate=None, raw_context=None, nonce=None, digest=None):
        import builtins
        import signal
        code = (Path(__file__).parents[1] / 'lib/services/imported_linked_dart_bootstrap_entry.dart').read_text()
        code = code.split("r'''", 1)[1].rsplit("'''", 1)[0]
        namespace = {'__name__': 'asg_inline_test'}
        handler, dispatched, loaded, opened = [], [], [], []
        output, errors = io.StringIO(), io.StringIO()
        exec_, compile_, open_, read_ = builtins.exec, builtins.compile, os.open, os.read
        close_, fstat_, link_, unlink_, dup_ = os.close, os.fstat, os.link, os.unlink, os.dup
        previous = {name: module for name, module in sys.modules.items() if name.startswith('asg_snapshot_')}
        def event(name):
            if mutate is not None: mutate(name, namespace)
            if name == stage: handler[0](signal.SIGTERM, None)
        def install(sig, callback):
            handler.append(callback)
            event('handler')
        def opening(name, flags, *args, **kwargs):
            if namespace.get('_candidate', [None])[0] is not None:
                if name in (*self.names, 'request.json', 'sdk-session') or str(name).startswith(str(root)):
                    producer = namespace.get('_producer')
                    owner = getattr(producer, 'owner', None)
                    parent = kwargs.get('dir_fd')
                    allowed = (name in (*self.names, 'request.json', 'sdk-session')
                        and owner is not None and parent in owner.fds
                        and not flags & (os.O_WRONLY | os.O_RDWR | os.O_CREAT | os.O_TRUNC)
                        and reader.signature(os.fstat(parent))[:2] ==
                            (context['device'], context['inode']))
                    if not allowed: raise AssertionError('No bootstrap code/request path fallback')
            result = open_(name, flags, *args, **kwargs)
            opened.append((name, result))
            event('open:' + str(name))
            return result
        def reading(fd, count):
            value = read_(fd, count)
            name = next((str(name) for name, held in reversed(opened) if held == fd), '')
            event('read:' + name)
            if namespace.get('_candidate', [None])[0] is not None and name in (*self.names, 'request.json', 'sdk-session'):
                event('transport-read:' + name)
            return value
        def duplicating(fd):
            producer = namespace.get('_producer')
            if producer is not None and fd == namespace.get('_root') and producer.owner is not None:
                event('transport-dup-before')
                value = dup_(fd)
                namespace['_test_owned_duplicate'] = value
                event('transport-dup-after')
                return value
            return dup_(fd)
        def closing(fd):
            name = next((str(name) for name, held in reversed(opened) if held == fd), '')
            event('close-before:' + name)
            producer = namespace.get('_producer')
            owner = getattr(producer, 'owner', None)
            transport = getattr(owner, '_bootstrap_transport', None)
            owned_transport = transport is not None and fd == transport.fd
            if owned_transport: event('transport-owned-close-before')
            if name == str(root): event('root-close-before')
            result = close_(fd)
            event('close-after:' + name)
            if owned_transport: event('transport-owned-close-after')
            if name == str(root): event('root-close-after')
            return result
        def identity(fd):
            if namespace.get('_fds', {}).get(fd, 'missing') is None:
                name = next((str(name) for name, held in reversed(opened) if held == fd), '')
                event('acquired-fstat:' + name)
            producer = namespace.get('_producer')
            owner = getattr(producer, 'owner', None)
            if (owner is not None and fd == namespace.get('_test_owned_duplicate')
                    and owner.fds.get(fd, 'missing') is None):
                event('transport-acquired-fstat')
            return fstat_(fd)
        def linking(*args, **kwargs):
            event('link-before')
            value = link_(*args, **kwargs)
            event('link-after')
            return value
        def unlinking(*args, **kwargs):
            event('unlink-before')
            value = unlink_(*args, **kwargs)
            event('unlink-after')
            return value
        def compiling(source, filename, *args, **kwargs):
            if str(filename).startswith('<asg-snapshot:'):
                event('compile:' + str(filename))
            return compile_(source, filename, *args, **kwargs)
        def executing(source, globals_=None, locals_=None):
            filename = getattr(source, 'co_filename', '')
            snapshot = str(filename).startswith('<asg-snapshot:')
            if snapshot: event('exec-before:' + filename)
            result = exec_(source, globals_, locals_)
            if snapshot:
                loaded.append(filename)
                module = sys.modules[globals_['__name__']]
                if hasattr(module, '_bundled'):
                    module._bundled = lambda *a, **k: (_ for _ in ()).throw(AssertionError('No path fallback'))
                if globals_['__name__'] == 'asg_snapshot_imported_linked_dart_diagnostics':
                    runner = module.run_sdk_review_snapshot
                    def dispatch(*args, **kwargs):
                        event('dispatch')
                        dispatched.append(True)
                        return runner(*args, **kwargs)
                    module.run_sdk_review_snapshot = dispatch
                event('exec-after:' + filename)
            return result
        try:
            with patch.object(sys, 'argv', ['-c', raw_context if raw_context is not None else reader.canonical(context),
                         nonce if nonce is not None else context['nonce'],
                         digest if digest is not None else context['request_sha256']]), \
                 patch.object(signal, 'signal', install), patch.object(os, 'setsid'), \
                 patch.object(sys, 'stdout', output), patch.object(sys, 'stderr', errors), \
                 patch.object(os, 'open', opening), patch.object(os, 'read', reading), \
                 patch.object(os, 'close', closing), patch.object(os, 'fstat', identity), patch.object(os, 'dup', duplicating), \
                 patch.object(os, 'link', linking), patch.object(os, 'unlink', unlinking), \
                 patch.object(builtins, 'compile', compiling), patch.object(builtins, 'exec', executing):
                with self.assertRaises(SystemExit) as exit_: exec_(code, namespace)
            self.assertEqual(len(handler), 1, 'Sticky bridge must never be replaced by a module/runner')
            return exit_.exception.code, output.getvalue(), errors.getvalue(), namespace, dispatched, loaded
        finally:
            for name in tuple(sys.modules):
                if name.startswith('asg_snapshot_'): del sys.modules[name]
            sys.modules.update(previous)

    def test_actual_four_modules_review_from_snapshots_with_every_path_fallback_forbidden(self):
        root, context = self.fixture_launch()
        before = {str(p): p.read_bytes() for p in self.fixture.f.base.rglob('*') if p.is_file()}
        code, output, errors, state, dispatched, loaded = self.run_launch(root, context)
        self.assertEqual((code, errors), (0, ''))
        self.assertEqual(json.loads(output)['status'], 'reviewed')
        self.assertEqual(len(loaded), 4); self.assertEqual(dispatched, [True])
        self.assertFalse(state['_fds']); self.assertFalse(state['_uncertain'])
        after = {str(p): p.read_bytes() for p in self.fixture.f.base.rglob('*') if p.is_file()}
        after.pop(str(root / 'sdk-session'))
        self.assertEqual(after, before)

    def test_each_captured_file_link_size_truncate_and_change_refuses_before_marker_or_exec(self):
        for name in ('request.json', *self.names):
            for fault in ('symlink', 'hardlink', 'directory', 'oversize', 'truncate', 'changed-read'):
                with self.subTest(name=name, fault=fault):
                    root, context = self.fixture_launch()
                    file = root / name
                    external = self.fixture.f.base / ('target-' + str(self.case))
                    retained_body = file.read_bytes()
                    external.write_bytes(retained_body)
                    if fault == 'symlink': file.unlink(); file.symlink_to(external)
                    elif fault == 'hardlink': file.unlink(); os.link(external, file)
                    elif fault == 'directory': file.unlink(); file.mkdir()
                    elif fault == 'oversize': file.write_bytes(file.read_bytes() + b'x')
                    elif fault == 'truncate': file.write_bytes(file.read_bytes()[:-1])
                    fired = []
                    def mutate(event, state):
                        if fault == 'changed-read' and event == 'read:' + name and not fired:
                            fired.append(True)
                            body = file.read_bytes()
                            file.write_bytes(body[:-1] + bytes([body[-1] ^ 1]))
                    code, output, errors, state, dispatched, loaded = self.run_launch(root, context, mutate=mutate)
                    self.assertEqual(code, 2); self.assertEqual(output, '')
                    self.assertFalse(dispatched); self.assertFalse(loaded)
                    self.assertFalse((root / 'sdk-session').exists()); self.assertFalse(state['_fds'])
                    self.assertEqual(external.read_bytes(), retained_body)

    def test_stop_every_capture_compile_exec_and_candidate_handoff(self):
        stages = ['handler', 'root-close-before', 'root-close-after', 'dispatch']
        stages += ['read:' + name for name in ('request.json', *self.names)]
        stages += [prefix + '<asg-snapshot:' + name[:-3] + '>'
                   for name in self.names for prefix in ('compile:', 'exec-before:', 'exec-after:')]
        for stage in stages:
            with self.subTest(stage=stage):
                root, context = self.fixture_launch()
                code, output, errors, state, dispatched, loaded = self.run_launch(root, context, stage=stage)
                self.assertEqual(code, 2)
                if output: self.assertEqual(json.loads(output)['reason'], 'stopped')
                self.assertTrue(state['_stopped'][0]); self.assertFalse(state['_fds'])
                if state['_candidate'][0] is not None:
                    self.assertTrue(state['_candidate'][0]._stop_requested)
                if stage not in ('dispatch', 'root-close-before', 'root-close-after'): self.assertFalse(dispatched)

    def test_original_root_retarget_and_wrong_context_never_creates_marker(self):
        for fault in ('identity', 'nonce', 'hash', 'budget', 'unknown', 'retarget'):
            root, context = self.fixture_launch()
            if fault == 'identity': context['inode'] += 1
            elif fault == 'nonce': context['nonce'] = '0' * 32
            elif fault == 'hash': context['request_sha256'] = '0' * 64
            elif fault == 'budget': context['budget_ms'] = True
            elif fault == 'unknown': context['extra'] = True
            moved = root.with_name(root.name + '-held')
            fired = []
            def mutate(event, state):
                if fault == 'retarget' and event == 'read:request.json' and not fired:
                    fired.append(True); root.rename(moved); root.mkdir(mode=0o700)
                    (root / 'foreign').write_bytes(b'keep')
            code, output, errors, state, dispatched, loaded = self.run_launch(root, context, mutate=mutate)
            self.assertEqual((code, output), (2, '')); self.assertFalse(dispatched); self.assertFalse(loaded)
            self.assertFalse((root / 'sdk-session').exists()); self.assertFalse(state['_fds'])
            if fault == 'retarget': self.assertEqual((root / 'foreign').read_bytes(), b'keep')



    def test_each_capture_acquired_identity_read_and_unknown_close_failure(self):
        for name in ('request.json', *self.names):
            for phase in ('acquired-fstat:', 'read:', 'close-after:'):
                with self.subTest(name=name, phase=phase):
                    root, context = self.fixture_launch()
                    fired = []
                    def mutate(event, state):
                        if event == phase + name and not fired:
                            fired.append(True)
                            raise OSError('injected capture phase fault')
                    code, output, errors, state, dispatched, loaded = self.run_launch(root, context, mutate=mutate)
                    self.assertTrue(fired); self.assertEqual(code, 2); self.assertEqual(output, '')
                    self.assertFalse(dispatched); self.assertFalse(loaded); self.assertFalse(state['_fds'])
                    self.assertFalse((root / 'sdk-session').exists())
                    if phase != 'read:':
                        self.assertTrue(state['_uncertain'])
                        self.assertEqual(errors, 'Linked SDK bootstrap cleanup uncertain.\n')

    def test_marker_original_inode_checks_preserve_replacements_each_transition(self):
        for phase in ('close-after:sdk-session.pending', 'link-after', 'unlink-after'):
            with self.subTest(phase=phase):
                root, context = self.fixture_launch()
                fired = []
                victim = root / ('sdk-session' if phase == 'unlink-after' else 'sdk-session.pending')
                def mutate(event, state):
                    if event == phase and not fired:
                        fired.append(True)
                        victim.unlink()
                        victim.write_bytes(b'foreign marker preserved')
                code, output, errors, state, dispatched, loaded = self.run_launch(root, context, mutate=mutate)
                self.assertTrue(fired); self.assertEqual((code, output), (2, ''))
                self.assertEqual(errors, 'Linked SDK bootstrap cleanup uncertain.\n')
                self.assertEqual(victim.read_bytes(), b'foreign marker preserved')
                self.assertFalse(dispatched); self.assertFalse(loaded); self.assertFalse(state['_fds'])

    def test_deadline_and_postcapture_transport_change_use_original_snapshots_only(self):
        root, context = self.fixture_launch()
        fired = []
        def changed(event, state):
            if event == 'compile:<asg-snapshot:imported_linked_dart_diagnostics>' and not fired:
                fired.append(True)
                (root / 'request.json').write_bytes(b'changed after capture')
                (root / self.names[1]).write_bytes(b'raise AssertionError("NEVER EXECUTE")')
        code, output, errors, state, dispatched, loaded = self.run_launch(root, context, mutate=changed)
        self.assertEqual((code, errors), (2, ''))
        self.assertEqual(json.loads(output)['reason'], 'input_changed')
        self.assertTrue(fired); self.assertEqual(len(loaded), 4)
        # This is snapshot continuity only. Native postchecks MUST reject these
        # changed transport files, despite this worker using trusted originals.
        root, context = self.fixture_launch()
        def expired(event, state):
            if event == 'read:request.json': state['_deadline'] = 0
        code, output, errors, state, dispatched, loaded = self.run_launch(root, context, mutate=expired)
        self.assertEqual((code, output), (2, '')); self.assertFalse(loaded)
        self.assertFalse((root / 'sdk-session').exists()); self.assertFalse(state['_fds'])


    def test_context_exact_schema_and_independent_launch_bindings_before_any_open(self):
        root, context = self.fixture_launch()
        raw = reader.canonical(context)
        variants = [raw + '\n', raw.replace('{', '{"version":1,', 1),
                    json.dumps(context, indent=2), reader.canonical(dict(reversed(list(context.items())))),
                    'x' * 8193]
        for key, value in (('version', True), ('device', True), ('inode', 0), ('root', '/a/../b'),
                           ('request_byte_length', 65537), ('budget_ms', 0)):
            variants.append(reader.canonical({**context, key: value}))
        for key, value in (('name', 'foreign.py'), ('byte_length', True), ('byte_length', 1048577),
                           ('sha256', 'BAD'), ('extra', 'unexpected')):
            rows = [dict(row) for row in context['assets']]
            rows[0][key] = value
            variants.append(reader.canonical({**context, 'assets': rows}))
        for supplied in variants:
            code, output, errors, state, dispatched, loaded = self.run_launch(root, context, raw_context=supplied)
            self.assertEqual((code, output), (2, '')); self.assertFalse(dispatched); self.assertFalse(loaded)
            self.assertFalse((root / 'sdk-session').exists()); self.assertFalse(state['_fds'])
        for override in ({'nonce': 'b' * 32}, {'digest': 'c' * 64}):
            code, output, errors, state, dispatched, loaded = self.run_launch(root, context, **override)
            self.assertEqual((code, output), (2, '')); self.assertFalse(loaded)
            self.assertFalse((root / 'sdk-session').exists())


    def test_sdk_launch_rejects_cross_mode_and_malformed_labels_before_open(self):
        root, context = self.fixture_launch()
        variants = [
            {**context, 'scope': 'asg-linked-analysis-bootstrap-launch'},
            {**context, 'scope': context['scope'] + '\n'},
            {**context, 'mode': 'analysis'},
        ]
        for suffix in ('\n', '\r', '\r\n', '\u2028', '\u2029', ' ', '\x00'):
            for key in ('nonce', 'request_sha256'):
                variants.append({**context, key: context[key] + suffix})
                midpoint = len(context[key]) // 2
                variants.append({**context, key: context[key][:midpoint] + suffix + context[key][midpoint:]})
        for variant in variants:
            with self.subTest(scope=variant['scope'], nonce=variant['nonce'],
                              digest=variant['request_sha256'], mode=variant.get('mode')):
                opened = []
                def observed(event, state):
                    if event.startswith('open:'):
                        opened.append(event)
                # Pass matching argv labels: lexical refusal cannot rely only on
                # disagreement between the context and separate launch arguments.
                code, output, errors, state, dispatched, loaded = self.run_launch(
                    root, variant, mutate=observed)
                self.assertEqual((code, output), (2, ''))
                self.assertFalse(opened)
                self.assertFalse(dispatched)
                self.assertFalse(loaded)
                self.assertFalse(state['_fds'])
                self.assertFalse((root / 'sdk-session').exists())


    def test_utf8_privacy_and_literal_root_guards_before_markers_or_modules(self):
        for name in ('request.json', *self.names):
            with self.subTest(utf8=name):
                root, context = self.fixture_launch()
                body = (root / name).read_bytes()
                changed = b'\xff' + body[1:]
                (root / name).write_bytes(changed)
                digest = hashlib.sha256(changed).hexdigest()
                if name == 'request.json': context['request_sha256'] = digest
                else:
                    for row in context['assets']:
                        if row['name'] == name: row['sha256'] = digest
                code, output, errors, state, dispatched, loaded = self.run_launch(root, context)
                self.assertEqual((code, output), (2, '')); self.assertFalse(loaded)
                self.assertFalse((root / 'sdk-session').exists()); self.assertFalse(state['_fds'])
        for fault in ('privacy', 'case-alias'):
            root, context = self.fixture_launch()
            if fault == 'privacy': root.chmod(0o755)
            else: context['root'] = str(root.with_name(root.name.upper()))
            code, output, errors, state, dispatched, loaded = self.run_launch(root, context)
            self.assertEqual((code, output), (2, '')); self.assertFalse(loaded)
            self.assertFalse((root / 'sdk-session').exists()); self.assertFalse(state['_fds'])


    def test_actual_startup_headroom_boundary_and_unknown_inventory_close(self):
        def census():
            with os.scandir('/dev/fd') as scan: return len(tuple(scan)) - 1
        baseline = census()
        held = []
        try:
            for _ in range(15 - baseline): held.append(os.open('/dev/null', os.O_RDONLY))
            root, context = self.fixture_launch()
            code, output, errors, state, dispatched, loaded = self.run_launch(root, context)
            self.assertEqual((code, errors), (0, ''))
            self.assertEqual(json.loads(output)['status'], 'reviewed')
            held.append(os.open('/dev/null', os.O_RDONLY))
            root, context = self.fixture_launch()
            code, output, errors, state, dispatched, loaded = self.run_launch(root, context)
            self.assertEqual((code, errors), (2, ''))
            self.assertEqual(json.loads(output)['reason'], 'descriptor_limit')
            self.assertTrue(state['_producer'].retired); self.assertFalse(state['_fds'])
            held.append(os.open('/dev/null', os.O_RDONLY))
            root, context = self.fixture_launch()
            code, output, errors, state, dispatched, loaded = self.run_launch(root, context)
            self.assertEqual((code, output), (2, '')); self.assertFalse(loaded)
            self.assertFalse((root / 'sdk-session').exists()); self.assertFalse(state['_fds'])
        finally:
            for fd in held: os.close(fd)
        self.assertEqual(census(), baseline)
        root, context = self.fixture_launch()
        scandir = os.scandir
        calls = []
        class UnknownClose:
            def __init__(self, scan): self.scan = scan
            def __iter__(self): return iter(self.scan)
            def close(self):
                self.scan.close()
                calls.append(True)
                if len(calls) == 1: raise OSError('closed with unknown acknowledgement')
        with patch.object(os, 'scandir', side_effect=lambda path: UnknownClose(scandir(path))):
            code, output, errors, state, dispatched, loaded = self.run_launch(root, context)
        self.assertEqual((code, output), (2, ''))
        self.assertEqual(errors, 'Linked SDK bootstrap cleanup uncertain.\n')
        self.assertFalse(loaded); self.assertFalse((root / 'sdk-session').exists())
        self.assertEqual(census(), baseline)


class ReplyCapacityTests(unittest.TestCase):
    def test_exact_canonical_capacity_without_reply_packet_serialization(self):
        for value in (None, True, False, 0, -12345, '', 'é😀\n\t"\\', [], [None, 'x'],
                      {'first': '😀', 'second': None, 'flags': [False, 123]}):
            expected = len(reader.canonical(value).encode('utf-8'))
            with patch.object(reader, 'canonical', side_effect=AssertionError('No reply serialization')):
                self.assertEqual(diagnostics._canonical_capacity(value), expected)

@unittest.skipUnless(sys.platform == 'darwin', 'Mac retained transport')
class OwnedTransportTests(unittest.TestCase):
    setUp = BootstrapSnapshotTests.setUp
    make_sdk = BootstrapSnapshotTests.make_sdk
    sdk_wire = BootstrapSnapshotTests.sdk_wire
    fixture_launch = BootstrapSnapshotTests.fixture_launch
    run_launch = BootstrapSnapshotTests.run_launch
    names = BootstrapSnapshotTests.names

    def test_actual_producer_is_same_owner_readset_not_workspace_grant(self):
        root, context = self.fixture_launch()
        code, output, errors, state, dispatched, loaded = self.run_launch(root, context)
        self.assertEqual((code, errors), (0, ''))
        value = json.loads(output)
        self.assertEqual(value['status'], 'reviewed')
        producer = state['_producer']; owner = producer.owner
        self.assertTrue(producer.retired); self.assertTrue(owner._closed)
        self.assertFalse(owner.fds); self.assertFalse(owner.scans); self.assertFalse(state['_fds'])
        self.assertIsNone(state['_root'])
        self.assertIs(owner._bootstrap_transport.owner, owner)
        self.assertIsNone(owner._bootstrap_grant); self.assertIsNone(owner._workspace_manager)
        self.assertGreater(value['read_bytes'], 111)
        self.assertLessEqual(value['descriptor_peak'], 128)
        self.assertEqual(set(p.name for p in root.iterdir()), {*self.names, 'request.json', 'sdk-session'})
        self.assertFalse((root / 'asg-linked-workspace').exists())

    def test_reply_serialization_waits_for_both_cleanup_domains_even_on_early_failures(self):
        for mode in ('success', 'constructor', 'diagnostic', 'invalid'):
            with self.subTest(mode=mode):
                root, context = self.fixture_launch()
                if mode == 'diagnostic':
                    reviewed = self.sdk_wire()
                    data = dict(version=1, scope='imported-linked-dart-diagnostics-request',
                        diagnostics_profile=diagnostics.PROFILE, sdk_review_request=reader.canonical(reviewed),
                        sdk_review_receipt_sha256='d' * 64,
                        sdk_identity=reader.canonical(dict(root=str(self.sdk), version='3.10.0',
                            runtime_sha256='a'*64, analyzer_sha256='b'*64,
                            library_manifest_sha256='c'*64, library_files=1, library_bytes=0)),
                        replacement=(self.fixture.copy / 'lib/main.dart').read_bytes().decode(), run_id='f'*32,
                        source_verified=False, project_verified=False, mutation_authorized=False, execution_authorized=False)
                    body = reader.canonical(data).encode()
                elif mode == 'invalid': body = b'{'
                else: body = (root / 'request.json').read_bytes()
                (root / 'request.json').write_bytes(body)
                context['request_byte_length'] = len(body); context['request_sha256'] = hashlib.sha256(body).hexdigest()
                serializations = []
                def mutate(event, state):
                    if event == 'exec-after:<asg-snapshot:imported_linked_dart_diagnostics>' and mode == 'constructor':
                        module = sys.modules['asg_snapshot_imported_linked_dart_diagnostics']
                        def factory(*args):
                            class Refused:
                                def __init__(self, *args):
                                    raise sys.modules['asg_snapshot_imported_linked_commit_copy_recheck'].Refusal('unsupported_host')
                            return Refused
                        module.acquisition_owner_class = factory
                    if event == 'exec-after:<asg-snapshot:imported_linked_commit_copy_recheck>':
                        module = sys.modules['asg_snapshot_imported_linked_commit_copy_recheck']
                        canonical = module.canonical
                        def checked(value):
                            if isinstance(value, dict) and value.get('scope') in (
                                    'imported-linked-dart-sdk-review', 'imported-linked-dart-diagnostics'):
                                producer = state['_producer']
                                self.assertTrue(producer.retired)
                                if producer.owner is not None:
                                    self.assertTrue(producer.owner._closed)
                                    self.assertFalse(producer.owner.fds); self.assertFalse(producer.owner.scans)
                                serializations.append(True)
                            return canonical(value)
                        module.canonical = checked
                code, output, errors, state, dispatched, loaded = self.run_launch(root, context, mutate=mutate)
                self.assertTrue(state['_producer'].retired); self.assertFalse(state['_fds'])
                if mode == 'invalid': self.assertEqual(output, '')
                else:
                    self.assertTrue(serializations)
                    self.assertEqual(json.loads(output)['status'], 'reviewed' if mode == 'success' else 'refused' if mode == 'constructor' else 'unavailable')

    def test_foreign_original_reuse_before_and_between_validation_duplicate_preserved(self):
        for phase in ('dispatch', 'transport-dup-before'):
            with self.subTest(phase=phase):
                root, context = self.fixture_launch()
                foreign = self.fixture.f.base / ('foreign-' + str(self.case))
                foreign.write_bytes(b'foreign descriptor remains owned by harness')
                held, fired = [], []
                def mutate(event, state):
                    if event == phase and not fired:
                        fired.append(True)
                        original = state['_root']
                        os.close(original)
                        value = os.open(foreign, os.O_RDONLY)
                        self.assertEqual(value, original); held.append(value)
                try:
                    code, output, errors, state, dispatched, loaded = self.run_launch(root, context, mutate=mutate)
                    self.assertEqual(code, 2); self.assertTrue(fired)
                    self.assertTrue(os.fstat(held[0])); self.assertFalse(state['_fds'])
                    self.assertIsNone(state['_root']); self.assertTrue(state['_quarantined'])
                    self.assertEqual(json.loads(output)['reason'], 'cleanup_uncertain')
                    self.assertTrue(state['_producer'].owner._closed)
                    self.assertNotIn(held[0], state['_producer'].owner.fds)
                finally:
                    for fd in held: os.close(fd)

    def test_duplicate_registration_and_original_retirement_unknown_close_dominates(self):
        for phase in ('transport-acquired-fstat', 'root-close-before', 'root-close-after'):
            root, context = self.fixture_launch()
            fired = []
            def mutate(event, state):
                if event == phase and not fired:
                    fired.append(True); raise OSError('unknown transfer operation')
            code, output, errors, state, dispatched, loaded = self.run_launch(root, context, mutate=mutate)
            self.assertTrue(fired); self.assertEqual(code, 2)
            self.assertEqual(json.loads(output)['reason'], 'cleanup_uncertain')
            self.assertFalse(state['_fds']); self.assertTrue(state['_producer'].retired)
            self.assertTrue(state['_producer'].owner.uncertain)
            self.assertFalse(state['_producer'].owner.fds)

    def test_stop_and_deadline_during_duplicate_retirement_and_final_checks(self):
        for phase in ('transport-dup-before', 'transport-dup-after', 'transport-acquired-fstat',
                      'root-close-before', 'root-close-after'):
            for signal in ('stop', 'deadline'):
                root, context = self.fixture_launch()
                fired = []
                def mutate(event, state):
                    if event == phase and not fired:
                        fired.append(True)
                        if signal == 'stop': state['_stop'](None, None)
                        else:
                            state['_deadline'] = 0
                            state['_producer'].owner.deadline = 0
                code, output, errors, state, dispatched, loaded = self.run_launch(root, context, mutate=mutate)
                self.assertTrue(fired); self.assertEqual(code, 2)
                if output: self.assertEqual(json.loads(output)['reason'], 'stopped' if signal == 'stop' else 'deadline')
                self.assertFalse(state['_fds']); self.assertFalse(state['_producer'].owner.fds)
                self.assertTrue(state['_producer'].retired)

    def test_oneuse_copied_callback_wrong_owner_and_launch_binding(self):
        for mode in ('copied', 'wrong-owner', 'raw', 'nonce'):
            root, context = self.fixture_launch()
            outcomes = []
            def mutate(event, state):
                if event != 'dispatch': return
                producer = state['_producer']
                bind, adopt = producer.bind, producer.adopt
                if mode == 'nonce': state['_context']['nonce'] = 'b' * 32
                elif mode == 'raw':
                    producer.bind = lambda owner, raw, *args: bind(owner, raw + ' ', *args)
                else:
                    def bound(owner, *args):
                        result = bind(owner, *args)
                        if mode == 'wrong-owner':
                            try: producer.adopt(object())
                            except Exception as error: outcomes.append(str(error))
                            else: self.fail('Wrong owner accepted')
                        return result
                    producer.bind = bound
                    if mode == 'copied':
                        def adopted(owner):
                            result = adopt(owner)
                            import copy
                            try: copy.copy(adopt)(owner)
                            except Exception as error: outcomes.append(str(error))
                            else: self.fail('Copied callback reused')
                            return result
                        producer.adopt = adopted
            code, output, errors, state, dispatched, loaded = self.run_launch(root, context, mutate=mutate)
            self.assertEqual(code, 0 if mode in ('copied', 'wrong-owner') else 2)
            self.assertTrue(state['_producer'].retired); self.assertFalse(state['_fds'])
            if mode in ('copied', 'wrong-owner'): self.assertEqual(outcomes, ['invalid_output'])
            else: self.assertEqual(json.loads(output)['reason'], 'invalid_output')

    def test_exact_original_catalog_data_session_and_global_ordering(self):
        for mode in ('add', 'remove', 'hardlink', 'request', 'session', 'late-copy'):
            root, context = self.fixture_launch()
            fired = []
            def mutate(event, state):
                if mode != 'late-copy' and event == 'transport-dup-before' and not fired:
                    fired.append(True)
                    if mode == 'add': (root / 'foreign').write_bytes(b'preserve')
                    elif mode == 'remove': (root / 'request.json').unlink()
                    elif mode == 'hardlink': os.link(root / self.names[1], root / 'linked')
                    elif mode == 'request': (root / 'request.json').write_bytes(b'changed')
                    else: (root / 'sdk-session').write_bytes(b'changed')
                if mode == 'late-copy' and event == 'transport-read:sdk-session' and not fired:
                    fired.append(True)
                    (self.fixture.f.copy / 'data.bin').write_bytes(b'changed during transport body phase')
            code, output, errors, state, dispatched, loaded = self.run_launch(root, context, mutate=mutate)
            self.assertTrue(fired); self.assertEqual(code, 2)
            self.assertEqual(json.loads(output)['reason'], 'input_changed')
            self.assertFalse(state['_fds']); self.assertFalse(state['_producer'].owner.fds)
            if mode == 'add': self.assertEqual((root / 'foreign').read_bytes(), b'preserve')



    def test_rejected_transport_precedes_sdk_payload_acquisition(self):
        for fault in ('catalog', 'raw', 'duplicate'):
            root, context = self.fixture_launch()
            reads, fired, duplicate_fault = [], [], []
            def mutate(event, state):
                if event == 'exec-after:<asg-snapshot:imported_linked_dart_diagnostics>':
                    module = sys.modules['asg_snapshot_imported_linked_dart_diagnostics']
                    acquire = module.SdkAcquisition.acquire_readonly
                    def payload(value): reads.append(True); return acquire(value)
                    module.SdkAcquisition.acquire_readonly = payload
                if event == 'dispatch' and not fired:
                    fired.append(True)
                    if fault == 'catalog': (root / 'foreign').write_bytes(b'keep')
                    elif fault == 'raw':
                        producer = state['_producer']; bind = producer.bind
                        producer.bind = lambda owner, raw, *args: bind(owner, raw + ' ', *args)
                if fault == 'duplicate' and event == 'transport-acquired-fstat' and not duplicate_fault:
                    duplicate_fault.append(True)
                    raise OSError('owned duplicate unknown before SDK payload')
            code, output, errors, state, dispatched, loaded = self.run_launch(root, context, mutate=mutate)
            self.assertEqual(code, 2); self.assertFalse(reads)
            self.assertTrue(state['_producer'].retired)
            self.assertFalse(state['_fds']); self.assertFalse(state['_producer'].owner.fds if state['_producer'].owner else {})


    def test_mutation_during_owned_cleanup_and_duplicate_close_unknown_clear_facts(self):
        for mode in ('transport-mutation', 'duplicate-close'):
            root, context = self.fixture_launch()
            fired = []
            def mutate(event, state):
                producer = state.get('_producer')
                owner = getattr(producer, 'owner', None)
                if owner is None or not owner._closed or fired: return
                if mode == 'transport-mutation' and event.startswith('close-before:'):
                    fired.append(True)
                    (root / 'request.json').write_bytes(b'changed DURING descriptor cleanup')
                if mode == 'duplicate-close' and event == 'transport-owned-close-after':
                    fired.append(True); raise OSError('owned duplicate close acknowledgement unknown')
            code, output, errors, state, dispatched, loaded = self.run_launch(root, context, mutate=mutate)
            self.assertTrue(fired); self.assertEqual(code, 2)
            value = json.loads(output)
            self.assertEqual(value['reason'], 'cleanup_uncertain')
            for field in ('sdk_identity', 'descriptor_peak', 'read_bytes', 'metadata_bytes'): self.assertIsNone(value[field])
            self.assertFalse(state['_fds']); self.assertFalse(state['_producer'].owner.fds)
            if mode == 'transport-mutation':
                self.assertEqual((root / 'request.json').read_bytes(), b'changed DURING descriptor cleanup')

    def test_both_same_owner_capacity_points_refuse_without_sdk_payload(self):
        for target in (112, 111):
            root, context = self.fixture_launch()
            peaks, reads = [], []
            def mutate(event, state):
                if event == 'exec-after:<asg-snapshot:imported_linked_dart_diagnostics>':
                    module = sys.modules['asg_snapshot_imported_linked_dart_diagnostics']
                    acquire = module.SdkAcquisition.acquire_readonly
                    def payload(value): reads.append(True); return acquire(value)
                    module.SdkAcquisition.acquire_readonly = payload
                if event == 'dispatch':
                    producer = state['_producer']; bind = producer.bind
                    def filled(owner, *args):
                        bind(owner, *args)
                        while len(owner.fds) < target: owner.dup(state['_root'])
                        peaks.append(16 + len(owner.fds))
                    producer.bind = filled
            code, output, errors, state, dispatched, loaded = self.run_launch(root, context, mutate=mutate)
            self.assertEqual((code, errors), (2, ''))
            self.assertEqual(json.loads(output)['reason'], 'descriptor_limit')
            self.assertEqual(peaks, [16 + target]); self.assertFalse(reads)
            self.assertTrue(state['_producer'].retired); self.assertFalse(state['_fds'])
            self.assertEqual(state['_producer'].owner.peak, 128)
            self.assertFalse(state['_producer'].owner.fds)


    def test_final_transport_body_phase_rejects_every_original_entry_change(self):
        for name in (*self.names, 'request.json', 'sdk-session'):
            for fault in ('rewrite', 'replace', 'hardlink'):
                with self.subTest(name=name, fault=fault):
                    root, context = self.fixture_launch()
                    final_phase, fired = [], []
                    def mutate(event, state):
                        if event == 'dispatch':
                            producer = state['_producer']; adopt = producer.adopt
                            def adopted(owner):
                                value = adopt(owner); catalogs = value.verify_catalogs; phases = []
                                def checked():
                                    phases.append(True)
                                    if len(phases) == 2: final_phase.append(True)
                                    return catalogs()
                                value.verify_catalogs = checked
                                return value
                            producer.adopt = adopted
                        if final_phase and event == 'transport-read:' + name and not fired:
                            fired.append(True); target = root / name
                            if fault == 'rewrite': target.write_bytes(b'changed during FINAL body work')
                            elif fault == 'replace':
                                target.rename(root / (name + '.held'))
                                target.write_bytes(b'foreign replacement preserved')
                            else: os.link(target, self.fixture.f.base / ('final-link-' + str(self.case)))
                    code, output, errors, state, dispatched, loaded = self.run_launch(root, context, mutate=mutate)
                    self.assertTrue(fired); self.assertEqual(code, 2)
                    self.assertEqual(json.loads(output)['reason'], 'cleanup_uncertain')
                    for field in ('sdk_identity', 'descriptor_peak', 'read_bytes', 'metadata_bytes'):
                        self.assertIsNone(json.loads(output)[field])
                    self.assertFalse(state['_fds']); self.assertFalse(state['_producer'].owner.fds)
                    if fault == 'replace': self.assertEqual((root / name).read_bytes(), b'foreign replacement preserved')

    def test_module_frame_failure_and_unused_original_unknown_close_are_drained(self):
        for close_fault in (False, True):
            root, context = self.fixture_launch()
            fired = []
            def mutate(event, state):
                if event == 'dispatch': state['modules'].pop('imported_linked_commit_copy_recheck')
                if close_fault and event == 'root-close-after' and not fired:
                    fired.append(True); raise OSError('unused original close acknowledgement unknown')
            code, output, errors, state, dispatched, loaded = self.run_launch(root, context, mutate=mutate)
            self.assertEqual((code, output), (2, ''))
            self.assertTrue(state['_producer'].retired); self.assertFalse(state['_fds']); self.assertIsNone(state['_root'])
            if close_fault: self.assertEqual(errors, 'Linked SDK bootstrap cleanup uncertain.\n')


    def test_retained_transport_drains_last_after_later_owned_acquisition(self):
        root, context = self.fixture_launch()
        extra, changed = [], []
        def mutate(event, state):
            producer = state.get('_producer'); owner = getattr(producer, 'owner', None)
            if owner is None: return
            if (event == 'transport-read:sdk-session' and owner._bootstrap_transport is not None
                    and not extra):
                extra.append(owner.open('/dev/null', os.O_RDONLY | os.O_NOFOLLOW))
                self.assertGreater(list(owner.fds).index(extra[0]),
                                   list(owner.fds).index(owner._bootstrap_transport.fd))
            if event == 'close-before:/dev/null' and owner._closed and not changed:
                changed.append(True)
                (root / 'request.json').write_bytes(b'changed while later owned FD drains')
        code, output, errors, state, dispatched, loaded = self.run_launch(root, context, mutate=mutate)
        self.assertTrue(extra); self.assertTrue(changed)
        self.assertEqual(code, 2)
        value = json.loads(output)
        self.assertEqual(value['reason'], 'cleanup_uncertain')
        for name in ('sdk_identity', 'descriptor_peak', 'read_bytes', 'metadata_bytes'): self.assertIsNone(value[name])
        self.assertFalse(state['_fds']); self.assertFalse(state['_producer'].owner.fds)
        self.assertIsNone(state['_root'])
        self.assertEqual((root / 'request.json').read_bytes(), b'changed while later owned FD drains')

if __name__ == '__main__':
    unittest.main()

# SPDX-License-Identifier: MPL-2.0
# Copyright 2026 Arpit Sinha
"""Bounded read-only linked SDK review transport; analysis remains unavailable.

Readsets retain original identity snapshots and share one acquisition owner.
The fixed CLI accepts canonical SDK-review or diagnostic packets. SDK review
reads identity labels only; diagnostic packets refuse before SDK access or
staging. Neither this helper nor a saved receipt establishes consent, SDK trust,
project verification or analyzer execution authority.
"""
import hashlib
import json
import os
import re
import stat
import sys
import time
from types import MappingProxyType
from typing import Callable, Protocol


class ReadsetFence(Protocol):
    def verify_catalogs(self) -> None: ...
    def verify_entries(self) -> None: ...
    def verify_root_metadata(self) -> None: ...


def fence_readsets(
    readsets: tuple[ReadsetFence, ...],
    *,
    check: Callable[[], None],
    verify_endpoints: Callable[[], None],
) -> None:
    """Fence both copies and installed SDK, optionally including its private clone.

    Group-wide phases prevent later SDK catalog/entry observations from escaping
    earlier copy-entry/root checks. The owner supplies literal-root, runtime,
    privacy and pending-marker validation after every root metadata fence. It
    remains responsible for confirmed cleanup and any result serialization.
    """
    if type(readsets) is not tuple or not 3 <= len(readsets) <= 4:
        raise ValueError('Invalid internal linked diagnostics readsets.')
    check()
    for verify in ('verify_catalogs', 'verify_entries', 'verify_root_metadata'):
        for readset in readsets:
            check()
            getattr(readset, verify)()
    check()
    verify_endpoints()
    check()


BASELINE_FDS = 16
DESCRIPTORS = 128
CATALOG_ENTRIES = 4096
LIBRARY_FILES = 2048
FILE_BYTES = 32 * 1024 * 1024
LIBRARY_BYTES = 128 * 1024 * 1024
METADATA_BYTES = 16 * 1024 * 1024
SDK_READ_BYTES = 1024 * 1024 * 1024
SDK_NAME = re.compile(rb'[A-Za-z0-9_. @+()\-]{1,128}')


class AcquisitionBudget:
    """Conservative helper-only counters shared by every SDK readset in a job."""
    def __init__(self, refusal):
        self.refusal = refusal
        self.metadata_bytes = 0
        self.read_bytes = 0

    def metadata(self, count):
        if type(count) is not int or count < 0 or count > METADATA_BYTES - self.metadata_bytes:
            raise self.refusal('output_limit')
        self.metadata_bytes += count

    def read(self, count):
        if type(count) is not int or count < 0 or count > SDK_READ_BYTES - self.read_bytes:
            raise self.refusal('output_limit')
        self.read_bytes += count


def _record_bytes(value):
    return len(json.dumps(value, ensure_ascii=True, separators=(',', ':')).encode('ascii'))


def _runtime_descriptors():
    # The inventory scanner has one temporary descriptor of its own. Bound the
    # inventory before retaining any entries; its caller has not acquired roots.
    count = 0
    with os.scandir('/dev/fd') as scan:
        for _ in scan:
            count += 1
            if count > BASELINE_FDS + 1:
                return BASELINE_FDS + 1
    return max(0, count - 1)


def acquisition_owner_class(comparison, reader):
    """Extend a live comparison's ownership; never execute run_comparison here."""
    class AcquisitionOwner(comparison.observer_class(reader)):
        def __init__(self, data, candidate):
            if sys.platform != 'darwin':
                raise reader.Refusal('unsupported_host')
            try:
                data = comparison.request(comparison.canonical(data), reader)
            except (ValueError, TypeError, UnicodeError):
                raise reader.Refusal('invalid_output') from None
            super().__init__(data, candidate)
            if _runtime_descriptors() > BASELINE_FDS:
                raise reader.Refusal('descriptor_limit')
            self.sdk_budget = AcquisitionBudget(reader.Refusal)
            self.sdk_reader = reader
            self.peak = BASELINE_FDS
            self._sdk_copy_records = None
            self._copy_fences = None
            self._copies_matching = False
            self._copy_started = False
            self._closed = False

        def check(self):
            if self.uncertain:
                raise reader.Refusal('cleanup_uncertain')
            if self._closed:
                raise reader.Refusal('invalid_output')
            super().check()

        def reserve(self):
            self.check()
            used = BASELINE_FDS + len(self.fds) + len(self.scans)
            if used >= DESCRIPTORS:
                raise reader.Refusal('descriptor_limit')
            self.peak = max(self.peak, used + 1)

        def account_copy_records(self):
            # Existing copy records already have their own natural bounds. Charge
            # them before SDK retention and freeze their set membership: later
            # walks cannot silently recapture the approved original baselines.
            records = tuple((id(g), tuple(id(s) for s in g['sets'])) for g in self.groups)
            if self._sdk_copy_records is not None:
                if records != self._sdk_copy_records:
                    raise reader.Refusal('input_changed')
                return
            if len(self.groups) != 2 or any(not g['sets'] for g in self.groups):
                raise reader.Refusal('invalid_output')
            charge = 1024 * 1024  # Reserved bounded scratch for copy catalogs.
            for group in self.groups:
                for entries, catalogs in group['sets']:
                    for name, signature in entries.items():
                        charge += _record_bytes([name.decode('ascii'), signature])
                    for name, (signature, names) in catalogs.items():
                        charge += _record_bytes([name.decode('ascii'), signature,
                                                [n.decode('ascii') for n in names]])
            self.sdk_budget.metadata(charge)
            self._sdk_copy_records = records

        def acquire_copies_readonly(self):
            self.check()
            if self._copy_started:
                raise reader.Refusal('invalid_output')
            self._copy_started = True
            self.acquire()
            actual = [self.group_walk(group) for group in self.groups]
            self.validate_all()
            captures = [self.capture(group) for group in self.groups]
            self.validate_all()
            _, matching = self.classify(actual, [item[1] for item in captures],
                                        [item[0] for item in captures])
            if not matching:
                raise reader.Refusal('input_changed')
            self.account_copy_records()
            self._copy_fences = tuple(CopyReadset(self, group) for group in self.groups)
            self._copies_matching = True

        def verify_copies_before_sdk(self):
            self.check()
            if not self._copies_matching:
                raise reader.Refusal('invalid_output')
            for phase in ('verify_catalogs', 'verify_entries', 'verify_root_metadata'):
                for readset in self._copy_fences:
                    self.check()
                    getattr(readset, phase)()
            self.verify_endpoints()

        def verify_endpoints(self):
            self.check()
            self.account_copy_records()
            for path, held, identity in self.roots:
                fd = self.directory(path)
                try:
                    if (reader.signature(os.fstat(fd))[:2] != identity
                            or reader.signature(os.fstat(held))[:2] != identity
                            or self.held_path(held) != path):
                        raise reader.Refusal('input_changed')
                finally:
                    self.close(fd)
            if self.runtime() != self.runtime_identity:
                raise reader.Refusal('input_changed')
            if any(os.fstat(fd).st_mode & 0o077 for fd in self.runs):
                raise reader.Refusal('input_changed')
            self.markers_all()
            self.check()

        def fence(self, *sdk_readsets):
            self.check()
            if (not self._copies_matching or not 1 <= len(sdk_readsets) <= 2
                    or any(not isinstance(sdk, SdkAcquisition) or sdk.owner is not self
                           for sdk in sdk_readsets)):
                raise reader.Refusal('invalid_output')
            fence_readsets(self._copy_fences + sdk_readsets, check=self.check,
                           verify_endpoints=self.verify_endpoints)

        def finish_cleanup(self):
            # Stop must not prevent cleanup, and one failure cannot abandon the
            # remaining acquisitions. Unknown closure keeps ownership uncertain.
            self._closed = True
            for scan in tuple(self.scans):
                try:
                    self.close_scan(scan)
                except BaseException:
                    self.uncertain = True
            for fd in tuple(self.fds):
                try:
                    self.close(fd)
                except BaseException:
                    self.uncertain = True
            if self.uncertain or self.fds or self.scans:
                raise reader.Refusal('cleanup_uncertain')

    return AcquisitionOwner


class CopyReadset:
    """Frozen original copy baselines adapted into the global SDK fence phases."""
    def __init__(self, owner, group):
        self.owner, self.reader = owner, owner.sdk_reader
        self.fd, self.path = group['fd'], group['path']
        self.identity = self.reader.signature(os.fstat(self.fd))[:2]
        records = []
        for entries, catalogs in group['sets']:
            for relative, value in entries.items():
                owner.sdk_budget.metadata(_record_bytes([relative.decode('ascii'), value]))
            for relative, (signature, names) in catalogs.items():
                owner.sdk_budget.metadata(_record_bytes([relative.decode('ascii'), signature,
                                                        [name.decode('ascii') for name in names]]))
            records.append((MappingProxyType(dict(entries)), MappingProxyType({
                relative: (tuple(signature), tuple(names))
                for relative, (signature, names) in catalogs.items()})))
        self.records = tuple(records)

    def check(self):
        self.owner.check()
        self.owner.account_copy_records()
        if (self.fd not in self.owner.fds
                or self.reader.signature(os.fstat(self.fd))[:2] != self.identity
                or self.owner.held_path(self.fd) != self.path):
            raise self.reader.Refusal('input_changed')

    def entry(self, relative, directory=False):
        self.check()
        return self.owner.group_entry({'fd': self.fd}, relative, directory)

    def verify_catalogs(self):
        for _, catalogs in self.records:
            for relative, expected in catalogs.items():
                fd = self.entry(relative, True)
                try:
                    signature, names = self.owner.catalog(fd)
                    if (signature, tuple(names)) != expected:
                        raise self.reader.Refusal('input_changed')
                finally:
                    self.owner.close(fd)

    def verify_entries(self):
        for entries, _ in self.records:
            for relative, expected in entries.items():
                fd = self.entry(relative)
                try:
                    if self.reader.signature(os.fstat(fd)) != expected:
                        raise self.reader.Refusal('input_changed')
                finally:
                    self.owner.close(fd)

    def verify_root_metadata(self):
        for _, catalogs in self.records:
            for relative, (expected, _) in catalogs.items():
                fd = self.entry(relative, True)
                try:
                    if self.reader.signature(os.fstat(fd)) != expected:
                        raise self.reader.Refusal('input_changed')
                finally:
                    self.owner.close(fd)


def _sdk_path(value, reader):
    return reader.path(value) and not any(part.casefold().endswith('.xpc') for part in value.split('/'))


class SdkAcquisition:
    """Owned read-only SDK sample and original readsets; no copy or process API.

    Returned labels are provisional samples, not receipts, trust or consent.
    The caller must complete composite copy/SDK fences, endpoint validation and
    confirmed owner cleanup before serializing any eventual external result.
    """
    def __init__(self, owner, sdk_root):
        self.owner = owner
        self.reader = owner.sdk_reader
        self.budget = owner.sdk_budget
        owner.check()
        owner.account_copy_records()
        if not owner._copies_matching:
            self.fail('invalid_output')
        owner.verify_copies_before_sdk()
        if not _sdk_path(sdk_root, self.reader):
            self.fail('invalid_output')
        for path, _, _ in owner.roots:
            if self.reader.overlaps(sdk_root, path):
                self.fail('invalid_output')
        for path in (owner.intent['python'], owner.runtime_identity[0]):
            if self.reader.overlaps(sdk_root, path):
                self.fail('invalid_output')
        self.budget.metadata(len(sdk_root.encode('utf-8')) * 6 + 256)
        self.root = sdk_root
        others = [fd for _, fd, _ in owner.roots]
        self.root_fd = owner.pin(sdk_root)
        owner.disjoint(self.root_fd, others)
        self._root_identity = self.reader.signature(os.fstat(self.root_fd))[:2]
        self._catalogs = {}
        self._entries = {}
        self._catalog_entries = 0
        self._library_files = self._library_bytes = 0
        self._sample = None
        self._started = False

    def fail(self, reason):
        raise self.reader.Refusal(reason)

    def check(self):
        self.owner.check()
        self.owner.account_copy_records()
        if (self.root_fd not in self.owner.fds
                or self.reader.signature(os.fstat(self.root_fd))[:2] != self._root_identity
                or self.owner.held_path(self.root_fd) != self.root):
            self.fail('input_changed')

    def _open(self, relative, directory=False):
        self.check()
        fd = self.owner.dup(self.root_fd)
        try:
            parts = relative.split(b'/') if relative else ()
            prefix = b''
            for index, part in enumerate(parts):
                self.check()
                flags = os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK
                if directory or index < len(parts) - 1:
                    flags |= os.O_DIRECTORY
                child = self.owner.open(part, flags, fd)
                self.owner.close(fd)
                fd = child
                prefix = prefix + (b'/' if prefix else b'') + part
                if prefix in self._entries and self.reader.signature(os.fstat(fd)) != self._entries[prefix]:
                    self.fail('input_changed')
            if directory and not stat.S_ISDIR(os.fstat(fd).st_mode):
                self.fail('input_changed')
            return fd
        except BaseException:
            if fd in self.owner.fds:
                self.owner.close(fd)
            raise

    def _remember(self, relative, info):
        signature = self.reader.signature(info)
        if relative in self._entries:
            if self._entries[relative] != signature:
                self.fail('input_changed')
            return
        self.budget.metadata(_record_bytes([relative.decode('ascii'), signature]))
        self._entries[relative] = signature

    def _catalog(self, fd, relative, acquiring):
        self.check()
        before = self.reader.signature(os.fstat(fd))
        self.owner.reserve()
        scan = os.scandir(fd)
        self.owner.scans.add(scan)
        names, seen = [], set()
        try:
            for entry in scan:
                self.check()
                name = os.fsencode(entry.name)
                if acquiring:
                    self._catalog_entries += 1
                    if self._catalog_entries > CATALOG_ENTRIES:
                        self.fail('output_limit')
                elif len(names) >= len(self._catalogs[relative][1]):
                    self.fail('input_changed')
                if (not SDK_NAME.fullmatch(name) or name.lower() in (b'.', b'..', b'.git')
                        or name.lower() in seen):
                    self.fail('invalid_output')
                self.budget.metadata(_record_bytes(name.decode('ascii')))
                seen.add(name.lower())
                names.append(name)
        finally:
            self.owner.close_scan(scan)
        if self.reader.signature(os.fstat(fd)) != before:
            self.fail('input_changed')
        names.sort()
        result = before, tuple(names)
        if acquiring:
            self.budget.metadata(_record_bytes([relative.decode('ascii'), before]))
            self._catalogs[relative] = result
        return result

    def _directory_catalog(self, relative, required=()):
        fd = self._open(relative, True)
        try:
            self._remember(relative, os.fstat(fd))
            _, names = self._catalog(fd, relative, True)
            if any(name not in names for name in required):
                self.fail('invalid_output')
            return names
        finally:
            self.owner.close(fd)

    def _file(self, relative, limit, executable=False, capture=False):
        fd = self._open(relative)
        try:
            self.check()
            info = os.fstat(fd)
            if (not stat.S_ISREG(info.st_mode) or info.st_nlink != 1
                    or not 0 <= info.st_size <= limit
                    or executable and (not info.st_size or not info.st_mode & 0o111)):
                self.fail('invalid_output')
            self._remember(relative, info)
            digest, total, body = hashlib.sha256(), 0, bytearray()
            while total < info.st_size:
                self.check()
                count = min(65536, info.st_size - total)
                self.budget.read(count)
                part = os.read(fd, count)
                if not part:
                    self.fail('input_changed')
                digest.update(part)
                total += len(part)
                if capture:
                    body.extend(part)
            if total != info.st_size or self.reader.signature(os.fstat(fd)) != self._entries[relative]:
                self.fail('input_changed')
            return digest.hexdigest(), total, bytes(body)
        finally:
            self.owner.close(fd)

    def acquire_readonly(self):
        self.check()
        if self._started:
            self.fail('invalid_output')
        self._started = True
        self._directory_catalog(b'', (b'bin', b'lib', b'version'))
        self._directory_catalog(b'bin', (b'dartaotruntime', b'snapshots'))
        self._directory_catalog(b'bin/snapshots', (b'analysis_server_aot.dart.snapshot',))
        runtime, _, _ = self._file(b'bin/dartaotruntime', FILE_BYTES, executable=True)
        analyzer, _, _ = self._file(b'bin/snapshots/analysis_server_aot.dart.snapshot', FILE_BYTES)
        _, _, version = self._file(b'version', 256, capture=True)
        version = version.decode('ascii').strip()
        if len(version) > 128 or re.fullmatch(r'[0-9]+\.[0-9]+\.[0-9]+(?:[-+][A-Za-z0-9.\-]+)?', version, re.ASCII) is None:
            self.fail('invalid_output')
        manifest = hashlib.sha256(b'ASG Dart SDK libraries v1\0')

        def visit(relative, level):
            if level > 16:
                self.fail('invalid_output')
            names = self._directory_catalog(relative)
            for name in names:
                self.check()
                child = relative + b'/' + name
                fd = self._open(child)
                try:
                    info = os.fstat(fd)
                    self._remember(child, info)
                finally:
                    self.owner.close(fd)
                library_relative = child[len(b'lib/'):]
                if stat.S_ISDIR(info.st_mode):
                    manifest.update(b'D' + library_relative + b'\0')
                    visit(child, level + 1)
                elif stat.S_ISREG(info.st_mode) and info.st_nlink == 1:
                    self._library_files += 1
                    if self._library_files > LIBRARY_FILES or info.st_size > LIBRARY_BYTES - self._library_bytes:
                        self.fail('output_limit')
                    digest, size, _ = self._file(child, FILE_BYTES)
                    self._library_bytes += size
                    manifest.update(b'F' + library_relative + b'\0' + bytes.fromhex(digest))
                else:
                    self.fail('invalid_output')

        visit(b'lib', 1)
        if not self._library_files:
            self.fail('invalid_output')
        self._sample = dict(root=self.root, version=version, runtime_sha256=runtime,
                            analyzer_sha256=analyzer, library_manifest_sha256=manifest.hexdigest(),
                            library_files=self._library_files, library_bytes=self._library_bytes)
        return dict(self._sample)

    def verify_catalogs(self):
        self.check()
        if self._sample is None:
            self.fail('invalid_output')
        for relative, expected in self._catalogs.items():
            fd = self._open(relative, True)
            try:
                if self._catalog(fd, relative, False) != expected:
                    self.fail('input_changed')
            finally:
                self.owner.close(fd)

    def verify_entries(self):
        self.check()
        if self._sample is None:
            self.fail('invalid_output')
        for relative, expected in self._entries.items():
            fd = self._open(relative)
            try:
                if self.reader.signature(os.fstat(fd)) != expected:
                    self.fail('input_changed')
            finally:
                self.owner.close(fd)

    def verify_root_metadata(self):
        self.check()
        if self._sample is None:
            self.fail('invalid_output')
        for relative, (expected, _) in self._catalogs.items():
            fd = self._open(relative, True)
            try:
                if self.reader.signature(os.fstat(fd)) != expected:
                    self.fail('input_changed')
            finally:
                self.owner.close(fd)


PROFILE = 'explicit-linked-isolated-dart-diagnostics-v1'
REQUEST_LIMIT = 65536
RECEIPT_LIMIT = 32768
SDK_REVIEW_KEYS = ('version', 'scope', 'diagnostics_profile', 'comparison_request',
                   'comparison_receipt_sha256', 'sdk_root', 'review_id',
                   'source_verified', 'mutation_authorized', 'execution_authorized')
SDK_IDENTITY_KEYS = ('root', 'version', 'runtime_sha256', 'analyzer_sha256',
                     'library_manifest_sha256', 'library_files', 'library_bytes')
REFUSAL_REASONS = frozenset(('unavailable', 'unsupported_host', 'input_changed',
    'invalid_output', 'pending_copy', 'descriptor_limit', 'output_limit', 'stopped',
    'deadline', 'cleanup_uncertain', 'protocol', 'unsupported_sdk'))


def sdk_review_binding(data, compared, digest):
    return dict(version=1, scope='imported-linked-dart-sdk-review', diagnostics_profile=PROFILE,
        request_sha256=digest, review_id=data['review_id'],
        comparison_request_sha256=hashlib.sha256(data['comparison_request'].encode('utf-8')).hexdigest(),
        comparison_receipt_sha256=data['comparison_receipt_sha256'],
        **{key: compared[key] for key in ('root', 'metadata_root', 'common_root', 'python',
            'original_copy', 'proposed_copy', 'copy_history_sha256', 'edit_history_sha256',
            'copy_attempt_id', 'edit_attempt_id')}, sdk_root=data['sdk_root'])


def sdk_review_response(data, compared, digest, reader, *, reason=None, sdk=None, counts=None):
    if reason is not None and reason not in REFUSAL_REASONS:
        raise ValueError('Invalid SDK refusal reason.')
    result = sdk_review_binding(data, compared, digest)
    result.update(status='refused' if reason else 'reviewed', reason=reason,
        sdk_identity=None if reason else sdk,
        descriptor_peak=None if reason else counts['descriptor_peak'],
        read_bytes=None if reason else counts['read_bytes'],
        metadata_bytes=None if reason else counts['metadata_bytes'],
        source_verified=False, project_verified=False, mutation_authorized=False,
        execution_authorized=False, recorded_at=reader.timestamp())
    return result


def sdk_review_request(raw, comparison, reader):
    """Strict supplied-data preflight. It never creates ownership or read consent."""
    if not isinstance(raw, str) or len(raw.encode('utf-8')) > REQUEST_LIMIT:
        raise ValueError('Invalid SDK review request.')
    data = json.loads(raw, object_pairs_hook=reader.unique)
    if (not isinstance(data, dict) or set(data) != set(SDK_REVIEW_KEYS)
            or type(data['version']) is not int or data['version'] != 1
            or data['scope'] != 'imported-linked-dart-sdk-review-request'
            or data['diagnostics_profile'] != PROFILE
            or not isinstance(data['comparison_request'], str)
            or not reader.label(data['comparison_receipt_sha256'], 64)
            or not reader.label(data['review_id'], 32, True)
            or not _sdk_path(data['sdk_root'], reader)
            or any(data[key] is not False for key in ('source_verified', 'mutation_authorized', 'execution_authorized'))):
        raise ValueError('Invalid SDK review request.')
    compared = comparison.request(data['comparison_request'], reader)
    protected = [compared[key] for key in ('root', 'metadata_root', 'common_root', 'python',
        'original_destination', 'original_copy', 'proposed_destination', 'proposed_copy')]
    protected.extend((compared['original_destination'] + '/' + compared['original_run'],
        compared['proposed_destination'] + '/' + compared['proposed_run'],
        os.path.dirname(compared['python'])))
    if any(reader.overlaps(data['sdk_root'], value) for value in protected):
        raise ValueError('Invalid SDK review geometry.')
    canonical = reader.canonical({key: data[key] for key in SDK_REVIEW_KEYS})
    if canonical != raw:
        raise ValueError('Noncanonical SDK review request.')
    digest = hashlib.sha256(raw.encode('utf-8')).hexdigest()
    worst = sdk_review_response(data, compared, digest, reader, reason='cleanup_uncertain')
    worst['recorded_at'] = '9999-12-31T23:59:59.123456Z'
    if len(reader.canonical(worst).encode('utf-8')) > RECEIPT_LIMIT:
        raise ValueError('Insufficient SDK refusal capacity.')
    return data, compared


def _sdk_identity_json(sample, root, reader):
    if (not isinstance(sample, dict) or set(sample) != set(SDK_IDENTITY_KEYS)
            or sample['root'] != root or not isinstance(sample['version'], str)
            or len(sample['version']) > 128
            or re.fullmatch(r'[0-9]+\.[0-9]+\.[0-9]+(?:[-+][A-Za-z0-9.\-]+)?', sample['version'], re.ASCII) is None
            or any(not reader.label(sample[key], 64) for key in SDK_IDENTITY_KEYS[2:5])
            or type(sample['library_files']) is not int or not 1 <= sample['library_files'] <= LIBRARY_FILES
            or type(sample['library_bytes']) is not int or not 0 <= sample['library_bytes'] <= LIBRARY_BYTES):
        raise ValueError('Invalid acquired SDK identity.')
    raw = reader.canonical({key: sample[key] for key in SDK_IDENTITY_KEYS})
    if len(raw.encode('utf-8')) > 8192:
        raise ValueError('SDK identity exceeds its bound.')
    return raw


def _final_sdk_review(value, data, compared, digest, reader, candidate, deadline):
    # Serialization is part of the bounded job. Signals latched there must revoke
    # reviewed facts; confirmed cleanup uncertainty always keeps precedence.
    for _ in range(3):
        payload = reader.canonical(value)
        oversized = len(payload.encode('utf-8')) > RECEIPT_LIMIT
        reason = value['reason']
        if reason != 'cleanup_uncertain':
            if candidate._stop_requested:
                reason = 'stopped'
            elif reason is None and deadline is not None and time.monotonic() >= deadline:
                reason = 'deadline'
        if oversized and reason not in ('cleanup_uncertain', 'stopped', 'deadline'):
            reason = 'output_limit'
        if reason != value['reason'] or oversized:
            value = sdk_review_response(data, compared, digest, reader, reason=reason)
            continue
        return value, payload
    raise ValueError('SDK response could not be finalized within its bound.')


def review_sdk(raw, candidate, comparison, reader, *, deadline=None):
    """Observe a fresh matching pair and SDK, then clear all facts on any refusal.

    The selected SDK is never executed. External SDK labels are constructed only
    after global original-baseline fences AND confirmed whole-owner cleanup.
    Durable current journals and one-use read consent remain the caller's duty.
    """
    data, compared = sdk_review_request(raw, comparison, reader)
    digest = hashlib.sha256(raw.encode('utf-8')).hexdigest()
    owner = None
    sample = counts = None
    reason = None
    try:
        owner = acquisition_owner_class(comparison, reader)(compared, candidate)
        if deadline is not None:
            owner.deadline = min(owner.deadline, deadline)
        owner.acquire_copies_readonly()
        sdk = SdkAcquisition(owner, data['sdk_root'])
        provisional = sdk.acquire_readonly()
        identity = _sdk_identity_json(provisional, data['sdk_root'], reader)
        owner.fence(sdk)
        counts = dict(descriptor_peak=owner.peak, read_bytes=owner.sdk_budget.read_bytes,
                      metadata_bytes=owner.sdk_budget.metadata_bytes)
        candidate_reply = sdk_review_response(data, compared, digest, reader,
                                             sdk=identity, counts=counts)
        if len(reader.canonical(candidate_reply).encode('utf-8')) > RECEIPT_LIMIT:
            raise reader.Refusal('output_limit')
        owner.fence(sdk)
        counts = dict(descriptor_peak=owner.peak, read_bytes=owner.sdk_budget.read_bytes,
                      metadata_bytes=owner.sdk_budget.metadata_bytes)
        sample = identity
    except reader.Refusal as error:
        reason = error.reason if error.reason in REFUSAL_REASONS else 'unavailable'
    except KeyboardInterrupt:
        reason = 'stopped'
    except (OSError, ValueError, TypeError, UnicodeError):
        reason = 'stopped' if candidate._stop_requested else 'invalid_output'
    finally:
        if owner is not None:
            try:
                owner.finish_cleanup()
            except (reader.Refusal, OSError, ValueError, KeyboardInterrupt):
                reason = 'cleanup_uncertain'
        if owner is not None and owner.uncertain:
            reason = 'cleanup_uncertain'
        if reason != 'cleanup_uncertain' and candidate._stop_requested:
            reason = 'stopped'
    if reason is None and owner is not None:
        if time.monotonic() >= owner.deadline:
            reason = 'deadline'
    if reason is None and (sample is None or counts is None):
        reason = 'unavailable'
    value = sdk_review_response(data, compared, digest, reader, reason=reason,
                                sdk=sample, counts=counts)
    value, _ = _final_sdk_review(value, data, compared, digest, reader, candidate,
                                owner.deadline if owner is not None else deadline)
    return value


DIAGNOSTICS_KEYS = ('version', 'scope', 'diagnostics_profile', 'sdk_review_request',
    'sdk_review_receipt_sha256', 'sdk_identity', 'replacement', 'run_id',
    'source_verified', 'project_verified', 'mutation_authorized', 'execution_authorized')


def diagnostics_binding(data, reviewed, compared, digest):
    return dict(version=1, scope='imported-linked-dart-diagnostics', diagnostics_profile=PROFILE,
        request_sha256=digest, run_id=data['run_id'],
        sdk_review_request_sha256=hashlib.sha256(data['sdk_review_request'].encode('utf-8')).hexdigest(),
        sdk_review_receipt_sha256=data['sdk_review_receipt_sha256'],
        comparison_request_sha256=hashlib.sha256(reviewed['comparison_request'].encode('utf-8')).hexdigest(),
        comparison_receipt_sha256=reviewed['comparison_receipt_sha256'],
        **{key: compared[key] for key in ('root', 'metadata_root', 'common_root', 'python',
            'original_copy', 'proposed_copy', 'copy_history_sha256', 'edit_history_sha256',
            'copy_attempt_id', 'edit_attempt_id')},
        sdk_identity_sha256=hashlib.sha256(data['sdk_identity'].encode('utf-8')).hexdigest(),
        selected_path=compared['path'], source_sha256=compared['after_sha256'])


def diagnostics_refusal(data, reviewed, compared, digest, reader, reason='unavailable'):
    if reason not in REFUSAL_REASONS:
        raise ValueError('Invalid diagnostics refusal reason.')
    value = diagnostics_binding(data, reviewed, compared, digest)
    value.update(status='stopped' if reason == 'stopped' else 'unavailable', reason=reason,
        protocol_version=None, diagnostics=[], source_verified=False, project_verified=False,
        mutation_authorized=False, execution_authorized=False, recorded_at=reader.timestamp())
    return value


def diagnostics_request(raw, comparison, reader):
    """Validate labels/exact selected bytes only; never stage or run an analyzer."""
    if not isinstance(raw, str) or len(raw.encode('utf-8')) > REQUEST_LIMIT:
        raise ValueError('Invalid linked diagnostics request.')
    data = json.loads(raw, object_pairs_hook=reader.unique)
    if (not isinstance(data, dict) or set(data) != set(DIAGNOSTICS_KEYS)
            or type(data['version']) is not int or data['version'] != 1
            or data['scope'] != 'imported-linked-dart-diagnostics-request'
            or data['diagnostics_profile'] != PROFILE
            or any(not isinstance(data[key], str) for key in
                   ('sdk_review_request', 'sdk_review_receipt_sha256', 'sdk_identity', 'replacement', 'run_id'))
            or not reader.label(data['sdk_review_receipt_sha256'], 64)
            or not reader.label(data['run_id'], 32, True)
            or any(data[key] is not False for key in
                   ('source_verified', 'project_verified', 'mutation_authorized', 'execution_authorized'))):
        raise ValueError('Invalid linked diagnostics request.')
    reviewed, compared = sdk_review_request(data['sdk_review_request'], comparison, reader)
    if len(data['sdk_identity'].encode('utf-8')) > 8192:
        raise ValueError('SDK identity exceeds its bound.')
    sdk = json.loads(data['sdk_identity'], object_pairs_hook=reader.unique)
    if _sdk_identity_json(sdk, reviewed['sdk_root'], reader) != data['sdk_identity']:
        raise ValueError('Noncanonical SDK identity.')
    selected = data['replacement'].encode('utf-8')
    if (len(selected) > 16384 or len(selected) != compared['after_byte_length']
            or hashlib.sha256(selected).hexdigest() != compared['after_sha256']):
        raise ValueError('Selected text identity changed.')
    if reader.canonical({key: data[key] for key in DIAGNOSTICS_KEYS}) != raw:
        raise ValueError('Noncanonical linked diagnostics request.')
    digest = hashlib.sha256(raw.encode('utf-8')).hexdigest()
    worst = diagnostics_refusal(data, reviewed, compared, digest, reader, 'cleanup_uncertain')
    worst['recorded_at'] = '9999-12-31T23:59:59.123456Z'
    if len(reader.canonical(worst).encode('utf-8')) > RECEIPT_LIMIT:
        raise ValueError('Insufficient diagnostics refusal capacity.')
    return data, reviewed, compared, sdk


def refuse_unadmitted_diagnostics(raw, comparison, reader):
    """Explicit fail-closed placeholder until separate native admission is proved."""
    data, reviewed, compared, _ = diagnostics_request(raw, comparison, reader)
    return diagnostics_refusal(data, reviewed, compared,
        hashlib.sha256(raw.encode('utf-8')).hexdigest(), reader)


_BUNDLED = frozenset(('imported_linked_commit_edit_comparison',
                      'imported_linked_commit_copy_recheck', 'prepare_self_candidate'))


def _bundled(name):
    if name not in _BUNDLED:
        raise ValueError('Unsupported fixed helper dependency.')
    import importlib.util
    from pathlib import Path
    location = Path(__file__).with_name(name + '.py')
    spec = importlib.util.spec_from_file_location('asg_linked_diagnostics_' + name, location)
    module = importlib.util.module_from_spec(spec)
    sys.modules[spec.name] = module
    spec.loader.exec_module(module)
    return module


def main(argv):
    """Fixed SDK-review transport only; diagnostic execution is still unavailable."""
    try:
        deadline = time.monotonic() + 30
        if len(argv) != 1:
            raise ValueError('Invalid helper arguments.')
        os.umask(0o077)
        fd = os.open(argv[0], os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
        try:
            before = os.fstat(fd)
            if not stat.S_ISREG(before.st_mode) or before.st_nlink != 1 or before.st_size > REQUEST_LIMIT:
                raise ValueError('Invalid request file.')
            raw = os.read(fd, REQUEST_LIMIT + 1).decode('utf-8')
            after = os.fstat(fd)
            facts = lambda info: (info.st_dev, info.st_ino, info.st_mode, info.st_nlink,
                                  info.st_size, info.st_mtime_ns, info.st_ctime_ns)
            if len(raw.encode('utf-8')) != before.st_size or facts(before) != facts(after):
                raise ValueError('Request file changed.')
        finally:
            os.close(fd)
        comparison = _bundled('imported_linked_commit_edit_comparison')
        reader = _bundled('imported_linked_commit_copy_recheck')
        candidate = _bundled('prepare_self_candidate')
        import signal
        signal.signal(signal.SIGTERM, candidate.request_stop)
        peek = json.loads(raw, object_pairs_hook=reader.unique)
        if isinstance(peek, dict) and peek.get('scope') == 'imported-linked-dart-sdk-review-request':
            data, compared = sdk_review_request(raw, comparison, reader)
            value = review_sdk(raw, candidate, comparison, reader, deadline=deadline)
            value, payload = _final_sdk_review(value, data, compared,
                hashlib.sha256(raw.encode('utf-8')).hexdigest(), reader, candidate, deadline)
        else:
            value = refuse_unadmitted_diagnostics(raw, comparison, reader)
            payload = reader.canonical(value)
            if len(payload.encode('utf-8')) > RECEIPT_LIMIT:
                raise ValueError('Unbounded helper response.')
        sys.stdout.write(payload)
        return 0 if value['status'] == 'reviewed' else 2
    except (OSError, ValueError, TypeError, UnicodeError, RecursionError):
        sys.stderr.write('Linked SDK review unavailable.\n')
        return 2


if __name__ == '__main__':
    raise SystemExit(main(sys.argv[1:]))

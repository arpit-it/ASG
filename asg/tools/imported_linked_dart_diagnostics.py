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
        self.write_bytes = 0
        self.source_bytes = 0

    def metadata(self, count):
        if type(count) is not int or count < 0 or count > METADATA_BYTES - self.metadata_bytes:
            raise self.refusal('output_limit')
        self.metadata_bytes += count

    def read(self, count):
        if type(count) is not int or count < 0 or count > SDK_READ_BYTES - self.read_bytes:
            raise self.refusal('output_limit')
        self.read_bytes += count

    def write(self, count):
        if type(count) is not int or count < 0 or count > SDK_WRITE_BYTES - self.write_bytes:
            raise self.refusal('output_limit')
        self.write_bytes += count

    def source(self, count):
        if type(count) is not int or count < 0 or count > 16384 - self.source_bytes:
            raise self.refusal('output_limit')
        self.source_bytes += count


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
            self._job_scratch = []
            self._bootstrap_grant = self._workspace_manager = None
            self._bootstrap_transport = None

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
            if self._bootstrap_transport is not None:
                self._bootstrap_transport.check()
            for grant in self._job_scratch:
                grant.verify(catalog=False)
            if self._bootstrap_grant is not None:
                self._bootstrap_grant.verify(catalog=False)
            self.check()

        def fence(self, *sdk_readsets):
            self.check()
            if (not self._copies_matching or not 1 <= len(sdk_readsets) <= 2
                    or any(not isinstance(sdk, SdkAcquisition) or sdk.owner is not self
                           for sdk in sdk_readsets)):
                raise reader.Refusal('invalid_output')
            if self._workspace_manager is not None:
                sdk_readsets = sdk_readsets[:-1] + (_WorkspaceComposite(
                    sdk_readsets[-1], self._workspace_manager),)
            if self._bootstrap_transport is not None:
                sdk_readsets = sdk_readsets[:-1] + (_TransportComposite(
                    sdk_readsets[-1], self._bootstrap_transport),)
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
            transport = self._bootstrap_transport
            draining = list(self.fds)
            # Retain transport continuity through EVERY other owned close, not
            # merely through the insertion order of today's acquisitions.
            if transport is not None and transport.fd in self.fds:
                draining.remove(transport.fd)
                draining.append(transport.fd)
            for fd in draining:
                if transport is not None and transport.fd in self.fds and not self.uncertain:
                    try: transport.cleanup_check()
                    except BaseException: self.uncertain = True
                try:
                    self.close(fd)
                except BaseException:
                    self.uncertain = True
            if self.uncertain or self.fds or self.scans:
                raise reader.Refusal('cleanup_uncertain')

    return AcquisitionOwner


class _TransportComposite:
    """Transport body work precedes the COMPLETE global entry-signature pass."""
    def __init__(self, sdk, transport):
        self.sdk, self.transport = sdk, transport

    def verify_catalogs(self):
        self.sdk.verify_catalogs()
        self.transport.verify_catalogs()

    def verify_entries(self):
        self.sdk.verify_entries()
        self.transport.verify_entries()

    def verify_root_metadata(self):
        self.sdk.verify_root_metadata()
        self.transport.verify_root_metadata()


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
    """Read-only SDK sample and original readsets; no process API.

    Internal staging uses an explicit caller-owned output role subclass; ordinary
    construction always pins a protected input and never adopts writable output.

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


SDK_WRITE_BYTES = 192 * 1024 * 1024 + 256
_SCRATCH_GRANT = object()


class OwnedJobScratchGrant:
    """Trusted caller capability, NEVER deserialized or inferred from a path.

    Only ASG job setup which CREATED and still OWNS this scratch may call this
    constructor. The registered descriptor and expected (device, inode) establish
    continuity, not provenance: a private empty directory is not ownership proof.
    No current CLI/host creates this capability. It owns only a fresh SDK child,
    not the caller's parent or its pre-existing entries. Cleanup is terminal for
    the preparation owner, and provides no crash/session/group cleanup proof.
    """
    _role = 'sdk'

    def __init__(self, owner, *, held_fd, path, expected_identity):
        owner.check()
        # One output role per owner keeps the existing original+clone pair
        # bounded. Failed preparations cannot obtain a reset/replacement grant.
        if (self._role == 'sdk' and owner._job_scratch
                or self._role == 'bootstrap' and owner._bootstrap_grant is not None):
            raise owner.sdk_reader.Refusal('invalid_output')
        self.owner, self.reader = owner, owner.sdk_reader
        if (held_fd not in owner.fds or not _sdk_path(path, self.reader)
                or type(expected_identity) is not tuple or len(expected_identity) != 2
                or any(type(value) is not int for value in expected_identity)):
            raise self.reader.Refusal('invalid_output')
        info = os.fstat(held_fd)
        if (not stat.S_ISDIR(info.st_mode) or info.st_mode & 0o077
                or self.reader.signature(info)[:2] != expected_identity
                or owner.held_path(held_fd) != path):
            raise self.reader.Refusal('input_changed')
        protected = [item[0] for item in owner.roots]
        protected += [owner.intent['python'], os.path.dirname(owner.intent['python']),
                      owner.runtime_identity[0], os.path.dirname(owner.runtime_identity[0])]
        if any(self.reader.overlaps(path, other) for other in protected):
            raise self.reader.Refusal('invalid_output')
        owner.disjoint(held_fd, [item[1] for item in owner.roots])
        self.path, self.identity = path, expected_identity
        self.fd = owner.dup(held_fd)
        self._token, self._terminal = _SCRATCH_GRANT, False
        self._child = None
        self._records = {}
        self._retirements = []
        self._parent_names = self._names(self.fd, cleanup=False)
        self._parent_signature = self.reader.signature(os.fstat(self.fd))
        owner.sdk_budget.metadata(len(path.encode('utf-8')) * 6 + 256)
        if self._role == 'bootstrap': owner._bootstrap_grant = self
        else: owner._job_scratch.append(self)
        self.verify()

    def _reserve_cleanup(self):
        # Output-only acquisitions keep the SAME ledger, even after Stop. Never
        # clear cancellation, deadlines or uncertainty to reopen source inputs.
        if self.owner.uncertain or self.owner._closed:
            raise self.reader.Refusal('cleanup_uncertain')
        used = BASELINE_FDS + len(self.owner.fds) + len(self.owner.scans)
        if used >= DESCRIPTORS:
            raise self.reader.Refusal('cleanup_uncertain')
        self.owner.peak = max(self.owner.peak, used + 1)

    def _names(self, fd, *, cleanup):
        if cleanup:
            self._reserve_cleanup()
        else:
            self.owner.reserve()
        scan = os.scandir(fd)
        self.owner.scans.add(scan)
        names = []
        try:
            for entry in scan:
                if not cleanup:
                    self.owner.check()
                if len(names) >= CATALOG_ENTRIES:
                    raise self.reader.Refusal('output_limit')
                name = os.fsencode(entry.name)
                self.owner.sdk_budget.metadata(len(name) + 64)
                names.append(name)
        finally:
            self.owner.close_scan(scan)
        return tuple(sorted(names))

    def verify(self, *, catalog=True):
        self.owner.check()
        if self._terminal or self._token is not _SCRATCH_GRANT:
            raise self.reader.Refusal('invalid_output')
        protected = [item[0] for item in self.owner.roots]
        protected += [self.owner.intent['python'], os.path.dirname(self.owner.intent['python']),
                      self.owner.runtime_identity[0], os.path.dirname(self.owner.runtime_identity[0])]
        if any(self.reader.overlaps(self.path, path) for path in protected):
            raise self.reader.Refusal('input_changed')
        self._parent_check(cleanup=False, catalog=catalog)

    def _parent_check(self, *, cleanup, catalog=True):
        if (self.fd not in self.owner.fds
                or self.reader.signature(os.fstat(self.fd))[:2] != self.identity
                or os.fstat(self.fd).st_mode & 0o077
                or self.reader.signature(os.fstat(self.fd)) != self._parent_signature
                or self.owner.held_path(self.fd) != self.path):
            raise self.reader.Refusal('input_changed')
        # F_GETPATH is checked on the held parent, not a resolved/adopted alias.
        expected = self._parent_names + (() if self._child is None else (self._child,))
        if catalog and self._names(self.fd, cleanup=cleanup) != tuple(sorted(expected)):
            raise self.reader.Refusal('input_changed')
        if self._child is not None:
            actual = os.stat(self._child, dir_fd=self.fd, follow_symlinks=False)
            if self.reader.signature(actual)[:2] != self._records[b''][:2]:
                raise self.reader.Refusal('input_changed')
        if self.reader.signature(os.fstat(self.fd)) != self._parent_signature:
            raise self.reader.Refusal('input_changed')

    def _output_open(self, relative, *, cleanup=False, directory=True):
        if cleanup:
            self._reserve_cleanup()
            fd = self.owner.acquired(os.dup(self.fd))
        else:
            self.verify()
            fd = self.owner.dup(self.fd)
        try:
            parts = (self._child,) + (() if not relative else tuple(relative.split(b'/')))
            prefix = b''
            for index, part in enumerate(parts):
                flags = os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK
                if directory or index < len(parts) - 1:
                    flags |= os.O_DIRECTORY
                if cleanup:
                    self._reserve_cleanup()
                    child = self.owner.acquired(os.open(part, flags, dir_fd=fd))
                else:
                    child = self.owner.open(part, flags, fd)
                self.owner.close(fd)
                fd = child
                if index:
                    prefix += (b'/' if prefix else b'') + part
                expected = self._records.get(prefix)
                info = os.fstat(fd)
                if (expected is None or self.reader.signature(info)[:2] != expected[:2]
                        or stat.S_IFMT(info.st_mode) != stat.S_IFMT(expected[2])
                        or stat.S_ISREG(info.st_mode) and info.st_nlink != 1):
                    raise self.reader.Refusal('input_changed')
            return fd
        except BaseException:
            if fd in self.owner.fds:
                self.owner.close(fd)
            raise

    def _remove_owned_child(self):
        """Private all-role primitive; caller retains responsibility for closure.

        Every removed name must be absent under its still-held parent. This is
        dated continuity, not atomic deletion or crash/session cleanup authority.
        """
        self._parent_check(cleanup=True)
        if self._child is not None:
            # Complete catalogs first, then all entry identity checks. Do
            # not progressively delete a tree before discovering a foreign
            # entry in a different owned directory.
            for relative, expected in self._records.items():
                if stat.S_ISDIR(expected[2]):
                    fd = self._output_open(relative, cleanup=True)
                    try:
                        names = tuple(sorted(path.rsplit(b'/', 1)[-1]
                            for path in self._records if path and
                            (path.rsplit(b'/', 1)[0] if b'/' in path else b'') == relative))
                        if self._names(fd, cleanup=True) != names:
                            raise self.reader.Refusal('input_changed')
                    finally:
                        self.owner.close(fd)
            for relative, expected in self._records.items():
                fd = self._output_open(relative, cleanup=True,
                                       directory=stat.S_ISDIR(expected[2]))
                try:
                    info = os.fstat(fd)
                    if (self.reader.signature(info)[:2] != expected[:2]
                            or stat.S_IFMT(info.st_mode) != stat.S_IFMT(expected[2])
                            or stat.S_ISREG(info.st_mode) and (info.st_nlink != 1
                                or self.reader.signature(info) != expected)):
                        raise self.reader.Refusal('input_changed')
                finally:
                    self.owner.close(fd)
            self._parent_check(cleanup=True)
            # Known directories alone are made writable for terminal removal.
            for relative, expected in self._records.items():
                if stat.S_ISDIR(expected[2]):
                    fd = self._output_open(relative, cleanup=True)
                    try: os.fchmod(fd, 0o700)
                    finally: self.owner.close(fd)
            for relative in sorted(self._records, key=lambda p: (p.count(b'/'), len(p)), reverse=True):
                expected = self._records[relative]
                parent = relative.rsplit(b'/', 1)[0] if b'/' in relative else b''
                fd = self.fd if not relative else self._output_open(parent, cleanup=True)
                name = self._child if not relative else relative.rsplit(b'/', 1)[-1]
                try:
                    info = os.stat(name, dir_fd=fd, follow_symlinks=False)
                    if (self.reader.signature(info)[:2] != expected[:2]
                            or stat.S_IFMT(info.st_mode) != stat.S_IFMT(expected[2])
                            or stat.S_ISREG(info.st_mode) and (info.st_nlink != 1
                                or self.reader.signature(info) != expected)):
                        raise self.reader.Refusal('input_changed')
                    proof = (relative, self.reader.signature(os.fstat(fd))[:2])
                    self.owner.sdk_budget.metadata(_record_bytes([relative.decode('ascii'), proof[1]]))
                    if stat.S_ISDIR(expected[2]): os.rmdir(name, dir_fd=fd)
                    else: os.unlink(name, dir_fd=fd)
                    try: os.stat(name, dir_fd=fd, follow_symlinks=False)
                    except FileNotFoundError: pass
                    else: raise self.reader.Refusal('input_changed')
                    self._retirements.append(proof)
                finally:
                    if fd != self.fd: self.owner.close(fd)

    def cleanup(self):
        """SDK-only public cleanup remains terminal, including on Stop."""
        if self._terminal:
            raise self.reader.Refusal('invalid_output')
        self._terminal = True
        try:
            self._remove_owned_child()
        except BaseException:
            self.owner.uncertain = True
        finally:
            self.owner.finish_cleanup()


class _StagedSdkAcquisition(SdkAcquisition):
    """Same readset implementation with an explicit owned-output root role.

    Never pin/remove a protected input root to pretend it is disposable output.
    The caller must retain the grant, original SDK and both copies until cleanup.
    """
    def __init__(self, grant):
        grant.verify()
        self.owner, self.reader = grant.owner, grant.reader
        self.budget = self.owner.sdk_budget
        self.root = grant.path + '/' + os.fsdecode(grant._child)
        self.root_fd = grant._output_open(b'')
        self._root_identity = self.reader.signature(os.fstat(self.root_fd))[:2]
        self._catalogs, self._entries = {}, {}
        self._catalog_entries = self._library_files = self._library_bytes = 0
        self._sample, self._started = None, False
        self._grant = grant
        self._file_digests = {}

    def _file(self, relative, limit, executable=False, capture=False):
        value = super()._file(relative, limit, executable=executable, capture=capture)
        self.budget.metadata(_record_bytes([relative.decode('ascii'), value[0]]))
        self._file_digests[relative] = value[0]
        return value

    def verify_catalogs(self):
        self._grant.verify()
        super().verify_catalogs()


def stage_sdk(grant, original, expected_sdk):
    """Nonexecuting preparation; no request/CLI/host currently dispatches it.

    expected_sdk is the already reviewed canonical SDK identity string. Fresh
    provenance comes ONLY from the trusted caller grant, not that string. Writes
    count cumulatively per acquisition owner, including abandoned preparations.
    """
    if not isinstance(grant, OwnedJobScratchGrant) or grant._token is not _SCRATCH_GRANT:
        raise ValueError('Trusted ASG scratch grant required.')
    owner, reader = grant.owner, grant.reader
    owner.check()
    if (not isinstance(original, SdkAcquisition) or original.owner is not owner
            or original._sample is None or grant._child is not None
            or grant not in owner._job_scratch
            or expected_sdk != _sdk_identity_json(original._sample, original.root, reader)):
        raise reader.Refusal('invalid_output')
    owner.fence(original)
    grant.verify()
    directories = sorted(path for path, sig in original._entries.items()
                         if stat.S_ISDIR(sig[2]))
    files = sorted(path for path, sig in original._entries.items() if stat.S_ISREG(sig[2]))
    total = sum(original._entries[path][4] for path in files)
    if total > SDK_WRITE_BYTES - owner.sdk_budget.write_bytes:
        raise reader.Refusal('output_limit')
    # Fixed name is safe because this is a one-use job capability and EXCL mkdir;
    # pre-existing/linked/foreign child names are never adopted or removed.
    child = b'asg-private-sdk'
    if child in grant._parent_names:
        raise reader.Refusal('invalid_output')
    owner.check()
    try:
        os.mkdir(child, 0o700, dir_fd=grant.fd)
    except FileExistsError:
        raise reader.Refusal('input_changed') from None
    except BaseException:
        owner.uncertain = True
        raise reader.Refusal('cleanup_uncertain') from None
    grant._child = child
    try:
        # Record fresh identity before any later fallible operations. If opening
        # or identifying a just-created entry fails, ownership is uncertain.
        def created(path, parent_fd, name, directory):
            try:
                flags = os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK | (os.O_DIRECTORY if directory else 0)
                fd = owner.open(name, flags, parent_fd)
                info = os.fstat(fd)
                if (directory and not stat.S_ISDIR(info.st_mode)
                        or not directory and (not stat.S_ISREG(info.st_mode) or info.st_nlink != 1)):
                    raise reader.Refusal('input_changed')
                owner.sdk_budget.metadata(_record_bytes([path.decode('ascii'), reader.signature(info)]))
                grant._records[path] = reader.signature(info)
                return fd
            except BaseException:
                owner.uncertain = True
                raise reader.Refusal('cleanup_uncertain') from None
        root = created(b'', grant.fd, child, True)
        owner.close(root)
        grant._parent_signature = reader.signature(os.fstat(grant.fd))
        grant.verify()
        for path in directories:
            if not path: continue
            owner.check()
            parent = path.rsplit(b'/', 1)[0] if b'/' in path else b''
            fd = grant._output_open(parent)
            try:
                try: os.mkdir(path.rsplit(b'/', 1)[-1], 0o700, dir_fd=fd)
                except BaseException:
                    owner.uncertain = True
                    raise reader.Refusal('cleanup_uncertain') from None
                new = created(path, fd, path.rsplit(b'/', 1)[-1], True)
                owner.close(new)
            finally: owner.close(fd)
        expected_digests = {}
        for path in files:
            owner.check()
            parent = path.rsplit(b'/', 1)[0] if b'/' in path else b''
            source = fd = output = None
            try:
                source = original._open(path)
                fd = grant._output_open(parent)
                before = reader.signature(os.fstat(source))
                if before != original._entries[path] or before[3] != 1:
                    raise reader.Refusal('input_changed')
                flags = os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW | os.O_NONBLOCK
                try:
                    owner.reserve()
                    output = owner.acquired(os.open(path.rsplit(b'/', 1)[-1], flags, 0o600, dir_fd=fd))
                    info = os.fstat(output)
                    if not stat.S_ISREG(info.st_mode) or info.st_nlink != 1:
                        raise reader.Refusal('input_changed')
                    grant._records[path] = reader.signature(info)
                    owner.sdk_budget.metadata(_record_bytes([path.decode('ascii'), reader.signature(info)]))
                except BaseException:
                    owner.uncertain = True
                    raise reader.Refusal('cleanup_uncertain') from None
                copied, digest = 0, hashlib.sha256()
                while copied < before[4]:
                    owner.check()
                    count = min(65536, before[4] - copied)
                    owner.sdk_budget.read(count)
                    body = os.read(source, count)
                    if not body: raise reader.Refusal('input_changed')
                    digest.update(body)
                    offset = 0
                    while offset < len(body):
                        owner.check()
                        remaining = len(body) - offset
                        if remaining > SDK_WRITE_BYTES - owner.sdk_budget.write_bytes:
                            raise reader.Refusal('output_limit')
                        try:
                            count = os.write(output, body[offset:])
                        except BaseException:
                            # An unknown write result consumes its whole possible
                            # payload, never a refund/retry budget reset.
                            owner.sdk_budget.write(remaining)
                            raise
                        if not 0 < count <= remaining:
                            raise reader.Refusal('invalid_output')
                        # Monotonic accounting, never refund/reset across jobs.
                        owner.sdk_budget.write(count)
                        offset += count
                    copied += len(body)
                if reader.signature(os.fstat(source)) != before:
                    raise reader.Refusal('input_changed')
                owner.sdk_budget.metadata(_record_bytes([path.decode('ascii'), digest.hexdigest()]))
                expected_digests[path] = digest.hexdigest()
                os.fsync(output)
                os.fchmod(output, 0o500 if path == b'bin/dartaotruntime' else 0o400)
                grant._records[path] = reader.signature(os.fstat(output))
            finally:
                # Known partial files remain ours, even without completed bytes.
                # Refresh ONLY the already held, verified fresh output inode for
                # terminal cleanup, never a replacement looked up by pathname.
                if output is not None and output in owner.fds and path in grant._records:
                    try:
                        info = os.fstat(output)
                        if (reader.signature(info)[:2] != grant._records[path][:2]
                                or not stat.S_ISREG(info.st_mode) or info.st_nlink != 1):
                            raise reader.Refusal('input_changed')
                        grant._records[path] = reader.signature(info)
                    except BaseException:
                        owner.uncertain = True
                for held in (output, fd, source):
                    if held is not None and held in owner.fds: owner.close(held)
        for path in sorted(directories, key=lambda p: (p.count(b'/'), len(p)), reverse=True):
            fd = grant._output_open(path)
            try:
                os.fchmod(fd, 0o500)
                grant._records[path] = reader.signature(os.fstat(fd))
            finally: owner.close(fd)
        clone = _StagedSdkAcquisition(grant)
        sample = clone.acquire_readonly()
        if clone._entries != grant._records or clone._file_digests != expected_digests:
            raise reader.Refusal('input_changed')
        grant._records = MappingProxyType(dict(grant._records))
        if {k: v for k, v in sample.items() if k != 'root'} != {
                k: v for k, v in original._sample.items() if k != 'root'}:
            raise reader.Refusal('input_changed')
        owner.fence(original, clone)
        return clone
    except BaseException:
        if owner.uncertain:
            raise reader.Refusal('cleanup_uncertain') from None
        raise


class OwnedJobBootstrapGrant(OwnedJobScratchGrant):
    """Trusted fixed caller CREATED/OWNS this bootstrap, outside request JSON.

    The manager owns ONLY an observed exclusive fresh descendant. It never owns
    or deletes this parent or its existing transport entries. This internal API
    does not establish a Dart/Python capability handoff or current host dispatch.
    """
    _role = 'bootstrap'

    def cleanup(self):
        raise self.reader.Refusal('invalid_output')  # Whole-manager cleanup only.

    def verify(self, *, catalog=True):
        manager = self.owner._workspace_manager
        if manager is not None and manager._removed:
            manager._verify_absent(catalog=catalog)
        else:
            super().verify(catalog=catalog)


class _ManagedSdkGrant(OwnedJobScratchGrant):
    def cleanup(self):
        raise self.reader.Refusal('invalid_output')  # Do not close owner mid-job.

    def verify(self, *, catalog=True):
        manager = self.owner._workspace_manager
        if manager is not None and manager._removed:
            manager._verify_absent(catalog=catalog)
        else:
            super().verify(catalog=catalog)


class _WorkspaceComposite:
    """Keep 3/4 participants, while ALL output catalogs precede ANY entries."""
    def __init__(self, sdk, manager):
        self.sdk, self.manager = sdk, manager

    def verify_catalogs(self):
        self.manager.verify_catalogs()
        self.sdk.verify_catalogs()

    def verify_entries(self):
        self.manager.verify_entries()
        self.sdk.verify_entries()

    def verify_root_metadata(self):
        self.manager.verify_root_metadata()
        self.sdk.verify_root_metadata()


class NonexecutingJobWorkspace:
    """One-use provisional SDK/source/empty-work preparation, NOT execution.

    Construct/retain this object BEFORE calling prepare, so every failed partial
    remains available to cleanup. Success requires final original-input fences
    after every output's removal/absence proof and before exactly one owner close.
    Stop still drains output-only cleanup, but cannot claim successful cleanup or
    reopen inputs. Unknown ownership/close/foreign entries preserve partials and
    dominate Stop. There is no atomic deletion, crash or process-group guarantee.
    """
    def __init__(self, grant, original_sdk, raw_request, comparison, reader):
        if not isinstance(grant, OwnedJobBootstrapGrant) or grant._token is not _SCRATCH_GRANT:
            raise ValueError('Trusted ASG bootstrap capability required.')
        owner = grant.owner
        owner.check()
        data, reviewed, compared, sdk = diagnostics_request(raw_request, comparison, reader)
        if (owner._workspace_manager is not None or owner._job_scratch
                or owner._bootstrap_grant is not grant
                or not isinstance(original_sdk, SdkAcquisition) or original_sdk.owner is not owner
                or original_sdk._sample is None or not owner._copies_matching
                or comparison.canonical(compared) != comparison.canonical(owner.intent)
                or data['sdk_identity'] != _sdk_identity_json(original_sdk._sample,
                                                              original_sdk.root, reader)):
            raise reader.Refusal('invalid_output')
        grant.verify()
        owner.fence(original_sdk)
        self.owner, self.reader, self.grant = owner, reader, grant
        self.original, self.raw = original_sdk, raw_request
        self._comparison, self._intent = comparison, comparison.canonical(compared)
        self._source = data['replacement'].encode('utf-8')
        self._expected_sdk = data['sdk_identity']
        self._sdk_grant = self.clone = None
        self._started = self._prepared = self._removed = self._terminal = False
        self._retired_signature = None
        self._retirements = []
        self.root = self.sdk_path = self.source_path = self.work_path = None
        owner._workspace_manager = self

    def _validate_join(self):
        if (self._comparison.canonical(self.owner.intent) != self._intent
                or self._expected_sdk != _sdk_identity_json(self.original._sample,
                                                           self.original.root, self.reader)
                or any(grant is not self._sdk_grant for grant in self.owner._job_scratch)):
            raise self.reader.Refusal('invalid_output')

    def _remember(self, path, fd):
        info = os.fstat(fd)
        self.owner.sdk_budget.metadata(_record_bytes([path.decode('ascii'), self.reader.signature(info)]))
        self.grant._records[path] = self.reader.signature(info)
        return info

    def _mkdir(self, path):
        owner, grant = self.owner, self.grant
        owner.check()
        if not path:
            parent, name = grant.fd, grant._child
        else:
            relative = path.rsplit(b'/', 1)[0] if b'/' in path else b''
            parent, name = grant._output_open(relative), path.rsplit(b'/', 1)[-1]
        try:
            try:
                os.mkdir(name, 0o700, dir_fd=parent)
                fd = owner.open(name, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW, parent)
                self._remember(path, fd)
                owner.close(fd)
            except BaseException:
                owner.uncertain = True
                raise self.reader.Refusal('cleanup_uncertain') from None
        finally:
            if parent != grant.fd: owner.close(parent)
        if not path: grant._parent_signature = self.reader.signature(os.fstat(grant.fd))

    def _source_file(self):
        owner, grant = self.owner, self.grant
        path = b'source/lib/main.dart'
        parent = grant._output_open(b'source/lib')
        fd = None
        try:
            try:
                owner.reserve()
                fd = owner.acquired(os.open(b'main.dart', os.O_WRONLY | os.O_CREAT | os.O_EXCL |
                    os.O_NOFOLLOW | os.O_NONBLOCK, 0o600, dir_fd=parent))
                info = self._remember(path, fd)
                if not stat.S_ISREG(info.st_mode) or info.st_nlink != 1:
                    raise self.reader.Refusal('input_changed')
            except BaseException:
                owner.uncertain = True
                raise self.reader.Refusal('cleanup_uncertain') from None
            offset = 0
            while offset < len(self._source):
                owner.check()
                body = self._source[offset:]
                if len(body) > 16384 - owner.sdk_budget.source_bytes:
                    raise self.reader.Refusal('output_limit')
                try: count = os.write(fd, body)
                except BaseException:
                    owner.sdk_budget.source(len(body))
                    raise
                if not 0 < count <= len(body): raise self.reader.Refusal('invalid_output')
                owner.sdk_budget.source(count)
                offset += count
            os.fsync(fd)
            os.fchmod(fd, 0o400)
        finally:
            if fd is not None and fd in owner.fds:
                try:
                    info = os.fstat(fd)
                    if (self.reader.signature(info)[:2] != grant._records[path][:2]
                            or not stat.S_ISREG(info.st_mode) or info.st_nlink != 1):
                        raise self.reader.Refusal('input_changed')
                    self._remember(path, fd)
                except BaseException: owner.uncertain = True
                owner.close(fd)
            owner.close(parent)
        fd = grant._output_open(path, directory=False)
        try:
            owner.sdk_budget.read(len(self._source) + 1)
            actual = os.read(fd, len(self._source) + 1)
            if actual != self._source: raise self.reader.Refusal('input_changed')
        finally: owner.close(fd)

    def _sync_sdk(self):
        if self._sdk_grant is None: return
        prefix = b'sdk-slot/asg-private-sdk'
        # Stream bounded records; do not allocate an uncharged duplicate map.
        if self._prepared and len(self._sdk_grant._records) != self._sdk_record_count:
            raise self.reader.Refusal('input_changed')
        for relative, value in self._sdk_grant._records.items():
            key = prefix + (b'/' + relative if relative else b'')
            if self._prepared:
                if self.grant._records.get(key) != value:
                    raise self.reader.Refusal('input_changed')
            else:
                # Explicit observed creation/seal transitions of OUR output;
                # never recaptured input baselines or unrelated sibling roles.
                if key not in self.grant._records:
                    self.owner.sdk_budget.metadata(_record_bytes([key.decode('ascii'), value]))
                self.grant._records[key] = value
        if not self._prepared:
            self.grant._records[b'sdk-slot'] = self._sdk_grant._parent_signature

    def prepare(self):
        owner, grant = self.owner, self.grant
        owner.check()
        if self._started or self._terminal: raise self.reader.Refusal('invalid_output')
        self._validate_join()
        if len(self._source) > 16384 - owner.sdk_budget.source_bytes:
            raise self.reader.Refusal('output_limit')
        sdk_total = sum(info[4] for info in self.original._entries.values() if stat.S_ISREG(info[2]))
        if sdk_total > SDK_WRITE_BYTES - owner.sdk_budget.write_bytes:
            raise self.reader.Refusal('output_limit')
        owner.fence(self.original)
        grant.verify()
        if b'asg-linked-workspace' in grant._parent_names:
            raise self.reader.Refusal('invalid_output')
        self._started = True
        grant._child = b'asg-linked-workspace'
        try:
            self._mkdir(b'')
            self.root = grant.path + '/asg-linked-workspace'
            for path in (b'sdk-slot', b'source', b'source/lib', b'work'): self._mkdir(path)
            self._source_file()
            for path in (b'source/lib', b'source', b''):
                fd = grant._output_open(path)
                try:
                    if path: os.fchmod(fd, 0o500)
                    self._remember(path, fd)
                finally: owner.close(fd)
            slot = grant._output_open(b'sdk-slot')
            try:
                self._sdk_grant = _ManagedSdkGrant(owner, held_fd=slot,
                    path=self.root + '/sdk-slot', expected_identity=self.reader.signature(os.fstat(slot))[:2])
            finally: owner.close(slot)
            self.clone = stage_sdk(self._sdk_grant, self.original, self._expected_sdk)
            self._sync_sdk()
            for key, value in grant._records.items():
                owner.sdk_budget.metadata(_record_bytes([key.decode('ascii'), value]))
            grant._records = MappingProxyType(dict(grant._records))
            self._sdk_record_count = len(self._sdk_grant._records)
            self._prepared = True
            self.sdk_path, self.source_path, self.work_path = (
                self.clone.root, self.root + '/source/lib/main.dart', self.root + '/work')
            self.fence()
            return self
        except BaseException:
            if owner.uncertain: raise self.reader.Refusal('cleanup_uncertain') from None
            raise

    def _check_live(self):
        self.owner.check()
        if self._terminal and not self._removed: raise self.reader.Refusal('invalid_output')
        if not self._removed:
            self._validate_join()
            self._sync_sdk()

    def verify_catalogs(self):
        self._check_live()
        if self._removed:
            self._verify_absent(catalog=True)
            return
        grant = self.grant
        grant.verify()
        if not self._started: return
        for relative, expected in grant._records.items():
            if not stat.S_ISDIR(expected[2]): continue
            fd = grant._output_open(relative)
            try:
                names = tuple(sorted(path.rsplit(b'/', 1)[-1] for path in grant._records
                    if path and (path.rsplit(b'/', 1)[0] if b'/' in path else b'') == relative))
                if grant._names(fd, cleanup=False) != names: raise self.reader.Refusal('input_changed')
            finally: self.owner.close(fd)

    def verify_entries(self):
        self._check_live()
        if self._removed:
            self._verify_absent(catalog=False)
            return
        for relative, expected in self.grant._records.items():
            fd = self.grant._output_open(relative, directory=stat.S_ISDIR(expected[2]))
            try:
                if self.reader.signature(os.fstat(fd)) != expected:
                    raise self.reader.Refusal('input_changed')
            finally: self.owner.close(fd)

    def verify_root_metadata(self):
        self.verify_entries()

    def fence(self):
        self.owner.check()
        if not self._prepared or self._terminal: raise self.reader.Refusal('invalid_output')
        self.owner.fence(self.original, self.clone)

    def _verify_absent(self, *, catalog, cleanup=False):
        grant, owner = self.grant, self.owner
        if cleanup: grant._reserve_cleanup()
        else: owner.check()
        try:
            info = os.fstat(grant.fd)
            if (self.reader.signature(info)[:2] != grant.identity
                    or self.reader.signature(info) != self._retired_signature
                    or owner.held_path(grant.fd) != grant.path or info.st_mode & 0o077):
                raise self.reader.Refusal('input_changed')
            if catalog and grant._names(grant.fd, cleanup=cleanup) != grant._parent_names:
                raise self.reader.Refusal('input_changed')
            if grant._child is not None:
                try: os.stat(grant._child, dir_fd=grant.fd, follow_symlinks=False)
                except FileNotFoundError: pass
                else: raise self.reader.Refusal('input_changed')
            # The absence/catalog operations themselves may race with retargeting.
            # Recheck the retained endpoint after them, without adopting a new one.
            if (self.reader.signature(os.fstat(grant.fd)) != self._retired_signature
                    or owner.held_path(grant.fd) != grant.path):
                raise self.reader.Refusal('input_changed')
        except BaseException as error:
            if (isinstance(error, self.reader.Refusal)
                    and error.reason in ('stopped', 'deadline') and not owner.uncertain):
                raise
            owner.uncertain = True
            raise self.reader.Refusal('cleanup_uncertain') from None

    def cleanup(self):
        if self._terminal: raise self.reader.Refusal('invalid_output')
        reason = None
        try:
            self._sync_sdk()
            # One complete tree validates ALL catalogs/entries before deletion.
            # SDK-slot/source/work retire beneath held parents, then workspace
            # absence is proved beneath the retained caller-owned bootstrap.
            self.grant._remove_owned_child()
            if {path for path, _ in self.grant._retirements} != set(self.grant._records):
                raise self.reader.Refusal('input_changed')
            self._retirements = tuple(self.grant._retirements)
            self._removed = True
            self._retired_signature = self.reader.signature(os.fstat(self.grant.fd))
            try:
                self._verify_absent(catalog=True, cleanup=True)
            except BaseException:
                self.owner.uncertain = True
                raise self.reader.Refusal('cleanup_uncertain') from None
            self.owner.check()
            self.owner.fence(self.original)
        except BaseException as error:
            if not self._removed:
                self.owner.uncertain = True
                reason = 'cleanup_uncertain'
            elif isinstance(error, self.reader.Refusal): reason = error.reason
            else: reason = 'input_changed'
        finally:
            self._terminal = True
            try: self.owner.finish_cleanup()
            except BaseException: reason = 'cleanup_uncertain'
        if self.owner.uncertain: reason = 'cleanup_uncertain'
        if reason != 'cleanup_uncertain':
            expired = time.monotonic() >= self.owner.deadline
            if self.owner.candidate._stop_requested: reason = 'stopped'
            elif reason is None and expired: reason = 'deadline'
        if reason is not None: raise self.reader.Refusal(reason)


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


def _canonical_capacity(value):
    """Exact canonical UTF8 capacity without serializing a reply packet.

    Request preflight must retain its refusal-space check BEFORE acquisition;
    actual reply/identity serialization remains strictly after both cleanups.
    Only validated scalar/map/list shapes enter this bounded calculation.
    """
    if value is None: return 4
    if type(value) is bool: return 4 if value else 5
    if type(value) is int: return len(str(value))
    if type(value) is str:
        count = 2  # JSON quotes; count escapes/UTF8 widths without encoding.
        for character in value:
            point = ord(character)
            if character in '\"\\\b\f\n\r\t': count += 2
            elif point < 32: count += 6
            elif point < 128: count += 1
            elif point < 2048: count += 2
            elif 0xd800 <= point <= 0xdfff: raise ValueError('Invalid capacity Unicode.')
            elif point < 65536: count += 3
            else: count += 4
        return count
    if type(value) is list:
        return 2 + max(0, len(value) - 1) + sum(_canonical_capacity(item) for item in value)
    if type(value) is dict and all(type(key) is str for key in value):
        return 2 + max(0, len(value) - 1) + sum(
            _canonical_capacity(key) + 1 + _canonical_capacity(item) for key, item in value.items())
    raise ValueError('Invalid canonical capacity shape.')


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
    if _canonical_capacity(worst) > RECEIPT_LIMIT:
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


def review_sdk(raw, candidate, comparison, reader, *, deadline=None, _transport=None):
    """Observe a fresh matching pair and SDK, then clear all facts on any refusal.

    The selected SDK is never executed. External SDK labels are constructed only
    after global original-baseline fences AND confirmed whole-owner cleanup.
    Durable current journals and one-use read consent remain the caller's duty.
    """
    owner = None
    try:
        data, compared = sdk_review_request(raw, comparison, reader)
    except BaseException:
        if _transport is not None: _transport.finish(None)
        raise
    digest = hashlib.sha256(raw.encode('utf-8')).hexdigest()
    sample = counts = None
    reason = None
    try:
        owner = acquisition_owner_class(comparison, reader)(compared, candidate)
        if deadline is not None:
            owner.deadline = min(owner.deadline, deadline)
        owner.acquire_copies_readonly()
        # Pin SDK directory identity for full root separation, but reject stale
        # transport BEFORE any SDK runtime/snapshot/library payload acquisition.
        sdk = SdkAcquisition(owner, data['sdk_root'])
        if _transport is not None:
            _transport.bind(owner, raw, candidate, comparison, reader)
            retained = _transport.adopt(owner)
            if getattr(retained, 'owner', None) is not owner:
                raise reader.Refusal('invalid_output')
            owner._bootstrap_transport = retained
        provisional = sdk.acquire_readonly()
        owner.fence(sdk)
        # No preliminary reply/identity serialization before BOTH owners close.
        owner.fence(sdk)
        counts = dict(descriptor_peak=owner.peak, read_bytes=owner.sdk_budget.read_bytes,
                      metadata_bytes=owner.sdk_budget.metadata_bytes)
        sample = provisional
    except reader.Refusal as error:
        reason = error.reason if error.reason in REFUSAL_REASONS else 'unavailable'
    except KeyboardInterrupt:
        reason = 'stopped'
    except (OSError, ValueError, TypeError, UnicodeError):
        reason = 'stopped' if candidate._stop_requested else 'invalid_output'
    finally:
        if _transport is not None:
            try: _transport.finish(owner)
            except BaseException:
                reason = 'cleanup_uncertain'
                if owner is not None: owner.uncertain = True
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
    identity = None
    if reason is None:
        try: identity = _sdk_identity_json(sample, data['sdk_root'], reader)
        except (ValueError, TypeError, UnicodeError): reason = 'invalid_output'
    value = sdk_review_response(data, compared, digest, reader, reason=reason,
                                sdk=identity, counts=counts)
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
    if _canonical_capacity(worst) > RECEIPT_LIMIT:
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


def _run_raw_sdk_transport(raw, candidate, comparison, reader, *, deadline, _transport=None):
    """Fixed parser/review/finalizer shared by CLI and trusted snapshot startup."""
    peek = json.loads(raw, object_pairs_hook=reader.unique)
    if isinstance(peek, dict) and peek.get('scope') == 'imported-linked-dart-sdk-review-request':
        data, compared = sdk_review_request(raw, comparison, reader)
        value = review_sdk(raw, candidate, comparison, reader, deadline=deadline, _transport=_transport)
        value, payload = _final_sdk_review(value, data, compared,
            hashlib.sha256(raw.encode('utf-8')).hexdigest(), reader, candidate, deadline)
    else:
        if _transport is not None: _transport.finish(None)
        value = refuse_unadmitted_diagnostics(raw, comparison, reader)
        payload = reader.canonical(value)
        if len(payload.encode('utf-8')) > RECEIPT_LIMIT:
            raise ValueError('Unbounded helper response.')
    sys.stdout.write(payload)
    return 0 if value['status'] == 'reviewed' else 2


def run_sdk_review_snapshot(raw, modules, *, deadline, _transport=None):
    """INTERNAL trusted inline-entry handoff; no paths or code strings accepted.

    The fixed entry has already captured/verified all four ASG modules against
    original native memory. This function is not an authentication or creator
    API. Keep its sticky signal bridge; never reinstall/reset candidate handlers.
    """
    try:
        expected = ('imported_linked_dart_diagnostics', 'imported_linked_commit_edit_comparison',
                    'imported_linked_commit_copy_recheck', 'prepare_self_candidate')
        if (type(modules) is not dict or tuple(modules) != expected
                or modules[expected[0]] is not sys.modules[__name__]
                or any(getattr(module, '__name__', '') != 'asg_snapshot_' + name
                       for name, module in modules.items())
                or any(getattr(module, '__file__', '') != '<asg-snapshot:' + name + '>'
                       for name, module in modules.items())):
            raise ValueError('Invalid fixed SDK snapshot modules.')
        modules['prepare_self_candidate'].check_stop()
        if time.monotonic() >= deadline:
            raise ValueError('SDK snapshot deadline expired.')
        return _run_raw_sdk_transport(raw, modules['prepare_self_candidate'],
            modules['imported_linked_commit_edit_comparison'],
            modules['imported_linked_commit_copy_recheck'], deadline=deadline, _transport=_transport)
    finally:
        # Handles unused callbacks, early parser/candidate/constructor failures.
        # finish is idempotent ONLY after confirmed retirement, never a retry grant.
        if _transport is not None: _transport.finish(None)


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
        return _run_raw_sdk_transport(raw, candidate, comparison, reader, deadline=deadline)
    except (OSError, ValueError, TypeError, UnicodeError, RecursionError):
        sys.stderr.write('Linked SDK review unavailable.\n')
        return 2


if __name__ == '__main__':
    raise SystemExit(main(sys.argv[1:]))

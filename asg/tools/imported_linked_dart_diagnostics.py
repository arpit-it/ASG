# SPDX-License-Identifier: MPL-2.0
# Copyright 2026 Arpit Sinha
"""Bounded read-only linked SDK review transport; analysis remains unavailable.

Readsets retain original identity snapshots and share one acquisition owner.
The fixed CLI accepts canonical SDK-review or diagnostic packets. SDK review
reads identity labels only; diagnostic packets refuse before SDK access or
staging. Neither this helper nor a saved receipt establishes consent, SDK trust,
project verification or analyzer execution authority.
"""
import errno
import hashlib
import json
import os
import re
import stat
import sys
import time
from types import MappingProxyType, ModuleType, FunctionType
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
        self.work_bytes = 0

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

    def source(self, count, *, captured_support=False):
        if type(captured_support) is not bool:
            raise self.refusal('output_limit')
        limit = 65536 if captured_support else 16384
        if type(count) is not int or count < 0 or count > limit - self.source_bytes:
            raise self.refusal('output_limit')
        self.source_bytes += count

    def work(self, count):
        if type(count) is not int or count < 0 or count > 16384 - self.work_bytes:
            raise self.refusal('output_limit')
        self.work_bytes += count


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


class _JointReadonlyAcquisitionProfile:
    """Closed class marker, never a DTO permission or grant."""

_JOINT_READONLY_ACQUISITION = object()

def _joint_readonly_module_bindings(comparison, reader):
    # Closed trusted-module consistency, NOT proof of captured original origin.
    if type(comparison) is not ModuleType or type(reader) is not ModuleType:
        raise ValueError('Invalid joint readonly module graph.')
    names = (('canonical','request','joint_request','observer_class','joint_observer_class','joint_response'),
             ('canonical','signature','timestamp','unique','path','label','overlaps'))
    groups = []
    for module, selected in zip((comparison, reader), names):
        values = tuple(module.__dict__.get(name) for name in selected)
        if any(type(value) is not FunctionType or value.__globals__ is not module.__dict__ for value in values):
            raise ValueError('Invalid joint readonly module graph.')
        groups.append(values)
    for name in ('Observer','Refusal'):
        value = reader.__dict__.get(name)
        if (type(value) is not type or type(value.__init__) is not FunctionType
                or value.__init__.__globals__ is not reader.__dict__):
            raise ValueError('Invalid joint readonly module graph.')
    return tuple(groups) + (reader.Observer, reader.Refusal, reader.COMPONENT, reader.FACTS)

def _require_joint_readonly_module_bindings(comparison, reader, expected):
    actual = _joint_readonly_module_bindings(comparison, reader)
    if (any(any(left is not right for left, right in zip(a,b)) for a,b in zip(actual[:2],expected[:2]))
            or any(left is not right for left,right in zip(actual[2:],expected[2:]))):
        raise ValueError('Joint readonly module graph changed.')

def acquisition_owner_class(comparison, reader):
    """Extend a live comparison's ownership; never execute run_comparison here."""
    return _acquisition_owner_class(comparison,reader)

def joint_readonly_acquisition_owner_class(comparison, reader):
    return _acquisition_owner_class(comparison,reader,_JOINT_READONLY_ACQUISITION)

def _acquisition_owner_class(comparison,reader,profile=None):
    if profile is not None and profile is not _JOINT_READONLY_ACQUISITION:
        raise ValueError('Invalid closed acquisition profile.')
    joint = profile is _JOINT_READONLY_ACQUISITION
    bindings = _joint_readonly_module_bindings(comparison, reader) if joint else None
    class AcquisitionOwner(comparison.joint_observer_class(reader) if joint else comparison.observer_class(reader)):
        def __init__(self, data, candidate):
            if sys.platform != 'darwin':
                raise reader.Refusal('unsupported_host')
            if joint:
                _require_joint_readonly_module_bindings(comparison, reader, bindings)
            try:
                data = (comparison.joint_request if joint else comparison.request)(comparison.canonical(data), reader)
            except (ValueError, TypeError, UnicodeError):
                raise reader.Refusal('invalid_output') from None
            if joint:
                _require_joint_readonly_module_bindings(comparison, reader, bindings)
            super().__init__(data, candidate)
            if joint:
                _require_joint_readonly_module_bindings(comparison, reader, bindings)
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
            self._sdk_close_attempted = set()
            self._sdk_close_reentered = set()
            self._sdk_parent_epochs = {}
            self._sdk_parent_retirement = None
            self._sdk_parent_retirement_registered = False
            self._sdk_parent_retirement_attempted = False
            self._sdk_cleanup_running = False
            self._sdk_parent_borrowing = False
            self._sdk_parent_pair_borrowing = False

        def check(self):
            if self.uncertain:
                raise reader.Refusal('cleanup_uncertain')
            if self._closed:
                raise reader.Refusal('invalid_output')
            super().check()

        def acquired(self, fd):
            if joint:
                self.check()
                raise reader.Refusal('invalid_output') # No external FD registration.
            return super().acquired(fd)

        def open(self, name, flags, parent=None):
            if not joint:
                return super().open(name, flags, parent)
            self.check()
            allowed = (os.O_RDONLY | os.O_NOFOLLOW | os.O_DIRECTORY,
                       os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK,
                       os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK | os.O_DIRECTORY)
            if type(flags) is not int or flags not in allowed:
                raise reader.Refusal('invalid_output')
            if parent is None:
                if type(name) is not str or name != '/':
                    raise reader.Refusal('invalid_output')
            else:
                if (type(parent) is not int or parent not in self.fds
                        or type(name) not in (str, bytes)
                        or name in ('', '.', '..', b'', b'.', b'..')
                        or ('/' in name or '\0' in name if type(name) is str else b'/' in name or b'\0' in name)):
                    raise reader.Refusal('invalid_output')
                import fcntl
                info = os.fstat(parent)
                if (reader.signature(info)[:2] != self.fds[parent]
                        or fcntl.fcntl(parent, fcntl.F_GETFL) & os.O_ACCMODE != os.O_RDONLY):
                    raise reader.Refusal('input_changed')
            self.reserve()
            return super().acquired(os.open(name, flags, dir_fd=parent))

        def dup(self, fd):
            if not joint:
                return super().dup(fd)
            self.check()
            if type(fd) is not int or fd not in self.fds:
                raise reader.Refusal('invalid_output')
            import fcntl
            info = os.fstat(fd)
            if (reader.signature(info)[:2] != self.fds[fd]
                    or fcntl.fcntl(fd, fcntl.F_GETFL) & os.O_ACCMODE != os.O_RDONLY):
                raise reader.Refusal('input_changed')
            self.reserve()
            value = super().acquired(os.dup(fd))
            if (self.fds[value] != self.fds[fd]
                    or fcntl.fcntl(value, fcntl.F_GETFL) & os.O_ACCMODE != os.O_RDONLY):
                raise reader.Refusal('input_changed')
            return value

        def ancestry(self, fd):
            if not joint:
                return super().ancestry(fd)
            # Same original bounded containment walk. Raw open cannot request
            # traversal; only this literal readonly ancestor primitive may do so.
            values = set()
            current = self.dup(fd)
            try:
                for _ in range(2049):
                    before = reader.signature(os.fstat(current))[:2]
                    values.add(before)
                    self.reserve()
                    parent = super().acquired(os.open('..', os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW, dir_fd=current))
                    after = reader.signature(os.fstat(parent))[:2]
                    self.close(current); current = parent
                    if before == after:
                        return values
                raise reader.Refusal('output_limit')
            finally:
                if current in self.fds:
                    self.close(current)

        def reserve(self):
            self.check()
            used = BASELINE_FDS + len(self.fds) + len(self.scans)
            if used >= DESCRIPTORS:
                raise reader.Refusal('descriptor_limit')
            self.peak = max(self.peak, used + 1)

        def _retain_parent_retirement(self, parents, current, retire):
            if joint:
                self.check()
                raise reader.Refusal('invalid_output')
            # Internal deferred cleanup, not original consent. Capture actual
            # epoch objects here; caller-supplied numbers alone never suffice.
            self.check()
            if self._sdk_parent_retirement_registered:
                self.uncertain = True
                raise reader.Refusal('cleanup_uncertain')
            self._sdk_parent_retirement_registered = True
            if (type(parents) is not tuple or len(parents) != 2 or parents[0] == parents[1]
                    or any(type(fd) is not int or fd not in self.fds
                           or fd not in self._sdk_parent_epochs for fd in parents)
                    or not callable(current) or not callable(retire)):
                raise reader.Refusal('invalid_output')
            self.sdk_budget.metadata(512)
            self._sdk_parent_retirement = (tuple((fd, self._sdk_parent_epochs[fd]) for fd in parents), current, retire)
            current()
            self.check()

        def _validate_sdk_request(self, raw, candidate, comparison_module, reader_module):
            # An actual owner/module/readset consistency check, not original
            # producer consent. The transport must still bind exact original raw.
            self.check()
            if (not self._copies_matching or candidate is not self.candidate
                    or comparison_module is not comparison or reader_module is not reader):
                raise reader.Refusal('invalid_output')
            if joint:
                _require_joint_readonly_module_bindings(comparison, reader, bindings)
            data, compared = (joint_sdk_review_request if joint else sdk_review_request)(raw, comparison, reader)
            if joint:
                _require_joint_readonly_module_bindings(comparison, reader, bindings)
            if compared != self.intent:
                raise reader.Refusal('input_changed')
            self.check()
            return data

        def _open_parent_directory(self, parent, check_original):
            if joint:
                self.check()
                raise reader.Refusal('invalid_output')
            # Native acquisition primitive only, NOT original-producer consent,
            # SDK trust or a workspace grant. The private transport must bind
            # actual original objects before supplying this current-parent fence.
            import fcntl
            self.check()
            if (not self._copies_matching or not callable(check_original)
                    or type(parent) is not int or parent < 3 or parent in self.fds):
                raise reader.Refusal('invalid_output')
            if self._sdk_parent_borrowing:
                self.uncertain = True
                raise reader.Refusal('cleanup_uncertain')
            self._sdk_parent_borrowing = True
            fd = epoch = None
            registered = False
            def facts(info): return (reader.signature(info), info.st_uid, info.st_gid)
            try:
                self.sdk_budget.metadata(512) # Two fixed observations, before acquisition.
                check_original()
                self.check()
                before = os.fstat(parent)
                status = fcntl.fcntl(parent, fcntl.F_GETFL)
                inherited = os.get_inheritable(parent)
                if (not stat.S_ISDIR(before.st_mode) or before.st_mode & 0o077
                        or before.st_uid != os.geteuid() or inherited
                        or status & os.O_ACCMODE != os.O_RDONLY):
                    raise reader.Refusal('input_changed')
                self.reserve()
                try:
                    fd = os.open('.', os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW
                                 | os.O_NONBLOCK | os.O_CLOEXEC, dir_fd=parent)
                except (KeyboardInterrupt, SystemExit):
                    self.uncertain = True
                    raise
                except BaseException:
                    self.uncertain = True
                    raise reader.Refusal('cleanup_uncertain') from None
                if type(fd) is not int or fd < 0 or fd == parent or fd in self.fds:
                    self.uncertain = True
                    raise reader.Refusal('cleanup_uncertain')
                self.fds[fd] = None
                registered = True
                epoch = object()
                self._sdk_parent_epochs[fd] = epoch
                # This SDK lifetime preserves Stop at the first witness; the
                # generic reader's acquired() converts every BaseException.
                try:
                    self.fds[fd] = reader.signature(os.fstat(fd))[:2]
                except (KeyboardInterrupt, SystemExit):
                    self.uncertain = True
                    raise
                except BaseException:
                    self.uncertain = True
                    raise reader.Refusal('cleanup_uncertain') from None
                def current():
                    self.check()
                    if self._sdk_parent_epochs.get(fd) is not epoch:
                        self.uncertain = True
                        raise reader.Refusal('cleanup_uncertain')
                    opened = os.fstat(fd)
                    flags = fcntl.fcntl(fd, fcntl.F_GETFL)
                    if (facts(opened) != facts(before) or os.get_inheritable(fd)
                            or flags & os.O_ACCMODE != os.O_RDONLY or not flags & os.O_NONBLOCK
                            or facts(os.fstat(parent)) != facts(before)
                            or fcntl.fcntl(parent, fcntl.F_GETFL) != status
                            or os.get_inheritable(parent) != inherited):
                        raise reader.Refusal('input_changed')
                    if self._sdk_parent_epochs.get(fd) is not epoch:
                        self.uncertain = True
                        raise reader.Refusal('cleanup_uncertain')
                current()
                check_original()
                current()
                return fd
            except BaseException:
                if registered:
                    if epoch is None or self._sdk_parent_epochs.get(fd) is not epoch:
                        self.uncertain = True # Preserve any NEW lifetime in this slot.
                    elif fd in self.fds:
                        try: self.close(fd)
                        except BaseException: self.uncertain = True
                raise
            finally:
                self._sdk_parent_borrowing = False

        def _open_parent_directories(self, parents, check_original):
            if joint:
                self.check()
                raise reader.Refusal('invalid_output')
            import fcntl
            # All-or-refuse acquisition only; the original transport still owns
            # authentication, current-parent fences and the shared deadline.
            self.check()
            if (type(parents) is not tuple or len(parents) != 2
                    or any(type(fd) is not int or fd < 3 or fd in self.fds for fd in parents)
                    or parents[0] == parents[1] or not callable(check_original)):
                raise reader.Refusal('invalid_output')
            if self._sdk_parent_pair_borrowing:
                self.uncertain = True
                raise reader.Refusal('cleanup_uncertain')
            self._sdk_parent_pair_borrowing = True
            borrowed, epochs = [], []
            try:
                # Reserve capacity for BOTH fresh handles and their final fixed
                # observations before any native acquisition can have effects.
                if BASELINE_FDS + len(self.fds) + len(self.scans) + 2 > DESCRIPTORS:
                    raise reader.Refusal('descriptor_limit')
                if self.sdk_budget.metadata_bytes + 1536 > METADATA_BYTES:
                    raise reader.Refusal('output_limit')
                self.sdk_budget.metadata(512)
                for parent in parents:
                    fd = self._open_parent_directory(parent, check_original)
                    borrowed.append(fd)
                    epoch = self._sdk_parent_epochs.get(fd)
                    if epoch is None:
                        self.uncertain = True
                        raise reader.Refusal('cleanup_uncertain')
                    epochs.append(epoch)
                check_original()
                self.check()
                for parent, fd, epoch in zip(parents, borrowed, epochs):
                    if self._sdk_parent_epochs.get(fd) is not epoch:
                        self.uncertain = True
                        raise reader.Refusal('cleanup_uncertain')
                    original = os.fstat(parent)
                    current = os.fstat(fd)
                    flags = fcntl.fcntl(fd, fcntl.F_GETFL)
                    if (fd not in self.fds or os.get_inheritable(fd)
                            or flags & os.O_ACCMODE != os.O_RDONLY or not flags & os.O_NONBLOCK
                            or (reader.signature(original), original.st_uid, original.st_gid)
                            != (reader.signature(current), current.st_uid, current.st_gid)):
                        raise reader.Refusal('input_changed')
                self.check()
                if any(self._sdk_parent_epochs.get(fd) is not epoch
                       for fd, epoch in zip(borrowed, epochs)):
                    self.uncertain = True
                    raise reader.Refusal('cleanup_uncertain')
                return tuple(borrowed)
            except BaseException:
                if len(borrowed) != len(epochs):
                    self.uncertain = True
                for fd, epoch in reversed(tuple(zip(borrowed, epochs))):
                    if self._sdk_parent_epochs.get(fd) is not epoch:
                        self.uncertain = True
                        continue # Failed pair ownership never includes a replacement epoch.
                    if fd in self.fds:
                        try: self.close(fd)
                        except BaseException: self.uncertain = True
                raise
            finally:
                self._sdk_parent_pair_borrowing = False

        def close(self, fd):
            # A same-number/same-inode descriptor after a close return is a
            # different lifetime. Never inherit the reader's retry loop here.
            if fd not in self.fds or fd in self._sdk_close_attempted:
                self._sdk_close_reentered.add(fd)
                self.uncertain = True
                raise reader.Refusal('cleanup_uncertain')
            self._sdk_close_attempted.add(fd) # Before fallible identity/callbacks.
            identity = self.fds[fd]
            # A pending slot has no witnessed lifetime. Neither sampling nor
            # closing its number can establish ownership after first-sample failure.
            if identity is None:
                self.uncertain = True
                raise reader.Refusal('cleanup_uncertain')
            try:
                if reader.signature(os.fstat(fd))[:2] != identity:
                    raise reader.Refusal('cleanup_uncertain')
            except BaseException:
                self.uncertain = True
                raise reader.Refusal('cleanup_uncertain') from None
            if fd in self._sdk_close_reentered:
                self.uncertain = True
                raise reader.Refusal('cleanup_uncertain')
            try:
                os.close(fd)
            except BaseException:
                self.uncertain = True
                # The native close may have completed and its number may now
                # name a different lifetime. Preserve quarantine without a probe.
                raise reader.Refusal('cleanup_uncertain') from None
            try:
                os.fstat(fd)
            except OSError as error:
                if error.errno == errno.EBADF:
                    del self.fds[fd]
                    self._sdk_parent_epochs.pop(fd, None)
                    self._sdk_close_attempted.discard(fd)
                    return # Only a positive close plus EBADF retires this slot.
            except BaseException:
                self.uncertain = True
            self.uncertain = True
            raise reader.Refusal('cleanup_uncertain')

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

        def acquire_captured_support(self, raw_manifest, original_sdk):
            """Read exact bounded peers through both existing held copy grants.

            Supplied metadata is not a read grant: the complete peer path set
            must equal both previously acquired copy catalogs. No output is
            created and neither saved metadata nor these bytes admit execution.
            """
            if joint:
                self.check()
                raise reader.Refusal('invalid_output')
            manifest = support_manifest(raw_manifest, self.intent,
                                        self.intent['after_byte_length'], reader)
            if (not isinstance(original_sdk, SdkAcquisition)
                    or original_sdk.owner is not self or not self._copies_matching):
                raise reader.Refusal('invalid_output')
            self.fence(original_sdk)
            selected = self.intent['path'].encode('ascii')
            expected = {row['path'].encode('ascii'): row for row in manifest['files']}
            result = {}
            for group in self.groups:
                entries, _ = group['sets'][0]
                peers = {path for path, info in entries.items()
                         if stat.S_ISREG(info[2]) and path != selected}
                if peers != set(expected):
                    raise reader.Refusal('input_changed')
                for path, row in expected.items():
                    self.check()
                    signature = entries[path]
                    if signature[4] != row['byte_length']:
                        raise reader.Refusal('input_changed')
                    fd = self.group_entry(group, path)
                    try:
                        if reader.signature(os.fstat(fd)) != signature:
                            raise reader.Refusal('input_changed')
                        body = bytearray()
                        while len(body) <= row['byte_length']:
                            self.check()
                            count = min(8192, row['byte_length'] + 1 - len(body))
                            self.sdk_budget.read(count)
                            block = os.read(fd, count)
                            if not block: break
                            body.extend(block)
                        if (len(body) != row['byte_length']
                                or hashlib.sha256(body).hexdigest() != row['sha256']
                                or reader.signature(os.fstat(fd)) != signature):
                            raise reader.Refusal('input_changed')
                        try: body.decode('utf-8')
                        except UnicodeError:
                            raise reader.Refusal('input_changed') from None
                        if group['side'] == 'original':
                            self.sdk_budget.metadata(len(body) + _record_bytes(row))
                            result[row['path']] = bytes(body)
                    finally:
                        self.close(fd)
            self.fence(original_sdk)
            return MappingProxyType(result)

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
            if self._sdk_cleanup_running:
                self.uncertain = True
                raise reader.Refusal('cleanup_uncertain')
            self._sdk_cleanup_running = True
            try: self._finish_cleanup()
            finally: self._sdk_cleanup_running = False

        def _finish_cleanup(self):
            # Stop must not prevent cleanup, and one failure cannot abandon the
            # remaining acquisitions. Unknown closure keeps ownership uncertain.
            manager = self._workspace_manager
            process = getattr(manager, '_analyzer_process', None)
            if process is not None:
                try: process.drain()
                except BaseException: self.uncertain = True
            self._closed = True
            for scan in tuple(self.scans):
                try:
                    self.close_scan(scan)
                except BaseException:
                    self.uncertain = True
            transport = self._bootstrap_transport
            retirement = self._sdk_parent_retirement
            deferred = () if retirement is None else retirement[0]
            draining = [fd for fd in self.fds if fd not in {item[0] for item in deferred}]
            # Retain transport continuity through EVERY other owned close, not
            # merely through the insertion order of today's acquisitions.
            if transport is not None and transport.fd in draining:
                draining.remove(transport.fd)
                draining.append(transport.fd)
            for fd in draining:
                if retirement is not None and not self.uncertain:
                    try:
                        if any(self._sdk_parent_epochs.get(fd) is not epoch for fd, epoch in deferred):
                            raise reader.Refusal('cleanup_uncertain')
                        retirement[1]()
                    except BaseException: self.uncertain = True
                elif transport is not None and transport.fd in self.fds and not self.uncertain:
                    try: transport.cleanup_check()
                    except BaseException: self.uncertain = True
                try:
                    self.close(fd)
                except BaseException:
                    self.uncertain = True
            if retirement is not None:
                if self._sdk_parent_retirement_attempted:
                    self.uncertain = True
                else:
                    self._sdk_parent_retirement_attempted = True
                    if any(self._sdk_parent_epochs.get(fd) is not epoch for fd, epoch in deferred):
                        self.uncertain = True
                        for fd, epoch in deferred:
                            if self._sdk_parent_epochs.get(fd) is epoch:
                                try: self.close(fd)
                                except BaseException: self.uncertain = True
                    else:
                        if not self.uncertain:
                            try: retirement[1]()
                            except BaseException: self.uncertain = True
                        try: retirement[2]()
                        except BaseException: self.uncertain = True
                    if any(fd in self.fds for fd, _ in deferred):
                        self.uncertain = True
                    if not self.uncertain:
                        self._sdk_parent_retirement = None
            if self.uncertain or self.fds or self.scans:
                raise reader.Refusal('cleanup_uncertain')

    if joint:
        class JointReadonlyAcquisitionOwner(AcquisitionOwner, _JointReadonlyAcquisitionProfile):
            pass
        return JointReadonlyAcquisitionOwner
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
        if isinstance(owner, _JointReadonlyAcquisitionProfile):
            raise owner.sdk_reader.Refusal('invalid_output')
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


class OwnedAnalyzerProcess:
    """Retain one trusted caller's launch attempt before it can create a child.

    No PID/handle comes from request JSON. The fixed launcher must create
    this guard immediately before its one spawn, then adopt that returned handle.
    Until adoption, cleanup is uncertain rather than evidence of no child.
    """
    def __init__(self, workspace):
        workspace.analyzer_argv()
        pipes = workspace._analyzer_pipes
        if (workspace._analyzer_process is not None or pipes is None
                or pipes._closed or pipes.child is None or pipes.parent is None):
            raise workspace.reader.Refusal('invalid_output')
        self.workspace, self.owner = workspace, workspace.owner
        self._process = None
        self._settled = self._attempted = self._adopted = self._valid = False
        workspace._analyzer_process = self

    def adopt(self, process):
        if self._adopted or self._attempted or self._settled:
            raise self.workspace.reader.Refusal('invalid_output')
        # Retain the handle BEFORE fallible inspection; a failed adoption must
        # never abandon a possibly started owned child.
        self._adopted = True
        self._process = process
        if (type(getattr(process, 'pid', None)) is not int or process.pid <= 0
                or process.pid == os.getpid()
                or any(not callable(getattr(process, name, None))
                       for name in ('poll', 'terminate', 'kill', 'wait'))):
            self.owner.uncertain = True
            raise self.workspace.reader.Refusal('cleanup_uncertain')
        self._valid = True

    def drain(self):
        if self._settled: return
        process = self._process
        if self._attempted or process is None or not self._valid:
            self._attempted = True
            self.owner.uncertain = True
            raise self.workspace.reader.Refusal('cleanup_uncertain')
        self._attempted = True
        try:
            if process.poll() is None:
                try: process.terminate()
                except BaseException: pass  # Still attempt bounded kill/wait.
            try: code = process.wait(timeout=0.5)
            except BaseException:
                try: process.kill()
                except BaseException: pass
                code = process.wait(timeout=2)
            if type(code) is not int or process.poll() is None:
                raise ValueError('Analyzer exit unconfirmed.')
            self._settled = True
        except BaseException:
            self.owner.uncertain = True
            raise self.workspace.reader.Refusal('cleanup_uncertain') from None


class OwnedAnalyzerPipes:
    """Single-use raw pipes; all six descriptors join the existing owner ledger.

    Raw child descriptors avoid a second buffered-stream closer racing the
    owner's terminal FD drain. This object does not launch or own a process.
    """
    def __init__(self, workspace):
        workspace.analyzer_argv()
        if workspace._analyzer_pipes is not None:
            raise workspace.reader.Refusal('invalid_output')
        self.workspace, self.owner = workspace, workspace.owner
        self._used = self._closed = False
        self._pairs = []
        self.child = self.parent = None
        workspace._analyzer_pipes = self

    def acquire(self):
        owner = self.owner
        owner.check()
        if self._used or self._closed: raise self.workspace.reader.Refusal('invalid_output')
        self._used = True
        for _ in range(3):
            owner.reserve()
            used = BASELINE_FDS + len(owner.fds) + len(owner.scans)
            if used + 2 > DESCRIPTORS: raise self.workspace.reader.Refusal('descriptor_limit')
            owner.peak = max(owner.peak, used + 2)
            try: pair = os.pipe()
            except BaseException:
                owner.uncertain = True
                raise self.workspace.reader.Refusal('cleanup_uncertain') from None
            # Register BOTH returns before the first fallible fstat/flag read.
            self._pairs.append(pair)
            for fd in pair: owner.fds[fd] = None
            try:
                for fd in pair:
                    owner.acquired(fd)
                    if not stat.S_ISFIFO(os.fstat(fd).st_mode) or os.get_inheritable(fd):
                        raise self.workspace.reader.Refusal('cleanup_uncertain')
            except BaseException:
                owner.uncertain = True
                raise self.workspace.reader.Refusal('cleanup_uncertain') from None
        stdin, stdout, stderr = self._pairs
        child = (stdin[0], stdout[1], stderr[1])
        parent = (stdin[1], stdout[0], stderr[0])
        for fd in parent: os.set_blocking(fd, False)
        owner.check()
        self.child, self.parent = child, parent
        return self

    def close(self):
        if self._closed: raise self.workspace.reader.Refusal('invalid_output')
        self._closed = True
        for pair in self._pairs:
            for fd in pair:
                if fd in self.owner.fds:
                    try: self.owner.close(fd)
                    except BaseException: self.owner.uncertain = True
        if self.owner.uncertain: raise self.workspace.reader.Refusal('cleanup_uncertain')


class LinkedAnalyzerProtocol:
    """Bounded sequential protocol state; no transport or execution capability."""
    def __init__(self, reader, *, check):
        self.reader, self.check = reader, check
        self._step = 0
        self._failed = False
        self._pending = None
        self._bytes = self._notifications = 0

    def _refuse(self, reason):
        self._failed = True
        raise self.reader.Refusal(reason)

    def _check(self):
        if self._failed: raise self.reader.Refusal('protocol')
        try: self.check()
        except BaseException:
            self._failed = True
            raise

    def begin(self, identifier):
        self._check()
        if (self._pending is not None or self._step >= 4
                or identifier != str(self._step + 1)):
            self._refuse('protocol')
        self._pending = identifier

    def frame(self, raw):
        self._check()
        if type(raw) is not bytes or not raw or len(raw) > 32768:
            self._refuse('output_limit')
        if len(raw) > 65536 - self._bytes:
            self._refuse('output_limit')
        self._bytes += len(raw)
        try: value = json.loads(raw.decode('utf-8'), object_pairs_hook=self.reader.unique)
        except (ValueError, UnicodeError):
            self._refuse('protocol')
        if not isinstance(value, dict): self._refuse('protocol')
        if 'id' in value:
            if (set(value) != {'id', 'result'} or self._pending is None
                    or type(value['id']) is not str or value['id'] != self._pending
                    or not isinstance(value['result'], dict)):
                self._refuse('protocol')
            result = value['result']
            if self._pending == '1' and result != {'version':'1.40.1'}:
                self._refuse('unsupported_sdk')
            self._step += 1
            self._pending = None
            return result
        if (not set(value) <= {'event', 'params'} or not isinstance(value.get('event'), str)
                or re.fullmatch(r'[A-Za-z][A-Za-z0-9_.]{0,79}', value['event']) is None
                or value['event'] == 'server.error'
                or 'params' in value and not isinstance(value['params'], dict)):
            self._refuse('protocol')
        self._notifications += 1
        if self._notifications > 128: self._refuse('output_limit')
        return None

    @property
    def complete(self):
        return not self._failed and self._step == 4 and self._pending is None


def linked_analyzer_findings(errors, selected_path, text, reader):
    """Validate only exact selected-file findings using Dart UTF-16 units."""
    if not isinstance(errors, list) or len(errors) > 100:
        raise reader.Refusal('output_limit')
    try: units = len(text.encode('utf-16-le')) // 2
    except UnicodeError: raise reader.Refusal('protocol') from None
    result = []
    for error in errors:
        if not isinstance(error, dict) or not isinstance(error.get('location'), dict):
            raise reader.Refusal('protocol')
        location = error['location']
        if location.get('file') != selected_path: raise reader.Refusal('protocol')
        row = {key:error.get(key) for key in ('severity', 'type', 'code', 'message')}
        row.update(offset=location.get('offset'), length=location.get('length'),
                   line=location.get('startLine'), column=location.get('startColumn'))
        if (any(not isinstance(row[key], str) for key in ('severity', 'type', 'code', 'message'))
                or row['severity'] not in ('ERROR', 'WARNING', 'INFO')
                or re.fullmatch(r'[A-Z_]{1,80}', row['type']) is None
                or re.fullmatch(r'[a-z0-9_]{1,120}', row['code']) is None
                or '\0' in row['message']
                or any(type(row[key]) is not int for key in ('offset', 'length', 'line', 'column'))
                or row['offset'] < 0 or row['length'] < 0 or row['offset'] + row['length'] > units
                or not 1 <= row['line'] <= units + 1 or not 1 <= row['column'] <= units + 1):
            raise reader.Refusal('protocol')
        try: message_units = len(row['message'].encode('utf-16-le')) // 2
        except UnicodeError: raise reader.Refusal('protocol') from None
        if not 1 <= message_units <= 2048: raise reader.Refusal('protocol')
        result.append(row)
        if len(reader.canonical(result).encode('utf-8')) > 16384:
            raise reader.Refusal('output_limit')
    return result


def _workspace_source_layout(selected_path, source, support=()):
    """Plan already validated bytes without acquiring files or staging authority."""
    sources = dict(support)
    sources[selected_path] = source
    directories = {b'source'}
    for path in sources:
        parts = ('source/' + path).encode('ascii').split(b'/')[:-1]
        directories.update(b'/'.join(parts[:count]) for count in range(1, len(parts) + 1))
    ordered = tuple(sorted(directories, key=lambda path: (path.count(b'/'), path)))
    return MappingProxyType(sources), ordered


class NonexecutingJobWorkspace:
    """One-use SDK/source preparation with an explicit fixed SDK-tool consumer.

    Preparation alone grants no execution authority. Only the explicit fixed
    analyzer consumers use this original owner for their confined SDK exchanges.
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
        self._support = data['version'] == 2
        self._selected_path = compared['path'] if self._support else 'lib/main.dart'
        support = owner.acquire_captured_support(data['support_manifest'], original_sdk) if self._support else ()
        self._sources, self._source_directories = _workspace_source_layout(
            self._selected_path, self._source, support)
        self._expected_sdk = data['sdk_identity']
        self._sdk_grant = self.clone = None
        self._analyzer_inputs = False
        self._analyzer_pipes = None
        self._analyzer_process = None
        self._handshake_attempted = False
        self._publisher_attempted = False
        self._publisher_process = None
        self._publisher_output_bytes = 0
        self._started = self._prepared = self._removed = self._terminal = False
        self._retired_signature = None
        self._retirements = []
        self.root = self.sdk_path = self.source_path = self.work_path = None
        owner._workspace_manager = self

    def analyzer_handshake(self):
        """One fixed version/shutdown exchange on this original verified clone.

        This never runs project source or yields a reusable execution grant.
        Publisher checks, analyzer pipes and exact process stay on this owner.
        """
        return self._run_fixed_analyzer(selected_file=False)

    def selected_file_diagnostics(self):
        """Return only validated selected-file findings on this original clone."""
        return self._run_fixed_analyzer(selected_file=True)

    def _run_fixed_analyzer(self, *, selected_file):
        import select
        import subprocess
        import resource
        if type(selected_file) is not bool:
            raise self.reader.Refusal('invalid_output')
        self.owner.check()
        if (not self._prepared or self._terminal or not self._analyzer_inputs
                or self._handshake_attempted or self._publisher_attempted
                or self._analyzer_pipes is not None
                or self._analyzer_process is not None):
            raise self.reader.Refusal('invalid_output')
        self._handshake_attempted = True
        owner = self.owner
        pipes = guard = None
        try:
            self.fence()
            publishers = self.review_publishers()
            pipes = OwnedAnalyzerPipes(self).acquire()
            argv = self.analyzer_argv()
            used = BASELINE_FDS + len(owner.fds) + len(owner.scans)
            if used + 2 > DESCRIPTORS: # Popen's temporary exec-error pipe.
                raise self.reader.Refusal('descriptor_limit')
            owner.peak = max(owner.peak, used + 2)
            guard = OwnedAnalyzerProcess(self) # Before constructor entry.
            def limits():
                os.umask(0o077)
                resource.setrlimit(resource.RLIMIT_CORE, (0, 0))
                resource.setrlimit(resource.RLIMIT_CPU, (20, 20))
                resource.setrlimit(resource.RLIMIT_FSIZE, (33554432, 33554432))
                resource.setrlimit(resource.RLIMIT_NOFILE, (128, 128))
            guard.adopt(subprocess.Popen(list(argv), stdin=pipes.child[0],
                stdout=pipes.child[1], stderr=pipes.child[2],
                cwd=self.work_path, env={'PATH':'/usr/bin:/bin','LANG':'en_US.UTF-8'},
                close_fds=True, preexec_fn=limits))
            for fd in pipes.child: owner.close(fd)
            protocol = self.analyzer_protocol()
            def request(identifier, method, params=None):
                protocol.begin(identifier)
                value = dict(id=identifier, method=method)
                if params is not None: value['params'] = params
                packet = json.dumps(value,
                                    separators=(',', ':')).encode() + b'\n'
                offset = 0
                while offset < len(packet):
                    owner.check()
                    try:
                        written = os.write(pipes.parent[0], packet[offset:])
                    except BlockingIOError:
                        select.select([], [pipes.parent[0]], [],
                            max(0, min(.02, owner.deadline - time.monotonic())))
                        continue
                    if not 0 < written <= len(packet) - offset:
                        raise self.reader.Refusal('protocol')
                    offset += written
            request('1', 'server.getVersion')
            stdout, stderr = pipes.parent[1:]
            buffers = {stdout:bytearray(), stderr:bytearray()}
            eof = set()
            total = 0
            version = shutdown = False
            phase, findings = 0, None
            process = guard._process
            while len(eof) < 2 or process.poll() is None:
                owner.check()
                reading = [fd for fd in buffers if fd not in eof]
                ready = select.select(reading, [], [],
                    max(0, min(.02, owner.deadline - time.monotonic())))[0]
                for fd in ready:
                    block = os.read(fd, min(4096, 65537 - total))
                    if not block:
                        eof.add(fd)
                        continue
                    total += len(block)
                    if total > 65536: raise self.reader.Refusal('output_limit')
                    if fd == stderr: raise self.reader.Refusal('unavailable')
                    buffers[fd].extend(block)
                    while b'\n' in buffers[fd]:
                        line, _, remaining = buffers[fd].partition(b'\n')
                        buffers[fd] = bytearray(remaining)
                        if not 0 < len(line) <= 32768:
                            raise self.reader.Refusal('output_limit')
                        raw = bytes(line)
                        # Empty roots/shutdown replies may have exact id-only
                        # acknowledgements. Normalize only the pending fixed
                        # phase; the shared strict frame parser stays unchanged.
                        empty_ack = ('2' if phase == 1 else '4') if selected_file else '2'
                        if (not shutdown and version
                                and (not selected_file or phase in (1, 3))):
                            value = json.loads(raw.decode('utf-8'),
                                               object_pairs_hook=self.reader.unique)
                            if value == {'id':empty_ack}:
                                raw = json.dumps(dict(id=empty_ack, result={}),
                                    separators=(',', ':')).encode('utf-8')
                        result = protocol.frame(raw)
                        if result is not None:
                            if phase == 0:
                                version, phase = True, 1
                                if selected_file:
                                    request('2', 'analysis.setAnalysisRoots',
                                            dict(included=[self.root + '/source'], excluded=[]))
                                else: request('2', 'server.shutdown')
                            elif selected_file and phase == 1 and result == {}:
                                phase = 2
                                request('3', 'analysis.getErrors', dict(file=self.source_path))
                            elif selected_file and phase == 2 and set(result) == {'errors'}:
                                findings = self.analyzer_findings(result['errors'])
                                phase = 3
                                request('4', 'server.shutdown')
                            elif result == {} and (not selected_file or phase == 3):
                                shutdown, phase = True, 4
                            else: raise self.reader.Refusal('protocol')
                    if len(buffers[fd]) > 32768:
                        raise self.reader.Refusal('output_limit')
            guard.drain()
            owner.check()
            if (not version or not shutdown or buffers[stdout]
                    or process.poll() != 0
                    or selected_file and (not protocol.complete or findings is None)):
                raise self.reader.Refusal('protocol')
            self.fence()
            facts = dict(publishers, protocol_version='1.40.1', shutdown_completed=True)
            if selected_file:
                facts.update(selected_file_only=True, findings=findings)
            return MappingProxyType(facts)
        except (OSError, ValueError, TypeError, UnicodeError):
            raise self.reader.Refusal('protocol') from None
        finally:
            try:
                if guard is not None:
                    guard.drain()
            finally:
                if pipes is not None and not pipes._closed:
                    pipes.close()
            if owner.uncertain:
                raise self.reader.Refusal('cleanup_uncertain')
            owner.check() # Late Stop/deadline during known pipe closure wins.

    def review_publishers(self):
        """Fresh private-snapshot observations, never SDK execution authority.

        Only a live original workspace can call this once. The native fixed
        purpose must consume these facts after its own result/retirement fences.
        """
        self.owner.check()
        if (not self._prepared or self._terminal
                or self._publisher_attempted):
            raise self.reader.Refusal('invalid_output')
        self._publisher_attempted = True
        self._publisher_output_bytes = 0
        self.fence()
        for relative, identifier in (
                ('bin/dartaotruntime', 'dartaotruntime'),
                ('bin/snapshots/analysis_server_aot.dart.snapshot',
                 'analysis_server_aot.dart')):
            self.fence()
            self._review_publisher_component(relative, identifier)
            self.fence()
        return MappingProxyType(dict(publisher_checked=True, components=2))

    def _review_publisher_component(self, relative, identifier):
        import select
        import subprocess
        owner = self.owner
        owner.check()
        # Pipe pair plus Popen's /dev/null and exec-error pipe pair. No competing
        # launch or SDK reads can consume this original synchronous reservation.
        used = BASELINE_FDS + len(owner.fds) + len(owner.scans)
        if used + 5 > DESCRIPTORS:
            raise self.reader.Refusal('descriptor_limit')
        owner.peak = max(owner.peak, used + 5)
        read_fd = write_fd = process = None
        attempted = valid = settled = False
        pipe_attempted = pipes_ready = False
        try:
            pipe_attempted = True
            pair = os.pipe()
            read_fd, write_fd = pair
            # Retain BOTH created descriptors before either fallible identity
            # acquisition. A failed first adoption must not abandon its peer.
            owner.fds[read_fd] = None
            owner.fds[write_fd] = None
            owner.acquired(read_fd)
            owner.acquired(write_fd)
            pipes_ready = True
            os.set_blocking(read_fd, False)
            requirement = ('=anchor apple generic and certificate leaf[subject.OU] '
                           '= "S8QB4VV633" and identifier "' + identifier + '"')
            self.fence()
            attempted = True # Retain possible launch before constructor entry.
            process = subprocess.Popen(
                ['/usr/bin/codesign', '--verify', '--strict', '-R', requirement,
                 self.sdk_path + '/' + relative], stdin=subprocess.DEVNULL,
                stdout=write_fd, stderr=write_fd, close_fds=True,
                env={'PATH': '/usr/bin:/bin', 'LANG': 'C'})
            self._publisher_process = process # Before any fallible inspection.
            valid = (type(process.pid) is int and process.pid > 0
                     and process.pid != os.getpid()
                     and all(callable(getattr(process, name, None))
                             for name in ('poll', 'terminate', 'kill', 'wait')))
            if not valid:
                owner.uncertain = True
                raise self.reader.Refusal('cleanup_uncertain')
            owner.close(write_fd)
            write_fd = None
            eof = False
            while not eof or process.poll() is None:
                owner.check()
                if not eof:
                    ready, _, _ = select.select([read_fd], [], [],
                        max(0, min(.02, owner.deadline - time.monotonic())))
                    if ready:
                        block = os.read(read_fd,
                            min(1024, 4097 - self._publisher_output_bytes))
                        if not block:
                            eof = True
                        else:
                            self._publisher_output_bytes += len(block)
                            if self._publisher_output_bytes > 4096:
                                raise self.reader.Refusal('output_limit')
                else:
                    time.sleep(max(0, min(.01, owner.deadline - time.monotonic())))
            code = process.wait(timeout=.5)
            settled = True
            owner.check()
            if code != 0:
                raise self.reader.Refusal('unavailable')
        finally:
            if pipe_attempted and not pipes_ready:
                owner.uncertain = True
            if attempted and process is None:
                owner.uncertain = True
            if process is not None and valid and not settled:
                try:
                    if process.poll() is None:
                        process.terminate()
                    try:
                        process.wait(timeout=.5)
                    except BaseException:
                        process.kill()
                        process.wait(timeout=.5)
                    settled = True
                except BaseException:
                    owner.uncertain = True
            for fd in (read_fd, write_fd):
                if fd is not None and fd in owner.fds:
                    try:
                        owner.close(fd)
                    except BaseException:
                        owner.uncertain = True
            if attempted and (not valid or not settled):
                owner.uncertain = True
            if owner.uncertain:
                raise self.reader.Refusal('cleanup_uncertain')

    def prepare_and_retire(self):
        return self._prepare_and_retire(analyzer_inputs=False)

    def prepare_analyzer_inputs_and_retire(self):
        """Fixed input data only; this never launches or admits an analyzer."""
        return self._prepare_and_retire(analyzer_inputs=True)

    def review_publishers_and_retire(self):
        """Fixed OS observations only, released after whole original cleanup."""
        return self._prepare_and_retire(analyzer_inputs=False, publisher_review=True)

    def handshake_and_retire(self):
        """Release startup facts only after this whole original owner retires."""
        return self._prepare_and_retire(analyzer_inputs=False, handshake=True)

    def selected_file_diagnostics_and_retire(self):
        """Expose selected-file findings only after whole original cleanup."""
        return self._prepare_and_retire(analyzer_inputs=False, selected_file=True)

    def _prepare_and_retire(self, *, analyzer_inputs, publisher_review=False,
                            handshake=False, selected_file=False):
        """Complete one fixed staging/tool cycle; expose facts only after cleanup.

        The caller must already retain this original workspace and its bootstrap
        capability. Neither a request nor the returned facts convey authority.
        Cleanup failure deliberately dominates preparation failure.
        """
        if (self._started or self._terminal or self._analyzer_inputs
                or any(type(value) is not bool for value in (
                    analyzer_inputs, publisher_review, handshake, selected_file))
                or sum((publisher_review, analyzer_inputs, handshake, selected_file)) > 1):
            raise self.reader.Refusal('invalid_output')
        counts = None
        try:
            if analyzer_inputs or handshake or selected_file: self.prepare(analyzer_inputs=True)
            else: self.prepare()
            self.fence()
            counts = dict(source_files=len(self._sources),
                          source_bytes=sum(len(body) for body in self._sources.values()))
            if publisher_review:
                counts.update(self.review_publishers())
            if handshake:
                counts.update(self.analyzer_handshake())
            if selected_file:
                counts.update(self.selected_file_diagnostics())
            if analyzer_inputs:
                counts.update(analyzer_inputs=True, work_files=2,
                              work_bytes=self.owner.sdk_budget.work_bytes)
        finally:
            self.cleanup()
        if (not self._terminal or not self._removed or self.owner.uncertain
                or self.owner.fds or self.owner.scans):
            raise self.reader.Refusal('cleanup_uncertain')
        return MappingProxyType(dict(staged=True, retired=True, **counts))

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

    def _source_file(self, relative, source):
        self._stage_regular_file(b'source/' + relative.encode('ascii'), source, work=False)

    def _stage_regular_file(self, path, source, *, work):
        owner, grant = self.owner, self.grant
        charge = (owner.sdk_budget.work if work else
                  lambda count:owner.sdk_budget.source(count, captured_support=self._support))
        parent = grant._output_open(path.rsplit(b'/', 1)[0])
        fd = None
        try:
            try:
                owner.reserve()
                fd = owner.acquired(os.open(path.rsplit(b'/', 1)[-1], os.O_WRONLY | os.O_CREAT | os.O_EXCL |
                    os.O_NOFOLLOW | os.O_NONBLOCK, 0o600, dir_fd=parent))
                info = self._remember(path, fd)
                if not stat.S_ISREG(info.st_mode) or info.st_nlink != 1:
                    raise self.reader.Refusal('input_changed')
            except BaseException:
                owner.uncertain = True
                raise self.reader.Refusal('cleanup_uncertain') from None
            offset = 0
            while offset < len(source):
                owner.check()
                body = source[offset:]
                remaining = (16384 - owner.sdk_budget.work_bytes if work else
                             (65536 if self._support else 16384) - owner.sdk_budget.source_bytes)
                if len(body) > remaining:
                    raise self.reader.Refusal('output_limit')
                try: count = os.write(fd, body)
                except BaseException:
                    charge(len(body))
                    raise
                if not 0 < count <= len(body): raise self.reader.Refusal('invalid_output')
                charge(count)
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
            owner.sdk_budget.read(len(source) + 1)
            actual = os.read(fd, len(source) + 1)
            if actual != source: raise self.reader.Refusal('input_changed')
        finally: owner.close(fd)

    def _prepare_analyzer_inputs(self):
        # Fixed ASG files only, through the same exclusive descriptor/identity
        # ledger as sources. Tested memory-only byte-store startup needs these
        # empty directories, but receives no dynamic-output or process grant.
        source = self.root + '/source'
        work = self.root + '/work'
        sdk = self.clone.root
        reads = (sdk, source, work, '/System', '/usr', '/bin', '/sbin', '/Library',
                 '/private/etc', '/private/var/db', '/private/preboot', '/dev')
        subpaths = ' '.join('(subpath ' + json.dumps(path) + ')' for path in reads)
        cache_directories = (b'work/cache', b'work/cache/.analysis-driver',
                             b'work/cache/.plugin_manager', b'work/cache/.prompts')
        for path in cache_directories: self._mkdir(path)
        policy = '\n'.join((
            '(version 1)', '(deny default)', '(allow process-exec sysctl-read)',
            '(deny syscall-unix (syscall-number SYS_setsid SYS_setpgid SYS_posix_spawn))',
            '(allow signal (target same-sandbox))',
            '(allow mach-lookup (global-name "com.apple.cfprefsd.daemon") (global-name "com.apple.system.logger") (global-name "com.apple.logd") (global-name "com.apple.trustd"))',
            '(allow file-read-metadata)', '(allow file-read-data (literal "/"))',
            '(allow file-read* ' + subpaths + ')',
            '(allow file-write* (literal "/dev/null"))',
        )) + '\n'
        from pathlib import Path
        package = json.dumps(dict(configVersion=2, packages=[dict(name='isolated_fixture',
            rootUri=Path(source).as_uri() + '/', packageUri='lib/', languageVersion='3.0')]),
            separators=(',', ':'))
        files = ((b'work/policy.sb', policy.encode()),
                 (b'work/package_config.json', package.encode()))
        if sum(len(body) for _, body in files) > 16384 - self.owner.sdk_budget.work_bytes:
            raise self.reader.Refusal('output_limit')
        for path, body in files:
            self._stage_regular_file(path, body, work=True)
        for path in (*reversed(cache_directories), b'work'):
            fd = self.grant._output_open(path)
            try:
                os.fchmod(fd, 0o500)
                self._remember(path, fd)
            finally: self.owner.close(fd)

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

    def prepare(self, *, analyzer_inputs=False):
        owner, grant = self.owner, self.grant
        owner.check()
        if type(analyzer_inputs) is not bool:
            raise self.reader.Refusal('invalid_output')
        if self._started or self._terminal: raise self.reader.Refusal('invalid_output')
        self._validate_join()
        if sum(map(len, self._sources.values())) > (65536 if self._support else 16384) - owner.sdk_budget.source_bytes:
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
            for path in (b'sdk-slot', *self._source_directories, b'work'): self._mkdir(path)
            for relative, source in self._sources.items():
                self._source_file(relative, source)
            for path in (*reversed(self._source_directories), b''):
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
            if analyzer_inputs:
                self._prepare_analyzer_inputs()
                self._analyzer_inputs = True
            for key, value in grant._records.items():
                owner.sdk_budget.metadata(_record_bytes([key.decode('ascii'), value]))
            grant._records = MappingProxyType(dict(grant._records))
            self._sdk_record_count = len(self._sdk_grant._records)
            self._prepared = True
            self.sdk_path, self.source_path, self.work_path = (
                self.clone.root, self.root + '/source/' + self._selected_path, self.root + '/work')
            self.fence()
            return self
        except BaseException:
            if owner.uncertain: raise self.reader.Refusal('cleanup_uncertain') from None
            raise

    def analyzer_argv(self):
        """Fixed memory-only argv from a live, fully fenced owned workspace.

        These labels grant no process execution. The caller must separately own
        the process/pipe lifecycle, inherited group and shared deadline before
        launching anything; raw requests and historical metadata cannot opt in.
        """
        if not self._prepared or self._terminal or not self._analyzer_inputs:
            raise self.reader.Refusal('invalid_output')
        self.fence()
        return ('/usr/bin/sandbox-exec', '-f', self.work_path + '/policy.sb',
                self.sdk_path + '/bin/dartaotruntime',
                self.sdk_path + '/bin/snapshots/analysis_server_aot.dart.snapshot',
                '--protocol=analyzer', '--client-id=asg-isolated-file-diagnostics',
                '--dart-sdk=' + self.sdk_path, '--cache=' + self.work_path + '/cache',
                '--packages=' + self.work_path + '/package_config.json',
                '--disable-file-byte-store')

    def analyzer_protocol(self):
        self.analyzer_argv()  # Live fixed-input admission plus global fence.
        return LinkedAnalyzerProtocol(self.reader, check=self.owner.check)

    def analyzer_findings(self, errors):
        self.analyzer_argv()
        rows = linked_analyzer_findings(errors, self.source_path,
                                        self._source.decode('utf-8'), self.reader)
        self.owner.sdk_budget.metadata(len(self.reader.canonical(rows).encode('utf-8')))
        return rows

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
            if self._analyzer_process is not None:
                self._analyzer_process.drain()
            if self._analyzer_pipes is not None and not self._analyzer_pipes._closed:
                self._analyzer_pipes.close()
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
SUPPORT_PROFILE = 'explicit-linked-captured-dart-support-v2'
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



# Pure JOINT SDK wire protocol; caller retains its own module/consent checks.
JOINT_SDK_PROFILE='explicit-joint-isolated-sdk-review-v1'


JOINT_SDK_KEYS=('version','scope','review_profile','comparison_request','comparison_receipt_sha256','sdk_root','review_id','source_verified','mutation_authorized','execution_authorized')


JOINT_SDK_LINEAGE=('root','metadata_root','common_root','python','original_copy','proposed_copy','copy_history_sha256','edit_history_sha256','copy_attempt_id','edit_attempt_id','copy_request_sha256','copy_receipt_sha256','edit_request_sha256','edit_receipt_sha256','source_request_sha256','source_record_sha256','joint_context_sha256','document_context_sha256','joint_plan_sha256','joint_proposal_sha256','joint_history_sha256','fresh_read_request_sha256','fresh_read_receipt_sha256')


def joint_sdk_review_binding(data,compared,digest):
    return dict(version=1,scope='imported-joint-dart-sdk-review',review_profile=JOINT_SDK_PROFILE,request_sha256=digest,review_id=data['review_id'],comparison_request_sha256=hashlib.sha256(data['comparison_request'].encode()).hexdigest(),comparison_receipt_sha256=data['comparison_receipt_sha256'],**{k:compared[k] for k in JOINT_SDK_LINEAGE},sdk_root=data['sdk_root'])


def joint_sdk_review_response(data, compared, digest, reader, *, reason=None, sdk=None, counts=None):
    if reason is not None and reason not in REFUSAL_REASONS:
        raise ValueError('Invalid SDK refusal reason.')
    result = joint_sdk_review_binding(data, compared, digest)
    result.update(status='refused' if reason else 'reviewed', reason=reason,
        sdk_identity=None if reason else sdk,
        descriptor_peak=None if reason else counts['descriptor_peak'],
        read_bytes=None if reason else counts['read_bytes'],
        metadata_bytes=None if reason else counts['metadata_bytes'],
        source_verified=False, project_verified=False, mutation_authorized=False,
        execution_authorized=False, recorded_at=reader.timestamp())
    return result


def joint_sdk_review_request(raw, comparison, reader):
    """Strict supplied-data preflight. It never creates ownership or read consent."""
    if not isinstance(raw, str) or len(raw.encode('utf-8')) > REQUEST_LIMIT:
        raise ValueError('Invalid SDK review request.')
    data = json.loads(raw, object_pairs_hook=reader.unique)
    if (not isinstance(data, dict) or set(data) != set(JOINT_SDK_KEYS)
            or type(data['version']) is not int or data['version'] != 1
            or data['scope'] != 'imported-joint-dart-sdk-review-request'
            or data['review_profile'] != JOINT_SDK_PROFILE
            or not isinstance(data['comparison_request'], str)
            or not reader.label(data['comparison_receipt_sha256'], 64)
            or not reader.label(data['review_id'], 32, True)
            or not _sdk_path(data['sdk_root'], reader)
            or any(data[key] is not False for key in ('source_verified', 'mutation_authorized', 'execution_authorized'))):
        raise ValueError('Invalid SDK review request.')
    compared = comparison.joint_request(data['comparison_request'], reader)
    protected = [compared[key] for key in ('root', 'metadata_root', 'common_root', 'python',
        'original_destination', 'original_copy', 'proposed_destination', 'proposed_copy')]
    protected.extend((compared['original_destination'] + '/' + compared['original_run'],
        compared['proposed_destination'] + '/' + compared['proposed_run'],
        os.path.dirname(compared['python'])))
    if any(reader.overlaps(data['sdk_root'], value) for value in protected):
        raise ValueError('Invalid SDK review geometry.')
    canonical = reader.canonical({key: data[key] for key in JOINT_SDK_KEYS})
    if canonical != raw:
        raise ValueError('Noncanonical SDK review request.')
    digest = hashlib.sha256(raw.encode('utf-8')).hexdigest()
    worst = joint_sdk_review_response(data, compared, digest, reader, reason='cleanup_uncertain')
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


def _require_sdk_transport_interface(transport):
    # Fail fast on wrong-phase/incomplete internal objects BEFORE readonly
    # acquisition. Callable shape is not provenance: bind/adopt must still
    # authenticate the actual original owner, captured modules and input scope.
    if transport is None:
        return
    finish = None
    try:
        finish = getattr(transport, 'finish', None)
        if (not callable(finish) or not callable(getattr(transport, 'bind', None))
                or not callable(getattr(transport, 'adopt', None))):
            raise ValueError('Invalid fixed SDK transport interface.')
    except BaseException as error:
        if callable(finish):
            finish(None)  # Known unused finalizer once; never invent a retire grant.
        if not isinstance(error, Exception):
            raise
        raise ValueError('Invalid fixed SDK transport interface.') from error


def review_sdk(raw, candidate, comparison, reader, *, deadline=None, _transport=None):
    """Observe a fresh matching pair and SDK, then clear all facts on any refusal.

    The selected SDK is never executed. External SDK labels are constructed only
    after global original-baseline fences AND confirmed whole-owner cleanup.
    Durable current journals and one-use read consent remain the caller's duty.
    """
    _require_sdk_transport_interface(_transport)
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
        owner._validate_sdk_request(raw, candidate, comparison, reader)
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
    return dict(version=1, scope='imported-linked-dart-diagnostics', diagnostics_profile=data['diagnostics_profile'],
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


def support_manifest(raw,comparison,selected_length,reader):
    if not isinstance(raw,str) or len(raw.encode('utf-8'))>8192:raise ValueError('Invalid support scope.')
    m=json.loads(raw,object_pairs_hook=reader.unique)
    if (not isinstance(m,dict) or list(m)!=['version','selected_path','selected_byte_length','files']
        or type(m['version']) is not int or m['version']!=1 or m['selected_path']!=comparison['path']
        or type(m['selected_byte_length']) is not int or m['selected_byte_length']!=selected_length
        or not isinstance(m['files'],list) or not 1<=len(m['files'])<=3):raise ValueError('Invalid support scope.')
    paths=[m['selected_path']];total=selected_length
    for row in m['files']:
        if (not isinstance(row,dict) or list(row)!=['path','byte_length','sha256'] or not isinstance(row['path'],str)
            or type(row['byte_length']) is not int or not 0<=row['byte_length']<=32768
            or not isinstance(row['sha256'],str) or re.fullmatch(r'[a-f0-9]{64}',row['sha256'],re.ASCII) is None):raise ValueError('Invalid support entry.')
        paths.append(row['path']);total+=row['byte_length']
    for p in paths:
        if not isinstance(p,str) or not 1<=len(p)<=512:raise ValueError('Invalid support path.')
        parts=p.split('/')
        if (not 2<=len(parts)<=16 or parts[0] not in ('lib','test') or not parts[-1].endswith('.dart')
            or any(x in ('.','..') or re.fullmatch(r'[A-Za-z0-9_][A-Za-z0-9_.-]{0,127}',x,re.ASCII) is None for x in parts)):raise ValueError('Invalid support path.')
    folded=[p.lower() for p in paths]
    if (len(set(folded))!=len(paths) or total>65536 or not 0<selected_length<=16384
        or any(other.startswith(p+'/') for p in folded for other in folded)
        or [r['path'] for r in m['files']]!=sorted(r['path'] for r in m['files'])
        or json.dumps(m,separators=(',',':'),ensure_ascii=False)!=raw):raise ValueError('Invalid support manifest.')
    return m



def diagnostics_request(raw, comparison, reader):
    """Validate labels/exact selected bytes only; never stage or run an analyzer."""
    if not isinstance(raw, str) or len(raw.encode('utf-8')) > REQUEST_LIMIT:
        raise ValueError('Invalid linked diagnostics request.')
    data = json.loads(raw, object_pairs_hook=reader.unique)
    keys = list(DIAGNOSTICS_KEYS)
    if isinstance(data, dict) and type(data.get('version')) is int and data['version'] == 2:
        keys.insert(keys.index('source_verified'), 'support_manifest')
    if (not isinstance(data, dict) or set(data) != set(keys)
            or type(data['version']) is not int or data['version'] not in (1, 2)
            or data['scope'] != 'imported-linked-dart-diagnostics-request'
            or data['diagnostics_profile'] != (PROFILE if data['version'] == 1 else SUPPORT_PROFILE)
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
    if data['version'] == 2:
        support_manifest(data['support_manifest'], compared, len(selected), reader)
    if reader.canonical({key: data[key] for key in keys}) != raw:
        raise ValueError('Noncanonical linked diagnostics request.')
    digest = hashlib.sha256(raw.encode('utf-8')).hexdigest()
    worst = diagnostics_refusal(data, reviewed, compared, digest, reader, 'cleanup_uncertain')
    worst['recorded_at'] = '9999-12-31T23:59:59.123456Z'
    if _canonical_capacity(worst) > RECEIPT_LIMIT:
        raise ValueError('Insufficient diagnostics refusal capacity.')
    return data, reviewed, compared, sdk


def _captured_sdk_transport(producer, snapshot):
    """Private adapter; original producer bind/adopt still supply all authority."""
    diagnostic, comparison, reader, candidate, raw = snapshot
    if diagnostic.__dict__ is not globals():
        raise ValueError('snapshot_sdk_module')

    class Transport:
        def __init__(self):
            self.owner = None
            self.fd = None
            self.parents = ()
            self.epochs = ()
            self.signatures = ()
            self.bound = self.adopted = self.finished = self.busy = False

        def refuse(self):
            if self.owner is not None:
                self.owner.uncertain = True
            raise reader.Refusal('invalid_output')

        def bind(self, owner, supplied_raw, supplied_candidate, supplied_comparison, supplied_reader):
            if self.bound or self.finished:
                self.refuse()
            self.bound = True
            self.owner = owner
            if (supplied_raw != raw or supplied_candidate is not candidate
                    or supplied_comparison is not comparison or supplied_reader is not reader):
                self.refuse()
            producer.bind_sdk_owner(owner, raw, candidate, comparison, reader)

        def adopt(self, owner):
            if not self.bound or self.adopted or self.finished or owner is not self.owner:
                self.refuse()
            self.adopted = True
            self.parents = producer.adopt_sdk_owner(owner)
            self.epochs = tuple(owner._sdk_parent_epochs[fd] for fd in self.parents)
            self.signatures = tuple(reader.signature(os.fstat(fd)) for fd in self.parents)
            self.fd = self.parents[0]
            owner._retain_parent_retirement(self.parents, self.cleanup_check,
                                           lambda: producer.finish_sdk_owner(owner))
            return self

        def cleanup_check(self):
            # Metadata only, including after owner._closed. Never call owner.check
            # here: Stop/refusal must still permit independent known cleanup.
            if self.busy or not self.adopted:
                self.refuse()
            self.busy = True
            try:
                producer.verify_input_entries()
                for fd, epoch, signature in zip(self.parents, self.epochs, self.signatures):
                    if self.owner._sdk_parent_epochs.get(fd) is not epoch:
                        self.refuse()
                    if reader.signature(os.fstat(fd)) != signature or os.get_inheritable(fd):
                        raise reader.Refusal('input_changed')
                producer.verify_input_entries()
                if any(self.owner._sdk_parent_epochs.get(fd) is not epoch
                       for fd, epoch in zip(self.parents, self.epochs)):
                    self.refuse() # Matching metadata cannot restore retired ownership.
                if self.owner.uncertain:
                    raise reader.Refusal('cleanup_uncertain')
            finally:
                self.busy = False

        def check(self):
            self.owner.check()
            self.cleanup_check()
            self.owner.check()

        def verify_catalogs(self):
            self.check()
            producer.verify_inputs()
            self.check()

        def verify_entries(self): self.check()

        def verify_root_metadata(self): self.check()

        def finish(self, owner):
            if self.finished or (self.bound and owner is not self.owner):
                self.refuse()
            self.finished = True
            # Actual original finalization is registered at adoption and deferred
            # until all other owned resources close. No early pair retirement.

    return Transport()


def _captured_staging_transport(producer, snapshot):
    """Original-only staging adapter; output transitions belong to one live job.

    The producer must retain its original native epochs and one-use release.
    This adapter never restores authority from a descriptor number or receipt.
    Unlike readonly SDK review, only the bootstrap output parent's acknowledged
    metadata may change. Original input parents and entries remain immutable.
    """
    diagnostic, comparison, reader, candidate, raw = snapshot
    if diagnostic.__dict__ is not globals():
        raise ValueError('snapshot_staging_module')

    class Transport:
        def __init__(self):
            self.owner = self.fd = self.grant = None
            self.parents = self.epochs = self.signatures = ()
            self.bound = self.adopted = self.finished = self.busy = False

        def refuse(self):
            if self.owner is not None: self.owner.uncertain = True
            raise reader.Refusal('cleanup_uncertain')

        def bind(self, owner):
            if self.bound or self.finished: self.refuse()
            self.bound = True
            self.owner = owner
            producer.bind_staging_owner(owner, raw, candidate, comparison, reader)

        def adopt(self):
            if not self.bound or self.adopted or self.finished: self.refuse()
            self.adopted = True
            self.parents = producer.adopt_staging_owner(self.owner)
            if type(self.parents) is not tuple or len(self.parents) != 2: self.refuse()
            self.epochs = tuple(self.owner._sdk_parent_epochs[fd] for fd in self.parents)
            self.signatures = tuple(reader.signature(os.fstat(fd)) for fd in self.parents)
            self.fd = self.parents[0]
            self.owner._retain_parent_retirement(self.parents, self.cleanup_check,
                lambda: producer.finish_staging_owner(self.owner))
            return self

        def create_bootstrap(self, sdk):
            self.check()
            if self.grant is not None: self.refuse()
            grant = producer.create_staging_bootstrap(self.owner, sdk)
            # The original producer supplies provenance; these checks only bind
            # its actual grant to this same owner and adopted physical parent.
            if (not isinstance(grant, OwnedJobBootstrapGrant)
                    or grant.owner is not self.owner
                    or self.owner._bootstrap_grant is not grant
                    or grant._token is not _SCRATCH_GRANT
                    or reader.signature(os.fstat(grant.fd)) != self.signatures[1]):
                self.refuse()
            self.grant = grant
            self.check()
            return grant

        def cleanup_check(self):
            if self.busy or not self.adopted: self.refuse()
            self.busy = True
            try:
                producer.verify_staging_entries()
                expected = self.signatures[1]
                if self.grant is not None:
                    if self.owner._bootstrap_grant is not self.grant: self.refuse()
                    manager = self.owner._workspace_manager
                    if manager is not None and manager.grant is not self.grant: self.refuse()
                    expected = (manager._retired_signature if manager is not None
                                and manager._removed else self.grant._parent_signature)
                for fd, epoch, signature in zip(self.parents, self.epochs,
                                                (self.signatures[0], expected)):
                    if self.owner._sdk_parent_epochs.get(fd) is not epoch: self.refuse()
                    if reader.signature(os.fstat(fd)) != signature or os.get_inheritable(fd):
                        raise reader.Refusal('input_changed')
                producer.verify_staging_entries()
                if any(self.owner._sdk_parent_epochs.get(fd) is not epoch
                       for fd, epoch in zip(self.parents, self.epochs)): self.refuse()
                if self.owner.uncertain: self.refuse()
            finally:
                self.busy = False

        def check(self):
            self.owner.check()
            self.cleanup_check()
            self.owner.check()

        def verify_catalogs(self):
            self.check()
            producer.verify_staging_inputs()
            self.check()

        def verify_entries(self): self.check()
        def verify_root_metadata(self): self.check()

        def finish(self, owner):
            if self.finished or (self.bound and owner is not self.owner): self.refuse()
            self.finished = True

    return Transport()


def _stage_captured_workspace(producer, snapshot, deadline, *, analyzer_inputs=False, publisher_review=False, handshake=False, selected_file=False):
    """Consume the original release, freshly acquire inputs, stage and retire.

    Returns bounded data only after complete owner cleanup. Only the explicit
    fixed analyzer purposes run the confined SDK tool; project source is
    never executed. The caller still owes an independent native empty-parent
    observation after this child's exact group settles.
    """
    return _stage_original_workspace(producer, snapshot, deadline, request_version=2,
        analyzer_inputs=analyzer_inputs, publisher_review=publisher_review,
        handshake=handshake, selected_file=selected_file)


def _stage_source_only_workspace(producer, snapshot, deadline):
    """Current v1 selected-only consent, never captured-peer scope admission."""
    return _stage_original_workspace(producer, snapshot, deadline,
                                     request_version=1, selected_file=True)


def _stage_original_workspace(producer, snapshot, deadline, *, request_version,
                              analyzer_inputs=False, publisher_review=False,
                              handshake=False, selected_file=False):
    if (type(analyzer_inputs) is not bool or type(publisher_review) is not bool
            or type(handshake) is not bool or type(selected_file) is not bool
            or sum((analyzer_inputs, publisher_review, handshake, selected_file)) > 1):
        raise ValueError('invalid_fixed_input_purpose')
    _, comparison, reader, candidate, raw = snapshot
    data, reviewed, compared, _ = diagnostics_request(raw, comparison, reader)
    if data['version'] != request_version:
        raise reader.Refusal('invalid_output')
    transport = _captured_staging_transport(producer, snapshot)
    owner = job = None
    try:
        owner = acquisition_owner_class(comparison, reader)(compared, candidate)
        owner.deadline = min(owner.deadline, deadline)
        owner.acquire_copies_readonly()
        owner._validate_sdk_request(data['sdk_review_request'], candidate, comparison, reader)
        transport.bind(owner)
        owner._bootstrap_transport = transport.adopt()
        sdk = SdkAcquisition(owner, reviewed['sdk_root'])
        sample = sdk.acquire_readonly()
        owner.fence(sdk)
        if data['sdk_identity'] != _sdk_identity_json(sample, sdk.root, reader):
            raise reader.Refusal('input_changed')
        grant = transport.create_bootstrap(sdk)
        job = NonexecutingJobWorkspace(grant, sdk, raw, comparison, reader)
        if selected_file: return job.selected_file_diagnostics_and_retire()
        if handshake: return job.handshake_and_retire()
        if publisher_review: return job.review_publishers_and_retire()
        if analyzer_inputs: return job.prepare_analyzer_inputs_and_retire()
        return job.prepare_and_retire()
    finally:
        try: transport.finish(owner)
        finally:
            # prepare_and_retire already drains the whole owner even on Stop or
            # failure. Earlier construction failures still owe exactly one close.
            if owner is not None and (job is None or not job._terminal):
                owner.finish_cleanup()


def _review_captured_sdk(producer, snapshot, deadline):
    """Original-only readonly review; return bounded data after whole cleanup."""
    _, comparison, reader, candidate, raw = snapshot
    producer.verify_input_entries()
    transport = _captured_sdk_transport(producer, snapshot)
    value = review_sdk(raw, candidate, comparison, reader, deadline=deadline,
                       _transport=transport)
    producer.verify_input_entries()
    payload = reader.canonical(value)
    if not 0 < len(payload.encode('utf-8')) <= RECEIPT_LIMIT:
        raise reader.Refusal('output_limit')
    producer.verify_input_entries()
    return payload


def _captured_sdk_result_frame(producer, snapshot, payload, nonce, context_digest, request_digest):
    """Frame a freshly reviewed result; this is not an untrusted-result parser."""
    diagnostic, _, reader, _, raw = snapshot
    if (diagnostic.__dict__ is not globals() or type(nonce) is not str
            or re.fullmatch('[a-f0-9]{32}', nonce) is None or nonce == '0' * 32
            or any(type(value) is not str or re.fullmatch('[a-f0-9]{64}', value) is None
                   for value in (context_digest, request_digest))
            or type(payload) is not str or not 0 < len(payload.encode('utf-8')) <= RECEIPT_LIMIT):
        raise ValueError('snapshot_sdk_result_binding')
    producer.verify_input_entries()
    result = json.loads(payload, object_pairs_hook=reader.unique)
    digest = hashlib.sha256(raw.encode('utf-8')).hexdigest()
    if (type(result) is not dict or reader.canonical(result) != payload
            or result.get('request_sha256') != digest):
        raise ValueError('snapshot_sdk_result_request')
    pid = os.getpid()
    if type(pid) is not int or not 1 < pid <= 2147483647:
        raise ValueError('snapshot_sdk_result_pid')
    frame = reader.canonical(dict(version=1, scope='asg-linked-workspace-sdk-review-result',
        child_pid=pid, nonce=nonce, context_sha256=context_digest,
        request_sha256=request_digest, sdk_review_request_sha256=digest, result=result)) + '\n'
    if len(frame.encode('utf-8')) > RECEIPT_LIMIT:
        raise reader.Refusal('output_limit')
    producer.verify_input_entries()
    return frame


def _preflight_captured_sdk_owner(producer, snapshot, deadline):
    """Fixed ownership-only phase: no SDK root, payload, analyzer or result."""
    _, comparison, reader, candidate, raw = snapshot
    _, compared = sdk_review_request(raw, comparison, reader)
    owner = acquisition_owner_class(comparison, reader)(compared, candidate)
    owner.deadline = min(owner.deadline, deadline)
    transport = _captured_sdk_transport(producer, snapshot)
    try:
        owner.acquire_copies_readonly()
        transport.bind(owner, raw, candidate, comparison, reader)
        owner._bootstrap_transport = transport.adopt(owner)
    finally:
        try: transport.finish(owner)
        finally: owner.finish_cleanup()


def _finish_captured_sdk_parents(state, owner, revoke):
    """Drain only the retained actual acquisition epochs, once, despite Stop."""
    if (state.get('sdk_finish_attempted') or owner is None
            or state.get('sdk_cleanup_owner', state.get('sdk_owner')) is not owner):
        state['sdk_invalidated'] = True
        revoke()
        raise ValueError('snapshot_sdk_finalization')
    state['sdk_finish_attempted'] = True
    parents = state.get('sdk_parents', ())
    epochs = state.get('sdk_parent_epochs', ())
    uncertain = len(parents) != len(epochs)
    for fd, epoch in zip(parents, epochs):
        if owner._sdk_parent_epochs.get(fd) is not epoch:
            uncertain = True
            continue # Never sample/close a retired or reused descriptor number.
        try: owner.close(fd)
        except BaseException: uncertain = True
    if uncertain or owner.uncertain or state.get('sdk_invalidated'):
        owner.uncertain = True
        state['sdk_invalidated'] = True
        revoke()
        raise owner.sdk_reader.Refusal('cleanup_uncertain')
    state.pop('sdk_parents', None)
    state.pop('sdk_parent_epochs', None)
    state.pop('sdk_owner', None)
    state.pop('sdk_cleanup_owner', None)
    state['sdk_finished'] = True


def _adopt_captured_sdk_parents(state, owner, parents, fence, revoke):
    """Private one-use adoption mechanics; original closure supplies authority."""
    def invalidate():
        state['sdk_invalidated'] = True
        revoke()
    if (state.get('sdk_invalidated') or state.get('sdk_owner') is not owner
            or not state.get('sdk_attempted') or state.get('sdk_adopt_attempted')):
        invalidate()
        raise ValueError('snapshot_sdk_adoption')
    state['sdk_adopt_attempted'] = True
    state['sdk_cleanup_owner'] = owner
    def current():
        if state.get('sdk_invalidated') or state.get('sdk_owner') is not owner:
            raise ValueError('snapshot_sdk_revoked')
        fence()
        if state.get('sdk_invalidated') or state.get('sdk_owner') is not owner:
            raise ValueError('snapshot_sdk_revoked')
    acquired = acquired_epochs = ()
    try:
        current()
        acquired = owner._open_parent_directories(parents, current)
        acquired_epochs = tuple(owner._sdk_parent_epochs[fd] for fd in acquired)
        state['sdk_parents'] = acquired # Before the final original callback.
        state['sdk_parent_epochs'] = acquired_epochs
        current()
        owner.check()
        return acquired
    except BaseException:
        if len(acquired_epochs) != len(acquired):
            owner.uncertain = True
        for fd, epoch in reversed(tuple(zip(acquired, acquired_epochs))):
            if owner._sdk_parent_epochs.get(fd) is not epoch:
                owner.uncertain = True
                continue # A known NEW lifetime is not the failed adoption's resource.
            if fd in owner.fds:
                try: owner.close(fd)
                except BaseException: owner.uncertain = True
        if acquired and not any(fd in owner.fds for fd in acquired):
            state.pop('sdk_parents', None)
        invalidate()
        raise


def _bind_captured_sdk_owner(snapshot, state, owner, raw, candidate, comparison, reader, fence, revoke):
    """One-use mechanics for private original state; not a standalone grant."""
    def invalidate():
        state['sdk_invalidated'] = True
        state.pop('sdk_owner', None)
        revoke()
    if state.get('sdk_attempted'):
        invalidate()
        raise ValueError('snapshot_sdk_repeated')
    state['sdk_attempted'] = True # Before original fences or owner callbacks.
    try:
        _validate_captured_sdk_owner(snapshot, owner, raw, candidate, comparison, reader, fence)
        if state.get('sdk_invalidated'):
            raise ValueError('snapshot_sdk_revoked')
        state['sdk_owner'] = owner
        return owner
    except BaseException:
        invalidate()
        raise


def _validate_captured_sdk_owner(snapshot, owner, raw, candidate, comparison, reader, fence):
    """Internal consistency prerequisite; only the original closure owns consent."""
    fence()
    if (type(snapshot) is not tuple or len(snapshot) != 5
            or getattr(snapshot[0], '__dict__', None) is not globals()
            or snapshot[1] is not comparison or snapshot[2] is not reader
            or snapshot[3] is not candidate or type(raw) is not str
            or raw != snapshot[4]):
        raise ValueError('snapshot_sdk_binding')
    owner._validate_sdk_request(raw, candidate, comparison, reader)
    fence()
    return owner


def _precheck_captured_request(raw, digest, candidate, comparison, reader, fence):
    """Pure snapshot parser prerequisite; supplied arguments confer no ownership."""
    candidate.check_stop()
    fence()
    data, _, _, _ = diagnostics_request(raw, comparison, reader)
    if data['version'] != 2 or hashlib.sha256(raw.encode('utf-8')).hexdigest() != digest:
        raise ValueError('snapshot_diagnostic_scope')
    candidate.check_stop()
    fence()
    return data['sdk_review_request'] # Exact canonical nested bytes, never SDK consent.


def _precheck_joint_captured_request(raw, digest, candidate, comparison, reader, fence):
    """Pure Joint snapshot consistency only; never ownership or SDK consent."""
    if (type(candidate) is not ModuleType
            or type(candidate.__dict__.get('check_stop')) is not FunctionType
            or candidate.check_stop.__globals__ is not candidate.__dict__):
        raise ValueError('snapshot_joint_candidate')
    stop = candidate.check_stop
    bindings = _joint_readonly_module_bindings(comparison, reader)
    stop()
    fence()
    stop()
    data, _, compared, _ = joint_diagnostics_request(raw, comparison, reader)
    stop()
    if hashlib.sha256(raw.encode('utf-8')).hexdigest() != digest:
        raise ValueError('snapshot_joint_scope')
    # Joint v1 keeps the selected path even without support files. Check the
    # one-file layout and its complete retirement order before returning labels.
    path = compared['path']
    sources, directories = _workspace_source_layout(path, data['replacement'].encode('utf-8'))
    if (tuple(sources) != (path,)
            or hashlib.sha256(sources[path]).hexdigest() != compared['after_sha256']):
        raise ValueError('snapshot_joint_layout')
    entry = b'source/' + path.encode('ascii')
    for parent in reversed(directories):
        entry = entry.rpartition(b'/')[0]
        if parent != entry:
            raise ValueError('snapshot_joint_layout')
    if entry != b'source':
        raise ValueError('snapshot_joint_layout')
    stop()
    fence()
    _require_joint_readonly_module_bindings(comparison, reader, bindings)
    if candidate.check_stop is not stop:
        raise ValueError('snapshot_joint_candidate_changed')
    stop()
    return data['sdk_review_request']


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
        # finish never retries an attempted original descriptor lifetime;
        # uncertain retirement stays sticky in the producer/startup ledger.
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


JOINT_DIAGNOSTICS_PROFILE='explicit-joint-source-only-diagnostics-v1'
JOINT_DIAGNOSTICS_FLAGS=('source_verified','project_verified','mutation_authorized','execution_authorized')
JOINT_DIAGNOSTICS_KEYS=('version','scope','diagnostics_profile','sdk_review_request','sdk_review_receipt_sha256','sdk_identity','replacement','run_id',*JOINT_DIAGNOSTICS_FLAGS)
def _joint_diagnostics_sha(s):return hashlib.sha256(s.encode('utf-8')).hexdigest()
def joint_diagnostics_request(raw,comparison,reader):
    if type(raw) is not str or len(raw.encode('utf-8'))>65536:raise ValueError('request bound')
    d=json.loads(raw,object_pairs_hook=reader.unique)
    if (type(d) is not dict or list(d)!=list(JOINT_DIAGNOSTICS_KEYS) or type(d['version']) is not int or d['version']!=1
        or d['scope']!='imported-joint-source-diagnostics-request' or d['diagnostics_profile']!=JOINT_DIAGNOSTICS_PROFILE
        or any(type(d[k]) is not str for k in JOINT_DIAGNOSTICS_KEYS[3:8])
        or not reader.label(d['sdk_review_receipt_sha256'],64) or not reader.label(d['run_id'],32,True)
        or any(d[k] is not False for k in JOINT_DIAGNOSTICS_FLAGS)):raise ValueError('joint domain')
    reviewed,compared=joint_sdk_review_request(d['sdk_review_request'],comparison,reader)
    if len(d['sdk_identity'].encode())>8192:raise ValueError('identity bound')
    sdk=json.loads(d['sdk_identity'],object_pairs_hook=reader.unique)
    if _sdk_identity_json(sdk,reviewed['sdk_root'],reader)!=d['sdk_identity']:raise ValueError('identity canonical')
    selected=d['replacement'].encode('utf-8')
    if len(selected)>16384 or len(selected)!=compared['after_byte_length'] or _joint_diagnostics_sha(d['replacement'])!=compared['after_sha256']:raise ValueError('selected bytes')
    # The SDK review carries only labels. Here we have the exact proposed bytes.
    header = b'blob ' + str(len(selected)).encode('ascii') + b'\0'
    if hashlib.sha1(header + selected).hexdigest() != compared['after_git_blob']:
        raise ValueError('selected git blob')
    if reader.canonical(d)!=raw:raise ValueError('canonical')
    worst=joint_diagnostics_refusal(d,reviewed,compared,_joint_diagnostics_sha(raw),reader,'cleanup_uncertain');worst['recorded_at']='9999-12-31T23:59:59.123456Z'
    if _canonical_capacity(worst)>32768:raise ValueError('capacity')
    return d,reviewed,compared,sdk

def joint_diagnostics_binding(d,reviewed,compared,digest):
    return dict(version=1,scope='imported-joint-source-only-diagnostics',diagnostics_profile=JOINT_DIAGNOSTICS_PROFILE,
      request_sha256=digest,run_id=d['run_id'],sdk_review_request_sha256=_joint_diagnostics_sha(d['sdk_review_request']),
      sdk_review_receipt_sha256=d['sdk_review_receipt_sha256'],comparison_request_sha256=_joint_diagnostics_sha(reviewed['comparison_request']),
      comparison_receipt_sha256=reviewed['comparison_receipt_sha256'],**{k:compared[k] for k in JOINT_SDK_LINEAGE},
      sdk_identity_sha256=_joint_diagnostics_sha(d['sdk_identity']),selected_path=compared['path'],source_sha256=_joint_diagnostics_sha(d['replacement']))
def joint_diagnostics_refusal(d,reviewed,compared,digest,reader,reason='unavailable'):
    if reason not in REFUSAL_REASONS:raise ValueError('reason')
    result=joint_diagnostics_binding(d,reviewed,compared,digest)
    result.update(status='stopped' if reason=='stopped' else 'unavailable',reason=reason,protocol_version=None,diagnostics=[],
       **{k:False for k in JOINT_DIAGNOSTICS_FLAGS},recorded_at=reader.timestamp())
    return result

def _joint_diagnostics_units(s):
    # Strict encode refuses isolated surrogate labels; Dart offsets count UTF16.
    return len(s.encode('utf-16-le'))//2

def _joint_diagnostics_line_starts(source):
    """Dart analyzer line starts in UTF-16 units, with CRLF as one break."""
    starts = [0]
    offset = 0
    for index, char in enumerate(source):
        offset += 2 if ord(char) > 0xffff else 1
        if char == '\n' or (char == '\r' and not source.startswith('\n', index + 1)):
            starts.append(offset)
    return starts

def joint_diagnostics_completed(d,reviewed,compared,digest,reader,*,status,diagnostics):
    """Serialize supplied bounded findings only. Never runs an analyzer."""
    import re
    if status not in ('clean','issues','incomplete') or type(diagnostics) is not list or len(diagnostics)>100:
        raise ValueError('diagnostics status/count')
    fields=('severity','type','code','message','offset','length','line','column')
    rows=[];units=_joint_diagnostics_units(d['replacement'])
    line_starts = _joint_diagnostics_line_starts(d['replacement']) if diagnostics else [0]
    for row in diagnostics:
        if type(row) is not dict or list(row)!=list(fields):raise ValueError('finding fields')
        if any(type(row[k]) is not str for k in fields[:4]):raise ValueError('finding strings')
        if (row['severity'] not in ('ERROR','WARNING','INFO')
            or re.fullmatch('[A-Z_]{1,80}',row['type'],re.ASCII) is None
            or re.fullmatch('[a-z0-9_]{1,120}',row['code'],re.ASCII) is None
            or not 1<=_joint_diagnostics_units(row['message'])<=2048 or '\0' in row['message']):raise ValueError('finding labels')
        def integer(k,lo,hi):return type(row[k]) is int and lo<=row[k]<=hi
        if (not integer('offset',0,units) or not integer('length',0,units)
            or row['offset']+row['length']>units
            or not integer('line',1,len(line_starts)) or not integer('column',1,units+1)):raise ValueError('finding range')
        line, offset = row['line'], row['offset']
        if ((line < len(line_starts) and offset >= line_starts[line])
                or row['column'] != offset - line_starts[line - 1] + 1):
            raise ValueError('finding coordinates')
        rows.append(dict(row))
    if (status=='clean') != (len(rows)==0) or (status=='incomplete') != any(r['code'].startswith('uri_') for r in rows):raise ValueError('finding status')
    value=joint_diagnostics_binding(d,reviewed,compared,digest)
    value.update(status=status,reason=None,protocol_version='1.40.1',diagnostics=rows,
       **{k:False for k in JOINT_DIAGNOSTICS_FLAGS},recorded_at=reader.timestamp())
    raw=reader.canonical(value)
    if len(raw.encode('utf-8'))>32768:raise ValueError('result bound')
    return value




# Pure output-role compatibility only; never native ownership or a writable grant.
from dataclasses import dataclass as _joint_output_dataclass

_JOINT_OUTPUT_CAPTURED_FILES=('imported_linked_dart_diagnostics.py','imported_linked_commit_edit_comparison.py','imported_linked_commit_copy_recheck.py','prepare_self_candidate.py','request.json')
_JOINT_OUTPUT_STABLE_FIELDS=(0,1,2,7,8)
class _JointOutputPolicyRefusal(ValueError):pass

def _joint_output_signature(value):
    if type(value) is not tuple or len(value)!=9 or any(type(v) is not int or not 0<=v<=18446744073709551615 for v in value):raise _JointOutputPolicyRefusal('signature shape')
    return value

def _joint_output_catalog(actual, expected):
    return type(actual) is tuple and len(actual)==len(expected) and all(type(v) is str for v in actual) and set(actual)==set(expected)

def _joint_output_same_identity(a,b):return all(a[i]==b[i] for i in _JOINT_OUTPUT_STABLE_FIELDS)

def _joint_output_sources(rows):
    value=dict(rows)
    if len(rows)!=len(_JOINT_OUTPUT_CAPTURED_FILES) or len(value)!=len(rows) or set(value)!=set(_JOINT_OUTPUT_CAPTURED_FILES):raise _JointOutputPolicyRefusal('source set')
    return value

@_joint_output_dataclass(frozen=True)
class _JointOutputHeldObservation:
    signature: tuple
    path: str
    inheritable: bool=False
    def __post_init__(self):
        _joint_output_signature(self.signature)
        if type(self.path) is not str or not 0<len(self.path)<=1023 or '\0' in self.path or type(self.inheritable) is not bool:raise _JointOutputPolicyRefusal('held shape')
        try:
            if len(self.path.encode('utf-8'))>1023:raise _JointOutputPolicyRefusal('path bound')
        except UnicodeError as error:raise _JointOutputPolicyRefusal('path encoding') from error

@_joint_output_dataclass(frozen=True)
class _JointOutputRoleSnapshot:
    parents: tuple
    stage_entry: tuple
    source_entries: tuple
    transport_catalog: tuple
    workspace_catalog: tuple
    stage_catalog: tuple
    child: object=None
    child_entry: object=None
    child_catalog: tuple=()
    marker: object=None
    marker_entry: object=None
    def __post_init__(self):
        if type(self.parents) is not tuple or len(self.parents)!=3 or any(type(v) is not _JointOutputHeldObservation for v in self.parents):raise _JointOutputPolicyRefusal('parent shape')
        _joint_output_signature(self.stage_entry)
        if type(self.source_entries) is not tuple or len(self.source_entries)!=len(_JOINT_OUTPUT_CAPTURED_FILES) or any(type(v) is not tuple or len(v)!=2 or type(v[0]) is not str for v in self.source_entries):raise _JointOutputPolicyRefusal('source shape')
        for _,signature in self.source_entries:_joint_output_signature(signature)
        for catalog in (self.transport_catalog,self.workspace_catalog,self.stage_catalog,self.child_catalog):
            if type(catalog) is not tuple or len(catalog)>6 or any(type(v) is not str or len(v)>128 or '\0' in v for v in catalog):raise _JointOutputPolicyRefusal('catalog shape')
        for child,entry in ((self.child,self.child_entry),(self.marker,self.marker_entry)):
            if child is not None and type(child) is not _JointOutputHeldObservation:raise _JointOutputPolicyRefusal('child shape')
            if entry is not None:_joint_output_signature(entry)


def _joint_output_release_packet(*,pid,nonce,context_sha256,request_sha256,staging_identity):
    if (type(pid) is not int or not 1<pid<=2147483647 or type(nonce) is not str
            or re.fullmatch(r'[a-f0-9]{32}',nonce) is None or nonce=='0'*32
            or any(type(v) is not str or re.fullmatch(r'[a-f0-9]{64}',v) is None for v in (context_sha256,request_sha256))
            or type(staging_identity) is not tuple or len(staging_identity)!=2
            or any(type(v) is not int or not 0<=v<=18446744073709551615 for v in staging_identity) or staging_identity[1]==0):raise _JointOutputPolicyRefusal('release labels')
    value=dict(version=1,scope='asg-joint-original-output-custody-release',pid=pid,nonce=nonce,
        context_sha256=context_sha256,request_sha256=request_sha256,staging_identity=list(staging_identity),action='probe-owned-output-and-retire')
    payload=(json.dumps(value,separators=(',',':'))+'\n').encode()
    if len(payload)>1024:raise _JointOutputPolicyRefusal('release bound')
    return payload

class _JointOutputReleaseMatcher:
    """One-use byte consistency. A match is NOT consent or a writable grant."""
    def __init__(self,expected):
        if type(expected) is not bytes or not 0<len(expected)<=1024 or not expected.endswith(b'\n'):raise _JointOutputPolicyRefusal('expected packet')
        self.expected=expected;self.buffer=b'';self.complete=False;self.failed=False;self.stopped=False
    def feed(self,chunk):
        if self.complete or self.failed or self.stopped or type(chunk) is not bytes or not chunk:
            self.failed=True;self.complete=False;raise _JointOutputPolicyRefusal('release inactive')
        if len(chunk)>len(self.expected)-len(self.buffer):
            self.failed=True;self.complete=False;raise _JointOutputPolicyRefusal('release bound')
        self.buffer+=chunk
        if len(self.buffer)>len(self.expected) or self.buffer!=self.expected[:len(self.buffer)]:
            self.failed=True;self.complete=False;raise _JointOutputPolicyRefusal('release mismatch')
        self.complete=self.buffer==self.expected
        return self.complete
    def eof(self):
        if not self.complete:self.failed=True;raise _JointOutputPolicyRefusal('release eof')
    def stop(self):self.stopped=True

class _JointOutputRoleCompatibility:
    """Pure state/observation compatibility, never original ownership evidence.
    A private producer must bind every observation to actual held descriptor and
    creation epochs before using this policy; supplied observations cannot grant IO.
    """
    def __init__(self, original, packet):
        if type(original) is not _JointOutputRoleSnapshot:raise _JointOutputPolicyRefusal('original shape')
        labels=self._release_labels(packet)
        _joint_output_sources(original.source_entries)
        self.original=original;self.packet=packet;self.matcher=_JointOutputReleaseMatcher(packet)
        self.nonce=labels['nonce'];self.child_name='output-probe-'+self.nonce;self.marker_name='marker'
        self.stage_name='stage-parent-'+self.nonce
        self.body=f"{labels['pid']}:{self.nonce}:{labels['context_sha256']}".encode()
        if len(self.body)>128 or labels['staging_identity']!=list(original.parents[2].signature[:2]):raise _JointOutputPolicyRefusal('stage binding')
        self.phase='sealed';self.stopped=False;self.invalidated=False;self.uncertain=False;self.marker_attempted=False
        self.stage_stamp=original.parents[2].signature;self.child_stamp=None;self.marker_stamp=None
        if any(not stat.S_ISDIR(p.signature[2]) or p.signature[2]&0o077 or p.inheritable for p in original.parents):raise _JointOutputPolicyRefusal('private original')
        self.verify_original(original)
    @staticmethod
    def _release_labels(packet):
        return _joint_output_release_labels(packet)
    def fail(self,reason):
        self.invalidated=True
        if self.phase not in ('sealed','released'):self.uncertain=True
        raise _JointOutputPolicyRefusal(reason)
    def inputs(self,o):
        if type(o) is not _JointOutputRoleSnapshot or self.invalidated or self.uncertain:self.fail('inactive role')
        if (o.parents[:2]!=self.original.parents[:2]
                or _joint_output_sources(o.source_entries)!=_joint_output_sources(self.original.source_entries)
                or not _joint_output_catalog(o.transport_catalog,_JOINT_OUTPUT_CAPTURED_FILES)
                or not _joint_output_catalog(o.workspace_catalog,(self.stage_name,))
                or o.parents[2].path!=self.original.parents[2].path or o.parents[2].inheritable
                or not _joint_output_same_identity(o.parents[2].signature,self.original.parents[2].signature)
                or o.stage_entry!=o.parents[2].signature):self.fail('immutable input or stage identity')
    def current(self,o):
        self.inputs(o)
        if o.parents[2].signature!=self.stage_stamp:self.fail('unacknowledged stage metadata')
        if self.child_stamp is None:
            if o.stage_catalog or o.child is not None or o.child_entry is not None or o.child_catalog or o.marker is not None or o.marker_entry is not None:self.fail('unexpected output')
        else:
            if (not _joint_output_catalog(o.stage_catalog,(self.child_name,)) or o.child is None
                    or o.child.signature!=self.child_stamp or o.child_entry!=self.child_stamp
                    or o.child.path!=self.original.parents[2].path+'/'+self.child_name or o.child.inheritable):self.fail('child binding')
            want=() if self.marker_stamp is None else (self.marker_name,)
            if not _joint_output_catalog(o.child_catalog,want):self.fail('child catalog')
            if self.marker_stamp is None:
                if o.marker is not None or o.marker_entry is not None:self.fail('unexpected marker')
            elif (o.marker is None or o.marker.signature!=self.marker_stamp or o.marker_entry!=self.marker_stamp
                    or o.marker.path!=o.child.path+'/'+self.marker_name or o.marker.inheritable):self.fail('marker binding')
    def verify_original(self,o):
        self.current(o)
        if self.phase!='sealed':self.fail('not original phase')
    def accept_release(self,data):
        if self.phase!='sealed' or self.stopped:self.fail('release phase')
        try:self.matcher.feed(data)
        except _JointOutputPolicyRefusal:self.fail('release refused')
        if not self.matcher.complete:self.fail('release incomplete')
        self.phase='released'
    def begin_create(self,o):
        if self.phase!='released' or self.stopped or not self.matcher.complete or self.matcher.failed or self.matcher.stopped:self.fail('create phase')
        self.current(o);self.phase='creating'
    def ack_created(self,o):
        if self.phase!='creating' or self.stopped:self.fail('creation unresolved')
        self.inputs(o)
        child=o.child
        if (not _joint_output_catalog(o.stage_catalog,(self.child_name,)) or child is None or o.child_entry!=child.signature
                or child.path!=self.original.parents[2].path+'/'+self.child_name or child.inheritable
                or not stat.S_ISDIR(child.signature[2]) or child.signature[2]&0o077
                or child.signature[7:]!=self.original.parents[2].signature[7:]
                or o.child_catalog or o.marker is not None or o.marker_entry is not None):self.fail('child witness')
        self.stage_stamp=o.parents[2].signature;self.child_stamp=child.signature;self.phase='created'
    def begin_marker(self,o):
        if self.phase!='created' or self.marker_attempted or self.stopped or self.matcher.failed:self.fail('marker phase')
        self.current(o);self.marker_attempted=True;self.phase='marker-creating'
    def ack_marker(self,o):
        if self.phase!='marker-creating' or self.stopped:self.fail('marker unresolved')
        self.inputs(o)
        marker=o.marker
        if (o.parents[2].signature!=self.stage_stamp or not _joint_output_catalog(o.stage_catalog,(self.child_name,))
                or o.child is None or o.child.inheritable or o.child.path!=self.original.parents[2].path+'/'+self.child_name or not _joint_output_same_identity(o.child.signature,self.child_stamp)
                or o.child_entry!=o.child.signature or not _joint_output_catalog(o.child_catalog,(self.marker_name,))
                or marker is None or o.marker_entry!=marker.signature or marker.inheritable
                or marker.path!=self.original.parents[2].path+'/'+self.child_name+'/'+self.marker_name
                or marker.signature[2]!=(stat.S_IFREG|0o600)
                or marker.signature[3]!=1 or marker.signature[4]!=0
                or marker.signature[7:]!=self.original.parents[2].signature[7:]):self.fail('marker witness')
        self.child_stamp=o.child.signature;self.marker_stamp=marker.signature;self.phase='marker-live'
    def begin_write(self,o):
        if self.phase!='marker-live' or self.stopped or self.matcher.failed:self.fail('write phase')
        self.current(o);self.phase='writing'
    def ack_written(self,o):
        if self.phase!='writing' or self.stopped:self.fail('write unresolved')
        self.inputs(o)
        if (o.parents[2].signature!=self.stage_stamp or o.child is None or o.child.inheritable or o.child.path!=self.original.parents[2].path+'/'+self.child_name or o.child.signature!=self.child_stamp
                or o.child_entry!=self.child_stamp or not _joint_output_catalog(o.stage_catalog,(self.child_name,))
                or not _joint_output_catalog(o.child_catalog,(self.marker_name,)) or o.marker is None
                or o.marker_entry!=o.marker.signature or o.marker.inheritable or o.marker.path!=self.original.parents[2].path+'/'+self.child_name+'/'+self.marker_name or not _joint_output_same_identity(o.marker.signature,self.marker_stamp)
                or o.marker.signature[3]!=1 or o.marker.signature[4]!=len(self.body)):self.fail('write witness')
        self.marker_stamp=o.marker.signature;self.phase='written'
    def readback(self,o,body):
        if self.phase!='written' or self.stopped:self.fail('readback phase')
        self.current(o)
        if type(body) is not bytes or body!=self.body:self.fail('readback bytes')
        self.phase='verified'
    def begin_unlink(self,o):
        if self.phase not in ('marker-live','written','verified'):self.fail('unlink phase')
        self.current(o);self.phase='unlinking'
    def ack_unlinked(self,o):
        if self.phase!='unlinking':self.fail('unlink unresolved')
        self.inputs(o)
        if (o.parents[2].signature!=self.stage_stamp or not _joint_output_catalog(o.stage_catalog,(self.child_name,))
                or o.child is None or o.child.inheritable or o.child.path!=self.original.parents[2].path+'/'+self.child_name or not _joint_output_same_identity(o.child.signature,self.child_stamp)
                or o.child_entry!=o.child.signature or o.child_catalog or o.marker is not None or o.marker_entry is not None):self.fail('unlink witness')
        self.child_stamp=o.child.signature;self.marker_stamp=None;self.phase='created'
    def begin_remove(self,o):
        if self.phase!='created':self.fail('remove phase')
        self.current(o)
        if o.child_catalog:self.fail('nonempty child')
        self.phase='removing'
    def ack_removed(self,o):
        if self.phase!='removing':self.fail('remove unresolved')
        self.inputs(o)
        if o.stage_catalog or o.child is not None or o.child_entry is not None or o.child_catalog or o.marker is not None or o.marker_entry is not None:self.fail('remove witness')
        self.stage_stamp=o.parents[2].signature;self.child_stamp=None;self.marker_stamp=None;self.phase='retired'
    def stop(self):
        self.stopped=True;self.matcher.stop()
        if self.phase in ('creating','marker-creating','writing','unlinking','removing'):self.uncertain=True
    def unknown(self):self.uncertain=True;self.invalidated=True
    def retirement_compatible(self,o):
        if self.phase!='retired' or self.uncertain or self.invalidated:raise _JointOutputPolicyRefusal('retirement unproven')
        self.current(o)
        return True
    def accepted(self,o):return not self.stopped and not self.matcher.failed and not self.matcher.stopped and self.matcher.complete and self.retirement_compatible(o)

def _joint_output_original_binding_data(namespace, binding):
    """Pure identity consistency only; never FD ownership or an output grant.

    Private fixed entry passes its actual namespace by reference, never a clone.
    Stop is checked by normal scope; cleanup gets no fresh-write permission here.
    """
    if type(namespace) is not dict or type(binding) is not tuple or len(binding) != 24:
        raise ValueError('output_binding_shape')
    (originals, ledger, sources, modules, context, context_text, full_text,
     nested_text, names, module_objects, parent_epochs, parent_stamps, fence,
     policy_class, held_class, snapshot_class, packet_function, matcher_class,
     sdk_class, owner_profile, parser_bindings, parser_guard, stop_method,
     input_guard) = binding
    diagnostic, comparison, reader, candidate = module_objects
    if (diagnostic.__dict__ is not globals()
            or namespace.get('_require_joint_output_input_seal') is not input_guard
            or namespace.get('_original') is not originals
            or namespace.get('_fds') is not ledger
            or namespace.get('_sources') is not sources
            or namespace.get('_modules') is not modules
            or namespace.get('c') is not context
            or namespace.get('raw') != context_text
            or namespace.get('_nested') != nested_text
            or sources['request.json'] != full_text
            or json.dumps(context, ensure_ascii=False, separators=(',', ':')) != context_text
            or hashlib.sha256(full_text.encode('utf-8')).hexdigest() != context['request_sha256']
            or tuple(originals[fd] for fd in (90, 91, 92)) != parent_stamps
            or tuple(modules[name] for name in names) != module_objects
            or tuple(namespace.get(name) for name in ('diagnostic','comparison','reader','candidate')) != module_objects
            or namespace.get('_snapshot_fence') is not fence
            or any(epoch is None or ledger.get(fd) is not epoch
                   for fd, epoch in zip((90, 91, 92), parent_epochs))):
        raise ValueError('output_origin_binding')
    if (diagnostic._JointOutputRoleCompatibility is not policy_class
            or diagnostic._JointOutputHeldObservation is not held_class
            or diagnostic._JointOutputRoleSnapshot is not snapshot_class
            or diagnostic._joint_output_release_packet is not packet_function
            or diagnostic._JointOutputReleaseMatcher is not matcher_class
            or policy_class.__init__.__globals__ is not diagnostic.__dict__
            or packet_function.__globals__ is not diagnostic.__dict__
            or diagnostic.SdkAcquisition is not sdk_class
            or diagnostic._JointReadonlyAcquisitionProfile is not owner_profile
            or diagnostic._require_joint_readonly_module_bindings is not parser_guard
            or candidate.check_stop is not stop_method
            or stop_method.__globals__ is not candidate.__dict__):
        raise ValueError('output_origin_globals')
    parser_guard(comparison, reader, parser_bindings)
def _joint_output_original_bindings_current(namespace, binding):
    if type(binding) is not tuple or len(binding) != 24 or binding[9][0].__dict__ is not globals():
        raise ValueError('output_origin_binding')
    _joint_output_original_binding_data(namespace, binding)
    for name, module in zip(binding[8], binding[9]):
        if sys.modules.get('asg_snapshot_' + name) is not module:
            raise ValueError('output_origin_module')

def _joint_marker_restored_bindings_current(namespace, binding, restoration):
    if type(binding) is not tuple or len(binding) != 25:
        raise ValueError('marker_binding_shape')
    expected = binding[24]
    if (type(expected) is not tuple or len(expected) != 26
            or any(type(fn) is not FunctionType or fn.__globals__ is not globals()
                   or globals().get(fn.__name__) is not fn for fn in expected)):
        raise ValueError('marker_helper_changed')
    _joint_output_original_binding_data(namespace, binding[:24])
    previous, missing = restoration
    if namespace.get('_previous') is not previous or namespace.get('_missing') is not missing:
        raise ValueError('marker_restore_binding')
    for name in binding[8]:
        key = 'asg_snapshot_' + name
        if sys.modules.get(key, missing) is not previous[key]:
            raise ValueError('marker_restore_slots')


class _JointOutputExactReleaseEOF:
    def __init__(self, expected):
        if type(expected) is not bytes or not expected or len(expected)>1024:
            raise ValueError('release_expected')
        self.expected,self.buffer,self.complete,self.failed=expected,b'',False,False
    def feed(self, chunk):
        if self.failed or self.complete or type(chunk) is not bytes or not chunk:
            self.failed=True;raise ValueError('release_chunk_phase')
        if len(chunk)>len(self.expected)-len(self.buffer):
            self.failed=True;raise ValueError('release_trailing')
        self.buffer+=chunk
        if not self.expected.startswith(self.buffer):
            self.failed=True;raise ValueError('release_prefix')
    def eof(self):
        if self.failed or self.complete or self.buffer!=self.expected:
            self.failed=True;raise ValueError('release_eof')
        self.complete=True
    def cancel(self):
        self.failed=True

def _joint_marker_pending_write_compatible(policy, observed, written):
    """Pure pending-write shape, never permission to write or ignore Stop."""
    if (type(policy) is not _JointMarkerRoleCompatibility or policy.phase != 'writing'
            or policy.stopped or not policy.matcher.complete or policy.matcher.failed
            or policy.matcher.stopped or type(written) is not int or not 0 <= written <= len(policy.body)):
        raise ValueError('marker_pending_phase')
    policy.inputs(observed)
    if (observed.parents[2].signature != policy.stage_stamp
            or observed.child is None or observed.child.signature != policy.child_stamp
            or observed.child_entry != policy.child_stamp or observed.child.inheritable
            or observed.child.path != policy.original.parents[2].path + '/' + policy.child_name
            or observed.marker is None or observed.marker_entry != observed.marker.signature
            or not _joint_output_same_identity(observed.marker.signature, policy.marker_stamp)
            or observed.marker.signature[3] != 1 or observed.marker.signature[4] != written
            or observed.marker.inheritable
            or observed.marker.path != observed.child.path + '/' + policy.marker_name
            or not _joint_output_catalog(observed.stage_catalog, (policy.child_name,))
            or not _joint_output_catalog(observed.child_catalog, (policy.marker_name,))):
        policy.unknown()
        raise ValueError('marker_pending_witness')

def _joint_marker_ready_json(context, pid, original, intent, nested, raw):
    return _joint_marker_frame(context, pid, original, intent, nested, raw, 'ready')

def _joint_marker_retired_json(context, pid, original, intent, nested, raw):
    return _joint_marker_frame(context, pid, original, intent, nested, raw, 'retired')

def _joint_marker_frame(context, pid, original, intent, nested, raw, phase):
    # PURE encoding only. Fixed entry separately owns every phase/epoch/fence.
    if phase not in ('ready', 'retired') or type(pid) is not int or pid <= 1:
        raise ValueError('marker_frame_phase')
    value = dict(version=1, scope='asg-joint-original-marker-' + phase,
        pid=pid, nonce=context['nonce'],
        context_sha256=hashlib.sha256(raw.encode('utf-8')).hexdigest(),
        request_sha256=context['request_sha256'], transport=list(original[90]),
        workspace=list(original[91]), staging=list(original[92]), captured_files=5,
        prechecked_modules=4, owner_matched=True, owner_closed=phase == 'retired',
        sdk_identity_matched=True,
        sdk_identity_sha256=hashlib.sha256(intent['sdk_identity'].encode('utf-8')).hexdigest(),
        nested_request_sha256=hashlib.sha256(nested.encode('utf-8')).hexdigest())
    if phase == 'retired':
        value.update(marker_verified=True, marker_retired=True, writable_grant=False)
    result = json.dumps(value, separators=(',', ':')) + '\n'
    if len(result.encode('utf-8')) > 2048:
        raise ValueError('marker_frame_bound')
    return result

def _joint_marker_released_observation_compatible(policy, observed):
    """Pure compatibility only; private original scope separately owns the gate."""
    if (type(policy) is not _JointMarkerRoleCompatibility or policy.phase != 'released'
            or not policy.matcher.complete or policy.matcher.failed or policy.matcher.stopped or policy.stopped):
        raise ValueError('output_release_unproven')
    policy.current(observed)

def _joint_marker_packet_from_context(pid, context, raw, original):
    """Pure existing packet encoding; never caller consent or a native issuer."""
    return _joint_marker_release_packet(pid=pid, nonce=context['nonce'],
        context_sha256=hashlib.sha256(raw.encode('utf-8')).hexdigest(),
        request_sha256=context['request_sha256'], staging_identity=original[92][:2])

def _joint_marker_capture_bindings(namespace):
    """Snapshot PURE references by identity, not permission or restored consent."""
    if type(namespace) is not dict:
        raise ValueError('marker_namespace_shape')
    diagnostic, comparison, reader, candidate = (namespace[n] for n in
        ('diagnostic', 'comparison', 'reader', 'candidate'))
    if (any(type(m) is not ModuleType for m in (diagnostic,comparison,reader,candidate))
            or diagnostic.__dict__ is not globals()):
        raise ValueError('marker_original_globals')
    names = ('imported_linked_dart_diagnostics', 'imported_linked_commit_edit_comparison',
             'imported_linked_commit_copy_recheck', 'prepare_self_candidate')
    originals, ledger, sources, modules, context = (namespace[n] for n in
        ('_original', '_fds', '_sources', '_modules', 'c'))
    binding = (originals, ledger, sources, modules, context, namespace['raw'],
        sources['request.json'], namespace['_nested'], names,
        tuple(modules[n] for n in names), tuple(ledger.get(fd) for fd in (90,91,92)),
        tuple(originals[fd] for fd in (90,91,92)), namespace['_snapshot_fence'],
        diagnostic._JointOutputRoleCompatibility, diagnostic._JointOutputHeldObservation,
        diagnostic._JointOutputRoleSnapshot, diagnostic._joint_output_release_packet,
        diagnostic._JointOutputReleaseMatcher, diagnostic.SdkAcquisition,
        diagnostic._JointReadonlyAcquisitionProfile,
        diagnostic._joint_readonly_module_bindings(comparison, reader),
        diagnostic._require_joint_readonly_module_bindings, candidate.check_stop,
        namespace['_require_joint_output_input_seal'])
    if type(_joint_marker_helper_bindings) is not FunctionType or _joint_marker_helper_bindings.__globals__ is not globals():
        raise ValueError('marker_helper_globals')
    return binding + (_joint_marker_helper_bindings(),)

def _joint_marker_helper_bindings():
    names = ('_joint_marker_pending_write_compatible', '_joint_marker_ready_json',
        '_joint_marker_retired_json', '_joint_marker_frame',
        '_joint_marker_released_observation_compatible', '_joint_marker_packet_from_context',
        '_joint_marker_capture_bindings', '_joint_marker_bindings_current',
        '_joint_marker_restored_bindings_current', '_joint_marker_helper_bindings',
        '_require_joint_marker_helper_bindings', '_joint_marker_descriptor_headroom',
        '_joint_output_original_bindings_current', '_joint_output_original_binding_data',
        '_joint_marker_scan_refusal', '_joint_marker_retired_state',
        '_joint_marker_new_policy', '_joint_marker_release_packet', '_joint_marker_release_labels',
        '_joint_marker_terminal_report', '_joint_marker_terminal_packet', '_joint_marker_terminal_validate',
        '_joint_marker_removed_directory', '_joint_marker_begin_remove', '_joint_marker_removal_ready',
        '_joint_marker_absence_refusal')
    values = tuple(globals()[name] for name in names)
    if any(type(fn) is not FunctionType or fn.__globals__ is not globals() for fn in values):
        raise ValueError('marker_helper_globals')
    return values

def _require_joint_marker_helper_bindings(expected):
    if (type(expected) is not tuple or len(expected) != 26
            or any(type(fn) is not FunctionType or fn.__globals__ is not globals()
                   or globals().get(fn.__name__) is not fn for fn in expected)):
        raise ValueError('marker_helper_changed')


def _joint_marker_bindings_current(namespace, binding, *, origin=None, scope_data=None):
    # Optional PURE data checks; neither ownership nor an IO/grant capability.
    if origin is not None:
        if type(origin) is not tuple or len(origin) != 4 or type(origin[0]) is not dict:
            raise ValueError('marker_origin_shape')
        state, original, verifier, eof_class = origin
        if (state['invalidated'] or namespace.get('_joint_marker_origin') is not original
                or globals().get('_joint_marker_bindings_current') is not verifier
                or globals().get('_JointOutputExactReleaseEOF') is not eof_class
                or verifier.__globals__ is not globals()
                or eof_class.feed.__globals__ is not globals()):
            raise ValueError('marker_invalidated')
    if type(binding) is not tuple or len(binding) != 25:
        raise ValueError('marker_binding_shape')
    expected = binding[24]
    if (type(expected) is not tuple or len(expected) != 26
            or any(type(fn) is not FunctionType or fn.__globals__ is not globals()
                   or globals().get(fn.__name__) is not fn for fn in expected)):
        raise ValueError('marker_helper_changed')
    _joint_output_original_bindings_current(namespace, binding[:24])
    if scope_data is not None:
        if type(scope_data) is not tuple or len(scope_data) != 5:
            raise ValueError('marker_scope_shape')
        owner, sdk, owner_state, sdk_class, owner_profile = scope_data
        # Pure inputs cannot select a class or invoke a foreign metaclass.
        if sdk_class is not binding[18] or owner_profile is not binding[19]:
            raise ValueError('marker_scope_classes')
        return not (namespace.get('_sdk_verified') is not True
                or owner is None or sdk is None or namespace.get('_owner') is not owner
                or namespace.get('_selected_sdk') is not sdk
                or namespace.get('_owner_state') is not owner_state or owner_state.get('sdk_owner') is not owner
                or owner_state.get('sdk_invalidated') or not owner._copies_matching
                or owner._closed or owner.uncertain or not isinstance(owner, owner_profile)
                or type(sdk) is not sdk_class or sdk.owner is not owner)

def _joint_marker_descriptor_headroom(fds, scans, held):
    """Pure count bound; caller still owns every descriptor and operation."""
    if (any(type(n) is not int or n < 0 for n in (fds,scans,held))
            or held > 2 or BASELINE_FDS + fds + scans + held >= DESCRIPTORS):
        raise ValueError('marker_descriptor_limit')

def _joint_marker_scan_refusal(policy):
    """Pure sticky uncertainty; the fixed observer alone owns scan close."""
    if type(policy) is _JointMarkerRoleCompatibility:
        policy.unknown()
    return ValueError('marker_scan_close')

def _joint_marker_retired_state(state, epochs, owner):
    """Pure state refusal, not a native absence acknowledgement."""
    if (type(state) is not dict or state['invalidated'] or not state['finished']
            or type(epochs) is not dict or epochs
            or not isinstance(owner, _JointReadonlyAcquisitionProfile)
            or not owner._closed or owner.uncertain or owner.fds or owner.scans):
        raise ValueError('marker_retirement_unproven')

def _joint_output_release_labels(packet):
    if type(packet) is not bytes or not 0<len(packet)<=1024:raise _JointOutputPolicyRefusal('packet bound')
    try:
        labels=json.loads(packet)
        if type(labels) is not dict:raise _JointOutputPolicyRefusal('packet shape')
    except (TypeError,ValueError,RecursionError) as error:raise _JointOutputPolicyRefusal('packet shape') from error
    try:expected=_joint_output_release_packet(pid=labels['pid'],nonce=labels['nonce'],context_sha256=labels['context_sha256'],request_sha256=labels['request_sha256'],staging_identity=tuple(labels['staging_identity']))
    except (KeyError,TypeError,ValueError) as error:raise _JointOutputPolicyRefusal('packet fields') from error
    if type(packet) is not bytes or packet!=expected:raise _JointOutputPolicyRefusal('noncanonical release')
    return labels

def _joint_marker_release_packet(*,pid,nonce,context_sha256,request_sha256,staging_identity):
    if (type(pid) is not int or not 1<pid<=2147483647 or type(nonce) is not str
            or re.fullmatch(r'[a-f0-9]{32}',nonce) is None or nonce=='0'*32
            or any(type(v) is not str or re.fullmatch(r'[a-f0-9]{64}',v) is None for v in (context_sha256,request_sha256))
            or type(staging_identity) is not tuple or len(staging_identity)!=2
            or any(type(v) is not int or not 0<=v<=18446744073709551615 for v in staging_identity) or staging_identity[1]==0):raise _JointOutputPolicyRefusal('release labels')
    value=dict(version=1,scope='asg-joint-original-marker-release',pid=pid,nonce=nonce,
        context_sha256=context_sha256,request_sha256=request_sha256,staging_identity=list(staging_identity),action='source-free-marker-and-retire')
    payload=(json.dumps(value,separators=(',',':'))+'\n').encode()
    if len(payload)>1024:raise _JointOutputPolicyRefusal('release bound')
    return payload

def _joint_marker_release_labels(packet):
    if type(packet) is not bytes or not 0<len(packet)<=1024:raise _JointOutputPolicyRefusal('packet bound')
    try:
        labels=json.loads(packet)
        if type(labels) is not dict:raise _JointOutputPolicyRefusal('packet shape')
    except (TypeError,ValueError,RecursionError) as error:raise _JointOutputPolicyRefusal('packet shape') from error
    try:expected=_joint_marker_release_packet(pid=labels['pid'],nonce=labels['nonce'],context_sha256=labels['context_sha256'],request_sha256=labels['request_sha256'],staging_identity=tuple(labels['staging_identity']))
    except (KeyError,TypeError,ValueError) as error:raise _JointOutputPolicyRefusal('packet fields') from error
    if type(packet) is not bytes or packet!=expected:raise _JointOutputPolicyRefusal('noncanonical release')
    return labels

class _JointMarkerRoleCompatibility(_JointOutputRoleCompatibility):
    """Closed PURE marker packet domain, never an Original native grant."""
    def __init__(self, original, packet):
        super().__init__(original, packet)
        # The held marker must fit F_GETPATH before we signal readiness.
        marker_path = '/'.join((self.original.parents[2].path, self.child_name, self.marker_name))
        if len(marker_path.encode('utf-8')) > 1023:
            raise _JointOutputPolicyRefusal('marker path bound')

    @staticmethod
    def _release_labels(packet):
        return _joint_marker_release_labels(packet)

def _joint_marker_new_policy(original, packet):
    return _JointMarkerRoleCompatibility(original, packet)

_MARKER_TERMINAL_STATUSES=('complete','stopped','unknown')
_MARKER_TERMINAL_PHASES=('unverified','sealed','released','creating','created','marker-creating','marker-live','writing','written','verified','unlinking','removing','retired')

def _joint_marker_absence_refusal(state):
    state['policy'].unknown()
    return ValueError('marker_child_absence')

def _joint_marker_begin_remove(state, observed):
    policy=state['policy']
    if type(policy) is not _JointMarkerRoleCompatibility:raise ValueError('marker_remove_policy')
    policy.begin_remove(observed)
    state['child_retirement']=policy.child_stamp

def _joint_marker_removal_ready(state):
    policy=state['policy']
    if (type(policy) is not _JointMarkerRoleCompatibility or state['removed'] is not True
            or policy.phase!='retired' or policy.uncertain or policy.invalidated):
        raise ValueError('marker_directory_unwitnessed')
    _joint_output_signature(state['child_retirement'])

def _joint_marker_removed_directory(state, after, observed):
    """Pure consistency only; caller supplies actual held/private removal facts."""
    _joint_marker_removal_ready(state)
    policy=state['policy'];before=state['child_retirement']
    _joint_output_signature(before);_joint_output_signature(after)
    if (before[2] != stat.S_IFDIR | 0o700 or before[3] < 1
            or not _joint_output_same_identity(before, after)
            or after[3] not in (0, before[3])):
        policy.unknown()
        raise ValueError('marker_directory_identity')
    # Includes all immutable parents/files and exact empty92/absent child role.
    policy.retirement_compatible(observed)

def _joint_marker_terminal_report(state, policy, owner, ledger):
    # Pure diagnostics only. Unknown never turns into known from empty metadata.
    owner_closed=bool(owner is not None and owner._closed and not owner.uncertain
        and not owner.fds and not owner.scans)
    known=(state['finished'] and type(policy) is _JointMarkerRoleCompatibility
        and policy.phase=='retired' and not policy.uncertain and not policy.invalidated and owner_closed)
    slots=[]
    for role,attempted,removed in (('child',state['creation_attempted'],state['removed']),
                                   ('marker',bool(policy and policy.marker_attempted),state['unlinked'])):
        row=state[role]
        if row is not None:
            fd=row[0]
            slots.append(dict(role=role,fd=fd,state='pending' if ledger.get(fd) is None else 'retained'))
        elif attempted and not removed:
            slots.append(dict(role=role,fd=None,state='unwitnessed'))
    status='stopped' if known and policy.stopped else 'complete' if known else 'unknown'
    return dict(status=status,reason='stopped' if status=='stopped' else None if known else 'cleanup_uncertain',
        phase=policy.phase if policy is not None else 'unverified',
        owner_closed=owner_closed,
        marker_verified=bool(state.get('verified',False) and known),marker_retired=bool(known),
        cleanup_known=bool(known),uncertain=not known,unknown_slots=slots)

def _joint_marker_terminal_packet(context,pid,original,intent,nested,raw,report,drain_failed,uncertain,stopped):
    if (type(report) is not dict or tuple(report)!=('status','reason','phase','owner_closed','marker_verified','marker_retired','cleanup_known','uncertain','unknown_slots')
            or report.get('status') not in _MARKER_TERMINAL_STATUSES
            or type(report['unknown_slots']) is not list or any(type(row) is not dict for row in report['unknown_slots'])
            or type(drain_failed) is not list or len(drain_failed)>5 or len(set(drain_failed))!=len(drain_failed)
            or any(type(fd) is not int or not 3<=fd<=2147483647 for fd in drain_failed)
            or type(uncertain) is not bool or type(stopped) is not bool):
        raise ValueError('marker_terminal_shape')
    value=json.loads(_joint_marker_frame(context,pid,original,intent,nested,raw,'retired'))
    value['scope']='asg-joint-original-marker-terminal'
    value.update(report)
    if uncertain or drain_failed or report['uncertain'] or report['status']=='unknown':
        value.update(status='unknown',reason='cleanup_uncertain',marker_verified=False,
                     marker_retired=False,cleanup_known=False,uncertain=True)
    elif stopped:
        value.update(status='stopped',reason='stopped')
    value.update(writable_grant=False,execution_authorized=False,source_verified=False,
                 project_verified=False,mutation_authorized=False)
    slots=[dict(row) for row in value['unknown_slots']]
    for fd in drain_failed:
        found=next((row for row in slots if row['fd']==fd),None)
        if found is None:
            roles={90:'transport',91:'workspace',92:'staging'}
            slots.append(dict(role=roles.get(fd,'unassigned'),fd=fd,state='drain_failed'))
        else:found['state']='drain_failed'
    value['unknown_slots']=slots
    payload=json.dumps(value,separators=(',',':'))+'\n'
    _joint_marker_terminal_validate(value)
    if len(payload.encode('utf-8'))>2048:raise ValueError('marker_terminal_bound')
    return payload

def _joint_marker_terminal_validate(value):
    expected=('version','scope','pid','nonce','context_sha256','request_sha256','transport','workspace','staging',
        'captured_files','prechecked_modules','owner_matched','owner_closed','sdk_identity_matched',
        'sdk_identity_sha256','nested_request_sha256','marker_verified','marker_retired','writable_grant',
        'status','reason','phase','cleanup_known','uncertain','unknown_slots',
        'execution_authorized','source_verified','project_verified','mutation_authorized')
    if type(value) is not dict or tuple(value)!=expected or value['scope']!='asg-joint-original-marker-terminal':
        raise ValueError('marker_terminal_keys')
    if (type(value['version']) is not int or value['version']!=1
            or type(value['pid']) is not int or not 1<value['pid']<=2147483647
            or type(value['nonce']) is not str or re.fullmatch('[a-f0-9]{32}',value['nonce']) is None
            or value['nonce']=='0'*32 or type(value['captured_files']) is not int or value['captured_files']!=5
            or type(value['prechecked_modules']) is not int or value['prechecked_modules']!=4
            or value['owner_matched'] is not True or value['sdk_identity_matched'] is not True):
        raise ValueError('marker_terminal_binding')
    for key in ('context_sha256','request_sha256','sdk_identity_sha256','nested_request_sha256'):
        if type(value[key]) is not str or re.fullmatch('[a-f0-9]{64}',value[key]) is None:
            raise ValueError('marker_terminal_digest')
    for key in ('transport','workspace','staging'):
        if type(value[key]) is not list:raise ValueError('marker_terminal_parent')
        signature=_joint_output_signature(tuple(value[key]))
        if signature[2]!=(stat.S_IFDIR|0o700):raise ValueError('marker_terminal_parent')
    if value['status'] not in _MARKER_TERMINAL_STATUSES or value['phase'] not in _MARKER_TERMINAL_PHASES:
        raise ValueError('marker_terminal_domain')
    for key in ('owner_matched','owner_closed','sdk_identity_matched','marker_verified','marker_retired',
                'writable_grant','cleanup_known','uncertain','execution_authorized','source_verified','project_verified','mutation_authorized'):
        if type(value[key]) is not bool:raise ValueError('marker_terminal_boolean')
    if any(value[k] for k in ('writable_grant','execution_authorized','source_verified','project_verified','mutation_authorized')):
        raise ValueError('marker_terminal_authority')
    slots=value['unknown_slots']
    if type(slots) is not list or len(slots)>5:raise ValueError('marker_terminal_slots')
    seen=set();seen_fds=set();seen_roles=set()
    for row in slots:
        if (type(row) is not dict or tuple(row)!=('role','fd','state')
                or row['role'] not in ('child','marker','transport','workspace','staging','unassigned')
                or row['state'] not in ('pending','retained','unwitnessed','drain_failed')
                or row['fd'] is not None and (type(row['fd']) is not int or not 3<=row['fd']<=2147483647)
                or row['fd'] is None and row['state']!='unwitnessed'
                or (row['role'],row['fd']) in seen or row['role'] in seen_roles
                or row['fd'] is not None and row['fd'] in seen_fds):raise ValueError('marker_terminal_slot')
        seen.add((row['role'],row['fd']));seen_roles.add(row['role'])
        if row['fd'] is not None:seen_fds.add(row['fd'])
    if value['status']=='complete':
        if (value['reason'] is not None or value['phase']!='retired' or not value['owner_closed']
                or not value['marker_verified'] or not value['marker_retired'] or not value['cleanup_known']
                or value['uncertain'] or slots):raise ValueError('marker_terminal_complete')
    elif value['status']=='stopped':
        if (value['reason'] not in ('stopped','deadline') or value['phase']!='retired' or not value['owner_closed']
                or not value['marker_retired'] or not value['cleanup_known'] or value['uncertain'] or slots):
            raise ValueError('marker_terminal_stopped')
    elif (value['reason']!='cleanup_uncertain' or value['marker_verified'] or value['marker_retired']
            or value['cleanup_known'] or not value['uncertain']):raise ValueError('marker_terminal_unknown')
    return value

if __name__ == '__main__':
    raise SystemExit(main(sys.argv[1:]))

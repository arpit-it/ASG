# SPDX-License-Identifier: MPL-2.0
# Copyright 2026 Arpit Sinha
"""Read-only cooperative observations for a directly owned Darwin ARM64 child.

The caller exclusively retains the Popen/reaping handle. This is not a security
boundary against arbitrary same-process reapers, a restart ownership service or
proof that descendants stopped. Nothing here launches, signals or reaps a child.
"""
from dataclasses import dataclass
import ctypes
import os
import platform
import signal
import sys


class OwnedChildObservationError(RuntimeError):
    pass


@dataclass(frozen=True)
class ChildIdentity:
    pid: int
    parent: int
    uid: int
    group: int
    start_seconds: int
    start_microseconds: int


@dataclass(frozen=True)
class ChildExit:
    returncode: int


@dataclass(frozen=True)
class GroupMembership:
    """Two matching bounded reads, not an atomic snapshot or cessation proof."""
    pids: tuple[int, ...]
    root_exit: ChildExit | None


MAX_GROUP_MEMBERS = 128


class _SigValue(ctypes.Union):
    _fields_ = [('integer', ctypes.c_int), ('pointer', ctypes.c_void_p)]


class _SigInfo(ctypes.Structure):
    _fields_ = [('signo', ctypes.c_int), ('error', ctypes.c_int),
                ('code', ctypes.c_int), ('pid', ctypes.c_int),
                ('uid', ctypes.c_uint), ('status', ctypes.c_int),
                ('address', ctypes.c_void_p), ('value', _SigValue),
                ('band', ctypes.c_long), ('padding', ctypes.c_ulong * 7)]


class _BSDInfo(ctypes.Structure):
    _fields_ = ([(name, ctypes.c_uint32) for name in
                 ('flags', 'state', 'xstatus', 'pid', 'parent', 'uid', 'gid',
                  'ruid', 'rgid', 'svuid', 'svgid', 'reserved')]
                + [('comm', ctypes.c_char * 16), ('name', ctypes.c_char * 32)]
                + [(name, ctypes.c_uint32) for name in
                   ('nfiles', 'group', 'jobc', 'tty', 'tty_group')]
                + [('nice', ctypes.c_int32), ('start_seconds', ctypes.c_uint64),
                   ('start_microseconds', ctypes.c_uint64)])


class _DarwinBackend:
    def __init__(self):
        if (sys.platform != 'darwin' or platform.machine() != 'arm64' or
                ctypes.sizeof(ctypes.c_void_p) != 8 or
                ctypes.sizeof(ctypes.c_long) != 8 or ctypes.sizeof(ctypes.c_int) != 4 or
                ctypes.sizeof(_SigInfo) != 104 or ctypes.sizeof(_BSDInfo) != 136):
            raise OwnedChildObservationError('Owned-child observation is unsupported on this host.')
        self.proc = ctypes.CDLL('/usr/lib/libproc.dylib', use_errno=True)
        self.proc.proc_pidinfo.argtypes = [ctypes.c_int, ctypes.c_int,
                                          ctypes.c_uint64, ctypes.c_void_p, ctypes.c_int]
        self.proc.proc_pidinfo.restype = ctypes.c_int
        self.proc.proc_listpids.argtypes = [ctypes.c_uint, ctypes.c_uint,
                                           ctypes.c_void_p, ctypes.c_int]
        self.proc.proc_listpids.restype = ctypes.c_int
        self.system = ctypes.CDLL('/usr/lib/libSystem.B.dylib', use_errno=True)
        self.system.waitid.argtypes = [ctypes.c_int, ctypes.c_uint,
                                      ctypes.POINTER(_SigInfo), ctypes.c_int]
        self.system.waitid.restype = ctypes.c_int

    def identity(self, pid):
        value = _BSDInfo()
        count = self.proc.proc_pidinfo(pid, 3, 0, ctypes.byref(value), ctypes.sizeof(value))
        # Public PROC_PIDTBSDINFO and SZOMB. Zombie metadata is not relied upon.
        if count != ctypes.sizeof(value) or value.state == 5:
            return None
        return ChildIdentity(value.pid, value.parent, value.uid, value.group,
                             value.start_seconds, value.start_microseconds)

    def members(self, group):
        # One extra slot detects saturation at the supported bound. The raw API
        # returns bytes; proc_listpgrppids instead returns a PID count.
        data = (ctypes.c_int * (MAX_GROUP_MEMBERS + 1))()
        count = self.proc.proc_listpids(2, group, data, ctypes.sizeof(data))
        if count <= 0 or count >= ctypes.sizeof(data) or count % ctypes.sizeof(ctypes.c_int):
            raise OwnedChildObservationError('Group membership is unavailable or incomplete.')
        return tuple(data[:count // ctypes.sizeof(ctypes.c_int)])

    def exit(self, pid):
        info = _SigInfo()
        # Public P_PID, WEXITED, WNOWAIT and WNOHANG. Never P_ALL or a reap.
        if self.system.waitid(1, pid, ctypes.byref(info), 0x04 | 0x20 | 0x01) != 0:
            raise OwnedChildObservationError('Owned child is no longer waitable.')
        if info.pid == 0:
            return None
        if info.pid != pid or info.signo != signal.SIGCHLD:
            raise OwnedChildObservationError('Owned-child exit identity changed.')
        # si_uid is not populated reliably by this host's waitid; do not trust it.
        if info.code == 1 and 0 <= info.status <= 255:  # CLD_EXITED
            return ChildExit(info.status)
        if info.code in (2, 3) and 0 < info.status < signal.NSIG:
            return ChildExit(-info.status)  # CLD_KILLED / CLD_DUMPED
        raise OwnedChildObservationError('Owned-child exit is unavailable.')


class OwnedChildObservation:
    """A non-transferable, read-only lease; the caller owns cleanup and reaping.

    An injected backend is a deterministic test seam, not trusted receipt proof.
    The process must be the caller's direct child in its own fresh process group.
    Do not call Popen.poll/wait or another reaper while using this lease.
    """
    def __init__(self):
        raise TypeError('Use capture with an exclusively owned child handle.')

    @classmethod
    def capture(cls, process, *, backend=None):
        pid = process.pid
        if type(pid) is not int or not 1 < pid <= 2147483647 or process.returncode is not None:
            raise OwnedChildObservationError('A live exclusively owned child is required.')
        backend = _DarwinBackend() if backend is None else backend
        first, second = backend.identity(pid), backend.identity(pid)
        if (not isinstance(first, ChildIdentity) or first != second or
                any(type(item) is not int for item in
                    (first.pid, first.parent, first.uid, first.group,
                     first.start_seconds, first.start_microseconds)) or
                first.pid != pid or first.parent != os.getpid() or
                first.uid != os.getuid() or first.group != pid or
                not 0 < first.start_seconds <= 0xffffffffffffffff or
                type(first.start_microseconds) is not int or
                not 0 <= first.start_microseconds < 1000000):
            raise OwnedChildObservationError('Live owned-child identity is unavailable.')
        value = object.__new__(cls)
        value._identity = first
        value._process, value._backend = process, backend
        value._owner, value._closed, value._exit = os.getpid(), False, None
        return value

    @property
    def identity(self):
        return self._identity

    def _require_open(self):
        if (self._closed or os.getpid() != self._owner or os.getuid() != self.identity.uid or
                self._process.pid != self.identity.pid or self._process.returncode is not None):
            raise OwnedChildObservationError('Owned-child observation lease is unavailable.')

    def observe_exit(self):
        try:
            self._require_open()
            current = self._backend.identity(self.identity.pid)
            if current is not None and current != self.identity:
                raise OwnedChildObservationError('Owned-child identity changed.')
            self._require_open()
            result = self._backend.exit(self.identity.pid)
            self._require_open()
            if result is None:
                if current is None or self._exit is not None:
                    raise OwnedChildObservationError('Owned-child identity is unavailable.')
                return None
            if (not isinstance(result, ChildExit) or type(result.returncode) is not int or
                    not -signal.NSIG < result.returncode <= 255 or
                    (self._exit is not None and self._exit != result)):
                raise OwnedChildObservationError('Owned-child exit observation changed.')
            self._exit = result
            return result
        except Exception:
            self._closed = True
            raise

    def observe_membership(self):
        """Return matching bounded group reads under the exclusive root lease.

        Equal reads cannot prove atomic completeness or containment. Callers must
        not turn root-only membership into a cleanup receipt or restart authority.
        A changing group is unavailable; this method never retries or signals it.
        """
        try:
            before = self.observe_exit()
            first = self._backend.members(self.identity.group)
            self._require_open()
            second = self._backend.members(self.identity.group)
            self._require_open()
            after = self.observe_exit()
            def validate(value):
                if (type(value) is not tuple or not 1 <= len(value) <= MAX_GROUP_MEMBERS or
                        any(type(pid) is not int or not 1 < pid <= 2147483647 for pid in value) or
                        len(set(value)) != len(value) or self.identity.pid not in value):
                    raise OwnedChildObservationError('Group membership is malformed or unavailable.')
                return tuple(sorted(value))
            first, second = validate(first), validate(second)
            if first != second or before != after:
                raise OwnedChildObservationError('Group membership changed during observation.')
            return GroupMembership(first, after)
        except Exception:
            self._closed = True
            raise

    def close(self):
        self._closed = True

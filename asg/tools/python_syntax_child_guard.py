# SPDX-License-Identifier: MPL-2.0
# Copyright 2026 Arpit Sinha
"""Fake-only exclusive-child handoff model; no native binding or launcher.

Injected kernel/context/lock implementations are cooperative test boundaries.
Issuance models a trusted fixed launch; it cannot authenticate a real launcher.
An eventual native adapter must reuse the checked non-reaping kernel primitive,
solely own reaping, and atomically validate the exact owned child and group.
"""
from contextlib import contextmanager
from dataclasses import dataclass

from python_syntax_supervisor_core import ChildState, OwnershipLost

_ISSUE = object()


class GuardRefused(RuntimeError):
    """Wrong lifecycle/reentrant operation; no child authority was exercised."""


@dataclass(frozen=True)
class CreatorContext:
    process: object
    thread: object


@dataclass(frozen=True)
class LaunchBinding:
    owner: object
    handle: object
    identity: object
    exclusive: bool


@dataclass(frozen=True)
class ChildSnapshot:
    identity: object
    state: ChildState
    group_owned: bool
    exit_code: int | None = None
    returncode: int | None = None


@dataclass(frozen=True)
class GuardProof:
    owner: object
    sequence: int
    state: ChildState
    exit_code: int | None


@dataclass(frozen=True)
class ReapConfirmation:
    identity: object
    exit_code: int


@dataclass(frozen=True)
class ChildReceipt:
    """Child reap/mark confirmation only, NOT pipe or supervisor cleanup."""
    exit_code: int
    native_verified: bool = False
    grants_execution: bool = False


class FixedChildKernel:
    """Mandatory injected fake kernel. No default OS implementation exists.

    take_fixed_launch must atomically refuse borrowed/reused launches, retain
    uncertain handles on errors, and bind owner to the pre-owned fixed child.
    inspect_owned uses fresh non-reaping waitability and group checks; it MUST
    NOT use poll/wait/terminate/kill methods which could become another reaper.
    signal_term/signal_final atomically revalidate the passed snapshot while
    holding the exclusive reaper lock. Only these two signals are representable.
    reap_owned returns None ONLY if no reap happened and the child stays owned;
    a confirmation means the sole reap completed. Uncertain reap throws/loss
    permanently forbids all further child queries/signals/reaps.
    mark_returncode/read_returncode operate on the ORIGINAL strong handle only,
    never perform kernel queries, and never synthesize unknown status. After a
    confirmed reap these are the only permitted recovery operations. A correct
    mark prevents the future process finalizer from polling a reused identifier.
    """
    def take_fixed_launch(self, owner):
        raise NotImplementedError

    def inspect_owned(self, handle):
        raise NotImplementedError

    def signal_term(self, handle, snapshot):
        raise NotImplementedError

    def signal_final(self, handle, snapshot):
        raise NotImplementedError

    def reap_owned(self, handle, snapshot):
        raise NotImplementedError

    def mark_returncode(self, handle, code):
        raise NotImplementedError

    def read_returncode(self, handle):
        raise NotImplementedError


class ExecutionContext:
    def current(self):
        raise NotImplementedError


class ReaperLock:
    """try_acquire is nonblocking; all competing reapers must obey this lock."""
    def try_acquire(self):
        raise NotImplementedError

    def release(self):
        raise NotImplementedError


class ExclusiveLaunchCapability:
    def __init__(self, secret, kernel, context, lock, creator):
        if secret is not _ISSUE:
            raise GuardRefused("Use a fixed-launch authority.")
        self._kernel, self._context, self._lock = kernel, context, lock
        self._creator = creator
        self._used = False


class FixedLaunchAuthority:
    """One inert fake issuance; accepts no process object, identifier or command.

    Native launch provenance and default/native issuance are NOT implemented.
    A fresh authority cannot bypass the kernel's independent one-use launch claim.
    """
    def __init__(self, *, kernel, context, reaper_lock):
        if (not isinstance(kernel, FixedChildKernel) or not isinstance(context, ExecutionContext)
                or not isinstance(reaper_lock, ReaperLock)):
            raise GuardRefused("Supply all injected fixed-launch boundaries.")
        self._kernel, self._context, self._lock = kernel, context, reaper_lock
        self._issued = False

    def issue(self):
        if self._issued:
            raise GuardRefused("Launch authority already consumed.")
        self._issued = True
        creator = self._context.current()
        if (type(creator) is not CreatorContext or creator.process is None or creator.thread is None):
            raise GuardRefused("Invalid creator context.")
        return ExclusiveLaunchCapability(_ISSUE, self._kernel, self._context, self._lock, creator)


class ChildGuard:
    def __init__(self, capability):
        if type(capability) is not ExclusiveLaunchCapability or capability._used:
            raise GuardRefused("Use a fresh exclusive launch capability.")
        capability._used = True  # Reserve before any injected callback.
        self._kernel, self._context, self._lock = capability._kernel, capability._context, capability._lock
        self._owner = object()
        self._creator = capability._creator
        self._binding = self._proof = None
        self._sequence = 0
        self._busy = self._bound_attempted = False
        self._lost = self._failed = self._reaped = False
        self._term = self._final = False
        self._exit = None
        self._receipt = None

    @property
    def ownership_lost(self):
        return self._lost

    @property
    def operation_failed(self):
        return self._failed

    @property
    def reap_confirmed(self):
        return self._reaped

    @property
    def confirmed_exit_code(self):
        """Actual sole-reap result, even while handle marking needs recovery.

        An observed exit alone returns None. This immutable fact is not a
        cleanup receipt and grants no further child authority.
        """
        return self._exit if self._reaped else None

    @property
    def has_owned_binding(self):
        """Retained validated launch, not a fresh kernel ownership proof.

        A failed observation after adoption must recover with the same binding;
        it cannot repeat the one-use launch handoff. Permanent loss revokes it.
        """
        return self._binding is not None and not self._lost

    @property
    def retains_handle(self):
        # On uncertain handoff, retain the kernel which must retain its handle.
        return self._bound_attempted and self._receipt is None

    @property
    def receipt(self):
        return self._receipt

    def _lose(self):
        self._lost = True
        self._proof = None
        raise OwnershipLost("Exclusive child ownership unavailable.") from None

    def _check_context(self):
        value = self._context.current()
        if (type(value) is not CreatorContext or value.process is None or value.thread is None):
            self._lose()
        if self._creator is None:
            self._creator = value
        elif value.process is not self._creator.process or value.thread is not self._creator.thread:
            self._lose()

    @contextmanager
    def _operation(self, *, marking=False):
        if (self._busy or self._lost or self._receipt is not None
                or (self._failed and not marking)):
            raise GuardRefused("Child operation is unavailable.")
        self._busy = True
        acquired = entered = False
        try:
            self._check_context()
            acknowledgement = self._lock.try_acquire()
            if type(acknowledgement) is not bool:
                self._lose()
            acquired = acknowledgement is True
            if not acquired:
                raise GuardRefused("Exclusive reaper lock is busy.")
            self._check_context()
            entered = True
            yield
            self._check_context()
        except (OwnershipLost, ChildProcessError):
            self._lose()
        except GuardRefused:
            if entered:
                self._failed = True
                self._proof = None
            raise
        except Exception:
            self._failed = True
            self._proof = None
            raise GuardRefused("Child operation failed; ownership retained.") from None
        finally:
            try:
                if acquired:
                    try:
                        self._lock.release()
                        self._check_context()
                    except Exception:
                        self._lose()
            finally:
                self._busy = False

    def bind(self):
        if self._bound_attempted:
            raise GuardRefused("Launch binding is one-use.")
        with self._operation():
            self._bound_attempted = True
            try:
                binding = self._kernel.take_fixed_launch(self._owner)
            except Exception:
                self._lose()  # An uncertain handoff cannot be repeated.
            if type(binding) is LaunchBinding:
                self._binding = binding  # Retain original even when invalid.
            if (type(binding) is not LaunchBinding or binding.owner is not self._owner
                    or binding.handle is None or binding.identity is None or binding.exclusive is not True):
                self._lose()
            self._check_context()
            self._snapshot()

    def retry_operation(self):
        if self._busy or self._lost or self._reaped or not self._failed:
            return False
        self._failed = False
        self._proof = None
        return True

    def _require_unreaped(self):
        if self._binding is None or self._reaped:
            raise GuardRefused("No owned unreaped child.")

    def _snapshot(self):
        self._require_unreaped()
        snapshot = self._kernel.inspect_owned(self._binding.handle)
        self._check_context()
        if (type(snapshot) is not ChildSnapshot or snapshot.identity is not self._binding.identity
                or snapshot.group_owned is not True or snapshot.returncode is not None
                or snapshot.state not in (ChildState.LIVE, ChildState.EXITED)
                or (snapshot.state is ChildState.LIVE and snapshot.exit_code is not None)
                or (snapshot.state is ChildState.EXITED and (type(snapshot.exit_code) is not int
                    or not -255 <= snapshot.exit_code <= 255))):
            self._lose()
        if self._exit is not None and (snapshot.state is not ChildState.EXITED or snapshot.exit_code != self._exit):
            self._lose()
        if snapshot.state is ChildState.EXITED:
            self._exit = snapshot.exit_code
        return snapshot

    def observe(self):
        with self._operation():
            snapshot = self._snapshot()
            self._sequence += 1
            proof = GuardProof(self._owner, self._sequence, snapshot.state, snapshot.exit_code)
            self._proof = proof
        return proof

    def _consume(self, proof):
        self._require_unreaped()
        if type(proof) is not GuardProof or proof is not self._proof or proof.owner is not self._owner:
            self._lose()
        self._proof = None  # Single use before injected authority calls.
        return self._snapshot()

    def signal_term(self, proof):
        if self._term or self._final:
            raise GuardRefused("TERM already acknowledged.")
        with self._operation():
            snapshot = self._consume(proof)
            result = self._kernel.signal_term(self._binding.handle, snapshot)
            self._check_context()
            if type(result) is not bool:
                self._lose()
            self._term = result
        return result

    def signal_final(self, proof):
        if not self._term or self._final:
            raise GuardRefused("Final signal is out of order.")
        with self._operation():
            snapshot = self._consume(proof)
            result = self._kernel.signal_final(self._binding.handle, snapshot)
            self._check_context()
            if type(result) is not bool:
                self._lose()
            self._final = result
        return result

    def reap(self, proof):
        if not self._final:
            raise GuardRefused("Final signal must precede reap.")
        with self._operation():
            snapshot = self._consume(proof)
            if snapshot.state is not ChildState.EXITED:
                return None
            try:
                result = self._kernel.reap_owned(self._binding.handle, snapshot)
            except Exception:
                self._lose()  # It may already have reaped; never query again.
            if result is None:
                return None
            if (type(result) is not ReapConfirmation or result.identity is not self._binding.identity
                    or type(result.exit_code) is not int or result.exit_code != self._exit):
                self._lose()
            self._reaped = True  # Record BEFORE marking or any further callbacks.
            self._check_context()
            marked = self._mark()
        if marked:
            self._finish()
        return self._receipt

    def _mark(self):
        # These methods may only access the retained handle's local returncode.
        value = self._kernel.read_returncode(self._binding.handle)
        self._check_context()
        if value is not None and (type(value) is not int or value != self._exit):
            self._lose()
        if value is None:
            self._kernel.mark_returncode(self._binding.handle, self._exit)
            self._check_context()
            value = self._kernel.read_returncode(self._binding.handle)
            self._check_context()
        if value is not None and (type(value) is not int or value != self._exit):
            self._lose()
        if value is None:
            # An absent mark can be retried, but never query/reap again.
            self._failed = True
            return False
        self._failed = False
        return True

    def retry_mark(self):
        if not self._reaped:
            raise GuardRefused("No confirmed reap to mark.")
        with self._operation(marking=True):
            marked = self._mark()
        if marked:
            self._finish()
        return self._receipt

    def _finish(self):
        self._receipt = ChildReceipt(self._exit)
        self._binding = self._kernel = self._context = self._lock = None

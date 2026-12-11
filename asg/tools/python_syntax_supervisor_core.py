# SPDX-License-Identifier: MPL-2.0
# Copyright 2026 Arpit Sinha
"""Pure fixed-worker ownership core. There is deliberately no native port.

Ports are cooperative injected test boundaries, not containment or native proof.
A future native port must exclusively own reaping, atomically revalidate each
proof at signal/reap, and implement nonblocking, idempotent pending operations.
Exceptions never imply that an external effect did not happen. Lost waitability
cannot be recovered by looking up an identifier or borrowing another worker.
"""
from dataclasses import dataclass
from enum import Enum
import math
import threading

from python_syntax_supervisor_protocol import ControlDecoder, ProtocolRefused

IO_CHUNK = 4096
MAX_STDOUT = 16 * 1024
MAX_STDERR = 2048
STOP_GRACE = 2.0
CLEANUP_TIMEOUT = 6.0


class OwnershipLost(RuntimeError):
    """Irreversible loss/foreign ownership; never recover by identifier lookup.

    Ports MUST raise this (or ChildProcessError) when atomic signal/reap
    revalidation cannot confirm the same owned unreaped child. Ordinary
    operation errors retain uncertainty and may allow explicit same-owner retry.
    """


class OwnerState(Enum):
    """Injected app-owner observation, never child signalling authority."""
    CURRENT = "current"
    LOST = "lost"
    UNAVAILABLE = "unavailable"


class ChildState(Enum):
    LIVE = "live"
    EXITED = "exited-unreaped"
    LOST = "lost"


@dataclass(frozen=True)
class StartupPending:
    """Same retained startup attempt; no child identity or authority exists yet."""
    owner: object

    @property
    def grants_execution(self):
        return False

    @property
    def confirms_cleanup(self):
        return False


@dataclass(frozen=True)
class StartupAborted:
    """Constructor entry was permanently prevented, NOT resource release."""
    owner: object

    @property
    def grants_execution(self):
        return False

    @property
    def confirms_cleanup(self):
        return False


class FixedConstructorProvider:
    """Injected fixed backend only. allocate is INERT (future Popen.__new__).

    initialize may block only on the already-owned creation lane, never Core's
    caller. It receives the exact retained allocation (future __init__). No
    executable, arguments, paths or saved identity API is admitted here.
    """
    def allocate(self):
        raise NotImplementedError

    def initialize(self, original):
        raise NotImplementedError


class OwnedCreationLane:
    """Already-owned nonblocking submission; never starts threads/executors.

    True acknowledges admission. False is POSITIVE proof no callback was queued.
    Exceptions/nonbool mean unknown settlement even if work was enqueued. The
    callback may run once later; duplicate/inline callbacks are refused safely.
    """
    def submit(self, work):
        raise NotImplementedError


class OwnedConstructorAttempt:
    """Retains one allocation/attempt; never performs native cleanup itself.

    No external callback runs under the short state lock. Constructor entry is
    gated by submit acknowledgement and the owning Core's current permit. Any
    entered failure remains uncertain; no exception/handle flag proves no child.
    Unknown queue settlement remains owned until the actual callback drains.
    The original handle is never automatically dropped, including after error.
    """
    def __init__(self, owner, provider, lane):
        if (owner is None or not isinstance(provider, FixedConstructorProvider)
                or not isinstance(lane, OwnedCreationLane)):
            raise ValueError("Use fixed owned startup boundaries.")
        self.owner, self._provider, self._lane = owner, provider, lane
        self._lock = threading.Lock()
        self._permit = None
        self._started = self._acked = self._callback_seen = False
        self._revoked = self._entered = self._failed = self._initialized = False
        self._settled = True
        self._original = None

    def _bind_permit(self, permit):
        with self._lock:
            if self._permit is not None or self._started:
                raise ValueError("Startup attempt already has an owner.")
            self._permit = permit

    @property
    def original_handle(self):
        with self._lock:
            return self._original

    @property
    def initialized(self):
        with self._lock:
            return self._initialized

    @property
    def failed(self):
        with self._lock:
            return self._failed

    @property
    def settled(self):
        with self._lock:
            return self._settled

    @property
    def aborted(self):
        with self._lock:
            return self._revoked and not self._entered

    def revoke(self):
        with self._lock:
            self._revoked = True

    def _allowed(self):
        with self._lock:
            permit = self._permit
            revoked = self._revoked
        if revoked or permit is None:
            return False
        try:
            allowed = permit() is True
        except Exception:
            allowed = False
        if not allowed:
            self.revoke()
        return allowed

    def start(self):
        with self._lock:
            if self._started or self._permit is None:
                raise ValueError("Startup is one-use and requires its owning permit.")
            self._started = True
            if self._revoked:
                return  # No submission or constructor entry occurred.
            self._settled = False
        try:
            acknowledgement = self._lane.submit(self._run)
        except Exception:
            self.revoke()  # Might have queued; never synthesize settlement.
            return
        allowed = self._allowed() if acknowledgement is True else False
        with self._lock:
            if acknowledgement is False:
                self._revoked = True
                self._settled = True  # Lane explicitly confirms nothing queued.
            elif acknowledgement is not True:
                self._revoked = True  # Unknown settlement until callback drain.
            elif allowed and not self._revoked and not self._callback_seen:
                self._acked = True
            else:
                self._revoked = True

    def _run(self):
        with self._lock:
            if self._callback_seen:
                return
            self._callback_seen = True
            if not self._acked or self._revoked:
                self._revoked = True  # Inline/pre-ack callbacks must not wait.
                self._settled = True
                return
        try:
            if not self._allowed():
                return
            original = self._provider.allocate()
            with self._lock:
                self._original = original  # Retain BEFORE initialize/callbacks.
            if original is None:
                raise ValueError("Fixed allocation unavailable.")
            if not self._allowed():
                return
            with self._lock:
                if self._revoked:
                    return
                self._entered = True
            self._provider.initialize(original)
            with self._lock:
                self._initialized = True  # Even late success remains owned.
        except Exception:
            with self._lock:
                self._failed = self._revoked = True
        finally:
            with self._lock:
                if not self._entered:
                    self._revoked = True
                self._settled = True

    def observation(self):
        with self._lock:
            aborted = self._revoked and not self._entered
        return StartupAborted(self.owner) if aborted else StartupPending(self.owner)


@dataclass(frozen=True)
class OwnedProof:
    owner: object
    state: ChildState
    exit_code: int | None = None


@dataclass(frozen=True)
class WorkerObservation:
    stdout: bytes
    stderr: bytes
    exit_code: int | None


@dataclass(frozen=True)
class CleanupReceipt:
    """Confirmation from injected port only; never native acceptance."""
    started: bool
    native_verified: bool = False
    grants_execution: bool = False


class FixedWorkerPort:
    """Inert, exclusively owned fixed worker, with no command/path/PID API.

    Call super().__init__(). None reads mean would-block; empty bytes mean EOF.
    Input writes return accepted bytes. False completion means would-block and
    must be idempotent across ticks. start is invoked once, including on error;
    startup_ready subsequently observes its completion. Channels must remain
    readable during startup/Stop. release confirms pipes AND owned resources.
    Proofs must belong to _owner and refer to the same unreaped direct child.
    Signal/reap MUST atomically revalidate proof, not trust a cached observation.
    Lost/foreign/changed ownership must raise OwnershipLost or ChildProcessError;
    it cannot be reported as a retryable operation error. Even an inert port
    requires independent release confirmation before a cleanup receipt exists.
    Stop operations must not join this core or its readers. No native adapter is
    admitted here, including interpreter selection or parent-loss recovery.
    """
    def __init__(self):
        self._owner = object()
        self._claimed = False
        self._constructor_attempt = None

    def configure_constructor_attempt(self, provider, lane):
        """Inert allocation only; configure before Core claims the port."""
        if self._claimed or self._constructor_attempt is not None:
            raise ValueError("Configure one startup attempt before admission.")
        self._constructor_attempt = OwnedConstructorAttempt(self._owner, provider, lane)
        return self._constructor_attempt

    def owner_state(self):
        """Mandatory nonblocking probe of the same app owner, without arguments.

        A native port must independently establish this observation; the pure
        core provides no detector or atomic owner/dispatch guarantee. The probe
        must remain usable through result publication after child/pipe release. Unknown
        state permanently revokes work but does not revoke owned child cleanup.
        Abrupt supervisor death cannot execute this cooperative fence.
        """
        raise NotImplementedError

    def start(self):
        raise NotImplementedError

    def startup_ready(self):
        raise NotImplementedError

    def write_input(self, data):
        raise NotImplementedError

    def close_input(self):
        raise NotImplementedError

    def read_stdout(self, limit):
        raise NotImplementedError

    def read_stderr(self, limit):
        raise NotImplementedError

    def observe_owned_child(self):
        """Return fresh OwnedProof, or StartupPending before any owned handoff.

        Pending must refer to this same attempted startup, never a new launch.
        It grants no query/signalling/reaping/release permission. Readiness may
        become true only when the exact owned child handoff is available.
        """
        raise NotImplementedError

    def signal_owned_group(self, proof, *, final):
        raise NotImplementedError

    def reap_owned_child(self, proof):
        raise NotImplementedError

    def release(self):
        raise NotImplementedError


class OwnershipCore:
    """One fixed request, bounded ticks, explicit recovery of uncertain cleanup.

    feed/finish/stop only revoke or accept data; advance performs bounded port
    work. A returned payload is never syntax validation or execution authority.
    Any cleanup fault latches ownership until retry_cleanup. Unknown/lost proof
    remains blocked even on retry. No automatic restart, replacement or reuse.
    """
    def __init__(self, port, *, clock, deadline):
        if not isinstance(port, FixedWorkerPort) or port._claimed:
            raise ValueError("Use a fresh inert fixed-worker port.")
        if not callable(clock) or type(deadline) not in (int, float) or not math.isfinite(deadline):
            raise ValueError("Use a finite monotonic deadline.")
        # Reserve before any injected callbacks. Keep the same owner for life.
        port._claimed = True
        self._port, self._owner = port, port._owner
        self._clock, self._deadline = clock, deadline
        self._decoder = ControlDecoder()
        self._request = None
        self._offset = 0
        self._input_eof_requested = self._input_closed = False
        self._attempted = self._ready = self._stopped = False
        self._term = self._final = self._reaped = False
        self._stdout_eof = self._stderr_eof = False
        self._stdout, self._stderr = bytearray(), bytearray()
        self._exit = None
        self._last_time = None
        self._stop_time = None
        self._advancing = False
        self._reason = None
        self._cleanup_failed = False
        self._ownership_lost = self._child_observed = self._startup_aborted = False
        self._owner_lost = self._checking_owner = self._publishing = False
        self._receipt = None
        self._constructor_attempt = port._constructor_attempt
        if self._constructor_attempt is not None:
            if (type(self._constructor_attempt) is not OwnedConstructorAttempt
                    or self._constructor_attempt.owner is not self._owner):
                raise ValueError("Startup attempt has a different owner.")
            self._constructor_attempt._bind_permit(self._constructor_permitted)

    def _constructor_permitted(self):
        # Creation-lane probes must be thread-safe observations. Only the owner
        # loop updates its time sample, reentrancy guard and revocation reason.
        def revoked():
            return (self._stopped or self._owner_lost or self._ownership_lost
                    or self._receipt is not None)
        if revoked():
            return False
        prior = self._last_time
        try:
            state = self._port.owner_state()
            value = self._clock()
        except Exception:
            return False
        return (type(state) is OwnerState and state is OwnerState.CURRENT
                and type(value) in (int, float) and math.isfinite(value)
                and (prior is None or value >= prior)
                and value < self._deadline and not revoked())

    @property
    def observation(self):
        return WorkerObservation(bytes(self._stdout), bytes(self._stderr), self._exit)

    @property
    def completed_payload(self):
        """Raw worker bytes after clean lifecycle, never a validated report."""
        if self._publishing:
            self._revoke("publication unavailable")
            return None
        self._publishing = True
        try:
            try:
                self._time()
            except Exception:
                self._revoke("publication unavailable")
                return None
            if (self._receipt is None or not self._receipt.started or self._reason is not None
                    or not self._input_eof_requested or self._offset != len(self._request)
                    or self._exit != 0 or self._stderr):
                return None
            return self.observation
        finally:
            self._publishing = False

    @property
    def cleanup(self):
        return self._receipt

    @property
    def cleanup_failed(self):
        return self._cleanup_failed

    @property
    def ownership_lost(self):
        return self._ownership_lost

    @property
    def owner_lost(self):
        """App-owner loss/uncertainty; distinct from lost child ownership."""
        return self._owner_lost

    @property
    def reason(self):
        return self._reason

    @property
    def owns_resources(self):
        return self._receipt is None

    def feed(self, chunk):
        try:
            actions = self._decoder.feed(chunk)
        except ProtocolRefused:
            self._revoke("protocol refused")
            raise
        # Inspect revocation for the whole batch before adopting any request.
        if self._decoder.revoked:
            self.stop()
            return
        for action in actions:
            if action.kind == "request":
                self._request = action.request_bytes
            elif action.kind == "eof":
                self._input_eof_requested = True

    def finish(self):
        try:
            self._decoder.finish()
        finally:
            self._revoke("control closed")

    def stop(self):
        self._revoke("stopped")

    def _revoke(self, reason):
        self._stopped = True
        if self._constructor_attempt is not None:
            self._constructor_attempt.revoke()  # Eager, including inside submit.
        if self._reason is None:
            self._reason = reason

    def retry_cleanup(self):
        if (self._advancing or self._ownership_lost or not self._cleanup_failed
                or self._receipt is not None):
            return False
        self._cleanup_failed = False
        self._stop_time = None
        return True

    def _fault(self):
        self._revoke("worker boundary refused")
        self._cleanup_failed = True

    def _check_owner(self):
        if self._owner_lost:
            return
        if self._checking_owner:
            self._owner_lost = True
            self._revoke("owner unavailable")
            return
        self._checking_owner = True
        try:
            try:
                state = self._port.owner_state()
            except Exception:
                state = OwnerState.UNAVAILABLE
            if type(state) is not OwnerState or state is not OwnerState.CURRENT:
                self._owner_lost = True
                self._revoke("owner lost" if state is OwnerState.LOST else "owner unavailable")
        finally:
            self._checking_owner = False

    def _time(self):
        self._check_owner()
        value = self._clock()
        if (type(value) not in (int, float) or not math.isfinite(value)
                or (self._last_time is not None and value < self._last_time)):
            raise ValueError("Invalid monotonic clock.")
        self._last_time = value
        if value >= self._deadline:
            self._revoke("deadline")
        return value

    def _proof(self):
        proof = self._port.observe_owned_child()
        if type(proof) is StartupAborted:
            attempt = self._constructor_attempt
            if (proof.owner is not self._owner or not self._attempted or self._ready
                    or self._child_observed or attempt is None or not attempt.aborted):
                raise OwnershipLost("Startup abort is not confirmed.") from None
            self._startup_aborted = True
            return proof
        if self._startup_aborted:
            raise OwnershipLost("An aborted startup cannot resume.") from None
        if type(proof) is StartupPending:
            if (proof.owner is not self._owner or not self._attempted
                    or self._ready or self._child_observed):
                raise OwnershipLost("Startup handoff regressed or is unavailable.") from None
            return proof
        if (type(proof) is not OwnedProof or proof.owner is not self._owner
                or proof.state not in (ChildState.LIVE, ChildState.EXITED)
                or (proof.state is ChildState.LIVE and proof.exit_code is not None)
                or (proof.state is ChildState.EXITED and (type(proof.exit_code) is not int
                    or not -255 <= proof.exit_code <= 255))):
            raise OwnershipLost("Owned unreaped proof unavailable.") from None
        if self._exit is not None and (proof.state is not ChildState.EXITED or proof.exit_code != self._exit):
            raise OwnershipLost("Owned exit changed.") from None
        if proof.state is ChildState.EXITED:
            self._exit = proof.exit_code
        self._child_observed = True  # Never erased by cleanup retries.
        return proof

    def _read(self, stdout):
        if (self._stdout_eof if stdout else self._stderr_eof):
            return
        target = self._stdout if stdout else self._stderr
        cap = MAX_STDOUT if stdout else MAX_STDERR
        read = self._port.read_stdout if stdout else self._port.read_stderr
        # One extra byte detects overflow without retaining it.
        limit = min(IO_CHUNK, cap - len(target) + 1)
        data = read(limit)
        if data is None:
            return
        if type(data) is not bytes or len(data) > limit:
            raise ValueError("Invalid pipe chunk.")
        if not data:
            if stdout:
                self._stdout_eof = True
            else:
                self._stderr_eof = True
        elif len(data) > cap - len(target):
            self._revoke("output limit")
            # Discard overflow without retaining it; keep observing bounded EOF.
        else:
            target.extend(data)

    @staticmethod
    def _completion(value):
        if type(value) is not bool:
            raise ValueError("Invalid completion acknowledgement.")
        return value

    def advance(self):
        if (self._advancing or self._receipt is not None or self._cleanup_failed
                or self._ownership_lost):
            return
        self._advancing = True
        try:
            self._time()
            if self._decoder.revoked:
                self.stop()
            if not self._attempted:
                if self._stopped:
                    self._check_cleanup_time(self._time())
                    released = self._completion(self._port.release())
                    self._time()
                    if released:
                        self._receipt = CleanupReceipt(False)
                    return
                if self._request is None:
                    return
                self._attempted = True  # Reserve even when start reenters/throws.
                self._port.start()
            now = self._time()
            if self._stopped:
                self._check_cleanup_time(now)
            if not self._ready and not self._stopped:
                self._ready = self._completion(self._port.startup_ready())
            self._time()
            if not self._reaped:
                # Handoff validation precedes input dispatch, including when a
                # provider incorrectly reports readiness without owning a child.
                before_input = self._proof()
                self._time()
                if type(before_input) is StartupAborted:
                    self._revoke("startup aborted before constructor entry")
                    self._read(True)
                    self._read(False)
                    self._check_cleanup_time(self._time())
                    if self._constructor_attempt.settled:
                        released = self._completion(self._port.release())
                        self._time()
                        if released:
                            self._receipt = CleanupReceipt(False)
                    return
                if type(before_input) is StartupPending:
                    self._read(True)
                    self._read(False)
                    now = self._time()
                    if self._stopped:
                        self._check_cleanup_time(now)
                    return  # Retain startup; no input/child/release authority.
                if before_input.state is ChildState.EXITED:
                    if not self._input_closed or not self._input_eof_requested or self._offset != len(self._request):
                        self._revoke("worker exited before input EOF")
                    self._stopped = True
            if self._ready and not self._stopped and self._offset < len(self._request):
                data = self._request[self._offset:self._offset + IO_CHUNK]
                count = self._port.write_input(data)
                if type(count) is not int or not 0 <= count <= len(data):
                    raise ValueError("Invalid partial write.")
                self._offset += count
            self._time()
            if (not self._input_closed and (self._stopped or
                    (self._input_eof_requested and self._offset == len(self._request)))):
                self._input_closed = self._completion(self._port.close_input())
            self._read(True)
            self._read(False)
            self._time()
            if not self._reaped:
                proof = self._proof()
                if proof.state is ChildState.EXITED:
                    # Always clean the owned group before the only reap.
                    if not self._input_closed or not self._input_eof_requested or self._offset != len(self._request):
                        self._revoke("worker exited before input EOF")
                    self._stopped = True
                if self._stopped:
                    self._cleanup(proof)
            if self._reaped and self._input_closed and self._stdout_eof and self._stderr_eof:
                self._time()
                released = self._completion(self._port.release())
                self._time()  # A callback may cross the deadline or revoke.
                if released:
                    self._receipt = CleanupReceipt(True)
        except (OwnershipLost, ChildProcessError):
            self._ownership_lost = True
            self._revoke("ownership lost")
            self._fault()
        except Exception:
            # No exception text/source/identifier crosses the boundary.
            self._fault()
        finally:
            self._advancing = False

    def _check_cleanup_time(self, now):
        if self._stop_time is None:
            self._stop_time = now
        if now - self._stop_time >= CLEANUP_TIMEOUT:
            raise ValueError("Cleanup remains uncertain.")

    def _cleanup(self, proof):
        now = self._time()
        self._check_cleanup_time(now)
        if not self._term:
            proof = self._proof()
            self._time()
            self._term = self._completion(self._port.signal_owned_group(proof, final=False))
            return
        if not self._final:
            if proof.state is ChildState.LIVE and now - self._stop_time < STOP_GRACE:
                return
            proof = self._proof()
            self._time()
            self._final = self._completion(self._port.signal_owned_group(proof, final=True))
            return
        proof = self._proof()
        if proof.state is not ChildState.EXITED:
            return
        self._time()
        code = self._port.reap_owned_child(proof)
        if code is None:
            return
        if type(code) is not int or code != self._exit:
            raise OwnershipLost("Owned reap disagrees with exit.") from None
        self._reaped = True

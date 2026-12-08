# SPDX-License-Identifier: MPL-2.0
# Copyright 2026 Arpit Sinha
"""Fake-only child-operation delegate for the supervisor and exclusive guard.

This is NOT a FixedWorkerPort or a launcher. A composing port owns startup,
input/output, deadlines and independent release of ALL resources. Construct the
delegate only when that port has a fixed-launch capability to hand off; before
binding this delegate cannot confirm absence or release of a child. No default
kernel, process, identifier, path, command or supplied-source execution exists.
"""
from contextlib import contextmanager

from python_syntax_child_guard import ChildGuard, ChildReceipt, GuardProof, GuardRefused
from python_syntax_supervisor_core import ChildState, OwnedProof, OwnershipLost


class ChildOperationBridge:
    """One owned handoff and latest single-use proof mapping.

    Recovery is explicit: the owner calls retry_operation before retrying failed
    unreaped work, or retry_mark after a confirmed reap. A retry of bind transfers
    only the SAME already-owned fixed child; it must never launch/restart work. Resetting the supervisor
    alone cannot retry the guard. Child receipt means reap+original-handle mark,
    NEVER that pipes, outer control or supervisor resources have been released.
    """
    def __init__(self, capability, *, owner):
        if owner is None:
            raise GuardRefused("Use an opaque supervisor owner.")
        self._guard = ChildGuard(capability)
        self._owner = owner
        self._busy = self._bound = self._binding_attempted = False
        self._lost = self._failed = self._reaped = False
        self._exit = self._observed_exit = None
        self._sequence = 0
        self._supervisor_proof = self._guard_proof = None
        self._receipt = None

    @property
    def ownership_lost(self):
        return self._lost or self._guard.ownership_lost

    @property
    def operation_failed(self):
        return self._failed

    @property
    def confirmed_exit_code(self):
        """Monotonic reap fact, not a cleanup or syntax-validation result."""
        return self._exit if self._reaped else None

    @property
    def child_receipt(self):
        return None if self.ownership_lost else self._receipt

    @property
    def requires_mark_recovery(self):
        return self._reaped and self._receipt is None and not self.ownership_lost

    def _invalidate(self):
        self._supervisor_proof = self._guard_proof = None

    def _lose(self):
        self._lost = True
        self._invalidate()
        raise OwnershipLost("Guarded child handoff unavailable.") from None

    def _check_loss(self):
        if self.ownership_lost:
            self._lose()

    @contextmanager
    def _operation(self, *, recovery=False):
        if self._busy:
            raise GuardRefused("Guarded child operation is busy.")
        self._check_loss()
        if self._failed and not recovery:
            raise GuardRefused("Explicit guarded child recovery is required.")
        self._busy = True
        try:
            yield
            self._check_loss()
        except (OwnershipLost, ChildProcessError):
            self._lose()
        except Exception:
            # A GuardRefused can follow a callback which permanently lost the
            # guard. Check that BEFORE classifying it as retryable uncertainty.
            self._check_loss()
            self._failed = True
            self._invalidate()
            raise GuardRefused("Guarded child operation failed; ownership retained.") from None
        finally:
            self._busy = False

    def bind(self):
        self._check_loss()
        if self._binding_attempted:
            raise GuardRefused("Guarded handoff binding is one-use.")
        with self._operation():
            self._binding_attempted = True
            try:
                self._guard.bind()
            finally:
                self._check_loss()
                # Retention is not a fresh child proof. It only distinguishes a
                # busy pre-acquire bind from an adopted launch needing recovery.
                self._bound = self._guard.has_owned_binding

    def observe_owned_child(self):
        with self._operation():
            if not self._bound or self._reaped:
                raise GuardRefused("No guarded unreaped child.")
            proof = self._guard.observe()
            self._check_loss()
            if (type(proof) is not GuardProof or type(proof.sequence) is not int
                    or proof.sequence <= self._sequence
                    or proof.state not in (ChildState.LIVE, ChildState.EXITED)
                    or (proof.state is ChildState.LIVE and proof.exit_code is not None)
                    or (proof.state is ChildState.EXITED and (type(proof.exit_code) is not int
                        or not -255 <= proof.exit_code <= 255))):
                self._lose()
            if self._observed_exit is not None and (proof.state is not ChildState.EXITED
                                                    or proof.exit_code != self._observed_exit):
                self._lose()
            if proof.state is ChildState.EXITED:
                self._observed_exit = proof.exit_code
            self._sequence = proof.sequence
            self._guard_proof = proof
            mapped = OwnedProof(self._owner, proof.state, proof.exit_code)
            self._supervisor_proof = mapped
        return mapped

    def _consume(self, proof):
        if (self._reaped or type(proof) is not OwnedProof
                or proof is not self._supervisor_proof or proof.owner is not self._owner
                or self._guard_proof is None):
            self._lose()
        original = self._guard_proof
        self._invalidate()  # Consume BEFORE any injected kernel callbacks.
        return original

    def signal_owned_group(self, proof, *, final):
        with self._operation():
            if type(final) is not bool:
                self._lose()
            original = self._consume(proof)
            result = self._guard.signal_final(original) if final else self._guard.signal_term(original)
            self._check_loss()
            if type(result) is not bool:
                self._lose()
        return result

    def reap_owned_child(self, proof):
        with self._operation():
            original = self._consume(proof)
            try:
                self._guard.reap(original)
            except GuardRefused:
                self._check_loss()
                if not self._guard.reap_confirmed:
                    raise
                # The sole reap completed; only handle marking failed. Returning
                # would-block here would cause the core to query a reaped child.
            self._check_loss()
            if not self._guard.reap_confirmed:
                return None
            code = self._guard.confirmed_exit_code
            if (type(code) is not int or not -255 <= code <= 255
                    or self._observed_exit is None or code != self._observed_exit):
                self._lose()
            self._reaped, self._exit = True, code
            self._read_receipt()
        return code

    def _read_receipt(self):
        self._check_loss()
        receipt = self._guard.receipt
        if receipt is not None:
            if (type(receipt) is not ChildReceipt or type(receipt.exit_code) is not int
                    or receipt.exit_code != self._exit or receipt.native_verified is not False
                    or receipt.grants_execution is not False):
                self._lose()
            self._receipt = receipt

    def release_child(self):
        """Checks child marking only; caller must separately release pipes/etc."""
        with self._operation():
            if not self._bound or not self._reaped:
                raise GuardRefused("Child release is not confirmed.")
            self._read_receipt()
            if self._receipt is None:
                raise GuardRefused("Explicit original-handle marking recovery is required.")
        return True

    def retry_operation(self):
        """Explicit recovery before the owner resets supervisor cleanup flags."""
        if self._busy or self.ownership_lost or self._reaped or not self._failed:
            return False
        with self._operation(recovery=True):
            if self._guard.operation_failed and not self._guard.retry_operation():
                return False
            self._failed = False
            self._invalidate()
            if not self._bound and not self._guard.has_owned_binding:
                self._binding_attempted = False
        return True

    def retry_mark(self):
        """Explicit post-reap recovery: only retained-handle mark/readback."""
        self._check_loss()
        if not self._reaped:
            raise GuardRefused("No confirmed child reap to recover.")
        with self._operation(recovery=True):
            if self._receipt is not None:
                self._failed = False
                return True
            self._guard.retry_mark()
            self._check_loss()
            self._read_receipt()
            self._failed = self._receipt is None
        return self._receipt is not None

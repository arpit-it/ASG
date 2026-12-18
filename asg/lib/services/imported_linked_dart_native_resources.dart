// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

part of 'imported_linked_dart_diagnostics_host_native.dart';

bool _nativeTerminalStatus(int status) {
  final signal = status & 0x7f;
  return status >= 0 &&
      status <= 65535 &&
      (signal == 0 && status & 0xff == 0 ||
          signal > 0 && signal < 32 && status & 0xff00 == 0);
}

/// Exact-child native return decoding. The test constructor REQUIRES trusted
/// nonblocking callbacks; it provides no builtin PID adoption or signal grant.
/// Production construction must follow original private native PID publication.
@visibleForTesting
final class ImportedLinkedDartNativeChildOperations {
  factory ImportedLinkedDartNativeChildOperations.forTesting({
    required int childPid,
    required int Function(int, Pointer<Int32>, int) waitPid,
    required int Function(int, int) killPid,
    required int Function() readErrno,
  }) {
    if (childPid <= 1 || childPid > 0x7fffffff || childPid == pid) {
      throw const FormatException('Invalid original native child PID.');
    }
    return ImportedLinkedDartNativeChildOperations._(
      childPid,
      waitPid,
      killPid,
      readErrno,
    );
  }
  ImportedLinkedDartNativeChildOperations._(
    this._child,
    this._wait,
    this._kill,
    this._errno,
  );
  final int _child;
  final int Function(int, Pointer<Int32>, int) _wait;
  final int Function(int, int) _kill;
  final int Function() _errno;
  int? _terminal;
  bool _lost = false,
      _insideCallback = false,
      _polling = false,
      _signalling = false;
  final _attemptedSignals = <int>{};
  bool get authorizesExecution => false;
  bool get ownershipUnknown => _lost;
  int? get terminalStatus => _terminal;
  Never _unknown(String message) {
    _lost = true;
    throw StateError(message);
  }

  void _validate(int child) {
    if (_lost || child != _child) _unknown('Native child lifetime unknown.');
  }

  int? pollExit(int child) {
    _validate(child);
    if (_insideCallback || _polling) _unknown('Native wait callback reentry.');
    if (_terminal != null) return _terminal;
    _polling = true;
    Pointer<Int32>? slot;
    try {
      slot = _Stamp._allocate(4).cast<Int32>();
      if (slot.address == 0) _unknown('Native wait slot unavailable.');
      // EINTR is not a pending child observation. Retry only eight fixed
      // nonblocking calls within this outer settlement operation, never reset
      // the SpawnAttempt shared deadline or turn exhaustion into pending.
      for (var interrupted = 0; interrupted < 8; interrupted++) {
        slot.value = 0;
        int returned, error;
        _insideCallback = true;
        try {
          returned = _wait(_child, slot, 1); // WNOHANG only.
          error = returned == -1 ? _errno() : 0; // Capture immediately.
        } finally {
          _insideCallback = false;
        }
        _validate(child);
        if (returned == 0) return null; // Ignore untouched/stale status/errno.
        if (returned == _child) {
          final status = slot.value;
          if (!_nativeTerminalStatus(status)) {
            _unknown('Native wait status invalid.');
          }
          _terminal =
              status; // Terminal lifetime cannot be waited/signalled again.
          return status;
        }
        if (returned == -1 && error == 4) continue; // EINTR, fixed bound.
        _unknown('Native wait ownership unavailable.'); // Includes ECHILD.
      }
      _unknown('Native wait interruption bound exceeded.');
    } catch (_) {
      _lost = true;
      rethrow;
    } finally {
      _polling = false;
      if (slot != null && slot.address != 0) _Stamp._free(slot.cast());
    }
  }

  void signalChild(int child, int signal) {
    _validate(child);
    if (_insideCallback || _signalling) {
      _unknown('Native signal callback reentry.');
    }
    if (signal != 15 && signal != 9) {
      _unknown('Unsupported owned-child signal.');
    }
    if (_terminal != null) return;
    if (_attemptedSignals.contains(signal)) {
      _unknown('Native signal already attempted.');
    }
    _signalling = true;
    try {
      if (pollExit(child) != null) return; // ECHILD must refuse BEFORE kill.
      _attemptedSignals.add(signal); // Latch before callback/native mutation.
      int code, error;
      _insideCallback = true;
      try {
        code = _kill(
          _child,
          signal,
        ); // Always original POSITIVE PID, never group.
        error = code == -1 ? _errno() : 0;
      } finally {
        _insideCallback = false;
      }
      _validate(child);
      if (code == 0) return;
      // Child may exit between WNOHANG and kill. ESRCH alone is not exit proof.
      if (code == -1 && error == 3 && pollExit(child) != null) return;
      _unknown('Native signal ownership unavailable.');
    } catch (_) {
      _lost = true;
      rethrow;
    } finally {
      _signalling = false;
    }
  }
}

/// Single-use native-result publication seam. No executable/argv/FD list or
/// builtin spawn is exposed. Production must bind fixed private setup only;
/// required test callbacks cannot establish process or execution authority.
@visibleForTesting
final class ImportedLinkedDartSpawnPublication {
  factory ImportedLinkedDartSpawnPublication.forTesting({
    required ImportedLinkedDartDiagnosticsRequest request,
    required Object issuer,
    required void Function() checkOwner,
    required int Function(Pointer<Int32>) nativeSpawn,
    required int Function(int, Pointer<Int32>, int) waitPid,
    required int Function(int, int) killPid,
    required int Function() readErrno,
    void Function()? afterPublicationForTesting,
    Duration Function()? clockForTesting,
    Future<void> Function(Duration)? delayForTesting,
  }) => ImportedLinkedDartSpawnPublication._(
    OriginalDartStagingRequest.linked(request),
    issuer,
    checkOwner,
    nativeSpawn,
    waitPid,
    killPid,
    readErrno,
    afterPublicationForTesting,
    clockForTesting,
    delayForTesting,
  );

  ImportedLinkedDartSpawnPublication._(
    OriginalDartStagingRequest request,
    Object issuer,
    void Function() checkOwner,
    this._spawn,
    this._wait,
    this._kill,
    this._errno,
    this._afterPublication,
    Duration Function()? clock,
    Future<void> Function(Duration)? delay,
  ) {
    _attempt = ImportedLinkedDartSpawnAttempt._parentOriginal(
      request: request,
      issuer: issuer,
      checkOwner: checkOwner,
      pollExit: (child) => _ops!.pollExit(child),
      signalChild: (child, signal) => _ops!.signalChild(child, signal),
      clockForTesting: clock,
      delayForTesting: delay,
    );
  }
  final int Function(Pointer<Int32>) _spawn;
  final int Function(int, Pointer<Int32>, int) _wait;
  final int Function(int, int) _kill;
  final int Function() _errno;
  final void Function()? _afterPublication;
  late final ImportedLinkedDartSpawnAttempt _attempt;
  ImportedLinkedDartNativeChildOperations? _ops;
  bool _started = false, _inFlight = false, _publicationUnknown = false;
  int? _publishedPid, _returnCode;
  bool get authorizesExecution => false;
  bool get processSettled => !_inFlight && _attempt.processSettled;
  bool get ownershipUnknown =>
      _publicationUnknown ||
      _attempt.ownershipUnknown ||
      (_ops?.ownershipUnknown ?? false);

  /// Raw native observation only, never an adoptable PID/history grant.
  int? get publishedPidForTesting => _publishedPid;
  int? get returnCodeForTesting => _returnCode;
  void stop() => _attempt.stop();
  Future<void> settle() => _attempt.settle();

  void start({
    required ImportedLinkedDartDiagnosticsRequest request,
    required Object issuer,
  }) => _parentStart(
    request: OriginalDartStagingRequest.linked(request),
    issuer: issuer,
  );
  void _parentStart({
    required OriginalDartStagingRequest request,
    required Object issuer,
  }) {
    _attempt._parentCheckActive(request: request, issuer: issuer);
    if (_started) throw StateError('Native publication already attempted.');
    _started = true;
    final slot = _Stamp._allocate(4).cast<Int32>();
    if (slot.address == 0) throw StateError('Native PID slot unavailable.');
    slot.value = 0; // Never reuse old caller/history memory for native output.
    try {
      _attempt._parentBegin(
        request: request,
        issuer: issuer,
      ); // BEFORE native call.
      _inFlight = true;
      var returned = false;
      try {
        final code = _spawn(slot);
        returned = true;
        // Retain native observations BEFORE ANY owner/Stop/group/output hook.
        _returnCode = code;
        _publishedPid = slot.value;
        _attempt.observeResult(code: code, childPid: _publishedPid!);
        if (code != 0) throw StateError('Native spawn returned failure.');
        _ops = ImportedLinkedDartNativeChildOperations._(
          _publishedPid!,
          _wait,
          _kill,
          _errno,
        );
        _afterPublication?.call();
        _attempt._parentCheckActive(request: request, issuer: issuer);
      } catch (_) {
        if (!returned) _publicationUnknown = true;
        rethrow;
      } finally {
        // A throw after the kernel wrote PID but before returning code is NOT
        // publication authority. Preserve its label, keep settlement unknown.
        _publishedPid ??= slot.value;
        _inFlight = false;
      }
    } finally {
      _Stamp._free(slot.cast());
    }
  }
}

/// Internal native-child lifetime ledger, exposed for deterministic fault tests.
/// It never launches a process or confers descriptor/creator/execution authority.
/// Callbacks must be trusted nonblocking waitpid(WNOHANG)/positive-PID adapters;
/// no executable, signal target or operation callback comes from request JSON.
@visibleForTesting
final class ImportedLinkedDartSpawnAttempt {
  factory ImportedLinkedDartSpawnAttempt({
    required ImportedLinkedDartDiagnosticsRequest request,
    required Object issuer,
    required void Function() checkOwner,
    required int? Function(int) pollExit,
    required void Function(int, int) signalChild,
    int budgetMilliseconds = 30000,
    Duration Function()? clockForTesting,
    Future<void> Function(Duration)? delayForTesting,
  }) => ImportedLinkedDartSpawnAttempt._parentOriginal(
    request: OriginalDartStagingRequest.linked(request),
    issuer: issuer,
    checkOwner: checkOwner,
    pollExit: pollExit,
    signalChild: signalChild,
    budgetMilliseconds: budgetMilliseconds,
    clockForTesting: clockForTesting,
    delayForTesting: delayForTesting,
  );
  factory ImportedLinkedDartSpawnAttempt._parentOriginal({
    required OriginalDartStagingRequest request,
    required Object issuer,
    required void Function() checkOwner,
    required int? Function(int) pollExit,
    required void Function(int, int) signalChild,
    int budgetMilliseconds = 30000,
    Duration Function()? clockForTesting,
    Future<void> Function(Duration)? delayForTesting,
  }) {
    if (budgetMilliseconds < 1 || budgetMilliseconds > 30000) {
      throw const FormatException('Invalid native spawn budget.');
    }
    return ImportedLinkedDartSpawnAttempt._(
      request.digest,
      issuer,
      checkOwner,
      pollExit,
      signalChild,
      Duration(milliseconds: budgetMilliseconds),
      clockForTesting,
      delayForTesting ?? Future<void>.delayed,
    );
  }
  ImportedLinkedDartSpawnAttempt._(
    this._digest,
    this._issuer,
    this._checkOwner,
    this._pollExit,
    this._signalChild,
    this._budget,
    this._clockForTesting,
    this._delay,
  ) {
    _watch.start();
    _startedAt = _now;
  }
  final String _digest;
  final Object _issuer;
  final void Function() _checkOwner;
  final int? Function(int) _pollExit;
  final void Function(int, int) _signalChild;
  final Duration _budget;
  final Duration Function()? _clockForTesting;
  final Future<void> Function(Duration) _delay;
  final _watch = Stopwatch();
  late final Duration _startedAt;
  Duration get _now => _clockForTesting?.call() ?? _watch.elapsed;
  bool _begun = false, _observed = false, _noChild = false;
  bool _stopped = false, _unknown = false, _exited = false;
  int? _pid, _status;
  bool _groupVerified = false, _checkingAdmission = false;
  Future<void>? _settlement;
  bool get authorizesExecution => false;
  bool get processSettled => !_unknown && (_noChild || _exited);
  bool get ownershipUnknown => _unknown;
  bool get groupVerified => _groupVerified;
  int? get exitStatus => _status;
  void stop() => _stopped = true;

  void checkActive({
    required ImportedLinkedDartDiagnosticsRequest request,
    required Object issuer,
  }) => _parentCheckActive(
    request: OriginalDartStagingRequest.linked(request),
    issuer: issuer,
  );
  void _parentCheckActive({
    required OriginalDartStagingRequest request,
    required Object issuer,
  }) {
    void validate() {
      void requireCurrent() {
        if (_settlement != null ||
            _stopped ||
            _unknown ||
            request.digest != _digest ||
            !identical(issuer, _issuer)) {
          throw StateError('Native spawn admission inactive.');
        }
      }

      requireCurrent(); // Inactive attempts do not call an external clock.
      final elapsed = _now - _startedAt;
      requireCurrent(); // Stop/retirement in that callback must precede dispatch.
      if (elapsed >= _budget) {
        throw StateError('Native spawn admission inactive.');
      }
    }

    validate();
    if (_checkingAdmission) {
      throw StateError('Native admission callback reentry.');
    }
    _checkingAdmission = true;
    try {
      _checkOwner();
    } finally {
      _checkingAdmission = false;
    }
    validate();
  }

  /// Must happen before entering the native spawn call, not after PID return.
  void begin({
    required ImportedLinkedDartDiagnosticsRequest request,
    required Object issuer,
  }) => _parentBegin(
    request: OriginalDartStagingRequest.linked(request),
    issuer: issuer,
  );
  void _parentBegin({
    required OriginalDartStagingRequest request,
    required Object issuer,
  }) {
    _parentCheckActive(request: request, issuer: issuer);
    if (_begun) throw StateError('Native spawn already attempted.');
    _begun = true;
  }

  /// Register native PID publication before any later Stop/owner/group check.
  /// A missing native return keeps ownership unknown; it is never a retry grant.
  void observeResult({required int code, required int childPid}) {
    if (!_begun || _observed || _settlement != null) {
      throw StateError('Native spawn result unavailable.');
    }
    _observed = true;
    if (code == 0 &&
        childPid > 1 &&
        childPid <= 0x7fffffff &&
        childPid != pid) {
      _pid = childPid;
    } else if (code > 0 && code <= 0x7fffffff && childPid == 0) {
      _noChild = true;
    } else {
      _unknown = true;
      throw StateError('Native PID publication unknown.');
    }
  }

  void observeGroup({required int childPid, required int observedGroup}) {
    if (_pid == null ||
        childPid != _pid ||
        observedGroup != _pid ||
        _unknown ||
        _exited ||
        _settlement != null) {
      throw StateError('Native child group unconfirmed.');
    }
    _groupVerified = true;
  }

  /// Only the original positive child PID is signalled in this prerequisite.
  /// Group proof is recorded, not descendant-exit or group-cleanup evidence.
  Future<void> settle() {
    final prior = _settlement;
    if (prior != null) return prior;
    final completion = Completer<void>();
    _settlement =
        completion.future; // Latch before any native callback/reentry.
    unawaited(
      Future<void>.sync(_drain).then<void>(
        (_) => completion.complete(),
        onError: (Object error, StackTrace stack) =>
            completion.completeError(error, stack),
      ),
    );
    return completion.future;
  }

  Future<void> _drain() async {
    if (!_begun) {
      _noChild = true;
      return;
    }
    if (_unknown || !_observed || (!_noChild && _pid == null)) {
      _unknown = true;
      throw StateError('Native child ownership unknown.');
    }
    if (_noChild) return;
    final child = _pid!;
    final deadline = _now + const Duration(milliseconds: 2500);
    bool poll() {
      final status = _pollExit(child);
      if (status == null) return false;
      if (!_nativeTerminalStatus(status)) {
        throw StateError('Native wait status invalid.');
      }
      _status = status;
      _exited = true;
      return true;
    }

    Future<bool> until(Duration limit) async {
      while (_now < limit) {
        if (poll()) return true;
        final remaining = limit - _now;
        if (remaining <= Duration.zero) break;
        final pause = remaining < const Duration(milliseconds: 10)
            ? remaining
            : const Duration(milliseconds: 10);
        await _delay(pause).timeout(remaining);
      }
      return poll();
    }

    try {
      // ECHILD/unknown wait ownership must fail BEFORE sending any signal.
      if (poll()) return;
      _signalChild(child, 15);
      if (await until(deadline - const Duration(milliseconds: 2000))) return;
      if (poll()) return;
      _signalChild(child, 9);
      if (await until(deadline)) return;
      throw StateError('Native child exit unconfirmed.');
    } catch (_) {
      _unknown = true;
      rethrow;
    }
  }
}

/// Owned anonymous pipes only; no process, descriptor transfer or read consent.
/// Test hooks are trusted native fault seams and are never request fields.
@visibleForTesting
final class ImportedLinkedDartOwnedPipes {
  factory ImportedLinkedDartOwnedPipes({
    required ImportedLinkedDartDiagnosticsRequest request,
    required Object issuer,
    required void Function() checkOwner,
    int Function(Pointer<Int32>)? pipeForTesting,
    void Function(String, List<int>)? afterPipeForTesting,
    void Function(String)? beforeWitnessForTesting,
    void Function(String, int)? afterCloseForTesting,
  }) => ImportedLinkedDartOwnedPipes._parentOriginal(
    request: OriginalDartStagingRequest.linked(request),
    issuer: issuer,
    checkOwner: checkOwner,
    pipeForTesting: pipeForTesting,
    afterPipeForTesting: afterPipeForTesting,
    beforeWitnessForTesting: beforeWitnessForTesting,
    afterCloseForTesting: afterCloseForTesting,
  );
  factory ImportedLinkedDartOwnedPipes._parentOriginal({
    required OriginalDartStagingRequest request,
    required Object issuer,
    required void Function() checkOwner,
    int Function(Pointer<Int32>)? pipeForTesting,
    void Function(String, List<int>)? afterPipeForTesting,
    void Function(String)? beforeWitnessForTesting,
    void Function(String, int)? afterCloseForTesting,
  }) => ImportedLinkedDartOwnedPipes._(
    request.digest,
    issuer,
    checkOwner,
    pipeForTesting,
    afterPipeForTesting,
    beforeWitnessForTesting,
    afterCloseForTesting,
  );
  ImportedLinkedDartOwnedPipes._(
    this._digest,
    this._issuer,
    this._checkOwner,
    this._pipe,
    this._afterPipe,
    this._beforeWitness,
    this._afterClose,
  );
  final String _digest;
  final Object _issuer;
  final void Function() _checkOwner;
  final int Function(Pointer<Int32>)? _pipe;
  final void Function(String, List<int>)? _afterPipe;
  final void Function(String)? _beforeWitness;
  final void Function(String, int)? _afterClose;
  final _endpoints = <_NativePipeEndpoint>[];
  bool _started = false, _prepared = false, _stopped = false, _closed = false;
  bool _retiring = false,
      _checking = false,
      _creationUnknown = false,
      _cleanupUnknown = false;
  bool _pipeInFlight = false;
  bool get authorizesExecution => false;
  bool get prepared => _prepared && !_stopped && !_retiring && !_closed;
  bool get cleanupConfirmed =>
      _closed &&
      !_pipeInFlight &&
      !_creationUnknown &&
      !_cleanupUnknown &&
      _endpoints.every((endpoint) => endpoint.closed);
  List<int> get endpointsForTesting =>
      List.unmodifiable(_endpoints.map((e) => e.fd));
  void stop() {
    _stopped = true;
    _prepared = false;
  }

  void _physical() {
    if (_retiring || _closed) throw StateError('Pipe lifetime retired.');
  }

  void _validate(OriginalDartStagingRequest request, Object issuer) {
    _physical();
    if (_stopped || request.digest != _digest || !identical(issuer, _issuer)) {
      throw StateError('Pipe admission inactive.');
    }
  }

  void _check(OriginalDartStagingRequest request, Object issuer) {
    _validate(request, issuer);
    if (_checking) {
      stop(); // Swallowed callback reentry must revoke the outer operation.
      throw StateError('Pipe owner callback reentry.');
    }
    _checking = true;
    try {
      _checkOwner();
    } finally {
      _checking = false;
    }
    _validate(request, issuer);
  }

  void prepare({
    required ImportedLinkedDartDiagnosticsRequest request,
    required Object issuer,
  }) => _parentPrepare(
    request: OriginalDartStagingRequest.linked(request),
    issuer: issuer,
  );
  void _parentPrepare({
    required OriginalDartStagingRequest request,
    required Object issuer,
  }) {
    if (!_Stamp.supported) throw StateError('Native pipe ABI unavailable.');
    if (_started) {
      stop();
      throw StateError('Pipes already attempted.');
    }
    _started =
        true; // Reserve before the first owner callback or native action.
    _check(request, issuer);
    try {
      for (final name in ['input', 'output', 'error']) {
        _check(request, issuer);
        final buffer = _Stamp._allocate(8).cast<Int32>();
        if (buffer.address == 0) {
          throw StateError('Pipe result allocation failed.');
        }
        buffer[0] = buffer[1] = -1;
        var returned = false, code = -1;
        final pair = <_NativePipeEndpoint>[];
        try {
          _pipeInFlight = true;
          try {
            code = (_pipe ?? _PipeNative.create)(buffer);
            returned = true;
          } finally {
            // Retain BOTH reported integers before any metadata, callback or
            // validation. A missing native return cannot be retried/adopted.
            for (var i = 0; i < 2; i++) {
              if (buffer[i] >= 0) {
                final child = name == 'input' ? i == 0 : i == 1;
                final endpoint = _NativePipeEndpoint(
                  buffer[i],
                  '$name-${i == 0 ? 'read' : 'write'}',
                  i,
                  child,
                );
                _endpoints.add(endpoint);
                pair.add(endpoint);
              }
            }
            if (!returned || _retiring || _closed) _creationUnknown = true;
            _pipeInFlight = false;
          }
        } finally {
          _Stamp._free(buffer.cast());
        }
        if (code != 0 || pair.length != 2) {
          if (pair.isNotEmpty || code == 0) _creationUnknown = true;
          throw StateError('Native pipe creation unconfirmed.');
        }
        final numbers = <int>{};
        for (final endpoint in _endpoints) {
          if (endpoint.fd < 3 ||
              endpoint.fd > 0x7fffffff ||
              const {90, 91}.contains(endpoint.fd) ||
              !numbers.add(endpoint.fd)) {
            _creationUnknown = true;
            throw StateError('Native pipe descriptor collision.');
          }
        }
        _afterPipe?.call(name, List.unmodifiable(pair.map((e) => e.fd)));
        Object? failure;
        for (final endpoint in pair) {
          try {
            _beforeWitness?.call(endpoint.role);
            _physical(); // Stop still permits original metadata for safe drain.
            endpoint.capture();
          } catch (error) {
            failure ??= error;
          }
        }
        if (failure != null) throw failure;
        _check(request, issuer);
        for (final endpoint in pair) {
          // No callbacks between lifetime verification and flag mutation.
          _check(request, issuer);
          endpoint.verify();
          if (_PipeNative.set(endpoint.fd, 2, 1) != 0) {
            throw StateError('Pipe CLOEXEC failed.');
          }
          endpoint.verify();
          final status = _SpawnNative.statusFlags(endpoint.fd, 3);
          if (status < 0 ||
              _PipeNative.set(
                    endpoint.fd,
                    4,
                    endpoint.child ? status & ~4 : status | 4,
                  ) !=
                  0) {
            throw StateError('Pipe direction flags failed.');
          }
          endpoint.verify(configured: true);
        }
      }
      _check(request, issuer);
      for (final endpoint in _endpoints) {
        endpoint.verify(configured: true);
      }
      _validate(request, issuer);
      _prepared = true;
    } catch (_) {
      _prepared = false;
      rethrow;
    }
  }

  /// Original output handles only. Stop cannot block draining known endpoints;
  /// unknown creation/first identity/close outcomes remain terminal and retained.
  void close() {
    if (cleanupConfirmed) return;
    _retiring = true;
    _prepared = false;
    if (_pipeInFlight) _creationUnknown = true;
    Object? failure;
    for (final endpoint in _endpoints.reversed) {
      try {
        endpoint.close(_afterClose);
      } catch (error) {
        failure ??= error;
        _cleanupUnknown = true;
      }
    }
    if (failure != null) throw failure;
    if (_creationUnknown || _cleanupUnknown) {
      throw StateError('Native pipe ownership unknown.');
    }
    _closed = true;
  }
}

final class _NativePipeEndpoint {
  _JointOutputInputSeal? _jointOutputInput;
  _NativePipeEndpoint(this.fd, this.role, this.access, this.child);
  final int fd, access;
  final String role;
  final bool child;
  _Stamp? original;
  bool closeAttempted = false, closed = false;
  void capture() {
    if (original != null || closeAttempted || closed) {
      throw StateError('Pipe witness unavailable.');
    }
    final stamp = _Stamp.tryDescriptor(fd),
        status = _SpawnNative.statusFlags(fd, 3);
    if (stamp == null ||
        stamp.mode & 0xf000 != 0x1000 ||
        status < 0 ||
        status & 3 != access ||
        _TransportNative.flags(fd) < 0) {
      throw StateError('Native pipe first identity unknown.');
    }
    original = stamp;
  }

  void verify({bool configured = false}) {
    final expected = original;
    if (expected == null || closeAttempted || closed) {
      throw StateError('Pipe lifetime unknown.');
    }
    final current = _Stamp.tryDescriptor(fd),
        status = _SpawnNative.statusFlags(fd, 3),
        flags = _TransportNative.flags(fd);
    if (current == null ||
        !expected.sameIdentity(current) ||
        current.mode != expected.mode ||
        status < 0 ||
        status & 3 != access ||
        flags < 0 ||
        configured &&
            (flags & 1 == 0 ||
                (status & 4 != 0) != (_jointOutputInput != null || !child))) {
      throw StateError('Native pipe identity or flags changed.');
    }
  }

  void close(void Function(String, int)? after) {
    if (closed) return;
    verify();
    closeAttempted = true;
    final code = _TransportNative.close(fd);
    after?.call(role, fd);
    if (_Stamp.tryDescriptor(fd) == null) closed = true;
    if (code != 0 || !closed) {
      throw StateError('Native pipe close unconfirmed.');
    }
  }
}

abstract final class _PipeNative {
  static final _lib = DynamicLibrary.process();
  static final create = _lib
      .lookupFunction<
        Int32 Function(Pointer<Int32>),
        int Function(Pointer<Int32>)
      >('pipe');
  static final set = _lib
      .lookupFunction<
        Int32 Function(Int32, Int32, VarArgs<(Int32,)>),
        int Function(int, int, int)
      >('fcntl');
}

/// Fixed borrowed descriptor roles for native action construction, not a creator
/// grant. The test capture seam cannot be used to authorize a native launch.
@visibleForTesting
final class ImportedLinkedDartSpawnDescriptorPlan {
  ImportedLinkedDartSpawnDescriptorPlan._(
    this._digest,
    this._issuer,
    this._checkOriginalLifetimes,
    this._sources, [
    this._staging = false,
  ]);

  /// Tests supply their own still-owned fixtures. Production must instead use
  /// ORIGINAL creator witnesses and private lifetime latches, never recapture
  /// arbitrary integers/JSON labels through this test seam.
  factory ImportedLinkedDartSpawnDescriptorPlan.captureForTesting({
    required ImportedLinkedDartDiagnosticsRequest request,
    required Object issuer,
    required void Function() checkOriginalLifetimes,
    required int workspace,
    required int transport,
    required int input,
    required int output,
    required int error,
    int? staging,
  }) {
    if (!_Stamp.supported) throw StateError('Native role ABI unavailable.');
    final sources = [
      _NativeSpawnSource(workspace, 91, true, 0),
      _NativeSpawnSource(transport, 90, true, 0),
      if (staging != null) _NativeSpawnSource(staging, 92, true, 0),
      _NativeSpawnSource(input, 0, false, 0),
      _NativeSpawnSource(output, 1, false, 1),
      _NativeSpawnSource(error, 2, false, 1),
    ];
    final plan = ImportedLinkedDartSpawnDescriptorPlan._(
      request.digest,
      issuer,
      checkOriginalLifetimes,
      List.unmodifiable(sources),
      staging != null,
    );
    checkOriginalLifetimes();
    final numbers = <int>{};
    for (final source in sources) {
      if (source.fd < 3 ||
          source.fd > 0x7fffffff ||
          plan.childTargets.contains(source.fd) ||
          !numbers.add(source.fd)) {
        throw StateError('Native descriptor role collision.');
      }
    }

    // Borrowed roles are registered before their first fstat. No source is
    // opened, duplicated, adopted or closed by the plan.
    for (final source in sources) {
      source.original = _Stamp.tryDescriptor(source.fd);
    }
    plan._verify();
    return plan;
  }
  final String _digest;
  final Object _issuer;
  final void Function() _checkOriginalLifetimes;
  final List<_NativeSpawnSource> _sources;
  bool get authorizesExecution => false;
  final bool _staging;
  _JointOutputInputSeal? _jointOutputSeal;
  Set<int> get childTargets =>
      _staging ? const {0, 1, 2, 90, 91, 92} : const {0, 1, 2, 90, 91};
  void _verify() {
    _checkOriginalLifetimes();
    final targets = _sources.map((source) => source.target).toSet();
    if (_sources.length != childTargets.length ||
        targets.length != _sources.length ||
        !targets.containsAll(childTargets)) {
      throw StateError('Native descriptor target scope changed.');
    }
    final numbers = <int>{}, identities = <(int, int)>{};
    for (final source in _sources) {
      final expected = source.original;
      if (source.fd < 3 ||
          source.fd > 0x7fffffff ||
          childTargets.contains(source.fd) ||
          !numbers.add(source.fd) ||
          expected == null ||
          !identities.add((expected.device, expected.inode))) {
        throw StateError('Native descriptor role collision.');
      }
      final current = _Stamp.tryDescriptor(source.fd);
      final descriptorFlags = _TransportNative.flags(source.fd);
      final statusFlags = _SpawnNative.statusFlags(source.fd, 3);
      if (current == null ||
          !expected.sameFile(current) ||
          descriptorFlags < 0 ||
          descriptorFlags & 1 == 0 ||
          statusFlags < 0 ||
          statusFlags & 3 != source.access ||
          statusFlags & 4 != 0 &&
              !(_jointOutputSeal?._ownsSource(source) ?? false) ||
          current.mode & 0xf000 != (source.directory ? 0x4000 : 0x1000) ||
          source.directory && current.mode & 0x3f != 0) {
        throw StateError('Native descriptor role changed.');
      }
    }
    // No callbacks after these metadata fences: a reentrant lifetime callback
    // must not close/reuse a source immediately before native action mutation.
  }
}

final class _NativeSpawnSource {
  _NativeSpawnSource(this.fd, this.target, this.directory, this.access);
  final int fd, target, access;
  final bool directory;
  _Stamp? original;
}

/// Native opaque spawn setup only. No descriptors, process or executable are
/// admitted here. Test faults emulate nonzero native returns, never success.
@visibleForTesting
final class ImportedLinkedDartSpawnSetup {
  _JointOutputInputSeal? _jointOutputSeal;
  factory ImportedLinkedDartSpawnSetup({
    required ImportedLinkedDartDiagnosticsRequest request,
    required Object issuer,
    required void Function() checkOwner,
    int? Function(String)? failureForTesting,
    void Function(String)? beforeOperationForTesting,
  }) => ImportedLinkedDartSpawnSetup._parentOriginal(
    request: OriginalDartStagingRequest.linked(request),
    issuer: issuer,
    checkOwner: checkOwner,
    failureForTesting: failureForTesting,
    beforeOperationForTesting: beforeOperationForTesting,
  );
  factory ImportedLinkedDartSpawnSetup._parentOriginal({
    required OriginalDartStagingRequest request,
    required Object issuer,
    required void Function() checkOwner,
    int? Function(String)? failureForTesting,
    void Function(String)? beforeOperationForTesting,
  }) => ImportedLinkedDartSpawnSetup._(
    request.digest,
    issuer,
    checkOwner,
    failureForTesting,
    beforeOperationForTesting,
  );
  ImportedLinkedDartSpawnSetup._(
    this._digest,
    this._issuer,
    this._checkOwner,
    this._failure,
    this._before,
  );
  final String _digest;
  final Object _issuer;
  final void Function() _checkOwner;
  final int? Function(String)? _failure;
  final void Function(String)? _before;
  final _handles = <_NativeSpawnOpaque>[];
  _NativeSpawnOpaque? _actions, _attrs;
  bool _roleAttempted = false, _rolesInstalled = false;
  int _actionMutations = 0;

  /// Confirmed native action mutations only, not launch or cleanup evidence.
  int get actionMutationCount => _actionMutations;
  bool get descriptorsInstalled => _rolesInstalled && prepared;
  bool _started = false, _stopped = false, _prepared = false, _closed = false;

  bool _retirementAttempted = false, _checkingOwner = false;

  /// Physical configuration fact only; fresh owner admission is still required.
  bool get prepared =>
      _prepared && !_stopped && !_closed && !_retirementAttempted;
  bool get cleanupConfirmed => _closed;
  bool get authorizesExecution => false;
  void stop() {
    _stopped = true;
    _prepared = false;
  }

  void _validateState(OriginalDartStagingRequest request, Object issuer) {
    if (_stopped ||
        _closed ||
        _retirementAttempted ||
        request.digest != _digest ||
        !identical(issuer, _issuer)) {
      throw StateError('Native spawn setup inactive.');
    }
  }

  void _check(OriginalDartStagingRequest request, Object issuer) {
    _validateState(request, issuer);
    if (_checkingOwner) {
      stop(); // Swallowed reentry cannot revive the outer native setup.
      throw StateError('Native owner callback reentry.');
    }
    _checkingOwner = true;
    try {
      _checkOwner();
    } finally {
      _checkingOwner = false;
    }
    _validateState(request, issuer);
  }

  int _call(String name, int Function() native) {
    final failure = _failure?.call(name);
    if (failure == null) return native();
    if (failure <= 0 || failure > 0x7fffffff) {
      throw const FormatException(
        'Native test failure must be a positive error.',
      );
    }
    return failure;
  }

  void prepare({
    required ImportedLinkedDartDiagnosticsRequest request,
    required Object issuer,
  }) => _parentPrepare(
    request: OriginalDartStagingRequest.linked(request),
    issuer: issuer,
  );
  void _parentPrepare({
    required OriginalDartStagingRequest request,
    required Object issuer,
  }) {
    if (!_Stamp.supported) throw StateError('Native spawn ABI unavailable.');
    if (_started) {
      stop();
      throw StateError('Native spawn setup already attempted.');
    }
    _started = true; // Reserve before the first owner/operation callback.
    _check(request, issuer);
    void before(String operation) {
      _before?.call(operation);
      _check(request, issuer);
    }

    _NativeSpawnOpaque initialize(
      String name,
      int Function(Pointer<Pointer<Void>>) init,
      int Function(Pointer<Pointer<Void>>) destroy,
    ) {
      before(name);
      final slot = _Stamp._allocate(sizeOf<Pointer<Void>>())
          .cast<Pointer<Void>>();
      if (slot.address == 0) {
        throw StateError('Native spawn slot allocation failed.');
      }
      slot.value = nullptr;
      final handle = _NativeSpawnOpaque(slot, name, destroy);
      _handles.add(
        handle,
      ); // Retain slot before entering fallible initialization.
      handle.initializationAttempted = true;
      if (_call(name, () {
            _check(request, issuer); // Recheck AFTER trusted failure callback.
            if (handle.closed ||
                handle.destructionAttempted ||
                handle.slot == nullptr) {
              throw StateError('Native initialization slot retired.');
            }
            return init(slot);
          }) !=
          0) {
        throw StateError('Native spawn initialization failed.');
      }
      handle.initialized = true;
      _check(request, issuer);
      return handle;
    }

    try {
      _actions = initialize(
        'actions-init',
        _SpawnNative.actionsInit,
        _SpawnNative.actionsDestroy,
      );
      final attrs = initialize(
        'attrs-init',
        _SpawnNative.attrsInit,
        _SpawnNative.attrsDestroy,
      );
      _attrs = attrs;
      before('attrs-flags');
      if (_call('attrs-flags', () {
            _check(request, issuer);
            attrs.verifyLive();
            return _SpawnNative.flags(attrs.slot, 0x4000 | 0x0002);
          }) !=
          0) {
        throw StateError('Native close-default/group setup failed.');
      }
      before('attrs-group');
      if (_call('attrs-group', () {
            _check(request, issuer);
            attrs.verifyLive();
            return _SpawnNative.group(attrs.slot, 0);
          }) !=
          0) {
        throw StateError('Native group setup failed.');
      }
      _check(request, issuer);
      _prepared = true;
    } catch (_) {
      _prepared = false;
      rethrow;
    }
  }

  /// Fixed action mutation only: source handles remain borrowed and no process
  /// is launched. A failed partial action list is never reusable for execution.
  void installDescriptors({
    required ImportedLinkedDartDiagnosticsRequest request,
    required Object issuer,
    required ImportedLinkedDartSpawnDescriptorPlan plan,
  }) => _parentInstallDescriptors(
    request: OriginalDartStagingRequest.linked(request),
    issuer: issuer,
    plan: plan,
  );
  void _parentInstallDescriptors({
    required OriginalDartStagingRequest request,
    required Object issuer,
    required ImportedLinkedDartSpawnDescriptorPlan plan,
  }) {
    _check(request, issuer);
    if (!prepared ||
        _roleAttempted ||
        plan._digest != _digest ||
        !identical(plan._issuer, _issuer)) {
      throw StateError('Native descriptor plan inactive.');
    }
    _roleAttempted = true; // Single-use before callbacks/native mutation.
    _prepared = false;
    final actions = _actions!;
    void operation(String name, int Function() native) {
      _before?.call(name);
      _check(request, issuer);
      plan._verify();
      if (_call(name, () {
            _check(request, issuer);
            plan._verify();
            _validateState(request, issuer);
            actions.verifyLive();
            return native();
          }) !=
          0) {
        throw StateError('Native descriptor action failed.');
      }
      _actionMutations++;
      _check(request, issuer);
      plan._verify();
      _validateState(request, issuer);
      actions.verifyLive();
    }

    try {
      plan._verify();
      // All duplications precede source closes. Sources cannot equal ANY target.
      for (final source in plan._sources) {
        operation(
          'dup-${source.target}',
          () => _SpawnNative.dupAction(actions.slot, source.fd, source.target),
        );
      }
      for (final source in plan._sources) {
        operation(
          'close-${source.target}',
          () => _SpawnNative.closeAction(actions.slot, source.fd),
        );
      }
      _check(request, issuer);
      plan._verify();
      _validateState(request, issuer);
      actions.verifyLive();
      _rolesInstalled = _prepared = true;
    } catch (_) {
      _rolesInstalled = _prepared = false;
      rethrow;
    }
  }

  /// Independent of current owner/Stop checks; drain every positively initialized
  /// handle once. Unknown init/destroy outcomes retain their slots, never retry.
  void close() {
    if (_closed) return;
    _retirementAttempted = true;
    _prepared = false;
    Object? failure;
    for (final handle in _handles.reversed) {
      try {
        handle.close(_call);
      } catch (error) {
        failure ??= error;
      }
    }
    if (failure != null) throw failure;
    _closed = true;
  }
}

/// Fresh observer pipes and opaque setup only. No descriptor installation,
/// executable, child, catalog result or SDK authority is supplied by this owner.
/// Its caller must join any future child BEFORE closing these resources.
@visibleForTesting
final class ImportedLinkedDartObserverResources {
  ImportedLinkedDartObserverResources.forTesting({
    required ImportedLinkedDartDiagnosticsRequest request,
    required Object issuer,
    required void Function() checkOwner,
    void Function(String, List<int>)? afterPipeForTesting,
    void Function(String)? beforeSetupOperationForTesting,
  }) : this._(
         request,
         issuer,
         checkOwner,
         afterPipeForTesting,
         beforeSetupOperationForTesting,
       );

  ImportedLinkedDartObserverResources._(
    this._request,
    this._issuer,
    this._checkOwner,
    this._afterPipe,
    this._beforeSetup,
  );
  final ImportedLinkedDartDiagnosticsRequest _request;
  final Object _issuer;
  final void Function() _checkOwner;
  final void Function(String, List<int>)? _afterPipe;
  final void Function(String)? _beforeSetup;
  ImportedLinkedDartOwnedPipes? _pipes;
  ImportedLinkedDartSpawnSetup? _setup;
  ImportedLinkedDartSpawnDescriptorPlan? _plan;
  bool _roleAttempted = false, _contextAttempted = false;
  ImportedLinkedDartCatalogObserverLaunch? _context;
  _NativeObserverStartup? _startup;
  _NativeFixedObserverProbe? _observer;
  bool _observerAttempted = false;
  bool get descriptorsInstalled =>
      prepared && _setup?.descriptorsInstalled == true;
  int get actionMutationCount => _setup?.actionMutationCount ?? 0;
  bool _started = false,
      _stopped = false,
      _ready = false,
      _checking = false,
      _closeAttempted = false,
      _closed = false;
  bool get prepared => _ready && !_stopped && !_closeAttempted;
  bool get cleanupConfirmed =>
      _closed &&
      (_pipes?.cleanupConfirmed ?? true) &&
      (_setup?.cleanupConfirmed ?? true);
  bool get authorizesExecution => false;
  List<int> get endpointsForTesting => _pipes?.endpointsForTesting ?? const [];
  void stop() {
    _stopped = true;
    _ready = false;
    _observer?.stop();
    _setup?.stop();
    _pipes?.stop();
  }

  void _active() {
    if (_stopped || _closeAttempted) {
      throw StateError('Observer resources inactive.');
    }
  }

  void _check() {
    _active();
    if (_checking) {
      stop();
      throw StateError('Observer resource owner reentry.');
    }
    _checking = true;
    try {
      _checkOwner();
    } finally {
      _checking = false;
    }
    _active();
  }

  void _verifyPipes() {
    final pipes = _pipes;
    if (pipes == null || !pipes.prepared) {
      throw StateError('Observer pipes unavailable.');
    }
    for (final endpoint in pipes._endpoints) {
      endpoint.verify(configured: true);
    }
  }

  void prepare() {
    if (_started) {
      stop();
      throw StateError('Observer resources already attempted.');
    }
    _started = true; // Before callbacks or publishing either resource ledger.
    try {
      _check();
      final pipes = ImportedLinkedDartOwnedPipes(
        request: _request,
        issuer: _issuer,
        checkOwner: _check,
        afterPipeForTesting: _afterPipe,
      );
      _pipes = pipes; // Before native pipe creation or first identity callback.
      pipes.prepare(request: _request, issuer: _issuer);
      _check();
      _verifyPipes();
      final setup = ImportedLinkedDartSpawnSetup(
        request: _request,
        issuer: _issuer,
        checkOwner: _check,
        beforeOperationForTesting: _beforeSetup,
      );
      _setup = setup; // Before opaque native init/partial failure.
      setup.prepare(request: _request, issuer: _issuer);
      _check();
      _verifyPipes();
      if (!setup.prepared) throw StateError('Observer setup unavailable.');
      _ready = true;
    } catch (_) {
      stop();
      rethrow;
    }
  }

  void verify() {
    if (!prepared) throw StateError('Observer resources unprepared.');
    try {
      _check();
      _verifyPipes();
      if (_setup?.prepared != true) throw StateError('Observer setup revoked.');
      if (_plan != null) {
        if (!descriptorsInstalled) {
          throw StateError('Observer descriptors revoked.');
        }
        _verifyCurrentPlan();
      }
    } catch (_) {
      stop();
      rethrow;
    }
  }

  void _verifyCurrentPlan() {
    final plan = _plan!;
    final observer = _observer;
    final publication = observer?._publication;
    if (observer?.nativeEntered != true ||
        publication == null ||
        publication._returnCode != 0 ||
        publication.ownershipUnknown ||
        !publication._attempt.groupVerified) {
      plan._verify(); // Strict snapshots until ORIGINAL positive PID/group.
      return;
    }
    // Only this owned streaming phase tolerates pipe payload size/timestamps.
    // Directory snapshots and pipe identity/owner/mode/link/flags stay exact.
    for (final source in plan._sources) {
      final expected = source.original;
      final current = _Stamp.tryDescriptor(source.fd);
      final flags = _TransportNative.flags(source.fd);
      final status = _SpawnNative.statusFlags(source.fd, 3);
      if (expected == null ||
          current == null ||
          (source.directory
              ? !expected.sameFile(current)
              : !expected.sameIdentity(current) ||
                    !expected.sameOwner(current) ||
                    expected.mode != current.mode ||
                    expected.links != current.links) ||
          flags < 0 ||
          flags & 1 == 0 ||
          status < 0 ||
          status & 3 != source.access ||
          status & 4 != 0) {
        throw StateError('Original streaming observer descriptor changed.');
      }
    }
  }

  void _reserveRoles() {
    if (_roleAttempted) {
      stop();
      throw StateError('Observer descriptor roles already attempted.');
    }
    _roleAttempted = true; // Before current-owner/native metadata callbacks.
    verify();
  }

  void _roleFence() {
    _check();
    _verifyPipes();
    _setup!._validateState(
      OriginalDartStagingRequest.linked(_request),
      _issuer,
    );
  }

  void _installPlan(ImportedLinkedDartSpawnDescriptorPlan plan) {
    _plan = plan; // Retain all borrowed roles before their first fstat.
    plan._verify();
    _setup!.installDescriptors(request: _request, issuer: _issuer, plan: plan);
    verify();
  }

  /// Trusted fixture directories only; this captures no creator/execution grant.
  void installDescriptorsForTesting({
    required int workspace,
    required int transport,
  }) {
    try {
      _reserveRoles();
      final pipes = _pipes!;
      _installPlan(
        ImportedLinkedDartSpawnDescriptorPlan.captureForTesting(
          request: _request,
          issuer: _issuer,
          checkOriginalLifetimes: _roleFence,
          workspace: workspace,
          transport: transport,
          input: pipes._endpoints[0].fd,
          output: pipes._endpoints[3].fd,
          error: pipes._endpoints[5].fd,
        ),
      );
    } catch (_) {
      stop();
      rethrow;
    }
  }

  // Production uses original parent and CURRENT readback objects, never the
  // supplied-FD capture fixture or a child's claimed stat/PID fields.
  void _installOriginalDescriptors(
    _NativeWorkspaceParentHandle workspace,
    _NativeWorkspaceParentHandle transport,
    _NativeSessionReadback readback,
  ) {
    try {
      _reserveRoles();
      if (!identical(readback.parent, transport)) {
        throw StateError('Observer original transport differs.');
      }
      workspace.verify();
      transport.verify();
      final (root, _) = readback.current();
      final sources = <_NativeSpawnSource>[
        _NativeSpawnSource(workspace.fd, 91, true, 0)
          ..original = workspace.original,
        _NativeSpawnSource(transport.fd, 90, true, 0)..original = root,
      ];
      for (final (index, target) in [(0, 0), (3, 1), (5, 2)]) {
        final endpoint = _pipes!._endpoints[index];
        endpoint.verify(configured: true);
        sources.add(
          _NativeSpawnSource(endpoint.fd, target, false, endpoint.access)
            ..original = endpoint.original,
        );
      }
      _installPlan(
        ImportedLinkedDartSpawnDescriptorPlan._(
          _request.digest,
          _issuer,
          _roleFence,
          List.unmodifiable(sources),
        ),
      );
    } catch (_) {
      stop();
      rethrow;
    }
  }

  String? get contextJsonForTesting => prepared ? _context?.contextJson : null;

  /// Fixture labels only; the callback derives context from copied native role
  /// observations and cannot confer creator, child or execution authority.
  ImportedLinkedDartCatalogObserverLaunch createContextForTesting({
    required ImportedLinkedDartWorkspaceLaunch Function(List<int>, List<int>)
    launchForTesting,
    required Duration Function() remainingNativeBudget,
  }) => _buildContext(launchForTesting, remainingNativeBudget);

  ImportedLinkedDartCatalogObserverLaunch _prepareObserverContext(
    ImportedLinkedDartWorkspaceLaunch launch,
    _NativeObserverStartup startup,
  ) {
    try {
      if (_startup != null) {
        throw StateError('Original observer startup already retained.');
      }
      _startup = startup;
      return startup.prepare(
        verify,
        () => _buildContext((_, _) => launch, startup.remaining),
      );
    } catch (_) {
      stop();
      rethrow;
    }
  }

  ImportedLinkedDartCatalogObserverLaunch _buildContext(
    ImportedLinkedDartWorkspaceLaunch Function(List<int>, List<int>) source,
    Duration Function() remaining,
  ) {
    if (_contextAttempted) {
      stop();
      throw StateError('Observer context already attempted.');
    }
    _contextAttempted =
        true; // Before owner, clock or supplied fixture callback.
    try {
      verify();
      if (!descriptorsInstalled || _plan == null) {
        throw StateError('Observer fixed descriptors unavailable.');
      }
      final transport = _plan!._sources[1].original!.publicationObservation;
      final workspace = _plan!._sources[0].original!.publicationObservation;
      final launch = source(transport, workspace);
      verify(); // A context callback cannot advance a changed native snapshot.
      final context = ImportedLinkedDartCatalogObserverLaunch._create(
        launch,
        transport,
        workspace,
        remaining(),
      );
      _context = context; // Retain before final fallible owner/deadline fences.
      verify();
      if (remaining().inMilliseconds <= 0) {
        throw StateError('Original observer context deadline expired.');
      }
      verify();
      return context;
    } catch (_) {
      stop();
      rethrow;
    }
  }

  bool get observerStartedForTesting => _observerAttempted;
  bool get observerNativeEnteredForTesting => _observer?.nativeEntered ?? false;

  Future<void> _joinObserver() async {
    final probe = _observer;
    if (probe == null) return;
    await probe.settled;
    if (!probe.processSettled) {
      throw StateError(
        'Output observer settlement unknown; preserve resources.',
      );
    }
  }

  void _verifyObserved() {
    verify();
    final probe = _observer;
    if (probe == null ||
        !probe._done.isCompleted ||
        !probe.processSettled ||
        !probe.succeeded) {
      throw StateError('Original output observer result unavailable.');
    }
  }

  Future<void> _runObserver(
    String originalPython,
    void Function() checkInterpreter,
    _NativeObserverStartup startup, [
    _NativeFixedInvocationSession? continuity,
  ]) async {
    if (_observerAttempted) {
      stop();
      throw StateError('Output observer already attempted.');
    }
    _observerAttempted = true; // Before callback/clock/native publication.
    try {
      verify();
      final context = _context;
      if (context == null ||
          !identical(_startup, startup) ||
          !descriptorsInstalled) {
        throw StateError('Original output observer context unavailable.');
      }
      void checkCall() {
        checkInterpreter();
        verify();
        if (!identical(_context, context)) {
          throw StateError('Original output observer context changed.');
        }
      }

      final probe = _NativeFixedObserverProbe(
        _request,
        _issuer,
        _pipes!,
        context,
        startup,
        () => _NativeFixedCall.catalogObserver(
          originalPython,
          context,
          _setup!,
          checkCall,
        ),
        verify,
        continuity,
        this,
      );
      _observer =
          probe; // Before allocation, callback or native PID publication.
      try {
        await probe.run();
      } finally {
        await _joinObserver(); // Includes failed result and forgotten outer await.
      }
      _verifyObserved();
    } catch (_) {
      stop();
      rethrow;
    }
  }

  void close() {
    if (cleanupConfirmed) return;
    final probe = _observer;
    if (probe != null && (!probe._done.isCompleted || !probe.processSettled)) {
      stop();
      throw StateError(
        'Output observer must settle before resource retirement.',
      );
    }
    if (_closeAttempted) {
      throw StateError('Observer resource retirement unknown.');
    }
    _closeAttempted = true;
    _ready = false;
    Object? failure;
    // Drain both independent ledgers, even when opaque retirement fails.
    for (final retire in <void Function()>[
      if (_setup != null) _setup!.close,
      if (_pipes != null) _pipes!.close,
    ]) {
      try {
        retire();
      } catch (error) {
        failure ??= error;
      }
    }
    if (failure != null) throw failure;
    _closed = true;
  }
}

final class _NativeSpawnOpaque {
  _NativeSpawnOpaque(this.slot, this.name, this.destroy);
  Pointer<Pointer<Void>> slot;
  final String name;
  final int Function(Pointer<Pointer<Void>>) destroy;
  bool initializationAttempted = false, initialized = false;
  bool destructionAttempted = false, closed = false;
  void verifyLive() {
    if (!initialized || closed || destructionAttempted || slot == nullptr) {
      throw StateError('Native opaque handle retired.');
    }
  }

  void close(int Function(String, int Function()) call) {
    if (closed) return;
    if (!initializationAttempted || !initialized || destructionAttempted) {
      throw StateError('Native opaque ownership unknown.');
    }
    destructionAttempted = true; // BEFORE callback/native destructor.
    if (call(
          name == 'actions-init' ? 'actions-destroy' : 'attrs-destroy',
          () => destroy(slot),
        ) !=
        0) {
      throw StateError('Native opaque destruction unconfirmed.');
    }
    _Stamp._free(slot.cast());
    slot = nullptr;
    closed = true;
  }
}

abstract final class _SpawnNative {
  static final _lib = DynamicLibrary.process();
  static final spawn = _lib
      .lookupFunction<
        Int32 Function(
          Pointer<Int32>,
          Pointer<Uint8>,
          Pointer<Pointer<Void>>,
          Pointer<Pointer<Void>>,
          Pointer<Pointer<Uint8>>,
          Pointer<Pointer<Uint8>>,
        ),
        int Function(
          Pointer<Int32>,
          Pointer<Uint8>,
          Pointer<Pointer<Void>>,
          Pointer<Pointer<Void>>,
          Pointer<Pointer<Uint8>>,
          Pointer<Pointer<Uint8>>,
        )
      >('posix_spawn');
  static final waitPid = _lib
      .lookupFunction<
        Int32 Function(Int32, Pointer<Int32>, Int32),
        int Function(int, Pointer<Int32>, int)
      >('waitpid');
  static final killPid = _lib
      .lookupFunction<Int32 Function(Int32, Int32), int Function(int, int)>(
        'kill',
      );
  static final getGroup = _lib
      .lookupFunction<Int32 Function(Int32), int Function(int)>('getpgid');
  static final statusFlags = _lib
      .lookupFunction<
        Int32 Function(Int32, Int32, VarArgs<()>),
        int Function(int, int)
      >('fcntl');
  static final dupAction = _lib
      .lookupFunction<
        Int32 Function(Pointer<Pointer<Void>>, Int32, Int32),
        int Function(Pointer<Pointer<Void>>, int, int)
      >('posix_spawn_file_actions_adddup2');
  static final closeAction = _lib
      .lookupFunction<
        Int32 Function(Pointer<Pointer<Void>>, Int32),
        int Function(Pointer<Pointer<Void>>, int)
      >('posix_spawn_file_actions_addclose');
  static final actionsInit = _lib
      .lookupFunction<
        Int32 Function(Pointer<Pointer<Void>>),
        int Function(Pointer<Pointer<Void>>)
      >('posix_spawn_file_actions_init');
  static final actionsDestroy = _lib
      .lookupFunction<
        Int32 Function(Pointer<Pointer<Void>>),
        int Function(Pointer<Pointer<Void>>)
      >('posix_spawn_file_actions_destroy');
  static final attrsInit = _lib
      .lookupFunction<
        Int32 Function(Pointer<Pointer<Void>>),
        int Function(Pointer<Pointer<Void>>)
      >('posix_spawnattr_init');
  static final attrsDestroy = _lib
      .lookupFunction<
        Int32 Function(Pointer<Pointer<Void>>),
        int Function(Pointer<Pointer<Void>>)
      >('posix_spawnattr_destroy');
  static final flags = _lib
      .lookupFunction<
        Int32 Function(Pointer<Pointer<Void>>, Int16),
        int Function(Pointer<Pointer<Void>>, int)
      >('posix_spawnattr_setflags');
  static final group = _lib
      .lookupFunction<
        Int32 Function(Pointer<Pointer<Void>>, Int32),
        int Function(Pointer<Pointer<Void>>, int)
      >('posix_spawnattr_setpgroup');
}

// Trusted verification-only child. It never imports/evaluates captured helpers,
// project/SDK code, configuration or model output, and never writes the tree.
const _fixedNativeMetadataChild = r'''import os,sys,json,stat,hashlib,select
c=json.loads(sys.argv[1])
# Original inherited-parent facts, never a path/JSON-restored creator grant.
def parent_sig(info):
 assert stat.S_ISDIR(info.st_mode) and not info.st_mode&0o077
 assert info.st_uid==os.geteuid()
 return (info.st_dev,info.st_ino,info.st_mode,info.st_nlink,info.st_size,info.st_mtime_ns,info.st_ctime_ns,info.st_uid,info.st_gid)
w=os.fstat(91);t=os.fstat(90)
original_w=parent_sig(w);original_t=parent_sig(t)
assert original_w[:2]!=original_t[:2]
assert (t.st_dev,t.st_ino)==(c['device'],c['inode'])
assert (w.st_dev,w.st_ino)==(c['workspace_device'],c['workspace_inode'])
def parents_unchanged():
 assert parent_sig(os.fstat(91))==original_w and parent_sig(os.fstat(90))==original_t
 assert not os.listdir(91)
 assert sorted(os.listdir(90))==sorted([r['name'] for r in c['assets']]+['request.json'])
 # Catalog observations may not advance either immutable input baseline.
 assert parent_sig(os.fstat(91))==original_w and parent_sig(os.fstat(90))==original_t
parents_unchanged()
f=os.open('request.json',os.O_RDONLY|os.O_NOFOLLOW|os.O_NONBLOCK,dir_fd=90)
try:
 s=os.fstat(f);assert stat.S_ISREG(s.st_mode) and s.st_nlink==1 and s.st_mode&0o777==0o400
 n=c['request_byte_length'];assert 0<n<=65536 and s.st_size==n
 b=b''
 while len(b)<=n:
  p=os.read(f,min(65536,n+1-len(b)))
  if not p:break
  b+=p
 assert len(b)==n and hashlib.sha256(b).hexdigest()==c['request_sha256']
finally:os.close(f)
fds=[]
for f in range(3,4096):
 try:os.fstat(f);fds.append(f)
 except OSError as e:
  if e.errno!=9:raise
parents_unchanged()
print(json.dumps(dict(pid=os.getpid(),group=os.getpgrp(),workspace_device=w.st_dev,workspace_inode=w.st_ino,device=t.st_dev,inode=t.st_ino,request_sha256=c['request_sha256'],nonce=c['nonce'],fds=fds,version=list(sys.version_info[:2])),separators=(',',':')),flush=True)
# Continuity release only, never a JSON-restored creator/execution grant.
release=(json.dumps(dict(version=1,scope='asg-linked-native-metadata-release',child_pid=os.getpid(),request_sha256=c['request_sha256'],nonce=c['nonce'],workspace_device=w.st_dev,workspace_inode=w.st_ino,device=t.st_dev,inode=t.st_ino),separators=(',',':'))+'\n').encode('utf-8')
assert 0<len(release)<=1024
given=b''
while len(given)<len(release):
 p=os.read(0,len(release)-len(given));assert p
 given+=p
assert given==release
assert not select.select([0],[],[],0)[0]
parents_unchanged()
os.close(90);os.close(91)
''';

enum _NativeFixedProgram {
  jointSourceFreeMarkerProbe,
  jointOutputReleasePrecheck,
  jointOriginalInputCustodyPrecheck,
  jointCapturedSdkReadPrecheck,
  jointReadonlyCapsulePrecheck,
  jointCapturedSnapshotPrecheck,
  jointParentPreflight,
  metadata,
  workspacePreflight,
  workspacePublicationProbe,
  workspaceSnapshotPrecheck,
  workspaceOwnershipPrecheck,
  workspaceSdkReview,
  stagingPreflight,
  stagingPrepare,
  stagingAnalyzerInputs,
  stagingPublisherReview,
  stagingAnalyzerHandshake,
  stagingSelectedFileDiagnostics,
  sourceOnlyStagingPreflight,
  sourceOnlyDiagnostics,
  catalogObserver,
}

// A one-attempt cleanup journal for the original held directory only. Original
// output snapshots remain immutable; only acknowledged unlink transitions get
// a separate working root witness. No path reopen or process launch occurs.
final class _NativePublishedRetirementJournal {
  _NativePublishedRetirementJournal(
    this.anchor,
    this.rootPath,
    this.checkOwner,
    this.afterUnlink,
  );
  final _NativePublishedDirectoryAnchor anchor;
  final String rootPath;
  final void Function() checkOwner;
  final void Function(String)? afterUnlink;
  bool _attempted = false, retired = false;
  final _removed = <String>{};
  _Stamp? _workingRoot;
  _Stamp get finalEmptyRoot {
    if (!retired ||
        _removed.length != 6 ||
        !anchor.cleanupConfirmed ||
        _workingRoot == null) {
      throw StateError('Acknowledged empty published root unavailable.');
    }
    return _workingRoot!;
  }

  void run() {
    if (_attempted) throw StateError('Published retirement journal consumed.');
    _attempted = true;
    final original = anchor.output;
    final files = Map<String, _Stamp>.unmodifiable({
      ...original._inputs,
      'sdk-session': original._session!,
    });
    final source = anchor._source;
    if (source == null) {
      throw StateError('Original retirement anchor unavailable.');
    }
    void fence() {
      checkOwner();
      if (source.closed ||
          source.closeAttempted ||
          anchor._invalidated ||
          _workingRoot == null ||
          !_workingRoot!.sameFile(_Stamp.tryDescriptor(source.fd)!) ||
          !_workingRoot!.sameFile(_Stamp.read(rootPath)) ||
          Directory(rootPath).resolveSymbolicLinksSync() != rootPath) {
        throw StateError('Published retirement root changed.');
      }
      for (final entry in files.entries) {
        final current = _Stamp.tryAtDescriptor(source.fd, entry.key);
        if (_removed.contains(entry.key)
            ? current != null
            : current == null || !entry.value.sameFile(current)) {
          throw StateError('Published retirement entry changed.');
        }
      }
      if (!_workingRoot!.sameFile(_Stamp.tryDescriptor(source.fd)!)) {
        throw StateError('Published retirement root changed during checks.');
      }
    }

    Object? failure;
    try {
      anchor.verify();
      _workingRoot = original._root;
      fence();
      for (final entry in files.entries) {
        fence();
        final before = _workingRoot!;
        if (_TransportNative.unlinkPublishedFileAt(source.fd, entry.key) != 0 ||
            _Stamp.tryAtDescriptor(source.fd, entry.key) != null) {
          throw StateError('Published unlink acknowledgement unavailable.');
        }
        final after = _Stamp.tryDescriptor(source.fd);
        // This admitted APFS profile counts regular directory entries in nlink.
        // Never learn arbitrary identity/owner/mode/link transitions from output.
        if (after == null ||
            !before.sameIdentity(after) ||
            !before.sameOwner(after) ||
            before.mode != after.mode ||
            after.links != before.links - 1) {
          throw StateError('Published unlink root transition unconfirmed.');
        }
        _removed.add(entry.key);
        _workingRoot = after;
        afterUnlink?.call(entry.key);
        fence();
      }
      fence();
      if (_removed.length != 6) {
        throw StateError('Published retirement incomplete.');
      }
    } catch (error) {
      failure = error;
    }
    try {
      anchor.close();
    } catch (error) {
      failure ??= error;
    }
    if (failure != null) throw failure;
    if (!anchor.cleanupConfirmed) {
      throw StateError('Published anchor close unknown.');
    }
    retired = true;
  }
}

// Independent, original-relative directory ownership. This passive anchor never
// lists, executes or deletes output and is closed with preparation resources.
final class _NativePublishedDirectoryAnchor {
  _NativePublishedDirectoryAnchor(this.output, this.afterClose);
  final _NativePublishedOutputWitness output;
  final void Function()? afterClose;
  _NativeTransportFD? _source;
  _NativeCatalogFilesystem? _filesystem;
  bool _attempted = false, _entered = false, _returned = false;
  bool _invalidated = false;
  bool _retirementAttempted = false, _closureAcknowledged = false;
  bool _retirementReentered = false;
  int? _returnedFD;
  bool get cleanupConfirmed =>
      !_entered ||
      (_returned &&
          (_returnedFD! < 0 ||
              (_source?.closed == true && _closureAcknowledged)));

  void capture() {
    if (_attempted) {
      _invalidated = true;
      throw StateError('Published directory anchor already attempted.');
    }
    _attempted = true;
    try {
      output._fence();
      output.parent.verify();
      final filesystem = _NativeCatalogFilesystem.read(output.parent.fd);
      if (!filesystem.admitted) {
        throw StateError('Published directory filesystem not admitted.');
      }
      _filesystem = filesystem;
      _TransportNative.openCurrentDirectoryAt(
        output.parent.fd,
        () {
          _entered = true;
        },
        (fd) {
          _returnedFD = fd;
          _returned = true;
          if (fd >= 0) _source = _NativeTransportFD(fd);
        },
      );
      final source = _source;
      if (source == null || source.fd == output.parent.fd) {
        throw StateError('Independent published directory unavailable.');
      }
      source.identity = _Stamp.tryDescriptor(source.fd);
      verify();
      output._fence();
      verify();
    } catch (_) {
      _invalidated = true;
      rethrow;
    }
  }

  void verify() {
    try {
      final source = _source;
      if (_invalidated ||
          source == null ||
          source.closed ||
          source.closeAttempted ||
          source.identity == null) {
        throw StateError('Published directory anchor unavailable.');
      }
      final current = _Stamp.tryDescriptor(source.fd);
      final status = _SpawnNative.statusFlags(source.fd, 3);
      final flags = _TransportNative.flags(source.fd);
      final filesystem = _NativeCatalogFilesystem.read(source.fd);
      if (current == null ||
          !output._root!.sameFile(current) ||
          !source.identity!.sameFile(current) ||
          status < 0 ||
          status & 3 != 0 ||
          status & 4 == 0 ||
          flags < 0 ||
          flags & 1 == 0 ||
          !filesystem.admitted ||
          !_filesystem!.sameFilesystem(filesystem)) {
        throw StateError('Published directory anchor changed.');
      }
      final files = {...output._inputs, 'sdk-session': output._session!};
      for (final entry in files.entries) {
        if (!entry.value.sameFile(_Stamp.atDescriptor(source.fd, entry.key))) {
          throw StateError('Anchored published file changed.');
        }
      }
      if (!output._root!.sameFile(_Stamp.tryDescriptor(source.fd)!)) {
        throw StateError('Anchored published directory changed.');
      }
    } catch (_) {
      _invalidated = true;
      rethrow;
    }
  }

  void close() {
    // Positive original ownership can be drained even after output invalidation.
    if (cleanupConfirmed) return;
    final source = _source;
    if (_retirementAttempted) {
      _retirementReentered = true;
      throw StateError('Published directory closure already attempted.');
    }
    if (!_returned || source == null) {
      throw StateError('Published directory ownership unknown.');
    }
    _retirementAttempted = true;
    source.closeKnown();
    afterClose?.call(); // Trusted fault seam; never exposes the descriptor.
    if (_retirementReentered) {
      throw StateError('Published directory closure was reentered.');
    }
    _closureAcknowledged = true; // Native close AND outer acknowledgement.
  }
}

// CURRENT output continuity only, never a restored SDK/execution/cleanup grant.
// Every predecessor is the actual original owner object, not a PID/stat label.
final class _NativePublishedOutputWitness {
  _NativePublishedOutputWitness(
    this.producer,
    this.readback,
    this.observer,
    this.parent,
    this.workspace,
    this.checkOwner,
    Map<String, _Stamp> inputs,
    this.afterAnchorClose,
  ) {
    if (inputs.length != 5 ||
        !{
          'request.json',
          ...ImportedLinkedDartBootstrapLaunch.names,
        }.containsAll(inputs.keys)) {
      throw StateError('Original output input witnesses unavailable.');
    }
    _inputs = Map.unmodifiable(inputs);
  }
  final _NativeFixedProducerProbe producer;
  final _NativeSessionReadback readback;
  final ImportedLinkedDartObserverResources observer;
  final _NativeWorkspaceParentHandle parent, workspace;
  final void Function() checkOwner;
  final void Function()? afterAnchorClose;
  late final Map<String, _Stamp> _inputs;
  _Stamp? _root, _session;
  _NativePublishedDirectoryAnchor? _anchor;
  bool _attempted = false,
      _captured = false,
      _invalidated = false,
      _checking = false;
  bool get observed => _captured && !_invalidated;
  void _invalidate() {
    _invalidated = true;
    readback.invalidate();
  }

  void _fence() {
    if (_invalidated) throw StateError('Published output witness invalidated.');
    checkOwner();
    producer.verifySession(readback, parent, workspace);
    observer._verifyObserved();
    if (_invalidated) throw StateError('Published output witness invalidated.');
  }

  void capture() {
    if (_attempted) {
      _invalidate();
      throw StateError('Published output capture already attempted.');
    }
    _attempted =
        true; // Caller retains this object before callbacks/native checks.
    try {
      _fence();
      final (root, session) = readback.current();
      _root = root;
      _session = session;
      final anchor = _NativePublishedDirectoryAnchor(this, afterAnchorClose);
      _anchor =
          anchor; // Retained before native entry/first descriptor witness.
      anchor.capture();
      _captured = true;
      verify();
    } catch (_) {
      _invalidate();
      rethrow;
    }
  }

  void verify() {
    if (!_captured || _invalidated || _checking) {
      _invalidate();
      throw StateError('Current published output witness unavailable.');
    }
    _checking = true;
    void snapshot() {
      parent.verify();
      workspace.verify();
      final (root, session) = readback.current();
      final currentWorkspace = _Stamp.tryDescriptor(workspace.fd);
      if (!_root!.sameFile(root) ||
          !_session!.sameFile(session) ||
          currentWorkspace == null ||
          !workspace.original.sameFile(currentWorkspace)) {
        throw StateError('Published output snapshots changed.');
      }
      for (final input in _inputs.entries) {
        if (!input.value.sameFile(_Stamp.atDescriptor(parent.fd, input.key))) {
          throw StateError('Original published input changed.');
        }
      }
    }

    try {
      _fence();
      snapshot();
      _fence();
      snapshot(); // No app callback after final literal-name native fences.
      _anchor!.verify();
      if (_invalidated) {
        throw StateError('Published output witness invalidated.');
      }
    } catch (_) {
      _invalidate();
      rethrow;
    } finally {
      _checking = false;
    }
  }
}

// Original scratch-owner continuity for reviewed fixed metadata/ownership
// programs only. Never reconstructed from PID/JSON/history or a caller boolean.
final class _NativeFixedInvocationSession {
  _NativeFixedInvocationSession(
    this.launch,
    this.setup,
    this.startup,
    this.issuer,
    this.checkProducer,
    this.producerPurpose,
  ) {
    final context = jsonDecode(launch.contextJson);
    if (context is! Map<String, dynamic> ||
        context['version'] is! int ||
        context['version'] != 2 ||
        context['scope'] != 'imported-linked-dart-workspace-launch') {
      throw StateError('Original producer context purpose is not admitted.');
    }
    if (producerPurpose != _NativeFixedProgram.workspacePublicationProbe &&
        producerPurpose != _NativeFixedProgram.workspaceSnapshotPrecheck &&
        producerPurpose != _NativeFixedProgram.workspaceOwnershipPrecheck &&
        producerPurpose != _NativeFixedProgram.workspaceSdkReview) {
      throw StateError('Unsupported original producer purpose.');
    }
  }
  final _NativeFixedProgram producerPurpose;
  final ImportedLinkedDartWorkspaceLaunch launch;
  final ImportedLinkedDartSpawnSetup setup;
  final _NativeObserverStartup startup;
  final Object issuer;
  final void Function() checkProducer;
  _NativeFixedCall? _producerCall, _observerCall;
  _NativeFixedProducerProbe? _producer;
  _NativeFixedObserverProbe? _observer;
  ImportedLinkedDartObserverResources? _resources;

  void admitProducer(_NativeFixedCall call, _NativeFixedProducerProbe owner) {
    if (_producerCall != null ||
        !identical(owner.launch, launch) ||
        !identical(owner.startup, startup) ||
        !identical(owner.issuer, issuer) ||
        owner.request.digest != launch.requestDigest ||
        !identical(call._setup, setup) ||
        call._context != launch.contextJson ||
        call._program != producerPurpose) {
      throw StateError('Original fixed producer continuity unavailable.');
    }
    _producerCall = call;
    _producer = owner; // Before owner/clock callbacks.
    call._continuity = this;
    verify(call);
  }

  void admitObserver(
    _NativeFixedCall call,
    _NativeFixedObserverProbe owner,
    ImportedLinkedDartObserverResources resources,
  ) {
    if (_observerCall != null ||
        _producer == null ||
        !identical(owner, resources._observer) ||
        !identical(owner.pipes, resources._pipes) ||
        !identical(owner.launch, resources._context) ||
        !identical(owner.startup, startup) ||
        !identical(resources._startup, startup) ||
        !identical(owner.issuer, issuer) ||
        !identical(resources._issuer, issuer) ||
        resources._request.digest != launch.requestDigest ||
        !identical(call._setup, resources._setup) ||
        call._context != resources._context?.contextJson ||
        call._program != _NativeFixedProgram.catalogObserver) {
      throw StateError('Original fixed observer continuity unavailable.');
    }
    _observerCall = call;
    _observer = owner;
    _resources = resources;
    call._continuity = this;
    verify(call);
  }

  void verify(_NativeFixedCall call) {
    if (call.entered || call._disposed) {
      throw StateError('Fixed invocation already consumed.');
    }
    if (identical(call, _producerCall)) {
      checkProducer();
      _producer!._check();
      if (!identical(call._setup, setup) || !setup.descriptorsInstalled) {
        throw StateError('Original fixed producer setup revoked.');
      }
    } else if (identical(call, _observerCall)) {
      _producer!.requireCurrentChild(); // Actual original terminal/reaper, never supplied PID.
      _resources!.verify();
      _observer!._check();
    } else {
      throw StateError('Fixed call has no original invocation continuity.');
    }
  }
}

final class _NativeFixedCall {
  _NativeFixedCall._(this._verify, this._setup, this._program, this._context);
  final String _context;
  _NativeFixedInvocationSession? _continuity;
  _NativeStagingCallAdmission? _stagingAdmission;
  final _NativeFixedProgram _program;
  final void Function() _verify;
  final ImportedLinkedDartSpawnSetup _setup;
  final _allocations = <Pointer<Void>>[];
  late final Pointer<Uint8> _python;
  late final Pointer<Pointer<Uint8>> _argv, _environment;
  bool entered = false, _disposed = false;
  factory _NativeFixedCall.metadata(
    String python,
    String context,
    ImportedLinkedDartSpawnSetup setup,
    void Function() verify,
  ) => _NativeFixedCall._create(
    _NativeFixedProgram.metadata,
    python,
    context,
    setup,
    verify,
  );
  factory _NativeFixedCall.workspacePreflight(
    String python,
    String context,
    ImportedLinkedDartSpawnSetup setup,
    void Function() verify,
  ) => _NativeFixedCall._create(
    _NativeFixedProgram.workspacePreflight,
    python,
    context,
    setup,
    verify,
  );
  factory _NativeFixedCall.workspacePublicationProbe(
    String python,
    String context,
    ImportedLinkedDartSpawnSetup setup,
    void Function() verify,
  ) => _NativeFixedCall._create(
    _NativeFixedProgram.workspacePublicationProbe,
    python,
    context,
    setup,
    verify,
  );
  factory _NativeFixedCall.workspaceSnapshotPrecheck(
    String python,
    String context,
    ImportedLinkedDartSpawnSetup setup,
    void Function() verify,
  ) => _NativeFixedCall._create(
    _NativeFixedProgram.workspaceSnapshotPrecheck,
    python,
    context,
    setup,
    verify,
  );
  factory _NativeFixedCall.workspaceOwnershipPrecheck(
    String python,
    String context,
    ImportedLinkedDartSpawnSetup setup,
    void Function() verify,
  ) => _NativeFixedCall._create(
    _NativeFixedProgram.workspaceOwnershipPrecheck,
    python,
    context,
    setup,
    verify,
  );
  factory _NativeFixedCall.workspaceSdkReview(
    String python,
    String context,
    ImportedLinkedDartSpawnSetup setup,
    void Function() verify,
  ) => _NativeFixedCall._create(
    _NativeFixedProgram.workspaceSdkReview,
    python,
    context,
    setup,
    verify,
  );
  factory _NativeFixedCall.stagingPreflight(
    String python,
    String context,
    ImportedLinkedDartSpawnSetup setup,
    void Function() verify,
  ) => _NativeFixedCall._create(
    _NativeFixedProgram.stagingPreflight,
    python,
    context,
    setup,
    verify,
  );
  factory _NativeFixedCall.stagingPrepare(
    String python,
    String context,
    ImportedLinkedDartSpawnSetup setup,
    void Function() verify,
  ) => _NativeFixedCall._create(
    _NativeFixedProgram.stagingPrepare,
    python,
    context,
    setup,
    verify,
  );
  factory _NativeFixedCall.stagingAnalyzerInputs(
    String python,
    String context,
    ImportedLinkedDartSpawnSetup setup,
    void Function() verify,
  ) => _NativeFixedCall._create(
    _NativeFixedProgram.stagingAnalyzerInputs,
    python,
    context,
    setup,
    verify,
  );
  factory _NativeFixedCall.stagingPublisherReview(
    String python,
    String context,
    ImportedLinkedDartSpawnSetup setup,
    void Function() verify,
  ) => _NativeFixedCall._create(
    _NativeFixedProgram.stagingPublisherReview,
    python,
    context,
    setup,
    verify,
  );
  factory _NativeFixedCall.stagingAnalyzerHandshake(
    String python,
    String context,
    ImportedLinkedDartSpawnSetup setup,
    void Function() verify,
  ) => _NativeFixedCall._create(
    _NativeFixedProgram.stagingAnalyzerHandshake,
    python,
    context,
    setup,
    verify,
  );
  factory _NativeFixedCall.stagingSelectedFileDiagnostics(
    String python,
    String context,
    ImportedLinkedDartSpawnSetup setup,
    void Function() verify,
  ) => _NativeFixedCall._create(
    _NativeFixedProgram.stagingSelectedFileDiagnostics,
    python,
    context,
    setup,
    verify,
  );
  factory _NativeFixedCall.sourceOnlyDiagnostics(
    String python,
    String context,
    ImportedLinkedDartSpawnSetup setup,
    void Function() verify,
  ) => _NativeFixedCall._create(
    _NativeFixedProgram.sourceOnlyDiagnostics,
    python,
    context,
    setup,
    verify,
  );
  factory _NativeFixedCall.jointSourceFreeMarkerProbe(
    String python,
    String context,
    ImportedLinkedDartSpawnSetup setup,
    void Function() verify,
  ) => _NativeFixedCall._create(
    _NativeFixedProgram.jointSourceFreeMarkerProbe,
    python,
    context,
    setup,
    verify,
  );
  factory _NativeFixedCall.jointOutputReleasePrecheck(
    String python,
    String context,
    ImportedLinkedDartSpawnSetup setup,
    void Function() verify,
  ) => _NativeFixedCall._create(
    _NativeFixedProgram.jointOutputReleasePrecheck,
    python,
    context,
    setup,
    verify,
  );
  factory _NativeFixedCall.jointOriginalInputCustodyPrecheck(
    String python,
    String context,
    ImportedLinkedDartSpawnSetup setup,
    void Function() verify,
  ) => _NativeFixedCall._create(
    _NativeFixedProgram.jointOriginalInputCustodyPrecheck,
    python,
    context,
    setup,
    verify,
  );
  factory _NativeFixedCall.jointCapturedSdkReadPrecheck(
    String python,
    String context,
    ImportedLinkedDartSpawnSetup setup,
    void Function() verify,
  ) => _NativeFixedCall._create(
    _NativeFixedProgram.jointCapturedSdkReadPrecheck,
    python,
    context,
    setup,
    verify,
  );
  factory _NativeFixedCall.jointReadonlyCapsulePrecheck(
    String python,
    String context,
    ImportedLinkedDartSpawnSetup setup,
    void Function() verify,
  ) => _NativeFixedCall._create(
    _NativeFixedProgram.jointReadonlyCapsulePrecheck,
    python,
    context,
    setup,
    verify,
  );
  factory _NativeFixedCall.jointCapturedSnapshotPrecheck(
    String python,
    String context,
    ImportedLinkedDartSpawnSetup setup,
    void Function() verify,
  ) => _NativeFixedCall._create(
    _NativeFixedProgram.jointCapturedSnapshotPrecheck,
    python,
    context,
    setup,
    verify,
  );
  factory _NativeFixedCall.jointParentPreflight(
    String python,
    String context,
    ImportedLinkedDartSpawnSetup setup,
    void Function() verify,
  ) => _NativeFixedCall._create(
    _NativeFixedProgram.jointParentPreflight,
    python,
    context,
    setup,
    verify,
  );
  factory _NativeFixedCall.sourceOnlyStagingPreflight(
    String python,
    String context,
    ImportedLinkedDartSpawnSetup setup,
    void Function() verify,
  ) => _NativeFixedCall._create(
    _NativeFixedProgram.sourceOnlyStagingPreflight,
    python,
    context,
    setup,
    verify,
  );
  factory _NativeFixedCall.catalogObserver(
    String python,
    ImportedLinkedDartCatalogObserverLaunch launch,
    ImportedLinkedDartSpawnSetup setup,
    void Function() verify,
  ) => _NativeFixedCall._create(
    _NativeFixedProgram.catalogObserver,
    python,
    launch.contextJson,
    setup,
    verify,
  );
  factory _NativeFixedCall._create(
    _NativeFixedProgram program,
    String python,
    String context,
    ImportedLinkedDartSpawnSetup setup,
    void Function() verify,
  ) {
    // Only enum-selected app constants may use the larger program allowance.
    // Neither source nor this bound comes from a request/history/config field.
    final source = switch (program) {
      _NativeFixedProgram.jointSourceFreeMarkerProbe =>
        importedJointDartSourceFreeMarkerProbe,
      _NativeFixedProgram.jointOutputReleasePrecheck =>
        importedJointDartOutputReleasePrecheck,
      _NativeFixedProgram.jointOriginalInputCustodyPrecheck =>
        importedJointDartOriginalInputCustodyPrecheck,
      _NativeFixedProgram.jointCapturedSdkReadPrecheck =>
        importedJointDartCapturedSdkReadPrecheck,
      _NativeFixedProgram.jointReadonlyCapsulePrecheck =>
        importedJointDartReadonlyCapsulePrecheck,
      _NativeFixedProgram.jointCapturedSnapshotPrecheck =>
        importedJointDartCapturedSnapshotPrecheck,
      _NativeFixedProgram.jointParentPreflight =>
        importedJointDartOriginalParentPreflight,
      _NativeFixedProgram.metadata => _fixedNativeMetadataChild,
      _NativeFixedProgram.workspacePreflight =>
        importedLinkedDartWorkspaceBootstrapPreflight,
      _NativeFixedProgram.workspacePublicationProbe =>
        importedLinkedDartWorkspacePublicationProbe,
      _NativeFixedProgram.workspaceSnapshotPrecheck =>
        importedLinkedDartWorkspaceSnapshotPrecheck,
      _NativeFixedProgram.workspaceOwnershipPrecheck =>
        importedLinkedDartWorkspaceOwnershipPrecheck,
      _NativeFixedProgram.workspaceSdkReview =>
        importedLinkedDartWorkspaceSdkReview,
      _NativeFixedProgram.stagingPreflight =>
        importedLinkedDartStagingBootstrapPreflight,
      _NativeFixedProgram.stagingPrepare =>
        importedLinkedDartStagingWorkspacePrepare,
      _NativeFixedProgram.stagingAnalyzerInputs =>
        importedLinkedDartStagingAnalyzerInputs,
      _NativeFixedProgram.stagingPublisherReview =>
        importedLinkedDartStagingPublisherReview,
      _NativeFixedProgram.stagingAnalyzerHandshake =>
        importedLinkedDartStagingAnalyzerHandshake,
      _NativeFixedProgram.stagingSelectedFileDiagnostics =>
        importedLinkedDartStagingSelectedFileDiagnostics,
      _NativeFixedProgram.sourceOnlyStagingPreflight =>
        importedLinkedDartSourceOnlyStagingPreflight,
      _NativeFixedProgram.sourceOnlyDiagnostics =>
        importedLinkedDartSourceOnlyDiagnostics,
      _NativeFixedProgram.catalogObserver => importedLinkedDartCatalogObserver,
    };
    final programLimit = switch (program) {
      _NativeFixedProgram.jointParentPreflight ||
      _NativeFixedProgram.metadata ||
      _NativeFixedProgram.stagingPreflight ||
      _NativeFixedProgram.sourceOnlyStagingPreflight ||
      _NativeFixedProgram.catalogObserver => 8192,
      _ => 32768,
    };
    final contextLimit = program == _NativeFixedProgram.catalogObserver
        ? 2048
        : 8192;
    final owner = _NativeFixedCall._(verify, setup, program, context);
    try {
      owner._python = owner._string(python, 1023);
      owner._argv = owner._strings(
        [
          python,
          '-I',
          '-S',
          '-B',
          '-c',
          source,
          (program == _NativeFixedProgram.jointOutputReleasePrecheck ||
                  program == _NativeFixedProgram.jointSourceFreeMarkerProbe)
              ? setup._jointOutputSeal!.carrier(context, setup)
              : context,
        ],
        [1023, 2, 2, 2, 2, programLimit, contextLimit],
      );
      owner._environment = owner._strings(
        ['PATH=/usr/bin:/bin', 'PYTHONDONTWRITEBYTECODE=1'],
        const [64, 64],
      );
      return owner;
    } catch (_) {
      owner.dispose();
      rethrow;
    }
  }
  Pointer<T> _allocate<T extends NativeType>(int bytes) {
    final value = _Stamp._allocate(bytes);
    if (value.address == 0) {
      throw StateError('Fixed native argument allocation failed.');
    }
    _allocations.add(value);
    return value.cast<T>();
  }

  Pointer<Uint8> _string(String text, int limit) {
    final bytes = utf8.encode(text);
    if (bytes.length > limit || bytes.contains(0)) {
      throw const FormatException('Invalid fixed native argument.');
    }
    final value = _allocate<Uint8>(bytes.length + 1);
    value.asTypedList(bytes.length + 1).setAll(0, [...bytes, 0]);
    return value;
  }

  Pointer<Pointer<Uint8>> _strings(List<String> values, List<int> limits) {
    if (values.length > 7 || values.length != limits.length) {
      throw StateError('Fixed native argument count invalid.');
    }
    final result = _allocate<Pointer<Uint8>>(
      (values.length + 1) * sizeOf<Pointer<Void>>(),
    );
    for (var i = 0; i <= values.length; i++) {
      result[i] = nullptr;
    }
    for (var i = 0; i < values.length; i++) {
      result[i] = _string(values[i], limits[i]);
    }
    return result;
  }

  void verifyArguments() {
    if (_disposed || entered) {
      throw StateError('Fixed native arguments unavailable.');
    }
    _verify();
    if (_argv[7].address != 0 || _environment[2].address != 0) {
      throw StateError('Fixed native argument terminators missing.');
    }
  }

  void _requireInvocationAdmission() {
    if (_program == _NativeFixedProgram.metadata) return;
    if (_program == _NativeFixedProgram.jointSourceFreeMarkerProbe ||
        _program == _NativeFixedProgram.jointOutputReleasePrecheck ||
        _program == _NativeFixedProgram.stagingPreflight ||
        _program == _NativeFixedProgram.stagingPrepare ||
        _program == _NativeFixedProgram.stagingAnalyzerInputs ||
        _program == _NativeFixedProgram.stagingPublisherReview ||
        _program == _NativeFixedProgram.stagingAnalyzerHandshake ||
        _program == _NativeFixedProgram.stagingSelectedFileDiagnostics ||
        _program == _NativeFixedProgram.jointOriginalInputCustodyPrecheck ||
        _program == _NativeFixedProgram.jointCapturedSdkReadPrecheck ||
        _program == _NativeFixedProgram.jointReadonlyCapsulePrecheck ||
        _program == _NativeFixedProgram.jointCapturedSnapshotPrecheck ||
        _program == _NativeFixedProgram.jointParentPreflight ||
        _program == _NativeFixedProgram.sourceOnlyStagingPreflight ||
        _program == _NativeFixedProgram.sourceOnlyDiagnostics) {
      final admission = _stagingAdmission;
      if (admission == null) {
        throw StateError('Original staging purpose is not admitted.');
      }
      admission.verify(this);
      return;
    }
    final continuity = _continuity;
    if (continuity == null) {
      throw StateError('Workspace program execution is not admitted.');
    }
    continuity.verify(this);
  }

  int invoke(Pointer<Int32> pidSlot) {
    if (_disposed || entered) {
      throw StateError('Fixed native call unavailable.');
    }
    _requireInvocationAdmission();
    _verify();
    if (!_setup.descriptorsInstalled ||
        pidSlot.address == 0 ||
        pidSlot.value != 0) {
      throw StateError('Fixed native publication prerequisites missing.');
    }
    final actions = _setup._actions!, attrs = _setup._attrs!;
    actions.verifyLive();
    attrs.verifyLive();
    entered =
        true; // Before entering native code, never infer missing PID absence.
    return _SpawnNative.spawn(
      pidSlot,
      _python,
      actions.slot,
      attrs.slot,
      _argv,
      _environment,
    );
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    for (final pointer in _allocations.reversed) {
      _Stamp._free(pointer);
    }
    _allocations.clear();
  }
}

/// Pure supplied-result parsing. Completion proves neither child settlement nor
/// native ownership; the original invocation must establish those separately.
@visibleForTesting
final class ImportedLinkedDartNativeSdkResultFrame {
  ImportedLinkedDartNativeSdkResultFrame.forTesting({
    required ImportedLinkedDartDiagnosticsRequest request,
    required ImportedLinkedDartWorkspaceLaunch launch,
    required int childPid,
  }) : this._(request, launch, childPid);

  ImportedLinkedDartNativeSdkResultFrame._(
    this._request,
    ImportedLinkedDartWorkspaceLaunch launch,
    int childPid,
  ) : _binding = Map.unmodifiable({
        'version': 1,
        'scope': 'asg-linked-workspace-sdk-review-result',
        'child_pid': childPid,
        'nonce': launch.nonce,
        'context_sha256': sha256
            .convert(utf8.encode(launch.contextJson))
            .toString(),
        'request_sha256': launch.requestDigest,
        'sdk_review_request_sha256': _request.sdkReviewRequest.digest,
      }) {
    if (childPid <= 1 ||
        childPid > 0x7fffffff ||
        launch.requestDigest != _request.digest) {
      throw const FormatException('Invalid SDK result expectation.');
    }
  }

  static const byteLimit = 32768;
  final ImportedLinkedDartDiagnosticsRequest _request;
  final Map<String, Object> _binding;
  final List<int> _bytes = [];
  bool _failed = false, _finished = false;
  ImportedLinkedDartSdkReviewObservation? _observation;
  bool get complete => !_failed && _finished && _observation != null;
  bool get authorizesExecution => false;
  bool get establishesOwnership => false;

  ImportedLinkedDartSdkReviewObservation get observation {
    if (!complete) throw StateError('SDK result is not complete.');
    return _observation!;
  }

  void add(List<int> chunk) {
    if (_failed || _finished) {
      _failed = true;
      _observation = null;
      throw StateError('SDK result is no longer writable.');
    }
    if (chunk.length > byteLimit - _bytes.length ||
        chunk.any((byte) => byte < 0 || byte > 255)) {
      _reject();
    }
    for (final byte in chunk) {
      if (_bytes.isNotEmpty && _bytes.last == 10) _reject();
      _bytes.add(byte);
    }
  }

  void finish() {
    if (_failed || _finished) _reject();
    _finished = true; // Before decoding; a failed attempt cannot be retried.
    try {
      if (_bytes.isEmpty || _bytes.last != 10) _reject();
      final raw = utf8.decode(_bytes.sublist(0, _bytes.length - 1));
      rejectDuplicateJsonMembers(raw);
      final data = jsonDecode(raw);
      if (data is! Map<String, dynamic> ||
          jsonEncode(data) != raw ||
          data.keys.join('|') != [..._binding.keys, 'result'].join('|')) {
        _reject();
      }
      for (final entry in _binding.entries) {
        if (data[entry.key] != entry.value ||
            (entry.value is int && data[entry.key] is! int)) {
          _reject();
        }
      }
      final result = data['result'];
      if (result is! Map<String, dynamic>) _reject();
      _observation = ImportedLinkedDartSdkReviewObservation.fromJson(
        jsonEncode(result),
        request: _request.sdkReviewRequest,
      );
    } catch (_) {
      _reject();
    }
  }

  Never _reject() {
    _failed = true;
    _observation = null;
    throw const FormatException('SDK result frame is invalid or incomplete.');
  }
}

/// Supplied selected-file data only; original native settlement and retirement
/// remain separate mandatory gates before the host exposes this observation.
@visibleForTesting
final class ImportedLinkedDartNativeDiagnosticsResultFrame {
  ImportedLinkedDartNativeDiagnosticsResultFrame.forTesting({
    required ImportedLinkedDartDiagnosticsRequest request,
    required ImportedLinkedDartWorkspaceLaunch launch,
    required int childPid,
  }) : this._(request, launch, childPid);

  ImportedLinkedDartNativeDiagnosticsResultFrame.sourceOnlyForTesting({
    required ImportedLinkedDartDiagnosticsRequest request,
    required ImportedLinkedDartWorkspaceLaunch launch,
    required int childPid,
  }) : this._(request, launch, childPid, sourceOnly: true);

  ImportedLinkedDartNativeDiagnosticsResultFrame._(
    this._request,
    ImportedLinkedDartWorkspaceLaunch launch,
    int childPid, {
    bool sourceOnly = false,
  }) : _binding = Map.unmodifiable({
         'version': 1,
         'scope': sourceOnly
             ? 'asg-linked-source-only-diagnostics-result'
             : 'asg-linked-staging-diagnostics-result',
         'child_pid': childPid,
         'nonce': launch.nonce,
         'context_sha256': sha256
             .convert(utf8.encode(launch.contextJson))
             .toString(),
         'request_sha256': launch.requestDigest,
         'staged': true,
         'retired': true,
         'source_files': sourceOnly
             ? 1
             : (_request.supportManifest?.files.length ?? -1) + 1,
         'source_bytes': sourceOnly
             ? utf8.encode(_request.replacement).length
             : _request.supportManifest?.aggregateBytes ?? -1,
         'publisher_checked': true,
         'components': 2,
         'shutdown_completed': true,
       }) {
    if (childPid <= 1 ||
        childPid > 0x7fffffff ||
        launch.requestDigest != _request.digest ||
        (sourceOnly
            ? _request.supportManifest != null
            : _request.supportManifest == null)) {
      throw const FormatException('Invalid Selected-file result expectation.');
    }
    if (sourceOnly) {
      final context = jsonDecode(launch.contextJson) as Map<String, dynamic>;
      if (context['version'] != 4 ||
          context['scope'] !=
              'imported-linked-dart-source-only-staging-launch') {
        throw const FormatException('Invalid source-only result purpose.');
      }
    }
  }

  static const byteLimit = 34816; // 32KiB typed record plus bounded envelope.
  final ImportedLinkedDartDiagnosticsRequest _request;
  final Map<String, Object> _binding;
  final List<int> _bytes = [];
  bool _failed = false, _finished = false;
  ImportedLinkedDartDiagnosticsObservation? _observation;
  bool get complete => !_failed && _finished && _observation != null;
  bool get authorizesExecution => false;
  bool get establishesOwnership => false;

  ImportedLinkedDartDiagnosticsObservation get observation {
    if (!complete) throw StateError('Selected-file result is not complete.');
    return _observation!;
  }

  void add(List<int> chunk) {
    if (_failed || _finished) {
      _failed = true;
      _observation = null;
      throw StateError('Selected-file result is no longer writable.');
    }
    if (chunk.length > byteLimit - _bytes.length ||
        chunk.any((byte) => byte < 0 || byte > 255)) {
      _reject();
    }
    for (final byte in chunk) {
      if (_bytes.isNotEmpty && _bytes.last == 10) _reject();
      _bytes.add(byte);
    }
  }

  void finish() {
    if (_failed || _finished) _reject();
    _finished = true; // Before decoding; a failed attempt cannot be retried.
    try {
      if (_bytes.isEmpty || _bytes.last != 10) _reject();
      final raw = utf8.decode(_bytes.sublist(0, _bytes.length - 1));
      rejectDuplicateJsonMembers(raw);
      final data = jsonDecode(raw);
      if (data is! Map<String, dynamic> ||
          jsonEncode(data) != raw ||
          data.keys.join('|') != [..._binding.keys, 'result'].join('|')) {
        _reject();
      }
      for (final entry in _binding.entries) {
        if (data[entry.key] != entry.value ||
            (entry.value is int && data[entry.key] is! int)) {
          _reject();
        }
      }
      final result = data['result'];
      if (result is! Map<String, dynamic>) _reject();
      final rows = result['diagnostics'];
      if (rows is! List || utf8.encode(jsonEncode(rows)).length > 16384) {
        _reject();
      }
      _observation = ImportedLinkedDartDiagnosticsObservation.fromJson(
        jsonEncode(result),
        request: _request,
      );
      if (!_observation!.completed) _reject();
    } catch (_) {
      _reject();
    }
  }

  Never _reject() {
    _failed = true;
    _observation = null;
    throw const FormatException(
      'Selected-file result frame is invalid or incomplete.',
    );
  }
}

/// Bounded byte-exact framing for the fixed metadata response. This parser does
/// no I/O and cannot establish child identity, exit or execution authority.
@visibleForTesting
final class ImportedLinkedDartNativeMetadataFrame {
  ImportedLinkedDartNativeMetadataFrame.forTesting(String expected)
    : this._(expected);

  ImportedLinkedDartNativeMetadataFrame._(
    String expected, [
    this._byteLimit = 1024,
  ]) : _expected = List.unmodifiable(utf8.encode(expected)) {
    if (!const {1024, 2048}.contains(_byteLimit) ||
        _expected.isEmpty ||
        _expected.length > _byteLimit ||
        _expected.last != 10 ||
        _expected.take(_expected.length - 1).contains(10)) {
      throw const FormatException(
        'Invalid fixed metadata response expectation.',
      );
    }
  }

  final List<int> _expected;
  final int _byteLimit;
  int _received = 0;
  bool _failed = false, _finished = false;
  bool get complete => !_failed && _received == _expected.length;

  void add(List<int> chunk) {
    if (_failed || _finished) {
      _failed = true;
      throw StateError('Fixed metadata frame is no longer writable.');
    }
    if (chunk.length > _byteLimit - _received) {
      _reject();
    }
    for (final byte in chunk) {
      if (_received >= _expected.length || byte != _expected[_received]) {
        _reject();
      }
      _received++;
    }
  }

  void finish() {
    if (_failed || _finished || !complete) {
      _reject();
    }
    _finished = true;
  }

  Never _reject() {
    _failed = true;
    throw const FormatException(
      'Fixed metadata response differs or is incomplete.',
    );
  }
}

/// Byte-exact publication receipt framing only. The supplied stamps must be
/// independently observed through the current parent's owned native handles.
/// Successful parsing never establishes child ownership, source closure, exit,
/// creator provenance or permission to construct an SDK/workspace grant.
@visibleForTesting
final class ImportedLinkedDartNativePublicationFrame {
  ImportedLinkedDartNativePublicationFrame.forTesting({
    required ImportedLinkedDartWorkspaceLaunch launch,
    required int childPid,
    required List<int> transport,
    required List<int> workspace,
    required List<int> session,
  }) : this._(launch, childPid, transport, workspace, session);

  ImportedLinkedDartNativePublicationFrame._(
    ImportedLinkedDartWorkspaceLaunch launch,
    int childPid,
    List<int> transport,
    List<int> workspace,
    List<int> session,
  ) : _frame = ImportedLinkedDartNativeMetadataFrame._(
        _expectation(launch, childPid, transport, workspace, session),
      );

  /// Pure supplied Darwin-stat comparison fixture; never grants ownership.
  static bool statMatchesForTesting(Uint8List before, Uint8List after) =>
      _Stamp._decodeBytes(ByteData.sublistView(before))
          .sameFile(_Stamp._decodeBytes(ByteData.sublistView(after)));

  /// Immutable field order shared with the fixed child's Python stat witness.
  /// Decoding supplied bytes creates no ownership or execution authority.
  static List<int> statObservationForTesting(Uint8List bytes) =>
      _Stamp._decodeBytes(ByteData.sublistView(bytes)).publicationObservation;

  final ImportedLinkedDartNativeMetadataFrame _frame;
  bool get complete => _frame.complete;
  bool get authorizesExecution => false;
  bool get establishesOwnership => false;
  void add(List<int> chunk) => _frame.add(chunk);
  void finish() => _frame.finish();

  static String _expectation(
    ImportedLinkedDartWorkspaceLaunch launch,
    int childPid,
    List<int> transport,
    List<int> workspace,
    List<int> session,
  ) {
    void require(bool value) {
      if (!value) {
        throw const FormatException('Invalid publication receipt expectation.');
      }
    }

    for (final stamp in [transport, workspace, session]) {
      require(
        stamp.length == 9,
      ); // Refuse unbounded observations before copying.
    }
    final c = jsonDecode(launch.contextJson) as Map<String, dynamic>;
    final t = List<int>.unmodifiable(transport);
    final w = List<int>.unmodifiable(workspace);
    final s = List<int>.unmodifiable(session);
    for (final stamp in [t, w, s]) {
      require(stamp.length == 9);
      require(stamp.every((value) => value >= 0) && stamp[1] > 0);
    }
    require(childPid > 1 && childPid <= 0x7fffffff);
    require(
      c['version'] == 2 &&
          c['scope'] == 'imported-linked-dart-workspace-launch',
    );
    require(t[0] == c['device'] && t[1] == c['inode']);
    require(w[0] == c['workspace_device'] && w[1] == c['workspace_inode']);
    require(t[0] != w[0] || t[1] != w[1]);
    require(t[2] == 0x41c0 && w[2] == 0x41c0 && t[3] > 0 && w[3] > 0);
    require(s[0] == t[0] && s[2] == 0x8180 && s[3] == 1);
    require(s[1] != t[1] && (s[0] != w[0] || s[1] != w[1]));
    require(s[4] == childPid.toString().length);
    require(t[7] == w[7] && s[7] == t[7] && t[8] == w[8] && s[8] == t[8]);
    return '${jsonEncode({'version': 1, 'scope': 'asg-linked-workspace-publication-probe', 'child_pid': childPid, 'nonce': launch.nonce, 'context_sha256': sha256.convert(utf8.encode(launch.contextJson)).toString(), 'transport': t, 'workspace': w, 'session': s, 'captured_files': 5})}\n';
  }
}

/// Supplied-record validation only. These phases are fixed app catalogs, never
/// a filename allowlist restored from a child receipt or saved request.
@visibleForTesting
enum ImportedLinkedDartNativeCatalogShape {
  workspaceEmpty,
  sealed,
  pending,
  linked,
  published,
}

/// Bounded Darwin dirent framing; performs no native calls. The future scanner
/// owner must independently retain its current original parent/stream and prove
/// retirement. A returned retirement callback is not ownership or an SDK grant.
@visibleForTesting
final class ImportedLinkedDartNativeCatalogFrame {
  ImportedLinkedDartNativeCatalogFrame.forTesting(
    ImportedLinkedDartNativeCatalogShape shape,
  ) : this._(shape);
  ImportedLinkedDartNativeCatalogFrame._(
    ImportedLinkedDartNativeCatalogShape shape,
  ) : _expected = Set.unmodifiable([
        if (shape != ImportedLinkedDartNativeCatalogShape.workspaceEmpty) ...[
          ...ImportedLinkedDartBootstrapLaunch.names,
          'request.json',
          if (shape == ImportedLinkedDartNativeCatalogShape.pending ||
              shape == ImportedLinkedDartNativeCatalogShape.linked)
            'sdk-session.pending',
          if (shape == ImportedLinkedDartNativeCatalogShape.linked ||
              shape == ImportedLinkedDartNativeCatalogShape.published)
            'sdk-session',
        ],
      ]);

  /// Supplied profile labels alone never authorize opening a native scanner.
  static bool filesystemAdmittedForTesting(Uint8List bytes) =>
      _NativeCatalogFilesystem._decode(ByteData.sublistView(bytes)).admitted;

  final Set<String> _expected;
  bool _attempted = false, _active = false, _failed = false, _complete = false;
  bool _retirementAttempted = false, _retirementReturned = false;
  int _records = 0;
  Set<String>? _observed;
  bool get complete => _complete && !_failed;
  bool get establishesOwnership => false;
  bool get authorizesExecution => false;
  bool get retirementAttempted => _retirementAttempted;
  bool get retirementReturned => _retirementReturned;
  int get observedRecords => _records;
  Set<String> get names {
    if (!complete) throw StateError('Native catalog is incomplete.');
    return _observed!;
  }

  static (String, int) _entry(Uint8List bytes) {
    if (bytes.length < 22 || bytes.length > 1048) {
      throw const FormatException('Invalid native directory record size.');
    }
    final data = ByteData.sublistView(bytes);
    final recordLength = data.getUint16(16, Endian.host),
        nameLength = data.getUint16(18, Endian.host);
    if (recordLength != bytes.length ||
        nameLength == 0 ||
        nameLength > 128 ||
        21 + nameLength >= recordLength ||
        data.getUint64(0, Endian.host) == 0 ||
        bytes[21 + nameLength] != 0) {
      throw const FormatException('Invalid native directory record.');
    }
    final nameBytes = bytes.sublist(21, 21 + nameLength);
    if (nameBytes.any((byte) => byte < 32 || byte > 126) ||
        nameBytes.contains(47)) {
      throw const FormatException('Invalid fixed native directory name.');
    }
    return (String.fromCharCodes(nameBytes), bytes[20]);
  }

  void consumeForTesting(
    Iterable<Uint8List> entries, {
    required void Function() check,
    required void Function() retire,
  }) => _consume(entries, check, retire);

  void _consume(
    Iterable<Uint8List> entries,
    void Function() check,
    void Function() retire,
  ) {
    if (_attempted) {
      if (_active) _failed = true;
      throw StateError('Native catalog attempt already consumed.');
    }
    _attempted = true;
    _active = true;
    void fence() {
      check();
      if (_failed) {
        throw StateError('Native catalog reentry invalidated observation.');
      }
    }

    try {
      final seen = <String>{}, dots = <String>{};
      try {
        fence();
        final iterator = entries.iterator;
        fence();
        while (true) {
          fence();
          final next = iterator.moveNext();
          fence();
          if (!next) break;
          _records++;
          // At most two distinct dot entries plus the fixed planned names.
          // Observe one overflow record only to refuse it before decoding.
          if (_records > _expected.length + 2) {
            throw const FormatException(
              'Native catalog record bound exceeded.',
            );
          }
          final (name, type) = _entry(iterator.current);
          fence();
          if (name == '.' || name == '..') {
            if (type != 4 || !dots.add(name)) {
              throw const FormatException('Invalid repeated native dot entry.');
            }
          } else if (type != 8 ||
              !_expected.contains(name) ||
              !seen.add(name)) {
            throw const FormatException('Unexpected native catalog entry.');
          }
        }
        if (seen.length != _expected.length || !seen.containsAll(_expected)) {
          throw const FormatException('Native catalog entry missing.');
        }
        fence();
      } finally {
        _retirementAttempted =
            true; // Before the owner's fallible close acknowledgement.
        retire();
        _retirementReturned = true;
      }
      fence(); // Stop/reentry during retirement cannot report successful observation.
      _observed = Set.unmodifiable(seen);
      _complete = true;
    } catch (_) {
      _failed = true;
      rethrow;
    } finally {
      _active = false;
    }
  }
}

// A current kernel observation is required before any future fdopendir call.
// The supplied-byte fixture does not grant native stream or filesystem ownership.
final class _NativeCatalogFilesystem {
  _NativeCatalogFilesystem(
    this.name,
    this.flags,
    this.type,
    this.fsidA,
    this.fsidB,
  );
  final String name;
  final int flags, type, fsidA, fsidB;
  bool get admitted =>
      name == 'apfs' &&
      type > 0 &&
      (fsidA != 0 || fsidB != 0) &&
      flags & 0x1000 != 0 &&
      flags & 0x20 == 0; // MNT_LOCAL, never MNT_UNION.
  bool sameFilesystem(_NativeCatalogFilesystem other) =>
      name == other.name &&
      flags == other.flags &&
      type == other.type &&
      fsidA == other.fsidA &&
      fsidB == other.fsidB;
  static final _fstatfs = _Stamp._lib
      .lookupFunction<
        Int32 Function(Int32, Pointer<Void>),
        int Function(int, Pointer<Void>)
      >(Abi.current() == Abi.macosArm64 ? 'fstatfs' : r'fstatfs$INODE64');
  static _NativeCatalogFilesystem read(int ownedFd) {
    if (!_Stamp.supported) {
      throw const FileSystemException('Unsupported catalog filesystem ABI.');
    }
    final buffer = _Stamp._allocate(2168);
    if (buffer.address == 0) {
      throw const FileSystemException('Catalog filesystem buffer unavailable.');
    }
    try {
      if (_fstatfs(ownedFd, buffer) != 0) {
        throw const FileSystemException(
          'Catalog filesystem observation unavailable.',
        );
      }
      return _decode(
        ByteData.sublistView(buffer.cast<Uint8>().asTypedList(2168)),
      );
    } finally {
      _Stamp._free(buffer);
    }
  }

  static _NativeCatalogFilesystem _decode(ByteData data) {
    if (data.lengthInBytes != 2168) {
      throw const FormatException(
        'Invalid Darwin filesystem observation size.',
      );
    }
    final nameBytes = [for (var i = 72; i < 88; i++) data.getUint8(i)];
    final end = nameBytes.indexOf(0);
    if (end <= 0 ||
        nameBytes.take(end).any((byte) => byte < 33 || byte > 126)) {
      throw const FormatException('Invalid Darwin filesystem type.');
    }
    return _NativeCatalogFilesystem(
      String.fromCharCodes(nameBytes.take(end)),
      data.getUint32(64, Endian.host),
      data.getUint32(60, Endian.host),
      data.getInt32(48, Endian.host),
      data.getInt32(52, Endian.host),
    );
  }
}

// A fresh openat(".") description avoids sharing a directory cursor or status
// flags with the original parent. Stream transfer requires filesystem admission.
final class _NativeCatalogHandleAcquisition {
  _NativeCatalogHandleAcquisition(
    this.parent,
    this.expectedRoot,
    this.check,
    this.afterWitness,
    this.afterStream,
    this.afterRecord,
  );
  final _NativeWorkspaceParentHandle parent;
  final _Stamp expectedRoot;
  final void Function() check;
  final void Function()? afterWitness, afterStream, afterRecord;
  _NativeTransportFD? _source;
  bool _attempted = false,
      _entered = false,
      _returned = false,
      _retirementAttempted = false;
  int? _nativeFD;
  Pointer<Void>? _stream;
  ImportedLinkedDartNativeCatalogFrame? _catalog;
  Set<String> get catalogNames => _catalog!.names;
  int Function(Pointer<Void>)? _closeStream;
  bool _streamEntered = false, _streamReturned = false;
  bool get streamTransferred => _streamReturned && _stream?.address != 0;
  static final _fdopendir = _Stamp._lib
      .lookupFunction<
        Pointer<Void> Function(Int32),
        Pointer<Void> Function(int)
      >(Abi.current() == Abi.macosArm64 ? 'fdopendir' : r'fdopendir$INODE64');
  static final _readdir = _Stamp._lib
      .lookupFunction<
        Pointer<Uint8> Function(Pointer<Void>),
        Pointer<Uint8> Function(Pointer<Void>)
      >(Abi.current() == Abi.macosArm64 ? 'readdir' : r'readdir$INODE64');
  static final _closedir = _Stamp._lib
      .lookupFunction<
        Int32 Function(Pointer<Void>),
        int Function(Pointer<Void>)
      >('closedir');
  bool succeeded = false;
  bool _invalidated = false;
  void invalidate() {
    _invalidated = true;
  }

  bool get cleanupConfirmed =>
      !_entered || (_returned && (_nativeFD! < 0 || _source?.closed == true));
  void run() {
    if (_attempted) {
      throw StateError('Catalog handle acquisition already consumed.');
    }
    _attempted = true;
    try {
      check();
      parent.verify();
      final original = _Stamp.tryDescriptor(parent.fd);
      final parentStatus = _SpawnNative.statusFlags(parent.fd, 3);
      if (original == null ||
          !expectedRoot.sameFile(original) ||
          parentStatus < 0 ||
          parentStatus & 4 != 0) {
        throw StateError('Original catalog parent changed.');
      }
      final profile = _NativeCatalogFilesystem.read(parent.fd);
      if (!profile.admitted) {
        throw StateError('Catalog filesystem not admitted.');
      }
      check();
      _TransportNative.openCurrentDirectoryAt(
        parent.fd,
        () {
          _entered = true;
        },
        (fd) {
          _nativeFD = fd;
          _returned = true; // Native return BEFORE allocation/first fstat.
          if (fd >= 0) _source = _NativeTransportFD(fd);
        },
      );
      final source = _source;
      if (source == null || source.fd == parent.fd) {
        throw StateError('Independent catalog handle unavailable.');
      }
      source.identity = _Stamp.tryDescriptor(source.fd);
      final stamp = source.identity,
          status = _SpawnNative.statusFlags(source.fd, 3),
          flags = _TransportNative.flags(source.fd);
      if (stamp == null ||
          !expectedRoot.sameFile(stamp) ||
          status < 0 ||
          status & 3 != 0 ||
          status & 4 == 0 ||
          flags < 0 ||
          flags & 1 == 0) {
        throw StateError('Independent catalog handle changed.');
      }
      final current = _NativeCatalogFilesystem.read(source.fd);
      if (!current.admitted || !profile.sameFilesystem(current)) {
        throw StateError('Catalog filesystem changed.');
      }
      afterWitness
          ?.call(); // No raw descriptor is lent to this trusted fault seam.
      if (_invalidated) {
        throw StateError('Catalog acquisition was reentered.');
      }
      check();
      parent.verify();
      final after = _Stamp.tryDescriptor(source.fd);
      final afterStatus = _SpawnNative.statusFlags(source.fd, 3);
      final afterFlags = _TransportNative.flags(source.fd);
      if (_SpawnNative.statusFlags(parent.fd, 3) != parentStatus ||
          after == null ||
          !expectedRoot.sameFile(after) ||
          afterStatus < 0 ||
          afterStatus & 3 != 0 ||
          afterStatus & 4 == 0 ||
          afterFlags < 0 ||
          afterFlags & 1 == 0) {
        throw StateError('Original catalog status or witness changed.');
      }
      // Resolve retirement before entering libc. NULL preserves caller ownership.
      final openStream = _fdopendir;
      _closeStream = _closedir;
      _streamEntered = true;
      _stream = openStream(source.fd);
      _streamReturned =
          true; // Record transfer before any fallible observation.
      if (_stream!.address == 0) {
        throw StateError('Catalog stream unavailable.');
      }
      afterStream?.call();
      if (_invalidated) {
        throw StateError('Catalog stream was reentered.');
      }
      check();
      final frame = ImportedLinkedDartNativeCatalogFrame._(
        ImportedLinkedDartNativeCatalogShape.sealed,
      );
      _catalog = frame;
      frame._consume(_entries(), _checkObservation, retire);
    } finally {
      retire();
    }
    succeeded = cleanupConfirmed;
  }

  void _checkObservation() {
    check();
    if (_invalidated) {
      throw StateError('Catalog observation was reentered.');
    }
  }

  Iterable<Uint8List> _entries() sync* {
    // libc owns each returned record only until the next readdir. Copy one
    // bounded record at a time; CatalogFrame limits delivered records only.
    // libc can skip zero-inode/whiteout records internally. This fixture-only
    // bridge is not admitted for child-mutable or hostile catalogs.
    final read = _readdir;
    while (true) {
      check();
      if (_invalidated || !streamTransferred || _retirementAttempted) {
        throw StateError('Catalog stream no longer current.');
      }
      final error = _Stamp._errno();
      error.value = 0;
      final record = read(_stream!);
      final code = error.value; // Before any other native call or callback.
      check();
      if (record.address == 0) {
        if (code != 0) throw StateError('Catalog native read failed.');
        return;
      }
      final header = ByteData.sublistView(record.asTypedList(22));
      final length = header.getUint16(16, Endian.host);
      if (length < 22 || length > 1048) {
        throw const FormatException('Catalog native record size invalid.');
      }
      final bytes = Uint8List.fromList(record.asTypedList(length));
      afterRecord?.call();
      _checkObservation();
      yield bytes;
    }
  }

  void retire() {
    if (cleanupConfirmed) return;
    if (_retirementAttempted) {
      throw StateError('Catalog handle retirement unknown.');
    }
    _retirementAttempted =
        true; // Never re-observe/retry a possibly retired integer.
    final source = _source;
    if (source == null) throw StateError('Catalog native return unknown.');
    if (_streamEntered && !_streamReturned) {
      throw StateError('Catalog stream transfer unknown.');
    }
    if (streamTransferred) {
      final identity = _Stamp.tryDescriptor(source.fd);
      if (identity == null || !source.identity!.sameIdentity(identity)) {
        throw StateError('Catalog stream descriptor changed.');
      }
      // Never close the transferred integer directly or retry a freed DIR.
      source.closeAttempted = true;
      final code = _closeStream!(_stream!);
      final absent = _Stamp.tryDescriptor(source.fd) == null;
      if (code == 0 && absent) source.closed = true;
      if (!source.closed) {
        throw StateError('Catalog stream retirement unknown.');
      }
    } else {
      source.closeKnown();
    }
  }
}

/// Private fixed-child owner. The result is observed separately from physical
/// settlement so a throwing/unawaited callback cannot retire live resources.
final class _NativeFixedMetadataProbe {
  _NativeFixedMetadataProbe(
    this.request,
    this.issuer,
    this.setup,
    this.pipes,
    this.createCall,
    this.checkOwner,
    this.context,
    this.afterPublication,
    this.afterGroup,
    this.afterFrame,
    this.clockForTesting,
  ) {
    // Retain an error observer even when the trusted test caller forgets await.
    unawaited(
      _result.future.then<void>((_) {}, onError: (Object _, StackTrace _) {}),
    );
  }
  final ImportedLinkedDartDiagnosticsRequest request;
  final Object issuer;
  final ImportedLinkedDartSpawnSetup setup;
  final ImportedLinkedDartOwnedPipes pipes;
  final _NativeFixedCall Function() createCall;
  final void Function() checkOwner;
  final String context;
  final void Function()? afterPublication, afterGroup, afterFrame;
  final Duration Function()? clockForTesting;
  Duration? _lastElapsed;
  final _result = Completer<void>(), _done = Completer<void>();
  final _watch = Stopwatch();
  bool _started = false, _stopped = false, succeeded = false;
  _NativeFixedCall? _call;
  ImportedLinkedDartSpawnPublication? _publication;
  Future<void> get settled => _done.future;
  Future<void> get result => _result.future;
  bool get processSettled =>
      _call?.entered != true ||
      (_publication != null &&
          _publication!.processSettled &&
          !_publication!.ownershipUnknown);

  void stop() {
    _stopped = true;
    _publication?.stop();
  }

  void _check() {
    final elapsed = clockForTesting?.call() ?? _watch.elapsed;
    if (elapsed < Duration.zero ||
        (_lastElapsed != null && elapsed < _lastElapsed!)) {
      throw StateError('Fixed metadata probe clock moved backwards.');
    }
    _lastElapsed = elapsed;
    if (_stopped || elapsed >= const Duration(seconds: 5)) {
      throw StateError('Fixed metadata probe stopped or timed out.');
    }
    checkOwner();
  }

  Future<void> run() {
    if (_started) throw StateError('Fixed metadata probe already attempted.');
    _started = true;
    _watch.start();
    unawaited(
      _execute()
          .then<void>(
            (_) => _result.complete(),
            onError: (Object error, StackTrace stack) =>
                _result.completeError(error, stack),
          )
          .whenComplete(() => _done.complete()),
    );
    return result;
  }

  Future<void> _pause() async {
    _check();
    await Future<void>.delayed(const Duration(milliseconds: 5));
    _check();
  }

  int _read(int index, Pointer<Uint8> buffer) {
    // EINTR is never an empty-output observation, especially after child exit.
    // Retry a fixed number of nonblocking calls without renewing the deadline.
    for (var interrupted = 0; interrupted < 8; interrupted++) {
      _check();
      final endpoint = pipes._endpoints[index];
      endpoint.verify(configured: true);
      final count = _TransportNative.read(endpoint.fd, buffer, 1025);
      final error = count < 0 ? _Stamp._errno().value : 0;
      if (count > 0) return count;
      if (count == -1 && error == 35) return -1; // EAGAIN only.
      if (count == -1 && error == 4) continue;
      throw StateError(
        'Fixed metadata pipe read failed or unexpectedly closed.',
      );
    }
    throw StateError('Fixed metadata pipe interruption bound exceeded.');
  }

  Future<void> _execute() async {
    Pointer<Uint8>? buffer;
    try {
      _check();
      final call = createCall();
      _call = call;
      final publication = ImportedLinkedDartSpawnPublication._(
        OriginalDartStagingRequest.linked(request),
        issuer,
        _check,
        call.invoke,
        _SpawnNative.waitPid,
        _SpawnNative.killPid,
        () => _Stamp._errno().value,
        afterPublication,
        null,
        null,
      );
      _publication = publication; // BEFORE entering the kernel.
      publication._parentStart(
        request: OriginalDartStagingRequest.linked(request),
        issuer: issuer,
      );
      _check();
      final child = publication._publishedPid!;
      publication._attempt.observeGroup(
        childPid: child,
        observedGroup: _SpawnNative.getGroup(child),
      );
      afterGroup?.call();
      _check();
      final c = jsonDecode(context) as Map<String, dynamic>;
      final frame = ImportedLinkedDartNativeMetadataFrame._(
        '${jsonEncode({
          'pid': child,
          'group': child,
          'workspace_device': c['workspace_device'],
          'workspace_inode': c['workspace_inode'],
          'device': c['device'],
          'inode': c['inode'],
          'request_sha256': c['request_sha256'],
          'nonce': c['nonce'],
          'fds': [90, 91],
          'version': [3, 12],
        })}\n',
      );
      buffer = _Stamp._allocate(1025).cast<Uint8>();
      if (buffer.address == 0) {
        throw StateError('Metadata response buffer unavailable.');
      }
      while (!frame.complete) {
        final count = _read(2, buffer);
        if (count > 0) frame.add(buffer.asTypedList(count));
        if (_read(4, buffer) > 0) {
          throw StateError('Unexpected fixed child stderr.');
        }
        if (!frame.complete) await _pause();
      }
      frame.finish();
      afterFrame?.call();
      _check();
      // Current private child continuity only; this packet is not a grant that
      // any request/history reader may restore or use to execute project code.
      final release = utf8.encode(
        '${jsonEncode({'version': 1, 'scope': 'asg-linked-native-metadata-release', 'child_pid': child, 'request_sha256': c['request_sha256'], 'nonce': c['nonce'], 'workspace_device': c['workspace_device'], 'workspace_inode': c['workspace_inode'], 'device': c['device'], 'inode': c['inode']})}\n',
      );
      if (release.isEmpty || release.length > 1024) {
        throw StateError('Fixed metadata release exceeds its bound.');
      }
      buffer.asTypedList(release.length).setAll(0, release);
      var sent = 0;
      while (sent < release.length) {
        _check();
        final input = pipes._endpoints[1];
        input.verify(configured: true);
        final count = _TransportNative.write(
          input.fd,
          buffer + sent,
          release.length - sent,
        );
        final error = count < 0 ? _Stamp._errno().value : 0;
        if (count > 0 && count <= release.length - sent) {
          sent += count;
          continue;
        }
        if (count != -1 || error != 35 && error != 4) {
          throw StateError('Fixed metadata input failed.');
        }
        await _pause();
      }
      int? status;
      while ((status = publication._ops!.pollExit(child)) == null) {
        if (_read(2, buffer) > 0 || _read(4, buffer) > 0) {
          throw StateError('Unexpected trailing metadata output.');
        }
        await _pause();
      }
      _check();
      if (status != 0 || _read(2, buffer) > 0 || _read(4, buffer) > 0) {
        throw StateError('Fixed metadata child did not finish cleanly.');
      }
      // Parent retains source writers until preparation retires them. EAGAIN
      // here proves no extra buffered bytes, not EOF or descendant settlement.
      succeeded = true;
    } finally {
      try {
        await _publication?.settle(); // Independent bounded exact-child reaper.
      } finally {
        succeeded = succeeded && processSettled;
        if (buffer != null && buffer.address != 0) _Stamp._free(buffer.cast());
        _call?.dispose();
      }
    }
  }
}

/// Pure narrow-profile decoder for supplied Darwin bulk attribute buffers.
/// No native call, EOF, ownership, or execution authority follows from decoding.
@visibleForTesting
final class ImportedLinkedDartNativeBulkCatalog {
  static List<(String, int)> decodeForTesting(Uint8List bytes, int count) {
    if (bytes.isEmpty || bytes.length > 4096 || count < 0 || count > 8) {
      throw const FormatException('Invalid bulk catalog bounds.');
    }
    final data = ByteData.sublistView(bytes);
    final names = <String>{};
    final entries = <(String, int)>[];
    var cursor = 0;
    for (var index = 0; index < count; index++) {
      if (bytes.length - cursor < 36) {
        throw const FormatException('Truncated bulk catalog header.');
      }
      final length = data.getUint32(cursor, Endian.host);
      final offset = data.getInt32(cursor + 24, Endian.host);
      final nameLength = data.getUint32(cursor + 28, Endian.host);
      final type = data.getUint32(cursor + 32, Endian.host);
      // Returned-attributes comes first, then name reference and object type.
      // Admit exactly the requested name/type profile, never missing fields.
      if (length < 40 ||
          length > 168 ||
          length % 4 != 0 ||
          length > bytes.length - cursor ||
          offset != 12 ||
          nameLength < 2 ||
          nameLength > 129 ||
          (length != ((36 + nameLength + 3) ~/ 4) * 4 &&
              length != ((36 + nameLength + 7) ~/ 8) * 8) ||
          data.getUint32(cursor + 4, Endian.host) != 0x80000009 ||
          [
            8,
            12,
            16,
            20,
          ].any((at) => data.getUint32(cursor + at, Endian.host) != 0) ||
          (type != 1 && type != 2)) {
        throw const FormatException(
          'Invalid bulk catalog profile or reference.',
        );
      }
      final start = cursor + 24 + offset;
      final end = start + nameLength - 1;
      if (bytes[end] != 0 ||
          bytes.sublist(start, end).any((b) => b < 32 || b > 126 || b == 47) ||
          bytes.sublist(end + 1, cursor + length).any((b) => b != 0)) {
        throw const FormatException('Invalid bulk catalog name or padding.');
      }
      final name = String.fromCharCodes(bytes.sublist(start, end));
      if (!names.add(name)) {
        throw const FormatException('Duplicate bulk catalog name.');
      }
      entries.add((name, type));
      cursor += length;
    }
    if (bytes.sublist(cursor).any((byte) => byte != 0)) {
      throw const FormatException('Unexpected bulk catalog trailing bytes.');
    }
    return List.unmodifiable(entries);
  }
}

/// Typed immutable context only. Supplied witnesses cannot establish native
/// ownership or authorize launch; the eventual owner must pin current handles.
@visibleForTesting
final class ImportedLinkedDartCatalogObserverLaunch {
  ImportedLinkedDartCatalogObserverLaunch._(this.contextJson);
  final String contextJson;
  bool get authorizesExecution => false;
  bool get establishesOwnership => false;

  factory ImportedLinkedDartCatalogObserverLaunch.forTesting({
    required ImportedLinkedDartWorkspaceLaunch launch,
    required List<int> transport,
    required List<int> workspace,
    required Duration remainingNativeBudget,
  }) => ImportedLinkedDartCatalogObserverLaunch._create(
    launch,
    transport,
    workspace,
    remainingNativeBudget,
  );

  factory ImportedLinkedDartCatalogObserverLaunch._create(
    ImportedLinkedDartWorkspaceLaunch launch,
    List<int> transport,
    List<int> workspace,
    Duration remainingNativeBudget,
  ) {
    void require(bool valid) {
      if (!valid) {
        throw const FormatException('Invalid catalog observer launch.');
      }
    }

    require(transport.length == 9 && workspace.length == 9);
    final t = List<int>.unmodifiable(transport),
        w = List<int>.unmodifiable(workspace);
    for (final row in [t, w]) {
      require(
        row.every((value) => value >= 0) &&
            row[1] > 0 &&
            row[2] == 0x41c0 &&
            row[3] > 0,
      );
    }
    final original = jsonDecode(launch.contextJson) as Map<String, dynamic>;
    require(
      original['version'] == 2 &&
          original['scope'] == 'imported-linked-dart-workspace-launch',
    );
    require(t[0] == original['device'] && t[1] == original['inode']);
    require(
      w[0] == original['workspace_device'] &&
          w[1] == original['workspace_inode'],
    );
    require((t[0] != w[0] || t[1] != w[1]) && t[7] == w[7] && t[8] == w[8]);
    final originalBudget = original['budget_ms'];
    require(originalBudget is int && originalBudget > 0);
    final budget = min(
      5000,
      min(remainingNativeBudget.inMilliseconds, originalBudget as int),
    );
    require(budget > 0);
    final context = jsonEncode({
      'version': 1,
      'scope': 'asg-linked-catalog-observer',
      'nonce': launch.nonce,
      'context_sha256': sha256
          .convert(utf8.encode(launch.contextJson))
          .toString(),
      'budget_ms': budget,
      'transport': t,
      'workspace': w,
    });
    require(utf8.encode(context).length <= 2048);
    return ImportedLinkedDartCatalogObserverLaunch._(context);
  }

  /// Fixed continuity packet only, not launch permission or a restored grant.
  String releaseForTesting(int observerPid) => _release(observerPid);
  String _release(int observerPid) {
    if (observerPid <= 1 || observerPid > 0x7fffffff || observerPid == pid) {
      throw const FormatException('Invalid original observer PID.');
    }
    final c = jsonDecode(contextJson) as Map<String, dynamic>;
    final packet =
        '${jsonEncode({'version': 1, 'scope': 'asg-linked-catalog-observer-release', 'observer_pid': observerPid, 'nonce': c['nonce'], 'observer_context_sha256': sha256.convert(utf8.encode(contextJson)).toString()})}\n';
    if (utf8.encode(packet).length > 1024) {
      throw const FormatException('Observer release bound exceeded.');
    }
    return packet;
  }

  /// Allocation/retirement only. The non-metadata native invoke gate stays closed.
  void verifyFixedArgumentsForTesting({
    required String python,
    required ImportedLinkedDartSpawnSetup setup,
    required void Function() check,
  }) {
    check();
    final call = _NativeFixedCall.catalogObserver(python, this, setup, check);
    try {
      call.verifyArguments();
    } finally {
      call.dispose();
    }
  }
}

/// Exact fixed-observer output framing only. The PID must come from the native
/// owner; parsing proves neither ownership, source closure, exit nor SDK access.
@visibleForTesting
final class ImportedLinkedDartCatalogObservationFrame {
  ImportedLinkedDartCatalogObservationFrame.forTesting({
    required ImportedLinkedDartCatalogObserverLaunch launch,
    required int observerPid,
  }) : this._(launch, observerPid);

  ImportedLinkedDartCatalogObservationFrame._(
    ImportedLinkedDartCatalogObserverLaunch launch,
    int observerPid,
  ) : _frame = ImportedLinkedDartNativeMetadataFrame._(
        _expectation(launch, observerPid),
      );
  final ImportedLinkedDartNativeMetadataFrame _frame;
  bool get complete => _frame.complete;
  bool get establishesOwnership => false;
  bool get establishesSourceClosure => false;
  bool get authorizesExecution => false;
  void add(List<int> chunk) => _frame.add(chunk);
  void finish() => _frame.finish();

  static String _expectation(
    ImportedLinkedDartCatalogObserverLaunch launch,
    int observerPid,
  ) {
    if (observerPid <= 1 || observerPid > 0x7fffffff || observerPid == pid) {
      throw const FormatException('Invalid original observer PID.');
    }
    final context = jsonDecode(launch.contextJson) as Map<String, dynamic>;
    final names = [
      ...ImportedLinkedDartBootstrapLaunch.names,
      'request.json',
      'sdk-session',
    ]..sort();
    return '${jsonEncode({'version': 1, 'scope': 'asg-linked-catalog-observation', 'observer_pid': observerPid, 'nonce': context['nonce'], 'context_sha256': context['context_sha256'], 'transport': context['transport'], 'workspace': context['workspace'], 'names': names, 'workspace_names': <String>[]})}\n';
  }
}

// Retained by the original parent owner BEFORE native pipe/setup actions. A
// future observer pump must use this same remaining budget after preparation.
final class _NativeObserverStartup {
  _NativeObserverStartup(this.limit, this.clock) {
    if (limit.inMilliseconds <= 0 || limit > const Duration(seconds: 5)) {
      throw StateError('Invalid original observer startup limit.');
    }
    _origin = _last = clock();
  }
  // The fixed analyzer operation includes SDK cloning and two publisher
  // checks. It consumes the original sealed operation budget, not a fresh
  // observer-startup interval; all ordinary observers retain the five-second cap.
  _NativeObserverStartup.analyzerHandshake(
    this.limit,
    _NativeObserverStartup original,
  ) : clock = original.clock {
    if (limit.inMilliseconds <= 0 || limit > const Duration(seconds: 30)) {
      throw StateError('Invalid original analyzer handshake limit.');
    }
    _origin = original._origin;
    _last = original._last;
  }
  final Duration limit;
  final Duration Function() clock;
  late final Duration _origin;
  late Duration _last;
  bool _attempted = false, _failed = false, _readingClock = false;

  Duration remaining() {
    if (_failed || _readingClock) {
      _failed = true;
      throw StateError('Observer startup clock unavailable.');
    }
    try {
      _readingClock = true;
      final now = clock();
      if (_failed || now < _last) {
        throw StateError('Observer startup clock changed.');
      }
      _last = now;
      final value = limit - (now - _origin);
      if (value.inMilliseconds <= 0) {
        throw StateError('Observer startup budget expired.');
      }
      return value;
    } catch (_) {
      _failed = true;
      rethrow;
    } finally {
      _readingClock = false;
    }
  }

  T prepare<T>(void Function() guard, T Function() build) {
    if (_attempted || _failed) {
      _failed = true;
      throw StateError('Observer startup already consumed.');
    }
    _attempted = true; // Before any fallible owner/clock/native observation.
    void fence() {
      guard();
      if (_failed) throw StateError('Observer startup invalidated.');
    }

    try {
      fence();
      remaining();
      fence();
      final result = build();
      fence();
      remaining();
      fence();
      return result;
    } catch (_) {
      _failed = true;
      rethrow;
    }
  }
}

/// Result collection only; trusted fixture callbacks are not native ownership.
/// The native owner must separately publish/verify/reap its original child and
/// settle failures. null reads mean EAGAIN, never EOF or process settlement.
@visibleForTesting
final class ImportedLinkedDartObserverResultPump {
  factory ImportedLinkedDartObserverResultPump.forTesting({
    required ImportedLinkedDartCatalogObserverLaunch launch,
    required int observerPid,
    required List<int>? Function() readStdout,
    required List<int>? Function() readStderr,
    required int? Function() pollExit,
    required void Function() checkOwner,
    required Duration Function() elapsed,
  }) => ImportedLinkedDartObserverResultPump._(
    launch,
    observerPid,
    _NativeObserverStartup(const Duration(seconds: 5), elapsed),
    readStdout,
    readStderr,
    pollExit,
    checkOwner,
  );
  ImportedLinkedDartObserverResultPump._(
    ImportedLinkedDartCatalogObserverLaunch launch,
    int observerPid,
    this._startup,
    this._stdout,
    this._stderr,
    this._poll,
    this._checkOwner,
  ) : _frame = ImportedLinkedDartCatalogObservationFrame._(launch, observerPid);
  final _NativeObserverStartup _startup;
  final ImportedLinkedDartCatalogObservationFrame _frame;
  final List<int>? Function() _stdout, _stderr;
  final int? Function() _poll;
  final void Function() _checkOwner;
  bool _started = false, _failed = false, _stopped = false, _succeeded = false;
  bool get succeeded => _succeeded && !_failed && !_stopped;
  bool get establishesOwnership => false;
  bool get authorizesExecution => false;
  void stop() {
    _stopped = true;
  }

  void _fence() {
    if (_failed || _stopped) throw StateError('Observer result revoked.');
    _startup.remaining();
    _checkOwner();
    _startup.remaining();
    if (_failed || _stopped) throw StateError('Observer result revoked.');
  }

  List<int>? _read(List<int>? Function() read) {
    _fence();
    final chunk = read();
    _fence();
    if (chunk != null && chunk.isEmpty) {
      throw StateError('Observer pipe unexpectedly closed.');
    }
    return chunk;
  }

  void _checkStderr() {
    if (_read(_stderr) != null) throw StateError('Unexpected observer stderr.');
  }

  Future<void> run() {
    if (_started) {
      _failed = true;
      return Future<void>.error(
        StateError('Observer result already consumed.'),
      );
    }
    _started = true;
    return _collect();
  }

  Future<void> _collect() async {
    int? terminal;
    try {
      while (true) {
        _fence();
        final chunk = _read(_stdout);
        if (chunk != null) _frame.add(chunk);
        _checkStderr();
        if (terminal == null) {
          _fence();
          terminal = _poll(); // Original native owner supplies WNOHANG status.
          _fence();
          if (terminal != null &&
              (!_nativeTerminalStatus(terminal) || terminal != 0)) {
            throw StateError('Observer did not exit successfully.');
          }
        }
        if (terminal == 0 && _frame.complete) {
          // Retained parent writers make EAGAIN distinct from EOF. Positive
          // original-child exit plus a final drain is required independently.
          if (_read(_stdout) != null) {
            throw StateError('Extra observer stdout.');
          }
          _checkStderr();
          _frame.finish();
          _fence();
          _succeeded = true;
          return;
        }
        if (terminal == 0 && chunk == null) {
          throw StateError('Observer exited with an incomplete frame.');
        }
        _fence();
        await Future<void>.delayed(const Duration(milliseconds: 5));
        _fence();
      }
    } catch (_) {
      _failed = true;
      rethrow;
    }
  }
}

// Original native owner adapter. Admission remains closed for this purpose;
// settlement is separate from output collection and parent resource retirement.
final class _NativeFixedObserverProbe {
  _NativeFixedObserverProbe(
    this.request,
    this.issuer,
    this.pipes,
    this.launch,
    this.startup,
    this.createCall,
    this.checkOwner, [
    this.continuity,
    this.resources,
  ]) {
    unawaited(
      _result.future.then<void>((_) {}, onError: (Object _, StackTrace _) {}),
    );
  }
  final _NativeFixedInvocationSession? continuity;
  final ImportedLinkedDartObserverResources? resources;
  final ImportedLinkedDartDiagnosticsRequest request;
  final Object issuer;
  final ImportedLinkedDartOwnedPipes pipes;
  final ImportedLinkedDartCatalogObserverLaunch launch;
  final _NativeObserverStartup startup;
  final _NativeFixedCall Function() createCall;
  final void Function() checkOwner;
  final _result = Completer<void>(), _done = Completer<void>();
  _NativeFixedCall? _call;
  ImportedLinkedDartSpawnPublication? _publication;
  ImportedLinkedDartObserverResultPump? _collector;
  ImportedLinkedDartBoundedReleaseWrite? _releaseWriter;
  bool _started = false, _stopped = false, succeeded = false;
  Future<void> get result => _result.future;
  Future<void> get settled => _done.future;
  bool get nativeEntered => _call?.entered == true;
  bool get processSettled =>
      !nativeEntered ||
      (_publication?.processSettled == true && !_publication!.ownershipUnknown);
  void stop() {
    _stopped = true;
    _releaseWriter?.stop();
    _collector?.stop();
    _publication?.stop();
  }

  void _check() {
    if (_stopped) throw StateError('Observer native owner stopped.');
    startup.remaining();
    checkOwner();
    startup.remaining();
    if (_stopped) throw StateError('Observer native owner stopped.');
  }

  Future<void> run() {
    if (_started) throw StateError('Observer native owner already consumed.');
    _started = true;
    unawaited(
      _execute()
          .then<void>(
            (_) => _result.complete(),
            onError: (Object error, StackTrace stack) =>
                _result.completeError(error, stack),
          )
          .whenComplete(() => _done.complete()),
    );
    return result;
  }

  List<int>? _read(int index, Pointer<Uint8> buffer) {
    for (var interrupted = 0; interrupted < 8; interrupted++) {
      _check();
      final endpoint = pipes._endpoints[index];
      endpoint.verify(configured: true);
      final count = _TransportNative.read(endpoint.fd, buffer, 1025);
      final error = count < 0 ? _Stamp._errno().value : 0;
      _check();
      if (count > 0 && count <= 1025) {
        return Uint8List.fromList(buffer.asTypedList(count));
      }
      if (count == -1 && error == 35) return null;
      if (count == -1 && error == 4) continue;
      throw StateError('Observer native pipe failed or unexpectedly closed.');
    }
    throw StateError('Observer native pipe interruption bound exceeded.');
  }

  Future<void> _execute() async {
    Pointer<Uint8>? buffer;
    try {
      _check();
      final call = createCall();
      _call = call;
      if (continuity != null) {
        final original = resources;
        if (original == null) {
          throw StateError('Original observer resources missing.');
        }
        continuity!.admitObserver(call, this, original);
      }
      call.verifyArguments();
      // Refuse before PID-slot/publication begin, so a policy rejection is not
      // misclassified as an unknown kernel return with an adoptable PID label.
      call._requireInvocationAdmission();
      final publication = ImportedLinkedDartSpawnPublication._(
        OriginalDartStagingRequest.linked(request),
        issuer,
        _check,
        call.invoke,
        _SpawnNative.waitPid,
        _SpawnNative.killPid,
        () => _Stamp._errno().value,
        null,
        null,
        null,
      );
      _publication = publication; // Before entering the kernel.
      publication._parentStart(
        request: OriginalDartStagingRequest.linked(request),
        issuer: issuer,
      );
      _check();
      final child = publication._publishedPid!;
      publication._attempt.observeGroup(
        childPid: child,
        observedGroup: _SpawnNative.getGroup(child),
      );
      _check();
      buffer = _Stamp._allocate(1025).cast<Uint8>();
      if (buffer.address == 0) {
        throw StateError('Observer response buffer unavailable.');
      }
      final held = buffer;
      final release = utf8.encode(launch._release(child));
      held.asTypedList(release.length).setAll(0, release);
      final writer = ImportedLinkedDartBoundedReleaseWrite._(
        release.length,
        (offset, remaining) {
          final input = pipes._endpoints[1];
          input.verify(configured: true);
          final count = _TransportNative.write(
            input.fd,
            held + offset,
            remaining,
          );
          final error = count < 0 ? _Stamp._errno().value : 0;
          return (count, error);
        },
        _check,
        () => Future<void>.delayed(const Duration(milliseconds: 5)),
      );
      _releaseWriter = writer;
      await writer.run();
      _check();
      if (!writer.succeeded) throw StateError('Observer release incomplete.');
      final collector = ImportedLinkedDartObserverResultPump._(
        launch,
        child,
        startup,
        () => _read(2, held),
        () => _read(4, held),
        () => publication._ops!.pollExit(child),
        _check,
      );
      _collector = collector;
      await collector.run();
      _check();
      succeeded = collector.succeeded;
    } finally {
      try {
        await _publication?.settle();
      } finally {
        succeeded = succeeded && processSettled;
        if (buffer != null && buffer.address != 0) _Stamp._free(buffer.cast());
        _call?.dispose();
      }
    }
  }
}

// Independent fixed-name readback only, NOT publisher/creator provenance.
final class _NativeSessionReadback {
  _NativeSessionReadback(
    this.parent,
    this.expectedPid,
    this.check,
    this.afterWitness,
    this.afterClose,
  );
  final _NativeWorkspaceParentHandle parent;
  final int expectedPid;
  final void Function() check;
  final void Function()? afterWitness, afterClose;
  _NativeTransportFD? _source;
  _Stamp? _root, _session;
  bool _attempted = false,
      _entered = false,
      _returned = false,
      _retirementAttempted = false,
      _retirementAcknowledged = false;
  int? _fd;
  bool _succeeded = false, _invalidated = false, _checkingCurrent = false;
  bool get succeeded => _succeeded && !_invalidated;
  void invalidate() {
    _invalidated = true;
  }

  void _checkOwner() {
    if (_invalidated) throw StateError('Session readback invalidated.');
    check();
    if (_invalidated) throw StateError('Session readback invalidated.');
  }

  bool get cleanupConfirmed =>
      !_entered ||
      (_returned &&
          (_fd! < 0 || (_retirementAcknowledged && _source?.closed == true)));
  void _fence() {
    _checkOwner();
    parent.verify();
    final root = _Stamp.tryDescriptor(parent.fd), source = _source;
    final current = source == null ? null : _Stamp.tryDescriptor(source.fd);
    if (root == null ||
        _root == null ||
        !_root!.sameFile(root) ||
        source == null ||
        _session == null ||
        current == null ||
        !_session!.sameFile(current) ||
        !_session!.sameFile(_Stamp.atDescriptor(parent.fd, 'sdk-session'))) {
      throw StateError('Original session readback changed.');
    }
    final flags = _TransportNative.flags(source.fd),
        status = _SpawnNative.statusFlags(source.fd, 3);
    if (flags < 0 ||
        flags & 1 == 0 ||
        status < 0 ||
        status & 3 != 0 ||
        status & 4 == 0) {
      throw StateError('Session readback descriptor flags changed.');
    }
  }

  int _read(Pointer<Uint8> buffer, int limit) {
    for (var interrupted = 0; interrupted < 8; interrupted++) {
      _fence();
      final count = _TransportNative.read(_source!.fd, buffer, limit);
      final error = count < 0 ? _Stamp._errno().value : 0;
      _fence();
      if (count >= 0 && count <= limit) return count;
      if (count == -1 && error == 4) continue;
      throw StateError('Session readback failed.');
    }
    throw StateError('Session readback interruption bound exceeded.');
  }

  void run() {
    if (_attempted) {
      invalidate();
      throw StateError('Session readback already consumed.');
    }
    _attempted = true;
    Pointer<Uint8>? buffer;
    try {
      if (expectedPid <= 1 || expectedPid > 0x7fffffff || expectedPid == pid) {
        throw const FormatException('Invalid original publisher PID.');
      }
      _checkOwner();
      parent.verify();
      _root = _Stamp.tryDescriptor(parent.fd);
      if (_root == null || !_NativeCatalogFilesystem.read(parent.fd).admitted) {
        throw StateError('Session readback filesystem unavailable.');
      }
      _TransportNative.openSessionAt(parent.fd, () => _entered = true, (fd) {
        _fd = fd;
        _returned = true;
        if (fd >= 0) _source = _NativeTransportFD(fd);
      });
      final source = _source;
      if (source == null) throw StateError('Fixed session source unavailable.');
      source.identity = _Stamp.tryDescriptor(source.fd);
      _session = source.identity;
      final stamp = _session;
      final expected = ascii.encode(expectedPid.toString());
      if (stamp == null ||
          stamp.mode != 0x8180 ||
          stamp.links != 1 ||
          stamp.size != expected.length ||
          stamp.uid != _root!.uid ||
          stamp.gid != _root!.gid) {
        throw StateError('Fixed session source profile differs.');
      }
      _fence();
      afterWitness?.call();
      _fence();
      buffer = _Stamp._allocate(11).cast<Uint8>();
      if (buffer.address == 0) {
        throw StateError('Session readback buffer unavailable.');
      }
      var received = 0;
      while (received < expected.length) {
        final count = _read(buffer, expected.length - received);
        if (count == 0) throw StateError('Incomplete session PID.');
        for (var index = 0; index < count; index++) {
          if (buffer[index] != expected[received + index]) {
            throw StateError('Session PID differs.');
          }
        }
        received += count;
      }
      if (_read(buffer, 1) != 0) throw StateError('Trailing session bytes.');
      _fence();
    } finally {
      try {
        retire();
      } finally {
        if (buffer != null && buffer.address != 0) _Stamp._free(buffer.cast());
      }
    }
    _checkOwner();
    parent.verify();
    final finalRoot = _Stamp.tryDescriptor(parent.fd);
    if (!cleanupConfirmed ||
        finalRoot == null ||
        !_root!.sameFile(finalRoot) ||
        !_session!.sameFile(_Stamp.atDescriptor(parent.fd, 'sdk-session'))) {
      throw StateError('Final session readback changed.');
    }
    _succeeded = true;
  }

  // Current private observations only. Never reopen/resample the retired source
  // integer or restore authority from a historical success flag.
  (_Stamp, _Stamp) current() {
    if (!succeeded || !cleanupConfirmed || _checkingCurrent) {
      invalidate();
      throw StateError('Current session readback unavailable.');
    }
    _checkingCurrent = true;
    void snapshotFence() {
      parent.verify();
      final root = _Stamp.tryDescriptor(parent.fd);
      if (root == null ||
          !_root!.sameFile(root) ||
          !_session!.sameFile(_Stamp.atDescriptor(parent.fd, 'sdk-session'))) {
        throw StateError('Retained session observations changed.');
      }
    }

    try {
      _checkOwner();
      snapshotFence();
      _checkOwner();
      snapshotFence(); // No app callbacks after final native fences.
      if (_invalidated) {
        throw StateError('Current session readback invalidated.');
      }
      return (_root!, _session!);
    } catch (_) {
      invalidate();
      rethrow;
    } finally {
      _checkingCurrent = false;
    }
  }

  void retire() {
    if (cleanupConfirmed) return;
    if (_retirementAttempted) {
      throw StateError('Session source retirement unknown.');
    }
    _retirementAttempted = true;
    final source = _source;
    if (source == null) throw StateError('Session source return unknown.');
    source.closeKnown();
    afterClose?.call();
    _retirementAcknowledged = true;
  }
}

/// Fixed producer's INITIAL sealed-input frame and one-use continuity release.
/// Parsing alone proves no PID/parent/source ownership and permits no SDK work.
@visibleForTesting
final class ImportedLinkedDartWorkspacePreflightFrame {
  ImportedLinkedDartWorkspacePreflightFrame.forTesting({
    required ImportedLinkedDartWorkspaceLaunch launch,
    required int childPid,
    required List<int> transport,
    required List<int> workspace,
  }) : this._(launch, childPid, transport, workspace);
  ImportedLinkedDartWorkspacePreflightFrame._(
    this._launch,
    this._child,
    List<int> transport,
    List<int> workspace,
  ) : _frame = ImportedLinkedDartNativeMetadataFrame._(
        _expectation(_launch, _child, transport, workspace),
      );
  final ImportedLinkedDartWorkspaceLaunch _launch;
  final int _child;
  final ImportedLinkedDartNativeMetadataFrame _frame;
  bool _finished = false, _releaseAttempted = false;
  bool get complete => _frame.complete;
  bool get authorizesExecution => false;
  bool get establishesOwnership => false;
  void add(List<int> bytes) => _frame.add(bytes);
  void finish() {
    _frame.finish();
    _finished = true;
  }

  String releaseForTesting() => _takeRelease();
  String _takeRelease() {
    if (_releaseAttempted) {
      throw StateError('Producer release already consumed.');
    }
    _releaseAttempted = true; // Premature/failed attempts cannot be revived.
    if (!_finished || !complete) {
      throw StateError('Producer preflight is incomplete.');
    }
    final packet =
        '${jsonEncode({'version': 1, 'scope': 'asg-linked-workspace-source-release', 'pid': _child, 'nonce': _launch.nonce, 'context_sha256': sha256.convert(utf8.encode(_launch.contextJson)).toString()})}\n';
    if (utf8.encode(packet).length > 1024) {
      throw const FormatException('Producer release exceeds bound.');
    }
    return packet;
  }

  static String _expectation(
    ImportedLinkedDartWorkspaceLaunch launch,
    int child,
    List<int> transport,
    List<int> workspace,
  ) {
    void require(bool valid) {
      if (!valid) {
        throw const FormatException('Invalid original producer expectation.');
      }
    }

    require(child > 1 && child <= 0x7fffffff && child != pid);
    require(transport.length == 9 && workspace.length == 9);
    final t = List<int>.unmodifiable(transport),
        w = List<int>.unmodifiable(workspace);
    for (final row in [t, w]) {
      require(
        row.every((v) => v >= 0) &&
            row[1] > 0 &&
            row[2] == 0x41c0 &&
            row[3] > 0,
      );
    }
    final c = jsonDecode(launch.contextJson) as Map<String, dynamic>;
    require(
      c['version'] == 2 &&
          c['scope'] == 'imported-linked-dart-workspace-launch',
    );
    require(
      t[0] == c['device'] &&
          t[1] == c['inode'] &&
          w[0] == c['workspace_device'] &&
          w[1] == c['workspace_inode'],
    );
    require((t[0] != w[0] || t[1] != w[1]) && t[7] == w[7] && t[8] == w[8]);
    return '${jsonEncode({'version': 1, 'scope': 'asg-linked-workspace-parent-preflight', 'pid': child, 'nonce': launch.nonce, 'request_sha256': launch.requestDigest, 'transport': t, 'workspace': w, 'captured_files': 5})}\n';
  }
}

/// Opaque bounded final packet only. No JSON fields are decoded/adopted here;
/// it must later match CURRENT independent native observations exactly.
@visibleForTesting
final class ImportedLinkedDartOpaqueReceipt {
  ImportedLinkedDartOpaqueReceipt.forTesting() : this._();
  ImportedLinkedDartOpaqueReceipt._();
  final _bytes = <int>[];
  bool _failed = false, _finished = false, _line = false;
  bool get complete => !_failed && _line;
  bool get establishesOwnership => false;
  bool get authorizesExecution => false;
  Never _reject() {
    _failed = true;
    throw const FormatException('Invalid bounded producer receipt.');
  }

  void add(List<int> chunk) {
    if (_failed ||
        _finished ||
        chunk.length > 1024 - _bytes.length ||
        (_line && chunk.isNotEmpty)) {
      _reject();
    }
    for (var index = 0; index < chunk.length; index++) {
      final byte = chunk[index];
      if (byte == 10) {
        if (_bytes.isEmpty || index != chunk.length - 1) _reject();
        _line = true;
      } else if (byte < 32 || byte > 126) {
        _reject();
      }
      _bytes.add(byte);
    }
  }

  void finish() {
    if (_failed || _finished || !_line) _reject();
    _finished = true;
  }

  List<int> get bytes {
    if (_failed || !_finished) {
      throw StateError('Producer receipt is incomplete.');
    }
    return List.unmodifiable(_bytes);
  }
}

/// Bounded ordered bytes only. The invocation still owns release continuity,
/// successful child reaping and independent publication readback/observation.
@visibleForTesting
final class ImportedLinkedDartOrderedSdkOutput {
  ImportedLinkedDartOrderedSdkOutput.forTesting({
    required String readiness,
    required ImportedLinkedDartDiagnosticsRequest request,
    required ImportedLinkedDartWorkspaceLaunch launch,
    required int childPid,
  }) : this._(readiness, request, launch, childPid);

  ImportedLinkedDartOrderedSdkOutput._(
    String readiness,
    ImportedLinkedDartDiagnosticsRequest request,
    ImportedLinkedDartWorkspaceLaunch launch,
    int childPid,
  ) : _initial = ImportedLinkedDartNativeMetadataFrame._(readiness),
      _sdk = ImportedLinkedDartNativeSdkResultFrame._(
        request,
        launch,
        childPid,
      );

  static const byteLimit = 1024 + 1024 + 32768;
  final ImportedLinkedDartNativeMetadataFrame _initial;
  final ImportedLinkedDartOpaqueReceipt _publication =
      ImportedLinkedDartOpaqueReceipt._();
  final ImportedLinkedDartNativeSdkResultFrame _sdk;
  int _phase = 0, _received = 0;
  bool _failed = false, _finished = false, _releaseAttempted = false;
  bool get readinessComplete => !_failed && _phase >= 1;
  bool get framesComplete => !_failed && _phase == 4;
  bool get complete => framesComplete && _finished;
  bool get establishesOwnership => false;
  bool get authorizesExecution => false;

  /// Pure irreversible invalidation only; never stops or adopts a native child.
  void stop() {
    _failed = true;
  }

  void acknowledgeRelease() {
    if (_failed || _finished || _releaseAttempted || _phase != 1) _reject();
    _releaseAttempted = true;
    _phase = 2;
  }

  void add(List<int> chunk) {
    if (_failed || _finished) {
      _failed = true;
      throw StateError('Producer output is no longer writable.');
    }
    if (chunk.length > byteLimit - _received ||
        chunk.any((byte) => byte < 0 || byte > 255)) {
      _reject();
    }
    try {
      for (final byte in chunk) {
        _received++;
        switch (_phase) {
          case 0:
            _initial.add([byte]);
            if (byte == 10) {
              _initial.finish();
              _phase = 1;
            }
          case 2:
            _publication.add([byte]);
            if (byte == 10) {
              _publication.finish();
              _phase = 3;
            }
          case 3:
            _sdk.add([byte]);
            if (byte == 10) {
              _sdk.finish();
              _phase = 4;
            }
          default:
            _reject(); // Premature pre-release bytes or trailing result bytes.
        }
      }
    } catch (_) {
      _reject();
    }
  }

  List<int> get publicationBytes {
    if (_failed || _phase < 3) {
      throw StateError('Publication frame is incomplete.');
    }
    return _publication.bytes;
  }

  ImportedLinkedDartSdkReviewObservation get observation {
    if (!complete) throw StateError('Producer result is not complete.');
    return _sdk.observation;
  }

  void finish() {
    if (_failed || _finished || !framesComplete) _reject();
    _finished = true;
  }

  Never _reject() {
    _failed = true;
    throw const FormatException('Producer output is invalid or incomplete.');
  }
}

/// Bounded release-write sequencing only. Trusted callbacks must be nonblocking
/// and fence the ORIGINAL owner's remaining deadline; this creates no clock,
/// descriptor, child, release packet or execution authority.
@visibleForTesting
final class ImportedLinkedDartBoundedReleaseWrite {
  ImportedLinkedDartBoundedReleaseWrite.forTesting({
    required int byteCount,
    required (int, int) Function(int offset, int remaining) write,
    required void Function() checkOwner,
    required Future<void> Function() pause,
  }) : this._(byteCount, write, checkOwner, pause);

  ImportedLinkedDartBoundedReleaseWrite._(
    this._byteCount,
    this._write,
    this._checkOwner,
    this._pause,
  ) {
    if (_byteCount < 1 || _byteCount > 1024) {
      throw const FormatException('Invalid fixed release length.');
    }
  }
  final int _byteCount;
  final (int, int) Function(int, int) _write;
  final void Function() _checkOwner;
  final Future<void> Function() _pause;
  bool _started = false, _failed = false, _stopped = false, _succeeded = false;
  bool get succeeded => _succeeded && !_failed && !_stopped;
  bool get authorizesExecution => false;
  void stop() => _stopped = true;
  Never _reject() {
    _failed = true;
    throw StateError('Fixed release write unavailable.');
  }

  void _check() {
    if (_failed || _stopped) _reject();
    _checkOwner();
    if (_failed || _stopped) _reject();
  }

  Future<void> run() async {
    if (_started) _reject();
    _started = true;
    try {
      var sent = 0, interrupted = 0;
      while (sent < _byteCount) {
        _check();
        final (count, error) = _write(sent, _byteCount - sent);
        _check(); // A swallowed Stop/reentry cannot acknowledge even the last byte.
        if (count > 0 && count <= _byteCount - sent) {
          sent += count;
          interrupted = 0;
          continue;
        }
        if (count == -1 && error == 4 && ++interrupted < 8) continue;
        if (count != -1 || error != 35) _reject();
        await _pause();
        _check(); // Same original budget; no timer restart after EAGAIN.
      }
      _check();
      _succeeded = true;
    } catch (_) {
      _failed = true;
      rethrow;
    }
  }
}

// Metadata-only producer owner. Its successful collection is still NOT output
// admission: final bytes need independent native readback and observer matching.
final class _NativeFixedProducerProbe {
  _NativeFixedProducerProbe(
    this.request,
    this.issuer,
    this.pipes,
    this.launch,
    this.transport,
    this.workspace,
    this.startup,
    this.createCall,
    this.sealedCheck,
    this.inputCheck,
    this.verifyOutput, [
    this.continuity,
  ]) {
    unawaited(
      _result.future.then<void>((_) {}, onError: (Object _, StackTrace _) {}),
    );
  }
  final _NativeFixedInvocationSession? continuity;
  final ImportedLinkedDartDiagnosticsRequest request;
  final Object issuer;
  final ImportedLinkedDartOwnedPipes pipes;
  final ImportedLinkedDartWorkspaceLaunch launch;
  final List<int> transport, workspace;
  final _NativeObserverStartup startup;
  final _NativeFixedCall Function() createCall;
  final void Function() sealedCheck, inputCheck;
  final Future<void> Function(_NativeFixedProducerProbe) verifyOutput;
  final _result = Completer<void>(), _done = Completer<void>();
  _NativeFixedCall? _call;
  ImportedLinkedDartSpawnPublication? _publication;
  ImportedLinkedDartOpaqueReceipt? _receipt;
  ImportedLinkedDartOrderedSdkOutput? _sdkOutput;
  bool _outputVerified = false;
  ImportedLinkedDartBoundedReleaseWrite? _releaseWriter;
  bool _started = false,
      _stopped = false,
      _publishing = false,
      collected = false;
  Future<void> get result => _result.future;
  Future<void> get settled => _done.future;
  bool get nativeEntered => _call?.entered == true;
  bool get processSettled =>
      !nativeEntered ||
      (_publication?.processSettled == true && !_publication!.ownershipUnknown);
  void stop() {
    _stopped = true;
    _sdkOutput?.stop();
    _releaseWriter?.stop();
    _publication?.stop();
  }

  ImportedLinkedDartSdkReviewObservation get sdkObservation {
    _check();
    if (!_outputVerified ||
        !collected ||
        !processSettled ||
        _sdkOutput?.complete != true) {
      throw StateError('Original SDK review has not been verified.');
    }
    return _sdkOutput!.observation;
  }

  void _check() {
    if (_stopped) throw StateError('Producer stopped.');
    startup.remaining();
    if (_publishing) {
      inputCheck();
    } else {
      sealedCheck();
    }
    startup.remaining();
    if (_stopped) throw StateError('Producer stopped.');
  }

  int requireCurrentChild() {
    _check();
    final publication = _publication;
    final child = publication?._publishedPid;
    if (!collected ||
        !nativeEntered ||
        !processSettled ||
        _releaseWriter?.succeeded != true ||
        publication == null ||
        publication.ownershipUnknown ||
        publication._returnCode != 0 ||
        publication._ops?.terminalStatus != 0 ||
        child == null ||
        child <= 1 ||
        child == pid ||
        _receipt?.complete != true) {
      throw StateError('Original settled producer unavailable.');
    }
    return child;
  }

  // Byte-exact matching against CURRENT private native readback. This is still
  // not an SDK grant: independent observer/catalog and full validation remain.
  void verifySession(
    _NativeSessionReadback readback,
    _NativeWorkspaceParentHandle parent,
    _NativeWorkspaceParentHandle workspaceParent,
  ) {
    try {
      final child = requireCurrentChild();
      if (!identical(readback.parent, parent) ||
          readback.expectedPid != child) {
        throw StateError('Original producer/readback owner differs.');
      }
      parent.verify();
      workspaceParent.verify();
      final (root, session) = readback.current();
      final workspaceNow = _Stamp.tryDescriptor(workspaceParent.fd);
      if (workspaceNow == null) {
        throw StateError('Original workspace unavailable.');
      }
      final frame = ImportedLinkedDartNativePublicationFrame._(
        launch,
        child,
        root.publicationObservation,
        workspaceNow.publicationObservation,
        session.publicationObservation,
      );
      frame.add(
        _receipt!.bytes,
      ); // Never decode/adopt a child's claimed fields.
      frame.finish();
      _check();
      final (currentRoot, currentSession) = readback.current();
      workspaceParent.verify();
      final finalWorkspace = _Stamp.tryDescriptor(workspaceParent.fd);
      if (!root.sameFile(currentRoot) ||
          !session.sameFile(currentSession) ||
          finalWorkspace == null ||
          !workspaceNow.sameFile(finalWorkspace)) {
        throw StateError('Producer receipt observations changed.');
      }
    } catch (_) {
      readback.invalidate();
      rethrow;
    }
  }

  Future<void> _pause() async {
    _check();
    await Future<void>.delayed(const Duration(milliseconds: 5));
    _check();
  }

  List<int>? _read(int index, Pointer<Uint8> buffer) {
    for (var interrupted = 0; interrupted < 8; interrupted++) {
      _check();
      final endpoint = pipes._endpoints[index];
      endpoint.verify(configured: true);
      final count = _TransportNative.read(endpoint.fd, buffer, 1025);
      final error = count < 0 ? _Stamp._errno().value : 0;
      _check();
      if (count > 0 && count <= 1025) {
        return Uint8List.fromList(buffer.asTypedList(count));
      }
      if (count == -1 && error == 35) return null;
      if (count == -1 && error == 4) continue;
      throw StateError('Producer pipe failed or unexpectedly closed.');
    }
    throw StateError('Producer pipe interruption bound exceeded.');
  }

  void _stderr(Pointer<Uint8> buffer) {
    if (_read(4, buffer) != null) {
      throw StateError('Unexpected producer stderr.');
    }
  }

  Future<void> run() {
    if (_started) throw StateError('Producer already consumed.');
    _started = true;
    unawaited(
      _execute()
          .then<void>(
            (_) => _result.complete(),
            onError: (Object error, StackTrace stack) =>
                _result.completeError(error, stack),
          )
          .whenComplete(() => _done.complete()),
    );
    return result;
  }

  Future<void> _execute() async {
    Pointer<Uint8>? buffer;
    try {
      _check();
      final call = createCall();
      _call = call;
      continuity?.admitProducer(call, this);
      call.verifyArguments();
      call._requireInvocationAdmission(); // Default denied without original-owner continuity.
      final publication = ImportedLinkedDartSpawnPublication._(
        OriginalDartStagingRequest.linked(request),
        issuer,
        _check,
        call.invoke,
        _SpawnNative.waitPid,
        _SpawnNative.killPid,
        () => _Stamp._errno().value,
        null,
        null,
        null,
      );
      _publication = publication;
      publication._parentStart(
        request: OriginalDartStagingRequest.linked(request),
        issuer: issuer,
      );
      _check();
      final child = publication._publishedPid!;
      publication._attempt.observeGroup(
        childPid: child,
        observedGroup: _SpawnNative.getGroup(child),
      );
      _check();
      final initial = ImportedLinkedDartWorkspacePreflightFrame._(
        launch,
        child,
        transport,
        workspace,
      );
      final sdkOutput = call._program == _NativeFixedProgram.workspaceSdkReview
          ? ImportedLinkedDartOrderedSdkOutput._(
              ImportedLinkedDartWorkspacePreflightFrame._expectation(
                launch,
                child,
                transport,
                workspace,
              ),
              request,
              launch,
              child,
            )
          : null;
      _sdkOutput = sdkOutput; // Before pipe reads or release callbacks.
      buffer = _Stamp._allocate(1025).cast<Uint8>();
      if (buffer.address == 0) {
        throw StateError('Producer response buffer unavailable.');
      }
      while (!initial.complete) {
        final bytes = _read(2, buffer);
        if (bytes != null) {
          initial.add(bytes);
          sdkOutput?.add(bytes);
        }
        _stderr(buffer);
        if (!initial.complete) await _pause();
      }
      initial.finish();
      _check();
      final release = utf8.encode(initial._takeRelease());
      buffer.asTypedList(release.length).setAll(0, release);
      // Private one-way transition, before the final release write can let the
      // child mutate its owned output. The sealed metadata route stays strict.
      _publishing = true;
      final writer = ImportedLinkedDartBoundedReleaseWrite._(
        release.length,
        (offset, remaining) {
          final input = pipes._endpoints[1];
          input.verify(configured: true);
          final count = _TransportNative.write(
            input.fd,
            buffer! + offset,
            remaining,
          );
          final error = count < 0 ? _Stamp._errno().value : 0;
          return (count, error);
        },
        _check,
        _pause,
      );
      _releaseWriter = writer;
      await writer.run();
      _check();
      if (!writer.succeeded) throw StateError('Producer release incomplete.');
      sdkOutput?.acknowledgeRelease();
      final receipt = ImportedLinkedDartOpaqueReceipt._();
      _receipt = receipt;
      bool framesComplete() => sdkOutput?.framesComplete ?? receipt.complete;
      void collect(List<int> bytes) {
        if (sdkOutput == null) {
          receipt.add(bytes);
        } else {
          sdkOutput.add(bytes);
        }
      }

      while (!framesComplete()) {
        final bytes = _read(2, buffer);
        if (bytes != null) collect(bytes);
        _stderr(buffer);
        if (!framesComplete()) {
          final terminal = publication._ops!.pollExit(child);
          _check();
          if (terminal != null) {
            if (terminal != 0) {
              throw StateError('Producer exited without final receipt.');
            }
            // EAGAIN BEFORE waitpid is not an after-exit drain. The child can
            // flush its final packet between those two native observations.
            while (!framesComplete()) {
              final finalBytes = _read(2, buffer);
              if (finalBytes == null) {
                throw StateError('Producer exited without final receipt.');
              }
              collect(
                finalBytes,
              ); // Fixed bounded native reads and total-frame cap.
              _stderr(buffer);
            }
          } else {
            await _pause();
          }
        }
      }
      if (sdkOutput != null) {
        sdkOutput.finish();
        receipt.add(sdkOutput.publicationBytes);
      }
      receipt.finish();
      _check();
      int? status;
      while ((status = publication._ops!.pollExit(child)) == null) {
        if (_read(2, buffer) != null) {
          throw StateError('Trailing producer output.');
        }
        _stderr(buffer);
        await _pause();
      }
      _check();
      if (status != 0 || _read(2, buffer) != null) {
        throw StateError('Producer did not finish cleanly.');
      }
      _stderr(buffer);
      _check();
      collected =
          true; // Unverified receipt bytes, never creator/SDK authority.
    } finally {
      try {
        await _publication?.settle();
      } finally {
        collected = collected && processSettled && _receipt?.complete == true;
        if (buffer != null && buffer.address != 0) _Stamp._free(buffer.cast());
        _call?.dispose();
      }
    }
    // The same result/settlement future covers readback too, including callers
    // that leave their callback early. Native child settlement precedes this.
    _check();
    await verifyOutput(this);
    _check();
    _outputVerified = true;
  }
}

// Minted only from the current native stage creator and its sealed six-role plan.
// No constructor/restore path is exposed through request or historical data.
// Pure wire collector only. It cannot mint retirement/FD/execution authority.
// This capability is minted from one ACTIVE original epoch before release byte 0.
// It never authorizes work after Stop: only exact settled-child retirement reads.
void _requireMarkerFinalStamp(
  _Stamp creator,
  _Stamp before,
  _Stamp after,
  _Stamp finalHeld,
) {
  for (final value in [before, after, finalHeld]) {
    if (!creator.sameIdentity(value) ||
        !creator.sameOwner(value) ||
        creator.mode != value.mode) {
      throw StateError('Marker creator identity or mode changed.');
    }
  }
  if (!before.sameFile(after) || !after.sameFile(finalHeld)) {
    throw StateError('Marker final held stamp changed.');
  }
}

final class _NativeMarkerEntryLatch {
  bool entered = false;
  void enter(_Stamp creator, _Stamp current, List<String> names) {
    if (entered || !creator.sameFile(current) || names.isNotEmpty) {
      throw StateError('Marker original output is not unchanged and empty.');
    }
    entered = true;
  }
}

final class _NativeMarkerRetirementAck {
  _NativeMarkerRetirementAck._(this.guard, this.handle, this.finalStamp);
  final _NativeMarkerRetirementGuard guard;
  final _NativeWorkspaceParentHandle handle;
  final _Stamp finalStamp;
}

// Pure identity tuple only. It cannot create an owner, release or retirement ACK.
final class _NativeMarkerOriginBindings {
  const _NativeMarkerOriginBindings(
    this.guard,
    this.owner,
    this.handle,
    this.issuer,
    this.epoch,
    this.probe,
    this.digest,
  );
  final Object guard, owner, handle, issuer, epoch, probe;
  final String digest;
  void requireExact(
    Object currentGuard,
    Object currentOwner,
    Object? currentHandle,
    Object currentIssuer,
    Object? currentEpoch,
    Object? currentProbe,
    String? currentDigest,
  ) {
    if (!identical(guard, currentGuard) ||
        !identical(owner, currentOwner) ||
        !identical(handle, currentHandle) ||
        !identical(issuer, currentIssuer) ||
        currentEpoch != null && !identical(epoch, currentEpoch) ||
        !identical(probe, currentProbe) ||
        digest != currentDigest) {
      throw StateError('Marker original retirement binding differs.');
    }
  }
}

final class _NativeMarkerRetirementGuard {
  _NativeMarkerRetirementGuard._(
    this.owner,
    this.request,
    this.epoch,
    this.witness,
    this.handle,
    this.seal,
    this.probe,
  ) {
    owner._verifyOriginalOwner(request, epoch);
    owner._verifySealedWitnessActive(request, witness);
    if (!request._isJoint ||
        seal.purpose != _JointPrivateReleasePurpose.marker ||
        !identical(seal.originalOwner, owner) ||
        !identical(seal.epoch, epoch) ||
        !identical(owner._stageParentHandle, handle) ||
        !identical(owner._stagingPreflightProbe, probe)) {
      throw StateError('Original marker retirement origin differs.');
    }
    _bindings = _NativeMarkerOriginBindings(
      this,
      owner,
      handle,
      seal.issuer,
      epoch,
      probe,
      request.digest,
    );
  }
  late final _NativeMarkerOriginBindings _bindings;
  final ImportedLinkedDartWorkspaceDirectories owner;
  final OriginalDartStagingRequest request;
  final Object epoch;
  final _NativeSealedHandoffWitness witness;
  final _NativeWorkspaceParentHandle handle;
  final _JointOutputInputSeal seal;
  final _NativeStagingPreflightProbe probe;
  final _entry = _NativeMarkerEntryLatch();
  bool get entered => _entry.entered;
  _NativeMarkerRetirementAck? ack;
  void beforeByteZero() {
    if (entered || ack != null) {
      throw StateError('Marker release already entered.');
    }
    owner._verifyOriginalOwner(request, epoch);
    seal.verify();
    if (!identical(owner._markerRetirement, this)) {
      throw StateError('Marker release owner differs.');
    }
    // Full original92 stamp/catalog must pass BEFORE the mutable-phase latch.
    owner._verifyOriginalHandoff(request, epoch, witness);
    final current = _Stamp.tryDescriptor(handle.fd);
    if (current == null) {
      throw StateError('Original marker parent unavailable.');
    }
    final names = owner._stageParent!
        .listSync(followLinks: false)
        .map((value) => path.basename(value.path))
        .toList();
    owner._verifyOriginalHandoff(request, epoch, witness);
    _entry.enter(handle.original, current, names);
    owner._verifyStagingInputs(request, epoch, witness);
  }

  void _verifyBindings() => _bindings.requireExact(
    owner._markerRetirement!,
    owner,
    owner._stageParentHandle,
    owner._admissionOwner,
    owner._handoffEpoch,
    owner._stagingPreflightProbe,
    owner._preparedDigest,
  );
  void verifyAckIdentity() {
    _verifyBindings();
    final value = ack;
    if (!entered ||
        value == null ||
        !identical(value.guard, this) ||
        !identical(value.handle, handle) ||
        !identical(owner._markerRetirement, this) ||
        !identical(owner._stageParentHandle, handle) ||
        !identical(owner._stagingPreflightProbe, probe) ||
        owner._preparedDigest != request.digest ||
        !identical(owner._admissionOwner, seal.issuer) ||
        owner._handoffEpoch != null && !identical(owner._handoffEpoch, epoch) ||
        !probe.processSettled ||
        probe._markerExchange?.terminal?.knownRetired != true ||
        !handle.original.sameIdentity(value.finalStamp) ||
        !handle.original.sameOwner(value.finalStamp) ||
        handle.original.mode != value.finalStamp.mode) {
      throw StateError('Marker retirement ACK identity differs.');
    }
  }

  void verifyAckCurrent() {
    verifyAckIdentity();
    if (owner._stageRetired || owner._stageParent == null) {
      throw StateError('Marker parent already retired.');
    }
    final expected = ack!.finalStamp;
    if (!expected.sameFile(_Stamp.read(owner._stageParent!.path)) ||
        !handle.closed &&
            !expected.sameFile(_Stamp.tryDescriptor(handle.fd)!)) {
      throw StateError('Marker retirement ACK final stamp changed.');
    }
  }

  void verifySettledRead() {
    _verifyBindings();
    if (owner._closed ||
        !identical(owner._markerRetirement, this) ||
        !identical(owner._stagingPreflightProbe, probe) ||
        !identical(owner._ownedPipes, seal.pipes) ||
        !identical(owner._admissionOwner, seal.issuer) ||
        owner._preparedDigest != request.digest ||
        owner._handoffEpoch != null && !identical(owner._handoffEpoch, epoch) ||
        !probe.nativeEntered ||
        !probe.processSettled ||
        !identical(owner._stageParentHandle, handle)) {
      throw StateError('Original settled marker reader unavailable.');
    }
  }

  void verifyRetirement() {
    verifySettledRead();
    final terminal = probe._markerExchange?.terminal;
    if (!entered ||
        ack != null ||
        owner._closed ||
        owner._stageRetired ||
        !identical(owner._markerRetirement, this) ||
        !identical(owner._stageParentHandle, handle) ||
        !identical(owner._stagingPreflightProbe, probe) ||
        !identical(owner._ownedPipes, seal.pipes) ||
        !identical(owner._admissionOwner, seal.issuer) ||
        owner._preparedDigest != request.digest ||
        owner._handoffEpoch != null && !identical(owner._handoffEpoch, epoch) ||
        !probe.nativeEntered ||
        !probe.processSettled ||
        terminal == null ||
        !terminal.knownRetired ||
        probe._markerExchange?.writeComplete != true ||
        probe._markerExchange?.eofClosed != true ||
        !seal._eofClosed ||
        !seal._closeAttempted ||
        !seal.writer.closed ||
        !seal.writer.closeAttempted ||
        !identical(seal.writer.original, seal.writerStamp)) {
      throw StateError('Original settled marker retirement unavailable.');
    }
    // Scope is retirement-only; the revoked active epoch is never restored.
    owner._verifySealedWitnessActive(request, witness);
    handle.verify();
    owner._transportCreationHandle!.verify();
    owner._workspaceCreationHandle!.verify();
  }
}

sealed class _NativeStageMetadataRole {
  const _NativeStageMetadataRole();
  void verify();
}

final class _NativeActiveStageMetadataRole extends _NativeStageMetadataRole {
  const _NativeActiveStageMetadataRole(this.owner, this.request, this.epoch);
  final ImportedLinkedDartWorkspaceDirectories owner;
  final OriginalDartStagingRequest request;
  final Object epoch;
  @override
  void verify() => owner._verifyOriginalOwner(request, epoch);
}

final class _NativeMarkerRetirementMetadataRole
    extends _NativeStageMetadataRole {
  const _NativeMarkerRetirementMetadataRole(this.guard);
  final _NativeMarkerRetirementGuard guard;
  @override
  void verify() => guard.verifyRetirement();
}

final class _NativeMarkerTerminal {
  _NativeMarkerTerminal._(this.data);
  final Map<String, dynamic> data;
  String get status => data['status'] as String;
  bool get knownRetired => status != 'unknown' && data['cleanup_known'] == true;
  bool get complete => status == 'complete';
}

final class _NativeMarkerExchange {
  _NativeMarkerExchange._(String ready)
    : _ready = ready,
      _base = jsonDecode(ready) as Map<String, dynamic> {
    if (_base['scope'] != 'asg-joint-original-marker-ready') {
      throw const FormatException('Invalid marker ready binding.');
    }
  }
  final String _ready;
  final Map<String, dynamic> _base;
  final _bytes = <int>[];
  int _total = 0;
  bool _failed = false, ready = false, releaseAttempted = false;
  bool writeComplete = false, eofClosed = false;
  _NativeMarkerTerminal? terminal;
  void beginRelease() {
    if (_failed || !ready || releaseAttempted || terminal != null) _reject();
    releaseAttempted = true;
  }

  void noteWriteComplete() {
    if (_failed || !releaseAttempted || writeComplete) _reject();
    writeComplete = true;
  }

  void noteEOFClosed() {
    if (_failed || !releaseAttempted || !writeComplete || eofClosed) _reject();
    eofClosed = true;
  }

  void add(List<int> bytes) {
    _total += bytes.length;
    if (_total > 4096) _reject();
    if (_failed || bytes.isEmpty) _reject();
    try {
      for (final byte in bytes) {
        if (byte < 0 ||
            byte > 255 ||
            terminal != null ||
            _bytes.length >= 2048) {
          _reject();
        }
        _bytes.add(byte);
        if (byte == 10) {
          final text = utf8.decode(_bytes, allowMalformed: false);
          _bytes.clear();
          if (text == _ready) {
            if (ready || releaseAttempted) _reject();
            ready = true;
          } else {
            terminal = _parse(text);
            // A known-retired packet cannot manufacture native release/EOF facts.
            if (terminal!.knownRetired &&
                (!ready || !releaseAttempted || !writeComplete || !eofClosed)) {
              _reject();
            }
          }
        }
      }
    } catch (_) {
      _failed = true;
      rethrow;
    }
  }

  void finish() {
    if (_failed || _bytes.isNotEmpty || terminal == null) _reject();
  }

  _NativeMarkerTerminal _parse(String text) {
    final decoded = jsonDecode(text);
    if (decoded is! Map<String, dynamic> ||
        '${jsonEncode(decoded)}\n' != text) {
      _reject();
    }
    final value = decoded;
    const keys = [
      'version',
      'scope',
      'pid',
      'nonce',
      'context_sha256',
      'request_sha256',
      'transport',
      'workspace',
      'staging',
      'captured_files',
      'prechecked_modules',
      'owner_matched',
      'owner_closed',
      'sdk_identity_matched',
      'sdk_identity_sha256',
      'nested_request_sha256',
      'marker_verified',
      'marker_retired',
      'writable_grant',
      'status',
      'reason',
      'phase',
      'cleanup_known',
      'uncertain',
      'unknown_slots',
      'execution_authorized',
      'source_verified',
      'project_verified',
      'mutation_authorized',
    ];
    if (value.keys.join('|') != keys.join('|') ||
        value['scope'] != 'asg-joint-original-marker-terminal') {
      _reject();
    }
    for (final key in [
      'version',
      'pid',
      'nonce',
      'context_sha256',
      'request_sha256',
      'transport',
      'workspace',
      'staging',
      'captured_files',
      'prechecked_modules',
      'owner_matched',
      'sdk_identity_matched',
      'sdk_identity_sha256',
      'nested_request_sha256',
    ]) {
      if (jsonEncode(value[key]) != jsonEncode(_base[key])) _reject();
    }
    for (final key in [
      'owner_matched',
      'owner_closed',
      'sdk_identity_matched',
      'marker_verified',
      'marker_retired',
      'writable_grant',
      'cleanup_known',
      'uncertain',
      'execution_authorized',
      'source_verified',
      'project_verified',
      'mutation_authorized',
    ]) {
      if (value[key] is! bool) _reject();
    }
    if (value['owner_matched'] != true ||
        value['sdk_identity_matched'] != true) {
      _reject();
    }
    for (final key in [
      'writable_grant',
      'execution_authorized',
      'source_verified',
      'project_verified',
      'mutation_authorized',
    ]) {
      if (value[key] != false) _reject();
    }
    const phases = [
      'unverified',
      'sealed',
      'released',
      'creating',
      'created',
      'marker-creating',
      'marker-live',
      'writing',
      'written',
      'verified',
      'unlinking',
      'removing',
      'retired',
    ];
    if (!phases.contains(value['phase'])) _reject();
    final slots = value['unknown_slots'];
    if (slots is! List || slots.length > 5) _reject();
    final roles = <String>{}, fds = <int>{};
    for (final row in slots) {
      if (row is! Map<String, dynamic> ||
          row.keys.join('|') != 'role|fd|state' ||
          ![
            'child',
            'marker',
            'transport',
            'workspace',
            'staging',
            'unassigned',
          ].contains(row['role']) ||
          ![
            'pending',
            'retained',
            'unwitnessed',
            'drain_failed',
          ].contains(row['state']) ||
          !roles.add(row['role'] as String)) {
        _reject();
      }
      final fd = row['fd'];
      if (fd == null) {
        if (row['state'] != 'unwitnessed') _reject();
      } else if (fd is! int || fd < 3 || fd > 0x7fffffff || !fds.add(fd)) {
        _reject();
      }
    }
    final status = value['status'];
    if (status == 'unknown') {
      if (value['reason'] != 'cleanup_uncertain' ||
          value['marker_verified'] != false ||
          value['marker_retired'] != false ||
          value['cleanup_known'] != false ||
          value['uncertain'] != true) {
        _reject();
      }
    } else if (status == 'complete' || status == 'stopped') {
      if (value['phase'] != 'retired' ||
          value['owner_closed'] != true ||
          value['marker_retired'] != true ||
          value['cleanup_known'] != true ||
          value['uncertain'] != false ||
          slots.isNotEmpty) {
        _reject();
      }
      if (status == 'complete' &&
          (value['reason'] != null || value['marker_verified'] != true)) {
        _reject();
      }
      if (status == 'stopped' &&
          !['stopped', 'deadline'].contains(value['reason'])) {
        _reject();
      }
    } else {
      _reject();
    }
    return _NativeMarkerTerminal._(Map.unmodifiable(value));
  }

  Never _reject() {
    _failed = true;
    throw const FormatException(
      'Marker terminal wire differs or is incomplete.',
    );
  }
}

enum _JointOriginalPrecheckPurpose {
  markerProbe,
  outputRelease,
  inputCustody,
  sdkRead,
  readonlyCapsule,
  parentOnly,
  capturedSnapshot,
}

void _requireOriginalParentPurpose(
  OriginalDartStagingRequest request,
  _NativeFixedProgram program, {
  _JointOriginalPrecheckPurpose jointPurpose =
      _JointOriginalPrecheckPurpose.parentOnly,
  required bool sourceOnly,
  required bool preparesWorkspace,
  required bool preparesAnalyzerInputs,
  required bool reviewsPublishers,
  required bool handshakesAnalyzer,
  required bool diagnosesSelectedFile,
}) {
  if (jointPurpose != _JointOriginalPrecheckPurpose.parentOnly &&
          !request._isJoint ||
      request._isJoint &&
          (!sourceOnly ||
              preparesWorkspace ||
              preparesAnalyzerInputs ||
              reviewsPublishers ||
              handshakesAnalyzer ||
              diagnosesSelectedFile) ||
      sourceOnly &&
          (preparesAnalyzerInputs ||
              reviewsPublishers ||
              handshakesAnalyzer ||
              preparesWorkspace && !diagnosesSelectedFile) ||
      preparesAnalyzerInputs && !preparesWorkspace ||
      reviewsPublishers && (!preparesWorkspace || preparesAnalyzerInputs) ||
      handshakesAnalyzer &&
          (!preparesWorkspace || preparesAnalyzerInputs || reviewsPublishers) ||
      diagnosesSelectedFile &&
          (!preparesWorkspace ||
              preparesAnalyzerInputs ||
              reviewsPublishers ||
              handshakesAnalyzer) ||
      program !=
          (request._isJoint
              ? (jointPurpose == _JointOriginalPrecheckPurpose.markerProbe
                    ? _NativeFixedProgram.jointSourceFreeMarkerProbe
                    : jointPurpose ==
                          _JointOriginalPrecheckPurpose.outputRelease
                    ? _NativeFixedProgram.jointOutputReleasePrecheck
                    : jointPurpose == _JointOriginalPrecheckPurpose.inputCustody
                    ? _NativeFixedProgram.jointOriginalInputCustodyPrecheck
                    : jointPurpose == _JointOriginalPrecheckPurpose.sdkRead
                    ? _NativeFixedProgram.jointCapturedSdkReadPrecheck
                    : jointPurpose ==
                          _JointOriginalPrecheckPurpose.readonlyCapsule
                    ? _NativeFixedProgram.jointReadonlyCapsulePrecheck
                    : jointPurpose ==
                          _JointOriginalPrecheckPurpose.capturedSnapshot
                    ? _NativeFixedProgram.jointCapturedSnapshotPrecheck
                    : _NativeFixedProgram.jointParentPreflight)
              : diagnosesSelectedFile
              ? (sourceOnly
                    ? _NativeFixedProgram.sourceOnlyDiagnostics
                    : _NativeFixedProgram.stagingSelectedFileDiagnostics)
              : handshakesAnalyzer
              ? _NativeFixedProgram.stagingAnalyzerHandshake
              : reviewsPublishers
              ? _NativeFixedProgram.stagingPublisherReview
              : preparesAnalyzerInputs
              ? _NativeFixedProgram.stagingAnalyzerInputs
              : preparesWorkspace
              ? _NativeFixedProgram.stagingPrepare
              : (sourceOnly
                    ? _NativeFixedProgram.sourceOnlyStagingPreflight
                    : _NativeFixedProgram.stagingPreflight))) {
    throw StateError('Original parent purpose unavailable.');
  }
}

// Scratch-only private native seal. Minted only by closed original new-purpose
// path; serialized metadata never restores this issuer/endpoint/epoch identity.
String _jointOutputNativePipeInode(int native) =>
    BigInt.from(native).toUnsigned(64).toString();

enum _JointPrivateReleasePurpose { noOutput, marker }

final class _JointOutputInputSeal {
  static _JointOutputInputSeal _mint(
    OriginalDartStagingRequest request,
    Object issuer,
    ImportedLinkedDartOwnedPipes pipes,
    ImportedLinkedDartWorkspaceDirectories owner,
    Object epoch,
  ) => _mintFor(
    request,
    issuer,
    pipes,
    owner,
    epoch,
    _JointPrivateReleasePurpose.noOutput,
  );

  static _JointOutputInputSeal _mintMarker(
    OriginalDartStagingRequest request,
    Object issuer,
    ImportedLinkedDartOwnedPipes pipes,
    ImportedLinkedDartWorkspaceDirectories owner,
    Object epoch,
  ) => _mintFor(
    request,
    issuer,
    pipes,
    owner,
    epoch,
    _JointPrivateReleasePurpose.marker,
  );

  static _JointOutputInputSeal _mintFor(
    OriginalDartStagingRequest request,
    Object issuer,
    ImportedLinkedDartOwnedPipes pipes,
    ImportedLinkedDartWorkspaceDirectories owner,
    Object epoch,
    _JointPrivateReleasePurpose purpose,
  ) {
    if (!request._isJoint ||
        !pipes.prepared ||
        pipes._endpoints.length != 6 ||
        pipes._endpoints[0].original == null ||
        pipes._endpoints[1].original == null ||
        owner._closed ||
        owner._stopped ||
        !identical(owner._ownedPipes, pipes) ||
        !identical(owner._admissionOwner, issuer) ||
        !identical(owner._handoffEpoch, epoch)) {
      throw StateError('Joint output seal origin unavailable.');
    }
    return _JointOutputInputSeal._(
      request,
      issuer,
      pipes,
      owner,
      epoch,
      purpose,
    );
  }

  _JointOutputInputSeal._(
    this.request,
    this.issuer,
    this.pipes,
    this.originalOwner,
    this.epoch,
    this.purpose,
  ) : input = pipes._endpoints[0],
      writer = pipes._endpoints[1],
      inputStamp = pipes._endpoints[0].original!,
      writerStamp = pipes._endpoints[1].original! {
    if (!request._isJoint ||
        !pipes.prepared ||
        input.access != 0 ||
        writer.access != 1 ||
        !input.child ||
        writer.child) {
      throw StateError('Joint output input seal unavailable.');
    }
    verify();
    // Retain intent before native flag mutation; any failure is irreversible.
    _configureAttempted = true;
    input.verify(configured: true);
    final flags = _SpawnNative.statusFlags(input.fd, 3);
    if (flags < 0 || _PipeNative.set(input.fd, 4, flags | 4) != 0) {
      _failed = true;
      throw StateError('Joint output input configuration failed.');
    }
    input._jointOutputInput = this;
    input.verify(configured: true);
    verify();
  }
  final OriginalDartStagingRequest request;
  final Object issuer, epoch;
  final _JointPrivateReleasePurpose purpose;
  final ImportedLinkedDartWorkspaceDirectories originalOwner;
  final ImportedLinkedDartOwnedPipes pipes;
  final _NativePipeEndpoint input, writer;
  final _Stamp inputStamp, writerStamp;
  ImportedLinkedDartSpawnDescriptorPlan? _plan;
  ImportedLinkedDartSpawnSetup? _setup;
  String? _context;
  int? _pid;
  bool _configureAttempted = false, _failed = false;
  bool _releaseAttempted = false, _closeAttempted = false, _eofClosed = false;
  void verify() {
    if (_failed ||
        !request._isJoint ||
        !pipes.prepared ||
        originalOwner._closed ||
        originalOwner._stopped ||
        !identical(originalOwner._handoffEpoch, epoch) ||
        !identical(originalOwner._ownedPipes, pipes) ||
        !identical(originalOwner._admissionOwner, issuer) ||
        !identical(pipes._issuer, issuer) ||
        pipes._digest != request.digest ||
        !identical(pipes._endpoints[0], input) ||
        !identical(pipes._endpoints[1], writer) ||
        !identical(input.original, inputStamp) ||
        !identical(writer.original, writerStamp) ||
        input.closed ||
        input.closeAttempted ||
        _closeAttempted && !_eofClosed ||
        _plan != null &&
            (!identical(_plan!._jointOutputSeal, this) ||
                !identical(_setup?._jointOutputSeal, this) ||
                _plan!._digest != request.digest ||
                !identical(_plan!._issuer, issuer))) {
      throw StateError('Joint output input seal retired.');
    }
    input.verify(configured: true);
    if (!_eofClosed) {
      writer.verify(configured: true);
    } else if (!writer.closed || !writer.closeAttempted) {
      throw StateError('Joint output EOF closure differs.');
    }
  }

  bool _ownsSource(_NativeSpawnSource source) =>
      !_failed &&
      _configureAttempted &&
      source.target == 0 &&
      source.fd == input.fd &&
      identical(source.original, inputStamp) &&
      identical(input._jointOutputInput, this);
  void bind(
    ImportedLinkedDartSpawnDescriptorPlan plan,
    ImportedLinkedDartSpawnSetup setup,
    String context,
  ) {
    if (_plan != null ||
        _setup != null ||
        _context != null ||
        plan._digest != request.digest ||
        !identical(plan._issuer, issuer) ||
        !identical(plan._jointOutputSeal, this) ||
        !identical(setup._jointOutputSeal, this)) {
      _failed = true;
      throw StateError('Joint output seal binding differs.');
    }
    verify();
    _plan = plan;
    _setup = setup;
    _context = context;
  }

  List<Object> get _facts => [
    inputStamp.device,
    _jointOutputNativePipeInode(inputStamp.inode),
    inputStamp.mode,
    inputStamp.links,
    inputStamp.uid,
    inputStamp.gid,
    0,
    true,
    true,
  ];
  String carrier(String context, ImportedLinkedDartSpawnSetup setup) {
    verify();
    if (!setup.descriptorsInstalled ||
        !identical(setup, _setup) ||
        context != _context ||
        !identical(_plan?._jointOutputSeal, this)) {
      throw StateError('Joint output carrier unavailable.');
    }
    final value = jsonEncode({
      'version': 1,
      'scope': purpose == _JointPrivateReleasePurpose.marker
          ? 'asg-joint-original-marker-input-carrier'
          : 'asg-joint-original-output-input-carrier',
      'context': context,
      'stdin': _facts,
    });
    if (utf8.encode(value).length > 8192) {
      throw const FormatException('Joint output input carrier exceeds bound.');
    }
    return value;
  }

  String takeRelease(int child, ImportedLinkedDartWorkspaceLaunch launch) {
    if (_releaseAttempted) {
      throw StateError('Joint output release already attempted.');
    }
    _releaseAttempted = true;
    verify();
    if (_setup?.descriptorsInstalled != true ||
        _plan == null ||
        child <= 1 ||
        launch.contextJson != _context ||
        launch.requestDigest != request.digest) {
      _failed = true;
      throw StateError('Joint output release binding differs.');
    }
    _pid = child;
    return '${jsonEncode({
      'version': 1,
      'scope': purpose == _JointPrivateReleasePurpose.marker ? 'asg-joint-original-marker-release' : 'asg-joint-original-output-custody-release',
      'pid': child,
      'nonce': launch.nonce,
      'context_sha256': sha256.convert(utf8.encode(launch.contextJson)).toString(),
      'request_sha256': request.digest,
      'staging_identity': [jsonDecode(launch.contextJson)['staging_device'], jsonDecode(launch.contextJson)['staging_inode']],
      'action': purpose == _JointPrivateReleasePurpose.marker ? 'source-free-marker-and-retire' : 'probe-owned-output-and-retire',
    })}\n';
  }

  void closeForEOF(int child) {
    if (!_releaseAttempted || _pid != child || _closeAttempted) {
      _failed = true;
      throw StateError('Joint output EOF close unavailable.');
    }
    verify();
    _closeAttempted = true;
    try {
      writer.close((_, _) {
        // Trusted no-argument fault seam AFTER native close, BEFORE ack only.
        // Existing endpoint close retains attempted state before this callback.
        originalOwner._afterJointReleaseClose?.call();
      });
      _eofClosed = true;
      verify();
    } catch (_) {
      _failed = true;
      rethrow;
    }
  }

  bool _permitsClosedWriter(_NativePipeEndpoint endpoint) =>
      !_failed &&
      _eofClosed &&
      identical(endpoint, writer) &&
      endpoint.closed &&
      endpoint.closeAttempted;
}

final class _NativeStagingCallAdmission {
  _NativeStagingCallAdmission(
    this.request,
    this.issuer,
    this.launch,
    this.setup,
    this.plan,
    this.stage,
    this.checkOwner, {
    this.preparesWorkspace = false,
    this.preparesAnalyzerInputs = false,
    this.reviewsPublishers = false,
    this.handshakesAnalyzer = false,
    this.diagnosesSelectedFile = false,
    this.sourceOnly = false,
    this.jointPurpose = _JointOriginalPrecheckPurpose.parentOnly,
  });
  final _JointOriginalPrecheckPurpose jointPurpose;
  final OriginalDartStagingRequest request;
  final Object issuer;
  final ImportedLinkedDartWorkspaceLaunch launch;
  final ImportedLinkedDartSpawnSetup setup;
  final ImportedLinkedDartSpawnDescriptorPlan plan;
  final _NativeWorkspaceParentHandle stage;
  final void Function() checkOwner;
  final bool preparesWorkspace,
      preparesAnalyzerInputs,
      reviewsPublishers,
      handshakesAnalyzer,
      diagnosesSelectedFile,
      sourceOnly;
  _NativeFixedCall? _call;
  bool _failed = false;
  void bind(_NativeFixedCall call) {
    if (_call != null || _failed) {
      _failed = true;
      throw StateError('Original staging invocation already consumed.');
    }
    _call = call; // Before any current-owner callback.
    call._stagingAdmission = this;
    verify(call);
  }

  void verify(_NativeFixedCall call) {
    try {
      _requireOriginalParentPurpose(
        request,
        call._program,
        jointPurpose: jointPurpose,
        sourceOnly: sourceOnly,
        preparesWorkspace: preparesWorkspace,
        preparesAnalyzerInputs: preparesAnalyzerInputs,
        reviewsPublishers: reviewsPublishers,
        handshakesAnalyzer: handshakesAnalyzer,
        diagnosesSelectedFile: diagnosesSelectedFile,
      );
      if (_failed ||
          !identical(_call, call) ||
          call.entered ||
          call._disposed ||
          !identical(call._setup, setup) ||
          call._context != launch.contextJson ||
          request.digest != launch.requestDigest ||
          (sourceOnly
              ? request.supportManifest != null
              : request.supportManifest == null) ||
          plan._digest != request.digest ||
          !identical(plan._issuer, issuer) ||
          !plan._staging ||
          !setup.descriptorsInstalled) {
        throw StateError('Original staging invocation unavailable.');
      }
      checkOwner();
      final context = jsonDecode(launch.contextJson) as Map<String, dynamic>;
      final source = plan._sources.singleWhere((source) => source.target == 92);
      if (context['version'] is! int ||
          context['version'] !=
              (request._isJoint
                  ? 5
                  : sourceOnly
                  ? 4
                  : 3) ||
          context['scope'] !=
              (request._isJoint
                  ? 'imported-joint-dart-source-only-staging-launch'
                  : sourceOnly
                  ? 'imported-linked-dart-source-only-staging-launch'
                  : 'imported-linked-dart-staging-launch') ||
          context['staging_device'] != stage.original.device ||
          context['staging_inode'] != stage.original.inode ||
          source.fd != stage.fd ||
          !source.original!.sameFile(stage.original)) {
        throw StateError('Original staging creator differs.');
      }
      if (jointPurpose == _JointOriginalPrecheckPurpose.outputRelease ||
          jointPurpose == _JointOriginalPrecheckPurpose.markerProbe) {
        final seal = setup._jointOutputSeal;
        if (seal == null ||
            !identical(plan._jointOutputSeal, seal) ||
            !identical(seal.request, request) ||
            !identical(seal.issuer, issuer) ||
            seal.purpose !=
                (jointPurpose == _JointOriginalPrecheckPurpose.markerProbe
                    ? _JointPrivateReleasePurpose.marker
                    : _JointPrivateReleasePurpose.noOutput)) {
          throw StateError('Joint output invocation seal differs.');
        }
        seal.verify();
      }
      stage.verify();
      plan._verify(); // Final actual source metadata fence, no callbacks after it.
      if (_failed ||
          diagnosesSelectedFile &&
              (!preparesWorkspace ||
                  preparesAnalyzerInputs ||
                  reviewsPublishers ||
                  handshakesAnalyzer) ||
          !identical(_call, call) ||
          call.entered ||
          call._disposed) {
        throw StateError('Original staging invocation changed.');
      }
    } catch (_) {
      _failed = true;
      rethrow;
    }
  }
}

// Fixed v3 purposes. Input-only by default; staging requires an original
// one-way output-phase callback before its one-use release can be written.
String _jointOutputReleaseFrame(
  OriginalDartStagingRequest request,
  String context,
  int child,
  String nonce,
  List<int> transport,
  List<int> workspace,
  List<int> staging, {
  required bool ready,
  bool marker = false,
}) {
  if (!request._isJoint ||
      child <= 1 ||
      transport.length != 9 ||
      workspace.length != 9 ||
      staging.length != 9) {
    throw StateError('Joint output release frame unavailable.');
  }
  final intent = jsonDecode(request.requestJson) as Map<String, dynamic>;
  return '${jsonEncode({
    'version': 1,
    'scope': marker
        ? 'asg-joint-original-marker-ready'
        : ready
        ? 'asg-joint-original-output-release-ready'
        : 'asg-joint-original-output-release-precheck',
    'pid': child,
    'nonce': nonce,
    'context_sha256': sha256.convert(utf8.encode(context)).toString(),
    'request_sha256': request.digest,
    'transport': transport,
    'workspace': workspace,
    'staging': staging,
    'captured_files': 5,
    'prechecked_modules': 4,
    'owner_matched': true,
    'owner_closed': !ready,
    'sdk_identity_matched': true,
    'sdk_identity_sha256': sha256.convert(utf8.encode(intent['sdk_identity'] as String)).toString(),
    'nested_request_sha256': sha256.convert(utf8.encode(intent['sdk_review_request'] as String)).toString(),
    if (!ready) ...{'release_bound': true, 'output_created': false, 'writable_grant': false},
  })}\n';
}

String _jointCapturedPrecheckFrame(
  OriginalDartStagingRequest request,
  String context,
  int child,
  String nonce,
  List<int> transport,
  List<int> workspace,
  List<int> staging, [
  _JointOriginalPrecheckPurpose purpose =
      _JointOriginalPrecheckPurpose.capturedSnapshot,
]) {
  if (!request._isJoint ||
      child <= 1 ||
      transport.length != 9 ||
      workspace.length != 9 ||
      staging.length != 9) {
    throw StateError('Joint captured precheck frame unavailable.');
  }
  final intent = jsonDecode(request.requestJson) as Map<String, dynamic>;
  return '${jsonEncode({
    'version': 1,
    'scope': purpose == _JointOriginalPrecheckPurpose.inputCustody
        ? 'asg-joint-original-input-custody-precheck'
        : purpose == _JointOriginalPrecheckPurpose.sdkRead
        ? 'asg-joint-original-sdk-read-precheck'
        : purpose == _JointOriginalPrecheckPurpose.readonlyCapsule
        ? 'asg-joint-original-readonly-capsule'
        : 'asg-joint-original-captured-precheck',
    'pid': child,
    'nonce': nonce,
    'context_sha256': sha256.convert(utf8.encode(context)).toString(),
    'request_sha256': request.digest,
    'transport': transport,
    'workspace': workspace,
    'staging': staging,
    'captured_files': 5,
    'prechecked_modules': 4,
    if (purpose == _JointOriginalPrecheckPurpose.readonlyCapsule || purpose == _JointOriginalPrecheckPurpose.sdkRead || purpose == _JointOriginalPrecheckPurpose.inputCustody) ...{'owner_matched': true, 'owner_closed': true},
    if (purpose == _JointOriginalPrecheckPurpose.sdkRead || purpose == _JointOriginalPrecheckPurpose.inputCustody) ...{
      'sdk_identity_matched': true,
      if (purpose == _JointOriginalPrecheckPurpose.inputCustody) ...{'input_parent_count': 2, 'input_retired': true},
      'sdk_identity_sha256': sha256.convert(utf8.encode(intent['sdk_identity'] as String)).toString(),
    },
    'nested_request_sha256': sha256.convert(utf8.encode(intent['sdk_review_request'] as String)).toString(),
  })}\n';
}

final class _NativeStagingPreflightProbe {
  _NativeStagingPreflightProbe(
    this.request,
    this.issuer,
    this.pipes,
    this.launch,
    this.transport,
    this.workspace,
    this.staging,
    this.startup,
    this.createCall,
    this.admission,
    this.checkOwner,
    this.afterGroup,
    this.afterFrame, {
    this.beginOutput,
    this.afterResult,
  }) {
    unawaited(
      _result.future.then<void>((_) {}, onError: (Object _, StackTrace _) {}),
    );
  }
  final OriginalDartStagingRequest request;
  final Object issuer;
  final ImportedLinkedDartOwnedPipes pipes;
  final ImportedLinkedDartWorkspaceLaunch launch;
  final List<int> transport, workspace, staging;
  final _NativeObserverStartup startup;
  final _NativeFixedCall Function() createCall;
  final _NativeStagingCallAdmission admission;
  final void Function() checkOwner;
  final void Function()? afterGroup, afterFrame, beginOutput, afterResult;
  ImportedLinkedDartBoundedReleaseWrite? _releaseWriter;
  _NativeMarkerExchange? _markerExchange;
  bool _markerAckBoundaryObserved = false;
  final _result = Completer<void>(), _done = Completer<void>();
  _NativeFixedCall? _call;
  ImportedLinkedDartSpawnPublication? _publication;
  ImportedLinkedDartDiagnosticsObservation? diagnosticsObservation;
  bool _started = false, _stopped = false, succeeded = false;
  Future<void> get result => _result.future;
  Future<void> get settled => _done.future;
  bool get nativeEntered => _call?.entered == true;
  bool get processSettled =>
      !nativeEntered ||
      (_publication?.processSettled == true && !_publication!.ownershipUnknown);
  void stop() {
    _stopped = true;
    succeeded = false;
    _releaseWriter?.stop();
    _publication?.stop();
  }

  void _check() {
    if (_stopped) throw StateError('Staging preflight stopped.');
    startup.remaining();
    checkOwner();
    startup.remaining();
    if (_stopped) throw StateError('Staging preflight stopped.');
  }

  Future<void> _pause() async {
    _check();
    await Future<void>.delayed(const Duration(milliseconds: 5));
    _check();
  }

  List<int>? _read(int index, Pointer<Uint8> buffer) {
    for (var attempt = 0; attempt < 8; attempt++) {
      _check();
      final endpoint = pipes._endpoints[index];
      endpoint.verify(configured: true);
      final count = _TransportNative.read(endpoint.fd, buffer, 2049);
      final error = count < 0 ? _Stamp._errno().value : 0;
      _check();
      if (count > 0 && count <= 2049) {
        return Uint8List.fromList(buffer.asTypedList(count));
      }
      if (count == -1 && error == 35) return null;
      if (count == -1 && error == 4) continue;
      if (admission.jointPurpose == _JointOriginalPrecheckPurpose.markerProbe) {
        _markerExchange?._failed = true;
      }
      throw StateError('Staging preflight pipe closed or failed.');
    }
    if (admission.jointPurpose == _JointOriginalPrecheckPurpose.markerProbe) {
      _markerExchange?._failed = true;
    }
    throw StateError('Staging preflight interruption bound exceeded.');
  }

  void _stderr(Pointer<Uint8> buffer) {
    if (_read(4, buffer) != null) throw StateError('Staging preflight stderr.');
  }

  Future<void> run() {
    if (_started) throw StateError('Staging preflight already attempted.');
    _started = true;
    unawaited(
      _execute()
          .then<void>(
            (_) => _result.complete(),
            onError: (Object e, StackTrace s) => _result.completeError(e, s),
          )
          .whenComplete(() => _done.complete()),
    );
    return result;
  }

  final _markerErrors = <int>[];
  void _markerStderr(List<int> bytes) {
    _markerErrors.addAll(bytes);
    const expected = 'Joint marker terminal refused or stopped.\n';
    final encoded = ascii.encode(expected);
    if (_markerErrors.length > encoded.length ||
        !_markerErrors.asMap().entries.every(
          (e) => encoded[e.key] == e.value,
        )) {
      _markerExchange?._failed = true;
      throw StateError('Unexpected marker stderr.');
    }
  }

  Future<void> _runMarker(int child, Pointer<Uint8> buffer) async {
    if (beginOutput != null ||
        afterResult != null ||
        admission.preparesWorkspace) {
      throw StateError('Marker purpose cannot enter a legacy output route.');
    }
    final seal = admission.setup._jointOutputSeal!;
    final guard = seal.originalOwner._markerRetirement;
    if (guard == null || !identical(guard.probe, this)) {
      throw StateError('Marker retirement guard unavailable.');
    }
    final exchange = _NativeMarkerExchange._(
      _jointOutputReleaseFrame(
        request,
        launch.contextJson,
        child,
        launch.nonce,
        transport,
        workspace,
        staging,
        ready: true,
        marker: true,
      ),
    );
    _markerExchange = exchange;
    while (!exchange.ready && exchange.terminal == null) {
      final out = _read(2, buffer);
      if (out != null) exchange.add(out);
      final err = _read(4, buffer);
      if (err != null) _markerStderr(err);
      if (!exchange.ready && exchange.terminal == null) await _pause();
    }
    if (exchange.terminal != null) {
      throw StateError('Marker refused before release.');
    }
    afterFrame?.call();
    _check();
    final release = utf8.encode(seal.takeRelease(child, launch));
    if (release.isEmpty || release.length > 1024) {
      throw const FormatException('Marker release exceeds bound.');
    }
    buffer.asTypedList(release.length).setAll(0, release);
    exchange.beginRelease();
    guard.beforeByteZero();
    final writer = ImportedLinkedDartBoundedReleaseWrite._(
      release.length,
      (offset, remaining) {
        _check();
        seal.verify();
        if (!identical(pipes._endpoints[1], seal.writer)) {
          throw StateError('Marker release writer differs.');
        }
        seal.writer.verify(configured: true);
        final count = _TransportNative.write(
          seal.writer.fd,
          buffer + offset,
          remaining,
        );
        return (count, count < 0 ? _Stamp._errno().value : 0);
      },
      _check,
      _pause,
    );
    _releaseWriter = writer;
    await writer.run();
    if (!writer.succeeded) throw StateError('Marker release incomplete.');
    exchange.noteWriteComplete();
    seal.closeForEOF(child);
    exchange.noteEOFClosed();
    _check();
    while (exchange.terminal == null) {
      final out = _read(2, buffer);
      if (out != null) exchange.add(out);
      final err = _read(4, buffer);
      if (err != null) _markerStderr(err);
      if (exchange.terminal == null) await _pause();
    }
    exchange.finish();
    int? status;
    while ((status = _publication!._ops!.pollExit(child)) == null) {
      final trailing = _read(2, buffer);
      if (trailing != null) exchange.add(trailing);
      final err = _read(4, buffer);
      if (err != null) _markerStderr(err);
      await _pause();
    }
    _check();
    if (status != 0 ||
        !exchange.terminal!.complete ||
        _markerErrors.isNotEmpty) {
      throw StateError('Marker did not complete.');
    }
  }

  // Called ONLY after this original child/group has settled. No active epoch is
  // restored; exact retained endpoint identities permit bounded cleanup reads.
  void _collectSettledMarker(Pointer<Uint8> buffer) {
    final seal = admission.setup._jointOutputSeal!;
    final guard = seal.originalOwner._markerRetirement!;
    guard.verifySettledRead();
    final exchange = _markerExchange;
    if (exchange == null) return;
    // A Stop thrown after native close may precede its active-epoch verify.
    // These concrete close facts are cleanup evidence, never a new write grant.
    if (exchange.writeComplete &&
        !exchange.eofClosed &&
        seal._eofClosed &&
        seal._closeAttempted &&
        seal.writer.closed &&
        seal.writer.closeAttempted) {
      exchange.noteEOFClosed();
    }
    for (final index in [2, 4]) {
      var drained = false;
      for (var attempt = 0; attempt < 8; attempt++) {
        guard.verifySettledRead();
        final endpoint = pipes._endpoints[index];
        endpoint.verify(configured: true);
        final count = _TransportNative.read(endpoint.fd, buffer, 2049);
        final error = count < 0 ? _Stamp._errno().value : 0;
        guard.verifySettledRead();
        if (count > 0 && count <= 2049) {
          final bytes = Uint8List.fromList(buffer.asTypedList(count));
          if (index == 2) {
            exchange.add(bytes);
          } else {
            _markerStderr(bytes);
          }
          continue;
        }
        if (count == -1 && error == 4) continue;
        if (count == 0 || count == -1 && error == 35) {
          drained = true;
          break;
        }
        throw StateError('Settled marker pipe unavailable.');
      }
      if (!drained) {
        throw StateError('Settled marker read interruption bound exceeded.');
      }
    }
    exchange.finish();
    if (exchange.terminal!.complete && _markerErrors.isNotEmpty ||
        _markerErrors.isNotEmpty &&
            ascii.decode(_markerErrors) !=
                'Joint marker terminal refused or stopped.\n') {
      throw StateError('Marker terminal diagnostics differ.');
    }
    if (exchange.terminal!.knownRetired && guard.entered) {
      // Test-only no-argument boundary AFTER original child/group settlement and
      // exact known record, BEFORE every independent native ACK metadata fence.
      if (_markerAckBoundaryObserved) {
        throw StateError('Marker ACK boundary already observed.');
      }
      _markerAckBoundaryObserved = true;
      seal.originalOwner._beforeJointMarkerAck?.call();
      guard.verifySettledRead();
      seal.originalOwner._confirmMarkerRetirement(guard);
    }
  }

  Future<void> _execute() async {
    Pointer<Uint8>? buffer;
    var collected = false;
    var markerFinalized = false;
    try {
      _check();
      final call = createCall();
      _call = call;
      admission.bind(call);
      call.verifyArguments();
      call._requireInvocationAdmission();
      final publication = ImportedLinkedDartSpawnPublication._(
        request,
        issuer,
        _check,
        call.invoke,
        _SpawnNative.waitPid,
        _SpawnNative.killPid,
        () => _Stamp._errno().value,
        null,
        null,
        null,
      );
      _publication = publication;
      publication._parentStart(request: request, issuer: issuer);
      _check();
      final child = publication._publishedPid!;
      publication._attempt.observeGroup(
        childPid: child,
        observedGroup: _SpawnNative.getGroup(child),
      );
      afterGroup?.call();
      _check();
      if (admission.jointPurpose == _JointOriginalPrecheckPurpose.markerProbe) {
        buffer = _Stamp._allocate(2049).cast<Uint8>();
        if (buffer.address == 0) throw StateError('Marker buffer unavailable.');
        await _runMarker(child, buffer);
        collected = true;
        return;
      }
      final frame = ImportedLinkedDartNativeMetadataFrame._(
        admission.jointPurpose == _JointOriginalPrecheckPurpose.outputRelease
            ? _jointOutputReleaseFrame(
                request,
                launch.contextJson,
                child,
                launch.nonce,
                transport,
                workspace,
                staging,
                ready: true,
              )
            : admission.jointPurpose != _JointOriginalPrecheckPurpose.parentOnly
            ? _jointCapturedPrecheckFrame(
                request,
                launch.contextJson,
                child,
                launch.nonce,
                transport,
                workspace,
                staging,
                admission.jointPurpose,
              )
            : '${jsonEncode({'version': 1, 'scope': request._isJoint ? 'asg-joint-original-parent-preflight' : 'asg-linked-staging-parent-preflight', 'pid': child, 'nonce': launch.nonce, 'context_sha256': sha256.convert(utf8.encode(launch.contextJson)).toString(), 'request_sha256': request.digest, 'transport': transport, 'workspace': workspace, 'staging': staging, 'captured_files': 5})}\n',
        2048,
      );
      buffer = _Stamp._allocate(2049).cast<Uint8>();
      if (buffer.address == 0) {
        throw StateError('Staging preflight buffer unavailable.');
      }
      while (!frame.complete) {
        final bytes = _read(2, buffer);
        if (bytes != null) frame.add(bytes);
        _stderr(buffer);
        if (!frame.complete) await _pause();
      }
      frame.finish();
      afterFrame?.call();
      _check();
      if (admission.jointPurpose ==
          _JointOriginalPrecheckPurpose.outputRelease) {
        if (beginOutput != null ||
            afterResult != null ||
            admission.preparesWorkspace) {
          throw StateError('Joint release precheck cannot enter output.');
        }
        final seal = admission.setup._jointOutputSeal!;
        seal.verify();
        final release = utf8.encode(seal.takeRelease(child, launch));
        if (release.isEmpty || release.length > 1024) {
          throw const FormatException('Joint release exceeds bound.');
        }
        buffer.asTypedList(release.length).setAll(0, release);
        final writer = ImportedLinkedDartBoundedReleaseWrite._(
          release.length,
          (offset, remaining) {
            _check();
            seal.verify();
            final input = pipes._endpoints[1];
            if (!identical(input, seal.writer)) {
              throw StateError('Joint release writer differs.');
            }
            input.verify(configured: true);
            final count = _TransportNative.write(
              input.fd,
              buffer! + offset,
              remaining,
            );
            return (count, count < 0 ? _Stamp._errno().value : 0);
          },
          _check,
          _pause,
        );
        _releaseWriter = writer;
        await writer.run();
        _check();
        seal.verify();
        if (!writer.succeeded) throw StateError('Joint release incomplete.');
        // EOF is required by child; close original native writer, never a caller fd.
        seal.closeForEOF(child);
        _check();
        final completion = ImportedLinkedDartNativeMetadataFrame._(
          _jointOutputReleaseFrame(
            request,
            launch.contextJson,
            child,
            launch.nonce,
            transport,
            workspace,
            staging,
            ready: false,
          ),
          2048,
        );
        while (!completion.complete) {
          final bytes = _read(2, buffer);
          if (bytes != null) completion.add(bytes);
          _stderr(buffer);
          if (!completion.complete) await _pause();
        }
        completion.finish();
        _check();
        seal.verify();
      } else if (beginOutput != null) {
        if (!admission.preparesWorkspace ||
            (admission.sourceOnly
                ? request.supportManifest != null
                : request.supportManifest == null)) {
          throw StateError('Original staging output purpose differs.');
        }
        final release = utf8.encode(
          '${jsonEncode({'version': 1, 'scope': 'asg-linked-staging-parent-release', 'pid': child, 'nonce': launch.nonce, 'context_sha256': sha256.convert(utf8.encode(launch.contextJson)).toString(), 'action': admission.sourceOnly
              ? 'source-only-diagnostics-and-retire'
              : admission.diagnosesSelectedFile
              ? 'selected-file-diagnostics-and-retire'
              : admission.handshakesAnalyzer
              ? 'analyzer-handshake-and-retire'
              : admission.reviewsPublishers
              ? 'review-publishers-and-retire'
              : admission.preparesAnalyzerInputs
              ? 'stage-analyzer-inputs-and-retire'
              : 'stage-and-retire'})}\n',
        );
        if (release.isEmpty || release.length > 1024) {
          throw const FormatException('Staging release exceeds bound.');
        }
        buffer.asTypedList(release.length).setAll(0, release);
        _check();
        // Conservatively irreversible BEFORE even a partial write: a child
        // may receive the final byte while this owner is being stopped.
        beginOutput!();
        _check();
        final writer = ImportedLinkedDartBoundedReleaseWrite._(
          release.length,
          (offset, remaining) {
            final input = pipes._endpoints[1];
            input.verify(configured: true);
            final count = _TransportNative.write(
              input.fd,
              buffer! + offset,
              remaining,
            );
            return (count, count < 0 ? _Stamp._errno().value : 0);
          },
          _check,
          _pause,
        );
        _releaseWriter = writer;
        await writer.run();
        _check();
        if (!writer.succeeded) throw StateError('Staging release incomplete.');
        if (admission.diagnosesSelectedFile) {
          final result = ImportedLinkedDartNativeDiagnosticsResultFrame._(
            request._linkedOnly,
            launch,
            child,
            sourceOnly: admission.sourceOnly,
          );
          while (!result.complete) {
            final bytes = _read(2, buffer);
            if (bytes != null) {
              result.add(bytes);
              if (result._bytes.isNotEmpty && result._bytes.last == 10) {
                result.finish();
              }
            }
            _stderr(buffer);
            if (!result.complete) await _pause();
          }
          diagnosticsObservation = result.observation;
        } else {
          final manifest = request.supportManifest!;
          final result = ImportedLinkedDartNativeMetadataFrame._(
            '${jsonEncode({'version': 1, 'scope': admission.handshakesAnalyzer
                ? 'asg-linked-staging-handshake-result'
                : admission.reviewsPublishers
                ? 'asg-linked-staging-publisher-result'
                : admission.preparesAnalyzerInputs
                ? 'asg-linked-staging-analyzer-input-result'
                : 'asg-linked-staging-parent-result', 'pid': child, 'nonce': launch.nonce, 'context_sha256': sha256.convert(utf8.encode(launch.contextJson)).toString(), 'request_sha256': request.digest, 'staged': true, 'retired': true, 'source_files': manifest.files.length + 1, 'source_bytes': manifest.aggregateBytes, if (admission.preparesAnalyzerInputs) 'analyzer_inputs': true, if (admission.preparesAnalyzerInputs) 'work_files': 2, if (admission.reviewsPublishers || admission.handshakesAnalyzer) 'publisher_checked': true, if (admission.reviewsPublishers || admission.handshakesAnalyzer) 'components': 2, if (admission.handshakesAnalyzer) 'protocol_version': '1.40.1', if (admission.handshakesAnalyzer) 'shutdown_completed': true})}\n',
            2048,
          );
          while (!result.complete) {
            final bytes = _read(2, buffer);
            if (bytes != null) result.add(bytes);
            _stderr(buffer);
            if (!result.complete) await _pause();
          }
          result.finish();
        }
        afterResult?.call();
        _check();
      } else if (admission.preparesWorkspace) {
        throw StateError('Original staging release callback missing.');
      }
      int? status;
      while ((status = publication._ops!.pollExit(child)) == null) {
        if (_read(2, buffer) != null) {
          throw StateError('Trailing staging preflight output.');
        }
        _stderr(buffer);
        await _pause();
      }
      _check();
      if (status != 0 || _read(2, buffer) != null) {
        throw StateError('Staging preflight exit unavailable.');
      }
      _stderr(buffer);
      _check();
      collected = true;
    } finally {
      try {
        await _publication?.settle();
        if (admission.jointPurpose ==
                _JointOriginalPrecheckPurpose.markerProbe &&
            nativeEntered &&
            buffer != null &&
            buffer.address != 0) {
          _collectSettledMarker(buffer);
          markerFinalized = true;
        }
      } finally {
        final markerPurpose =
            admission.jointPurpose == _JointOriginalPrecheckPurpose.markerProbe;
        succeeded =
            collected &&
            processSettled &&
            !_stopped &&
            (!markerPurpose || markerFinalized);
        if (buffer != null && buffer.address != 0) _Stamp._free(buffer.cast());
        _call?.dispose();
        // Marker success returns from the try body. A later Stop must also
        // refuse that pending return, after all original resources settle.
        // Preserve original collector exceptions when finalization itself fails.
        if (markerPurpose && collected && markerFinalized && !succeeded) {
          throw StateError('Marker stopped during settled retirement.');
        }
      }
    }
    _check();
    if (!succeeded) throw StateError('Staging preflight did not settle.');
  }
}

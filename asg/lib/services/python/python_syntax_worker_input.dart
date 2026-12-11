// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'dart:async';

import '../../models/python/python_syntax_review.dart';
import 'python_syntax_transport.dart';
import 'python_syntax_wire_codec.dart';

/// An already-owned worker input only; no process/path/command API is admitted.
/// A failed write can follow accepted bytes, so callers must never replay it.
/// close acknowledges this input boundary only, not child/native cleanup. A
/// retry may succeed only with fresh settlement evidence; repeatedly returning
/// an IOSink's failed done future neither retries nor confirms physical release.
abstract interface class PythonSyntaxWorkerInput {
  static final Expando<bool> _claimed = Expando(
    'Python worker input ownership',
  );

  static void claim(PythonSyntaxWorkerInput input) {
    if (_claimed[input] == true) {
      throw StateError('Python worker input already has an owner.');
    }
    _claimed[input] = true;
  }

  Future<void> write(List<int> bytes);
  Future<void> close();
}

/// Already-owned physical control writer. close confirms this physical input
/// boundary, not child cleanup; neither operation may join the delivery/reader
/// futures. A failed write may have accepted bytes. No default is supplied.
abstract interface class PythonSyntaxSupervisorWriter
    implements PythonSyntaxWorkerInput {}

/// Injected logical supervisor input, never a native session or cleanup receipt.
/// The future session owner must bind Stop and physical release separately.
/// Failed frame writes are uncertain: no frame is retried or appended afterward.
class PythonSyntaxSupervisorInput implements PythonSyntaxWorkerInput {
  PythonSyntaxSupervisorInput(this._physical) {
    PythonSyntaxWorkerInput.claim(_physical);
  }

  final PythonSyntaxSupervisorWriter _physical;
  Future<void> _tail = Future.value();
  Future<void>? _closing, _stopping, _releasing;
  bool _started = false, _written = false, _closed = false;
  bool _closeRequested = false;
  bool _revoked = false, _uncertain = false, _releaseRequested = false;
  bool _physicallyClosed = false;

  bool get writeUncertain => _uncertain;
  bool get physicalInputReleased => _physicallyClosed;

  Future<void> _queue(Future<void> Function() action) {
    final result = _tail.then((_) => action());
    // Observe failure without making it disappear from the caller's future.
    _tail = result.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return result;
  }

  Future<void> _frame(List<int> bytes) async {
    if (_uncertain || _releaseRequested) {
      throw const PythonSyntaxCleanupFailure();
    }
    try {
      await _physical.write(bytes);
    } catch (_) {
      _uncertain = _revoked = true;
      throw const PythonSyntaxCleanupFailure();
    }
  }

  @override
  Future<void> write(List<int> raw) {
    if (_started || _closeRequested || _revoked || _releaseRequested) {
      return Future.error(const FormatException('Supervisor input refused.'));
    }
    _started = true; // Reserve before reading even the caller's byte list.
    final List<int> frame;
    try {
      frame = PythonSyntaxWireCodec.encodeSupervisorWorkerRequest(raw);
    } catch (_) {
      _revoked = true;
      return Future.error(const FormatException('Supervisor input refused.'));
    }
    return _queue(() async {
      if (_revoked || _releaseRequested) {
        throw const FormatException('Supervisor input revoked.');
      }
      await _frame(frame);
      _written = true;
      if (_revoked) throw const FormatException('Supervisor input revoked.');
    });
  }

  @override
  Future<void> close() {
    _closeRequested = true;
    // Positive physical release supplies fresh input-boundary evidence after
    // an earlier uncertain EOF. It never supplies child cleanup evidence.
    if (_physicallyClosed || _closed) return Future.value();
    return _closing ??= _queue(() async {
      if (_uncertain) throw const PythonSyntaxCleanupFailure();
      if (_written && !_revoked && !_releaseRequested) {
        await _frame(PythonSyntaxWireCodec.encodeSupervisorEof());
      }
      _closed = true;
    });
  }

  /// Acknowledges only local Stop-frame acceptance, not observed worker exit.
  Future<void> requestStop() {
    _revoked = true; // Fence queued work before waiting for the current writer.
    if (_physicallyClosed) return Future.value();
    return _stopping ??= _queue(() async {
      await _frame(PythonSyntaxWireCodec.encodeSupervisorStop());
    });
  }

  /// Explicit owned physical-input close. Errors retain ownership; an explicit
  /// retry must get fresh positive confirmation from this same port.
  Future<void> release() {
    _revoked = _releaseRequested = true;
    if (_physicallyClosed) return Future.value();
    final pending = _releasing;
    if (pending != null) return pending;
    final result = _queue(() async {
      try {
        await _physical.close();
        _physicallyClosed = true;
      } catch (_) {
        throw const PythonSyntaxCleanupFailure();
      }
    });
    _releasing = result;
    unawaited(
      result.then<void>(
        (_) {
          _releasing = null;
        },
        onError: (Object _, StackTrace _) {
          _releasing = null;
        },
      ),
    );
    return result;
  }
}

/// Delivers one bounded request, awaiting its write before EOF.
/// Input closure is NOT proof of worker exit or process resource cleanup.
class PythonSyntaxWorkerInputDelivery {
  PythonSyntaxWorkerInputDelivery(this._input) {
    PythonSyntaxWorkerInput.claim(_input);
  }

  final PythonSyntaxWorkerInput _input;
  final Completer<void> _released = Completer<void>();
  bool _started = false, _closed = false, _failed = false;
  Future<void>? _closing;

  bool get cleanupRequired => _failed;
  bool get inputClosed => _closed;

  /// Settles only after successful input closure, including recovery retries.
  Future<void> get inputReleased => _released.future;

  Future<void> deliver(
    PythonSyntaxRequest request, {
    required bool Function() revoked,
  }) async {
    if (_started) {
      throw StateError('Python worker input delivery already started.');
    }
    _started = true;
    try {
      if (revoked()) throw const FormatException('Input delivery revoked.');
      await _input.write(PythonSyntaxWireCodec.encode(request));
      if (revoked()) throw const FormatException('Input delivery revoked.');
    } catch (_) {
      throw const FormatException('Python syntax input delivery failed.');
    } finally {
      // Even a revoked or failed write owns an input that must be closed.
      await _close();
    }
  }

  Future<void> _close() {
    if (_closed) return Future.value();
    final pending = _closing;
    if (pending != null) return pending;
    final completion = Completer<void>();
    _closing = completion.future;
    Future<void> run() async {
      try {
        await _input.close();
        _closed = true;
        _failed = false;
        _released.complete();
        completion.complete();
      } catch (_) {
        _failed = true;
        completion.completeError(const PythonSyntaxCleanupFailure());
      } finally {
        _closing = null;
      }
    }

    unawaited(run());
    return completion.future;
  }

  /// Retry only failed closure; never starts delivery or signals a process.
  Future<void> retryCleanup() async {
    final pending = _closing;
    if (pending != null) {
      await pending;
    } else if (_failed) {
      await _close();
    }
  }
}

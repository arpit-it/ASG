// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'dart:async';

import '../../models/python/python_syntax_review.dart';
import 'python_syntax_transport.dart';
import 'python_syntax_wire_codec.dart';

/// An already-owned worker input only; no process/path/command API is admitted.
abstract interface class PythonSyntaxWorkerInput {
  Future<void> write(List<int> bytes);
  Future<void> close();
}

/// Delivers one bounded request, awaiting its write before EOF.
/// Input closure is NOT proof of worker exit or process resource cleanup.
class PythonSyntaxWorkerInputDelivery {
  PythonSyntaxWorkerInputDelivery(this._input) {
    if (_claimed[_input] == true) {
      throw StateError('Python worker input already has an owner.');
    }
    _claimed[_input] = true;
  }

  static final Expando<bool> _claimed = Expando(
    'Python worker input ownership',
  );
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

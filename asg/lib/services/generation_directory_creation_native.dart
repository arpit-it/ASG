// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'dart:async';
import 'dart:io';

import 'package:path/path.dart' as path;

import '../models/generation_directory_failure.dart';
import 'generation_process_capture.dart';

/// Owns only the fixed mkdir handle, not discovered processes or descendants.
/// A deadline cannot interrupt acquisition itself. Late handles remain owned;
/// uncertain acquisition, exit or pipe release prevents overlapping requests.
class NativeGenerationDirectoryCreation {
  NativeGenerationDirectoryCreation({
    Future<Process> Function(String)? startDirectoryProcess,
    this.timeout = const Duration(seconds: 5),
    this.cleanupTimeout = const Duration(seconds: 2),
  }) : _start = startDirectoryProcess ?? _startDirectory {
    if (timeout <= Duration.zero || cleanupTimeout <= Duration.zero) {
      throw ArgumentError('Directory creation requires positive deadlines.');
    }
  }

  static Future<Process> _startDirectory(String destination) =>
      Process.start('/bin/mkdir', [destination], runInShell: false);

  final Future<Process> Function(String) _start;
  final Duration timeout, cleanupTimeout;
  _DirectoryCreation? _active;
  bool _disposed = false;
  Future<void>? _disposal;

  bool get busy => _active != null;
  String? get pendingDestination => _active?.destination;

  Future<void> create(
    String destination, {
    required void Function() authorizeWrite,
  }) async {
    final pending = _active;
    if (pending != null) throw _failure(pending);
    if (_disposed ||
        !path.isAbsolute(destination) ||
        destination.contains('\u0000')) {
      throw GenerationDirectoryFailure(destination, unsettled: false);
    }
    final operation = _DirectoryCreation(destination);
    _active = operation;
    try {
      authorizeWrite();
      if (_disposed ||
          operation.revoked ||
          operation.clock.elapsed >= timeout) {
        throw _failure(operation);
      }
    } catch (_) {
      _finish(operation);
      rethrow; // Preserve an owner's pre-dispatch approval refusal.
    }
    final work = _run(operation, authorizeWrite);
    // Observe settlement even after a public observation deadline has returned.
    unawaited(work.then<void>((_) {}, onError: (Object _, StackTrace _) {}));
    final remaining = timeout - operation.clock.elapsed;
    if (remaining <= Duration.zero) {
      _revoke(operation);
      throw _failure(operation);
    }
    try {
      await work.timeout(
        remaining,
        onTimeout: () {
          _revoke(operation);
          throw _failure(operation);
        },
      );
      if (_disposed ||
          operation.revoked ||
          operation.clock.elapsed >= timeout) {
        _revoke(operation);
        throw _failure(operation);
      }
    } catch (_) {
      throw _failure(operation);
    }
  }

  Future<void> _run(
    _DirectoryCreation operation,
    void Function() authorizeWrite,
  ) async {
    try {
      operation.dispatched = true;
      final process = await Future<Process>.sync(
        () => _start(operation.destination),
      );
      operation.process = process;
      try {
        final exit = process.exitCode;
        operation.exit = exit;
        unawaited(
          exit.then<void>((_) {
            operation.exitObserved = true;
            _release(operation);
          }, onError: (Object _, StackTrace _) {}),
        );
      } catch (_) {
        // A failed observation cannot establish exit or release ownership.
      }
      if (operation.revoked ||
          _disposed ||
          operation.clock.elapsed >= timeout) {
        throw _failure(operation);
      }
      authorizeWrite();
      if (operation.revoked || _disposed) throw _failure(operation);
      final remaining = timeout - operation.clock.elapsed;
      if (remaining <= Duration.zero) throw _failure(operation);
      operation.captureStarted = true;
      final captured = await captureGenerationProcess(
        process,
        timeout: remaining,
        onOutputReleased: () => _outputReleased(operation),
      );
      if (operation.revoked ||
          _disposed ||
          operation.clock.elapsed >= timeout ||
          captured.exitCode != 0) {
        throw _failure(operation);
      }
      authorizeWrite();
      if (operation.revoked ||
          _disposed ||
          operation.clock.elapsed >= timeout) {
        throw _failure(operation);
      }
    } catch (_) {
      _revoke(operation);
      await _cleanup(operation);
      throw _failure(operation);
    } finally {
      _finish(operation);
    }
  }

  void _revoke(_DirectoryCreation operation) {
    operation.revoked = true;
    final process = operation.process;
    if (process == null || operation.exitObserved || operation.signalled) {
      return;
    }
    operation.signalled = true;
    try {
      // Only this retained mkdir handle; no PID/group discovery or signalling.
      process.kill(ProcessSignal.sigkill);
    } catch (_) {
      // A failed signal request is not an exit observation.
    }
  }

  Future<void> _cleanup(_DirectoryCreation operation) async {
    final process = operation.process;
    if (process == null) return; // A failed acquisition remains uncertain.
    if (!operation.captureStarted) {
      operation.captureStarted = true;
      try {
        await captureGenerationProcess(
          process,
          timeout: cleanupTimeout,
          onOutputReleased: () => _outputReleased(operation),
        );
      } catch (_) {
        // Retain the reservation if pipe release or exit remains unknown.
      }
    }
    try {
      await operation.exit?.timeout(cleanupTimeout);
    } catch (_) {
      // Retain the exact handle/location; never replay or remove the directory.
    }
  }

  void _finish(_DirectoryCreation operation) {
    operation.finished = true;
    _release(operation);
    if (!operation.settled.isCompleted) operation.settled.complete();
  }

  void _outputReleased(_DirectoryCreation operation) {
    operation.outputReleased = true;
    _release(operation);
  }

  GenerationDirectoryFailure _failure(_DirectoryCreation operation) =>
      GenerationDirectoryFailure(
        operation.destination,
        unsettled:
            operation.dispatched &&
            !(operation.exitObserved && operation.outputReleased),
      );

  void _release(_DirectoryCreation operation) {
    if (operation.finished &&
        (!operation.dispatched ||
            (operation.exitObserved && operation.outputReleased)) &&
        identical(_active, operation)) {
      _active = null;
    }
  }

  Future<void> dispose() {
    final existing = _disposal;
    if (existing != null) return existing;
    _disposed = true;
    final operation = _active;
    if (operation == null) return _disposal = Future<void>.value();
    _revoke(operation);
    return _disposal = _disposeOperation(operation);
  }

  Future<void> _disposeOperation(_DirectoryCreation operation) async {
    try {
      await operation.settled.future.timeout(cleanupTimeout);
    } catch (_) {
      throw _failure(operation);
    }
    if (identical(_active, operation)) throw _failure(operation);
  }
}

final class _DirectoryCreation {
  _DirectoryCreation(this.destination);
  final String destination;
  final clock = Stopwatch()..start();
  final settled = Completer<void>();
  Process? process;
  Future<int>? exit;
  bool dispatched = false,
      revoked = false,
      signalled = false,
      exitObserved = false;
  bool captureStarted = false, outputReleased = false, finished = false;
}

// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'dart:async';
import 'dart:io';

import '../models/generation_preview_launch_failure.dart';
import 'generation_process_capture.dart';

/// Owns only the fixed browser-launcher handle, not discovered processes or descendants.
/// A deadline cannot interrupt acquisition itself. Late handles remain owned;
/// uncertain acquisition, exit or pipe release prevents overlapping requests.
class NativeGenerationPreviewLauncher {
  NativeGenerationPreviewLauncher({
    Future<Process> Function(Uri)? startLauncher,
    this.timeout = const Duration(seconds: 10),
    this.cleanupTimeout = const Duration(seconds: 2),
  }) : _start = startLauncher ?? _startLauncher {
    if (timeout <= Duration.zero || cleanupTimeout <= Duration.zero) {
      throw ArgumentError('Preview launch requires positive deadlines.');
    }
  }

  static Future<Process> _startLauncher(Uri uri) =>
      Process.start('/usr/bin/open', [uri.toString()], runInShell: false);

  final Future<Process> Function(Uri) _start;
  final Duration timeout, cleanupTimeout;
  _PreviewLaunch? _active;
  bool _disposed = false;
  Future<void>? _disposal;

  bool get busy => _active != null;
  Uri? get pendingUri => _active?.uri;

  Future<void> open(Uri uri, {required void Function() authorizeLaunch}) async {
    final pending = _active;
    if (pending != null) throw _failure(pending);
    if (_disposed ||
        uri.scheme != 'http' ||
        uri.host != '127.0.0.1' ||
        uri.userInfo.isNotEmpty ||
        uri.hasQuery ||
        uri.hasFragment) {
      throw GenerationPreviewLaunchFailure(uri, unsettled: false);
    }
    final operation = _PreviewLaunch(uri);
    _active = operation;
    try {
      authorizeLaunch();
      if (_disposed ||
          operation.revoked ||
          operation.clock.elapsed >= timeout) {
        throw _failure(operation);
      }
    } catch (_) {
      _finish(operation);
      throw _failure(operation); // Launcher failures remain fixed and private.
    }
    final work = _run(operation, authorizeLaunch);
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
    _PreviewLaunch operation,
    void Function() authorizeLaunch,
  ) async {
    try {
      operation.dispatched = true;
      final process = await Future<Process>.sync(() => _start(operation.uri));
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
      authorizeLaunch();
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
      authorizeLaunch();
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

  void _revoke(_PreviewLaunch operation) {
    operation.revoked = true;
    final process = operation.process;
    if (process == null || operation.exitObserved || operation.signalled) {
      return;
    }
    operation.signalled = true;
    try {
      // Only this retained launcher handle; no PID/group discovery or signalling.
      process.kill(ProcessSignal.sigkill);
    } catch (_) {
      // A failed signal request is not an exit observation.
    }
  }

  Future<void> _cleanup(_PreviewLaunch operation) async {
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
      // Retain the exact handle/URI; never replay an uncertain browser request.
    }
  }

  void _finish(_PreviewLaunch operation) {
    operation.finished = true;
    _release(operation);
    if (!operation.settled.isCompleted) operation.settled.complete();
  }

  void _outputReleased(_PreviewLaunch operation) {
    operation.outputReleased = true;
    _release(operation);
  }

  GenerationPreviewLaunchFailure _failure(_PreviewLaunch operation) =>
      GenerationPreviewLaunchFailure(
        operation.uri,
        unsettled:
            operation.dispatched &&
            !(operation.exitObserved && operation.outputReleased),
      );

  void _release(_PreviewLaunch operation) {
    if (operation.finished &&
        (!operation.dispatched ||
            (operation.exitObserved && operation.outputReleased)) &&
        identical(_active, operation)) {
      _active = null;
    }
  }

  /// Revokes only the current request; confirmed settlement permits a fresh one.
  /// An already-dispatched browser request cannot be recalled.
  Future<void> cancelPending() {
    final operation = _active;
    if (operation == null) return Future<void>.value();
    _revoke(operation);
    return _disposeOperation(operation);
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

  Future<void> _disposeOperation(_PreviewLaunch operation) async {
    try {
      await operation.settled.future.timeout(cleanupTimeout);
    } catch (_) {
      throw _failure(operation);
    }
    if (identical(_active, operation)) throw _failure(operation);
  }
}

final class _PreviewLaunch {
  _PreviewLaunch(this.uri);
  final Uri uri;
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

// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'python_syntax_supervisor_asset.dart';
import 'python_syntax_worker_input.dart';

/// An inert, exclusively owned session with a fresh, exclusively owned input.
/// Allocation must start no external work.
///
/// A future implementation must expose buffered channels before start, observe
/// startup failures, and settle even never-started channels on requestStop.
/// requestStop must not await the reply reader or adapter cancellation future.
/// It acknowledges a request only; release separately confirms owned cleanup.
/// No executable path, command, argument or PID API is admitted by this port.
abstract class PythonSyntaxWorkerSession {
  static final Expando<bool> _claimed = Expando(
    'Python syntax session ownership',
  );

  static void claim(PythonSyntaxWorkerSession session) {
    if (_claimed[session] == true) {
      throw StateError('Python syntax worker session already has an owner.');
    }
    _claimed[session] = true;
  }

  /// Owned logical input. A future supervisor session can use
  /// PythonSyntaxSupervisorInput, binding its Stop and physical release actions
  /// separately. Physical input release alone never satisfies session release.
  PythonSyntaxWorkerInput get input;
  Stream<List<int>> get stdout;
  Stream<List<int>> get stderr;
  Future<int> get exitCode;

  /// Complete verified package: bytes includes the loader, moduleBytes supplies
  /// its five definitions, and loaderBytes supplies the separately pinned loader.
  /// Source data conveys no bootstrap, interpreter or execution authority.
  Future<void> start(PythonSyntaxSupervisorAsset supervisor);
  Future<void> requestStop();

  /// Confirms release of this session's owned resources; may be retried on error.
  /// It must not await the adapter's review/cancel futures.
  Future<void> release();
}

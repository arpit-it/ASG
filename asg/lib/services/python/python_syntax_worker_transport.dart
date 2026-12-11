// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'dart:async';
import 'dart:convert';

import '../../models/python/python_syntax_review.dart';
import 'python_syntax_reply_channels.dart';
import 'python_syntax_transport.dart';
import 'python_syntax_supervisor_asset.dart';
import 'python_syntax_worker_input.dart';
import 'python_syntax_worker_session.dart';

/// Injected session composition only. There is no native port or default factory.
/// The application default remains UnsupportedPythonSyntaxTransport.
///
/// Owns resource settlement, not controller deadlines, source revisions or UI.
/// A typed cleanup failure may return while this adapter still owns pending IO;
/// it is an explicit handoff, never release. Recovery must settle that same job
/// before another review. Every late operation remains observed.
class PythonSyntaxWorkerTransport extends PythonSyntaxTransport {
  factory PythonSyntaxWorkerTransport({
    required PythonSyntaxSupervisorAsset supervisor,
    required PythonSyntaxWorkerSession Function() createSession,
  }) {
    final PythonSyntaxSupervisorAsset verified;
    try {
      // An interface implementation can lie about identity or throw from its
      // bytes getter. Copy and verify all fixed sources before any allocation.
      verified = PythonSyntaxSupervisorAsset.verify(supervisor.bytes);
    } catch (_) {
      throw const FormatException(
        'Fixed Python syntax supervisor sources are unavailable.',
      );
    }
    return PythonSyntaxWorkerTransport._(verified, createSession);
  }

  PythonSyntaxWorkerTransport._(this._supervisor, this._createSession);

  final PythonSyntaxSupervisorAsset _supervisor;
  final PythonSyntaxWorkerSession Function() _createSession;
  _WorkerJob? _job;
  bool _disposed = false;

  @override
  bool get supported => !_disposed;

  @override
  Future<String> review(PythonSyntaxRequest request) {
    if (_disposed || _job != null) {
      return Future.error(
        StateError('Python worker transport is unavailable.'),
      );
    }
    final job = _WorkerJob(request);
    _job = job; // Reserve before invoking even the inert factory.
    final attempt = _perform(job);
    return Future.any([
      attempt,
      job.cleanupFault.future.then<String>((_) {
        throw const PythonSyntaxCleanupFailure();
      }),
    ]);
  }

  Future<String> _perform(_WorkerJob job) async {
    PythonSyntaxReport? report;
    var failed = false;
    try {
      await _send(job);
      report = await job.reading;
      if (report == null) failed = true;
    } on PythonSyntaxCleanupFailure {
      _fault(job);
      rethrow;
    } catch (_) {
      job.revoked = true;
      failed = true;
    }
    await _cleanup(job, retry: false, stop: failed || job.revoked);
    if (failed || job.revoked || _disposed || report == null) {
      throw const FormatException('Python syntax worker review failed.');
    }
    return jsonEncode(report.toJson());
  }

  Future<void> _send(_WorkerJob job) async {
    try {
      try {
        final session = _createSession();
        // Reused sessions are borrowed, not ours to stop or release.
        PythonSyntaxWorkerSession.claim(session);
        final input = PythonSyntaxWorkerInputDelivery(session.input);
        // Adopt only after both ownership claims. An invalid inert factory
        // result must not close a borrowed input belonging to another owner.
        job.session = session;
        job.input = input;
        final exit = session.exitCode;
        job.exit = exit;
        unawaited(
          exit.then<void>((_) {
            job.exitObserved = true;
          }, onError: (Object _, StackTrace _) {}),
        );
        job.reading = PythonSyntaxReplyChannels.read(
          request: job.request,
          stdout: session.stdout,
          stderr: session.stderr,
          exitCode: exit,
          onRefused: () {
            job.revoked = true;
            // Stop-request settlement only. Joining review/cancel here would
            // create a cycle because the reader awaits this notification.
            return _requestStop(job, retry: false);
          },
        );
        unawaited(
          job.reading!.then<void>((_) {}, onError: (Object _, StackTrace _) {}),
        );
      } finally {
        job.allocated.complete();
      }
      if (job.revoked || _disposed) {
        throw const FormatException('Python syntax worker review revoked.');
      }
      await job.session!.start(_supervisor);
      if (job.revoked || _disposed) {
        throw const FormatException('Python syntax worker review revoked.');
      }
      job.inputStarted = true;
      await job.input!.deliver(
        job.request,
        revoked: () => job.revoked || _disposed,
      );
    } finally {
      try {
        final input = job.input;
        if (input != null && !job.inputStarted) {
          job.inputStarted = true;
          try {
            await input.deliver(job.request, revoked: () => true);
          } on FormatException {
            // Expected for an unused input; successful closure remains required.
          }
        }
      } finally {
        job.ioDone.complete();
      }
    }
  }

  void _fault(_WorkerJob job) {
    job.revoked = true;
    if (!job.cleanupFault.isCompleted) job.cleanupFault.complete();
  }

  Future<void> _requestStop(_WorkerJob job, {required bool retry}) {
    if (job.stopPending) return job.stopping!;
    // This only avoids an unnecessary request after observed terminal data.
    // It is not a proof that native PID signalling would be safe across races.
    if (job.exitObserved || job.stopSucceeded) return Future.value();
    if (job.stopFailed && !retry) return job.stopping!;
    final session = job.session;
    if (session == null) return Future.value();
    final completion = Completer<void>();
    job.stopping = completion.future;
    job.stopPending = true;
    job.stopFailed = false;
    _observe(completion.future);
    Future<void> run() async {
      try {
        await session.requestStop();
        job.stopSucceeded = true;
        completion.complete();
      } catch (_) {
        job.stopFailed = true;
        _fault(job);
        completion.completeError(const PythonSyntaxCleanupFailure());
      } finally {
        job.stopPending = false;
      }
    }

    unawaited(run());
    return completion.future;
  }

  Future<void> _cleanup(
    _WorkerJob job, {
    required bool retry,
    required bool stop,
  }) {
    if (job.released) return Future.value();
    final pending = job.cleaning;
    if (pending != null) return pending;
    if (job.cleanupFailed && !retry) {
      return Future.error(const PythonSyntaxCleanupFailure());
    }
    final completion = Completer<void>();
    job.cleaning = completion.future;
    job.cleanupFailed = false;
    _observe(completion.future);
    Future<void> run() async {
      try {
        await job.allocated.future;
        final session = job.session;
        if (session != null && (stop || job.revoked)) {
          await _requestStop(job, retry: retry);
        }
        await job.ioDone.future;
        final input = job.input;
        if (input != null && input.cleanupRequired) {
          if (!retry) throw const PythonSyntaxCleanupFailure();
          await input.retryCleanup();
        }
        if (input != null) await input.inputReleased;
        final reading = job.reading;
        if (reading != null) {
          try {
            await reading;
          } catch (_) {
            /* Protocol failure cannot skip release. */
          }
        } else if (job.exit != null) {
          try {
            await job.exit;
          } catch (_) {
            /* Release must confirm uncertainty. */
          }
        }
        if (job.stopPending) await job.stopping;
        if (session != null) await session.release();
        job.released = true;
        if (identical(_job, job)) _job = null;
        completion.complete();
      } catch (_) {
        job.cleanupFailed = true;
        _fault(job);
        completion.completeError(const PythonSyntaxCleanupFailure());
      } finally {
        job.cleaning = null;
      }
    }

    unawaited(run());
    return completion.future;
  }

  static void _observe(Future<void> future) {
    unawaited(future.then<void>((_) {}, onError: (Object _, StackTrace _) {}));
  }

  @override
  Future<void> cancel() {
    final job = _job;
    if (job == null) return Future.value();
    job.revoked = true;
    return _cleanup(job, retry: true, stop: true);
  }

  @override
  Future<void> dispose() {
    _disposed = true;
    return cancel();
  }
}

class _WorkerJob {
  _WorkerJob(this.request);
  final PythonSyntaxRequest request;
  final allocated = Completer<void>(), ioDone = Completer<void>();
  final cleanupFault = Completer<void>();
  PythonSyntaxWorkerSession? session;
  PythonSyntaxWorkerInputDelivery? input;
  Future<PythonSyntaxReport>? reading;
  Future<int>? exit;
  Future<void>? stopping, cleaning;
  bool revoked = false, inputStarted = false, exitObserved = false;
  bool stopPending = false, stopFailed = false, stopSucceeded = false;
  bool cleanupFailed = false, released = false;
}

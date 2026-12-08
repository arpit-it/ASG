// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'dart:async';

import '../models/python/python_syntax_review.dart';
import '../services/python/python_syntax_report_codec.dart';
import '../services/python/python_syntax_transport.dart';
import 'base_controller.dart';

/// Explicit syntax-only review. Neither current nor retained evidence executes.
class PythonSyntaxReviewController extends BaseController {
  PythonSyntaxReviewController({
    Map<String, String> files = const {},
    PythonSyntaxTransport? transport,
    this.deadline = const Duration(seconds: 5),
  }) : _transport = transport ?? UnsupportedPythonSyntaxTransport() {
    if (deadline <= Duration.zero) {
      throw ArgumentError.value(
        deadline,
        'deadline',
        'Use a positive deadline.',
      );
    }
    PythonSyntaxTransport.claim(_transport);
    _readSource(files);
  }

  final PythonSyntaxTransport _transport;
  final Duration deadline;
  PythonSyntaxRequest? _request;
  PythonSyntaxReport? _report;
  PythonSyntaxRequest? _lastRequest;
  PythonSyntaxReport? _lastReport;
  _ReviewJob? _job;
  int _revision = 0;
  bool _preparing = false;
  String? _error;
  String _status = 'Python syntax review has not run.';
  Future<void>? _disposing;
  bool _disposeFailed = false, _transportDisposed = false;
  final Completer<void> _released = Completer<void>();
  final List<void Function()> _ownedListeners = [];
  bool _closed = false, _notifierDisposed = false;
  int _notificationDepth = 0;

  @override
  bool get isDisposed => _closed || super.isDisposed;

  @override
  void addListener(void Function() listener) {
    if (isDisposed) throw StateError('Python syntax review is disposed.');
    _ownedListeners.add(listener);
    super.addListener(listener);
  }

  @override
  void removeListener(void Function() listener) {
    final index = _ownedListeners.indexOf(listener);
    if (index < 0) return;
    _ownedListeners.removeAt(index);
    super.removeListener(listener);
  }

  @override
  void notifyListeners() {
    if (isDisposed) return;
    _notificationDepth++;
    try {
      super.notifyListeners();
    } finally {
      _notificationDepth--;
      if (_closed && _notificationDepth == 0) _disposeNotifier();
    }
  }

  void _disposeNotifier() {
    if (_notifierDisposed) return;
    _notifierDisposed = true;
    super.dispose();
  }

  PythonSyntaxRequest? get request => _request;
  PythonSyntaxReport? get report => isDisposed ? null : _report;
  PythonSyntaxRequest? get lastCompletedRequest => _lastRequest;
  PythonSyntaxReport? get lastCompletedReport => _lastReport;
  bool get busy => _job != null || _disposing != null || _disposeFailed;
  bool get cleanupRequired => (_job?.cleanupFailed ?? false) || _disposeFailed;
  bool get canRetryCleanup =>
      (_job?.cleanupFailed == true && _job?.cleanupSettled == true) ||
      (_disposeFailed && _disposing == null);
  String? get error => _disposeFailed
      ? 'Python syntax disposal failed. Retry cleanup to release owned resources.'
      : _job?.cleanupFailed == true
      ? 'Python syntax cleanup failed. Retry cleanup before another review.'
      : _error;
  String get status => _status;

  /// Completes after dispose and all owned request/cleanup/disposal work succeeds.
  /// Failed cleanup retains ownership until explicit retryCleanup succeeds.
  Future<void> get released => _released.future;

  void _readSource(Map<String, String> files) {
    try {
      _request = PythonSyntaxRequest(files);
      _error = null;
    } on FormatException {
      _request = null;
      _error =
          'Use bounded main.py and optional test_main.py source before review.';
    }
  }

  void changeSource(Map<String, String> files) {
    if (isDisposed) return;
    _revision++;
    _report = null;
    _readSource(files);
    _status = 'Source changed. Request a fresh Python syntax review.';
    final job = _job;
    if (job != null) _revoke(job, _status, notify: false);
    update();
  }

  _ReviewJob? _prepareJob() {
    _preparing = true;
    try {
      final request = _request;
      if (request == null) {
        _error = 'Use bounded main.py and optional test_main.py source before review.';
        update();
        return null;
      }
      final revision = _revision;
      final clock = Stopwatch()..start();
      bool supported;
      try {
        supported = _transport.supported;
      } catch (_) {
        if (isDisposed ||
            _job != null ||
            _revision != revision ||
            !identical(_request, request)) {
          return null;
        }
        _failure(request);
        update();
        return null;
      }
      if (isDisposed ||
          _job != null ||
          _revision != revision ||
          !identical(_request, request)) {
        return null;
      }
      if (!supported) {
        _report = PythonSyntaxReport(
          request: request,
          status: PythonSyntaxStatus.unsupported,
        );
        _error = null;
        _status = _report!.summary;
        update();
        return null;
      }
      return _ReviewJob(request, revision, clock);
    } finally {
      _preparing = false;
    }
  }

  Future<void> check() async {
    if (isDisposed || _job != null || _preparing) return;
    // Hold the preflight guard through failure/unsupported notifications too.
    final job = _prepareJob();
    if (job == null) return;
    final request = job.request;
    _job = job;
    _report = null;
    _error = null;
    _status = 'Reviewing Python syntax. Source is not executed.';
    final remaining = deadline - job.clock.elapsed;
    job.timer = Timer(
      remaining > Duration.zero ? remaining : Duration.zero,
      () {
        _revoke(
          job,
          'Python syntax deadline reached. Waiting for owned cleanup.',
        );
      },
    );
    try {
      update();
      // Listeners may Stop, edit source, dispose or block timer delivery.
      if (!_current(job)) return;
      job.dispatched = true;
      final raw = await _transport.review(request);
      if (!_current(job)) return;
      final value = PythonSyntaxReportCodec.decode(raw, request: request);
      if (!_current(job)) return;
      _report = value;
      _status = value.summary;
      if (value.status == PythonSyntaxStatus.parsed ||
          value.status == PythonSyntaxStatus.syntaxError) {
        _lastRequest = request;
        _lastReport = value;
      }
    } on PythonSyntaxCleanupFailure {
      // A settled review can still own unreleased worker resources. Preserve
      // any in-flight cancellation barrier and require explicit recovery rather
      // than admitting a new request or silently retrying cancellation.
      job.revoked = true;
      job.timer?.cancel();
      job.cleanupFailed = true;
      job.cleanupHandoff = true;
      _report = null;
      _status = 'Python syntax cleanup failed. Retry owned cleanup.';
      update();
    } catch (_) {
      if (_current(job)) _failure(request);
    } finally {
      job.timer?.cancel();
      job.requestSettled = true;
      await job.cleanup;
      _settle(job);
    }
  }

  void _failure(PythonSyntaxRequest request) {
    _report = PythonSyntaxReport(
      request: request,
      status: PythonSyntaxStatus.toolFailure,
    );
    _status = _report!.summary;
    _error =
        'Python syntax review failed. No passing result or execution approval.';
  }

  bool _current(_ReviewJob job) {
    if (isDisposed || !identical(_job, job) || job.revoked) return false;
    if (job.clock.elapsed >= deadline) {
      _revoke(
        job,
        'Python syntax deadline reached. Waiting for owned cleanup.',
      );
      return false;
    }
    return job.revision == _revision && identical(_request, job.request);
  }

  void stop() {
    if (isDisposed) return;
    _revision++;
    final job = _job;
    if (job != null) {
      _revoke(job, 'Python syntax review stopped. Waiting for owned cleanup.');
    } else if (_report != null) {
      _report = null;
      _error = null;
      _status = 'Python syntax review stopped. Retained evidence is read only.';
      update();
    }
  }

  void _revoke(_ReviewJob job, String status, {bool notify = true}) {
    if (!identical(_job, job) || job.revoked) return;
    job.revoked = true;
    job.timer?.cancel();
    _report = null;
    _status = status;
    if (job.dispatched) _cancel(job);
    if (notify) update();
  }

  Future<void> _cancel(_ReviewJob job) {
    // Reserve before invoking the transport: cancellation may synchronously
    // reenter Stop, source edits or disposal. Only explicit failed-cleanup retry
    // can start another cancellation attempt.
    final completion = Completer<void>();
    job.cleanup = completion.future;
    job.cleanupSettled = false;
    job.cleanupFailed = false;
    Future<void> run() async {
      try {
        await _transport.cancel();
      } catch (_) {
        job.cleanupFailed = true;
      } finally {
        job.cleanupSettled = true;
        completion.complete();
        _settle(job);
        if (identical(_job, job)) update();
      }
    }

    unawaited(run());
    return completion.future;
  }

  Future<void> retryCleanup() async {
    final job = _job;
    if (job != null && job.cleanupFailed && job.cleanupSettled) {
      await _cancel(job);
      _settle(job);
    } else if (_disposeFailed && _disposing == null) {
      await _disposeTransport();
    }
  }

  void _settle(_ReviewJob job) {
    if (!identical(_job, job) ||
        !job.requestSettled ||
        !job.cleanupSettled ||
        job.cleanupFailed) {
      return;
    }
    job.timer?.cancel();
    _job = null;
    _status = job.cleanupHandoff
        ? 'Owned Python syntax cleanup settled; request a fresh review.'
        : _status.replaceFirst(
            'Waiting for owned cleanup.',
            'Owned review and cleanup settled; request a fresh review.',
          );
    if (isDisposed) {
      unawaited(_disposeTransport());
    } else {
      update();
    }
  }

  Future<void> _disposeTransport() {
    final active = _disposing;
    if (active != null) return active;
    if (_transportDisposed) return Future.value();
    final completion = Completer<void>();
    _disposing = completion.future;
    _disposeFailed = false;
    Future<void> run() async {
      try {
        await _transport.dispose();
        _transportDisposed = true;
        _released.complete();
      } catch (_) {
        _disposeFailed = true;
      } finally {
        _disposing = null;
        completion.complete();
      }
    }

    unawaited(run());
    return completion.future;
  }

  @override
  void dispose() {
    if (isDisposed) return;
    _closed = true;
    _revision++;
    _report = null;
    // ChangeNotifier cannot be destroyed inside its own notification. Revoke
    // immediately and remove pending listeners, then tear it down on unwind.
    for (final listener in _ownedListeners) {
      super.removeListener(listener);
    }
    _ownedListeners.clear();
    if (_notificationDepth == 0) {
      _notifierDisposed = true;
      super.dispose();
    }
    final job = _job;
    if (job != null) {
      _revoke(job, 'Python syntax review disposed.', notify: false);
      _settle(job);
    } else {
      unawaited(_disposeTransport());
    }
  }
}

class _ReviewJob {
  _ReviewJob(this.request, this.revision, this.clock);
  final PythonSyntaxRequest request;
  final int revision;
  final Stopwatch clock;
  Timer? timer;
  bool revoked = false, dispatched = false, requestSettled = false;
  bool cleanupSettled = true, cleanupFailed = false, cleanupHandoff = false;
  Future<void>? cleanup;
}

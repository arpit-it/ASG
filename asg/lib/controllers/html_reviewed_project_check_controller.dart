// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';
import 'dart:convert';

import '../models/html/html_runner_result.dart';
import '../models/html/html_reviewed_check_observation.dart';
import '../services/html/html_reviewed_check_store.dart';
import '../models/html/saved_reviewed_html.dart';
import '../models/project_runner.dart';
import '../services/html/html_reviewed_runner.dart';
import '../services/html/html_reviewed_source_check.dart';
import 'base_controller.dart';

/// Owns a separately confirmed read; never starts or stops a preview.
class HtmlReviewedProjectCheckController extends BaseController {
  HtmlReviewedProjectCheckController({
    required this.saved,
    required this.authorizeSource,
    HtmlReviewedRunner? runner,
    this.historyStore,
    DateTime Function()? now,
    this.deadline = const Duration(seconds: 10),
  }) : assert(deadline > Duration.zero),
       runner = runner ?? HtmlReviewedRunner(),
       _now = now ?? (() => DateTime.now().toUtc()) {
    _loadHistory();
  }
  bool _retired = false, _notifierDisposed = false;
  int _notificationDepth = 0;

  @override
  bool get isDisposed => _retired || super.isDisposed;

  @override
  void update() {
    if (isDisposed) return;
    _notificationDepth++;
    try {
      super.update();
    } finally {
      _notificationDepth--;
      _disposeNotifier();
    }
  }

  void _disposeNotifier() {
    if (!_retired || _notificationDepth != 0 || _notifierDisposed) return;
    _notifierDisposed = true;
    super.dispose();
  }

  final SavedReviewedHtml saved;
  final void Function() authorizeSource;
  final HtmlReviewedRunner runner;
  final Duration deadline;
  final HtmlReviewedCheckStore? historyStore;
  final DateTime Function() _now;
  HtmlReviewedCheckObservation? _historical;
  String? _historyError;
  String? get historyError {
    if (_historyError != null) return _historyError;
    if (!isDisposed && _historical != null && historical == null) {
      return 'Historical observation is unavailable because this registration changed.';
    }
    return null;
  }

  HtmlReviewedCheckObservation? get historical {
    if (isDisposed || _historical == null) return null;
    try {
      authorizeSource();
      return isDisposed ? null : _historical;
    } catch (_) {
      return null;
    }
  }

  void _loadHistory() {
    if (historyStore == null) return;
    try {
      authorizeSource();
      _historical = historyStore?.load(saved);
      _historyError = null;
    } catch (_) {
      _historical = null;
      _historyError = 'Historical identity observation is unavailable or does not match this registration. Nothing was replaced.';
    }
  }

  bool _busy = false;
  bool get busy => _busy;
  Object? _review;
  Object? get review => _review;
  String? _error;
  String? get error => _error;
  HtmlReviewedSourceCheck? _result;
  int _generation = 0;
  Timer? _timer;
  bool get supported =>
      runner.descriptor.capability(RunnerOperation.checkSources).canDispatch;
  HtmlReviewedSourceCheck? get result {
    final result = _result;
    if (result == null || isDisposed) return null;
    final generation = _generation;
    try {
      authorizeSource();
      return !isDisposed && generation == _generation ? result : null;
    } catch (_) {
      return null;
    }
  }

  void prepareReview() {
    if (isDisposed || _busy) return;
    final generation = ++_generation;
    _review = null;
    _result = null;
    _error = null;
    try {
      authorizeSource();
      if (isDisposed || generation != _generation) return;
      if (!supported) throw UnsupportedError('Unavailable identity reader.');
      _review = Object();
    } catch (_) {
      _error = 'Source registration changed or identity checks are unavailable on this host. Nothing was read.';
    }
    update();
  }

  Future<void> confirm(Object displayed) async {
    if (isDisposed || _busy || !identical(displayed, _review) || !supported) {
      return;
    }
    final generation = ++_generation;
    final elapsed = Stopwatch()..start();
    _busy = true;
    _result = null;
    _error = null;
    update();
    void expire() {
      if (isDisposed || !_busy || generation != _generation) return;
      stop();
      if (isDisposed) return;
      _error = 'Identity check deadline reached. Waiting for the read to return. Files and prior observations were retained; an already-saved observation may remain.';
      update();
    }

    void current() {
      if (isDisposed ||
          generation != _generation ||
          !identical(displayed, _review)) {
        throw StateError('Identity read revoked.');
      }
      if (elapsed.elapsed >= deadline) {
        expire();
        throw StateError('Identity deadline reached.');
      }
    }

    void authorize() {
      current();
      authorizeSource();
      current();
    }

    final timer = _timer = Timer(deadline, expire);
    try {
      authorize();
      final checked = await runner.execute(
        RunnerOperation.checkSources,
        directory: saved.directory,
        proposal: saved.proposal,
        authorizeRead: authorize,
      );
      authorize();
      final expectedBytes = saved.proposal.files.values.fold<int>(
        0,
        (total, value) => total + utf8.encode(value).length,
      );
      if (checked.operation != RunnerOperation.checkSources ||
          checked.status != RunnerResultStatus.completed ||
          checked.previewUrl != null ||
          checked.files != saved.proposal.files.length ||
          checked.bytes != expectedBytes) {
        throw StateError('Invalid identity result.');
      }
      final store = historyStore;
      if (store != null) {
        final observation = HtmlReviewedCheckObservation(
          binding: HtmlReviewedCheckStore.binding(saved),
          at: _now(),
          files: checked.files!,
          bytes: checked.bytes!,
        );
        await store.save(saved, observation, authorize: authorize);
        authorize();
        _historical = observation;
        _historyError = null;
      }
      authorize();
      _result = HtmlReviewedSourceCheck(
        files: checked.files!,
        bytes: checked.bytes!,
      );
    } catch (_) {
      if (!isDisposed) {
        _error ??= 'Identity check failed, stopped or registration changed. Source remains untrusted. Files and prior observations were retained; an already-saved observation may remain.';
      }
    } finally {
      timer.cancel();
      elapsed.stop();
      if (identical(_timer, timer)) _timer = null;
      _busy = false;
      _review = null;
      _error = _error?.replaceFirst(
        'Waiting for the read to return.',
        'The read has returned.',
      );
      update();
    }
  }

  void stop() {
    if (isDisposed || !_busy) return;
    _timer?.cancel();
    _timer = null;
    _generation++;
    _review = null;
    _result = null;
    _error = 'Identity check stopped. Waiting for the read to return. Files and prior observations were retained; an already-saved observation may remain.';
    update();
  }

  // Withdraw check authority immediately; defer only active notifier teardown.
  @override
  // ignore: must_call_super
  void dispose() {
    if (isDisposed) return;
    _retired = true;
    _timer?.cancel();
    _timer = null;
    _generation++;
    _review = null;
    _result = null;
    _disposeNotifier();
  }
}

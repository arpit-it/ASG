// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';

import '../models/html/html_reference_report.dart';
import '../models/html/html_source_proposal.dart';
import '../models/html/saved_reviewed_html.dart';
import '../services/html/html_reference_inspector.dart';
import 'base_controller.dart';

/// Advisory analysis of saved text only, with no file or execution authority.
class HtmlReviewedProjectReferenceController extends BaseController {
  HtmlReviewedProjectReferenceController({
    required this.saved,
    required this.authorizeSource,
    Future<HtmlReferenceReport> Function(HtmlSourceProposal)? inspect,
    this.deadline = const Duration(seconds: 10),
  }) : assert(deadline > Duration.zero),
       _inspect = inspect ?? inspectHtmlReferences;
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
  final Future<HtmlReferenceReport> Function(HtmlSourceProposal) _inspect;
  final Duration deadline;
  bool _busy = false, _retained = false;
  bool get busy => _busy;
  bool get retained => _retained;
  String? _error;
  String? get error => _error;
  HtmlReferenceReport? _report;
  int _generation = 0;
  Timer? _timer;

  HtmlReferenceReport? get report {
    final report = _report;
    if (report == null || isDisposed) return null;
    final generation = _generation;
    try {
      authorizeSource();
      return !isDisposed && generation == _generation ? report : null;
    } catch (_) {
      return null;
    }
  }

  Future<void> analyze() async {
    if (isDisposed || _busy) return;
    final generation = ++_generation;
    final elapsed = Stopwatch()..start();
    _busy = true;
    _retained = _report != null;
    _error = null;
    update();
    void expire() {
      stop();
      if (isDisposed) return;
      _error = 'Saved-source analysis deadline reached. Waiting for analysis to return. Files and records were retained.';
      update();
    }

    void current() {
      if (isDisposed || generation != _generation) {
        throw StateError('Saved-source analysis revoked.');
      }
      // Synchronous web parsing can delay Timer delivery. Reject overdue
      // publication using monotonic elapsed time even before its callback runs.
      if (elapsed.elapsed >= deadline) {
        expire();
        throw StateError('Saved-source analysis deadline reached.');
      }
    }

    void authorize() {
      current();
      authorizeSource();
      current();
    }

    final timer = _timer = Timer(deadline, () {
      if (isDisposed || !_busy || generation != _generation) return;
      expire();
    });
    try {
      authorize();
      final result = await _inspect(saved.proposal);
      authorize();
      if (result.elements < 0 ||
          result.references < 0 ||
          result.findings < 0 ||
          result.messages.length > 100 ||
          result.findings < result.messages.length) {
        throw StateError('Invalid advisory report.');
      }
      _report = result;
      _retained = false;
    } catch (_) {
      if (!isDisposed) {
        _retained = _report != null;
        _error ??= 'Saved-source diagnostics failed, stopped or registration changed. No files or records were changed.';
      }
    } finally {
      timer.cancel();
      elapsed.stop();
      if (identical(_timer, timer)) _timer = null;
      _busy = false;
      _error = _error?.replaceFirst(
        'Waiting for analysis to return.',
        'Analysis has returned.',
      );
      update();
    }
  }

  void stop() {
    if (isDisposed || !_busy) return;
    _timer?.cancel();
    _timer = null;
    _generation++;
    _retained = _report != null;
    _error = 'Saved-source analysis stopped. Waiting for analysis to return. Files and records were retained.';
    update();
  }

  // Withdraw report authority and the timer immediately; defer notifier teardown.
  @override
  // ignore: must_call_super
  void dispose() {
    if (isDisposed) return;
    _retired = true;
    _timer?.cancel();
    _timer = null;
    _generation++;
    _report = null;
    _disposeNotifier();
  }
}

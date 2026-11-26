// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';
import 'dart:convert';

import '../models/html/html_runner_result.dart';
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
    this.deadline = const Duration(seconds: 10),
  }) : assert(deadline > Duration.zero),
       runner = runner ?? HtmlReviewedRunner();
  final SavedReviewedHtml saved;
  final void Function() authorizeSource;
  final HtmlReviewedRunner runner;
  final Duration deadline;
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
    _busy = true;
    _result = null;
    _error = null;
    update();
    void current() {
      if (isDisposed ||
          generation != _generation ||
          !identical(displayed, _review)) {
        throw StateError('Identity read revoked.');
      }
    }

    void authorize() {
      current();
      authorizeSource();
      current();
    }

    final timer = _timer = Timer(deadline, () {
      if (isDisposed || !_busy || generation != _generation) return;
      stop();
      _error = 'Identity check deadline reached. Waiting for the read to return. Files and records were retained.';
      update();
    });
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
      _result = HtmlReviewedSourceCheck(
        files: checked.files!,
        bytes: checked.bytes!,
      );
    } catch (_) {
      if (!isDisposed) {
        _error ??= 'Identity check failed, stopped or registration changed. Source remains untrusted. Files and records were retained.';
      }
    } finally {
      timer.cancel();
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
    _error = 'Identity check stopped. Waiting for the read to return. Files and records were retained.';
    update();
  }

  @override
  void dispose() {
    _timer?.cancel();
    _timer = null;
    _generation++;
    _review = null;
    _result = null;
    super.dispose();
  }
}

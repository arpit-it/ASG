// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';
import 'dart:convert';

import '../models/html/html_reference_report.dart';
import '../models/html/html_source_proposal.dart';
import '../models/html/saved_reviewed_html.dart';
import '../services/html/html_reference_inspector.dart';
import 'base_controller.dart';

/// Temporary local edits. Original registration and exported files stay intact.
class HtmlReviewedProjectEditController extends BaseController {
  HtmlReviewedProjectEditController({
    required this.saved,
    required this.authorizeSource,
    Future<HtmlReferenceReport> Function(HtmlSourceProposal)? inspect,
    this.deadline = const Duration(seconds: 10),
  }) : assert(deadline > Duration.zero),
       _draft = saved.proposal,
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
  final Duration deadline;
  final Future<HtmlReferenceReport> Function(HtmlSourceProposal) _inspect;
  HtmlSourceProposal _draft;
  HtmlSourceProposal get draft => _draft;
  HtmlSourceProposal? _candidate;
  HtmlReferenceReport? _report;
  bool _busy = false, _editing = true;
  bool get busy => _busy;
  bool get editing => _editing;
  String? _error;
  String? get error => _error;
  int _generation = 0;
  Timer? _timer;

  HtmlSourceProposal? get candidate {
    final value = _candidate;
    if (value == null) return null;
    try {
      authorizeCandidate(value);
      return value;
    } catch (_) {
      return null;
    }
  }

  HtmlReferenceReport? get report => candidate == null ? null : _report;

  void authorizeCandidate(HtmlSourceProposal displayed) {
    final generation = _generation;
    void current() {
      if (isDisposed ||
          _busy ||
          _editing ||
          generation != _generation ||
          !identical(displayed, _candidate)) {
        throw StateError('Edited review changed.');
      }
    }

    current();
    authorizeSource();
    current();
  }

  void beginEdit() {
    if (isDisposed || _busy) return;
    final value = _candidate;
    if (value != null) _draft = value;
    _generation++;
    _candidate = null;
    _report = null;
    _editing = true;
    _error = null;
    update();
  }

  Future<void> saveEdits(Map<String, String> files) async {
    if (isDisposed || _busy || !_editing) return;
    final generation = ++_generation;
    final elapsed = Stopwatch()..start();
    _busy = true;
    _candidate = null;
    _report = null;
    _error = null;
    void expire() {
      stop();
      if (isDisposed) return;
      _error = 'Edited-source diagnostics deadline reached. Waiting for analysis to return. Original source and editor buffers were retained.';
      update();
    }

    void current() {
      if (isDisposed || generation != _generation) {
        throw StateError('Edit revoked.');
      }
      if (elapsed.elapsed >= deadline) {
        expire();
        throw StateError('Edit deadline reached.');
      }
    }

    void authorize() {
      current();
      authorizeSource();
      current();
    }

    final timer = _timer = Timer(deadline, () {
      if (!isDisposed && _busy && generation == _generation) expire();
    });
    try {
      update();
      authorize();
      // Edited bytes have no new model identity or request provenance.
      final proposal = HtmlSourceProposal.decode(
        jsonEncode({'summary': _draft.summary, 'files': files}),
      );
      authorize();
      final report = await _inspect(proposal);
      authorize();
      if (report.elements < 0 ||
          report.references < 0 ||
          report.findings < 0 ||
          report.messages.length > 100 ||
          report.findings < report.messages.length) {
        throw StateError('Invalid advisory report.');
      }
      _candidate = proposal;
      _report = report;
      _editing = false;
    } catch (_) {
      if (!isDisposed) _error ??= 'Edits are invalid, diagnostics failed or registration changed. Keep nonempty HTML/CSS and existing file/size limits. Editor buffers and original project were retained; correct or retry Save edits for review.';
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
    _generation++;
    _timer?.cancel();
    _timer = null;
    _candidate = null;
    _report = null;
    _error = 'Edited-source diagnostics stopped. Waiting for analysis to return. Original source and editor buffers were retained.';
    update();
  }

  // Withdraw edit authority now; defer only this owner's notifier teardown.
  @override
  // ignore: must_call_super
  void dispose() {
    if (isDisposed) return;
    _retired = true;
    _generation++;
    _timer?.cancel();
    _candidate = null;
    _report = null;
    _disposeNotifier();
  }
}

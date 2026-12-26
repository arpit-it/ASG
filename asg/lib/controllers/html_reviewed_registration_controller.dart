// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';

import '../models/project.dart';
import '../models/html/saved_reviewed_html.dart';
import '../models/html/html_source_proposal.dart';
import '../services/html/html_reviewed_project_store.dart';
import '../services/html/html_reviewed_source_check.dart';
import 'base_controller.dart';

class HtmlReviewedRegistrationController extends BaseController {
  HtmlReviewedRegistrationController({
    required this.proposal,
    required this.directory,
    required this.locallyEdited,
    required this.authorizeSource,
    required this.store,
    HtmlReviewedSourceChecker? checker,
    this.deadline = const Duration(seconds: 10),
  }) : assert(deadline > Duration.zero),
       checker = checker ?? createHtmlReviewedSourceChecker();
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

  final HtmlSourceProposal proposal;
  final String directory;
  final bool locallyEdited;
  final void Function() authorizeSource;
  final HtmlReviewedProjectStore store;
  final HtmlReviewedSourceChecker checker;
  final Duration deadline;
  bool _busy = false;
  bool get busy => _busy;
  String get name => _name;
  String get reviewedName => _reviewedName;

  String? get modelIdLimitError {
    const limit = SavedReviewedHtml.maxResponseModelUnits;
    final id = proposal.responseModel;
    if (id == null || id.length <= limit) return null;
    return 'Registration allows $limit UTF-16 units per model ID. '
        'This ID uses ${id.length}.';
  }

  String? get error => modelIdLimitError ?? _error;
  SavedReviewedHtml? get review => _review;
  StudioProject? get registeredProject => _registeredProject;
  String _name = '', _reviewedName = '';
  String? _error;
  SavedReviewedHtml? _review;
  StudioProject? _registeredProject;
  int _generation = 0;
  bool get supported => checker.supported;

  void editName(String value) {
    if (isDisposed || _busy || _registeredProject != null) return;
    _generation++;
    _name = value;
    _review = null;
    _error = null;
    update();
  }

  void prepareReview() {
    if (isDisposed ||
        _busy ||
        _registeredProject != null ||
        modelIdLimitError != null) {
      return;
    }
    final generation = ++_generation;
    _review = null;
    _error = null;
    try {
      authorizeSource();
      if (isDisposed || generation != _generation) return;
      if (!supported ||
          StudioProject.validateName(_name.trim()) != null ||
          _name.trim().length > 120 ||
          _name.runes.any((r) => r < 32 || r == 127)) {
        throw StateError('Registration unavailable or invalid name.');
      }
      _reviewedName = _name.trim();
      _review = SavedReviewedHtml(
        projectId: 'reviewed-html-${DateTime.now().microsecondsSinceEpoch}',
        directory: directory,
        proposal: proposal,
        locallyEdited: locallyEdited,
      );
    } catch (_) {
      _error = 'Choose a valid project name and a current source review. Registration requires macOS.';
    }
    update();
  }

  Future<void> confirm(SavedReviewedHtml displayed) async {
    if (isDisposed ||
        _busy ||
        _registeredProject != null ||
        !identical(displayed, _review) ||
        !supported) {
      return;
    }
    final generation = ++_generation;
    final elapsed = Stopwatch()..start();
    _busy = true;
    _error = null;
    update();
    void expire() {
      if (isDisposed || !_busy || generation != _generation) return;
      stop();
      if (isDisposed) return;
      _error = 'Registration deadline reached. Waiting for the request to return; an already-saved registration may remain in Projects.';
      update();
    }

    void current() {
      if (isDisposed ||
          generation != _generation ||
          !identical(displayed, _review)) {
        throw StateError('Registration revoked.');
      }
      // Synchronous work can delay Timer delivery; authority still expires.
      if (elapsed.elapsed >= deadline) {
        expire();
        throw StateError('Registration deadline reached.');
      }
    }

    void authorize() {
      current();
      authorizeSource();
      current();
    }

    final timer = Timer(deadline, expire);
    try {
      authorize();
      await checker.check(
        directory: directory,
        proposal: proposal,
        authorizeRead: authorize,
      );
      authorize();
      final project = await store.register(
        displayed,
        _reviewedName,
        authorize: authorize,
      );
      // Own successful registration changes the original review's project list.
      // Only lifecycle authority and the newly verified binding survive here.
      current();
      _registeredProject = project;
    } catch (_) {
      if (!isDisposed) _error ??= 'Registration failed, stopped or source review changed. Exported files and existing records were retained. An already-saved registration may remain in Projects; inspect before retrying.';
    } finally {
      timer.cancel();
      elapsed.stop();
      _busy = false;
      _review = null;
      _error = _error?.replaceFirst(
        'Waiting for the request to return;',
        'The request has returned;',
      );
      update();
    }
  }

  void stop() {
    if (isDisposed || !_busy) return;
    _generation++;
    _review = null;
    _error = 'Registration stopped. Waiting for the request to return; an already-saved registration may remain in Projects.';
    update();
  }

  // Withdraw registration authority now; defer only active notifier teardown.
  @override
  // ignore: must_call_super
  void dispose() {
    if (isDisposed) return;
    _retired = true;
    _generation++;
    _review = null;
    _disposeNotifier();
  }
}

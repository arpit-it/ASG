// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:convert';

import '../../models/html/html_source_proposal.dart';
import '../../models/html/saved_reviewed_html.dart';
import '../../models/html/html_runner_result.dart';
import '../../models/project_runner.dart';
import 'html_reviewed_plan_consent_store.dart';
import 'html_approved_preview_observation_store.dart';
import 'html_reviewed_preview.dart';
import 'html_reviewed_runner.dart';

/// A pinned reviewed-only decision gates fresh identity then passive preview.
/// It never invokes fixed-starter/Flutter execution or changes task status.
class HtmlReviewedPlanPreview implements HtmlReviewedPreview {
  HtmlReviewedPlanPreview({
    required this.store,
    required this.pinned,
    this.observations,
    HtmlReviewedRunner? runner,
  }) : runner = runner ?? HtmlReviewedRunner();
  final HtmlReviewedPlanConsentStore store;
  final String pinned;
  final HtmlApprovedPreviewObservationStore? observations;
  final HtmlReviewedRunner runner;
  int _generation = 0;
  bool _starting = false, _running = false, _opening = false;
  bool _cleanupFailed = false;
  Future<void>? _stopping;
  void Function()? _authority;

  @override
  bool get supported =>
      runner.supported &&
      runner.descriptor.capability(RunnerOperation.checkSources).canDispatch;

  @override
  Future<Uri> start({
    required String directory,
    required HtmlSourceProposal proposal,
    required void Function() authorizeRead,
  }) async {
    if (_starting ||
        _running ||
        _opening ||
        _stopping != null ||
        _cleanupFailed) {
      throw StateError(
        'Settle or clean up the previous approved preview first.',
      );
    }
    if (observations?.isSaving == true) {
      throw StateError('Approved preview observation write pending.');
    }
    if (observations != null && !identical(observations!.consent, store)) {
      throw StateError('Observation consent store mismatch.');
    }
    if (!supported) {
      throw UnsupportedError('Reviewed-plan preview host unavailable.');
    }
    final exact = SavedReviewedHtml(
      projectId: store.saved.projectId,
      directory: directory,
      proposal: proposal,
      locallyEdited: store.saved.locallyEdited,
    );
    if (exact.encode() != store.saved.encode()) {
      throw StateError('Exact consent-bound reviewed source required.');
    }
    final generation = ++_generation;
    _starting = true;
    void authorize() {
      void current() {
        if (generation != _generation) {
          throw StateError('Reviewed-plan preview revoked.');
        }
        store.requireApproved(pinned);
      }

      current();
      authorizeRead();
      current();
    }

    _authority = authorize;
    try {
      authorize();
      observations?.read(); // Refuse corrupt history before dispatch.
      authorize();
      final checked = await runner.execute(
        RunnerOperation.checkSources,
        directory: directory,
        proposal: proposal,
        authorizeRead: authorize,
      );
      authorize();
      final bytes = proposal.files.values.fold<int>(
        0,
        (n, s) => n + utf8.encode(s).length,
      );
      if (checked.operation != RunnerOperation.checkSources ||
          checked.status != RunnerResultStatus.completed ||
          checked.previewUrl != null ||
          checked.files != proposal.files.length ||
          checked.bytes != bytes) {
        throw StateError(
          'Reviewed-plan exact identity check did not complete.',
        );
      }
      final url = await runner.start(
        directory: directory,
        proposal: proposal,
        authorizeRead: authorize,
      );
      authorize();
      await observations?.save(
        pinned,
        files: checked.files!,
        bytes: checked.bytes!,
        authorize: authorize,
      );
      authorize();
      _running = true;
      return url;
    } catch (_) {
      await stop();
      rethrow;
    } finally {
      _starting = false;
    }
  }

  @override
  Future<void> open() async {
    final authorize = _authority;
    if (!_running ||
        _starting ||
        _opening ||
        _stopping != null ||
        _cleanupFailed ||
        authorize == null) {
      throw StateError('Start a currently approved reviewed preview first.');
    }
    _opening = true;
    try {
      authorize();
      await runner.open();
      authorize();
    } catch (_) {
      await stop();
      rethrow;
    } finally {
      _opening = false;
    }
  }

  Future<void> _cleanup() async {
    try {
      await runner.stop();
      _cleanupFailed = false;
    } catch (_) {
      _cleanupFailed = true;
      rethrow;
    } finally {
      _stopping = null;
    }
  }

  @override
  Future<void> stop() {
    _generation++;
    _authority = null;
    _running = false;
    return _stopping ??= _cleanup();
  }
}

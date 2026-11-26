// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:convert';
import 'dart:async';

import '../../models/html/html_source_proposal.dart';
import '../../models/html/saved_reviewed_html.dart';
import '../../models/html/html_runner_result.dart';
import '../../models/project_runner.dart';
import 'html_reviewed_plan_consent_store.dart';
import 'html_approved_preview_observation_store.dart';
import 'html_approved_preview_attempt_store.dart';
import '../../models/html/html_approved_preview_attempt.dart';
import 'html_reviewed_preview.dart';
import 'html_reviewed_runner.dart';

/// A pinned reviewed-only decision gates fresh identity then passive preview.
/// It never invokes fixed-starter/Flutter execution or changes task status.
class HtmlReviewedPlanPreview implements HtmlReviewedPreview {
  HtmlReviewedPlanPreview({
    required this.store,
    required this.pinned,
    this.observations,
    this.attempts,
    HtmlReviewedRunner? runner,
  }) : runner = runner ?? HtmlReviewedRunner();
  final HtmlReviewedPlanConsentStore store;
  final String pinned;
  final HtmlApprovedPreviewObservationStore? observations;
  final HtmlApprovedPreviewAttemptStore? attempts;
  final HtmlReviewedRunner runner;
  // Application-session ownership survives screen/controller disposal. This is
  // not a durable process registry or permission to resume an operation.
  static final _owners = Expando<Map<String, HtmlReviewedPlanPreview>>();
  static HtmlReviewedPlanPreview? retainedFor(
    HtmlReviewedPlanConsentStore store,
  ) => _owners[store.records]?[store.saved.projectId];
  bool get pending => _starting || _opening || _stopping != null;
  bool get cleanupFailed => _cleanupFailed;
  bool get running => _running;

  void _retain() {
    if (pending || _running || _cleanupFailed) {
      throw StateError('Settle the approved preview operation first.');
    }
    final owners = _owners[store.records] ??=
        <String, HtmlReviewedPlanPreview>{};
    final prior = owners[store.saved.projectId];
    if (prior != null && !identical(prior, this)) {
      throw StateError('Settle the retained approved preview owner first.');
    }
    owners[store.saved.projectId] = this;
  }

  void _releaseIfSettled() {
    if (pending || _running || _cleanupFailed) return;
    final owners = _owners[store.records];
    if (identical(owners?[store.saved.projectId], this)) {
      owners?.remove(store.saved.projectId);
    }
  }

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
    final retained = retainedFor(store);
    if (retained != null && !identical(retained, this)) {
      throw StateError('Settle the retained approved preview owner first.');
    }
    if (attempts?.isSaving == true) {
      throw StateError('Approved preview attempt write pending.');
    }
    if (attempts != null && !identical(attempts!.consent, store)) {
      throw StateError('Attempt consent store mismatch.');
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
    _retain();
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
    HtmlPreviewAttemptReservation? reservation;
    var phase = HtmlPreviewAttemptPhase.identity;
    try {
      authorize();
      observations?.read(); // Refuse corrupt history before dispatch.
      authorize();
      final attemptStore = attempts;
      if (attemptStore != null) {
        reservation = await attemptStore.reserve(pinned, authorize);
      }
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
      phase = HtmlPreviewAttemptPhase.preview;
      final url = await runner.start(
        directory: directory,
        proposal: proposal,
        authorizeRead: authorize,
      );
      authorize();
      phase = HtmlPreviewAttemptPhase.observation;
      await observations?.save(
        pinned,
        files: checked.files!,
        bytes: checked.bytes!,
        authorize: authorize,
      );
      authorize();
      final observed = reservation;
      if (observed != null) {
        await attempts!.finish(
          observed,
          status: HtmlPreviewAttemptStatus.startupObserved,
          phase: phase,
        );
        reservation = null;
      }
      authorize();
      _running = true;
      return url;
    } catch (error, stack) {
      final interrupted = generation != _generation;
      Object? settlementFailure;
      try {
        await stop();
      } catch (failure) {
        settlementFailure = failure;
      }
      final failed = reservation;
      if (failed != null) {
        try {
          await attempts!.finish(
            failed,
            status: interrupted
                ? HtmlPreviewAttemptStatus.interrupted
                : HtmlPreviewAttemptStatus.failed,
            phase: phase,
          );
        } catch (failure) {
          settlementFailure ??= failure;
        }
      }
      if (settlementFailure != null) {
        throw StateError(
          'Approved preview failed; cleanup or attempt history could not settle. Retained records and ownership must be inspected.',
        );
      }
      Error.throwWithStackTrace(error, stack);
    } finally {
      _starting = false;
      _releaseIfSettled();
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
      _releaseIfSettled();
    }
  }

  Future<void> _cleanup(Completer<void> completion) async {
    Object? failure;
    StackTrace? trace;
    try {
      await runner.stop();
      _cleanupFailed = false;
    } catch (error, stack) {
      _cleanupFailed = true;
      failure = error;
      trace = stack;
    } finally {
      _stopping = null;
      _releaseIfSettled();
    }
    if (failure == null) {
      completion.complete();
    } else {
      completion.completeError(failure, trace);
    }
  }

  @override
  Future<void> stop() {
    _generation++;
    _authority = null;
    _running = false;
    final pending = _stopping;
    if (pending != null) return pending;
    // Reserve ownership before an injected stop callback can reenter start/stop.
    final completion = Completer<void>();
    _stopping = completion.future;
    unawaited(_cleanup(completion));
    return completion.future;
  }
}

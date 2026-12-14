// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:convert';
import 'dart:async';

import '../models/html/html_reviewed_plan_consent.dart';
import '../services/html/html_approved_preview_observation_store.dart';
import '../services/html/html_approved_preview_attempt_store.dart';
import '../models/html/html_approved_preview_attempt.dart';
import '../models/html/html_approved_preview_attempt_journal.dart';
import '../services/html/html_reviewed_plan_consent_store.dart';
import '../services/html/html_reviewed_plan_preview.dart';
import '../services/html/html_reviewed_preview.dart';

import '../models/html/html_reviewed_operation_plan.dart';
import '../models/html/saved_reviewed_html.dart';
import '../models/requirements_board.dart';
import '../services/requirements_store.dart';
import 'base_controller.dart';

/// Review and explicit decision coordination. Never dispatches source IO.
/// A returned preview session belongs to its separate confirmation controller.
class HtmlReviewedOperationPlanController extends BaseController {
  HtmlReviewedOperationPlanController({
    required this.saved,
    required this.projectName,
    required this.requirements,
    required this.authorizeSource,
    this.consentStore,
    this.previewFactory,
    this.decisionDeadline = const Duration(seconds: 10),
  }) : assert(decisionDeadline > Duration.zero) {
    _restore();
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
  final String projectName;
  final RequirementsStore requirements;
  final void Function() authorizeSource;
  final HtmlReviewedPlanConsentStore? consentStore;
  final HtmlReviewedPreview Function(String pinned)? previewFactory;
  final Duration decisionDeadline;
  bool _busy = false;
  bool get busy => _busy;
  bool get consentEnabled => consentStore != null;
  String _initialContent = HtmlReviewedOperationPlan.contract;
  String get initialContent => _initialContent;
  String? _content, _decisionStatus, _notice;
  bool _draftChanged = false;
  String? get decisionStatus => _decisionStatus;
  String? get notice => _notice;
  int _generation = 0;
  int _cleanupGeneration = 0;
  Timer? _cleanupTimer;
  bool _cleaningPreview = false;
  bool get cleaningPreview => _cleaningPreview;
  String? _previewCleanupNotice;
  String? get previewCleanupNotice => _previewCleanupNotice;
  HtmlReviewedPlanPreview? get _retainedPreview {
    final store = consentStore;
    return isDisposed || store == null
        ? null
        : HtmlReviewedPlanPreview.retainedFor(store);
  }

  bool get retainedPreviewCleanupFailed =>
      _retainedPreview?.cleanupFailed ?? false;
  String? get retainedPreviewStatus {
    final retained = _retainedPreview;
    if (retained == null) return null;
    if (retained.cleanupFailed) {
      return 'An earlier approved preview cleanup failed. Its owner is retained; retry cleanup before another preview.';
    }
    if (retained.pending) {
      return 'An earlier approved preview operation is still settling. Its owner is retained; another preview cannot start. Recheck after it returns.';
    }
    return 'An earlier approved preview is still owned by this application session. Stop it before starting another preview.';
  }

  /// Cleanup is allowed even after consent or source context changes. It cannot
  /// read source, start a preview or recall an already-launched browser.
  Future<void> cleanupRetainedPreview() async {
    if (isDisposed || _cleaningPreview) return;
    final retained = _retainedPreview;
    if (retained == null) return;
    final generation = ++_cleanupGeneration;
    _cleaningPreview = true;
    _previewCleanupNotice = null;
    update();
    final timer = isDisposed
        ? null
        : (_cleanupTimer = Timer(decisionDeadline, () {
            if (isDisposed ||
                generation != _cleanupGeneration ||
                !_cleaningPreview) {
              return;
            }
            _previewCleanupNotice = 'Cleanup wait deadline reached. The owner remains retained until the operation returns; no new preview can start.';
            update();
          }));
    try {
      await retained.stop();
      if (isDisposed || generation != _cleanupGeneration) return;
      final store = consentStore;
      _previewCleanupNotice =
          store != null &&
              identical(HtmlReviewedPlanPreview.retainedFor(store), retained)
          ? 'Cleanup returned, but an earlier startup or browser operation is still settling. Recheck before another preview.'
          : 'Retained preview cleanup completed. Exported files and saved records were retained. An already-dispatched browser launch cannot be recalled.';
    } catch (_) {
      if (!isDisposed && generation == _cleanupGeneration) {
        _previewCleanupNotice = 'Retained preview cleanup failed. Its owner remains retained; retry cleanup after the request returns.';
      }
    } finally {
      timer?.cancel();
      if (identical(_cleanupTimer, timer)) _cleanupTimer = null;
      _cleaningPreview = false;
      update();
    }
  }

  /// Historical metadata only. Reading cannot recover execution authority.
  String? get attemptStatus {
    final store = consentStore;
    if (store == null || isDisposed) return null;
    final generation = _generation;
    try {
      authorizeSource();
      _current(generation);
      final history = HtmlApprovedPreviewAttemptStore(store);
      final journal = history.readJournal();
      final value = journal.attempts.lastOrNull;
      authorizeSource();
      _current(generation);
      if (value == null) return null;
      if (history.readJournal().encode() != journal.encode()) {
        throw StateError('Attempt changed.');
      }
      final label = switch (value.status) {
        HtmlPreviewAttemptStatus.reserved =>
          'outcome unknown; no completion was recorded',
        HtmlPreviewAttemptStatus.startupObserved => 'startup observed',
        HtmlPreviewAttemptStatus.failed => 'failed',
        HtmlPreviewAttemptStatus.interrupted => 'interrupted',
      };
      final recent = journal.attempts.reversed
          .take(5)
          .map((entry) {
            final status = entry.status == HtmlPreviewAttemptStatus.reserved
                ? 'outcome unknown'
                : entry.status.name;
            return '${entry.started.toIso8601String()}: $status (${entry.phase.name})';
          })
          .join('; ');
      return 'Latest approved passive startup attempt: $label. '
          'Retained attempts: ${journal.attempts.length} of ${HtmlApprovedPreviewAttemptJournal.maxAttempts}. New attempts stop when history is full; no entries are removed automatically. Recent metadata (up to 5, newest admission first): $recent. '
          'Started ${value.started.toIso8601String()}; phase ${value.phase.name}. '
          'Historical only; this does not establish a running preview, current approval, file verification or browser cleanup. No resume authority.';
    } catch (_) {
      return 'Approved preview attempt history is unavailable or changed. Existing records were retained.';
    }
  }

  /// Metadata-only historical summary; never grants preview authority.
  String? get observationStatus {
    final store = consentStore;
    if (store == null || isDisposed) return null;
    final generation = _generation;
    try {
      authorizeSource();
      _current(generation);
      final history = HtmlApprovedPreviewObservationStore(store);
      final value = history.read();
      authorizeSource();
      _current(generation);
      if (value == null) return null;
      final current = store.loadCurrent();
      final same =
          current?.approved == true &&
          HtmlApprovedPreviewObservationStore.binding(current!.encode()) ==
              value.decision;
      authorizeSource();
      _current(generation);
      // A callback may change durable metadata during the summary read.
      if (history.read()?.encode() != value.encode() ||
          store.loadCurrent()?.encode() != current?.encode()) {
        throw StateError('Observation context changed.');
      }
      return 'Historical approved passive startup: ${value.at.toIso8601String()}, '
          '${value.files} files, ${value.bytes} UTF-8 bytes. '
          '${same ? 'Matches the current saved approval.' : 'From an earlier decision or context.'} '
          'This does not mean a preview is running or files are currently verified. No resume authority.';
    } catch (_) {
      return 'Approved preview history is unavailable or changed. Existing records were retained.';
    }
  }

  void _restore() {
    final store = consentStore;
    if (store == null) return;
    try {
      authorizeSource();
      if (isDisposed) return;
      final savedDecision = store.read();
      authorizeSource();
      if (!isDisposed && savedDecision != null) {
        _initialContent = savedDecision.content;
      }
    } catch (_) {
      _decisionStatus =
          'Saved decision is unavailable. Existing records were retained.';
    }
  }

  HtmlReviewedPlanConsent? get decision {
    final store = consentStore;
    if (store == null || isDisposed) return null;
    if (_busy || store.isSaving) {
      _decisionStatus = 'Decision write pending. Approval and preview are unavailable until it settles.';
      return null;
    }
    if (_content == null && _draftChanged) {
      _decisionStatus = 'Review the current draft again. Saved decisions do not approve an edited or stopped draft.';
      return null;
    }
    final generation = _generation;
    try {
      authorizeSource();
      _current(generation);
      final stored = store.read();
      final value = store.loadCurrent(content: _content ?? _initialContent);
      authorizeSource();
      _current(generation);
      // External authority callbacks may change the board or durable decision.
      final checked = store.loadCurrent(content: _content ?? _initialContent);
      if (checked?.encode() != value?.encode()) {
        throw StateError('Decision changed.');
      }
      _decisionStatus = value == null
          ? (stored == null
                ? 'No saved reviewed-plan decision.'
                : 'Saved decision is stale or belongs to a different graph. Review and decide again.')
          : '${value.approved ? 'Current approved' : 'Revoked'} reviewed-only plan decision: ${value.at.toIso8601String()}';
      return value;
    } catch (_) {
      if (!isDisposed && generation == _generation) {
        _decisionStatus = 'Saved decision is unavailable or context changed. Existing records were retained.';
      }
      return null;
    }
  }

  HtmlReviewedOperationPlan? _plan;
  String? _identity, _error;
  String? get error => _error;
  int? _boardRevision;
  int? get boardRevision => _boardRevision;
  void _current(int generation) {
    if (isDisposed || generation != _generation) {
      throw StateError('Review revoked.');
    }
  }

  ({RequirementsBoard board, String identity}) _context(int generation) {
    _current(generation);
    authorizeSource();
    _current(generation);
    final board = requirements.load(saved.projectId);
    _current(generation);
    board.validate();
    board.planDocument(projectName);
    final boardJson = jsonEncode(board.toJson());
    if (boardJson.length > 65536) {
      throw StateError('Complete board exceeds the review bound.');
    }
    final identity = jsonEncode({'source': saved.encode(), 'board': boardJson});
    authorizeSource();
    _current(generation);
    final checked = requirements.load(saved.projectId);
    _current(generation);
    checked.validate();
    checked.planDocument(projectName);
    if (jsonEncode(checked.toJson()) != boardJson) {
      throw StateError('Requirements changed during source authorization.');
    }
    final store = consentStore;
    if (store != null &&
        (projectName != store.project.name ||
            saved.encode() != store.saved.encode() ||
            store.reviewIdentity() != identity)) {
      throw StateError('Displayed review differs from the consent context.');
    }
    _current(generation);
    return (board: board, identity: identity);
  }

  HtmlReviewedOperationPlan? get plan {
    final value = _plan;
    if (value == null || isDisposed) return null;
    final generation = _generation;
    try {
      if (_context(generation).identity != _identity) {
        throw StateError('Context changed.');
      }
      return value;
    } catch (_) {
      if (!isDisposed && generation == _generation) {
        _plan = null;
        _error = 'Saved source, registration or requirements changed. Review the current context again. No operation was approved or run.';
      }
      return null;
    }
  }

  void invalidate() {
    if (isDisposed) return;
    _draftChanged = true;
    _generation++;
    _plan = null;
    _identity = null;
    _content = null;
    _notice = null;
    _error = null;
    _boardRevision = null;
    update();
  }

  void review(String content) {
    if (isDisposed || _busy) return;
    _draftChanged = true;
    final generation = ++_generation;
    _content = null;
    _notice = null;
    _plan = null;
    _identity = null;
    _error = null;
    _boardRevision = null;
    try {
      final before = _context(generation);
      final parsed = HtmlReviewedOperationPlan.parse(
        content,
        board: before.board,
      );
      final after = _context(generation);
      if (before.identity != after.identity) {
        throw StateError('Context changed during review.');
      }
      _current(generation);
      _identity = after.identity;
      _content = content;
      _boardRevision = after.board.revision;
      _plan = parsed;
    } catch (_) {
      if (!isDisposed && generation == _generation) _error = 'Review refused. Use only the two reviewed-source operations, exact dependencies and valid complete board mapping. Check the current registration and complete readable requirements. Nothing was read from source files, saved, approved or run.';
    }
    if (!isDisposed && generation == _generation) update();
  }

  void recheck() {
    if (isDisposed) return;
    plan;
    update();
  }

  void stopDecision() {
    if (isDisposed || !_busy) return;
    _generation++;
    _plan = null;
    _identity = null;
    _content = null;
    _notice = null;
    _error = 'Decision save stopped. Waiting for storage to return. An already-saved decision may remain; reopen and review it.';
    update();
  }

  Future<void> saveDecision({required bool approved}) async {
    final store = consentStore;
    if (isDisposed || _busy || store == null) return;
    if (plan == null || _content == null || _identity == null) {
      _error =
          'Review the exact current graph before deciding. Nothing was saved.';
      update();
      return;
    }
    final content = _content!;
    final identity = _identity!;
    final generation = ++_generation;
    final elapsed = Stopwatch()..start();
    _busy = true;
    _error = null;
    _notice = null;
    update();
    void expire() {
      if (isDisposed || !_busy || generation != _generation) return;
      stopDecision();
      if (isDisposed) return;
      _error = 'Decision save deadline reached. Waiting for storage to return. An already-saved decision may remain; reopen and review it.';
      update();
    }

    void current() {
      if (isDisposed ||
          !_busy ||
          generation != _generation ||
          _content != content ||
          _identity != identity ||
          _plan == null) {
        throw StateError('Decision authority revoked.');
      }
      if (elapsed.elapsed >= decisionDeadline) {
        expire();
        throw StateError('Decision deadline reached.');
      }
    }

    void authorize() {
      current();
      final context = _context(generation);
      current();
      if (context.identity != identity) {
        throw StateError('Decision context changed.');
      }
    }

    final timer = Timer(decisionDeadline, expire);
    try {
      authorize();
      await store.save(content, approved: approved, authorize: authorize);
      authorize();
      _initialContent = content;
      _notice =
          '${approved ? 'Approval' : 'Revocation'} saved for this exact reviewed-only graph. No source check or preview was run.';
    } catch (_) {
      if (!isDisposed) _error ??= 'Decision save failed, stopped or context changed. Map every operation to a current board task when tasks exist. The draft and existing records were retained; an already-saved decision may remain. Review stored state before retrying.';
    } finally {
      timer.cancel();
      elapsed.stop();
      _busy = false;
      if (!isDisposed) {
        _error = _error?.replaceFirst(
          'Waiting for storage to return.',
          'Storage has returned.',
        );
        update();
      }
    }
  }

  ({HtmlReviewedPreview preview, void Function() authorize})?
  prepareApprovedPreview() {
    final store = consentStore;
    if (isDisposed || _busy || store == null) return null;
    try {
      if (plan == null) throw StateError('Review required.');
      final value = decision;
      if (value == null || !value.approved || value.content != _content) {
        throw StateError('Current approval required.');
      }
      final generation = _generation;
      final pinned = value.encode();
      void authorize() {
        _current(generation);
        if (_busy || plan == null || _content != value.content) {
          throw StateError('Reviewed plan changed.');
        }
        store.requireApproved(pinned);
        authorizeSource();
        _current(generation);
        if (_busy || plan == null) throw StateError('Review revoked.');
        store.requireApproved(pinned);
      }

      authorize();
      final preview =
          previewFactory?.call(pinned) ??
          HtmlReviewedPlanPreview(
            store: store,
            pinned: pinned,
            observations: HtmlApprovedPreviewObservationStore(store),
            attempts: HtmlApprovedPreviewAttemptStore(store),
          );
      authorize();
      return (preview: preview, authorize: authorize);
    } catch (_) {
      if (!isDisposed) {
        _error = 'A current reviewed-only approval and unchanged graph are required. Nothing was checked or previewed.';
        update();
      }
      return null;
    }
  }

  // Preserve immediate authority/timer withdrawal while deferring notifier teardown.
  @override
  // ignore: must_call_super
  void dispose() {
    if (isDisposed) return;
    _retired = true;
    _cleanupGeneration++;
    _cleanupTimer?.cancel();
    _cleanupTimer = null;
    _generation++;
    _plan = null;
    _identity = null;
    _content = null;
    _disposeNotifier();
  }
}

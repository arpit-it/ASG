// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';
import 'dart:math';

import '../models/imported_linked_dart_diagnostics.dart';
import '../models/imported_dart_support_manifest.dart';
import '../models/imported_linked_commit_edit_comparison_request.dart';
import '../models/imported_linked_commit_edit_comparison_observation.dart';
import '../services/imported_linked_dart_diagnostics_host.dart';
import '../services/imported_linked_dart_diagnostics_store.dart';
import 'base_controller.dart';
import 'imported_advisory_controller.dart';
import '../models/saved_diagnostics_advisory_context.dart';
import '../services/saved_diagnostics_advisory_store.dart';
import '../models/saved_linked_dart_observation.dart';
import '../services/saved_linked_dart_observation_store.dart';

// Ephemeral, exact-store coordination only. Nothing here is serialized and no
// lease, path, PID or result can construct a replacement cleanup capability.
final class _RetainedDiagnosticsCleanup {
  ImportedLinkedDartDiagnosticsController? owner;
  final listeners = <void Function()>{};
  bool _notifying = false;
  void changed() {
    if (_notifying) return;
    _notifying = true;
    try {
      for (final listener in List.of(listeners)) {
        if (listeners.contains(listener)) listener();
      }
    } finally {
      _notifying = false;
    }
  }
}

/// Single-use, leased SDK and isolated-text workflow. Neither supplied review
/// evidence nor historical results restore consent or establish SDK trust.
class ImportedLinkedDartDiagnosticsController extends BaseController {
  ImportedLinkedDartDiagnosticsController({
    required this.compared,
    required this.observation,
    required this.store,
    required this.host,
    SavedLinkedDartObservationStore? savedObservations,
    String Function()? reviewId,
    String Function()? runId,
  }) : savedObservations =
           savedObservations ??
           SavedLinkedDartObservationStore(store.records, diagnostics: store),
       _reviewId = reviewId ?? _nonce,
       _runId = runId ?? _nonce {
    _retainedCleanup.listeners.add(_retainedCleanupChanged);
    _cleanupChanges = store.comparisonStore.cleanupChanges.listen(
      (_) => _retainedCleanupChanged(),
    );
  }
  late final StreamSubscription<void> _cleanupChanges;
  static final _cleanupOwners = Expando<_RetainedDiagnosticsCleanup>();
  _RetainedDiagnosticsCleanup get _retainedCleanup =>
      _cleanupOwners[store.records] ??= _RetainedDiagnosticsCleanup();
  void _retainedCleanupChanged() {
    if (!isDisposed) update();
  }

  bool _retainedRecoveryPending = false;
  bool get _ownsCleanupLease {
    final lease = _lease;
    if (lease == null) return false;
    try {
      store.requireLease(lease);
      return true;
    } catch (_) {
      return false;
    }
  }

  bool get _retainedRecoveryReady =>
      isDisposed &&
      !_busy &&
      !_workerActive &&
      !_cancelPending &&
      !_disposePending &&
      !_retainedRecoveryPending &&
      cleanupUncertain &&
      _ownsCleanupLease;
  ImportedLinkedDartDiagnosticsController? get _matchingRetainedOwner {
    final owner = _retainedCleanup.owner;
    if (owner == null ||
        identical(owner, this) ||
        owner.compared.requestJson != compared.requestJson ||
        owner.observation.recordJson != observation.recordJson) {
      return null;
    }
    return owner;
  }

  bool get hasRetainedCleanup {
    final owner = _matchingRetainedOwner;
    return !isDisposed &&
        owner != null &&
        owner.isDisposed &&
        owner._ownsCleanupLease;
  }

  bool get canRecoverRetainedCleanup =>
      !_busy &&
      hasRetainedCleanup &&
      _matchingRetainedOwner!._retainedRecoveryReady;

  Future<void> Function()? get retainedRecoveryAction {
    if (!canRecoverRetainedCleanup) return null;
    final owner = _matchingRetainedOwner!;
    // A different viewer can retry without changing this viewer's generation.
    final attempt = owner._generation;
    return () async {
      if (identical(owner, _matchingRetainedOwner) &&
          owner._generation == attempt) {
        await recoverRetainedCleanup();
      }
    };
  }

  /// Explicit cleanup of the original live owner, never current worker consent.
  Future<void> recoverRetainedCleanup() async {
    if (!canRecoverRetainedCleanup) return;
    final owner = _matchingRetainedOwner!;
    _beginOperation();
    _stopped = false;
    _clearCurrent();
    _error = null;
    update();
    try {
      if (!await owner._recoverAfterNavigation()) {
        throw StateError('Original cleanup unconfirmed.');
      }
    } catch (_) {
      if (!isDisposed) _error = 'Previous diagnostics cleanup is unconfirmed. Its ownership is retained; retry recovery after it settles.';
    } finally {
      _busy = false;
      update();
    }
    if (!isDisposed && !_stopped && !store.readBusy) await load();
  }

  Future<bool> _recoverAfterNavigation() async {
    if (!identical(_retainedCleanup.owner, this) || !_retainedRecoveryReady) {
      return false;
    }
    final lease = _lease!;
    _retainedRecoveryPending = true;
    _beginOperation();
    _retainedCleanup.changed();
    try {
      store.requireLease(lease);
      await host.recover();
      store.requireLease(lease);
      if (!identical(_lease, lease) ||
          _workerActive ||
          _cancelPending ||
          _disposePending ||
          !host.cleanupConfirmed) {
        throw StateError('Original cleanup unsettled.');
      }
      _cleanupBlocked = false;
      return true;
    } catch (_) {
      _cleanupBlocked = true;
      return false;
    } finally {
      _retainedRecoveryPending = false;
      _busy = false;
      _releaseIfSafe();
    }
  }

  final ImportedLinkedCommitEditComparisonRequest compared;
  final ImportedLinkedCommitEditComparisonObservation observation;
  ImportedAdvisoryController? advisoryForSavedObservation() {
    if (isDisposed || busy || cleanupUncertain) return null;
    final saved = savedObservations.load(compared.root);
    if (saved == null || saved.recordJson != savedObservation?.recordJson) {
      return null;
    }
    final context = SavedDiagnosticsAdvisoryContext(saved);
    return ImportedAdvisoryController(
      inspection: context.inspection,
      context: context,
      store: SavedDiagnosticsAdvisoryStore(store.records, saved),
    );
  }

  final ImportedLinkedDartDiagnosticsStore store;
  final ImportedLinkedDartDiagnosticsHost host;
  final String Function() _reviewId, _runId;
  final SavedLinkedDartObservationStore savedObservations;
  SavedLinkedDartObservation? _savedObservation, _completedSaveRecord;
  SavedLinkedDartObservationSelection? _saveReview;
  String? _savedHistoryError, _saveError;
  int _saveEpoch = 0;
  bool _saving = false;
  bool _reloadingHistory = false;
  SavedLinkedDartObservation? get savedObservation => _savedObservation;

  // A second comparison can produce a new receipt for the very same edit.
  bool get savedComparisonDiffers {
    final review = _savedObservation?.request.sdkReviewRequest;
    return review != null &&
        (review.comparison.requestJson != compared.requestJson ||
            review.comparisonObservation.recordJson != observation.recordJson);
  }

  String? get savedHistoryError => _savedHistoryError;
  String? get saveError => _saveError;
  bool get saving => _saving;
  bool get canPrepareSave =>
      _idle &&
      _savedHistoryError == null &&
      _completedSaveRecord != null &&
      _savedObservation?.recordJson != _completedSaveRecord!.recordJson;

  void _revokeSaveReview() {
    _saveEpoch++;
    _saveReview = null;
  }

  Future<void> _loadSavedObservation() async {
    _savedHistoryError = null;
    _saveError = null;
    try {
      final saved = await savedObservations.reload(compared.root);
      if (!isDisposed) _savedObservation = saved;
    } catch (_) {
      if (isDisposed) return;
      _savedObservation = null;
      _savedHistoryError = 'Saved historical observation is unavailable. Existing records are preserved.';
    }
  }

  Future<void> reloadSavedObservation() async {
    if (isDisposed || busy) return;
    _revokeSaveReview();
    _beginOperation();
    _reloadingHistory = true;
    update();
    try {
      if (!isDisposed) await _loadSavedObservation();
    } finally {
      _reloadingHistory = false;
      _busy = false;
      _releaseIfSafe();
      if (!isDisposed) update();
    }
  }

  // A save can conflict with either the history slot or the source inputs.
  // Recheck only the comparison, leaving valid results available for a retry.
  Future<void> _handleSaveFailure(int epoch, String message) async {
    if (isDisposed || epoch != _saveEpoch) return;
    final selection = _selected;
    if (selection == null) return;
    // Withdrawal revokes the write, but only Stop or disposal cancels
    // this read. Never overwrite a withdrawal message with its result.
    bool cancelled() => isDisposed || (_stopped && epoch != _saveEpoch);

    try {
      final lease = store.acquire();
      _lease = lease;
      await store.verify(selection, () {
        if (cancelled()) throw StateError('Save verification stopped.');
      }, lease: lease);
      if (!isDisposed && epoch == _saveEpoch) _saveError = message;
    } catch (_) {
      if (cancelled()) return;
      if (epoch == _saveEpoch) {
        _saveError = 'Comparison inputs could not be verified. Reload current comparison before trying to save again.';
      }
      _selected = null;
      _clearCurrent();
    }
  }

  Future<SavedLinkedDartObservationSelection?> prepareObservationSave() async {
    if (!canPrepareSave) return null;
    if (_saveReview != null) return _saveReview;
    final epoch = ++_saveEpoch;
    _beginOperation();
    _saveError = null;
    void alive() {
      if (isDisposed || epoch != _saveEpoch) {
        throw StateError('Save review closed.');
      }
    }

    update();
    try {
      alive();
      final selected = await savedObservations.select(
        _completedSaveRecord!,
        expectedPrevious: _savedObservation,
        alive: alive,
      );
      alive();
      _saveReview = selected;
      return selected;
    } catch (_) {
      await _handleSaveFailure(
        epoch,
        'Save review could not be prepared. Reload saved history and recompare current copies.',
      );
      return null;
    } finally {
      _busy = false;
      _releaseIfSafe();
      if (!isDisposed) update();
    }
  }

  void cancelObservationSave(SavedLinkedDartObservationSelection selected) {
    if (isDisposed || _saving || !identical(_saveReview, selected)) return;
    _revokeSaveReview();
    update();
  }

  void withdrawObservationSave() {
    if (isDisposed || !_saving || _saveReview == null) return;
    _revokeSaveReview();
    _saveError = 'Save confirmation was withdrawn. A committed observation is not undone; reload saved history to inspect it.';
    update();
  }

  Future<bool> saveObservation(
    SavedLinkedDartObservationSelection selected, {
    required bool consent,
  }) async {
    if (!consent) {
      cancelObservationSave(selected);
      return false;
    }
    if (!canPrepareSave || !identical(_saveReview, selected)) return false;
    final epoch = _saveEpoch;
    _beginOperation();
    _saving = true;
    _saveError = null;
    bool authorized() =>
        !isDisposed &&
        _saving &&
        epoch == _saveEpoch &&
        identical(_saveReview, selected);
    update();
    try {
      if (!authorized()) return false;
      final saved = await savedObservations.save(
        selected,
        consent: true,
        authorized: authorized,
      );
      if (!authorized()) return false;
      _savedObservation = saved;
      _savedHistoryError = null;
      _revokeSaveReview();
      return true;
    } catch (_) {
      await _handleSaveFailure(
        epoch,
        'Save could not be confirmed. Reload saved history to inspect the retained observation before trying again.',
      );
      return false;
    } finally {
      _saving = false;
      _busy = false;
      _releaseIfSafe();
      if (!isDisposed) update();
    }
  }

  ImportedLinkedDartDiagnosticsSelection? _selected;
  ImportedLinkedDartSdkReviewRequest? _preparedSdkRequest;
  ImportedLinkedDartDiagnosticsRequest? _diagnosticRequest;
  ImportedLinkedDartSdkReviewObservation? _sdkReview, _lastSdkReview;
  ImportedLinkedDartDiagnosticsObservation? _result, _lastObserved;
  Object? _lease;
  bool _busy = false,
      _workerActive = false,
      _stopped = false,
      _cleanupBlocked = false,
      _sdkValid = false,
      _resultValid = false,
      _disposePending = false,
      _cancelPending = false;
  int _generation = 0, _notificationDepth = 0;
  bool _retired = false, _notifierDisposePending = false;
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
      if (_notificationDepth == 0 && _notifierDisposePending) {
        _notifierDisposePending = false;
        super.dispose();
      }
    }
  }

  String? _error;
  Future<void>? _disposeFuture, _cancelFuture;
  final Set<String> _usedReviews = {}, _usedRuns = {};
  ImportedLinkedDartSdkReviewRequest? get preparedSdkRequest =>
      _preparedSdkRequest;
  ImportedLinkedDartDiagnosticsRequest? get diagnosticRequest =>
      _diagnosticRequest;
  ImportedLinkedDartSdkReviewObservation? get sdkReview => _sdkReview;
  ImportedLinkedDartSdkReviewObservation? get lastSdkReview => _lastSdkReview;
  ImportedLinkedDartDiagnosticsObservation? get result => _result;
  ImportedLinkedDartDiagnosticsObservation? get lastObserved => _lastObserved;
  String? get error => _error;
  bool get busy => _busy;
  bool get cleanupUncertain => _cleanupBlocked || !host.cleanupConfirmed;
  bool get workerBlocked => store.readBusy && _lease == null;
  bool get canStop => !isDisposed && _busy && !_stopped && !_reloadingHistory;
  bool get stale {
    try {
      if (_selected == null) return true;
      store.requireInputs(_selected!.inputs);
      return false;
    } catch (_) {
      return true;
    }
  }

  bool get _idle =>
      !isDisposed &&
      !_busy &&
      !_cancelPending &&
      !_disposePending &&
      !cleanupUncertain &&
      !store.readBusy &&
      !stale;
  bool _includeCapturedSupport = false;
  bool get includeCapturedSupport => _includeCapturedSupport;
  ImportedDartSupportManifest? get capturedSupportManifest {
    if (_selected == null || stale) return null;
    try {
      return store.capturedSupportManifest(_selected!);
    } catch (_) {
      return null;
    }
  }

  bool get canIncludeCapturedSupport =>
      _idle && capturedSupportManifest != null;
  void setIncludeCapturedSupport(bool value) {
    if (!_idle ||
        value == _includeCapturedSupport ||
        value && !canIncludeCapturedSupport) {
      return;
    }
    _includeCapturedSupport = value;
    _clearCurrent();
    _error = null;
    update();
  }

  bool get canPrepareSdkReview => _idle && host.supported;
  bool get canReviewSdk => canPrepareSdkReview && _preparedSdkRequest != null;
  bool get sdkReviewCurrent =>
      _sdkValid &&
      !isDisposed &&
      !_stopped &&
      !cleanupUncertain &&
      !stale &&
      _sdkReview?.reviewed == true;
  bool get canDiagnose =>
      _idle &&
      host.supported &&
      host.analysisSupported &&
      sdkReviewCurrent &&
      _diagnosticRequest != null;
  bool get resultCurrent => _resultValid && sdkReviewCurrent && !stale;
  bool get canRecover =>
      !isDisposed &&
      !_busy &&
      !_cancelPending &&
      !_disposePending &&
      cleanupUncertain;
  Future<void>? get cleanupFuture => _disposeFuture ?? _cancelFuture;
  static String _nonce() {
    final r = Random.secure();
    return List.generate(
      16,
      (_) => r.nextInt(256).toRadixString(16).padLeft(2, '0'),
    ).join();
  }

  void _alive(int generation) {
    if (isDisposed || generation != _generation) {
      throw StateError('Linked diagnostics closed.');
    }
    if (_stopped) throw StateError('Linked diagnostics stopped.');
    if (_lease != null) store.requireLease(_lease!);
  }

  void _clearCurrent() {
    _revokeSaveReview();
    _preparedSdkRequest = null;
    _diagnosticRequest = null;
    _sdkValid = false;
    _resultValid = false;
  }

  void _observeCleanup({bool receiptUncertain = false}) {
    if (receiptUncertain || !host.cleanupConfirmed) _cleanupBlocked = true;
  }

  void _releaseIfSafe() {
    if (!_busy &&
        !_workerActive &&
        !_cancelPending &&
        !_disposePending &&
        !_retainedRecoveryPending &&
        !cleanupUncertain &&
        _lease != null) {
      try {
        store.requireLease(_lease!);
        store.release(_lease!);
        _lease = null;
      } catch (_) {
        _cleanupBlocked = true;
      }
    }
    if (identical(_retainedCleanup.owner, this) && _lease == null) {
      _retainedCleanup.owner = null;
    }
    _retainedCleanup.changed();
  }

  Future<void> _work(Future<void> Function(int) action) async {
    if (isDisposed || _busy || _cancelPending || cleanupUncertain) return;
    try {
      _lease = store.acquire();
    } catch (_) {
      _error =
          'Another source worker owns cleanup. Wait for confirmed cleanup.';
      update();
      return;
    }
    final generation = _beginOperation();
    _revokeSaveReview();
    _stopped = false;
    _error = null;
    update();
    try {
      _alive(generation);
      await action(generation);
      _alive(generation);
    } catch (_) {
      _observeCleanup();
      _clearCurrent();
      if (!isDisposed) {
        _error = cleanupUncertain
            ? 'Cleanup is unconfirmed. Shared ownership remains held until explicit recovery.'
            : 'Inputs changed, work stopped or no current result was confirmed. Previous results remain historical.';
      }
    } finally {
      _observeCleanup();
      _workerActive = false;
      _busy = false;
      _releaseIfSafe();
      update();
    }
  }

  Future<void> _verifySelection(
    ImportedLinkedDartDiagnosticsSelection selected,
    int generation,
  ) async {
    try {
      await store.verify(selected, () => _alive(generation), lease: _lease!);
    } catch (_) {
      // A transaction can see peer changes that the local cache cannot.
      // Require Reload before offering another review of unverified inputs.
      if (!_stopped) _selected = null;
      rethrow;
    }
  }

  Future<void> load() async {
    if (isDisposed || _busy || cleanupUncertain) return;
    _clearCurrent();
    _selected = null;
    _includeCapturedSupport = false;
    // Historical evidence is independent of the comparison worker's lease.
    if (store.readBusy) {
      _error =
          'Another source worker owns cleanup. Wait for confirmed cleanup.';
      await reloadSavedObservation();
      return;
    }
    await _work((generation) async {
      await _loadSavedObservation();
      _alive(generation);
      // A peer may have restored either receipt since the comparison opened.
      final refresh = store.refreshReceipts(compared.root);
      if (refresh != null) {
        await refresh;
        _alive(generation);
      }
      final selected = await store.select(
        compared,
        observation,
        lease: _lease!,
        alive: () => _alive(generation),
      );
      await _verifySelection(selected, generation);
      _alive(generation);
      _selected = selected;
    });
  }

  /// Builds exactly one review intent; it performs no SDK IO.
  Future<ImportedLinkedDartSdkReviewRequest?> prepareSdkReview(
    String sdkRoot,
  ) async {
    if (!canPrepareSdkReview) return null;
    _clearCurrent();
    ImportedLinkedDartSdkReviewRequest? prepared;
    await _work((generation) async {
      final selected = _selected!;
      await _verifySelection(selected, generation);
      _alive(generation);
      final id = _reviewId();
      if (_usedReviews.contains(id)) {
        throw StateError('Review nonce already used.');
      }
      final request = store.sdkReviewRequest(
        selected,
        sdkRoot: sdkRoot,
        reviewId: id,
        lease: _lease!,
      );
      _alive(generation);
      store.requireInputs(selected.inputs);
      _preparedSdkRequest = request;
      prepared = request;
    });
    return identical(prepared, _preparedSdkRequest) && !stale && !isDisposed
        ? prepared
        : null;
  }

  Future<void> reviewSdk(ImportedLinkedDartSdkReviewRequest expected) async {
    if (isDisposed || _busy) return;
    if (!canReviewSdk || !identical(expected, _preparedSdkRequest)) {
      if (identical(expected, _preparedSdkRequest)) {
        _preparedSdkRequest = null;
        _usedReviews.add(expected.reviewId);
      }
      if (!isDisposed) {
        _error = 'SDK review scope changed. Prepare a fresh review.';
        update();
      }
      return;
    }
    _preparedSdkRequest = null;
    _usedReviews.add(expected.reviewId);
    _sdkValid = false;
    _diagnosticRequest = null;
    _resultValid = false;
    await _work((generation) async {
      final selected = _selected!;
      await _verifySelection(selected, generation);
      _alive(generation);
      if (!host.supported) throw StateError('SDK review unavailable.');
      _workerActive = true;
      final returned = await host.reviewSdk(expected);
      _observeCleanup(receiptUncertain: returned.cleanupUncertain);
      final value = ImportedLinkedDartSdkReviewObservation.fromJson(
        returned.recordJson,
        request: expected,
      );
      _observeCleanup(receiptUncertain: value.cleanupUncertain);
      _alive(generation);
      if (cleanupUncertain) throw StateError('SDK cleanup unconfirmed.');
      await _verifySelection(selected, generation);
      _alive(generation);
      _sdkReview = value;
      if (value.reviewed) {
        _lastSdkReview = value;
        // SDK evidence is independent of a future analysis capability/scope.
        _sdkValid = true;
        if (!host.analysisSupported) return;
        try {
          final id = _runId();
          if (_usedRuns.contains(id)) {
            throw StateError('Diagnostic nonce already used.');
          }
          final request = store.diagnosticsRequest(
            selected,
            sdkReviewRequest: expected,
            sdkReviewObservation: value,
            runId: id,
            lease: _lease!,
            includeCapturedSupport: _includeCapturedSupport,
          );
          _alive(generation);
          store.requireInputs(selected.inputs);
          _diagnosticRequest = request;
        } catch (_) {
          // Stale/disposed inputs still revoke SDK evidence through _work.
          _alive(generation);
          store.requireInputs(selected.inputs);
          _diagnosticRequest = null;
          _error = 'SDK read confirmed. An isolated analysis scope could not be prepared. Review again to retry analysis.';
        }
      } else {
        _error = 'No SDK review was confirmed. Prepare a fresh review before continuing.';
      }
    });
  }

  Future<void> diagnose(ImportedLinkedDartDiagnosticsRequest expected) async {
    if (isDisposed || _busy) return;
    if (!canDiagnose || !identical(expected, _diagnosticRequest)) {
      if (identical(expected, _diagnosticRequest)) {
        _diagnosticRequest = null;
        _usedRuns.add(expected.runId);
        _resultValid = false;
      }
      if (!isDisposed) {
        _error = 'Diagnostic scope is unavailable or changed. Review again.';
        update();
      }
      return;
    }
    _diagnosticRequest = null;
    _usedRuns.add(expected.runId);
    _resultValid = false;
    await _work((generation) async {
      final selected = _selected!;
      await _verifySelection(selected, generation);
      _alive(generation);
      // Recheck capability after asynchronous journal verification too.
      if (!host.supported || !host.analysisSupported) {
        throw StateError('Isolated analysis unavailable.');
      }
      _workerActive = true;
      final returned = await host.diagnose(expected);
      _observeCleanup(receiptUncertain: returned.cleanupUncertain);
      final value = ImportedLinkedDartDiagnosticsObservation.fromJson(
        returned.recordJson,
        request: expected,
      );
      _observeCleanup(receiptUncertain: value.cleanupUncertain);
      _alive(generation);
      if (cleanupUncertain) throw StateError('Diagnostic cleanup unconfirmed.');
      await _verifySelection(selected, generation);
      _alive(generation);
      _result = value;
      _resultValid = true;
      if (value.completed) {
        _lastObserved = value;
        try {
          _completedSaveRecord = SavedLinkedDartObservation.capture(value);
        } catch (_) {
          _completedSaveRecord = null;
          _saveError = 'This observation is too large or unavailable for local saving. Existing history is preserved.';
        }
      } else {
        _error = 'No complete isolated-file result was confirmed. Previous results remain historical.';
      }
    });
  }

  void clearReview() {
    // History reload does not consume SDK consent. A folder edit can still
    // arrive before the field is disabled and must revoke the previous read.
    if (isDisposed || (_busy && !_reloadingHistory)) return;
    _clearCurrent();
    _error = null;
    update();
  }

  // A retry can reuse the same save selection or retained cleanup owner.
  // Bind the displayed controls to each individual attempt.
  int _beginOperation() {
    _busy = true;
    return ++_generation;
  }

  Future<void> Function()? get recoveryAction {
    if (!canRecover) return null;
    final generation = _generation;
    return () async {
      if (generation == _generation) await recover();
    };
  }

  Future<void> Function()? get stopAction {
    if (!canStop) return null;
    final generation = _generation;
    return () async {
      if (generation == _generation) await stop();
    };
  }

  void Function()? get withdrawSaveAction {
    if (isDisposed || !_saving || _saveReview == null) return null;
    final generation = _generation;
    return () {
      if (generation == _generation) withdrawObservationSave();
    };
  }

  Future<void> stop() async {
    if (!canStop) return;
    _stopped = true;
    if (_lease case final lease?) store.comparisonStore.beginCleanup(lease);
    _clearCurrent();
    Future<void>? future;
    if (_workerActive) {
      _cancelPending = true;
      // Publish the original future before Stop listeners or host callbacks.
      future = Future<void>.microtask(_cancelOwned);
      _cancelFuture = future;
    }
    update();
    if (future != null) await future;
  }

  Future<void> _cancelOwned() async {
    try {
      await host.cancel();
      _observeCleanup();
    } catch (_) {
      _cleanupBlocked = true;
    } finally {
      _cancelPending = false;
      _releaseIfSafe();
      update();
    }
  }

  Future<void> recover() async {
    if (!canRecover) return;
    final generation = _beginOperation();
    _revokeSaveReview();
    _stopped = false;
    _clearCurrent();
    _error = null;
    update();
    try {
      await host.recover();
      _alive(generation);
      if (!host.cleanupConfirmed || _workerActive || _cancelPending) {
        throw StateError('Cleanup unconfirmed.');
      }
      _cleanupBlocked = false;
    } catch (_) {
      _cleanupBlocked = true;
      if (!isDisposed) _error = 'Cleanup recovery could not be confirmed.';
    } finally {
      _busy = false;
      _releaseIfSafe();
      update();
    }
    if (!isDisposed && !cleanupUncertain) await load();
  }

  @override
  void dispose() {
    if (isDisposed) return;
    _retired = true;
    _generation++;
    _stopped = true;
    _clearCurrent();
    _disposePending = true;
    // Reserve idle cleanup too when the shared worker slot is free. Never
    // replace another worker's ownership merely to dispose this idle host.
    if (_lease == null && !store.readBusy) {
      try {
        _lease = store.acquire();
      } catch (_) {
        _cleanupBlocked = true;
      }
    }
    // Retain only this actual owner; another store/cache or serialized record
    // cannot obtain the capability. Pending disposal/work still blocks recovery.
    if (_ownsCleanupLease) {
      store.comparisonStore.beginCleanup(_lease!);
      final retained = _retainedCleanup.owner;
      if (retained == null || identical(retained, this)) {
        _retainedCleanup.owner = this;
      } else {
        _cleanupBlocked = true;
      }
    }
    unawaited(_cleanupChanges.cancel());
    _retainedCleanup.listeners.remove(_retainedCleanupChanged);
    _disposeFuture = _disposeOwned();
    // Retire immediately; notifier teardown alone waits for listener unwind.
    if (_notificationDepth == 0) {
      super.dispose();
    } else {
      _notifierDisposePending = true;
    }
    _retainedCleanup.changed();
  }

  Future<void> _disposeOwned() async {
    try {
      await host.dispose();
      _observeCleanup();
    } catch (_) {
      _cleanupBlocked = true;
    } finally {
      _disposePending = false;
      _releaseIfSafe();
    }
  }
}

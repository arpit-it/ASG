// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';
import 'dart:math';

import '../models/imported_commit_edit_comparison.dart';
import '../models/imported_dart_diagnostics.dart';
import '../models/saved_dart_observation.dart';
import '../services/saved_dart_observation_store.dart';
import '../services/imported_commit_edit_comparison_store.dart';
import '../services/imported_dart_diagnostics_host.dart';
import '../services/imported_dart_diagnostics_store.dart';
import 'base_controller.dart';

class ImportedDartDiagnosticsController extends BaseController {
  ImportedDartDiagnosticsController({
    required this.comparison,
    required this.observation,
    required this.store,
    required this.host,
    String Function()? runId,
    SavedDartObservationStore? savedObservations,
  }) : savedObservations =
           savedObservations ?? SavedDartObservationStore(store.records),
       _runId = runId ?? _nonce;
  final ImportedCommitEditComparisonRequest comparison;
  final ImportedCommitEditComparisonObservation observation;
  final ImportedDartDiagnosticsStore store;
  final ImportedDartDiagnosticsHost host;
  final SavedDartObservationStore savedObservations;
  final String Function() _runId;
  ImportedCommitEditComparisonSelection? _selected;
  ImportedDartDiagnosticsRequest? _request,
      _resultRequest,
      _lastObservedRequest;
  ImportedDartDiagnosticsObservation? _result, _lastObserved;
  Object? _lease;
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

  bool _busy = false,
      _working = false,
      _stopped = false,
      _ready = false,
      _resultValid = false;
  bool _workPending = false,
      _cancelPending = false,
      _disposePending = false,
      _cleanupFailed = false;
  Future<void>? _cancelFuture, _disposeFuture;
  Future<void>? get cleanupFuture => _disposeFuture ?? _cancelFuture;
  String? _error;
  int _reviewInputRevision = 0;
  int get reviewInputRevision => _reviewInputRevision;

  bool _includeCapturedSupport = false;
  bool get includeCapturedSupport => _includeCapturedSupport;
  bool get canIncludeCapturedSupport {
    if (isDisposed || busy || _selected == null || cleanupUncertain || stale) {
      return false;
    }
    try {
      return store.hasCapturedSupport(_selected!);
    } catch (_) {
      return false;
    }
  }

  void setIncludeCapturedSupport(bool value) {
    if (isDisposed ||
        busy ||
        value == _includeCapturedSupport ||
        (value && !canIncludeCapturedSupport)) {
      return;
    }
    _includeCapturedSupport = value;
    clearReview();
  }

  SavedDartObservation? _savedObservation, _completedSaveRecord;
  SavedDartObservationSelection? _saveReview;
  String? _savedHistoryError, _saveError;
  int _saveEpoch = 0;
  bool _saving = false;
  SavedDartObservation? get savedObservation => _savedObservation;
  String? get savedHistoryError => _savedHistoryError;
  String? get saveError => _saveError;
  bool get saving => _saving;
  bool get canPrepareSave =>
      !isDisposed &&
      !busy &&
      _ready &&
      !cleanupUncertain &&
      !store.readBusy &&
      !stale &&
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
      final saved = await savedObservations.reload(comparison.root);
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
    _busy = true;
    update();
    try {
      if (!isDisposed) await _loadSavedObservation();
    } finally {
      _busy = false;
      if (!isDisposed) update();
    }
  }

  SavedDartObservationSelection? prepareObservationSave() {
    if (!canPrepareSave) return null;
    if (_saveReview != null) return _saveReview;
    _saveEpoch++;
    try {
      final selected = savedObservations.select(
        _completedSaveRecord!,
        comparisonObservation: observation,
        expectedPrevious: _savedObservation,
      );
      _saveReview = selected;
      _saveError = null;
      update();
      return !isDisposed && !busy && identical(_saveReview, selected)
          ? selected
          : null;
    } catch (_) {
      _saveReview = null;
      _saveError = 'Save review could not be prepared. Reload saved history and check the comparison before retrying.';
      update();
      return null;
    }
  }

  void cancelObservationSave(SavedDartObservationSelection selected) {
    if (isDisposed || _saving || !identical(_saveReview, selected)) return;
    _revokeSaveReview();
    update();
  }

  /// A failed save can be retried with the same selection. Only the displayed
  /// attempt can be withdrawn by its button.
  void Function()? get withdrawSaveAction {
    if (isDisposed || !_saving || _saveReview == null) return null;
    final epoch = _saveEpoch;
    return () {
      if (epoch == _saveEpoch) withdrawObservationSave();
    };
  }

  void withdrawObservationSave() {
    if (isDisposed || !_saving || _saveReview == null) return;
    _revokeSaveReview();
    _saveError = 'Save confirmation was withdrawn. A committed observation is not undone; reload saved history to inspect it.';
    update();
  }

  Future<bool> saveObservation(
    SavedDartObservationSelection selected, {
    required bool consent,
  }) async {
    if (!consent) {
      cancelObservationSave(selected);
      return false;
    }
    if (!canPrepareSave || !identical(_saveReview, selected)) return false;
    final epoch = ++_saveEpoch;
    _busy = true;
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
      if (!isDisposed && epoch == _saveEpoch) {
        _saveError = 'Save could not be confirmed. Reload saved history to inspect the retained observation before trying again.';
      }
      return false;
    } finally {
      _saving = false;
      _busy = false;
      if (!isDisposed) update();
    }
  }

  ImportedDartDiagnosticsRequest? get request => _request;
  ImportedDartDiagnosticsRequest? get resultRequest => _resultRequest;
  ImportedDartDiagnosticsRequest? get lastObservedRequest =>
      _lastObservedRequest;
  ImportedDartDiagnosticsObservation? get result => _result;
  ImportedDartDiagnosticsObservation? get lastObserved => _lastObserved;
  String? get error => _error;
  bool get busy => _busy || _workPending || _cancelPending || _disposePending;
  bool get supported => host.supported;
  bool get cleanupUncertain => _cleanupFailed || !host.cleanupConfirmed;
  bool get workerBlocked => store.readBusy && _lease == null;
  bool get canStop =>
      !isDisposed && _busy && _working && _lease != null && !_stopped;
  bool get stale {
    try {
      if (_selected == null) return true;
      store.requireInputs(_selected!.inputs);
      return false;
    } catch (_) {
      return true;
    }
  }

  bool get canReview =>
      !isDisposed &&
      !busy &&
      _ready &&
      host.supported &&
      !cleanupUncertain &&
      !store.readBusy &&
      !stale;
  bool get canDiagnose => canReview && _request != null;
  bool get resultCurrent =>
      !isDisposed &&
      _resultValid &&
      !_stopped &&
      _result != null &&
      _resultRequest != null &&
      !stale;
  static String _nonce() {
    final r = Random.secure();
    return List.generate(
      16,
      (_) => r.nextInt(256).toRadixString(16).padLeft(2, '0'),
    ).join();
  }

  void _alive(int generation) {
    if (isDisposed || generation != _generation || _stopped) {
      throw StateError('Diagnostics closed or stopped.');
    }
    if (_lease != null) store.requireLease(_lease!);
  }

  Future<void> load() async {
    if (isDisposed || busy) return;
    final generation = ++_generation;
    _revokeSaveReview();
    _busy = true;
    _ready = false;
    _request = null;
    _resultValid = false;
    _stopped = false;
    _error = null;
    update();
    try {
      _alive(generation);
      await _loadSavedObservation();
      _alive(generation);
      final selected = store.select(comparison, observation);
      await store.verify(selected, () => _alive(generation));
      _alive(generation);
      _selected = selected;
      _ready = true;
    } catch (_) {
      if (!isDisposed) _error = 'Copy comparison inputs changed or recovery is pending. Reopen and compare the copies again.';
    } finally {
      _busy = false;
      update();
    }
  }

  void clearReview() {
    if (isDisposed || busy) return;
    _reviewInputRevision++;
    _request = null;
    _resultValid = false;
    _revokeSaveReview();
    update();
  }

  Future<void> reviewSdk(String sdkRoot) async {
    if (!canReview) return;
    await _work((generation, selected) async {
      _request = null;
      final sdk = await host.reviewSdk(
        comparison: comparison,
        sdkRoot: sdkRoot,
      );
      _alive(generation);
      if (!host.cleanupConfirmed || sdk.root != sdkRoot) {
        throw StateError('SDK review unconfirmed.');
      }
      await store.verify(selected, () => _alive(generation));
      _alive(generation);
      _request = store.request(
        selected: selected,
        observation: observation,
        sdk: sdk,
        runId: _runId(),
        includeCapturedSupport: _includeCapturedSupport,
      );
    });
  }

  /// The view passes the exact reviewed request only after explicit user consent.
  Future<void> diagnose(ImportedDartDiagnosticsRequest expected) async {
    if (!canDiagnose || !identical(expected, _request)) {
      if (!isDisposed && !busy) {
        _error = 'Review the SDK and selected bytes again before consenting.';
        update();
      }
      return;
    }
    await _work((generation, selected) async {
      _request =
          null; // A reviewed intent is single use, including failed runs.
      final value = await host.diagnose(expected);
      _alive(generation);
      if (!host.cleanupConfirmed || value.requestDigest != expected.digest) {
        throw StateError('Diagnostics unconfirmed.');
      }
      await store.verify(selected, () => _alive(generation));
      _alive(generation);
      _result = value;
      _resultRequest = expected;
      _resultValid = true;
      if (value.completed) {
        _lastObserved = value;
        _lastObservedRequest = expected;
        try {
          _completedSaveRecord = SavedDartObservation.capture(
            request: expected,
            observation: value,
          );
        } catch (_) {
          _completedSaveRecord = null;
          _saveError = 'This observation could not be prepared for local saving. Existing history is preserved.';
        }
      }
      if (!value.completed) _error = 'Isolated diagnostics were unavailable or stopped. Review again before retrying.';
    });
  }

  Future<void> _work(
    Future<void> Function(int, ImportedCommitEditComparisonSelection) operation,
  ) async {
    try {
      _lease = store.acquire();
    } catch (_) {
      _error =
          'Another source worker owns cleanup. Wait for confirmed cleanup.';
      update();
      return;
    }
    _workPending = true;
    final generation = ++_generation;
    _revokeSaveReview();
    _busy = true;
    _working = true;
    _stopped = false;
    _resultValid = false;
    _error = null;
    update();
    try {
      _alive(generation);
      final selected = _selected!;
      await store.verify(selected, () => _alive(generation));
      _alive(generation);
      await operation(generation, selected);
    } catch (_) {
      _request = null;
      if (!isDisposed) {
        _error = !cleanupUncertain
            ? 'Diagnostics stopped, inputs changed or the result could not be confirmed. Previous evidence is historical; saved outputs are unchanged.'
            : 'Worker cleanup is unconfirmed. Shared ownership remains held until reconciled.';
      }
    } finally {
      if (_cancelPending) {
        await _cancelFuture;
      } else if (!host.cleanupConfirmed) {
        await _cancelOwned();
      }
      _workPending = false;
      _busy = false;
      _working = false;
      _releaseIfSafe();
      update();
    }
  }

  /// The SDK review and its later diagnostic run have separate Stop actions.
  Future<void> Function()? get stopAction {
    if (!canStop) return null;
    final generation = _generation;
    return () async {
      if (generation == _generation) await stop();
    };
  }

  Future<void> stop() async {
    if (!canStop) return;
    _stopped = true;
    _request = null;
    _resultValid = false;
    await _cancelOwned(notify: true);
  }

  void _releaseIfSafe() {
    final lease = _lease;
    if (lease == null ||
        _workPending ||
        _cancelPending ||
        _disposePending ||
        cleanupUncertain) {
      return;
    }
    try {
      store.requireLease(lease);
      store.release(lease);
      _lease = null;
    } catch (_) {
      _cleanupFailed = true;
    }
  }

  Future<void> _cancelOwned({bool notify = false}) {
    if (_cancelPending) {
      if (notify) update();
      return _cancelFuture!;
    }
    _cancelPending = true;
    // Register the original cleanup future before callbacks or notifications.
    final future = Future<void>.microtask(_settleCancellation);
    _cancelFuture = future;
    if (notify) update();
    return future;
  }

  Future<void> _settleCancellation() async {
    try {
      await host.cancel();
    } catch (_) {
      _cleanupFailed = true;
      if (!isDisposed) {
        _error = 'Worker cleanup is unconfirmed. New work remains blocked.';
      }
    } finally {
      _cancelPending = false;
      _releaseIfSafe();
      update();
    }
  }

  @override
  void dispose() {
    if (isDisposed) return;
    _retired = true;
    _generation++;
    _revokeSaveReview();
    _stopped = true;
    _disposePending = true;
    // Retire immediately. Only notifier teardown waits for notification unwind.
    if (_notificationDepth == 0) {
      super.dispose();
    } else {
      _notifierDisposePending = true;
    }
    _disposeFuture = _settleDisposal();
  }

  Future<void> _settleDisposal() async {
    try {
      await host.dispose();
      if (!_cancelPending && host.cleanupConfirmed) _cleanupFailed = false;
    } catch (_) {
      _cleanupFailed = true;
    } finally {
      _disposePending = false;
      _releaseIfSafe();
    }
  }
}

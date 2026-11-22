// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';
import 'dart:math';

import '../models/imported_linked_dart_diagnostics.dart';
import '../models/imported_linked_commit_edit_comparison_request.dart';
import '../models/imported_linked_commit_edit_comparison_observation.dart';
import '../services/imported_linked_dart_diagnostics_host.dart';
import '../services/imported_linked_dart_diagnostics_store.dart';
import 'base_controller.dart';

/// Single-use, leased SDK and isolated-text workflow. Neither supplied review
/// evidence nor historical results restore consent or establish SDK trust.
class ImportedLinkedDartDiagnosticsController extends BaseController {
  ImportedLinkedDartDiagnosticsController({
    required this.compared,
    required this.observation,
    required this.store,
    required this.host,
    String Function()? reviewId,
    String Function()? runId,
  }) : _reviewId = reviewId ?? _nonce,
       _runId = runId ?? _nonce;
  final ImportedLinkedCommitEditComparisonRequest compared;
  final ImportedLinkedCommitEditComparisonObservation observation;
  final ImportedLinkedDartDiagnosticsStore store;
  final ImportedLinkedDartDiagnosticsHost host;
  final String Function() _reviewId, _runId;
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
  int _generation = 0;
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
  bool get canStop => !isDisposed && _busy && !_stopped;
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
        !cleanupUncertain &&
        _lease != null) {
      store.release(_lease!);
      _lease = null;
    }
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
    final generation = ++_generation;
    _busy = true;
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

  Future<void> load() async {
    if (isDisposed || _busy || cleanupUncertain) return;
    _clearCurrent();
    _selected = null;
    await _work((generation) async {
      final selected = await store.select(
        compared,
        observation,
        lease: _lease!,
        alive: () => _alive(generation),
      );
      await store.verify(selected, () => _alive(generation), lease: _lease!);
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
      await store.verify(selected, () => _alive(generation), lease: _lease!);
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
      await store.verify(selected, () => _alive(generation), lease: _lease!);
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
      await store.verify(selected, () => _alive(generation), lease: _lease!);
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
      await store.verify(selected, () => _alive(generation), lease: _lease!);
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
      await store.verify(selected, () => _alive(generation), lease: _lease!);
      _alive(generation);
      _result = value;
      _resultValid = true;
      if (value.completed) {
        _lastObserved = value;
      } else {
        _error = 'No complete isolated-file result was confirmed. Previous results remain historical.';
      }
    });
  }

  void clearReview() {
    if (isDisposed || _busy) return;
    _clearCurrent();
    _error = null;
    update();
  }

  Future<void> stop() async {
    if (!canStop) return;
    _stopped = true;
    _clearCurrent();
    update();
    if (!_workerActive) return;
    _cancelPending = true;
    final future = _cancelOwned();
    _cancelFuture = future;
    await future;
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
    final generation = ++_generation;
    _busy = true;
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
    _disposeFuture = _disposeOwned();
    super.dispose();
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

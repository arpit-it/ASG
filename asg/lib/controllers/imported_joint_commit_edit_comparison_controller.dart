// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';
import 'dart:math';

import '../models/imported_joint_commit_edit_comparison_request.dart';
import '../models/imported_joint_commit_edit_comparison_observation.dart';
import '../services/imported_joint_commit_edit_comparison_host.dart';
import '../services/imported_joint_commit_edit_comparison_store.dart';
import 'base_controller.dart';

class ImportedJointCommitEditComparisonController extends BaseController {
  ImportedJointCommitEditComparisonController({
    required this.root,
    required this.selectedAttemptId,
    required this.store,
    required this.host,
    this.expectedEditHistoryDigest,
    String Function()? comparisonId,
  }) : _comparisonId = comparisonId ?? _nonce;
  final String root, selectedAttemptId;
  final String? expectedEditHistoryDigest;
  final ImportedJointCommitEditComparisonStore store;
  final ImportedJointCommitEditComparisonHost host;
  final String Function() _comparisonId;
  ImportedJointCommitEditComparisonSelection? _selected;
  ImportedJointCommitEditComparisonRequest? _resultRequest,
      _lastObservedRequest;
  ImportedJointCommitEditComparisonObservation? _result, _lastObserved;
  Map<String, String?>? _resultInputs;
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
      _checking = false,
      _verifyingHandoff = false,
      _stopped = false,
      _ready = false,
      _selectionChanged = false,
      _resultValid = false,
      _cleanupBlocked = false,
      _inFlight = false;
  bool _cancelPending = false, _disposePending = false;
  Future<void>? _cancelFuture, _disposeFuture;
  Future<void>? get cleanupFuture => _disposeFuture ?? _cancelFuture;
  String? _error;
  ImportedJointCommitEditComparisonRequest? get request => _selected?.request;
  ImportedJointCommitEditComparisonRequest? get resultRequest => _resultRequest;
  ImportedJointCommitEditComparisonObservation? get result => _result;
  ImportedJointCommitEditComparisonObservation? get lastObserved =>
      _lastObserved;
  ImportedJointCommitEditComparisonRequest? get lastObservedRequest =>
      _lastObservedRequest;
  String? get error => _error;
  bool get busy => _busy || _inFlight || _cancelPending || _disposePending;
  bool get cleanupUncertain => _cleanupBlocked || !host.cleanupConfirmed;
  bool get workerBlocked => store.readBusy && _lease == null;
  bool get verifyingHandoff => _verifyingHandoff;
  bool get canStop =>
      !isDisposed &&
      _busy &&
      (_checking || _verifyingHandoff) &&
      _lease != null &&
      !_stopped;
  bool get canOpenSdk =>
      !isDisposed &&
      !busy &&
      !cleanupUncertain &&
      !store.readBusy &&
      _result?.status == ImportedJointCommitEditComparisonStatus.matching &&
      resultCurrent &&
      !busy &&
      !cleanupUncertain &&
      !store.readBusy;
  bool get canCompare =>
      !isDisposed &&
      !busy &&
      _ready &&
      host.supported &&
      !cleanupUncertain &&
      !store.readBusy &&
      !stale &&
      !isDisposed &&
      !busy &&
      _ready &&
      !cleanupUncertain;
  bool get stale {
    final selected = _selected;
    if (isDisposed || selected == null || _selectionChanged) return true;
    try {
      store.requireInputs(selected.inputs);
      return isDisposed || _selectionChanged || !identical(_selected, selected);
    } catch (_) {
      // A restored snapshot cannot renew consent. A storage callback may have
      // already started a fresh selection, so only retire the one we checked.
      if (!isDisposed && identical(_selected, selected)) {
        _selectionChanged = true;
        _ready = false;
        _resultValid = false;
      }
      return true;
    }
  }

  bool get resultCurrent {
    final selected = _selected,
        result = _result,
        resultRequest = _resultRequest;
    if (isDisposed ||
        !_resultValid ||
        result == null ||
        _stopped ||
        selected == null ||
        !identical(resultRequest, selected.request) ||
        !identical(_resultInputs, selected.inputs)) {
      return false;
    }
    return !stale &&
        !_stopped &&
        _resultValid &&
        identical(_result, result) &&
        identical(_resultRequest, resultRequest);
  }

  static String _nonce() {
    final random = Random.secure();
    return List.generate(
      16,
      (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
    ).join();
  }

  void _alive(int generation) {
    if (isDisposed || generation != _generation) {
      throw StateError('Comparison closed.');
    }
    if (_lease != null) store.requireLease(_lease!);
  }

  void _success(int generation) {
    _alive(generation);
    if (_stopped) throw StateError('Comparison stopped.');
    if (_selectionChanged) throw StateError('Comparison inputs changed.');
  }

  Future<void> load() async {
    if (isDisposed || busy || cleanupUncertain) return;
    final generation = ++_generation;
    _busy = true;
    _ready = false;
    _selected = null;
    _selectionChanged = false;
    _resultValid = false;
    _stopped = false;
    _error = null;
    update();
    try {
      _success(generation);
      _lease = store.acquire();
      final refresh = store.refreshReview(root);
      if (refresh != null) {
        await refresh;
        _success(generation);
      }
      final selected = await store.read(
        root,
        lease: _lease!,
        selectedAttemptId: selectedAttemptId,
        comparisonId: _comparisonId(),
        alive: () => _success(generation),
        expectedEditHistoryDigest: expectedEditHistoryDigest,
      );
      await store.verify(selected, () => _success(generation), lease: _lease!);
      _success(generation);
      _selected = selected;
      _ready = true;
    } catch (_) {
      if (!isDisposed) {
        _error = 'Saved copy inputs cannot be reviewed. Resolve pending recovery and check the current trusted Python configuration, then reopen history.';
      }
    } finally {
      _releaseIfSafe();
      _busy = false;
      update();
    }
  }

  /// A tap or dialog return may be the first sign of a saved input change.
  /// Keep build-time checks silent and refresh only the original selection.
  bool checkSelectionAction(
    ImportedJointCommitEditComparisonRequest expected, {
    ImportedJointCommitEditComparisonObservation? observation,
  }) {
    bool sameSelection() =>
        !isDisposed &&
        identical(expected, request) &&
        (observation == null ||
            (identical(expected, _resultRequest) &&
                identical(observation, _result)));
    if (!sameSelection()) return false;
    final allowed = observation == null ? canCompare : canOpenSdk;
    if (!sameSelection()) return false;
    if (!allowed && stale && sameSelection()) update();
    return allowed;
  }

  Future<void> compare(
    ImportedJointCommitEditComparisonRequest expected,
  ) async {
    if (isDisposed || busy) return;
    if (!canCompare || !identical(expected, request)) {
      _error = 'Selected copy review changed. Reload before comparing.';
      update();
      return;
    }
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
    _checking = true;
    _inFlight = true;
    _ready = false;
    _resultValid = false;
    _stopped = false;
    _error = null;
    update();
    try {
      _success(generation);
      final selected = _selected!;
      await store.verify(selected, () => _success(generation), lease: _lease!);
      _success(generation);
      final value = await host.compare(expected);
      _observeCleanup(value);
      _success(generation);
      if (value.requestDigest != expected.digest || cleanupUncertain) {
        throw StateError('Comparison unconfirmed.');
      }
      await store.verify(selected, () => _success(generation), lease: _lease!);
      _success(generation);
      if (value.status != ImportedJointCommitEditComparisonStatus.refused) {
        _lastObserved = value;
        _lastObservedRequest = expected;
      }
      _result = value;
      _resultValid = true;
      _resultRequest = expected;
      _resultInputs = selected.inputs;
      if (value.status == ImportedJointCommitEditComparisonStatus.refused) {
        _error = 'No current copy observation was confirmed. Reopen history after checking pending recovery.';
      }
    } catch (_) {
      _observeCleanup(host.lastObservation);
      if (!isDisposed) {
        _error = !cleanupUncertain
            ? 'Comparison stopped, changed inputs or could not be confirmed. Any previous result is historical; saved copy history and outputs are unchanged.'
            : 'Comparison cleanup is unconfirmed. Shared ownership is retained; reconcile the worker before reopening.';
      }
    } finally {
      if (_cancelPending) {
        await _cancelFuture;
      } else if (!host.cleanupConfirmed) {
        await _cancelOwned();
      }
      _observeCleanup(host.lastObservation);
      _inFlight = false;
      _releaseIfSafe();
      _busy = false;
      _checking = false;
      update();
    }
  }

  /// A cached comparison can outlive changes to the durable records. Check the
  /// exact pair under a fresh lease after confirmation. No SDK read is granted.
  Future<bool> verifySdkHandoff(
    ImportedJointCommitEditComparisonRequest expected,
    ImportedJointCommitEditComparisonObservation observation,
  ) async {
    final selected = _selected;
    if (selected == null ||
        !identical(expected, selected.request) ||
        !identical(expected, _resultRequest) ||
        !identical(observation, _result) ||
        !canOpenSdk) {
      return false;
    }
    final Object lease;
    try {
      lease = store.acquire();
    } catch (_) {
      _error =
          'Another source worker is active. Wait for cleanup and try again.';
      update();
      return false;
    }
    _lease = lease;
    final generation = ++_generation;
    _busy = true;
    _verifyingHandoff = true;
    _error = null;
    update();
    void check() {
      _success(generation);
      if (cleanupUncertain ||
          !identical(selected, _selected) ||
          !identical(observation, _result) ||
          !_resultValid) {
        throw StateError('Comparison changed.');
      }
    }

    try {
      check();
      await store.verify(selected, check, lease: lease);
      check();
    } catch (_) {
      if (!isDisposed && generation == _generation) {
        _resultValid = false;
        _error = 'The saved copies could not be confirmed. Reopen history and compare again.';
      }
      return false;
    } finally {
      _releaseIfSafe();
      _verifyingHandoff = false;
      _busy = false;
      update();
    }
    return generation == _generation &&
        canOpenSdk &&
        identical(expected, _resultRequest) &&
        identical(observation, _result);
  }

  /// A later comparison or SDK handoff can start before the button repaints.
  Future<void> Function()? get stopAction {
    if (!canStop) return null;
    final generation = _generation;
    return () async {
      if (generation == _generation) await stop();
    };
  }

  Future<void> stop() async {
    if (!canStop) return;
    if (_verifyingHandoff) {
      // The pending store frame releases its own lease once it settles.
      _generation++;
      _verifyingHandoff = false;
      _error = 'SDK review opening cancelled.';
      update();
      return;
    }
    _stopped = true;
    await _cancelOwned(notify: true);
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
      _cleanupBlocked = true;
    } finally {
      _observeCleanup(host.lastObservation);
      if (!isDisposed && cleanupUncertain) {
        _error = 'Comparison cleanup is unconfirmed. New work remains blocked.';
      }
      _cancelPending = false;
      _releaseIfSafe();
      update();
    }
  }

  void _observeCleanup(ImportedJointCommitEditComparisonObservation? value) {
    if (value?.cleanupUncertain == true) _cleanupBlocked = true;
  }

  void _releaseIfSafe() {
    final lease = _lease;
    if (_inFlight ||
        _cancelPending ||
        _disposePending ||
        cleanupUncertain ||
        lease == null) {
      return;
    }
    try {
      store.requireLease(lease);
      store.release(lease);
      _lease = null;
    } catch (_) {
      _cleanupBlocked = true;
    }
  }

  @override
  void dispose() {
    if (isDisposed) return;
    _retired = true;
    _generation++;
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
    } catch (_) {
      _cleanupBlocked = true;
    } finally {
      _observeCleanup(host.lastObservation);
      _disposePending = false;
      // The original app/codec frame still owns settlement and its lease.
      if (!_busy) _releaseIfSafe();
    }
  }
}

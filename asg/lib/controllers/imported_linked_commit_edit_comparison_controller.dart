// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';
import 'dart:math';

import '../models/imported_linked_commit_edit_comparison_request.dart';
import '../models/imported_linked_commit_edit_comparison_observation.dart';
import '../services/imported_linked_commit_edit_comparison_host.dart';
import '../services/imported_linked_commit_edit_comparison_store.dart';
import 'base_controller.dart';

enum _ComparisonOperation { reload, compare }

class ImportedLinkedCommitEditComparisonController extends BaseController {
  ImportedLinkedCommitEditComparisonController({
    required this.root,
    required this.selectedAttemptId,
    required this.store,
    required this.host,
    this.expectedEditHistoryDigest,
    String Function()? comparisonId,
  }) : _comparisonId = comparisonId ?? _nonce {
    _cleanupChanges = store.cleanupChanges.listen((_) => update());
  }
  late final StreamSubscription<void> _cleanupChanges;
  final String root, selectedAttemptId;
  final String? expectedEditHistoryDigest;
  final ImportedLinkedCommitEditComparisonStore store;
  final ImportedLinkedCommitEditComparisonHost host;
  final String Function() _comparisonId;
  ImportedLinkedCommitEditComparisonSelection? _selected;
  ImportedLinkedCommitEditComparisonRequest? _resultRequest;
  ImportedLinkedCommitEditComparisonObservation? _result, _lastObserved;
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

  _ComparisonOperation? _operation;
  bool get reloading => _operation == _ComparisonOperation.reload;
  bool _stopped = false,
      _ready = false,
      _resultValid = false,
      _cleanupBlocked = false;
  bool _cancelPending = false, _disposePending = false;
  Future<void>? _cancelFuture, _disposeFuture;
  Future<void>? get cleanupFuture => _disposeFuture ?? _cancelFuture;
  String? _error;
  ImportedLinkedCommitEditComparisonRequest? get request => _selected?.request;
  ImportedLinkedCommitEditComparisonRequest? get resultRequest =>
      _resultRequest;
  ImportedLinkedCommitEditComparisonObservation? get result => _result;
  ImportedLinkedCommitEditComparisonObservation? get lastObserved =>
      _lastObserved;
  String? get error => _error;
  bool get busy => _operation != null || _cancelPending || _disposePending;
  bool get cleanupUncertain => _cleanupBlocked || !host.cleanupConfirmed;
  bool get workerBlocked => store.readBusy && _lease == null;
  bool get canStop =>
      !isDisposed &&
      _operation != null &&
      !_stopped &&
      (reloading || _lease != null);
  bool get canCompare =>
      !isDisposed &&
      !busy &&
      _ready &&
      host.supported &&
      !cleanupUncertain &&
      !store.readBusy &&
      !stale;
  bool get stale {
    try {
      if (_selected == null) return true;
      store.requireInputs(_selected!.inputs);
      return false;
    } catch (_) {
      return true;
    }
  }

  bool get resultCurrent {
    if (!_resultValid ||
        _result == null ||
        _stopped ||
        _resultRequest?.digest != request?.digest ||
        _resultInputs == null) {
      return false;
    }
    try {
      store.requireInputs(_resultInputs!);
      return true;
    } catch (_) {
      return false;
    }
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
  }

  Future<void> load() async {
    if (isDisposed || busy || cleanupUncertain) return;
    final generation = ++_generation;
    _operation = _ComparisonOperation.reload;
    _ready = false;
    _selected = null;
    _resultValid = false;
    _stopped = false;
    _error = null;
    update();
    try {
      _success(generation);
      _lease = store.acquire();
      final refresh = store.refresh(root);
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
      if (!isDisposed && !_stopped) {
        _error = 'Saved copy inputs cannot be reviewed. Resolve pending recovery and check the current trusted Python configuration, then reopen history.';
      }
    } finally {
      _operation = null;
      _releaseIfSafe();
      update();
    }
  }

  Future<void> compare(
    ImportedLinkedCommitEditComparisonRequest expected,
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
    _operation = _ComparisonOperation.compare;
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
      if (value.status != ImportedLinkedCommitEditComparisonStatus.refused) {
        _lastObserved = value;
      }
      _result = value;
      _resultValid = true;
      _resultRequest = expected;
      _resultInputs = selected.inputs;
      if (value.status == ImportedLinkedCommitEditComparisonStatus.refused) {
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
      _operation = null;
      _releaseIfSafe();
      update();
    }
  }

  /// Another reload or comparison can start before Stop repaints.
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
    if (_lease case final token?) store.beginCleanup(token);
    if (reloading) {
      // No native worker started. Keep any lease until the read settles.
      _error = 'Reload stopped. Reload the comparison review to continue.';
      update();
      return;
    }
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

  void _observeCleanup(ImportedLinkedCommitEditComparisonObservation? value) {
    if (value?.cleanupUncertain == true) _cleanupBlocked = true;
  }

  void _releaseIfSafe() {
    final lease = _lease;
    if (busy || cleanupUncertain || lease == null) return;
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
    unawaited(_cleanupChanges.cancel());
    _generation++;
    _stopped = true;
    if (_lease case final token?) store.beginCleanup(token);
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
      _releaseIfSafe();
    }
  }
}

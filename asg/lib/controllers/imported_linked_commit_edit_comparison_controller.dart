// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';
import 'dart:math';

import '../models/imported_linked_commit_edit_comparison_request.dart';
import '../models/imported_linked_commit_edit_comparison_observation.dart';
import '../services/imported_linked_commit_edit_comparison_host.dart';
import '../services/imported_linked_commit_edit_comparison_store.dart';
import 'base_controller.dart';

class ImportedLinkedCommitEditComparisonController extends BaseController {
  ImportedLinkedCommitEditComparisonController({
    required this.root,
    required this.selectedAttemptId,
    required this.store,
    required this.host,
    this.expectedEditHistoryDigest,
    String Function()? comparisonId,
  }) : _comparisonId = comparisonId ?? _nonce;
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
  int _generation = 0;
  bool _busy = false,
      _checking = false,
      _stopped = false,
      _ready = false,
      _resultValid = false,
      _cleanupBlocked = false,
      _inFlight = false;
  String? _error;
  ImportedLinkedCommitEditComparisonRequest? get request => _selected?.request;
  ImportedLinkedCommitEditComparisonRequest? get resultRequest =>
      _resultRequest;
  ImportedLinkedCommitEditComparisonObservation? get result => _result;
  ImportedLinkedCommitEditComparisonObservation? get lastObserved =>
      _lastObserved;
  String? get error => _error;
  bool get busy => _busy;
  bool get cleanupUncertain => _cleanupBlocked || !host.cleanupConfirmed;
  bool get workerBlocked => store.readBusy && _lease == null;
  bool get canStop => !isDisposed && _busy && _checking;
  bool get canCompare =>
      !isDisposed &&
      !_busy &&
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
    if (isDisposed || _busy || cleanupUncertain) return;
    final generation = ++_generation;
    _busy = true;
    _ready = false;
    _selected = null;
    _resultValid = false;
    _stopped = false;
    _error = null;
    update();
    try {
      _success(generation);
      _lease = store.acquire();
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

  Future<void> compare(
    ImportedLinkedCommitEditComparisonRequest expected,
  ) async {
    if (isDisposed || _busy) return;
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
      if (!host.cleanupConfirmed) {
        try {
          await host.cancel();
        } catch (_) {
          _cleanupBlocked = true;
        }
      }
      _observeCleanup(host.lastObservation);
      _inFlight = false;
      _releaseIfSafe();
      _busy = false;
      _checking = false;
      update();
    }
  }

  Future<void> stop() async {
    if (!canStop) return;
    _stopped = true;
    update();
    try {
      await host.cancel();
    } catch (_) {
      _cleanupBlocked = true;
      if (!isDisposed) {
        _error = 'Comparison cleanup is unconfirmed. New work remains blocked.';
        update();
      }
    }
  }

  void _observeCleanup(ImportedLinkedCommitEditComparisonObservation? value) {
    if (value?.cleanupUncertain == true) _cleanupBlocked = true;
  }

  void _releaseIfSafe() {
    if (!_inFlight && !cleanupUncertain && _lease != null) {
      store.release(_lease!);
      _lease = null;
    }
  }

  @override
  void dispose() {
    if (isDisposed) return;
    _generation++;
    _stopped = true;
    unawaited(
      host.dispose().then<void>(
        (_) {
          _observeCleanup(host.lastObservation);
          // The pending codec/compare still owns its final settlement and lease.
          if (!_busy) _releaseIfSafe();
        },
        onError: (Object _, StackTrace _) {
          _cleanupBlocked = true;
        },
      ),
    );
    super.dispose();
  }
}

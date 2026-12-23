// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';

import 'base_controller.dart';
import 'imported_head_index_controller.dart';
import '../models/imported_commit_relation.dart';
import '../services/imported_commit_relation_host.dart';
import '../services/imported_commit_relation_store.dart';

class ImportedCommitRelationController extends BaseController {
  ImportedCommitRelationController({
    required this.head,
    required this.store,
    required this.host,
  }) {
    if (head.isDisposed || !identical(store.records, head.store.records)) {
      throw StateError('Matching live HEAD and record namespace are required.');
    }
    head.addListener(_headChanged);
  }
  final ImportedHeadIndexController head;
  final ImportedCommitRelationStore store;
  final ImportedCommitRelationHost host;
  ImportedCommitRelationSelection? _selected;
  ImportedCommitRelationRequest? _confirmation,
      _resultRequest,
      _lastObservedRequest;
  ImportedCommitRelationObservation? _observation, _lastObserved;
  Object? _lease;
  int _generation = 0, _depth = 0;
  bool _retired = false,
      _disposeNotifier = false,
      _busy = false,
      _working = false,
      _stopped = false,
      _valid = false,
      _failedCleanup = false,
      _cancelPending = false,
      _disposePending = false;
  Future<void>? _cancelFuture, _disposeFuture;
  String? _error;
  @override
  bool get isDisposed => _retired || super.isDisposed;
  @override
  void update() {
    if (isDisposed) return;
    _depth++;
    try {
      super.update();
    } finally {
      _depth--;
      if (_depth == 0 && _disposeNotifier) {
        _disposeNotifier = false;
        super.dispose();
      }
    }
  }

  bool get busy => _busy || _cancelPending || _disposePending;
  bool get confirming => _confirmation != null;
  bool get cleanupUncertain => _failedCleanup || !host.cleanupConfirmed;
  bool get supported => host.supported;
  bool get canPrepare =>
      !isDisposed &&
      !busy &&
      !confirming &&
      supported &&
      !cleanupUncertain &&
      !store.readBusy &&
      _headReady;
  bool get _headReady =>
      !head.isDisposed &&
      !head.busy &&
      !head.confirming &&
      !head.cleanupUncertain &&
      head.observationCurrent &&
      head.observation?.observed == true &&
      head.resultRequest != null;
  bool get canStop => !isDisposed && _busy && _working && !_stopped;
  String? get error => _error;
  ImportedCommitRelationObservation? get observation => _observation;
  ImportedCommitRelationObservation? get lastObserved => _lastObserved;
  ImportedCommitRelationRequest? get resultRequest => _resultRequest;
  ImportedCommitRelationRequest? get lastObservedRequest =>
      _lastObservedRequest;
  ImportedCommitRelationSelection? get selection => _selected;
  Future<void>? get cleanupFuture => _disposeFuture ?? _cancelFuture;
  bool get observationCurrent {
    if (isDisposed || !_valid || !_matches) return false;
    try {
      final s = _selected!;
      for (final entry in s.inputs.entries) {
        if (store.records.getString(entry.key) != entry.value) return false;
      }
      return true;
    } catch (_) {
      return false;
    }
  }

  bool get _matches {
    final s = _selected;
    return s != null &&
        _headReady &&
        head.resultRequest?.digest == s.request.head.digest &&
        head.observation?.recordJson != null &&
        ImportedCommitRelationRequest.create(
          head: head.resultRequest!,
          observation: head.observation!,
          publicSelection: s.publicSelection,
        ).matches(s.request);
  }

  void _headChanged() {
    if (isDisposed) return;
    if (_selected != null && !_matches) {
      _valid = false;
      _confirmation = null;
      if (_working) unawaited(cancel());
    }
    update();
  }

  void _alive(int generation) {
    if (isDisposed || generation != _generation || _stopped || !_matches) {
      throw StateError('Relationship review changed or stopped.');
    }
    if (_lease != null) store.requireLease(_lease!);
  }

  Future<ImportedCommitRelationRequest?> prepare() async {
    if (!canPrepare) return null;
    final generation = ++_generation;
    _busy = true;
    _stopped = false;
    _error = null;
    _valid = false;
    update();
    try {
      if (isDisposed || generation != _generation || !_headReady) {
        throw StateError('Review changed.');
      }
      _selected = store.capture(head.resultRequest!, head.observation!);
      await store.verify(_selected!, () => _alive(generation));
      _alive(generation);
      _confirmation = _selected!.request;
      return _confirmation;
    } catch (_) {
      if (!isDisposed) _error = 'Save a matching public branch selection and review current local HEAD evidence again.';
      return null;
    } finally {
      _busy = false;
      update();
    }
  }

  Future<void> inspect(
    ImportedCommitRelationRequest expected, {
    required bool confirmed,
  }) async {
    if (isDisposed || busy || !identical(expected, _confirmation)) return;
    _confirmation = null;
    if (!confirmed) {
      update();
      return;
    }
    if (!supported || cleanupUncertain || !_matches) {
      _error = 'Relationship inputs changed or cleanup is unconfirmed.';
      update();
      return;
    }
    try {
      _lease = store.acquire();
    } catch (_) {
      _error = 'Another source reader owns cleanup.';
      update();
      return;
    }
    final generation = ++_generation;
    _busy = true;
    _working = true;
    _stopped = false;
    _valid = false;
    _error = null;
    update();
    try {
      _alive(generation);
      await store.verify(_selected!, () => _alive(generation));
      _alive(generation);
      final value = await host.inspect(expected);
      _alive(generation);
      if (!host.cleanupConfirmed || value.requestDigest != expected.digest) {
        throw StateError('Unconfirmed relationship.');
      }
      await store.verify(_selected!, () => _alive(generation));
      _alive(generation);
      _observation = value;
      _resultRequest = expected;
      if (value.observed) {
        _lastObserved = value;
        _lastObservedRequest = expected;
      }
      _valid = true;
    } catch (_) {
      if (!isDisposed && !_stopped) {
        _error = 'Relationship could not be confirmed. Previous evidence remains historical.';
      }
    } finally {
      if (_cancelPending) {
        await _cancelFuture;
      } else if (!host.cleanupConfirmed) {
        await _cancelOwned();
      }
      _working = false;
      _busy = false;
      _release();
      update();
    }
  }

  void _release() {
    if (_lease == null ||
        _working ||
        _cancelPending ||
        _disposePending ||
        cleanupUncertain) {
      return;
    }
    try {
      store.requireLease(_lease!);
      store.release(_lease!);
      _lease = null;
    } catch (_) {
      _failedCleanup = true;
    }
  }

  /// A retained Stop must only cancel the displayed relationship read.
  Future<void> Function()? get stopAction {
    if (!canStop) return null;
    final generation = _generation;
    return () async {
      if (generation == _generation) await cancel();
    };
  }

  Future<void> cancel() async {
    if (!canStop) return;
    _stopped = true;
    _valid = false;
    _error =
        'Relationship check stopped. Previous evidence remains historical.';
    await _cancelOwned();
  }

  Future<void> _cancelOwned() {
    if (_cancelPending) return _cancelFuture!;
    _cancelPending = true;
    final f = Future<void>.microtask(() async {
      try {
        await host.cancel();
      } catch (_) {
        _failedCleanup = true;
      } finally {
        _cancelPending = false;
        if (!isDisposed && _stopped && cleanupUncertain) {
          _error = 'Could not confirm that the relationship check stopped. Previous evidence remains historical.';
        }
        _release();
        update();
      }
    });
    _cancelFuture = f;
    update();
    return f;
  }

  @override
  void dispose() {
    if (isDisposed) return;
    _retired = true;
    head.removeListener(_headChanged);
    _generation++;
    _stopped = true;
    _confirmation = null;
    _disposePending = true;
    if (_depth == 0) {
      super.dispose();
    } else {
      _disposeNotifier = true;
    }
    _disposeFuture = Future<void>.microtask(() async {
      try {
        await host.dispose();
      } catch (_) {
        _failedCleanup = true;
      } finally {
        _disposePending = false;
        _release();
      }
    });
  }
}

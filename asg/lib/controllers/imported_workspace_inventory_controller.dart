// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';
import 'dart:math';
import 'dart:convert';

import 'package:crypto/crypto.dart';

import '../models/imported_workspace_inventory_observation.dart';
import '../models/imported_workspace_inventory_read_journal.dart';
import '../services/imported_workspace_inventory_read_journal_store.dart';
import 'imported_index_controller.dart';
import '../services/imported_workspace_inventory_host.dart';
import '../services/imported_workspace_inventory_store.dart';
import 'base_controller.dart';

class ImportedWorkspaceInventoryController extends BaseController {
  ImportedWorkspaceInventoryController({
    required this.root,
    required this.store,
    required this.host,
    required this.index,
    String Function()? inventoryId,
  }) : _inventoryId = inventoryId ?? _nonce {
    index.addListener(_indexChanged);
  }
  final String root;
  final ImportedWorkspaceInventoryStore store;
  final ImportedWorkspaceInventoryHost host;
  final String Function() _inventoryId;
  final ImportedIndexController index;
  ImportedWorkspaceInventoryInputSnapshot? _selected;
  ImportedWorkspaceInventoryRequest? _confirmation, _resultRequest;
  ImportedWorkspaceInventoryObservation? _observation, _lastObserved;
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

  bool _busy = false, _working = false, _stopped = false, _valid = false;
  bool _inspectPending = false,
      _cancelPending = false,
      _disposePending = false,
      _cleanupFailed = false;
  Future<void>? _cancelFuture, _disposeFuture;
  Future<void>? get cleanupFuture => _disposeFuture ?? _cancelFuture;
  String? _error, _historyError;
  ImportedWorkspaceInventoryReadJournal? _history;
  bool _journalUncertain = false;
  ImportedWorkspaceInventoryReadJournalStore? _journalStore;
  ImportedWorkspaceInventoryReadJournalStore get _journal => _journalStore ??=
      ImportedWorkspaceInventoryReadJournalStore(store.records, root);
  ImportedWorkspaceInventoryReadJournal? get history => _history;
  String? get historyError => _historyError;
  bool get journalUncertain => _journalUncertain;

  /// A session-snapshot read only: never grants current result or worker authority.
  void reloadHistory() {
    if (isDisposed) return;
    try {
      _history = _journal.load();
      _historyError = null;
    } catch (_) {
      _historyError = 'Saved workspace inventory history cannot be read. Its bytes are preserved; new reads for this folder are blocked.';
    }
    update();
  }

  void _settlementAllowed(int generation) {
    if (isDisposed ||
        generation != _generation ||
        _lease == null ||
        !host.cleanupConfirmed ||
        _cancelPending ||
        _cleanupFailed) {
      throw StateError('Inventory outcome cannot be recorded.');
    }
    store.requireLease(_lease!);
  }

  bool get supported => host.supported;
  bool get busy => _busy || _cancelPending || _disposePending;
  bool get confirming => _confirmation != null;
  bool get stopping => busy && (_working || _cancelPending) && _stopped;
  bool get cleanupUncertain => _cleanupFailed || !host.cleanupConfirmed;
  bool get workerBlocked => store.readBusy && _lease == null;
  bool get canPrepare =>
      !isDisposed &&
      !busy &&
      !confirming &&
      supported &&
      !cleanupUncertain &&
      !store.readBusy &&
      index.observationCurrent &&
      index.observation?.observed == true &&
      index.resultRequest != null;
  bool get canStop => !isDisposed && _busy && _working && !_stopped;
  String? get error => _error;
  ImportedWorkspaceInventoryObservation? get observation => _observation;
  ImportedWorkspaceInventoryObservation? get lastObserved => _lastObserved;
  ImportedWorkspaceInventoryRequest? get resultRequest => _resultRequest;
  bool get observationCurrent {
    if (isDisposed ||
        !_indexMatches ||
        !_valid ||
        _stopped ||
        _observation == null ||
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

  bool get _indexMatches {
    final selected = _selected;
    if (selected == null ||
        !index.observationCurrent ||
        index.observation?.observed != true ||
        index.resultRequest?.digest != selected.indexRequest.digest) {
      return false;
    }
    return sha256
            .convert(utf8.encode(index.observation!.recordJson))
            .toString() ==
        selected.request.indexObservationDigest;
  }

  void _indexChanged() {
    if (isDisposed) return;
    if (_selected != null && !_indexMatches) {
      _valid = false;
      _confirmation = null;
      if (_busy && _working) unawaited(cancel());
    }
    update();
  }

  static String _nonce() {
    final r = Random.secure();
    return List.generate(
      16,
      (_) => r.nextInt(256).toRadixString(16).padLeft(2, '0'),
    ).join();
  }

  void _alive(int generation) {
    if (isDisposed ||
        generation != _generation ||
        _stopped ||
        (_selected != null && !_indexMatches)) {
      throw StateError('Workspace inventory closed, changed or stopped.');
    }
    if (_lease != null) store.requireLease(_lease!);
  }

  /// Reads only app records; the exact returned snapshot needs explicit consent.
  Future<ImportedWorkspaceInventoryRequest?> prepare(
    List<String> scopes,
  ) async {
    if (!canPrepare) return null;
    final generation = ++_generation;
    _selected = null;
    _busy = true;
    _stopped = false;
    _valid = false;
    _error = null;
    update();
    try {
      _alive(generation);
      final baseline = index.observation, baselineRequest = index.resultRequest;
      if (!index.observationCurrent ||
          baseline?.observed != true ||
          baselineRequest == null) {
        throw StateError('A current explicit index read is required.');
      }
      final selected = store.read(
        root: root,
        indexRequest: baselineRequest,
        indexObservation: baseline!,
        scopes: List<String>.of(scopes),
        inventoryId: _inventoryId(),
      );
      _selected = selected;
      await store.verify(selected, () => _alive(generation));
      _alive(generation);
      _selected = selected;
      _confirmation = selected.request;
      return _confirmation;
    } catch (_) {
      if (!isDisposed) _error = 'The reviewed scopes or current index, folder or interpreter cannot be reviewed. Read the index again and check Runtime setup.';
      return null;
    } finally {
      _busy = false;
      update();
    }
  }

  Future<void> inspect(
    ImportedWorkspaceInventoryRequest expected, {
    required bool confirmed,
  }) async {
    if (isDisposed || busy || !identical(expected, _confirmation)) return;
    _confirmation = null;
    if (!confirmed) {
      update();
      return;
    }
    if (!supported || cleanupUncertain) {
      _error = 'Workspace inventory is unavailable or cleanup is unconfirmed.';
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
    _inspectPending = true;
    _busy = true;
    _working = true;
    _stopped = false;
    _valid = false;
    _error = null;
    update();
    ImportedWorkspaceInventoryReadReservation? reservation;
    var reservationAttempted = false;
    try {
      _alive(generation);
      final selected = _selected!;
      await store.verify(selected, () => _alive(generation));
      _alive(generation);
      reservationAttempted = true;
      reservation = await _journal.reserve(
        selected,
        lease: _lease!,
        authorize: () => _alive(generation),
        settlementAuthorize: () => _settlementAllowed(generation),
      );
      _alive(generation);
      reloadHistory();
      // Recheck durable inputs and the original current index after notification.
      await store.verify(selected, () => _alive(generation));
      _alive(generation);
      final value = await host.inspect(expected);
      _alive(generation);
      if (!host.cleanupConfirmed || value.requestDigest != expected.digest) {
        throw StateError('Workspace inventory unconfirmed.');
      }
      await store.verify(selected, () => _alive(generation));
      _alive(generation);
      value.verifyIndex(
        expected,
        selected.indexRequest,
        selected.indexObservation,
      );
      _alive(generation);
      _history = await _journal.finish(reservation, observation: value);
      _alive(generation);
      _observation = value;
      _resultRequest = expected;
      _resultInputs = selected.inputs;
      _valid = true;
      if (value.observed) _lastObserved = value;
    } catch (_) {
      final outcomeWasAttempted = reservation?.finishAttempted ?? false;
      if (reservation != null && !reservation.finishAttempted && !isDisposed) {
        if (_cancelPending) await _cancelFuture;
        if (!host.cleanupConfirmed) await _cancelOwned();
        if (!isDisposed && host.cleanupConfirmed && !_cleanupFailed) {
          try {
            _history = await _journal.finish(
              reservation,
              localState: _stopped
                  ? ImportedWorkspaceInventoryReadState.stoppedLocally
                  : ImportedWorkspaceInventoryReadState.failedLocally,
            );
          } catch (_) {
            _journalUncertain = true;
          }
        }
      }
      if (reservationAttempted &&
          (reservation == null || outcomeWasAttempted)) {
        // A failed acknowledgement is not repaired using cached equality.
        // This flag remains visible even after a session-history reload.
        _journalUncertain = true;
      }
      if (!isDisposed) {
        _error = host.cleanupConfirmed
            ? 'Inventory stopped, inputs changed or the result could not be confirmed. Previous evidence is historical.'
            : 'Worker cleanup is unconfirmed. Shared ownership remains held until reconciled.';
      }
    } finally {
      if (_cancelPending) {
        await _cancelFuture;
      } else if (!host.cleanupConfirmed) {
        await _cancelOwned();
      }
      _inspectPending = false;
      _busy = false;
      _working = false;
      _releaseIfSafe();
      update();
    }
  }

  void _releaseIfSafe() {
    final lease = _lease;
    if (lease == null ||
        _inspectPending ||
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

  /// A retained Stop button must never cancel a later read on this controller.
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
    await _cancelOwned(notify: true);
  }

  Future<void> _cancelOwned({bool notify = false}) {
    if (_cancelPending) {
      if (notify) update();
      return _cancelFuture!;
    }
    _cancelPending = true;
    // Register this original cleanup frame before notifying or calling host code.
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
    index.removeListener(_indexChanged);
    _generation++;
    _stopped = true;
    _confirmation = null;
    _disposePending = true;
    // Retire immediately; notifier list teardown waits for notification unwind.
    // Original host disposal begins now and never releases a pending app frame.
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

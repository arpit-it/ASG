// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';
import 'dart:math';

import '../models/imported_index_observation.dart';
import '../models/imported_index_read_journal.dart';
import '../services/imported_index_read_journal_store.dart';
import '../services/imported_index_host.dart';
import '../services/imported_index_store.dart';
import 'base_controller.dart';

class ImportedIndexController extends BaseController {
  ImportedIndexController({
    required this.root,
    required this.store,
    required this.host,
    String Function()? readId,
  }) : _readId = readId ?? _nonce;
  final String root;
  final ImportedIndexStore store;
  final ImportedIndexHost host;
  final String Function() _readId;
  ImportedIndexSelection? _selected;
  ImportedIndexReadRequest? _confirmation, _resultRequest;
  ImportedIndexObservation? _observation, _lastObserved;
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
  ImportedIndexReadJournal? _history;
  bool _journalUncertain = false;
  ImportedIndexReadJournalStore? _journalStore;
  ImportedIndexReadJournalStore get _journal =>
      _journalStore ??= ImportedIndexReadJournalStore(store.records, root);
  ImportedIndexReadJournal? get history => _history;
  String? get historyError => _historyError;
  bool get journalUncertain => _journalUncertain;

  /// A session-snapshot read only: never grants current result or worker authority.
  void reloadHistory() {
    if (isDisposed) return;
    try {
      _history = _journal.load();
      _historyError = null;
    } catch (_) {
      _historyError = 'Saved index-read history cannot be read. Its bytes are preserved; new reads for this folder are blocked.';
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
      throw StateError('Index outcome cannot be recorded.');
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
      !store.readBusy;
  bool get canStop => !isDisposed && _busy && _working && !_stopped;
  String? get error => _error;
  ImportedIndexObservation? get observation => _observation;
  ImportedIndexObservation? get lastObserved => _lastObserved;
  ImportedIndexReadRequest? get resultRequest => _resultRequest;
  bool get observationCurrent {
    if (isDisposed ||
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

  static String _nonce() {
    final r = Random.secure();
    return List.generate(
      16,
      (_) => r.nextInt(256).toRadixString(16).padLeft(2, '0'),
    ).join();
  }

  void _alive(int generation) {
    if (isDisposed || generation != _generation || _stopped) {
      throw StateError('Index read closed or stopped.');
    }
    if (_lease != null) store.requireLease(_lease!);
  }

  /// Reads only app records; the exact returned snapshot needs explicit consent.
  Future<ImportedIndexReadRequest?> prepare({String? metadataRoot}) async {
    if (!canPrepare) return null;
    final generation = ++_generation;
    _busy = true;
    _stopped = false;
    _valid = false;
    _error = null;
    update();
    try {
      _alive(generation);
      final selected = store.read(root, _readId(), metadataRoot: metadataRoot);
      await store.verify(selected, () => _alive(generation));
      _alive(generation);
      _selected = selected;
      _confirmation = selected.request;
      return _confirmation;
    } catch (_) {
      if (!isDisposed) _error = 'The folder or current interpreter cannot be reviewed. Reopen the folder and check Runtime setup.';
      return null;
    } finally {
      _busy = false;
      update();
    }
  }

  Future<void> inspect(
    ImportedIndexReadRequest expected, {
    required bool confirmed,
  }) async {
    if (isDisposed || busy || !identical(expected, _confirmation)) return;
    _confirmation = null;
    if (!confirmed) {
      update();
      return;
    }
    if (!supported || cleanupUncertain) {
      _error = 'Local index reading is unavailable or cleanup is unconfirmed.';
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
    ImportedIndexReadReservation? reservation;
    var reservationAttempted = false;
    try {
      _alive(generation);
      final selected = _selected!;
      await store.verify(selected, () => _alive(generation));
      _alive(generation);
      reservationAttempted = true;
      reservation = await _journal.reserve(
        selected,
        authorize: () => _alive(generation),
        settlementAuthorize: () => _settlementAllowed(generation),
        lease: _lease!,
      );
      _alive(generation);
      reloadHistory();
      // History listeners may change inputs. Revalidate after that notification
      // before entering the helper, under the same original operation token.
      await store.verify(selected, () => _alive(generation));
      _alive(generation);
      final value = await host.inspect(expected);
      _alive(generation);
      if (!host.cleanupConfirmed || value.requestDigest != expected.digest) {
        throw StateError('Index observation unconfirmed.');
      }
      await store.verify(selected, () => _alive(generation));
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
                  ? ImportedIndexReadState.stoppedLocally
                  : ImportedIndexReadState.failedLocally,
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
            ? 'Index reading stopped, inputs changed or the result could not be confirmed. Previous evidence is historical.'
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
      // The original future is already registered; notify new Stop intent
      // without dispatching another cleanup request.
      if (notify) update();
      return _cancelFuture!;
    }
    _cancelPending = true;
    // Register the pending frame/future before a notification or host callback
    // can reenter disposal. Cleanup itself remains on this original host.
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
    _stopped = true;
    _confirmation = null;
    _disposePending = true;
    // Retire immediately, but ChangeNotifier cannot clear its listener list
    // inside its own notification. Resource cleanup still starts now.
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
      // A later explicit acknowledgment from the same original host may
      // reconcile an earlier cancellation failure, never a pending late frame.
      if (!_cancelPending && host.cleanupConfirmed) _cleanupFailed = false;
    } catch (_) {
      _cleanupFailed = true;
    } finally {
      _disposePending = false;
      _releaseIfSafe();
    }
  }
}

// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';
import 'dart:math';

import '../models/imported_linked_commit_edit_request.dart';
import '../models/imported_linked_commit_edit_record.dart';
import '../models/imported_linked_commit_edit_observation.dart';
import '../models/imported_linked_commit_copy_recheck_request.dart';
import '../models/imported_linked_commit_copy_recheck_observation.dart';
import '../services/imported_linked_commit_copy_recheck_host.dart';
import '../models/project_inspection.dart';
import '../models/imported_linked_commit_proposal_record.dart';
import '../services/folder_picker.dart';
import '../services/imported_linked_commit_edit_store.dart';
import '../services/imported_linked_commit_edit_host.dart';
import '../services/record_storage.dart' show LinkedOriginalReview;
import 'base_controller.dart';

enum _EditOperation { reload, review, prepare }

class ImportedLinkedCommitEditController extends BaseController {
  ImportedLinkedCommitEditController({
    required this.root,
    required this.store,
    required this.host,
    required this.reader,
    this.inspection,
    this.expectedCopyDigest,
    FolderPicker? picker,
    DateTime Function()? clock,
    String Function()? attemptId,
  }) : _picker = picker ?? FolderPicker(),
       _clock = clock ?? DateTime.now,
       _attemptId = attemptId ?? _nonce;
  final String root;
  final ProjectInspection? inspection;
  final String? expectedCopyDigest;
  final FolderPicker _picker;
  ImportedLinkedCommitProposalRecord? get currentProposal =>
      _inputsCurrent ? _selected?.saved : null;
  String? get originalCopyPath =>
      _selected?.copyHistory.lastPrepared?.observation?.copyPath;
  // The view also uses this identity for its Reload action. A stale Plan
  // must block a new read without preventing a reload of the same selection.
  ImportedLinkedCommitEditSelection? get readReview =>
      _original?.current == false ? null : _selected;
  bool get canPick => canReview && _picker.supported;
  final ImportedLinkedCommitEditStore store;
  final ImportedLinkedCommitEditHost host;
  final ImportedLinkedCommitCopyRecheckHost reader;
  _EditOperation? _operation;
  bool get reloading => _operation == _EditOperation.reload;
  bool get reviewing => _operation == _EditOperation.review;
  bool _cleanupUncertain = false;
  final DateTime Function() _clock;
  final String Function() _attemptId;
  ImportedLinkedCommitEditRecord? _history;
  bool _historyVerified = false;
  ImportedLinkedCommitEditSelection? _selected;
  ImportedLinkedCommitEditRequest? _draft;
  ImportedLinkedCommitEditObservation? _reported;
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

  bool _busy = false, _ready = false, _stopped = false, _stale = false;
  bool _operationPending = false,
      _cancelPending = false,
      _disposePending = false;
  Future<void>? _cancelFuture, _disposeFuture;
  Future<void>? get cleanupFuture => _disposeFuture ?? _cancelFuture;
  LinkedOriginalReview? _original;
  String? _error;
  ImportedLinkedCommitEditRecord? get history => _history;
  ImportedLinkedCommitEditRequest? get draft => _draft;
  ImportedLinkedCommitEditObservation? get reported => _reported;
  String? get error {
    if (_error != null || isDisposed || busy || !_ready || _inputsCurrent) {
      return _error;
    }
    return 'Saved inputs changed. Reload proposal inputs and history before reviewing the original copy.';
  }

  bool get busy =>
      _busy || _operationPending || _cancelPending || _disposePending;
  bool get historyOnly => inspection == null;
  bool get cleanupUncertain =>
      _cleanupUncertain || !host.cleanupConfirmed || !reader.cleanupConfirmed;
  bool get workerBlocked => store.readBusy && _lease == null;
  bool get canStop =>
      !isDisposed && _busy && _operation != null && _lease != null && !_stopped;

  // A failed reload can leave the last receipt and its cached bytes unchanged.
  // Verify history separately so viewing it does not depend on a current Plan.
  int get operationRevision => _generation;

  bool canCompareReceipt(ImportedLinkedCommitEditRecord receipt) {
    if (isDisposed ||
        busy ||
        cleanupUncertain ||
        !_historyVerified ||
        !identical(receipt, _history) ||
        receipt.needsRecovery ||
        receipt.lastPrepared == null) {
      return false;
    }
    try {
      store.requireInputs({
        ImportedLinkedCommitEditStore.key(root): receipt.recordJson,
      });
      return true;
    } catch (_) {
      return false;
    }
  }

  bool get canReview =>
      !isDisposed &&
      !busy &&
      _ready &&
      host.supported &&
      reader.supported &&
      !cleanupUncertain &&
      !store.readBusy &&
      (_history?.canBegin ?? false) &&
      _inputsCurrent;

  // A sibling view may already have refreshed this session's Plan. Check
  // the whole selection before offering a read, even before a draft exists.
  // The durable check in review still protects against unseen peer changes.
  bool get _inputsCurrent {
    final selected = _selected;
    if (selected == null || _original?.current == false) return false;
    try {
      store.requireInputs(selected.inputs);
      return true;
    } catch (_) {
      return false;
    }
  }

  bool get stale =>
      _stale ||
      _original?.current == false ||
      (_draft != null && !_inputsCurrent);
  bool get canPrepare => canReview && _draft != null && !_stale;
  bool get canAcknowledge =>
      !isDisposed &&
      !busy &&
      !cleanupUncertain &&
      !store.readBusy &&
      _historyVerified &&
      (_history?.needsRecovery ?? false);
  static String _nonce() {
    final random = Random.secure();
    return List.generate(
      16,
      (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
    ).join();
  }

  void _alive(int generation) {
    if (isDisposed || generation != _generation) {
      throw StateError('Copy view closed.');
    }
    if (_lease != null) store.requireLease(_lease!);
  }

  void _success(int generation) {
    _alive(generation);
    if (_stopped) throw StateError('Copy stopped.');
  }

  // Only admission needs fresh consent. A dispatched worker still has to
  // settle or journal recovery against its original request.
  void _requireReview(int generation) {
    _success(generation);
    _original?.requireCurrent();
  }

  int _destinationRevision = 0;

  void invalidateDraft() {
    if (isDisposed) return;
    _destinationRevision++;
    _stale = _draft != null;
    if (!busy) update();
  }

  Future<void> load() async {
    if (isDisposed || busy || _lease != null || cleanupUncertain) return;
    ImportedLinkedCommitEditRecord? verifiedHistory;
    _operation = _EditOperation.reload;
    _operationPending = true;
    final generation = ++_generation;
    _busy = true;
    _ready = false;
    _original = null;
    _historyVerified = false;
    _selected = null;
    _stopped = false;
    _error = null;
    _stale = _draft != null;
    try {
      _lease = store.acquire();
      update();
      _success(generation);
      final refresh = store.refresh(root, includeReview: !historyOnly);
      if (refresh != null) {
        await refresh;
        _success(generation);
      }
      final history = await store.history(
        root,
        alive: () => _success(generation),
      );
      await store.verify(
        history.inputs,
        () => _success(generation),
        lease: _lease!,
      );
      _success(generation);
      verifiedHistory = history.record;
      if (historyOnly) return;
      _original = LinkedOriginalReview.capture(store.records, root);
      final selected = await store.read(
        inspection!,
        lease: _lease!,
        alive: () => _requireReview(generation),
        expectedCopyDigest: expectedCopyDigest,
      );
      if (selected.saved.root != root ||
          inspection!.root != root ||
          (expectedCopyDigest != null &&
              selected.copyHistory.digest != expectedCopyDigest)) {
        throw StateError('Selected proposal history changed.');
      }
      await store.verify(
        selected.inputs,
        () => _requireReview(generation),
        lease: _lease!,
      );
      _requireReview(generation);
      _selected = selected;
      verifiedHistory = selected.history;
      _ready = true;
    } catch (_) {
      if (!isDisposed && !_stopped) {
        _error = 'Saved proposed-copy inputs or history could not be loaded. Existing history is retained. Review the committed plan and runtime, then reload or reopen the app.';
      }
    } finally {
      // A failed Plan check can still leave independently verified history.
      // Stop retires both decisions, even after history verification finished.
      if (!isDisposed && !_stopped && verifiedHistory != null) {
        _history = verifiedHistory;
        _historyVerified = true;
      }
      _operation = null;
      _operationPending = false;
      _busy = false;
      _releaseIfSafe();
      update();
    }
  }

  Future<String?> pickDestination() async {
    if (!canPick) return null;
    final revision = _destinationRevision;
    final generation = ++_generation;
    _busy = true;
    _stopped = false;
    _error = null;
    update();
    String? picked;
    try {
      _success(generation);
      if (!_inputsCurrent) return null;
      picked = await _picker.pick();
      _success(generation);
      if (picked != null) _stale = _draft != null;
    } catch (_) {
      if (!isDisposed && revision == _destinationRevision) {
        _error = 'Destination selection failed. Your typed path is retained.';
      }
    } finally {
      _busy = false;
      update();
    }
    return !isDisposed &&
            generation == _generation &&
            !_stopped &&
            revision == _destinationRevision &&
            _inputsCurrent
        ? picked
        : null;
  }

  Future<void> review(
    String destination, {
    required bool readAuthorized,
    required ImportedLinkedCommitEditSelection? expectedReview,
  }) async {
    if (!readAuthorized ||
        !canReview ||
        expectedReview == null ||
        !identical(expectedReview, _selected)) {
      return;
    }
    try {
      _lease = store.acquire();
    } catch (_) {
      _error = 'Another source worker owns cleanup.';
      update();
      return;
    }
    final revision = _destinationRevision;
    _operationPending = true;
    final generation = ++_generation;
    _busy = true;
    _operation = _EditOperation.review;
    _stopped = false;
    _error = null;
    _stale = _draft != null;
    update();
    try {
      _requireReview(generation);
      store.requireInputs(expectedReview.inputs);
      final selected = await store.read(
        inspection!,
        lease: _lease!,
        alive: () => _requireReview(generation),
        expectedCopyDigest: expectedCopyDigest,
      );
      if (selected.saved.root != root ||
          inspection!.root != root ||
          (expectedCopyDigest != null &&
              selected.copyHistory.digest != expectedCopyDigest)) {
        throw StateError('Selected copy history changed.');
      }
      await store.verify(
        selected.inputs,
        () => _requireReview(generation),
        lease: _lease!,
      );
      _requireReview(generation);
      final reviewed = ImportedLinkedCommitCopyRecheckRequest.create(
        history: selected.copyHistory,
        python: selected.python,
        recheckId: _nonce(),
      );
      if (revision != _destinationRevision) return;
      final observed = await reader.recheck(reviewed);
      if (observed.cleanupUncertain) _cleanupUncertain = true;
      _requireReview(generation);
      if (!reader.cleanupConfirmed ||
          observed.status != ImportedLinkedCommitCopyRecheckStatus.matching ||
          observed.requestDigest != reviewed.digest) {
        throw StateError('Original copy could not be confirmed.');
      }
      await store.verify(
        selected.inputs,
        () => _requireReview(generation),
        lease: _lease!,
      );
      _requireReview(generation);
      final request = ImportedLinkedCommitEditRequest.create(
        copyHistory: selected.copyHistory,
        saved: selected.saved,
        currentPlan: selected.saved.plan,
        reviewed: reviewed,
        observation: observed,
        python: selected.python,
        destination: destination,
        attemptId: _attemptId(),
      );
      store.requireInputs(selected.inputs);
      _requireReview(generation);
      if (revision != _destinationRevision) return;
      _selected = selected;
      _history = selected.history;
      _draft = request;
      _stale = false;
    } catch (_) {
      if (!isDisposed) _error = 'Proposed-copy review failed or stopped. Check current approval, the original copy, trusted Python, destination and supported BOM/legal-header preservation; reload after changed inputs.';
    } finally {
      await _settleWorkers();
      _operationPending = false;
      _operation = null;
      _busy = false;
      _releaseIfSafe();
      update();
    }
  }

  Future<void> _settleWorkers() async {
    if (_cancelPending) {
      await _cancelFuture;
    } else if (!host.cleanupConfirmed || !reader.cleanupConfirmed) {
      await _cancelOwned();
    }
    // A receipt can retain ownership even when both hosts report clean.
    if (!isDisposed && cleanupUncertain) {
      _error = _operation == _EditOperation.prepare
          ? 'Copy worker cleanup is unconfirmed. Inspect the reported run or destination and reconcile the worker before reopening. New copies remain blocked.'
          : 'Review worker cleanup is unconfirmed. Reconcile the worker before reopening. New reviews remain blocked.';
    }
  }

  Future<void> prepare(ImportedLinkedCommitEditRequest expected) async {
    if (isDisposed || busy) return;
    if (!canPrepare || !identical(expected, _draft)) {
      _error =
          'Proposed-copy review changed. Review the exact destination again.';
      update();
      return;
    }
    try {
      _lease = store.acquire();
    } catch (_) {
      _error = 'Another source worker owns cleanup. Wait for confirmed cleanup or reconcile it before retrying.';
      update();
      return;
    }
    _operationPending = true;
    final generation = ++_generation;
    final revision = _destinationRevision;
    // After dispatch the worker must finish or recover against its original request.
    void requireCurrentDestination() {
      _requireReview(generation);
      if (revision != _destinationRevision) {
        throw StateError('Edit destination changed.');
      }
    }

    _operation = _EditOperation.prepare;
    _stale = true; // Consume this exact review before any admission await.
    _busy = true;
    _stopped = false;
    _error = null;
    _reported = null;
    update();
    ImportedLinkedCommitEditSelection? pending;
    try {
      requireCurrentDestination();
      pending = await store.begin(
        _selected!,
        expected,
        _clock(),
        requireCurrentDestination,
        lease: _lease!,
      );
      _alive(generation);
      _history = pending.history;
      await store.verify(
        pending.inputs,
        requireCurrentDestination,
        lease: _lease!,
      );
      requireCurrentDestination();
      final result = await host.prepare(expected);
      if (result.cleanupUncertain) _cleanupUncertain = true;
      _alive(generation);
      if (result.requestDigest != expected.digest) {
        throw StateError('Copy receipt changed.');
      }
      _reported = result;
      _success(generation);
      if (!host.cleanupConfirmed) throw StateError('Cleanup uncertain.');
      await store.verify(
        pending.inputs,
        () => _success(generation),
        lease: _lease!,
      );
      final confirmed = await store.complete(
        pending,
        expected,
        result,
        _clock(),
        () => _success(generation),
        lease: _lease!,
      );
      _success(generation);
      _history = confirmed;
      _selected = null;
      _ready = false;
      _stale = true;
      if (result.status == ImportedLinkedCommitEditStatus.refused) _error = 'No ready copy was confirmed. Inspect the reported run or destination and confirm the worker stopped before acknowledging recovery.';
    } catch (_) {
      final late = host.lastObservation;
      if (late?.requestDigest == expected.digest && late!.cleanupUncertain) {
        _cleanupUncertain = true;
      }
      if (!isDisposed) {
        if (late?.requestDigest == expected.digest) _reported ??= late;
        _error = host.cleanupConfirmed
            ? 'Copy or its durable confirmation is uncertain. Inspect the reported run or destination; reload history before any new attempt.'
            : 'Copy worker cleanup is unconfirmed. New copies remain blocked. Inspect the destination and reconcile the worker before reopening.';
        _ready = false;
        _stale = true;
        if (pending != null) {
          try {
            final recovered = await store.recover(
              pending,
              expected,
              _reported,
              _clock(),
              () => _alive(generation),
              lease: _lease!,
            );
            _alive(generation);
            _history = recovered;
          } catch (_) {
            /* Keep the durable pending intent and last loaded history. */
          }
        }
      }
    } finally {
      await _settleWorkers();
      _operationPending = false;
      _operation = null;
      _busy = false;
      _releaseIfSafe();
      update();
    }
  }

  /// Another operation can start before the previous Stop button repaints.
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
    if (reloading) {
      // No native worker started. Keep the lease until the read settles.
      _error =
          'Reload stopped. Reload proposal inputs and history to continue.';
      update();
      return;
    }
    await _cancelOwned(notify: true);
  }

  void _releaseIfSafe() {
    final lease = _lease;
    if (lease == null ||
        _operationPending ||
        _busy ||
        _operation != null ||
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
      _cleanupUncertain = true;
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
      await Future.wait([
        Future<void>.sync(host.cancel),
        Future<void>.sync(reader.cancel),
      ]);
    } catch (_) {
      _cleanupUncertain = true;
      if (!isDisposed) {
        _error =
            'Copy worker cleanup is unconfirmed. New work remains blocked.';
      }
    } finally {
      _cancelPending = false;
      _releaseIfSafe();
      update();
    }
  }

  Future<void> acknowledge(
    ImportedLinkedCommitEditRecord expected, {
    required bool inspectedAndStopped,
  }) async {
    if (!canAcknowledge ||
        !inspectedAndStopped ||
        !identical(expected, _history)) {
      return;
    }
    final generation = ++_generation;
    try {
      _lease = store.acquire();
    } catch (_) {
      return;
    }
    _operationPending = true;
    _busy = true;
    _error = null;
    update();
    try {
      _alive(generation);
      final selected = await store.history(
        root,
        alive: () => _alive(generation),
      );
      if (selected.record.recordJson != expected.recordJson) {
        throw StateError('History changed.');
      }
      final acknowledged = await store.acknowledge(
        selected,
        _clock(),
        () => _alive(generation),
        lease: _lease!,
      );
      _alive(generation);
      _history = acknowledged;
      _selected = null;
      _ready = false;
      _stale = true;
    } catch (_) {
      if (!isDisposed) _error = 'Recovery acknowledgement could not be confirmed. Reload history; nothing is replayed.';
    } finally {
      _operationPending = false;
      _busy = false;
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
      await Future.wait([
        Future<void>.sync(host.dispose),
        Future<void>.sync(reader.dispose),
      ]);
    } catch (_) {
      _cleanupUncertain = true;
    } finally {
      _disposePending = false;
      _releaseIfSafe();
    }
  }
}

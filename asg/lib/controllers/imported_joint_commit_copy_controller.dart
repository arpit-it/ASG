// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';
import 'dart:math';

import '../models/imported_joint_commit_copy_request.dart';
import '../models/imported_joint_commit_copy_record.dart';
import '../models/imported_joint_commit_copy_observation.dart';
import '../models/project_inspection.dart';
import '../models/imported_joint_commit_proposal_record.dart';
import '../services/folder_picker.dart';
import '../services/imported_joint_commit_copy_store.dart';
import '../services/imported_joint_commit_copy_host.dart';
import 'base_controller.dart';
import 'imported_joint_commit_proposal_controller.dart';

class ImportedJointCommitCopyController extends BaseController {
  ImportedJointCommitCopyController({
    required this.root,
    this.parent,
    required this.store,
    required this.host,
    this.inspection,
    this.expectedHistoryDigest,
    FolderPicker? picker,
    DateTime Function()? clock,
    String Function()? attemptId,
  }) : _picker = picker ?? FolderPicker(),
       _clock = clock ?? DateTime.now,
       _attemptId = attemptId ?? _nonce {
    if (inspection != null &&
        (parent == null ||
            store.original == null ||
            !store.original!.ownsComparison(parent!) ||
            parent!.root != root)) {
      throw StateError('Original comparison owner required.');
    }
    parent?.addListener(_parentChanged);
    parent?.retirement.addListener(_parentChanged);
  }
  final ImportedJointCommitProposalController? parent;
  void _parentChanged() {
    if (isDisposed) return;
    try {
      store.original?.requireCurrent();
    } catch (_) {
      _stale = true;
      _stopped = true;
      _ready = false;
      if (_operationPending) unawaited(_cancelOwned(notify: true));
    }
    update();
  }

  final String root;
  final ProjectInspection? inspection;
  final String? expectedHistoryDigest;
  final FolderPicker _picker;
  ImportedJointCommitProposalRecord? get currentProposal => _selected?.saved;
  bool get canPick => canReview && _picker.supported;
  final ImportedJointCommitCopyStore store;
  final ImportedJointCommitCopyHost host;
  final DateTime Function() _clock;
  final String Function() _attemptId;
  ImportedJointCommitCopyRecord? _history;
  ImportedJointCommitCopySelection? _selected;
  ImportedJointCommitCopyRequest? _draft;
  ImportedJointCommitCopyObservation? _reported;
  Object? _lease;
  int _generation = 0, _notificationDepth = 0;
  int _destinationRevision = 0;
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
      _ready = false,
      _stopped = false,
      _stale = false,
      _copying = false;
  bool _operationPending = false,
      _cancelPending = false,
      _disposePending = false,
      _cleanupFailed = false;
  Future<void>? _cancelFuture, _disposeFuture;
  Future<void>? get cleanupFuture => _disposeFuture ?? _cancelFuture;
  String? _error;
  ImportedJointCommitCopyRecord? get history => _history;
  ImportedJointCommitCopyRequest? get draft => _draft;
  ImportedJointCommitCopyObservation? get reported => _reported;
  String? get error => _error;
  bool get busy =>
      _busy || _operationPending || _cancelPending || _disposePending;
  bool get historyOnly => inspection == null;
  bool get cleanupUncertain => _cleanupFailed || !host.cleanupConfirmed;
  bool get workerBlocked => store.readBusy && _lease == null;
  bool get canStop =>
      !isDisposed && _busy && _copying && _lease != null && !_stopped;
  bool get canReview =>
      !isDisposed &&
      !busy &&
      _ready &&
      host.supported &&
      !store.readBusy &&
      (_history?.canBegin ?? false);
  bool get stale {
    if (_stale || isDisposed) return true;
    final draft = _draft;
    if (draft == null) return false;
    try {
      store.requireInputs(_selected!.inputs);
      return isDisposed || _stale || !identical(draft, _draft);
    } catch (_) {
      // Restoring a record cannot renew a review that witnessed a conflict.
      // Leave any replacement alone and keep this build-time check silent.
      if (!isDisposed && identical(draft, _draft)) _stale = true;
      return true;
    }
  }

  bool get canPrepare => canReview && _draft != null && !stale;
  bool get canAcknowledge =>
      !isDisposed &&
      !busy &&
      !cleanupUncertain &&
      !store.readBusy &&
      (_history?.needsRecovery ?? false);
  static String _nonce() {
    final random = Random.secure();
    return List.generate(
      16,
      (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
    ).join();
  }

  Future<void> _verify(Map<String, String?> inputs, void Function() alive) =>
      store.verify(inputs, alive, lease: _lease!);

  void _alive(int generation) {
    if (isDisposed || generation != _generation) {
      throw StateError('Copy view closed.');
    }
    if (_lease != null) store.requireLease(_lease!);
  }

  void _success(int generation) {
    _alive(generation);
    if (_stopped) throw StateError('Copy stopped.');
    if (!historyOnly) store.original!.requireCurrent();
    _alive(generation);
    if (_stopped) throw StateError('Copy stopped.');
  }

  void invalidateDraft() {
    if (isDisposed) return;
    // Queued edits can arrive before the field is disabled. Withdraw the
    // review even after a reversal, without retiring an owned copy or its lease.
    _destinationRevision++;
    _draft = null;
    if (!busy) update();
  }

  Future<void> load() async {
    if (isDisposed || busy || _lease != null) return;
    final generation = ++_generation;
    _busy = true;
    _ready = false;
    _selected = null;
    _history = null;
    _stopped = false;
    _error = null;
    _stale = _draft != null;
    _operationPending = true;
    try {
      _lease = store.acquire();
      update();
      _success(generation);
      final refresh = store.refreshHistory(root);
      if (refresh != null) {
        await refresh;
        _success(generation);
      }
      final history = store.history(root);
      await _verify(history.inputs, () => _success(generation));
      _success(generation);
      _history = history.record;
      if (historyOnly) return;
      final selected = store.read(inspection!);
      if (selected.saved.root != root ||
          inspection!.root != root ||
          (expectedHistoryDigest != null &&
              selected.saved.digest != expectedHistoryDigest)) {
        throw StateError('Selected proposal history changed.');
      }
      await _verify(selected.inputs, () => _success(generation));
      _success(generation);
      _selected = selected;
      _history = selected.history;
      _ready = true;
    } catch (_) {
      if (!isDisposed) _error = 'Saved copy inputs or history could not be loaded. Existing history is retained. Review the joint plan and runtime, then reload or reopen the app.';
    } finally {
      _operationPending = false;
      _releaseIfSafe();
      _busy = false;
      update();
    }
  }

  Future<String?> pickDestination() async {
    final selected = _selected;
    if (!canPick || selected == null) return null;
    final revision = _destinationRevision;
    final generation = ++_generation;
    bool current() {
      if (isDisposed || generation != _generation || _stopped) return false;
      try {
        store.requireInputs(selected.inputs);
        _success(generation);
        return revision == _destinationRevision;
      } catch (_) {
        if (!isDisposed && generation == _generation && !_stopped) {
          _stale = true;
          _error = 'Saved inputs changed. Reload before choosing a folder. Your typed path is retained.';
          if (!_busy) update();
        }
        return false;
      }
    }

    _busy = true;
    _stopped = false;
    _error = null;
    update();
    String? picked;
    try {
      if (!current()) return null;
      picked = await _picker.pick();
      if (!current()) return null;
      if (picked != null) _stale = _draft != null;
    } catch (_) {
      if (!isDisposed && revision == _destinationRevision) {
        _error = 'Destination selection failed. Your typed path is retained.';
      }
    } finally {
      _busy = false;
      update();
    }
    // A completion listener can refresh a saved input without editing the field.
    return picked != null && current() ? picked : null;
  }

  Future<void> review(String destination) async {
    if (!canReview) return;
    final revision = _destinationRevision;
    final generation = ++_generation;
    _busy = true;
    _stopped = false;
    _error = null;
    _stale = _draft != null;
    _operationPending = true;
    try {
      _lease = store.acquire();
      update();
      _success(generation);
      final selected = store.read(inspection!);
      if (selected.saved.root != root ||
          inspection!.root != root ||
          (expectedHistoryDigest != null &&
              selected.saved.digest != expectedHistoryDigest)) {
        throw StateError('Selected proposal history changed.');
      }
      await _verify(selected.inputs, () => _success(generation));
      _success(generation);
      if (revision != _destinationRevision) return;
      final request = ImportedJointCommitCopyRequest.create(
        saved: selected.saved,
        sourceRecord: selected.sourceRecord,
        destination: destination,
        attemptId: _attemptId(),
      );
      store.requireInputs(selected.inputs);
      _success(generation);
      if (revision != _destinationRevision) return;
      _selected = selected;
      _history = selected.history;
      _draft = request;
      _stale = false;
    } catch (_) {
      if (!isDisposed && revision == _destinationRevision) {
        _error = 'Copy review failed. Choose a canonical parent outside all source/storage roots and trusted Python, with a current approved saved joint comparison. Reload if inputs changed.';
      }
    } finally {
      _operationPending = false;
      _releaseIfSafe();
      _busy = false;
      update();
    }
  }

  Future<void> prepare(
    ImportedJointCommitCopyRequest expected, {
    bool Function()? stillCurrent,
  }) async {
    if (isDisposed || busy) return;
    if (!canPrepare || !identical(expected, _draft)) {
      _error = 'Copy review changed. Review the exact destination again.';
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
    final destinationRevision = _destinationRevision;
    final generation = ++_generation;
    _operationPending = true;
    _copying = true;
    _busy = true;
    _stopped = false;
    _error = null;
    _reported = null;
    _stale =
        true; // Consume this exact one-use review before any async dispatch.
    update();
    void requireCurrentPage() {
      _success(generation);
      if (stillCurrent?.call() == false ||
          destinationRevision != _destinationRevision) {
        throw StateError('Copy review is no longer active.');
      }
      _success(generation);
    }

    ImportedJointCommitCopySelection? pending;
    try {
      requireCurrentPage();
      pending = await store.begin(
        _selected!,
        expected,
        _clock(),
        requireCurrentPage,
        lease: _lease!,
      );
      _alive(generation);
      _history = pending.history;
      await _verify(pending.inputs, requireCurrentPage);
      requireCurrentPage();
      // The original proposal can remain current after the pending copy changes.
      store.requireInputs(pending.inputs);
      _success(generation);
      // A synchronous input read can invalidate even a restored destination.
      if (destinationRevision != _destinationRevision) {
        throw StateError('Copy destination changed.');
      }
      final result = await host.prepare(expected);
      _alive(generation);
      if (result.requestDigest != expected.digest) {
        throw StateError('Copy receipt changed.');
      }
      _reported = result;
      _success(generation);
      if (!host.cleanupConfirmed) throw StateError('Cleanup uncertain.');
      await _verify(pending.inputs, () => _success(generation));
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
      if (result.status == ImportedJointCommitCopyStatus.refused) _error = 'No ready copy was confirmed. Inspect the reported run or destination and confirm the worker stopped before acknowledging recovery.';
    } catch (_) {
      if (!isDisposed) {
        final late = host.lastObservation;
        if (late?.requestDigest == expected.digest) _reported ??= late;
        _error = !cleanupUncertain
            ? 'Copy or its durable confirmation is uncertain. Inspect the reported run or destination; reload history before any new attempt.'
            : _cleanupWarning;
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
      if (_cancelPending) {
        await _cancelFuture;
      } else if (!host.cleanupConfirmed) {
        await _cancelOwned();
      }
      _operationPending = false;
      _copying = false;
      _busy = false;
      _releaseIfSafe();
      update();
    }
  }

  Future<void> Function()? get stopAction {
    if (!canStop) return null;
    final generation = _generation;
    return () async {
      if (_generation == generation) await stop();
    };
  }

  Future<void> stop() async {
    if (!canStop) return;
    _stopped = true;
    await _cancelOwned(notify: true);
  }

  void _releaseIfSafe() {
    final lease = _lease;
    if (lease == null ||
        _operationPending ||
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

  static const _cleanupWarning =
      'Copy worker cleanup is unconfirmed. New copies remain blocked. Inspect the destination and reconcile the worker before reopening.';

  Future<void> _settleCancellation() async {
    try {
      await host.cancel();
    } catch (_) {
      _cleanupFailed = true;
      if (!isDisposed) {
        _error = _cleanupWarning;
      }
    } finally {
      _cancelPending = false;
      _releaseIfSafe();
      update();
    }
  }

  Future<void> acknowledge(
    ImportedJointCommitCopyRecord expected, {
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
      final selected = store.history(root);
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
    parent?.removeListener(_parentChanged);
    parent?.retirement.removeListener(_parentChanged);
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
      if (!_cancelPending && host.cleanupConfirmed) _cleanupFailed = false;
    } catch (_) {
      _cleanupFailed = true;
    } finally {
      _disposePending = false;
      _releaseIfSafe();
    }
  }
}

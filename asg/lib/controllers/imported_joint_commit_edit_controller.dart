// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';
import 'dart:math';

import '../models/imported_joint_commit_edit_request.dart';
import '../models/imported_joint_commit_edit_record.dart';
import '../models/imported_joint_commit_edit_observation.dart';
import '../models/imported_joint_commit_copy_recheck_request.dart';
import '../models/imported_joint_commit_copy_recheck_observation.dart';
import '../services/imported_joint_commit_copy_recheck_host.dart';
import '../models/project_inspection.dart';
import '../models/imported_joint_commit_proposal_record.dart';
import '../services/folder_picker.dart';
import '../services/imported_joint_commit_edit_store.dart';
import '../services/imported_joint_commit_edit_host.dart';
import 'base_controller.dart';
import 'imported_joint_commit_copy_controller.dart';
import 'imported_joint_commit_proposal_controller.dart';
import '../services/imported_joint_commit_edit_host_factory.dart';
import '../services/imported_joint_commit_copy_recheck_host_factory.dart';

class ImportedJointCommitEditController extends BaseController {
  ImportedJointCommitEditController({
    required this.root,
    this.parent,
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
       _attemptId = attemptId ?? _nonce {
    if (inspection != null &&
        (parent == null ||
            store.original == null ||
            !store.original!.ownsComparison(parent!) ||
            root != parent!.root ||
            !identical(
              inspection,
              store.original!.plans.selection.inspection,
            ))) {
      throw StateError('Original joint proposal ownership required.');
    }
    parent?.addListener(_parentChanged);
    parent?.retirement.addListener(_parentChanged);
  }
  final ImportedJointCommitProposalController? parent;
  static bool canOpenFromCopy(ImportedJointCommitCopyController copy) {
    final frozen = copy.history,
        capture = copy.store.original,
        owner = copy.parent;
    try {
      if (copy.isDisposed ||
          copy.busy ||
          copy.historyOnly ||
          copy.cleanupUncertain ||
          copy.store.readBusy ||
          owner == null ||
          owner.isDisposed ||
          capture == null ||
          !capture.ownsComparison(owner) ||
          frozen == null ||
          frozen.needsRecovery ||
          frozen.lastPrepared == null ||
          frozen.lastPrepared!.request.saved.encode() !=
              capture.comparison.encode() ||
          copy.store.history(copy.root).record.recordJson !=
              frozen.recordJson) {
        return false;
      }
      capture.requireCurrent();
      return !copy.isDisposed &&
          !copy.busy &&
          !copy.cleanupUncertain &&
          !copy.store.readBusy &&
          !owner.isDisposed &&
          identical(copy.history, frozen) &&
          identical(copy.parent, owner) &&
          identical(copy.store.original, capture);
    } catch (_) {
      return false;
    }
  }

  factory ImportedJointCommitEditController.fromOriginalCopy(
    ImportedJointCommitCopyController copy,
  ) {
    final frozen = copy.history;
    if (!canOpenFromCopy(copy) ||
        frozen == null ||
        !identical(copy.history, frozen)) {
      throw StateError('Original approved joint copy review required.');
    }
    return ImportedJointCommitEditController(
      root: copy.root,
      parent: copy.parent,
      store: ImportedJointCommitEditStore(
        copy.store.records,
        original: copy.store.original,
      ),
      inspection: copy.store.original!.plans.selection.inspection,
      expectedCopyDigest: frozen.digest,
      host: createImportedJointCommitEditHost(),
      reader: createImportedJointCommitCopyRecheckHost(),
    );
  }
  void _parentChanged() {
    if (isDisposed) return;
    try {
      store.original?.requireCurrent();
    } catch (_) {
      _stopped = true;
      _stale = true;
      _ready = false;
      if (_operationPending) unawaited(_cancelOwned(notify: true));
    }
    update();
  }

  final String root;
  final ProjectInspection? inspection;
  final String? expectedCopyDigest;
  final FolderPicker _picker;
  ImportedJointCommitProposalRecord? get currentProposal => _selected?.saved;
  String? get originalCopyPath =>
      _selected?.copyHistory.lastPrepared?.observation?.copyPath;
  ImportedJointCommitEditSelection? get readReview => _selected;
  bool get canPick => canReview && _picker.supported;
  final ImportedJointCommitEditStore store;
  final ImportedJointCommitEditHost host;
  final ImportedJointCommitCopyRecheckHost reader;
  bool _reading = false, _cleanupUncertain = false;
  bool get reviewing => _reading;
  final DateTime Function() _clock;
  final String Function() _attemptId;
  ImportedJointCommitEditRecord? _history;
  ImportedJointCommitEditSelection? _selected;
  ImportedJointCommitEditRequest? _draft;
  ImportedJointCommitEditObservation? _reported;
  Object? _lease;
  int _generation = 0, _notificationDepth = 0;
  int _destinationRevision = 0;
  // Bind the original-read dialog to the same edits tracked during review.
  int get destinationRevision => _destinationRevision;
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
      _disposePending = false;
  Future<void>? _cancelFuture, _disposeFuture;
  Future<void>? get cleanupFuture => _disposeFuture ?? _cancelFuture;
  String? _error;
  ImportedJointCommitEditRecord? get history => _history;
  ImportedJointCommitEditRequest? get draft => _draft;
  ImportedJointCommitEditObservation? get reported => _reported;
  String? get error => _error;
  bool get busy =>
      _busy || _operationPending || _cancelPending || _disposePending;
  bool get historyOnly => inspection == null;
  bool get cleanupUncertain =>
      _cleanupUncertain || !host.cleanupConfirmed || !reader.cleanupConfirmed;
  bool get workerBlocked => store.readBusy && _lease == null;
  bool get canStop =>
      !isDisposed &&
      _busy &&
      (_copying || _reading) &&
      _lease != null &&
      !_stopped;
  bool get canReview =>
      !isDisposed &&
      !busy &&
      _ready &&
      host.supported &&
      reader.supported &&
      !cleanupUncertain &&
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
    // A queued edit can arrive after the field is disabled. Retire its
    // review without interrupting a writer or losing its recovery details.
    _destinationRevision++;
    _stale = _draft != null;
    if (!busy) update();
  }

  Future<void> load() async {
    if (isDisposed || busy || _lease != null || cleanupUncertain) return;
    _operationPending = true;
    final generation = ++_generation;
    _busy = true;
    _ready = false;
    _selected = null;
    _history = null;
    _stopped = false;
    _error = null;
    _stale = _draft != null;
    update();
    try {
      _success(generation);
      _lease = store.acquire();
      final refresh = store.refreshHistory(root);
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
      _history = history.record;
      if (historyOnly) return;
      final selected = await store.read(
        inspection!,
        lease: _lease!,
        alive: () => _success(generation),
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
        () => _success(generation),
        lease: _lease!,
      );
      _success(generation);
      _selected = selected;
      _history = selected.history;
      _ready = true;
    } catch (_) {
      if (!isDisposed) _error = 'Saved proposed-copy inputs or history could not be loaded. Existing history is retained. Review the committed plan and runtime, then reload or reopen the app.';
    } finally {
      await _settleWorkers();
      _operationPending = false;
      _busy = false;
      _releaseIfSafe();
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

  Future<void> review(
    String destination, {
    required bool readAuthorized,
    required ImportedJointCommitEditSelection? expectedReview,
  }) async {
    final revision = _destinationRevision;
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
    _operationPending = true;
    final generation = ++_generation;
    _busy = true;
    _reading = true;
    _stopped = false;
    _error = null;
    _stale = _draft != null;
    update();
    try {
      _success(generation);
      store.requireInputs(expectedReview.inputs);
      final selected = await store.read(
        inspection!,
        lease: _lease!,
        alive: () => _success(generation),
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
        () => _success(generation),
        lease: _lease!,
      );
      _success(generation);
      if (revision != _destinationRevision) return;
      final reviewed = ImportedJointCommitCopyRecheckRequest.create(
        history: selected.copyHistory,
        python: selected.python,
        recheckId: _nonce(),
      );
      final observed = await reader.recheck(reviewed);
      if (observed.cleanupUncertain) _cleanupUncertain = true;
      _success(generation);
      if (!reader.cleanupConfirmed ||
          observed.status != ImportedJointCommitCopyRecheckStatus.matching ||
          observed.requestDigest != reviewed.digest) {
        throw StateError('Original copy could not be confirmed.');
      }
      await store.verify(
        selected.inputs,
        () => _success(generation),
        lease: _lease!,
      );
      _success(generation);
      if (revision != _destinationRevision) return;
      final request = ImportedJointCommitEditRequest.create(
        copyHistory: selected.copyHistory,
        saved: selected.saved,
        currentPlan: selected.saved.proposal.plan,
        reviewed: reviewed,
        observation: observed,
        python: selected.python,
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
      if (!isDisposed) _error = 'Proposed-copy review failed or stopped. Check current approval, the original copy, trusted Python, destination and supported BOM/legal-header preservation; reload after changed inputs.';
    } finally {
      await _settleWorkers();
      _operationPending = false;
      _reading = false;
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
    if (!isDisposed && cleanupUncertain && (_reading || _copying)) {
      _error = _copying
          ? 'Copy worker cleanup is unconfirmed. Inspect the reported run or destination and reconcile the worker before reopening. New copies remain blocked.'
          : 'Review worker cleanup is unconfirmed. Reconcile the worker before reopening. New reviews remain blocked.';
    }
  }

  Future<void> prepare(ImportedJointCommitEditRequest expected) async {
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
      _success(generation);
      if (revision != _destinationRevision) {
        throw StateError('Edit destination changed.');
      }
    }

    _copying = true;
    _stale = true; // Consume this exact review before any admission await.
    _busy = true;
    _stopped = false;
    _error = null;
    _reported = null;
    update();
    ImportedJointCommitEditSelection? pending;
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
      if (result.status == ImportedJointCommitEditStatus.refused) _error = 'No ready copy was confirmed. Inspect the reported run or destination and confirm the worker stopped before acknowledging recovery.';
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
      _copying = false;
      _busy = false;
      _releaseIfSafe();
      update();
    }
  }

  /// A later review or copy can start before the previous Stop button repaints.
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
    await _cancelOwned(notify: true);
  }

  void _releaseIfSafe() {
    final lease = _lease;
    if (lease == null ||
        _operationPending ||
        _busy ||
        _copying ||
        _reading ||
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
    ImportedJointCommitEditRecord expected, {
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

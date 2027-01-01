// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'base_controller.dart';

import 'package:flutter/foundation.dart';

import '../services/imported_joint_commit_copy_store.dart';
import 'imported_linked_source_document_plan_controller.dart';
import '../models/imported_joint_commit_proposal.dart';
import '../models/imported_joint_commit_proposal_record.dart';
import '../services/imported_joint_commit_proposal_store.dart';
import '../services/saved_linked_source_document_plan_store.dart';

final class _OriginalJointCopyCapture implements JointOriginalCopyCapture {
  _OriginalJointCopyCapture(
    this.owner,
    this.selected,
    this.comparison,
    this.proposal,
    this.generation,
  );
  final ImportedJointCommitProposalController owner;
  final JointComparisonSelection selected;
  @override
  final ImportedJointCommitProposalRecord comparison;
  final ImportedJointCommitProposal proposal;
  final int generation;
  @override
  SavedLinkedSourceDocumentPlanStore get plans => owner.store.planStore!;
  @override
  bool ownsComparison(Object value) => identical(owner, value);
  @override
  void requireCurrent() => owner._requireOriginalCopy(this);
}

class ImportedJointCommitProposalController extends BaseController {
  ImportedJointCommitProposalController({
    required ImportedLinkedSourceDocumentPlanController parent,
    required this.store,
  }) : parent = parent,
       root = parent.root {
    if (parent.isDisposed ||
        !identical(parent.store, store.planStore) ||
        !identical(parent, store.owner) ||
        !identical(parent.store.records, store.records)) {
      throw StateError('Original joint plan owner is required.');
    }
    parent.addListener(_parentChanged);
    parent.retirement.addListener(_parentChanged);
  }
  ImportedJointCommitProposalController.history({
    required this.root,
    required this.store,
  }) : parent = null;
  factory ImportedJointCommitProposalController.fromPlan(
    ImportedLinkedSourceDocumentPlanController parent,
  ) {
    final plans = parent.store;
    if (plans is! SavedLinkedSourceDocumentPlanStore) {
      throw StateError('Joint plan store unavailable.');
    }
    return ImportedJointCommitProposalController(
      parent: parent,
      store: ImportedJointCommitProposalStore(
        plans.records,
        planStore: plans,
        owner: parent,
      ),
    );
  }
  final ImportedLinkedSourceDocumentPlanController? parent;
  final ImportedJointCommitProposalStore store;
  final String root;
  bool _retired = false,
      _disposePending = false,
      _busy = false,
      _ready = false,
      _stale = false,
      _stopped = false,
      _consumed = false;
  int _depth = 0, _generation = 0;
  int _draftRevision = 0;
  Object? _lease;
  JointComparisonSelection? _selected;
  ImportedJointCommitProposal? _proposal;
  ImportedJointCommitProposalRecord? _saved;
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
      if (_depth == 0 && _disposePending) {
        _disposePending = false;
        super.dispose();
      }
    }
  }

  final _retirement = ValueNotifier<bool>(false);

  /// Final lifecycle signal only; never restores or grants copy consent.
  ValueListenable<bool> get retirement => _retirement;
  bool get canReviewOriginalCopy =>
      canPreview &&
      !_stopped &&
      !stale &&
      _saved != null &&
      _proposal != null &&
      _saved!.proposal.matches(_proposal!);
  JointOriginalCopyCapture? captureOriginalCopy() {
    if (!canReviewOriginalCopy) return null;
    final capture = _OriginalJointCopyCapture(
      this,
      _selected!,
      _saved!,
      _proposal!,
      _generation,
    );
    try {
      capture.requireCurrent();
      return capture;
    } catch (_) {
      return null;
    }
  }

  void _requireOriginalCopy(_OriginalJointCopyCapture capture) {
    // Deliberately no global idle check: the copy worker owns the source lease.
    if (isDisposed ||
        historyOnly ||
        busy ||
        !_ready ||
        _stopped ||
        _stale ||
        !_parentReady ||
        !identical(capture.owner, this) ||
        capture.generation != _generation ||
        !identical(capture.selected, _selected) ||
        !identical(capture.comparison, _saved) ||
        !identical(capture.proposal, _proposal) ||
        !_saved!.proposal.matches(_proposal!)) {
      throw StateError('Original saved joint comparison changed.');
    }
    store.requireSelection(capture.selected);
    if (store.history(root).raw != capture.comparison.encode()) {
      throw StateError('Saved joint comparison replaced.');
    }
    _alive(capture.generation);
    if (!identical(_saved, capture.comparison) || _stale || !_ready) {
      throw StateError('Original review changed.');
    }
  }

  bool get historyOnly => parent == null;
  bool get busy => _busy;
  bool get _parentReady =>
      parent != null && !parent!.isDisposed && parent!.canReviewJointComparison;
  bool get canPreview =>
      !isDisposed &&
      !historyOnly &&
      !busy &&
      _ready &&
      _parentReady &&
      !store.readBusy &&
      _inputsCurrent;
  bool get _inputsCurrent {
    try {
      if (_selected == null) return false;
      store.requireSelection(_selected!);
      return true;
    } catch (_) {
      return false;
    }
  }

  bool get stale =>
      _stale ||
      (_selected != null && !_inputsCurrent) ||
      (!historyOnly && !_parentReady);
  bool get canSave =>
      canPreview &&
      !_consumed &&
      !stale &&
      _proposal != null &&
      !(_saved?.proposal.matches(_proposal!) ?? false);
  bool get canStop => !isDisposed && _busy && !_stopped;
  ImportedJointCommitProposal? get proposal => _proposal;
  ImportedJointCommitProposalRecord? get saved => _saved;
  JointComparisonSelection? get selection => _selected;
  String? get error => _error;
  void _parentChanged() {
    if (isDisposed) return;
    if (!_parentReady) {
      _ready = false;
      _stale = true;
      _generation++;
    }
    update();
  }

  void invalidateDraft() {
    if (isDisposed) return;
    // Edits retire the preview without interrupting a confirmed history write.
    _draftRevision++;
    if (_proposal != null) _stale = true;
    if (!busy) update();
  }

  /// A later operation can start before the previous Stop button repaints.
  VoidCallback? get stopAction {
    if (!canStop) return null;
    final generation = _generation;
    return () {
      if (generation == _generation) stop();
    };
  }

  void stop() {
    if (!canStop) return;
    _generation++;
    _stopped = true;
    _ready = false;
    _stale = true;
    update();
  }

  void _alive(int generation) {
    if (isDisposed ||
        _stopped ||
        generation != _generation ||
        (!historyOnly && !_parentReady)) {
      throw StateError('Joint comparison review changed or stopped.');
    }
    if (_lease != null) store.requireLease(_lease!);
  }

  Future<void> load() async {
    if (isDisposed || busy) return;
    final generation = ++_generation;
    _busy = true;
    _ready = false;
    _selected = null;
    var historyVerified = false;
    _stopped = false;
    _error = null;
    _stale = _proposal != null;
    update();
    try {
      _alive(generation);
      _lease = store.acquire();
      final refresh = store.refreshHistory(root);
      if (refresh != null) {
        await refresh;
        _alive(generation);
      }
      final prior = store.history(root);
      await store.verifyHistory(
        prior,
        () => _alive(generation),
        lease: _lease!,
      );
      _alive(generation);
      _saved = prior.record;
      historyVerified = true;
      if (!historyOnly) {
        final selected = store.read();
        if (selected.inputs[ImportedJointCommitProposalStore.key(root)] !=
            prior.raw) {
          throw StateError('History changed.');
        }
        await store.verify(selected, () => _alive(generation), lease: _lease!);
        _alive(generation);
        _selected = selected;
        _ready = true;
      }
    } catch (_) {
      // Stop preserves the last confirmed result. A failed history read
      // must not present a superseded proposal as the current record.
      if (!isDisposed && !_stopped && !historyVerified) _saved = null;
      if (!isDisposed) _error = 'Joint comparison could not be loaded. Previous history is retained; review the original approved joint plan and reload.';
    } finally {
      _release();
      _busy = false;
      update();
    }
  }

  Future<void> preview(String path, String replacement) async {
    final revision = _draftRevision;
    if (!canPreview) return;
    final generation = ++_generation;
    _busy = true;
    _stopped = false;
    _error = null;
    _stale = _proposal != null;
    update();
    try {
      _alive(generation);
      _lease = store.acquire();
      await store.verify(_selected!, () => _alive(generation), lease: _lease!);
      _alive(generation);
      if (revision != _draftRevision) return;
      final value = ImportedJointCommitProposal.create(
        context: _selected!.context,
        planRaw: _selected!.planRaw,
        path: path,
        replacement: replacement,
      );
      store.requireSelection(_selected!);
      _alive(generation);
      if (revision != _draftRevision) return;
      _proposal = value;
      _stale = false;
      _consumed = false;
    } catch (_) {
      if (!isDisposed) _error = 'Joint comparison cannot be previewed. Use one captured source path, changed text within16KiB/500lines and the exact current approved joint plan.';
    } finally {
      _release();
      _busy = false;
      update();
    }
  }

  Future<void> save(ImportedJointCommitProposal expected) async {
    if (!canSave || !identical(expected, _proposal)) return;
    final generation = ++_generation;
    _busy = true;
    _stopped = false;
    _consumed = true;
    _error = null;
    update();
    try {
      _alive(generation);
      _lease = store.acquire();
      final record = ImportedJointCommitProposalRecord.create(
        proposal: expected,
        recordedAt: DateTime.now().toUtc(),
      );
      await store.save(
        record,
        _selected!,
        () => _alive(generation),
        lease: _lease!,
      );
      _alive(generation);
      final selected = store.read();
      store.requireSelection(selected);
      if (selected.inputs[ImportedJointCommitProposalStore.key(root)] !=
          record.encode()) {
        throw StateError('Saved comparison changed.');
      }
      _selected = selected;
      // An acknowledged save is history even if a queued edit retired its draft.
      _saved = record;
    } catch (_) {
      if (!isDisposed) {
        _error = 'Joint comparison save could not be confirmed. Draft and previous displayed history remain; reload before fresh save review.';
        _stale = true;
        _ready = false;
      }
    } finally {
      _release();
      _busy = false;
      update();
    }
  }

  void _release() {
    final lease = _lease;
    if (lease != null) {
      store.release(lease);
      _lease = null;
    }
  }

  @override
  void dispose() {
    if (isDisposed) return;
    _retired = true;
    var delivered = false;
    try {
      try {
        _retirement.value = true;
        delivered = true;
      } finally {
        if (delivered) _retirement.dispose();
      }
    } finally {
      _generation++;
      parent?.removeListener(_parentChanged);
      parent?.retirement.removeListener(_parentChanged);
      if (_depth == 0) {
        super.dispose();
      } else {
        _disposePending = true;
      }
    }
  }
}

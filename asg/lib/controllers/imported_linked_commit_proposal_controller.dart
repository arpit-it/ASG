// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import '../models/imported_plan.dart';
import '../models/imported_linked_commit_context.dart';
import '../models/imported_linked_commit_proposal.dart';
import '../models/imported_linked_commit_proposal_record.dart';
import '../models/project_inspection.dart';
import '../services/imported_linked_commit_proposal_store.dart';
import '../services/record_storage.dart' show LinkedOriginalReview;
import 'base_controller.dart';

class ImportedLinkedCommitProposalController extends BaseController {
  ImportedLinkedCommitProposalController({
    required ProjectInspection inspection,
    required ImportedLinkedCommitContext this.context,
    required this.store,
  }) : inspection = inspection,
       root = inspection.root;
  ImportedLinkedCommitProposalController.history({
    required this.root,
    required this.store,
  }) : inspection = null,
       context = null;
  final String root;
  final ProjectInspection? inspection;
  final ImportedLinkedCommitContext? context;
  bool get historyOnly => context == null;
  final ImportedLinkedCommitProposalStore store;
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

  bool _busy = false, _ready = false, _stale = false;
  bool _stopped = false, _consumed = false;
  Object? _lease;
  // Retire queued controls even if a failed or empty load retained the
  // same history. Typing alone must not retire the first Preview tap.
  int get operationRevision => _generation;
  bool get canStop => !isDisposed && _busy && !_stopped;

  /// A later load, preview or save can start before Stop repaints.
  void Function()? get stopAction {
    if (!canStop) return null;
    final generation = _generation;
    return () {
      if (generation == _generation) stop();
    };
  }

  void stop() {
    if (!canStop) return;
    _stopped = true;
    _generation++;
    _ready = false;
    _stale = true;
    update();
  }

  LinkedOriginalReview? _original;
  String? _error;
  ImportedPlan? _plan;
  ImportedLinkedCommitProposal? _proposal;
  Map<String, String?>? _inputs;
  ImportedLinkedCommitProposalRecord? _saved;
  String? _savedRaw, _historyError;
  ImportedLinkedCommitProposalRecord? get saved => _saved;
  String? get historyError => _historyError;

  // Historical comparisons are independent of the current Plan. A failed
  // refresh can keep the last record visible without making it actionable.
  bool get canReviewSavedCopy {
    if (isDisposed ||
        _busy ||
        _historyError != null ||
        _saved == null ||
        _savedRaw == null) {
      return false;
    }
    try {
      store.requireInputs({
        ImportedLinkedCommitProposalStore.key(root): _savedRaw,
      });
      return true;
    } catch (_) {
      return false;
    }
  }

  bool get canSave =>
      canPreview &&
      !_consumed &&
      store.writable &&
      _proposal != null &&
      !stale &&
      !(_saved?.proposal.matches(_proposal!) ?? false);

  bool get busy => _busy;
  bool get canPreview =>
      !isDisposed &&
      !historyOnly &&
      _ready &&
      !_busy &&
      !store.readBusy &&
      _inputsCurrent;
  bool get _inputsCurrent {
    try {
      if (_inputs == null || inspection == null || context == null) {
        return false;
      }
      _original?.requireCurrent();
      store.requireInputs(_inputs!);
      final current = store.read(inspection!, context!);
      return _plan != null &&
          current.plan.context == _plan!.context &&
          current.plan.recordedAt == _plan!.recordedAt &&
          current.plan.text == _plan!.text &&
          current.plan.approved == _plan!.approved;
    } catch (_) {
      return false;
    }
  }

  String? get error => _error;
  ImportedPlan? get plan => _plan;
  ImportedLinkedCommitProposal? get proposal => _proposal;
  bool get stale => _stale || (_inputs != null && !_inputsCurrent);

  void _alive(int generation) {
    if (isDisposed || _stopped || generation != _generation) {
      throw StateError('Linked comparison review is no longer active.');
    }
    if (_lease != null) store.requireLease(_lease!);
    _original?.requireCurrent();
  }

  void invalidateDraft() {
    if (isDisposed || _busy) return;
    _stale = _proposal != null;
    if (_ready) _error = null;
    update();
  }

  Future<void> load() async {
    if (isDisposed || _busy) return;
    final generation = ++_generation;
    _stopped = false;
    _busy = true;
    _ready = false;
    _original = null;
    _error = null;
    _stale = _proposal != null;
    update();
    try {
      try {
        _alive(generation);
        _lease = store.acquire();
        final refresh = store.refreshHistory(root);
        if (refresh != null) {
          await refresh;
          _alive(generation);
        }
        final history = store.history(root);
        await store.verify(
          history.inputs,
          () => _alive(generation),
          lease: _lease!,
        );
        _alive(generation);
        _saved = history.record;
        _savedRaw = history.inputs[ImportedLinkedCommitProposalStore.key(root)];
        _historyError = null;
      } catch (_) {
        if (!isDisposed) _historyError = 'Saved comparison could not be reopened. Previously loaded comparison is retained; existing records have not been replaced.';
        rethrow;
      }
      if (historyOnly) return;
      final planRefresh = store.refreshPlan(root);
      if (planRefresh != null) {
        await planRefresh;
        _alive(generation);
      }
      _original = LinkedOriginalReview.capture(store.records, root);
      final selection = store.read(inspection!, context!);
      if (selection.inputs[ImportedLinkedCommitProposalStore.key(root)] !=
          _savedRaw) {
        throw StateError('Saved comparison changed. Reload.');
      }
      await store.verify(
        selection.inputs,
        () => _alive(generation),
        lease: _lease!,
      );
      _alive(generation);
      _plan = selection.plan;
      _inputs = selection.inputs;
      _ready = true;
    } catch (_) {
      if (!isDisposed) {
        _error = historyOnly
            ? 'Saved comparison could not be reopened. Retry reload; existing records have not been replaced.'
            : 'Current reviewed committed-source plan could not be loaded. Review source, requirements and plan, then reload.';
      }
    } finally {
      if (_lease != null) {
        store.release(_lease!);
        _lease = null;
      }
      _busy = false;
      update();
    }
  }

  Future<void> preview(String path, String replacement) async {
    if (!canPreview) return;
    final generation = ++_generation;
    _stopped = false;
    _busy = true;
    _error = null;
    _stale = _proposal != null;
    update();
    try {
      _alive(generation);
      _lease = store.acquire();
      store.read(inspection!, context!);
      await store.verify(_inputs!, () => _alive(generation), lease: _lease!);
      _alive(generation);
      final value = ImportedLinkedCommitProposal.create(
        context: context!,
        plan: _plan!,
        path: path,
        replacement: replacement,
      );
      store.requireInputs(_inputs!);
      _alive(generation);
      _proposal = value;
      _stale = false;
      _consumed = false;
    } catch (e) {
      if (!isDisposed) {
        if (e is! FormatException) _ready = false;
        _error = 'Proposal could not be prepared. Keep a current reviewed committed-source plan and a changed selected file within 16 KiB and 500 lines. Reload if planning inputs changed.';
      }
    } finally {
      if (_lease != null) {
        store.release(_lease!);
        _lease = null;
      }
      _busy = false;
      update();
    }
  }

  Future<void> save(ImportedLinkedCommitProposal expected) async {
    if (isDisposed || _busy) return;
    if (!canSave || !identical(expected, _proposal)) {
      _error = 'Comparison changed. Preview the current draft before saving.';
      update();
      return;
    }
    final generation = ++_generation;
    _consumed = true;
    _stopped = false;
    _busy = true;
    _error = null;
    update();
    try {
      _alive(generation);
      _lease = store.acquire();
      final record = ImportedLinkedCommitProposalRecord.create(
        context: context!,
        plan: _plan!,
        proposal: expected,
        recordedAt: DateTime.now().toUtc(),
      );
      await store.save(
        record,
        inspection!,
        _inputs!,
        () => _alive(generation),
        lease: _lease!,
      );
      _alive(generation);
      final updated = Map<String, String?>.unmodifiable({
        ..._inputs!,
        ImportedLinkedCommitProposalStore.key(root): record.encode(),
      });
      store.requireInputs(updated);
      _inputs = updated;
      _saved = record;
      _savedRaw = record.encode();
      _historyError = null;
    } catch (_) {
      if (!isDisposed) {
        _error = 'Linked comparison could not be saved or confirmed. Draft and previous history are retained. Preview again before a fresh save review; reload if saved inputs changed.';
        try {
          store.requireInputs(_inputs!);
        } catch (_) {
          _ready = false;
          _stale = true;
        }
      }
    } finally {
      if (_lease != null) {
        store.release(_lease!);
        _lease = null;
      }
      _busy = false;
      update();
    }
  }

  @override
  void dispose() {
    if (isDisposed) return;
    _retired = true;
    _generation++;
    _stopped = true;
    // Retire now; only notifier teardown waits for listener unwind.
    if (_notificationDepth == 0) {
      super.dispose();
    } else {
      _notifierDisposePending = true;
    }
  }
}

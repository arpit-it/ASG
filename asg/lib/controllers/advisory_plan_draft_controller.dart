// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import '../models/advisory_plan_draft_selection.dart';
import '../models/imported_advisory_record.dart';
import '../models/imported_plan.dart';
import '../models/project_inspection.dart';
import '../models/saved_diagnostics_advisory_context.dart';
import '../services/advisory_plan_draft_store.dart';
import 'base_controller.dart';
import 'imported_advisory_controller.dart';

class AdvisoryPlanDraftController extends BaseController {
  AdvisoryPlanDraftController({
    required this.inspection,
    required this.answer,
    required this.store,
    SavedDiagnosticsAdvisoryContext? diagnostic,
  }) : _diagnostic = diagnostic?.digest == answer.contextDigest
           ? diagnostic
           : null;

  factory AdvisoryPlanDraftController.fromAdvisory(
    ImportedAdvisoryController owner,
  ) {
    final answer = owner.saved;
    if (!owner.canReviewDraft || answer == null) {
      throw StateError('A matching saved advisory answer is required.');
    }
    final context = owner.context;
    return AdvisoryPlanDraftController(
      diagnostic: context is SavedDiagnosticsAdvisoryContext ? context : null,
      inspection: owner.inspection,
      answer: answer,
      store: AdvisoryPlanDraftStore(owner.store.records),
    );
  }

  final ProjectInspection inspection;
  final ImportedAdvisoryRecord answer;
  final AdvisoryPlanDraftStore store;
  final SavedDiagnosticsAdvisoryContext? _diagnostic;
  SavedDiagnosticsAdvisoryContext? get diagnostic =>
      _diagnostic ?? selection?.diagnostic;
  AdvisoryPlanDraftSelection? selection;
  ImportedPlan? saved;
  String? error;
  bool busy = false;
  int _epoch = 0, _depth = 0;
  bool _retired = false, _notifierDisposed = false;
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
      _disposeNotifier();
    }
  }

  void _disposeNotifier() {
    if (_retired && _depth == 0 && !_notifierDisposed) {
      _notifierDisposed = true;
      super.dispose();
    }
  }

  void _alive(int epoch) {
    if (isDisposed || epoch != _epoch) {
      throw StateError('Draft review withdrawn.');
    }
  }

  Future<void> prepare() async {
    if (isDisposed || busy || saved != null) return;
    final epoch = ++_epoch;
    busy = true;
    error = null;
    selection = null;
    update();
    try {
      _alive(epoch);
      final value = await store.prepare(
        inspection,
        answer,
        () => _alive(epoch),
      );
      _alive(epoch);
      selection = value;
    } catch (_) {
      if (!isDisposed) error = 'Draft review is unavailable. Reload the saved answer and current original source. Existing plans remain unchanged.';
    } finally {
      busy = false;
      update();
    }
  }

  // Retrying a failed write reuses the selection, but starts a new operation.
  void Function()? get withdrawAction {
    if (isDisposed || !busy) return null;
    final epoch = _epoch;
    return () {
      if (busy && epoch == _epoch) withdraw();
    };
  }

  void withdraw() {
    if (isDisposed) return;
    _epoch++;
    if (!busy) selection = null;
    error = 'Draft confirmation withdrawn. A committed draft is not undone; reopen planning to inspect it.';
    update();
  }

  Future<void> save({required bool consent}) async {
    final selected = selection;
    if (isDisposed || busy || saved != null || selected == null) return;
    if (!consent) {
      selection = null;
      _epoch++;
      update();
      return;
    }
    final epoch = ++_epoch;
    busy = true;
    error = null;
    update();
    try {
      _alive(epoch);
      final value = await store.save(selected, () => _alive(epoch));
      _alive(epoch);
      saved = value;
      selection = null;
    } catch (_) {
      if (!isDisposed) error = 'Draft save could not be confirmed. Existing plan may already have changed. The reviewed draft is retained; inspect planning before explicitly retrying.';
    } finally {
      busy = false;
      update();
    }
  }

  @override
  // ignore: must_call_super
  void dispose() {
    if (isDisposed) return;
    _retired = true;
    _epoch++;
    _disposeNotifier();
  }
}

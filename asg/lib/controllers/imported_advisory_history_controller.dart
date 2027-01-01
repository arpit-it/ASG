// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import '../models/imported_advisory_record.dart';
import '../services/imported_advisory_store.dart';
import 'base_controller.dart';
import 'advisory_plan_draft_controller.dart';
import '../models/project_inspection.dart';
import '../services/advisory_plan_draft_store.dart';

/// Reads historical answers without capturing source or creating a model client.
class ImportedAdvisoryHistoryController extends BaseController {
  ImportedAdvisoryHistoryController({
    required this.root,
    required this.store,
    this.inspection,
  });

  bool _retired = false, _notifierDisposed = false;
  int _notificationDepth = 0;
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
      _disposeNotifier();
    }
  }

  void _disposeNotifier() {
    if (!_retired || _notificationDepth != 0 || _notifierDisposed) return;
    _notifierDisposed = true;
    super.dispose();
  }

  @override
  // ignore: must_call_super
  void dispose() {
    if (isDisposed) return;
    _retired = true;
    _disposeNotifier();
  }

  final ProjectInspection? inspection;
  bool get canReviewDraft =>
      !isDisposed &&
      !loading &&
      _error == null &&
      _saved != null &&
      inspection?.root == root;
  AdvisoryPlanDraftController? createPlanDraftReview() {
    if (!canReviewDraft) return null;
    return AdvisoryPlanDraftController(
      inspection: inspection!,
      answer: _saved!,
      store: AdvisoryPlanDraftStore(store.records, restoreDiagnostic: true),
    );
  }

  final String root;
  final ImportedAdvisoryStore store;
  ImportedAdvisoryRecord? _saved;
  String? _error;
  ImportedAdvisoryRecord? get saved => _saved;
  String? get error => _error;

  bool _loading = false;
  bool get loading => _loading;

  Future<void> load() async {
    if (isDisposed || loading) return;
    _loading = true;
    try {
      final pending = store.refresh(root);
      if (pending != null) {
        update();
        await pending;
        if (isDisposed) return;
      }
      _saved = store.load(root);
      _error = null;
    } catch (_) {
      if (isDisposed) return;
      _error = 'Saved advisory answer could not be loaded. Previous data has not been overwritten.';
    }
    _loading = false;
    update();
  }
}

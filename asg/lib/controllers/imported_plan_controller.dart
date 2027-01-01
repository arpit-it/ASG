// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import '../models/imported_plan.dart';
import '../models/imported_commit_context.dart';
import '../models/imported_linked_commit_context.dart';
import '../models/imported_document_context.dart';
import '../models/imported_source_context.dart';
import '../models/imported_repository_context.dart';
import '../models/project_inspection.dart';
import '../services/imported_plan_store.dart';
import '../services/imported_linked_commit_source_store.dart';
import 'base_controller.dart';

class ImportedPlanController extends BaseController {
  ImportedPlanController(
    this.root,
    this.store, {
    Future<ProjectInspection> Function(String)? inspect,
    ProjectInspection? inspection,
  }) : _inspect =
           inspect ??
           ((requested) async {
             // Planning uses the workspace's explicitly confirmed snapshot. It never
             // refreshes filesystem metadata or grants a helper execution implicitly.
             if (inspection == null || inspection.root != requested) {
               throw StateError(
                 'Reinspect the folder before opening its planning workspace.',
               );
             }
             return inspection;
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

  // The superclass notifier is disposed once after its own notification unwinds.
  @override
  // ignore: must_call_super
  void dispose() {
    if (isDisposed) return;
    _retired = true;
    _disposeNotifier();
  }

  final String root;
  final ImportedPlanStore store;
  ImportedCommitContext? get capturedCommit => store.capturedCommit;
  ImportedLinkedCommitContext? get capturedLinkedCommit =>
      store.capturedLinkedCommit;
  ImportedDocumentContext? get capturedDocuments => store.capturedDocuments;
  ImportedSourceContext? get capturedSource => store.capturedSource;
  ImportedRepositoryContext? get capturedContext => store.capturedContext;
  final Future<ProjectInspection> Function(String) _inspect;
  ImportedPlan? plan;
  String? error;
  String? _context;
  ProjectInspection? _inspection;
  bool busy = false;
  bool get current {
    try {
      return !isDisposed &&
          _inspection != null &&
          _context != null &&
          plan != null &&
          plan!.context == store.context(_inspection!) &&
          store.matchesSaved(root, plan!);
    } catch (_) {
      return false;
    }
  }

  bool get approved => current && plan!.approved;
  bool get canReviewCommittedProposal =>
      capturedCommit != null && approved && !busy;
  bool get canReviewLinkedProposal =>
      capturedLinkedCommit != null &&
      approved &&
      !busy &&
      !ImportedLinkedCommitSourceStore(store.records).readBusy;
  Future<void> load() async {
    if (isDisposed || busy) return;
    busy = true;
    error = null;
    _context = null;
    update();
    try {
      if (isDisposed) return;
      final inspection = await _inspect(root);
      if (isDisposed) return;
      if (inspection.root != root) {
        throw StateError('Folder identity changed. Reopen the workspace.');
      }
      final pending = store.refreshForReview(root);
      if (pending != null) {
        await pending;
        if (isDisposed) return;
      }
      final context = store.context(inspection);
      final saved = store.load(root);
      if (!isDisposed) {
        _context = context;
        _inspection = inspection;
        plan = saved;
      }
    } catch (_) {
      if (!isDisposed) {
        error = 'Could not load the imported plan. Check the folder and saved planning data, then reload.';
      }
    } finally {
      if (!isDisposed) {
        busy = false;
        update();
      }
    }
  }

  /// A button rendered before a peer change must not silently accept a tap.
  void reportStaleDecision() {
    if (isDisposed || busy || current) return;
    error = 'The review decision could not be saved. Reload the plan and review the latest saved text.';
    update();
  }

  Future<void> saveDraft(String text) => _save(text.trim(), false);

  // Approval and withdrawal must preserve even a final newline in saved advice.
  Future<void> decide(bool approved) => _save(plan?.text ?? '', approved);

  Future<void> _save(String text, bool approved) async {
    if (isDisposed || busy) return;
    busy = true;
    error = null;
    update();
    try {
      if (isDisposed) return;
      final inspection = await _inspect(root);
      if (isDisposed) return;
      if (inspection.root != root) {
        throw StateError('Folder identity changed. Reopen the workspace.');
      }
      final context = store.context(inspection);
      _context = context;
      _inspection = inspection;
      final saved = await store.save(
        inspection,
        plan,
        text,
        approved: approved,
        authorize: () {
          if (isDisposed) {
            throw StateError('Planning owner is no longer active.');
          }
        },
      );
      if (!isDisposed) plan = saved;
    } catch (_) {
      if (!isDisposed) {
        _context = null;
        error = 'Imported plan could not be saved. Check the folder and saved planning data, then retry. Save a current draft before approving.';
      }
    } finally {
      if (!isDisposed) {
        busy = false;
        update();
      }
    }
  }
}

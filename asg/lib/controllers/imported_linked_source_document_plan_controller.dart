// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'package:flutter/foundation.dart';

import 'imported_plan_controller.dart';
import 'imported_linked_commit_source_controller.dart';
import 'project_instruction_controller.dart';
import '../models/project_inspection.dart';
import '../services/saved_linked_source_document_plan_store.dart';
import '../services/imported_joint_commit_proposal_store.dart';

/// Owns only listeners on the original source/document review owners.
class ImportedLinkedSourceDocumentPlanController extends ImportedPlanController
    implements JointSourceDocumentPlanOwner, JointComparisonPlanOwner {
  ImportedLinkedSourceDocumentPlanController({
    required this.source,
    required this.documents,
    required ProjectInspection inspection,
    required SavedLinkedSourceDocumentPlanStore store,
  }) : _request = source.resultRequest,
       _observation = source.observation,
       super(inspection.root, store, inspection: inspection) {
    if (source.isDisposed ||
        documents.isDisposed ||
        source.root != root ||
        documents.root != root ||
        !identical(source.store.records, store.records) ||
        !documents.ownsRecords(store.records) ||
        !identical(inspection, store.selection.inspection) ||
        !store.selection.documents.ownsDocumentReview(documents)) {
      throw StateError('Matching original joint owners are required.');
    }
    final captured = source.captureAdvisoryStore(inspection);
    if (captured == null ||
        captured.context.recordJson !=
            store.selection.context.source.recordJson ||
        captured.historyRaw != store.selection.source.historyRaw ||
        captured.publicTarget?.recordJson !=
            store.selection.source.publicTarget?.recordJson) {
      throw StateError('Original source selection does not match joint plan.');
    }
    store.selection.documents.requireCurrent(inspection, store.records);
    store.bindOwner(this);
    requireJointPlanOwnership();
    source.addListener(_changed);
    documents.addListener(_changed);
    source.retirement.addListener(_changed);
    documents.retirement.addListener(_changed);
  }
  final ImportedLinkedCommitSourceController source;
  final ProjectInstructionController documents;
  final Object? _request, _observation;
  final _retirement = ValueNotifier<bool>(false);
  ValueListenable<bool> get retirement => _retirement;
  bool get canReviewJointComparison {
    final frozen = plan;
    if (isDisposed || busy || frozen == null || !frozen.approved) return false;
    if (!current || !identical(plan, frozen)) return false;
    try {
      requireJointPlanOwnership();
      return !isDisposed &&
          !busy &&
          identical(plan, frozen) &&
          !source.isDisposed &&
          !documents.isDisposed &&
          !documents.confirming &&
          documents.error == null;
    } catch (_) {
      return false;
    }
  }

  @override
  void requireJointComparisonOwnership() {
    if (!canReviewJointComparison) {
      throw StateError('Original joint plan approval was withdrawn.');
    }
  }

  void _changed() {
    if (!isDisposed) update();
  }

  @override
  void requireJointPlanOwnership() {
    if (isDisposed ||
        source.isDisposed ||
        documents.isDisposed ||
        !source.canCreateAdvisory ||
        !identical(source.resultRequest, _request) ||
        !identical(source.observation, _observation) ||
        !documents.canPreparePlan ||
        documents.confirming ||
        documents.error != null) {
      throw StateError('Original joint review was withdrawn.');
    }
  }

  @override
  void dispose() {
    if (isDisposed) return;
    source.removeListener(_changed);
    documents.removeListener(_changed);
    source.retirement.removeListener(_changed);
    documents.retirement.removeListener(_changed);
    super.dispose();
    var delivered = false;
    try {
      _retirement.value = true;
      delivered = true;
    } finally {
      if (delivered) _retirement.dispose();
    }
  }
}

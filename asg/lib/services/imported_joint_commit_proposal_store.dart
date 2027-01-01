// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:convert';

import '../models/imported_plan.dart';
import '../models/imported_joint_commit_proposal_record.dart';
import '../models/saved_linked_source_document_context.dart';
import 'saved_linked_source_document_plan_store.dart';
import 'imported_plan_store.dart';
import 'imported_linked_commit_source_store.dart';
import 'inspected_folder_store.dart';
import 'requirements_store.dart';
import 'public_git_ref_selection_store.dart';
import 'record_storage.dart';

/// The original live joint-plan owner; restored data cannot implement this grant.
abstract interface class JointComparisonPlanOwner {
  void requireJointComparisonOwnership();
}

final class JointComparisonHistory {
  JointComparisonHistory._(this._owner, this.root, this.record, this.raw);
  final ImportedJointCommitProposalStore _owner;
  final String root;
  final ImportedJointCommitProposalRecord? record;
  final String? raw;
}

final class JointComparisonSelection {
  JointComparisonSelection._(
    this._owner,
    this.context,
    this.plan,
    this.planRaw,
    Map<String, String?> inputs,
  ) : inputs = Map.unmodifiable(inputs);
  final ImportedJointCommitProposalStore _owner;
  final SavedLinkedSourceDocumentContext context;
  final ImportedPlan plan;
  final String planRaw;
  final Map<String, String?> inputs;
}

/// Fixed app-record scopes only; never source files, a model or native commands.
class ImportedJointCommitProposalStore {
  ImportedJointCommitProposalStore(this.records, {this.planStore, this.owner}) {
    if (planStore != null && !identical(records, planStore!.records)) {
      throw StateError('Joint comparison namespace mismatch.');
    }
  }
  final RecordStorage records;
  final SavedLinkedSourceDocumentPlanStore? planStore;
  final JointComparisonPlanOwner? owner;
  static const prefix = 'studio.importedJointCommitProposal.v1.';
  static String key(String root) =>
      '$prefix${InspectedFolderStore.workspaceId(root)}';
  ImportedLinkedCommitSourceStore get _source =>
      ImportedLinkedCommitSourceStore(records);
  bool get writable => records is ConditionalRecordStorage;
  bool get readBusy => _source.readBusy;
  Object acquire() => _source.acquire();
  void release(Object token) => _source.release(token);
  void requireLease(Object token) => _source.requireLease(token);

  Future<void>? refreshHistory(String root) {
    final storage = records;
    return storage is JointProposalHistoryStorage
        ? storage.refreshJointProposal(root)
        : null;
  }

  JointComparisonHistory history(String root) {
    final raw = records.getString(key(root));
    final record = raw == null
        ? null
        : ImportedJointCommitProposalRecord.decode(raw);
    if (record != null && record.root != root) {
      throw StateError('Joint comparison history identity changed.');
    }
    return JointComparisonHistory._(this, root, record, raw);
  }

  JointComparisonSelection read() {
    final plans = planStore;
    if (!writable || plans == null || owner == null) {
      throw StateError('Original atomic joint plan review is required.');
    }
    owner!.requireJointComparisonOwnership();
    final inspection = plans.selection.inspection,
        context = plans.capturedContext,
        root = plans.selection.context.root;
    final prior = history(root);
    final keys = {
      InspectedFolderStore.key,
      RequirementsStore.key(InspectedFolderStore.workspaceId(root)),
      ImportedLinkedCommitSourceStore.runtimeKey,
      ImportedLinkedCommitSourceStore.key(root),
      ImportedPlanStore.key(root),
      key(root),
      if (plans.selection.source.publicTarget != null)
        PublicGitRefSelectionStore.key(root),
    };
    final inputs = {for (final k in keys) k: records.getString(k)};
    final plan = plans.load(root), raw = inputs[ImportedPlanStore.key(root)];
    if (plan == null ||
        raw == null ||
        !plan.approved ||
        plan.context != context.recordJson ||
        plans.context(inspection) != context.recordJson ||
        inputs[key(root)] != prior.raw ||
        jsonEncode(
              ImportedPlan.fromJson(jsonDecode(raw) as Map<String, dynamic>)
                  .toJson(),
            ) !=
            jsonEncode(plan.toJson())) {
      throw StateError('Exact approved joint plan changed.');
    }
    final selected = JointComparisonSelection._(
      this,
      context,
      plan,
      raw,
      inputs,
    );
    requireSelection(selected);
    return selected;
  }

  void requireSelection(
    JointComparisonSelection selected, {
    String? savedRaw,
    bool afterSave = false,
  }) {
    final plans = planStore;
    if (!writable ||
        plans == null ||
        owner == null ||
        !identical(selected._owner, this) ||
        plans.context(plans.selection.inspection) !=
            selected.context.recordJson) {
      throw StateError('Original joint comparison inputs changed.');
    }
    owner!.requireJointComparisonOwnership();
    for (final entry in selected.inputs.entries) {
      final expected = afterSave && entry.key == key(selected.context.root)
          ? savedRaw
          : entry.value;
      if (records.getString(entry.key) != expected) {
        throw StateError('Saved joint comparison inputs changed.');
      }
    }
    owner!.requireJointComparisonOwnership();
    if (plans.context(plans.selection.inspection) !=
        selected.context.recordJson) {
      throw StateError('Original joint review changed while checking records.');
    }
    owner!.requireJointComparisonOwnership();
  }

  Future<void> verify(
    JointComparisonSelection selected,
    void Function() alive, {
    required Object lease,
  }) async {
    void check() {
      alive();
      requireLease(lease);
      requireSelection(selected);
    }

    check();
    await (records as ConditionalRecordStorage).commitRecords(
      expected: selected.inputs,
      updates: const {},
      authorize: check,
    );
    check();
  }

  Future<void> verifyHistory(
    JointComparisonHistory selected,
    void Function() alive, {
    required Object lease,
  }) async {
    void check() {
      alive();
      requireLease(lease);
      if (!identical(selected._owner, this) ||
          records.getString(key(selected.root)) != selected.raw) {
        throw StateError('Saved joint history changed.');
      }
    }

    if (!writable) throw StateError('Atomic history storage is required.');
    check();
    await (records as ConditionalRecordStorage).commitRecords(
      expected: {key(selected.root): selected.raw},
      updates: const {},
      authorize: check,
    );
    check();
  }

  Future<void> save(
    ImportedJointCommitProposalRecord record,
    JointComparisonSelection selected,
    void Function() alive, {
    required Object lease,
  }) async {
    final checked = ImportedJointCommitProposalRecord.decode(record.encode());
    if (checked.root != selected.context.root ||
        checked.proposal.planRaw != selected.planRaw ||
        checked.proposal.context.recordJson != selected.context.recordJson) {
      throw StateError('Joint comparison scope changed.');
    }
    void check() {
      alive();
      requireLease(lease);
      requireSelection(selected);
    }

    check();
    await (records as ConditionalRecordStorage).commitRecords(
      expected: selected.inputs,
      updates: {key(checked.root): checked.encode()},
      authorize: check,
    );
    alive();
    requireLease(lease);
    requireSelection(selected, savedRaw: checked.encode(), afterSave: true);
  }
}

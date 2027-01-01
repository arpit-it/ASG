// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:convert';

import '../models/imported_linked_commit_context.dart';
import '../models/imported_linked_commit_proposal_record.dart';
import '../models/imported_plan.dart';
import '../models/project_inspection.dart';
import 'imported_linked_commit_source_store.dart';
import 'imported_plan_store.dart';
import 'inspected_folder_store.dart';
import 'record_storage.dart';
import 'requirements_store.dart';

/// Separate historical app records. No source reader, model, copy or tool calls.
class ImportedLinkedCommitProposalStore {
  ImportedLinkedCommitProposalStore(this.records);
  final RecordStorage records;
  static const prefix = 'studio.importedLinkedCommitProposal.v1.';
  static String key(String root) =>
      '$prefix${InspectedFolderStore.workspaceId(root)}';
  ImportedLinkedCommitSourceStore get _source =>
      ImportedLinkedCommitSourceStore(records);
  Future<void>? refreshHistory(String root) {
    final storage = records;
    return storage is LinkedComparisonStorage
        ? storage.refreshLinkedComparison(key(root))
        : null;
  }

  Future<void>? refreshPlan(String root) =>
      _source.refresh(root, includePlan: true) ??
      ImportedPlanStore(records).refresh(root);

  bool get writable => records is ConditionalRecordStorage;
  bool get readBusy => _source.readBusy;
  Object acquire() => _source.acquire();
  void release(Object lease) => _source.release(lease);
  void requireLease(Object lease) => _source.requireLease(lease);
  void requireInputs(Map<String, String?> inputs) =>
      _source.requireInputs(inputs);
  static const _changed =
      'Linked source, plan or saved comparison changed. Reopen review.';

  ({ImportedLinkedCommitProposalRecord? record, Map<String, String?> inputs})
  history(String root) {
    try {
      final raw = records.getString(key(root));
      final record = raw == null
          ? null
          : ImportedLinkedCommitProposalRecord.decode(raw);
      if (record != null && record.root != root) throw StateError(_changed);
      requireInputs({key(root): raw});
      return (record: record, inputs: Map.unmodifiable({key(root): raw}));
    } catch (_) {
      throw StateError(
        'Saved linked comparison could not be reopened. Existing history is retained.',
      );
    }
  }

  ({ImportedPlan plan, Map<String, String?> inputs}) read(
    ProjectInspection inspection,
    ImportedLinkedCommitContext context,
  ) {
    try {
      final root = inspection.root;
      final keys = [
        InspectedFolderStore.key,
        ImportedLinkedCommitSourceStore.runtimeKey,
        ImportedLinkedCommitSourceStore.key(root),
        RequirementsStore.key(InspectedFolderStore.workspaceId(root)),
        ImportedPlanStore.key(root),
        key(root),
      ];
      final inputs = {for (final k in keys) k: records.getString(k)};
      history(root); // Corrupt prior history must not be overwritten silently.
      final plans = ImportedPlanStore(records, capturedLinkedCommit: context);
      final plan = plans.load(root);
      if (plan == null ||
          !plan.approved ||
          plan.context != context.recordJson ||
          plans.context(inspection) != context.recordJson) {
        throw StateError(_changed);
      }
      requireInputs(inputs);
      return (plan: plan, inputs: Map.unmodifiable(inputs));
    } catch (_) {
      throw StateError(_changed);
    }
  }

  Future<void> verify(
    Map<String, String?> inputs,
    void Function() alive, {
    required Object lease,
  }) async {
    final expected = Map<String, String?>.unmodifiable(inputs);
    void check() {
      alive();
      requireLease(lease);
      requireInputs(expected);
    }

    check();
    final storage = records;
    if (storage is! ConditionalRecordStorage) {
      throw StateError('Transactional app storage is required.');
    }
    await storage.commitRecords(
      expected: expected,
      updates: const {},
      authorize: check,
    );
    check();
  }

  Future<void> save(
    ImportedLinkedCommitProposalRecord record,
    ProjectInspection inspection,
    Map<String, String?> inputs,
    void Function() alive, {
    required Object lease,
  }) async {
    final expected = Map<String, String?>.unmodifiable(inputs);
    final checked = ImportedLinkedCommitProposalRecord.decode(record.encode());
    void check() {
      alive();
      requireLease(lease);
      final current = read(inspection, checked.context);
      if (checked.root != inspection.root ||
          jsonEncode(current.plan.toJson()) !=
              jsonEncode(checked.plan.toJson()) ||
          current.inputs.length != expected.length ||
          current.inputs.keys.any((k) => !expected.containsKey(k))) {
        throw StateError(_changed);
      }
      requireInputs(expected);
    }

    check();
    final storage = records;
    if (storage is! ConditionalRecordStorage) {
      throw StateError('Transactional app storage is required.');
    }
    await storage.commitRecords(
      expected: expected,
      updates: {key(checked.root): checked.encode()},
      authorize: check,
    );
  }
}

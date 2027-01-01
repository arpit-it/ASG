// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import '../models/imported_joint_commit_copy_record.dart';
import '../models/imported_joint_commit_copy_request.dart';
import '../models/imported_joint_commit_copy_observation.dart';
import '../models/imported_joint_commit_proposal_record.dart';
import '../models/project_inspection.dart';
import 'imported_joint_commit_proposal_store.dart';
import 'inspected_folder_store.dart';
import 'record_storage.dart';
import 'runtime_setup_store.dart';
import 'imported_plan_store.dart';
import 'requirements_store.dart';
import 'public_git_ref_selection_store.dart';
import 'saved_linked_source_document_plan_store.dart';
import 'imported_linked_commit_source_store.dart';
import '../models/imported_linked_commit_source_history.dart';

/// Original live comparison capture only. It cannot add transaction keys or authority.
abstract interface class JointOriginalCopyCapture {
  ImportedJointCommitProposalRecord get comparison;
  SavedLinkedSourceDocumentPlanStore get plans;
  void requireCurrent();
  bool ownsComparison(Object owner);
}

final class ImportedJointCommitCopyHistory {
  ImportedJointCommitCopyHistory._(this.record, Map<String, String?> inputs)
    : inputs = Map.unmodifiable(inputs);
  final ImportedJointCommitCopyRecord record;
  final Map<String, String?> inputs;
}

final class ImportedJointCommitCopySelection {
  ImportedJointCommitCopySelection._(
    this._owner,
    this.saved,
    this.sourceRecord,
    this.python,
    this.history,
    Map<String, String?> inputs,
  ) : inputs = Map.unmodifiable(inputs);
  final ImportedJointCommitCopyStore _owner;
  final ImportedJointCommitProposalRecord saved;
  final ImportedLinkedCommitSourceRecord sourceRecord;
  final String python;
  final ImportedJointCommitCopyRecord history;
  final Map<String, String?> inputs;
}

/// Durable app admission/history only, never performs a native copy or reads disk.
class ImportedJointCommitCopyStore {
  ImportedJointCommitCopyStore(this.records, {this.original});
  final JointOriginalCopyCapture? original;
  final RecordStorage records;
  static const prefix = 'studio.importedJointCommitCopy.v1.';
  static String key(String root) =>
      '$prefix${InspectedFolderStore.workspaceId(root)}';
  static const _runtime = 'studio.runtimeSetup.v1';
  static const _changed =
      'Saved immutable-copy inputs changed. Reload or reopen the app.';
  ImportedLinkedCommitSourceStore get _proposals =>
      ImportedLinkedCommitSourceStore(records);
  bool get readBusy => _proposals.readBusy;
  Object acquire() => _proposals.acquire();
  void release(Object token) => _proposals.release(token);
  void requireLease(Object token) => _proposals.requireLease(token);

  Future<void>? refreshHistory(String root) {
    final storage = records;
    return storage is JointCopyHistoryStorage
        ? storage.refreshJointCopyHistory(root)
        : null;
  }

  ImportedJointCommitCopyHistory history(String root) {
    try {
      final target = key(root), raw = records.getString(key(root));
      final value = raw == null
          ? ImportedJointCommitCopyRecord.empty(root)
          : ImportedJointCommitCopyRecord.decode(raw);
      if (value.root != root) throw StateError(_changed);
      return ImportedJointCommitCopyHistory._(value, {target: raw});
    } catch (_) {
      throw StateError(
        'Joint original-baseline copy history could not be reopened. Existing records are retained.',
      );
    }
  }

  ImportedJointCommitCopySelection read(ProjectInspection inspection) {
    final capture = original;
    if (capture == null ||
        records is! ConditionalRecordStorage ||
        !identical(capture.plans.records, records) ||
        !identical(capture.plans.selection.inspection, inspection)) {
      throw StateError('Original joint comparison owner is required.');
    }
    capture.requireCurrent();
    final plans = capture.plans, root = inspection.root;
    final selection = plans.selection;
    final saved = capture.comparison;
    final raw = records.getString(ImportedLinkedCommitSourceStore.key(root));
    if (raw == null ||
        raw != selection.source.historyRaw ||
        saved.root != root ||
        saved.proposal.planRaw !=
            records.getString(ImportedPlanStore.key(root)) ||
        saved.proposal.context.recordJson != plans.context(inspection) ||
        records.getString(ImportedJointCommitProposalStore.key(root)) !=
            saved.encode()) {
      throw StateError('Exact joint comparison or source history changed.');
    }
    final source = ImportedLinkedCommitSourceHistory.decode(raw).latest;
    final history = this.history(root);
    final keys = {
      InspectedFolderStore.key,
      RequirementsStore.key(InspectedFolderStore.workspaceId(root)),
      ImportedLinkedCommitSourceStore.key(root),
      _runtime,
      ImportedPlanStore.key(root),
      ImportedJointCommitProposalStore.key(root),
      key(root),
      if (selection.source.publicTarget != null)
        PublicGitRefSelectionStore.key(root),
    };
    final inputs = {for (final k in keys) k: records.getString(k)};
    final python = RuntimeSetupStore(records).load().python;
    if (python.isEmpty ||
        python != source.request.roots.python ||
        inputs[key(root)] != history.inputs[key(root)]) {
      throw StateError(_changed);
    }
    capture.requireCurrent();
    requireInputs(inputs);
    return ImportedJointCommitCopySelection._(
      this,
      saved,
      source,
      python,
      history.record,
      inputs,
    );
  }

  void requireInputs(Map<String, String?> inputs) {
    if (inputs.entries.any((e) => records.getString(e.key) != e.value)) {
      throw StateError(_changed);
    }
  }

  Future<void> verify(
    Map<String, String?> inputs,
    void Function() alive, {
    required Object lease,
  }) async {
    final frozen = Map<String, String?>.unmodifiable(inputs);
    void check() {
      alive();
      requireLease(lease);
      requireInputs(frozen);
    }

    check();
    final storage = records;
    if (storage is! ConditionalRecordStorage) {
      throw StateError('Transactional app storage is required.');
    }
    await storage.commitRecords(
      expected: frozen,
      updates: const {},
      authorize: check,
    );
    check();
  }

  Future<void> _write(
    Map<String, String?> inputs,
    ImportedJointCommitCopyRecord record,
    void Function() alive, {
    required Object lease,
    bool recoveryOnly = false,
  }) async {
    final frozen = Map<String, String?>.unmodifiable(inputs),
        target = key(record.root);
    void requireOwner() {
      if (!recoveryOnly) {
        final capture = original;
        if (capture == null) {
          throw StateError('Original joint copy owner unavailable.');
        }
        capture.requireCurrent();
      }
    }

    void check() {
      alive();
      requireOwner();
      requireLease(lease);
      requireInputs(frozen);
      alive();
      requireOwner();
      requireLease(lease);
    }

    check();
    final checked = ImportedJointCommitCopyRecord.decode(record.recordJson),
        storage = records;
    if (storage is! ConditionalRecordStorage || !frozen.containsKey(target)) {
      throw StateError(_changed);
    }
    await storage.commitRecords(
      expected: frozen,
      updates: {target: checked.recordJson},
      authorize: check,
    );
    alive();
    requireOwner();
    requireLease(lease);
    requireInputs({...frozen, target: checked.recordJson});
    alive();
    requireOwner();
    requireLease(lease);
  }

  Future<ImportedJointCommitCopySelection> begin(
    ImportedJointCommitCopySelection selected,
    ImportedJointCommitCopyRequest request,
    DateTime at,
    void Function() alive, {
    required Object lease,
  }) async {
    if (!identical(selected._owner, this) ||
        request.root != selected.saved.root ||
        request.python != selected.python ||
        request.historyDigest != selected.saved.digest ||
        request.contextDigest != selected.saved.proposal.context.digest ||
        request.planDigest != selected.saved.proposal.planDigest ||
        request.proposalDigest != selected.saved.proposal.digest) {
      throw StateError(_changed);
    }
    original?.requireCurrent();
    final rebuilt = ImportedJointCommitCopyRequest.create(
      saved: selected.saved,
      sourceRecord: selected.sourceRecord,
      destination: request.destination,
      attemptId: request.attemptId,
    );
    if (!rebuilt.matches(request)) throw StateError(_changed);
    final pending = selected.history.begin(request, at);
    await _write(selected.inputs, pending, alive, lease: lease);
    return ImportedJointCommitCopySelection._(
      this,
      selected.saved,
      selected.sourceRecord,
      selected.python,
      pending,
      {...selected.inputs, key(request.root): pending.recordJson},
    );
  }

  Future<ImportedJointCommitCopyRecord> complete(
    ImportedJointCommitCopySelection selected,
    ImportedJointCommitCopyRequest request,
    ImportedJointCommitCopyObservation result,
    DateTime at,
    void Function() alive, {
    required Object lease,
  }) async {
    if (!identical(selected._owner, this)) {
      throw StateError(_changed);
    }
    original?.requireCurrent();
    final value = selected.history.settle(request, result, at);
    await _write(selected.inputs, value, alive, lease: lease);
    return value;
  }

  /// Recovery can outlive plan changes; compare only the exact pending journal.
  /// It never promotes a prepared receipt or revives approval.
  Future<ImportedJointCommitCopyRecord> recover(
    ImportedJointCommitCopySelection pending,
    ImportedJointCommitCopyRequest request,
    ImportedJointCommitCopyObservation? result,
    DateTime at,
    void Function() alive, {
    required Object lease,
  }) async {
    if (!identical(pending._owner, this)) {
      throw StateError(_changed);
    }
    final value = pending.history.settle(
      request,
      result,
      at,
      unconfirmed: true,
    );
    await _write(
      {key(request.root): pending.inputs[key(request.root)]},
      value,
      alive,
      lease: lease,
      recoveryOnly: true,
    );
    return value;
  }

  Future<ImportedJointCommitCopyRecord> acknowledge(
    ImportedJointCommitCopyHistory selected,
    DateTime at,
    void Function() alive, {
    required Object lease,
  }) async {
    final value = selected.record.acknowledge(at);
    await _write(
      selected.inputs,
      value,
      alive,
      lease: lease,
      recoveryOnly: true,
    );
    return value;
  }
}

// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import '../models/imported_joint_commit_copy_recheck_request.dart';
import 'imported_joint_commit_copy_store.dart';
import 'inspected_folder_store.dart';
import 'record_storage.dart';
import 'runtime_setup_store.dart';
import 'imported_joint_commit_proposal_store.dart';
import 'imported_plan_store.dart';
import 'imported_linked_commit_source_store.dart';
import 'requirements_store.dart';
import 'public_git_ref_selection_store.dart';

final class ImportedJointCommitCopyRecheckSelection {
  ImportedJointCommitCopyRecheckSelection._(
    this._owner,
    this.request,
    Map<String, String?> inputs,
  ) : inputs = Map.unmodifiable(inputs);
  final ImportedJointCommitCopyRecheckStore _owner;
  final ImportedJointCommitCopyRecheckRequest request;
  final Map<String, String?> inputs;
}

/// Zero-update durable admission. Reads no copy contents and never changes saved
/// journals, approvals or recovery acknowledgements.
class ImportedJointCommitCopyRecheckStore {
  ImportedJointCommitCopyRecheckStore(this.records);
  final RecordStorage records;
  static const runtimeKey = 'studio.runtimeSetup.v1';
  ImportedJointCommitCopyStore get _copies =>
      ImportedJointCommitCopyStore(records);
  Future<void>? refreshReview(String root) {
    final storage = records;
    return storage is JointReviewStorage
        ? storage.refreshJointReview(root, includeEdit: false)
        : null;
  }

  bool get readBusy => _copies.readBusy;
  Object acquire() => _copies.acquire();
  void release(Object token) => _copies.release(token);
  void requireLease(Object token) => _copies.requireLease(token);
  void requireInputs(Map<String, String?> inputs) =>
      _copies.requireInputs(inputs);
  ImportedJointCommitCopyHistory history(String root) => _copies.history(root);

  ImportedJointCommitCopyRecheckSelection read(
    String root,
    String recheckId, {
    required Object lease,
    String? expectedHistoryDigest,
  }) {
    requireLease(lease);
    if (records is! ConditionalRecordStorage) {
      throw StateError('Transactional app storage is required.');
    }
    final history = _copies.history(root);
    final runtime = records.getString(runtimeKey),
        folders = records.getString(InspectedFolderStore.key);
    if (!InspectedFolderStore(records).load().contains(root) ||
        (expectedHistoryDigest != null &&
            history.record.digest != expectedHistoryDigest)) {
      throw StateError('Selected saved copy changed. Reopen its history.');
    }
    final request = ImportedJointCommitCopyRecheckRequest.create(
      history: history.record,
      python: RuntimeSetupStore(records).load().python,
      recheckId: recheckId,
    );
    final inputs = {
      ...history.inputs,
      runtimeKey: runtime,
      InspectedFolderStore.key: folders,
      for (final key in [
        ImportedLinkedCommitSourceStore.key(root),
        ImportedPlanStore.key(root),
        ImportedJointCommitProposalStore.key(root),
        RequirementsStore.key(InspectedFolderStore.workspaceId(root)),
        PublicGitRefSelectionStore.key(root),
      ])
        key: records.getString(key),
    };
    requireLease(lease);
    _copies.requireInputs(inputs);
    return ImportedJointCommitCopyRecheckSelection._(this, request, inputs);
  }

  Future<void> verify(
    ImportedJointCommitCopyRecheckSelection selected,
    void Function() alive, {
    required Object lease,
  }) async {
    if (!identical(selected._owner, this)) {
      throw StateError('Recheck selection belongs to another review.');
    }
    alive();
    requireLease(lease);
    final rebuilt = read(
      selected.request.root,
      selected.request.recheckId,
      lease: lease,
      expectedHistoryDigest: selected.request.historyDigest,
    );
    if (!rebuilt.request.matches(selected.request) ||
        rebuilt.inputs.length != selected.inputs.length ||
        rebuilt.inputs.keys.any((key) => !selected.inputs.containsKey(key))) {
      throw StateError('Recheck inputs changed. Reopen saved copy history.');
    }
    void check() {
      alive();
      requireLease(lease);
      requireInputs(selected.inputs);
      // Record getters may synchronously retire or stop the caller.
      alive();
      requireLease(lease);
    }

    check();
    final storage = records;
    if (storage is! ConditionalRecordStorage) {
      throw StateError('Transactional app storage is required.');
    }
    await storage.commitRecords(
      expected: selected.inputs,
      updates: const {},
      authorize: check,
    );
    check();
  }
}

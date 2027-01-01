// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'package:flutter/foundation.dart';

import '../models/imported_joint_commit_copy_record.dart';
import '../models/imported_joint_commit_edit_record.dart';
import '../models/imported_joint_commit_edit_comparison_request.dart';
import 'imported_joint_commit_copy_store.dart';
import 'imported_joint_commit_edit_store.dart';
import 'inspected_folder_store.dart';
import 'record_storage.dart';
import 'runtime_setup_store.dart';
import 'requirements_store.dart';
import 'public_git_ref_selection_store.dart';
import 'imported_plan_store.dart';
import 'imported_joint_commit_proposal_store.dart';
import 'imported_linked_commit_source_store.dart';

/// Immutable parsing inputs. Does not carry worker ownership or read consent.
final class JointComparisonSelectionJob {
  const JointComparisonSelectionJob({
    required this.root,
    required this.original,
    required this.proposed,
    required this.python,
    required this.attemptId,
    required this.comparisonId,
  });
  final String root, original, proposed, python, attemptId, comparisonId;
}

ImportedJointCommitEditComparisonRequest runJointComparisonSelectionJob(
  JointComparisonSelectionJob job,
) {
  final original = ImportedJointCommitCopyRecord.decode(job.original);
  final proposed = ImportedJointCommitEditRecord.decode(job.proposed);
  if (original.root != job.root || proposed.root != job.root) {
    throw StateError('Comparison journal root changed.');
  }
  return ImportedJointCommitEditComparisonRequest.create(
    copyHistory: original,
    editHistory: proposed,
    selectedAttemptId: job.attemptId,
    python: job.python,
    comparisonId: job.comparisonId,
  );
}

Future<ImportedJointCommitEditComparisonRequest> _computeSelection(
  JointComparisonSelectionJob job,
) => compute(runJointComparisonSelectionJob, job);

final class ImportedJointCommitEditComparisonSelection {
  ImportedJointCommitEditComparisonSelection._(
    this._owner,
    this.request,
    Map<String, String?> inputs,
  ) : inputs = Map.unmodifiable(inputs);
  final ImportedJointCommitEditComparisonStore _owner;
  final ImportedJointCommitEditComparisonRequest request;
  final Map<String, String?> inputs;
}

/// Read-only historical-copy selection. Never changes journals or revives a plan.
class ImportedJointCommitEditComparisonStore {
  ImportedJointCommitEditComparisonStore(
    this.records, {
    Future<ImportedJointCommitEditComparisonRequest> Function(
      JointComparisonSelectionJob,
    )?
    selectionRunner,
  }) : _selection = selectionRunner ?? _computeSelection;
  final RecordStorage records;
  final Future<ImportedJointCommitEditComparisonRequest> Function(
    JointComparisonSelectionJob,
  )
  _selection;
  static const runtimeKey = 'studio.runtimeSetup.v1';
  ImportedJointCommitCopyStore get _copies =>
      ImportedJointCommitCopyStore(records);
  Future<void>? refreshReview(String root) {
    final storage = records;
    return storage is JointReviewStorage
        ? storage.refreshJointReview(root, includeEdit: true)
        : null;
  }

  bool get readBusy => _copies.readBusy;
  Object acquire() => _copies.acquire();
  void release(Object lease) => _copies.release(lease);
  void requireLease(Object lease) => _copies.requireLease(lease);
  void requireInputs(Map<String, String?> inputs) =>
      _copies.requireInputs(inputs);

  Future<ImportedJointCommitEditComparisonSelection> read(
    String root, {
    required Object lease,
    required String selectedAttemptId,
    required String comparisonId,
    required void Function() alive,
    String? expectedEditHistoryDigest,
  }) async {
    alive();
    requireLease(lease);
    if (records is! ConditionalRecordStorage) {
      throw StateError('Transactional app storage is required.');
    }
    final originalKey = ImportedJointCommitCopyStore.key(root);
    final proposedKey = ImportedJointCommitEditStore.key(root);
    final inputs = <String, String?>{
      originalKey: records.getString(originalKey),
      proposedKey: records.getString(proposedKey),
      runtimeKey: records.getString(runtimeKey),
      InspectedFolderStore.key: records.getString(InspectedFolderStore.key),
      for (final key in [
        ImportedLinkedCommitSourceStore.key(root),
        ImportedPlanStore.key(root),
        ImportedJointCommitProposalStore.key(root),
        RequirementsStore.key(InspectedFolderStore.workspaceId(root)),
        PublicGitRefSelectionStore.key(root),
      ])
        key: records.getString(key),
    };
    if (!InspectedFolderStore(records).load().contains(root) ||
        inputs[originalKey] == null ||
        inputs[proposedKey] == null) {
      throw StateError(
        'Prepared joint copies and current folder membership are required.',
      );
    }
    final python = RuntimeSetupStore(records).load().python;
    final request = await _selection(
      JointComparisonSelectionJob(
        root: root,
        original: inputs[originalKey]!,
        proposed: inputs[proposedKey]!,
        python: python,
        attemptId: selectedAttemptId,
        comparisonId: comparisonId,
      ),
    );
    alive();
    requireLease(lease);
    requireInputs(inputs);
    if (request.copyHistory.recordJson != inputs[originalKey] ||
        request.editHistory.recordJson != inputs[proposedKey] ||
        request.root != root ||
        request.python != python ||
        request.editAttemptId != selectedAttemptId ||
        request.comparisonId != comparisonId ||
        (expectedEditHistoryDigest != null &&
            request.editHistoryDigest != expectedEditHistoryDigest)) {
      throw StateError(
        'Selected joint comparison inputs changed. Reopen history.',
      );
    }
    alive();
    requireLease(lease);
    return ImportedJointCommitEditComparisonSelection._(this, request, inputs);
  }

  Future<void> verify(
    ImportedJointCommitEditComparisonSelection selected,
    void Function() alive, {
    required Object lease,
  }) async {
    if (!identical(selected._owner, this)) {
      throw StateError('Comparison selection belongs to another review.');
    }
    alive();
    requireLease(lease);
    requireInputs(selected.inputs);
    final rebuilt = await read(
      selected.request.root,
      lease: lease,
      selectedAttemptId: selected.request.editAttemptId,
      comparisonId: selected.request.comparisonId,
      alive: alive,
      expectedEditHistoryDigest: selected.request.editHistoryDigest,
    );
    if (!rebuilt.request.matches(selected.request) ||
        rebuilt.inputs.length != selected.inputs.length ||
        rebuilt.inputs.entries.any((e) => selected.inputs[e.key] != e.value)) {
      throw StateError('Saved comparison inputs changed. Reopen history.');
    }
    void check() {
      alive();
      requireLease(lease);
      requireInputs(selected.inputs);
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

// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'package:flutter/foundation.dart';

import '../models/imported_linked_commit_copy_record.dart';
import '../models/imported_linked_commit_edit_record.dart';
import '../models/imported_linked_commit_edit_comparison_request.dart';
import 'imported_linked_commit_copy_store.dart';
import 'imported_linked_commit_edit_store.dart';
import 'imported_linked_commit_source_store.dart';
import 'inspected_folder_store.dart';
import 'record_storage.dart';
import 'runtime_setup_store.dart';

/// Immutable parsing inputs. Does not carry worker ownership or read consent.
final class LinkedComparisonSelectionJob {
  const LinkedComparisonSelectionJob({
    required this.root,
    required this.original,
    required this.proposed,
    required this.python,
    required this.attemptId,
    required this.comparisonId,
  });
  final String root, original, proposed, python, attemptId, comparisonId;
}

ImportedLinkedCommitEditComparisonRequest runLinkedComparisonSelectionJob(
  LinkedComparisonSelectionJob job,
) {
  final original = ImportedLinkedCommitCopyRecord.decode(job.original);
  final proposed = ImportedLinkedCommitEditRecord.decode(job.proposed);
  if (original.root != job.root || proposed.root != job.root) {
    throw StateError('Comparison journal root changed.');
  }
  return ImportedLinkedCommitEditComparisonRequest.create(
    copyHistory: original,
    editHistory: proposed,
    selectedAttemptId: job.attemptId,
    python: job.python,
    comparisonId: job.comparisonId,
  );
}

Future<ImportedLinkedCommitEditComparisonRequest> _computeSelection(
  LinkedComparisonSelectionJob job,
) => compute(runLinkedComparisonSelectionJob, job);

final class ImportedLinkedCommitEditComparisonSelection {
  ImportedLinkedCommitEditComparisonSelection._(
    this.request,
    Map<String, String?> inputs,
  ) : inputs = Map.unmodifiable(inputs);
  final ImportedLinkedCommitEditComparisonRequest request;
  final Map<String, String?> inputs;
}

/// Read-only historical-copy selection. Never changes journals or revives a plan.
class ImportedLinkedCommitEditComparisonStore {
  ImportedLinkedCommitEditComparisonStore(
    this.records, {
    Future<ImportedLinkedCommitEditComparisonRequest> Function(
      LinkedComparisonSelectionJob,
    )?
    selectionRunner,
  }) : _selection = selectionRunner ?? _computeSelection;
  final RecordStorage records;

  Future<void>? refresh(String root) {
    final storage = records;
    return storage is CopyReviewStorage
        ? storage.refreshEditComparison(root, linked: true)
        : null;
  }

  final Future<ImportedLinkedCommitEditComparisonRequest> Function(
    LinkedComparisonSelectionJob,
  )
  _selection;
  static const runtimeKey = 'studio.runtimeSetup.v1';
  ImportedLinkedCommitCopyStore get _copies =>
      ImportedLinkedCommitCopyStore(records);
  bool get readBusy => _copies.readBusy;
  // Comparison leases delegate through copies and proposals to the source store.
  ImportedLinkedCommitSourceStore get _source =>
      ImportedLinkedCommitSourceStore(records);
  Stream<void> get cleanupChanges => _source.cleanupChanges;
  void beginCleanup(Object token) => _source.beginCleanup(token);

  Object acquire() => _copies.acquire();
  void release(Object lease) => _copies.release(lease);
  void requireLease(Object lease) => _copies.requireLease(lease);
  void requireInputs(Map<String, String?> inputs) =>
      _copies.requireInputs(inputs);

  Future<ImportedLinkedCommitEditComparisonSelection> read(
    String root, {
    required Object lease,
    required String selectedAttemptId,
    required String comparisonId,
    required void Function() alive,
    String? expectedEditHistoryDigest,
  }) async {
    alive();
    requireLease(lease);
    final originalKey = ImportedLinkedCommitCopyStore.key(root);
    final proposedKey = ImportedLinkedCommitEditStore.key(root);
    final inputs = <String, String?>{
      originalKey: records.getString(originalKey),
      proposedKey: records.getString(proposedKey),
      runtimeKey: records.getString(runtimeKey),
      InspectedFolderStore.key: records.getString(InspectedFolderStore.key),
    };
    if (!InspectedFolderStore(records).load().contains(root) ||
        inputs[originalKey] == null ||
        inputs[proposedKey] == null) {
      throw StateError(
        'Prepared linked copies and current folder membership are required.',
      );
    }
    final python = RuntimeSetupStore(records).load().python;
    final request = await _selection(
      LinkedComparisonSelectionJob(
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
    if (request.root != root ||
        request.python != python ||
        request.editAttemptId != selectedAttemptId ||
        request.comparisonId != comparisonId ||
        (expectedEditHistoryDigest != null &&
            request.editHistoryDigest != expectedEditHistoryDigest)) {
      throw StateError(
        'Selected linked comparison inputs changed. Reopen history.',
      );
    }
    return ImportedLinkedCommitEditComparisonSelection._(request, inputs);
  }

  Future<void> verify(
    ImportedLinkedCommitEditComparisonSelection selected,
    void Function() alive, {
    required Object lease,
  }) async {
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
    await _copies.verify(selected.inputs, alive, lease: lease);
  }
}

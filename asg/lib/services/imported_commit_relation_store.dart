// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import '../models/imported_commit_relation.dart';
import '../models/imported_head_index_observation.dart';
import '../models/public_git_ref_local_source_selection.dart';
import 'imported_commit_copy_store.dart';
import 'inspected_folder_store.dart';
import 'public_git_ref_selection_store.dart';
import 'record_storage.dart';
import 'runtime_setup_store.dart';

final class ImportedCommitRelationSelection {
  ImportedCommitRelationSelection._(
    this.request,
    this.publicSelection,
    Map<String, String?> inputs,
  ) : inputs = Map.unmodifiable(inputs);
  final ImportedCommitRelationRequest request;
  final PublicGitRefLocalSourceSelection publicSelection;
  final Map<String, String?> inputs;
}

/// Only fixed app records and zero-update atomic fences; no repository reads.
class ImportedCommitRelationStore {
  ImportedCommitRelationStore(this.records);
  final RecordStorage records;
  ImportedCommitCopyStore get _source => ImportedCommitCopyStore(records);
  bool get readBusy => _source.readBusy;
  Object acquire() => _source.acquire();
  void release(Object token) => _source.release(token);
  void requireLease(Object token) => _source.requireLease(token);
  ImportedCommitRelationSelection capture(
    ImportedHeadIndexRequest head,
    ImportedHeadIndexObservation observation,
  ) {
    if (records is! ConditionalRecordStorage ||
        !InspectedFolderStore(records).load().contains(head.root) ||
        RuntimeSetupStore(records).load().python != head.python) {
      throw StateError(
        'Atomic workspace or interpreter evidence is unavailable.',
      );
    }
    final target = PublicGitRefSelectionStore(
      records,
      head.root,
    ).captureLocalSource();
    final inputs = {
      InspectedFolderStore.key: records.getString(InspectedFolderStore.key),
      'studio.runtimeSetup.v1': records.getString('studio.runtimeSetup.v1'),
      PublicGitRefSelectionStore.key(head.root): target.recordJson,
    };
    final request = ImportedCommitRelationRequest.create(
      head: head,
      observation: observation,
      publicSelection: target,
    );
    _source.requireInputs(inputs);
    return ImportedCommitRelationSelection._(request, target, inputs);
  }

  Future<void> verify(
    ImportedCommitRelationSelection selected,
    void Function() alive,
  ) async {
    if (records is! ConditionalRecordStorage) {
      throw StateError('Atomic storage is unavailable.');
    }
    PublicGitRefSelectionStore(
      records,
      selected.request.root,
    ).requireLocalSource(selected.publicSelection);
    await _source.verify(selected.inputs, alive);
    alive();
    _source.requireInputs(selected.inputs);
  }
}

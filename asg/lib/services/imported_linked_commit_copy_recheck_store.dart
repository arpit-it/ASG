// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import '../models/imported_linked_commit_copy_recheck_request.dart';
import 'imported_linked_commit_copy_store.dart';
import 'inspected_folder_store.dart';
import 'record_storage.dart';
import 'runtime_setup_store.dart';

final class ImportedLinkedCommitCopyRecheckSelection {
  ImportedLinkedCommitCopyRecheckSelection._(
    this.request,
    Map<String, String?> inputs,
  ) : inputs = Map.unmodifiable(inputs);
  final ImportedLinkedCommitCopyRecheckRequest request;
  final Map<String, String?> inputs;
}

/// Zero-update durable admission. Reads no copy contents and never changes saved
/// journals, approvals or recovery acknowledgements.
class ImportedLinkedCommitCopyRecheckStore {
  ImportedLinkedCommitCopyRecheckStore(this.records);
  final RecordStorage records;
  static const runtimeKey = 'studio.runtimeSetup.v1';
  ImportedLinkedCommitCopyStore get _copies =>
      ImportedLinkedCommitCopyStore(records);
  Future<void>? refresh(String root) =>
      _copies.refresh(root, includeReview: false);

  bool get readBusy => _copies.readBusy;
  Object acquire() => _copies.acquire();
  void release(Object token) => _copies.release(token);
  void requireLease(Object token) => _copies.requireLease(token);
  void requireInputs(Map<String, String?> inputs) =>
      _copies.requireInputs(inputs);
  ImportedLinkedCommitCopyHistory history(String root) => _copies.history(root);

  ImportedLinkedCommitCopyRecheckSelection read(
    String root,
    String recheckId, {
    required Object lease,
    String? expectedHistoryDigest,
  }) {
    requireLease(lease);
    final history = _copies.history(root);
    final runtime = records.getString(runtimeKey),
        folders = records.getString(InspectedFolderStore.key);
    if (!InspectedFolderStore(records).load().contains(root) ||
        (expectedHistoryDigest != null &&
            history.record.digest != expectedHistoryDigest)) {
      throw StateError('Selected saved copy changed. Reopen its history.');
    }
    final request = ImportedLinkedCommitCopyRecheckRequest.create(
      history: history.record,
      python: RuntimeSetupStore(records).load().python,
      recheckId: recheckId,
    );
    final inputs = {
      ...history.inputs,
      runtimeKey: runtime,
      InspectedFolderStore.key: folders,
    };
    requireLease(lease);
    _copies.requireInputs(inputs);
    return ImportedLinkedCommitCopyRecheckSelection._(request, inputs);
  }

  Future<void> verify(
    ImportedLinkedCommitCopyRecheckSelection selected,
    void Function() alive, {
    required Object lease,
  }) async {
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
    await _copies.verify(selected.inputs, alive, lease: lease);
  }
}

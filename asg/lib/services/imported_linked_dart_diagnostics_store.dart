// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import '../models/imported_linked_dart_diagnostics.dart';
import '../models/imported_dart_support_manifest.dart';
import '../models/imported_linked_commit_edit_comparison_request.dart';
import '../models/imported_linked_commit_edit_comparison_observation.dart';
import 'imported_linked_commit_edit_comparison_store.dart';
import 'record_storage.dart';

/// One current, immutable four-input selection. It carries no worker consent.
final class ImportedLinkedDartDiagnosticsSelection {
  ImportedLinkedDartDiagnosticsSelection._(this.compared, this.observation);
  final ImportedLinkedCommitEditComparisonSelection compared;
  final ImportedLinkedCommitEditComparisonObservation observation;
  ImportedLinkedCommitEditComparisonRequest get request => compared.request;
  Map<String, String?> get inputs => compared.inputs;
}

/// Read-only coordination of current linked journals, runtime and folder scope.
/// SDK reviews and diagnostic results are never persisted by this store.
class ImportedLinkedDartDiagnosticsStore {
  ImportedLinkedDartDiagnosticsStore(
    RecordStorage records, {
    Future<ImportedLinkedCommitEditComparisonRequest> Function(
      LinkedComparisonSelectionJob,
    )?
    selectionRunner,
  }) : comparisonStore = ImportedLinkedCommitEditComparisonStore(
         records,
         selectionRunner: selectionRunner,
       );
  final ImportedLinkedCommitEditComparisonStore comparisonStore;
  RecordStorage get records => comparisonStore.records;
  bool get readBusy => comparisonStore.readBusy;
  Future<void>? refreshReceipts(String root) => comparisonStore.refresh(root);
  Object acquire() => comparisonStore.acquire();
  void release(Object lease) => comparisonStore.release(lease);
  void requireLease(Object lease) => comparisonStore.requireLease(lease);
  void requireInputs(Map<String, String?> inputs) =>
      comparisonStore.requireInputs(inputs);

  Future<ImportedLinkedDartDiagnosticsSelection> select(
    ImportedLinkedCommitEditComparisonRequest compared,
    ImportedLinkedCommitEditComparisonObservation observation, {
    required Object lease,
    required void Function() alive,
  }) async {
    final selected = await comparisonStore.read(
      compared.root,
      lease: lease,
      selectedAttemptId: compared.editAttemptId,
      comparisonId: compared.comparisonId,
      expectedEditHistoryDigest: compared.editHistoryDigest,
      alive: alive,
    );
    alive();
    requireLease(lease);
    requireInputs(selected.inputs);
    if (!selected.request.matches(compared)) {
      throw StateError('Linked comparison changed. Recompare current copies.');
    }
    final checked = ImportedLinkedCommitEditComparisonObservation.fromJson(
      observation.recordJson,
      request: selected.request,
    );
    if (checked.status != ImportedLinkedCommitEditComparisonStatus.matching) {
      throw StateError('A matching linked comparison is required.');
    }
    alive();
    requireLease(lease);
    requireInputs(selected.inputs);
    return ImportedLinkedDartDiagnosticsSelection._(selected, checked);
  }

  Future<void> verify(
    ImportedLinkedDartDiagnosticsSelection selected,
    void Function() alive, {
    required Object lease,
  }) async {
    await comparisonStore.verify(selected.compared, alive, lease: lease);
    alive();
    requireLease(lease);
    requireInputs(selected.inputs);
    final checked = ImportedLinkedCommitEditComparisonObservation.fromJson(
      selected.observation.recordJson,
      request: selected.request,
    );
    if (checked.status != ImportedLinkedCommitEditComparisonStatus.matching) {
      throw StateError('Linked comparison is not matching.');
    }
  }

  ImportedLinkedDartSdkReviewRequest sdkReviewRequest(
    ImportedLinkedDartDiagnosticsSelection selected, {
    required String sdkRoot,
    required String reviewId,
    required Object lease,
  }) {
    requireLease(lease);
    requireInputs(selected.inputs);
    final c = selected.request;
    return ImportedLinkedDartSdkReviewRequest.create(
      copyHistory: c.copyHistory,
      editHistory: c.editHistory,
      compared: c,
      observation: selected.observation,
      python: c.python,
      sdkRoot: sdkRoot,
      reviewId: reviewId,
    );
  }

  /// Frozen supplied identities only; this grants no filesystem access or consent.
  ImportedDartSupportManifest capturedSupportManifest(
    ImportedLinkedDartDiagnosticsSelection selected,
  ) {
    requireInputs(selected.inputs);
    final c = selected.request;
    final captured = c.copyHistory.attempts
        .singleWhere((attempt) => attempt.request.attemptId == c.copyAttemptId)
        .request
        .selectedFiles;
    return ImportedDartSupportManifest.create(
      selectedPath: c.selectedPath,
      selectedByteLength: c.afterByteLength,
      files: [
        for (final file in captured)
          if (file.source.path != c.selectedPath)
            ImportedDartSupportFile(
              path: file.source.path,
              byteLength: file.source.byteLength,
              digest: file.source.digest,
            ),
      ],
    );
  }

  ImportedLinkedDartDiagnosticsRequest diagnosticsRequest(
    ImportedLinkedDartDiagnosticsSelection selected, {
    required ImportedLinkedDartSdkReviewRequest sdkReviewRequest,
    required ImportedLinkedDartSdkReviewObservation sdkReviewObservation,
    required String runId,
    required Object lease,
    bool includeCapturedSupport = false,
  }) {
    requireLease(lease);
    requireInputs(selected.inputs);
    final c = selected.request;
    return ImportedLinkedDartDiagnosticsRequest.create(
      copyHistory: c.copyHistory,
      editHistory: c.editHistory,
      compared: c,
      observation: selected.observation,
      python: c.python,
      sdkReviewRequest: sdkReviewRequest,
      sdkReviewObservation: sdkReviewObservation,
      runId: runId,
      includeCapturedSupport: includeCapturedSupport,
    );
  }
}

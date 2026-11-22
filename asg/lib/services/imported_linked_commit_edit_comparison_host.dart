// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import '../models/imported_linked_commit_edit_comparison_request.dart';
import '../models/imported_linked_commit_edit_comparison_observation.dart';

abstract interface class ImportedLinkedCommitEditComparisonHost {
  bool get supported;
  bool get cleanupConfirmed;
  ImportedLinkedCommitEditComparisonObservation? get lastObservation;
  Future<ImportedLinkedCommitEditComparisonObservation> compare(
    ImportedLinkedCommitEditComparisonRequest request,
  );
  Future<void> cancel();
  Future<void> dispose();
}

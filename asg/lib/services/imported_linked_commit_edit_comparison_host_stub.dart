// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import '../models/imported_linked_commit_edit_comparison_request.dart';
import '../models/imported_linked_commit_edit_comparison_observation.dart';
import 'imported_linked_commit_edit_comparison_host.dart';

ImportedLinkedCommitEditComparisonHost
createImportedLinkedCommitEditComparisonHost() =>
    UnsupportedImportedLinkedCommitEditComparisonHost();

class UnsupportedImportedLinkedCommitEditComparisonHost
    implements ImportedLinkedCommitEditComparisonHost {
  @override
  bool get supported => false;
  @override
  bool get cleanupConfirmed => true;
  @override
  ImportedLinkedCommitEditComparisonObservation? get lastObservation => null;
  @override
  Future<ImportedLinkedCommitEditComparisonObservation> compare(
    ImportedLinkedCommitEditComparisonRequest request,
  ) async => throw StateError(
    'Proposed-copy comparison is unavailable on this platform.',
  );
  @override
  Future<void> cancel() async {}
  @override
  Future<void> dispose() async {}
}

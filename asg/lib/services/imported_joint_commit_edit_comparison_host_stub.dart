// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import '../models/imported_joint_commit_edit_comparison_request.dart';
import '../models/imported_joint_commit_edit_comparison_observation.dart';
import 'imported_joint_commit_edit_comparison_host.dart';

ImportedJointCommitEditComparisonHost
createImportedJointCommitEditComparisonHost() =>
    UnsupportedImportedJointCommitEditComparisonHost();

class UnsupportedImportedJointCommitEditComparisonHost
    implements ImportedJointCommitEditComparisonHost {
  @override
  bool get supported => false;
  @override
  bool get cleanupConfirmed => true;
  @override
  ImportedJointCommitEditComparisonObservation? get lastObservation => null;
  @override
  Future<ImportedJointCommitEditComparisonObservation> compare(
    ImportedJointCommitEditComparisonRequest request,
  ) async => throw StateError(
    'Proposed-copy comparison is unavailable on this platform.',
  );
  @override
  Future<void> cancel() async {}
  @override
  Future<void> dispose() async {}
}

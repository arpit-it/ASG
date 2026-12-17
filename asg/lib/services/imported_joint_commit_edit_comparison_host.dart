// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import '../models/imported_joint_commit_edit_comparison_request.dart';
import '../models/imported_joint_commit_edit_comparison_observation.dart';

abstract interface class ImportedJointCommitEditComparisonHost {
  bool get supported;
  bool get cleanupConfirmed;
  ImportedJointCommitEditComparisonObservation? get lastObservation;
  Future<ImportedJointCommitEditComparisonObservation> compare(
    ImportedJointCommitEditComparisonRequest request,
  );
  Future<void> cancel();
  Future<void> dispose();
}

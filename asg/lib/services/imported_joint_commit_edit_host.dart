// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import '../models/imported_joint_commit_edit_request.dart';
import '../models/imported_joint_commit_edit_observation.dart';

abstract interface class ImportedJointCommitEditHost {
  bool get supported;
  bool get cleanupConfirmed;
  ImportedJointCommitEditObservation? get lastObservation;
  Future<ImportedJointCommitEditObservation> prepare(
    ImportedJointCommitEditRequest request,
  );
  Future<void> cancel();
  Future<void> dispose();
}

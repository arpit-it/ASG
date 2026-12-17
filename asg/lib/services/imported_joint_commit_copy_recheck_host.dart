// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import '../models/imported_joint_commit_copy_recheck_request.dart';
import '../models/imported_joint_commit_copy_recheck_observation.dart';

abstract interface class ImportedJointCommitCopyRecheckHost {
  bool get supported;
  bool get cleanupConfirmed;
  ImportedJointCommitCopyRecheckObservation? get lastObservation;
  Future<ImportedJointCommitCopyRecheckObservation> recheck(
    ImportedJointCommitCopyRecheckRequest request,
  );
  Future<void> cancel();
  Future<void> dispose();
}

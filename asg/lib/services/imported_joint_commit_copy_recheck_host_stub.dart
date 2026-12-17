// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import '../models/imported_joint_commit_copy_recheck_request.dart';
import '../models/imported_joint_commit_copy_recheck_observation.dart';
import 'imported_joint_commit_copy_recheck_host.dart';

ImportedJointCommitCopyRecheckHost createImportedJointCommitCopyRecheckHost() =>
    UnsupportedImportedJointCommitCopyRecheckHost();

class UnsupportedImportedJointCommitCopyRecheckHost
    implements ImportedJointCommitCopyRecheckHost {
  @override
  bool get supported => false;
  @override
  bool get cleanupConfirmed => true;
  @override
  ImportedJointCommitCopyRecheckObservation? get lastObservation => null;
  @override
  Future<ImportedJointCommitCopyRecheckObservation> recheck(
    ImportedJointCommitCopyRecheckRequest request,
  ) async => throw StateError(
    'Original-copy recheck is unavailable on this platform.',
  );
  @override
  Future<void> cancel() async {}
  @override
  Future<void> dispose() async {}
}

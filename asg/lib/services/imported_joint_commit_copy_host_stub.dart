// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import '../models/imported_joint_commit_copy_request.dart';
import '../models/imported_joint_commit_copy_observation.dart';
import 'imported_joint_commit_copy_host.dart';

ImportedJointCommitCopyHost createImportedJointCommitCopyHost() =>
    UnsupportedImportedJointCommitCopyHost();

class UnsupportedImportedJointCommitCopyHost
    implements ImportedJointCommitCopyHost {
  @override
  bool get supported => false;
  @override
  bool get cleanupConfirmed => true;
  @override
  ImportedJointCommitCopyObservation? get lastObservation => null;
  @override
  Future<ImportedJointCommitCopyObservation> prepare(
    ImportedJointCommitCopyRequest request,
  ) async => throw StateError(
    'Immutable baseline copy is unavailable on this platform.',
  );
  @override
  Future<void> cancel() async {}
  @override
  Future<void> dispose() async {}
}

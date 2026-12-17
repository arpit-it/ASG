// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import '../models/imported_joint_commit_edit_request.dart';
import '../models/imported_joint_commit_edit_observation.dart';
import 'imported_joint_commit_edit_host.dart';

ImportedJointCommitEditHost createImportedJointCommitEditHost() =>
    UnsupportedImportedJointCommitEditHost();

class UnsupportedImportedJointCommitEditHost
    implements ImportedJointCommitEditHost {
  @override
  bool get supported => false;
  @override
  bool get cleanupConfirmed => true;
  @override
  ImportedJointCommitEditObservation? get lastObservation => null;
  @override
  Future<ImportedJointCommitEditObservation> prepare(
    ImportedJointCommitEditRequest request,
  ) async => throw StateError(
    'Linked proposed-copy creation is unavailable on this platform.',
  );
  @override
  Future<void> cancel() async {}
  @override
  Future<void> dispose() async {}
}

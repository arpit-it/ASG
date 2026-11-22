// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import '../models/imported_linked_commit_copy_recheck_request.dart';
import '../models/imported_linked_commit_copy_recheck_observation.dart';

abstract interface class ImportedLinkedCommitCopyRecheckHost {
  bool get supported;
  bool get cleanupConfirmed;
  ImportedLinkedCommitCopyRecheckObservation? get lastObservation;
  Future<ImportedLinkedCommitCopyRecheckObservation> recheck(
    ImportedLinkedCommitCopyRecheckRequest request,
  );
  Future<void> cancel();
  Future<void> dispose();
}

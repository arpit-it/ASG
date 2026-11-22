// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import '../models/imported_linked_commit_edit_request.dart';
import '../models/imported_linked_commit_edit_observation.dart';

abstract interface class ImportedLinkedCommitEditHost {
  bool get supported;
  bool get cleanupConfirmed;
  ImportedLinkedCommitEditObservation? get lastObservation;
  Future<ImportedLinkedCommitEditObservation> prepare(
    ImportedLinkedCommitEditRequest request,
  );
  Future<void> cancel();
  Future<void> dispose();
}

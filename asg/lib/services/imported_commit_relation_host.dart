// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import '../models/imported_commit_relation.dart';

abstract interface class ImportedCommitRelationHost {
  bool get supported;
  bool get cleanupConfirmed;
  ImportedCommitRelationObservation? get lastObservation;
  Future<ImportedCommitRelationObservation> inspect(
    ImportedCommitRelationRequest request,
  );
  Future<void> cancel();
  Future<void> dispose();
}

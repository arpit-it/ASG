// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import '../models/imported_linked_commit_source_observation.dart';
import '../models/imported_linked_commit_source_intent.dart';

abstract interface class ImportedLinkedCommitSourceHost {
  bool get supported;
  bool get cleanupConfirmed;
  ImportedLinkedCommitSourceObservation? get lastObservation;
  Future<ImportedLinkedCommitSourceObservation> inspect(
    ImportedLinkedCommitSourceIntent request,
  );
  Future<void> cancel();
  Future<void> dispose();
}

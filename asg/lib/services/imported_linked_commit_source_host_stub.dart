// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import '../models/imported_linked_commit_source_observation.dart';
import '../models/imported_linked_commit_source_intent.dart';
import 'imported_linked_commit_source_host.dart';

ImportedLinkedCommitSourceHost createImportedLinkedCommitSourceHost() =>
    UnsupportedImportedLinkedCommitSourceHost();

class UnsupportedImportedLinkedCommitSourceHost
    implements ImportedLinkedCommitSourceHost {
  @override
  bool get supported => false;
  @override
  bool get cleanupConfirmed => true;
  @override
  ImportedLinkedCommitSourceObservation? get lastObservation => null;
  @override
  Future<ImportedLinkedCommitSourceObservation> inspect(
    ImportedLinkedCommitSourceIntent request,
  ) async => throw StateError(
    'Immutable source read is unavailable on this platform.',
  );
  @override
  Future<void> cancel() async {}
  @override
  Future<void> dispose() async {}
}

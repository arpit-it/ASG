// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import '../models/imported_linked_commit_copy_request.dart';
import '../models/imported_linked_commit_copy_observation.dart';
import 'imported_linked_commit_copy_host.dart';

ImportedLinkedCommitCopyHost createImportedLinkedCommitCopyHost() =>
    UnsupportedImportedLinkedCommitCopyHost();

class UnsupportedImportedLinkedCommitCopyHost
    implements ImportedLinkedCommitCopyHost {
  @override
  bool get supported => false;
  @override
  bool get cleanupConfirmed => true;
  @override
  ImportedLinkedCommitCopyObservation? get lastObservation => null;
  @override
  Future<ImportedLinkedCommitCopyObservation> prepare(
    ImportedLinkedCommitCopyRequest request,
  ) async => throw StateError(
    'Immutable baseline copy is unavailable on this platform.',
  );
  @override
  Future<void> cancel() async {}
  @override
  Future<void> dispose() async {}
}

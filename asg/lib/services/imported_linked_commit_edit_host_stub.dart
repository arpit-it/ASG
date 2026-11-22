// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import '../models/imported_linked_commit_edit_request.dart';
import '../models/imported_linked_commit_edit_observation.dart';
import 'imported_linked_commit_edit_host.dart';

ImportedLinkedCommitEditHost createImportedLinkedCommitEditHost() =>
    UnsupportedImportedLinkedCommitEditHost();

class UnsupportedImportedLinkedCommitEditHost
    implements ImportedLinkedCommitEditHost {
  @override
  bool get supported => false;
  @override
  bool get cleanupConfirmed => true;
  @override
  ImportedLinkedCommitEditObservation? get lastObservation => null;
  @override
  Future<ImportedLinkedCommitEditObservation> prepare(
    ImportedLinkedCommitEditRequest request,
  ) async => throw StateError(
    'Linked proposed-copy creation is unavailable on this platform.',
  );
  @override
  Future<void> cancel() async {}
  @override
  Future<void> dispose() async {}
}

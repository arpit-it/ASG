// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import '../models/imported_commit_relation.dart';
import 'imported_commit_relation_host.dart';

ImportedCommitRelationHost createImportedCommitRelationHost() => _Unavailable();

final class _Unavailable implements ImportedCommitRelationHost {
  @override
  bool get supported => false;
  @override
  bool get cleanupConfirmed => true;
  @override
  ImportedCommitRelationObservation? get lastObservation => null;
  @override
  Future<ImportedCommitRelationObservation> inspect(
    ImportedCommitRelationRequest request,
  ) => Future.error(
    StateError('This host has no approved relationship reader.'),
  );
  @override
  Future<void> cancel() async {}
  @override
  Future<void> dispose() async {}
}

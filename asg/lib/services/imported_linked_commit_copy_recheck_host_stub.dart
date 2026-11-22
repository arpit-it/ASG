// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import '../models/imported_linked_commit_copy_recheck_request.dart';
import '../models/imported_linked_commit_copy_recheck_observation.dart';
import 'imported_linked_commit_copy_recheck_host.dart';

ImportedLinkedCommitCopyRecheckHost
createImportedLinkedCommitCopyRecheckHost() =>
    UnsupportedImportedLinkedCommitCopyRecheckHost();

class UnsupportedImportedLinkedCommitCopyRecheckHost
    implements ImportedLinkedCommitCopyRecheckHost {
  @override
  bool get supported => false;
  @override
  bool get cleanupConfirmed => true;
  @override
  ImportedLinkedCommitCopyRecheckObservation? get lastObservation => null;
  @override
  Future<ImportedLinkedCommitCopyRecheckObservation> recheck(
    ImportedLinkedCommitCopyRecheckRequest request,
  ) async => throw StateError(
    'Original-copy recheck is unavailable on this platform.',
  );
  @override
  Future<void> cancel() async {}
  @override
  Future<void> dispose() async {}
}

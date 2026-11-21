// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import '../models/imported_workspace_inventory_observation.dart';
import 'imported_workspace_inventory_host.dart';

ImportedWorkspaceInventoryHost createImportedWorkspaceInventoryHost() =>
    UnsupportedImportedWorkspaceInventoryHost();

class UnsupportedImportedWorkspaceInventoryHost
    implements ImportedWorkspaceInventoryHost {
  @override
  bool get supported => false;
  @override
  bool get cleanupConfirmed => true;
  @override
  ImportedWorkspaceInventoryObservation? get lastObservation => null;
  @override
  Future<ImportedWorkspaceInventoryObservation> inspect(
    ImportedWorkspaceInventoryRequest request,
  ) async => throw StateError(
    'Scoped workspace inventory is unavailable on this platform.',
  );
  @override
  Future<void> cancel() async {}
  @override
  Future<void> dispose() async {}
}

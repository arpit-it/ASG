// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import '../models/imported_workspace_inventory_observation.dart';

abstract interface class ImportedWorkspaceInventoryHost {
  bool get supported;
  bool get cleanupConfirmed;
  ImportedWorkspaceInventoryObservation? get lastObservation;
  Future<ImportedWorkspaceInventoryObservation> inspect(
    ImportedWorkspaceInventoryRequest request,
  );
  Future<void> cancel();
  Future<void> dispose();
}

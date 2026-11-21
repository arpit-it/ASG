// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'imported_workspace_inventory_host.dart';
import 'imported_workspace_inventory_host_stub.dart'
    if (dart.library.io) 'imported_workspace_inventory_host_native.dart'
    as platform;

ImportedWorkspaceInventoryHost createImportedWorkspaceInventoryHost() =>
    platform.createImportedWorkspaceInventoryHost();

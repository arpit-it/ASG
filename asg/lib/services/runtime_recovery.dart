// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import '../models/runtime_setup.dart';

/// A saved form is not permission to execute an arbitrary interpreter.
/// The last successful managed launch has its own app-private record.
abstract interface class RuntimeRecovery {
  /// Compare the saved identity without requiring Python to be available.
  Future<RuntimeSetup?> identity(String model);

  /// Re-validate the executable immediately before an automatic launch.
  Future<RuntimeSetup?> trusted(String model);
  Future<void> remember(
    RuntimeSetup setup,
    String model,
    LoadedRuntimeDevice device,
  );
  Future<bool> portAvailable();
}

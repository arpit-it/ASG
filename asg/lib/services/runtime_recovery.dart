// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import '../models/runtime_setup.dart';

/// A saved fingerprint permits a later verification attempt only.
/// Checkpoint identity still constrains connections without one.
typedef RuntimeLaunchIdentity = ({RuntimeSetup setup, bool hasFingerprint});

/// A saved form is not permission to execute an arbitrary interpreter.
/// The last successful managed launch has its own app-private record.
abstract interface class RuntimeRecovery {
  /// Compare the saved identity without requiring Python to be available.
  Future<RuntimeLaunchIdentity?> identity(String model);

  /// Re-validate the executable immediately before an automatic launch.
  Future<RuntimeSetup?> trusted(String model);
  Future<void> remember(
    RuntimeSetup setup,
    String model,
    LoadedRuntimeDevice device,
  );
  Future<bool> portAvailable();
}

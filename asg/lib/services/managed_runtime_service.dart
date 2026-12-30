// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

/// Each authenticated observation is fresh, even on the same launch.
/// Only startup timeout accounting may compare [launch] across observations.
final class ManagedRuntimeObservation {
  ManagedRuntimeObservation(this.launch);

  final Object launch;
}

/// Optional lifecycle operations for a managed service that outlives the UI.
abstract interface class ManagedRuntimeService {
  /// Remember a verified peer's Stop until the next ownership check.
  /// Returns true only for a new observation. Does not grant control.
  Future<bool> observePeer();

  /// Restore control only after verifying a live, private service capability.
  Future<void> restoreOwnership();

  /// Only a detached service provides authenticated loading status.
  bool get serviceLoading;

  /// Opaque observation for retiring controls on loss or replacement.
  Object? get serviceIdentity;

  /// Deliberate Stop requests suppress recovery during this app session.
  Stream<void> get stopRequests;
}

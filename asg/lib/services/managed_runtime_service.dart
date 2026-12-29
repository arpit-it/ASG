// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

/// Optional lifecycle operations for a managed service that outlives the UI.
abstract interface class ManagedRuntimeService {
  /// Remember a verified peer's Stop until the next ownership check.
  /// Returns true only for a new observation. Does not grant control.
  Future<bool> observePeer();

  /// Restore control only after verifying a live, private service capability.
  Future<void> restoreOwnership();

  /// Only a detached service provides authenticated loading status.
  bool get serviceLoading;

  /// Opaque identity for retiring controls when this worker exits.
  Object? get serviceIdentity;

  /// Deliberate Stop requests suppress recovery during this app session.
  Stream<void> get stopRequests;
}

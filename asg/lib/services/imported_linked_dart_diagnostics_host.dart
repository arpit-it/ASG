// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import '../models/imported_linked_dart_diagnostics.dart';

/// Owns one fixed linked SDK/diagnostic worker, never caller commands.
abstract interface class ImportedLinkedDartDiagnosticsHost {
  bool get supported;
  bool get analysisSupported;
  bool get cleanupConfirmed;
  Future<ImportedLinkedDartSdkReviewObservation> reviewSdk(
    ImportedLinkedDartSdkReviewRequest request,
  );
  Future<ImportedLinkedDartDiagnosticsObservation> diagnose(
    ImportedLinkedDartDiagnosticsRequest request,
  );
  Future<void> cancel();

  /// Reconcile only owned work; must not succeed with uncertain cleanup.
  Future<void> recover();
  Future<void> dispose();
}

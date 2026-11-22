// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import '../models/imported_linked_dart_diagnostics.dart';
import 'imported_linked_dart_diagnostics_host.dart';

ImportedLinkedDartDiagnosticsHost createImportedLinkedDartDiagnosticsHost() =>
    UnsupportedImportedLinkedDartDiagnosticsHost();

class UnsupportedImportedLinkedDartDiagnosticsHost
    implements ImportedLinkedDartDiagnosticsHost {
  @override
  bool get supported => false;
  @override
  bool get analysisSupported => false;
  @override
  bool get cleanupConfirmed => true;
  @override
  Future<ImportedLinkedDartSdkReviewObservation> reviewSdk(
    ImportedLinkedDartSdkReviewRequest request,
  ) async =>
      throw StateError('Linked SDK review is unavailable on this platform.');
  @override
  Future<ImportedLinkedDartDiagnosticsObservation> diagnose(
    ImportedLinkedDartDiagnosticsRequest request,
  ) async => throw StateError('Linked isolated diagnostics are unavailable.');
  @override
  Future<void> cancel() async {}
  @override
  Future<void> recover() async {}
  @override
  Future<void> dispose() async {}
}

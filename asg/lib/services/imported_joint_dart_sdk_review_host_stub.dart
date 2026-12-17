// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import '../models/imported_joint_dart_sdk_review.dart';
import 'imported_joint_dart_sdk_review_host.dart';

ImportedJointDartSdkReviewHost createImportedJointDartSdkReviewHost() =>
    UnsupportedImportedJointDartSdkReviewHost();

class UnsupportedImportedJointDartSdkReviewHost
    implements ImportedJointDartSdkReviewHost {
  @override
  bool get supported => false;
  @override
  bool get cleanupConfirmed => true;
  @override
  ImportedJointDartSdkReviewObservation? get lastObservation => null;
  @override
  Future<ImportedJointDartSdkReviewObservation> reviewSdk(
    ImportedJointDartSdkReviewRequest request,
  ) async => throw StateError(
    'Proposed-copy comparison is unavailable on this platform.',
  );
  @override
  Future<void> cancel() async {}
  @override
  Future<void> dispose() async {}
}

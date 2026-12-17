// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import '../models/imported_joint_dart_sdk_review.dart';

abstract interface class ImportedJointDartSdkReviewHost {
  bool get supported;
  bool get cleanupConfirmed;
  ImportedJointDartSdkReviewObservation? get lastObservation;
  Future<ImportedJointDartSdkReviewObservation> reviewSdk(
    ImportedJointDartSdkReviewRequest request,
  );
  Future<void> cancel();
  Future<void> dispose();
}

// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'imported_joint_dart_sdk_review_host.dart';
import 'imported_joint_dart_sdk_review_host_stub.dart'
    if (dart.library.io) 'imported_joint_dart_sdk_review_host_native.dart'
    as platform;

ImportedJointDartSdkReviewHost createImportedJointDartSdkReviewHost() =>
    platform.createImportedJointDartSdkReviewHost();

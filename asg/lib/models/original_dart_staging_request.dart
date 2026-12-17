// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'imported_linked_dart_diagnostics.dart';
import 'imported_joint_dart_diagnostics.dart';

enum OriginalDartStagingDomain { linked, jointSourceOnly }

/// Immutable protected labels only, never original directory ownership.
final class OriginalDartStagingScope {
  OriginalDartStagingScope({
    required List<String> protectedRoots,
    required this.originalDestination,
    required this.proposedDestination,
    required this.sdkRoot,
  }) : protectedRoots = List.unmodifiable(protectedRoots);
  final List<String> protectedRoots;
  final String originalDestination, proposedDestination, sdkRoot;
}

/// Closed request data for pure launch labels. No issuer, epoch, FD or consent.
sealed class OriginalDartStagingRequest {
  const OriginalDartStagingRequest();
  factory OriginalDartStagingRequest.linked(
    ImportedLinkedDartDiagnosticsRequest request,
  ) = LinkedDartStagingRequest;
  factory OriginalDartStagingRequest.joint(
    ImportedJointDartDiagnosticsRequest request,
  ) = JointDartStagingRequest;
  OriginalDartStagingDomain get domain;
  String get requestJson;
  String get digest;
  String get python;
  String get diagnosticsProfile;
  bool get hasCapturedSupport;
  OriginalDartStagingScope get scope;
  bool get authorizesRead => false;
  bool get authorizesExecution => false;
  bool get establishesOwnership => false;
}

final class LinkedDartStagingRequest extends OriginalDartStagingRequest {
  const LinkedDartStagingRequest(this.request);
  final ImportedLinkedDartDiagnosticsRequest request;
  @override
  OriginalDartStagingDomain get domain => OriginalDartStagingDomain.linked;
  @override
  String get requestJson => request.requestJson;
  @override
  String get digest => request.digest;
  @override
  String get python => request.python;
  @override
  String get diagnosticsProfile => request.diagnosticsProfile;
  @override
  bool get hasCapturedSupport => request.supportManifest != null;
  @override
  OriginalDartStagingScope get scope => OriginalDartStagingScope(
    protectedRoots: request.comparison.protectedRoots,
    originalDestination: request.comparison.originalDestination,
    proposedDestination: request.comparison.proposedDestination,
    sdkRoot: request.sdkReviewRequest.sdkRoot,
  );
}

final class JointDartStagingRequest extends OriginalDartStagingRequest {
  const JointDartStagingRequest(this.request);
  final ImportedJointDartDiagnosticsRequest request;
  @override
  OriginalDartStagingDomain get domain =>
      OriginalDartStagingDomain.jointSourceOnly;
  @override
  String get requestJson => request.requestJson;
  @override
  String get digest => request.digest;
  @override
  String get python => request.python;
  @override
  String get diagnosticsProfile => request.diagnosticsProfile;
  @override
  bool get hasCapturedSupport => false;
  @override
  OriginalDartStagingScope get scope => OriginalDartStagingScope(
    protectedRoots: request.comparison.protectedRoots,
    originalDestination: request.comparison.originalDestination,
    proposedDestination: request.comparison.proposedDestination,
    sdkRoot: request.sdkReviewRequest.sdkRoot,
  );
}

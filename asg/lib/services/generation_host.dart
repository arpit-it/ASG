// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import '../models/app_definition.dart';
import '../models/candidate_verification_run.dart';
import '../models/candidate_operation_receipt.dart';
import '../models/candidate_launch_observation.dart';
import '../models/generation_capabilities.dart';
import '../models/generation_toolchain.dart';
import '../models/project.dart';
import '../models/source_generation.dart';

typedef GenerationProgress = Future<void> Function(GeneratedProject project);

abstract interface class GenerationHost {
  bool get supported;
  Future<GeneratedProject> generate({
    required StudioProject project,
    required AppDefinition definition,
    required String parent,
    required String name,
    required String sdk,
    required String python,
    // Synchronous guard immediately before each filesystem mutation.
    // An already dispatched filesystem operation may finish.
    void Function()? authorizeWrite,
  });

  /// Resume preserves a confirmed successful prefix and refuses uncertain
  /// dispatches. The default explicit retry restarts the complete fixed graph.
  Future<GeneratedProject> verify(
    GeneratedProject project,
    GenerationProgress progress, {
    bool resume = false,
  });

  /// Requests termination of verification; completion is reported via progress.
  void cancelVerification();
  Future<Uri> startPreview(GeneratedProject project);
  Future<void> openPreview(Uri uri);
  Future<void> stopPreview();
  Future<void> dispose();
}

/// Optional operation restriction, separate from broad starter support and reports.
/// An affirmative value is necessary, never permission: approval, source and
/// runtime confinement checks still apply. Legacy hosts retain their own checks.
abstract interface class CandidateVerificationSupport {
  bool get confinedVerificationSupported;
}

/// Optional reporting contract; unknown integrations do not inherit capabilities.
abstract interface class GenerationCapabilitySource {
  GenerationCapabilities get capabilities;
}

/// Optional read-only inspection; does not enable any generation operation.
abstract interface class GenerationToolchainSource {
  Future<GenerationToolchain> inspectToolchain(String sdk, String python);
}

/// Optional confined helper evidence; it never reconciles or replays saved work.
abstract interface class CandidateReceiptHost {
  Future<void> prepareCandidateReceipts(
    CandidateVerificationRun run,
    void Function() authorize,
  );
  Future<List<CandidateOperationReceipt>> readCandidateReceipts(
    CandidateVerificationRun run,
  );
}

/// Optional historical process-creation facts, independent from completion.
abstract interface class CandidateLaunchObservationHost {
  Future<List<CandidateLaunchObservation>> readCandidateLaunchObservations(
    CandidateVerificationRun run, {
    void Function()? checkCurrent,
  });
}

/// Optional read-only source inspection. It must not prepare or execute tools.
abstract interface class CandidateSourceInspectionHost {
  Future<void> checkSources(GeneratedProject project);
}

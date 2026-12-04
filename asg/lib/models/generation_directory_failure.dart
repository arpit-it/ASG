// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

/// Retained creation location and uncertainty, never process-cleanup proof.
final class GenerationDirectoryFailure extends StateError {
  GenerationDirectoryFailure(this.destination, {required this.unsettled})
    : super(unsettled ? pendingGuidance : refusedGuidance);
  final String destination;
  final bool unsettled;

  static const pendingGuidance =
      'Folder creation has not settled. Already-dispatched creation may still '
      'finish. Inspect the original selected destination before retrying; '
      'nothing was removed.';
  static const refusedGuidance =
      'Folder preparation did not finish. Inspect the selected destination '
      'and choose an unused folder before retrying; nothing was removed.';
  String get guidance => unsettled ? pendingGuidance : refusedGuidance;

  @override
  String toString() => guidance;
}

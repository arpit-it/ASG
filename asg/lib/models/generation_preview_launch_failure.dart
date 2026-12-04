// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

final class GenerationPreviewLaunchFailure implements Exception {
  const GenerationPreviewLaunchFailure(this.uri, {required this.unsettled});
  final Uri uri;
  final bool unsettled;
  String get guidance =>
      'Browser launcher did not complete. An already-dispatched browser request cannot be recalled; saved output is preserved.';
  @override
  String toString() => guidance;
}

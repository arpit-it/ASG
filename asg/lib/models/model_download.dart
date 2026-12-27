// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'dart:convert';

import 'structured_proposal_json.dart';

enum DownloadPhase {
  idle,
  starting,
  downloading,
  pausing,
  paused,
  stopping,
  stopped,
  failed,
  complete,
}

class ModelDownloadProgress {
  static const missingDependency =
      'Selected Python needs huggingface_hub. Choose an existing MLX environment or install it in your selected environment.';
  static const invalidCheckpointMetadata =
      'Checkpoint metadata is invalid. Choose a complete model or another revision. Any partial files are unchanged.';
  static const missingResumeFolder =
      'The partial download folder was not found. Check the Download parent folder '
      'and repository before resuming. To start a new download, select Download model & validate.';
  static const invalidParent =
      'Choose an existing directory in Download parent folder, then try again.';
  static const destinationExists =
      'Download destination already exists. Use Local files to inspect an existing model folder, '
      'or choose another Download parent folder. Existing files are unchanged.';
  static const transferFailure =
      'Download failed. Check Python dependencies, network and destination. Resume retains matching partial files.';

  // Only built-in guidance may cross from a host into setup diagnostics.
  const ModelDownloadProgress({
    this.phase = DownloadPhase.idle,
    this.bytes = 0,
    this.total,
    this.bytesPerSecond = 0,
    String? problem,
  }) : problem =
           problem == null ||
               problem == missingDependency ||
               problem == invalidCheckpointMetadata ||
               problem == invalidParent ||
               problem == destinationExists ||
               problem == missingResumeFolder
           ? problem
           : transferFailure;
  final DownloadPhase phase;
  final int bytes;
  final int? total;
  final double bytesPerSecond;
  final String? problem;
  bool get canInterrupt =>
      phase == DownloadPhase.starting || phase == DownloadPhase.downloading;
  bool get active => [
    DownloadPhase.starting,
    DownloadPhase.downloading,
    DownloadPhase.pausing,
    DownloadPhase.stopping,
  ].contains(phase);
  double? get fraction =>
      total == null || total == 0 ? null : (bytes / total!).clamp(0, 1);
  ModelDownloadProgress withPhase(DownloadPhase value, {String? problem}) =>
      ModelDownloadProgress(
        phase: value,
        bytes: bytes,
        total: total,
        problem: problem,
      );

  /// Only a small numeric protocol reaches the UI. Never forward child text.
  static ModelDownloadProgress? parse(String line) {
    if (line.length > 1024) return null;
    try {
      final data = jsonDecode(line);
      rejectDuplicateJsonMembers(line);
      if (data is! Map ||
          data['v'] is! int ||
          data['v'] != 1 ||
          data['event'] != 'progress') {
        return null;
      }
      final bytes = data['bytes'], total = data['total'], speed = data['speed'];
      if (bytes is! int ||
          bytes < 0 ||
          bytes > 1 << 53 ||
          (total != null &&
              (total is! int || total < bytes || total > 1 << 53)) ||
          speed is! num ||
          !speed.isFinite ||
          speed < 0 ||
          speed > 1e13) {
        return null;
      }
      return ModelDownloadProgress(
        phase: DownloadPhase.downloading,
        bytes: bytes,
        total: total as int?,
        bytesPerSecond: speed.toDouble(),
      );
    } catch (_) {
      return null;
    }
  }
}

class InvalidDownloadParent extends FormatException {
  const InvalidDownloadParent() : super(ModelDownloadProgress.invalidParent);
}

class DownloadDestinationExists implements Exception {
  const DownloadDestinationExists();
}

class DownloadInterrupted implements Exception {
  const DownloadInterrupted();
}

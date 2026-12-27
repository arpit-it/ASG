// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'package:flutter/material.dart';

import '../models/model_download.dart';

class ModelDownloadPanel extends StatelessWidget {
  const ModelDownloadPanel({
    super.key,
    required this.progress,
    required this.busy,
    required this.onPause,
    required this.onResume,
    required this.onStop,
  });
  final ModelDownloadProgress progress;
  final bool busy;
  final VoidCallback onPause, onStop;
  final VoidCallback? onResume;
  static String size(num bytes) {
    const units = ['B', 'KiB', 'MiB', 'GiB', 'TiB'];
    var value = bytes.toDouble(), unit = 0;
    while (value >= 1024 && unit < units.length - 1) {
      value /= 1024;
      unit++;
    }
    return '${value.toStringAsFixed(unit == 0 ? 0 : 1)} ${units[unit]}';
  }

  @override
  Widget build(BuildContext context) {
    final active = progress.active;
    final canInterrupt = progress.canInterrupt;
    // Byte callbacks can reach the total before file verification finishes.
    final fraction = progress.phase == DownloadPhase.complete
        ? progress.fraction
        : progress.fraction?.clamp(0.0, 0.999);
    final percent = fraction == null
        ? null
        : '${(fraction * 100).toStringAsFixed(1)}%';
    final status = switch (progress.phase) {
      DownloadPhase.idle =>
        'Ready to start a new download or resume an ASG partial download.',
      DownloadPhase.starting => 'Connecting and checking artifact sizes…',
      DownloadPhase.downloading => 'Downloading model artifacts',
      DownloadPhase.pausing => 'Pausing download…',
      DownloadPhase.paused => 'Download paused',
      DownloadPhase.stopping => 'Stopping download…',
      DownloadPhase.stopped => 'Download stopped',
      DownloadPhase.failed => 'Download failed',
      DownloadPhase.complete =>
        'Transfer complete — checkpoint validation follows',
    };
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(status, key: const ValueKey('download-status')),
          if (progress.phase != DownloadPhase.idle) ...[
            const SizedBox(height: 8),
            LinearProgressIndicator(
              value: fraction ?? (active ? null : 0),
              semanticsLabel: 'Model download progress',
              semanticsValue: percent,
            ),
            const SizedBox(height: 8),
            Text(
              '${size(progress.bytes)} / ${progress.total == null ? 'unknown size' : size(progress.total!)}${percent == null ? '' : ' · $percent'}',
            ),
            Text(
              progress.phase == DownloadPhase.downloading
                  ? '${size(progress.bytesPerSecond)}/s'
                  : active
                  ? 'Speed: calculating…'
                  : 'Speed: —',
            ),
          ],
          if (progress.problem != null) Text(progress.problem!),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              OutlinedButton.icon(
                onPressed: canInterrupt ? onPause : null,
                icon: const Icon(Icons.pause),
                label: const Text('Pause download'),
              ),
              OutlinedButton.icon(
                onPressed: !busy && !active ? onResume : null,
                icon: const Icon(Icons.play_arrow),
                label: const Text('Resume download'),
              ),
              OutlinedButton.icon(
                onPressed: canInterrupt ? onStop : null,
                icon: const Icon(Icons.stop),
                label: const Text('Stop download'),
              ),
            ],
          ),
          const Text(
            'Pause and Stop keep any partial files. Resume requires a partial download with the same Hugging Face repository, pinned revision and destination. Leaving setup stops an active transfer. Inference is unchanged.',
          ),
        ],
      ),
    );
  }
}

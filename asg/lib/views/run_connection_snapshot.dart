// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'package:flutter/material.dart';

import '../models/model_connection_preset.dart';

/// Keeps the selected session destination visible before the panel is opened.
class RunConnectionSnapshot extends StatelessWidget {
  const RunConnectionSnapshot({
    super.key,
    required this.selection,
    required this.presets,
    required this.use,
  });

  final ModelConnectionPreset? selection;
  final List<ModelConnectionPreset>? presets;
  final RunConnectionUse use;

  @override
  Widget build(BuildContext context) {
    final selected = selection;
    if (selected == null) return const Text('Global model settings');
    final status = selected.compareRunPresets(presets, use: use);
    if (status == ConnectionPresetMatch.invalidSelection) {
      return const Text(
        'Could not read this connection. Review the selection before sending.',
      );
    }
    final config = selected.config;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text('Selected: ${selected.name} · ${config.model}'),
        Text('Session server ${config.endpoint.origin}'),
        if (use == RunConnectionUse.prototype && config.disablePrototypeEdits)
          const Text(
            'Model edits are disabled for this selection. Built-in actions remain available.',
          ),
        if (status == ConnectionPresetMatch.changed)
          const Text(
            'The last loaded preset differs. Select it again to use its settings.',
          ),
        if (status == ConnectionPresetMatch.missing)
          const Text(
            'This preset is missing from the last loaded list. Choose another preset or global settings to switch.',
          ),
        if (status == ConnectionPresetMatch.unavailable)
          const Text(
            'Could not compare saved presets. Refresh the list to try again.',
          ),
      ],
    );
  }
}

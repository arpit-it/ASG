// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'package:flutter/material.dart';

import '../models/model_connection_preset.dart';

/// Describes the retained request settings without probing the server.
class ChatConnectionSnapshot extends StatelessWidget {
  const ChatConnectionSnapshot({
    super.key,
    required this.selection,
    required this.presets,
  });

  final ModelConnectionPreset selection;
  final List<ModelConnectionPreset>? presets;

  @override
  Widget build(BuildContext context) {
    final guidance = switch (selection.compareChatPresets(presets)) {
      ChatPresetMatch.matching =>
        'This chat keeps these settings even if the preset changes.',
      ChatPresetMatch.changed =>
        'The last loaded preset with this name differs. This chat keeps its '
            'earlier settings. Choose the preset again to use the loaded settings.',
      ChatPresetMatch.missing =>
        'This preset is missing from the last loaded list. This chat keeps '
            'its connection. Choose another preset or global settings to switch.',
      ChatPresetMatch.unavailable =>
        'Could not compare saved presets. This chat keeps its connection. '
            'Refresh saved connection presets to try again.',
      ChatPresetMatch.invalidSelection => null,
    };
    if (guidance == null) {
      return const Text(
        'Could not read this chat’s connection. Review the selection before sending.',
      );
    }
    final config = selection.config;
    return Text(
      'Requested model: ${config.model} · ${config.checkpointChat ? "remaining checkpoint context" : "output ceiling ${config.chatOutputTokens} tokens"}. Chat server ${config.endpoint.origin}. '
      '$guidance',
    );
  }
}

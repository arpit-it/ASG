// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../models/model_profile_notes.dart';

class ModelProfileNotesFields extends StatelessWidget {
  const ModelProfileNotesFields({
    super.key,
    required this.fields,
    required this.chatOutputTokens,
    required this.enabled,
  });
  final List<TextEditingController> fields;
  final bool enabled;
  final int chatOutputTokens;
  static const labels = [
    'Model revision note',
    'License note',
    'Architecture note',
    'Quantization note',
    'Backend note',
    'Declared context tokens',
  ];

  @override
  Widget build(BuildContext context) => ExpansionTile(
    title: const Text('Unverified model profile notes'),
    subtitle: const Text('Saved with connection presets only'),
    children: [
      const Text(ModelProfileNotes.guidance),
      for (var i = 0; i < labels.length; i++)
        TextField(
          key: ValueKey(labels[i]),
          controller: fields[i],
          enabled: enabled,
          maxLength: i == 5 ? 7 : 256,
          // Keep overlong input intact for validation and correction.
          maxLengthEnforcement: MaxLengthEnforcement.none,
          keyboardType: i == 5 ? TextInputType.number : TextInputType.text,
          decoration: InputDecoration(labelText: labels[i]),
        ),
      ValueListenableBuilder<TextEditingValue>(
        valueListenable: fields[5],
        builder: (context, draft, _) {
          final limit = ModelProfileNotes.parseContextDraft(draft.text);
          if (limit == null || limit > chatOutputTokens) {
            return const SizedBox.shrink();
          }
          return Semantics(
            liveRegion: true,
            child: Text(
              limit < 1
                  ? 'Enter a whole number from 1 to ${ModelProfileNotes.maxContextTokens} or leave this field blank.'
                  : 'Reserving $chatOutputTokens chat output tokens leaves no room for a prompt within your declared context. Check the declaration or lower the chat limit.',
            ),
          );
        },
      ),
    ],
  );
}

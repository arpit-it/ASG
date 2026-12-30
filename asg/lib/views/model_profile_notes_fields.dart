// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'package:flutter/material.dart';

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
  final int? chatOutputTokens;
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
          keyboardType: i == 5 ? TextInputType.number : TextInputType.text,
          decoration: InputDecoration(
            labelText: labels[i],
            counter: PresetLengthCounter(
              controller: fields[i],
              limit: i == 5 ? 7 : 256,
            ),
          ),
        ),
      ValueListenableBuilder<TextEditingValue>(
        valueListenable: fields[5],
        builder: (context, draft, _) {
          final limit = ModelProfileNotes.parseContextDraft(draft.text);
          final output = chatOutputTokens;
          if (limit == null ||
              (limit > 0 && (output == null || limit > output))) {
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

/// Match the trimmed UTF-16 length used on save without truncating the draft.
class PresetLengthCounter extends StatelessWidget {
  const PresetLengthCounter({
    super.key,
    required this.controller,
    required this.limit,
  });
  final TextEditingController controller;
  final int limit;

  @override
  Widget build(BuildContext context) =>
      ValueListenableBuilder<TextEditingValue>(
        valueListenable: controller,
        builder: (context, draft, _) {
          final length = draft.text.trim().length;
          final count = '$length/$limit';
          final over = length > limit;
          return Text(
            over ? 'Over limit ($count)' : count,
            semanticsLabel:
                '$length of $limit UTF-16 units${over ? ', over limit' : ''}',
            style: over
                ? TextStyle(color: Theme.of(context).colorScheme.error)
                : null,
          );
        },
      );
}

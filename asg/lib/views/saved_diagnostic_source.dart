// SPDX-License-Identifier: MPL-2.0
// Copyright 2027 Arpit Sinha
import 'package:flutter/material.dart';

import '../models/saved_linked_dart_observation.dart';

/// Show the saved replacement identity even when the open comparison changed.
class SavedDiagnosticSource extends StatelessWidget {
  const SavedDiagnosticSource({super.key, required this.saved});

  final SavedLinkedDartObservation saved;

  @override
  Widget build(BuildContext context) {
    final source = saved.request.comparison;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SelectableText('Saved file: ${source.selectedPath}'),
        SelectableText('Source commit: ${source.commit}'),
        SelectableText('Edited file SHA-256: ${source.afterHash}'),
      ],
    );
  }
}

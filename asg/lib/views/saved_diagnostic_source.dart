// SPDX-License-Identifier: MPL-2.0
// Copyright 2027 Arpit Sinha
import 'package:flutter/material.dart';

import '../models/imported_linked_dart_diagnostics.dart';
import '../models/saved_linked_dart_observation.dart';

/// URI findings in isolated analysis may depend on unavailable project inputs.
class DiagnosticScopeNotice extends StatelessWidget {
  const DiagnosticScopeNotice({super.key, required this.observation});

  final ImportedLinkedDartDiagnosticsObservation observation;

  @override
  Widget build(BuildContext context) {
    if (observation.status != ImportedLinkedDartDiagnosticsStatus.incomplete) {
      return const SizedBox.shrink();
    }
    return const Text(
      'Incomplete analysis. The isolated check reported a URI problem. '
      'It may lack packages or settings available in the project. '
      'Check the full project before changing imports.',
    );
  }
}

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

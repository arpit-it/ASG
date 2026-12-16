// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import '../models/saved_diagnostics_advisory_context.dart';
import '../models/saved_linked_dart_observation.dart';
import '../models/imported_advisory_record.dart';
import '../models/imported_advisory_request.dart';
import '../models/imported_repository_context.dart';
import '../models/project_inspection.dart';
import 'imported_advisory_store.dart';
import 'saved_linked_dart_observation_store.dart';

/// Adds the exact saved observation to every existing advisory authorization.
class SavedDiagnosticsAdvisoryStore extends ImportedAdvisoryStore {
  SavedDiagnosticsAdvisoryStore(super.records, this.saved);
  final SavedLinkedDartObservation saved;
  @override
  ({ImportedAdvisoryRequest request, Map<String, String?> inputs}) prepare(
    ProjectInspection inspection,
    ImportedRepositoryContext context,
    String question,
    ImportedAdvisoryRecord? expected,
  ) {
    final key = SavedLinkedDartObservationStore.key(saved.root);
    final raw = records.getString(key);
    if (context is! SavedDiagnosticsAdvisoryContext ||
        context.saved.recordJson != saved.recordJson ||
        raw != saved.recordJson) {
      throw StateError('Saved diagnostic observation changed. Reopen it.');
    }
    final selected = super.prepare(inspection, context, question, expected);
    final inputs = Map<String, String?>.unmodifiable({
      ...selected.inputs,
      key: raw,
    });
    requireInputs(inputs);
    return (request: selected.request, inputs: inputs);
  }
}

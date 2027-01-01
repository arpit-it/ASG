// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import '../models/advisory_plan_draft_selection.dart';
import '../models/imported_advisory_record.dart';
import '../models/project_inspection.dart';
import '../models/imported_plan.dart';
import '../models/saved_diagnostics_advisory_context.dart';
import 'record_storage.dart';
import 'imported_advisory_store.dart';
import 'imported_plan_store.dart';
import 'imported_linked_commit_source_store.dart';
import 'inspected_folder_store.dart';
import 'requirements_store.dart';
import 'saved_linked_dart_observation_store.dart';

/// Selects latest saved original source separately from historical advice.
class AdvisoryPlanDraftStore {
  AdvisoryPlanDraftStore(this.records, {this.restoreDiagnostic = false});
  final RecordStorage records;
  final bool restoreDiagnostic;

  // Historical advice can outlive its observation. Only show provenance
  // that reproduces the context of this exact answer.
  Future<SavedDiagnosticsAdvisoryContext?> _matchingDiagnostic(
    ImportedAdvisoryRecord answer,
  ) async {
    try {
      final saved = await SavedLinkedDartObservationStore(records)
          .reload(answer.root);
      if (saved == null) return null;
      final context = SavedDiagnosticsAdvisoryContext(saved);
      return context.digest == answer.contextDigest ? context : null;
    } catch (_) {
      // Missing or unreadable optional history cannot identify this answer.
      return null;
    }
  }

  Future<AdvisoryPlanDraftSelection> prepare(
    ProjectInspection inspection,
    ImportedAdvisoryRecord expectedAnswer,
    void Function() alive,
  ) async {
    alive();
    final source = ImportedLinkedCommitSourceStore(records);
    final root = inspection.root;
    final answerRaw = records.getString(ImportedAdvisoryStore.key(root));
    if (expectedAnswer.root != root ||
        answerRaw == null ||
        ImportedAdvisoryRecord.decode(answerRaw).encode() !=
            expectedAnswer.encode()) {
      throw StateError(
        'Saved advisory answer changed. Reload before reviewing.',
      );
    }
    SavedDiagnosticsAdvisoryContext? diagnostic;
    if (restoreDiagnostic) {
      diagnostic = await _matchingDiagnostic(expectedAnswer);
      alive();
    }
    // A new review can recover from another window replacing the original.
    // Saving still uses only the snapshot that was explicitly reviewed.
    final pendingSource = source.refresh(root);
    if (pendingSource != null) {
      await pendingSource;
      alive();
    }
    final inputs = {
      // Verify the displayed answer in the same durable read as its source.
      // Another window can replace it without changing our cached record.
      ImportedAdvisoryStore.key(root): answerRaw,
      if (diagnostic != null)
        SavedLinkedDartObservationStore.key(root): diagnostic.saved.recordJson,
      for (final key in [
        ImportedLinkedCommitSourceStore.runtimeKey,
        InspectedFolderStore.key,
        ImportedLinkedCommitSourceStore.key(root),
      ])
        key: records.getString(key),
    };
    final latest = source.history(root)?.latest;
    if (latest == null) {
      throw StateError('Select an observed original source first.');
    }
    final selected = source.readPlanning(
      source: latest,
      inspection: inspection,
      expectedInputs: inputs,
    );
    final plans = ImportedPlanStore(
      records,
      capturedLinkedCommit: selected.context,
    );
    // Refresh only when preparing a new review. Saving must still compare
    // against the exact plan shown when consent was requested.
    final pending = plans.refresh(root);
    if (pending != null) {
      await pending;
      alive();
    }
    await source.verifyPlanning(selected, alive);
    alive();
    final previousRaw = records.getString(ImportedPlanStore.key(root));
    final previous = plans.load(root);
    if (records.getString(ImportedAdvisoryStore.key(root)) != answerRaw) {
      throw StateError('Answer changed.');
    }
    return AdvisoryPlanDraftSelection(
      diagnostic: diagnostic,
      answerRaw: answerRaw,
      sourceHistoryRaw: inputs[ImportedLinkedCommitSourceStore.key(root)],
      runtimeRaw: inputs[ImportedLinkedCommitSourceStore.runtimeKey],
      foldersRaw: inputs[InspectedFolderStore.key],
      requirementsRaw:
          selected.inputs[RequirementsStore.key(
            InspectedFolderStore.workspaceId(root),
          )],
      previousPlanRaw: previousRaw,
      source: selected.context,
      inspection: selected.inspection,
      previous: previous,
    );
  }

  Future<ImportedPlan> save(
    AdvisoryPlanDraftSelection selected,
    void Function() alive,
  ) => ImportedPlanStore(records, capturedLinkedCommit: selected.source).save(
    selected.inspection,
    selected.previous,
    selected.text,
    approved: false,
    advisoryDraft: selected,
    authorize: alive,
  );
}

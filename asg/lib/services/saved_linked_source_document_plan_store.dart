// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:convert';

import '../models/advisory_plan_draft_selection.dart';
import '../models/imported_plan.dart';
import '../models/project_inspection.dart';
import '../models/saved_linked_source_document_context.dart';
import 'imported_linked_commit_source_store.dart';
import 'imported_plan_store.dart';
import 'inspected_folder_store.dart';
import 'public_git_ref_selection_store.dart';
import 'record_storage.dart';
import 'requirements_store.dart';
import 'saved_linked_source_document_advisory_store.dart';

/// Original joint-review owner, never a serialized consent or generic predicate.
abstract interface class JointSourceDocumentPlanOwner {
  void requireJointPlanOwnership();
}

/// Atomic nonexecuting planning for one original source/document review.
class SavedLinkedSourceDocumentPlanStore extends ImportedPlanStore {
  SavedLinkedSourceDocumentPlanStore({required this.selection})
    : super(selection.records) {
    final root = selection.context.root;
    _inputs = Map.unmodifiable({
      InspectedFolderStore.key: records.getString(InspectedFolderStore.key),
      RequirementsStore.key(InspectedFolderStore.workspaceId(root)): records
          .getString(
            RequirementsStore.key(InspectedFolderStore.workspaceId(root)),
          ),
      ImportedLinkedCommitSourceStore.key(root): selection.source.historyRaw,
      ImportedLinkedCommitSourceStore.runtimeKey:
          selection.documents.runtimeRaw,
      if (selection.source.publicTarget case final target?)
        PublicGitRefSelectionStore.key(root): target.recordJson,
    });
    _acceptedPlan = records.getString(ImportedPlanStore.key(root));
  }
  final SavedLinkedSourceDocumentAdvisoryStore selection;
  late final Map<String, String?> _inputs;
  String? _acceptedPlan;
  JointSourceDocumentPlanOwner? _owner;
  bool _saving = false;
  void bindOwner(JointSourceDocumentPlanOwner owner) {
    if (_owner != null) throw StateError('Joint plan already has an owner.');
    _owner = owner;
  }

  @override
  SavedLinkedSourceDocumentContext get capturedContext => selection.context;

  void _require(ProjectInspection inspection, String? planRaw) {
    if (records is! ConditionalRecordStorage ||
        _owner == null ||
        inspection.root != selection.context.root) {
      throw StateError('Atomic original joint planning ownership is required.');
    }
    _owner!.requireJointPlanOwnership();
    selection.documents.requireCurrent(inspection, records);
    final root = inspection.root;
    if (!InspectedFolderStore(records).load().contains(root) ||
        !capturedContext.matchesPlanningInputs(
          inspection,
          RequirementsStore(records)
              .load(InspectedFolderStore.workspaceId(root)),
        ) ||
        _inputs.entries.any((e) => records.getString(e.key) != e.value) ||
        records.getString(ImportedPlanStore.key(root)) != planRaw) {
      throw StateError('Joint planning inputs changed. Review again.');
    }
    if (selection.source.publicTarget case final target?) {
      PublicGitRefSelectionStore(records, root).requireLocalSource(target);
    }
    selection.documents.requireCurrent(inspection, records);
    _owner!.requireJointPlanOwnership();
  }

  @override
  String context(ProjectInspection inspection) {
    _require(inspection, _acceptedPlan);
    return capturedContext.recordJson;
  }

  @override
  ImportedPlan? load(String root) {
    if (root != selection.context.root) {
      throw StateError('Joint plan root changed.');
    }
    _require(selection.inspection, _acceptedPlan);
    return super.load(root);
  }

  @override
  Future<ImportedPlan> save(
    ProjectInspection inspection,
    ImportedPlan? expected,
    String text, {
    required bool approved,
    void Function()? authorize,
    AdvisoryPlanDraftSelection? advisoryDraft,
  }) async {
    if (_saving || advisoryDraft != null) {
      throw StateError('Joint plan action unavailable.');
    }
    _saving = true;
    final source = ImportedLinkedCommitSourceStore(records);
    Object? lease;
    try {
      _require(inspection, _acceptedPlan);
      lease = source.acquire();
      ImportedPlan.validateText(text);
      final current = super.load(inspection.root);
      if (jsonEncode(current?.toJson()) != jsonEncode(expected?.toJson()) ||
          (approved &&
              (current == null ||
                  current.text != text ||
                  current.context != capturedContext.recordJson))) {
        throw StateError('Save the exact current joint draft before approval.');
      }
      final result = ImportedPlan(
        text: text,
        context: capturedContext.recordJson,
        approved: approved,
        recordedAt: DateTime.now().toUtc(),
      );
      final raw = jsonEncode(result.toJson());
      void check(String? planRaw) {
        authorize?.call();
        source.requireLease(lease!);
        _require(inspection, planRaw);
      }

      check(_acceptedPlan);
      await (records as ConditionalRecordStorage).commitRecords(
        expected: {
          ..._inputs,
          ImportedPlanStore.key(inspection.root): _acceptedPlan,
        },
        updates: {ImportedPlanStore.key(inspection.root): raw},
        authorize: () => check(_acceptedPlan),
      );
      check(raw);
      _acceptedPlan = raw;
      return result;
    } finally {
      if (lease != null) source.release(lease);
      _saving = false;
    }
  }
}

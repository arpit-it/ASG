// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'dart:convert';

import '../models/imported_plan.dart';
import '../models/advisory_plan_draft_selection.dart';
import 'imported_advisory_store.dart';
import '../models/structured_proposal_json.dart';
import '../models/imported_commit_context.dart';
import '../models/imported_linked_commit_context.dart';
import 'imported_linked_commit_source_store.dart';
import 'runtime_setup_store.dart';
import '../models/imported_document_context.dart';
import '../models/imported_source_context.dart';
import '../models/imported_repository_context.dart';
import '../models/project_inspection.dart';
import 'inspected_folder_store.dart';
import 'record_storage.dart';
import 'requirements_store.dart';

/// Captures the exact app-record inputs used to validate one plan save.
final class _PlanReads implements RecordStorage {
  _PlanReads(this.source);
  final RecordStorage source;
  final Map<String, String?> expected = {};
  @override
  String? getString(String key) {
    final value = source.getString(key);
    if (expected.containsKey(key) && expected[key] != value) {
      throw StateError('Planning inputs changed. Reopen review.');
    }
    expected[key] = value;
    return value;
  }

  void requireUnchanged() {
    if (expected.entries.any(
      (entry) => source.getString(entry.key) != entry.value,
    )) {
      throw StateError('Planning inputs changed. Reopen review.');
    }
  }

  @override
  Future<bool> setString(String key, String value) =>
      throw StateError('Planning input selection is read-only.');
}

class ImportedPlanStore {
  ImportedPlanStore(
    this.records, {
    this.capturedDocuments,
    this.capturedSource,
    this.capturedCommit,
    this.capturedLinkedCommit,
  }) {
    if ([
          capturedDocuments,
          capturedSource,
          capturedCommit,
          capturedLinkedCommit,
        ].where((v) => v != null).length >
        1) {
      throw ArgumentError('Choose one captured planning context.');
    }
  }
  final ImportedDocumentContext? capturedDocuments;
  final ImportedSourceContext? capturedSource;
  final ImportedCommitContext? capturedCommit;
  final ImportedLinkedCommitContext? capturedLinkedCommit;
  ImportedRepositoryContext? get capturedContext =>
      capturedLinkedCommit ??
      capturedCommit ??
      capturedSource ??
      capturedDocuments;
  final RecordStorage records;
  static final _writers = Expando<Set<String>>();
  static const prefix = 'studio.importedPlan.v1.';
  static String key(String root) =>
      '$prefix${InspectedFolderStore.workspaceId(root)}';

  Future<void>? refresh(String root) {
    final storage = records;
    return storage is ImportedPlanHistoryStorage
        ? storage.refreshImportedPlan(key(root))
        : null;
  }

  /// A linked Plan must be compared with the original from the same snapshot.
  /// Draft preparation selects its own original before refreshing just the Plan.
  Future<void>? refreshForReview(String root) {
    if (capturedLinkedCommit != null) {
      final pending = ImportedLinkedCommitSourceStore(records)
          .refresh(root, includePlan: true);
      if (pending != null) return pending;
    }
    return refresh(root);
  }

  // A shared session may already have replaced the displayed approval even
  // when the captured source and requirements are still identical.
  bool matchesSaved(String root, ImportedPlan expected) {
    final current = load(root);
    return current != null &&
        current.approved == expected.approved &&
        current.text == expected.text &&
        current.context == expected.context &&
        current.recordedAt.isAtSameMomentAs(expected.recordedAt);
  }

  String context(ProjectInspection inspection) {
    if (!InspectedFolderStore(records).load().contains(inspection.root)) {
      throw StateError('Save this folder reference before planning.');
    }
    final board = RequirementsStore(records)
        .load(InspectedFolderStore.workspaceId(inspection.root));
    board.validate();
    final linked = capturedLinkedCommit;
    if (linked != null) {
      final latest = ImportedLinkedCommitSourceStore(records)
          .history(inspection.root)
          ?.latest;
      if (latest == null ||
          !latest.observation.observed ||
          jsonEncode(latest.data) != jsonEncode(linked.sourceRecord.data) ||
          RuntimeSetupStore(records).load().python !=
              linked.sourceRecord.request.roots.python) {
        throw StateError(
          'Linked source history or runtime changed. Review again.',
        );
      }
    }
    final captured = capturedContext;
    if (captured != null) {
      if (!captured.matchesPlanningInputs(inspection, board)) {
        throw StateError(
          captured.includesSource
              ? 'Captured planning inputs changed. Review source and requirements again.'
              : 'Captured planning inputs changed. Review documents and requirements again.',
        );
      }
      return captured.recordJson;
    }
    return jsonEncode({
      'root': inspection.root,
      'package': inspection.packageName,
      'dartSdk': inspection.dartSdk,
      'runners': inspection.runners,
      'requirements': board.toJson(),
    });
  }

  ImportedPlan? load(String root) {
    final raw = records.getString(key(root));
    if (raw == null) return null;
    final decoded = jsonDecode(raw);
    rejectDuplicateJsonMembers(raw);
    return ImportedPlan.fromJson(decoded as Map<String, dynamic>);
  }

  Future<ImportedPlan> save(
    ProjectInspection inspection,
    ImportedPlan? expected,
    String text, {
    required bool approved,
    void Function()? authorize,
    AdvisoryPlanDraftSelection? advisoryDraft,
  }) async {
    final writers = _writers[records] ??= <String>{};
    if (!writers.add(inspection.root)) {
      throw StateError('Plan is being saved. Retry shortly.');
    }
    final source = capturedLinkedCommit == null
        ? null
        : ImportedLinkedCommitSourceStore(records);
    Object? sourceLease;
    try {
      sourceLease = source?.acquire();
      if (source != null && records is! ConditionalRecordStorage) {
        throw StateError(
          'Transactional storage is required for linked planning.',
        );
      }
      ImportedPlan.validateText(text);
      final reads = _PlanReads(records);
      if (advisoryDraft case final selected?) {
        if (approved ||
            text != selected.text ||
            capturedLinkedCommit?.recordJson != selected.source.recordJson ||
            inspection.root != selected.inspection.root) {
          throw StateError(
            'Review this exact advisory draft and original source again.',
          );
        }
        final root = inspection.root;
        final expectedInputs = {
          ImportedAdvisoryStore.key(root): selected.answerRaw,
          ImportedLinkedCommitSourceStore.key(root): selected.sourceHistoryRaw,
          ImportedLinkedCommitSourceStore.runtimeKey: selected.runtimeRaw,
          InspectedFolderStore.key: selected.foldersRaw,
          RequirementsStore.key(InspectedFolderStore.workspaceId(root)):
              selected.requirementsRaw,
          key(root): selected.previousPlanRaw,
        };
        for (final entry in expectedInputs.entries) {
          if (reads.getString(entry.key) != entry.value) {
            throw StateError('Advisory draft inputs changed. Reopen review.');
          }
        }
      }

      void check() {
        authorize?.call();
        if (sourceLease != null) source!.requireLease(sourceLease);
        reads.requireUnchanged();
      }

      final snapshot = ImportedPlanStore(
        reads,
        capturedDocuments: capturedDocuments,
        capturedSource: capturedSource,
        capturedCommit: capturedCommit,
        capturedLinkedCommit: capturedLinkedCommit,
      );
      final current = snapshot.load(inspection.root);
      if (jsonEncode(current?.toJson()) != jsonEncode(expected?.toJson())) {
        throw StateError('Plan changed. Reopen before saving.');
      }
      final currentContext = snapshot.context(inspection);
      check();
      if (approved &&
          (current == null ||
              current.text != text ||
              current.context != currentContext)) {
        throw StateError('Save a current draft before approving.');
      }
      final result = ImportedPlan(
        text: text,
        context: currentContext,
        approved: approved,
        recordedAt: DateTime.now().toUtc(),
      );
      final storage = records;
      final raw = jsonEncode(result.toJson());
      if (storage is ConditionalRecordStorage) {
        await storage.commitRecords(
          expected: Map<String, String?>.unmodifiable(reads.expected),
          updates: {key(inspection.root): raw},
          authorize: check,
        );
      } else {
        check();
        if (!await storage.setString(key(inspection.root), raw)) {
          throw StateError('Plan could not be saved. Retry the action.');
        }
      }
      return result;
    } finally {
      if (sourceLease != null) source!.release(sourceLease);
      writers.remove(inspection.root);
    }
  }
}

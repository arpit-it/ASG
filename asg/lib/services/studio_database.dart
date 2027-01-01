// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import '../models/imported_joint_commit_edit_record.dart';
import 'imported_joint_commit_edit_store.dart';
import '../models/imported_joint_commit_copy_record.dart';
import 'imported_joint_commit_copy_store.dart';
import '../models/imported_joint_commit_proposal_record.dart';
import 'imported_joint_commit_proposal_store.dart';

import 'public_git_ref_selection_store.dart';
import '../models/public_git_ref.dart';
import '../models/imported_index_read_journal.dart';
import '../models/imported_workfile_read_journal.dart';
import '../models/imported_head_index_read_journal.dart';
import 'imported_head_index_read_journal_store.dart';
import '../models/imported_workspace_inventory_read_journal.dart';
import 'imported_workspace_inventory_read_journal_store.dart';
import 'imported_workfile_read_journal_store.dart';
import 'imported_index_read_journal_store.dart';
import 'session_proposal_request_store.dart';
import '../models/html/html_approved_preview_attempt.dart';
import '../models/html/html_approved_preview_attempt_journal.dart';
import 'candidate_request_lineage_store.dart';
import '../models/candidate_request_lineage.dart';
import 'agent_task_decision_store.dart';
import '../models/agent_task_decision.dart';

import 'dart:convert';

import 'package:flutter/foundation.dart';

import '../models/imported_linked_commit_edit_record.dart';
import 'imported_linked_commit_edit_store.dart';

import '../models/agent_execution_checkpoint.dart';
import '../models/agent_session.dart';
import '../models/imported_plan.dart';
import 'imported_plan_store.dart';
import '../models/imported_linked_commit_source_history.dart';
import 'imported_linked_commit_source_store.dart';
import '../models/imported_source_proposal_record.dart';
import '../models/imported_commit_proposal_record.dart';
import '../models/imported_linked_commit_proposal_record.dart';
import 'imported_linked_commit_proposal_store.dart';
import '../models/imported_commit_copy_record.dart';
import '../models/imported_linked_commit_copy_record.dart';
import 'imported_linked_commit_copy_store.dart';
import '../models/imported_commit_edit_record.dart';
import 'imported_commit_edit_store.dart';
import 'imported_commit_copy_store.dart';
import 'imported_commit_proposal_store.dart';
import 'imported_source_proposal_store.dart';
import '../models/imported_advisory_record.dart';
import 'imported_advisory_store.dart';
import '../models/saved_dart_observation.dart';
import 'saved_dart_observation_store.dart';
import '../models/saved_linked_dart_observation.dart';
import 'saved_linked_dart_observation_store.dart';
import '../models/portable_project_archive.dart';

import '../models/repair_attempt.dart';
import '../models/selected_repair_request.dart';
import '../models/session_proposal_request.dart';
import 'selected_repair_request_store.dart';
import '../models/candidate_repair_lineage.dart';

import 'package:sembast/sembast.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/requirements_board.dart';
import '../models/candidate_verification_run.dart';
import '../models/project.dart';
import '../models/plan_approval.dart';
import '../models/source_generation.dart';
import 'application_store.dart';
import 'agent_task_history_store.dart';
import 'agent_session_publication_store.dart';
import 'candidate_reopen_context_store.dart';
import 'ask_store.dart';
import 'manual_check_observation_store.dart';
import 'named_check_observation_store.dart';
import 'portable_decision_store.dart';
import 'portable_revision_store.dart';
import 'source_generation_store.dart';
import 'conversation_store.dart';
import 'database_factory.dart';
import 'model_settings_store.dart';
import 'record_storage.dart';
import '../models/candidate_stop_request.dart';
import '../models/candidate_recovery_acknowledgement.dart';
import 'inspected_folder_store.dart';
import 'runtime_setup_store.dart';
import 'studio_store.dart';
import 'html/html_starter_store.dart';
import 'html/html_source_draft_store.dart';
import '../models/html/saved_reviewed_html.dart';
import '../models/html/html_reviewed_check_observation.dart';
import '../models/html/html_reviewed_plan_consent.dart';
import '../models/html/html_approved_preview_observation.dart';

/// One database/session per application isolate. Original preferences are retained.
class StudioDatabase
    implements
        SourceReadScope,
        SourceReviewHistoryStorage,
        JointReviewStorage,
        ModelSettingsRecoveryStorage,
        JointEditHistoryStorage,
        DiagnosticHistoryStorage,
        AskHistoryStorage,
        JointCopyHistoryStorage,
        ProjectChatHistoryStorage,
        AdvisoryHistoryStorage,
        ImportedPlanHistoryStorage,
        PublicBranchHistoryStorage,
        LinkedCommitSourceHistoryStorage,
        LinkedOriginalReviewStorage,
        JointProposalHistoryStorage,
        LinkedComparisonStorage,
        LinkedCopyStorage,
        OriginalComparisonStorage,
        OriginalCopyStorage,
        OriginalEditStorage,
        LinkedEditStorage,
        CopyReviewStorage {
  StudioDatabase._(this.database, this._values, this._recordErrors);
  final Database database;
  @override
  Object get sourceReadScope => database;
  final Map<String, String> _values;
  final Map<String, FormatException> _recordErrors;
  // At most one marker per reviewed original still present in this session.
  final _linkedOriginals = <String, Object>{};
  static final _records = StoreRef<String, String>('records');
  static final _metadata = StoreRef<String, int>('metadata');
  static Future<StudioDatabase>? _opening;

  static Future<StudioDatabase> open() => _opening ??= _openDefault();
  static Future<StudioDatabase> _openDefault() async {
    Database? db;
    try {
      db = await openStudioDatabase();
      return await migrate(db, await SharedPreferences.getInstance());
    } catch (_) {
      await db?.close();
      _opening = null;
      rethrow;
    }
  }

  /// Validation precedes a single transaction containing all records + marker.
  /// Existing DB values win on retries; no preference is deleted or rewritten.
  static Future<StudioDatabase> migrate(
    Database db,
    SharedPreferences legacy, {
    Future<void> Function()? beforeCommit,
  }) async {
    await db.transaction((txn) async {
      final marker = await _metadata.record('preferencesMigration').get(txn);
      if (marker != null && marker != 1) {
        throw const FormatException('Unsupported database migration version.');
      }
      if (marker == null) {
        final pending = <String, String>{};
        for (final key in legacy.getKeys().where(_isStudioKey)) {
          final value = legacy.get(key);
          if (value is! String) {
            throw FormatException('Invalid legacy record: $key');
          }
          await _validateForPersistence(key, value);
          pending[key] = value;
        }
        for (final entry in pending.entries) {
          final record = _records.record(entry.key);
          if (await record.get(txn) == null) await record.put(txn, entry.value);
        }
        for (final record in await _records.find(txn)) {
          await _validateForPersistence(record.key, record.value);
        }
        await _metadata.record('preferencesMigration').put(txn, 1);
        await beforeCommit?.call();
      }
    });
    final values = <String, String>{};
    final errors = <String, FormatException>{};
    for (final record in await _records.find(db)) {
      try {
        await _validateForPersistence(record.key, record.value);
      } catch (_) {
        if (record.key != ModelSettingsStore.activeKey &&
            !record.key.startsWith(ModelSettingsStore.recoveryPrefix) &&
            record.key != AskStore.key &&
            record.key != HtmlStarterStore.key &&
            !record.key.startsWith(HtmlSourceDraftStore.prefix) &&
            !record.key.startsWith(SavedReviewedHtml.prefix) &&
            !record.key.startsWith(HtmlReviewedCheckObservation.prefix) &&
            !record.key.startsWith(HtmlReviewedPlanConsent.prefix) &&
            !record.key.startsWith(HtmlApprovedPreviewObservation.prefix) &&
            !record.key.startsWith(HtmlApprovedPreviewAttempt.prefix) &&
            !record.key.startsWith(HtmlApprovedPreviewAttemptJournal.prefix) &&
            record.key != ModelSettingsStore.presetsKey &&
            !record.key.startsWith(ConversationStore.selectionPrefix) &&
            !record.key.startsWith('studio.historicalRevisions.v1.') &&
            !record.key.startsWith('studio.historicalDecision.v1.') &&
            !record.key.startsWith('studio.archive.v1.') &&
            record.key != InspectedFolderStore.key &&
            !record.key.startsWith('studio.application.v1.') &&
            !record.key.startsWith('studio.generation.v1.') &&
            !record.key.startsWith('studio.sourceCandidate.v1.') &&
            !record.key.startsWith('studio.candidateChecks.v1.') &&
            !record.key.startsWith('studio.candidateStop.v1.') &&
            !record.key.startsWith('studio.candidateRecovery.v1.') &&
            !record.key.startsWith('studio.agentExecution.v1.') &&
            !record.key.startsWith(AgentTaskDecision.prefix) &&
            !record.key.startsWith(AgentSession.prefix) &&
            !record.key.startsWith(AgentSessionCatalog.prefix) &&
            !record.key.startsWith(SessionProposalRequestStore.prefix) &&
            !record.key.startsWith(CandidateRequestLineage.prefix) &&
            !record.key.startsWith(SelectedRepairRequest.prefix) &&
            !record.key.startsWith(CandidateRepairLineage.prefix) &&
            !record.key.startsWith('studio.repairAttempts.v1.') &&
            !record.key.startsWith('studio.generationPrevious.v1.') &&
            !record.key.startsWith('studio.requirements.v1.') &&
            !record.key.startsWith('studio.manualChecks.v1.') &&
            !record.key.startsWith('studio.namedChecks.v1.') &&
            !record.key.startsWith(PublicGitRefSelectionStore.prefix) &&
            !record.key.startsWith(ImportedPlanStore.prefix) &&
            !record.key.startsWith(ImportedAdvisoryStore.prefix) &&
            !record.key.startsWith(SavedDartObservationStore.prefix) &&
            !record.key.startsWith(SavedLinkedDartObservationStore.prefix) &&
            !record.key.startsWith(ImportedSourceProposalStore.prefix) &&
            !record.key.startsWith(ImportedCommitProposalStore.prefix) &&
            !record.key.startsWith(ImportedLinkedCommitProposalStore.prefix) &&
            !record.key.startsWith(ImportedJointCommitProposalStore.prefix) &&
            !record.key.startsWith(ImportedCommitCopyStore.prefix) &&
            !record.key.startsWith(ImportedLinkedCommitCopyStore.prefix) &&
            !record.key.startsWith(ImportedJointCommitCopyStore.prefix) &&
            !record.key.startsWith(ImportedJointCommitEditStore.prefix) &&
            !record.key.startsWith(ImportedCommitEditStore.prefix) &&
            !record.key.startsWith(ImportedLinkedCommitEditStore.prefix) &&
            !record.key.startsWith(ImportedLinkedCommitSourceStore.prefix) &&
            !record.key.startsWith(ImportedIndexReadJournalStore.prefix) &&
            !record.key.startsWith(ImportedWorkfileReadJournalStore.prefix) &&
            !record.key.startsWith(ImportedHeadIndexReadJournalStore.prefix) &&
            !record.key.startsWith(
              ImportedWorkspaceInventoryReadJournalStore.prefix,
            ) &&
            !record.key.startsWith('studio.planApproval.v1.')) {
          rethrow;
        }
        // Preserve unreadable project content verbatim. Its repository will
        // surface this error on access, without blocking unrelated projects.
        errors[record.key] = FormatException(
          'Saved project record is unreadable: ${record.key}',
        );
      }
      values[record.key] = record.value;
    }
    return StudioDatabase._(db, values, errors);
  }

  static bool _isStudioKey(String key) =>
      const [
        'studio.projects.v1',
        'studio.localModel.v1',
        ModelSettingsStore.presetsKey,
        'studio.runtimeSetup.v1',
        'studio.lastProject.v1',
      ].contains(key) ||
      key.startsWith(ConversationStore.historyPrefix) ||
      key.startsWith('studio.requirements.v1.') ||
      key.startsWith('studio.planApproval.v1.') ||
      key.startsWith('studio.application.v1.');

  static void validate(String key, String value) {
    if (key.startsWith(ImportedHeadIndexReadJournalStore.prefix)) {
      final journal = ImportedHeadIndexReadJournal.decode(value);
      if (key !=
          '${ImportedHeadIndexReadJournalStore.prefix}${journal.workspaceId}') {
        throw const FormatException('Declared-object history key changed.');
      }
      return;
    }

    if (key.startsWith(ImportedWorkspaceInventoryReadJournalStore.prefix)) {
      final journal = ImportedWorkspaceInventoryReadJournal.decode(value);
      if (key !=
          '${ImportedWorkspaceInventoryReadJournalStore.prefix}${journal.workspaceId}') {
        throw const FormatException('Inventory history key changed.');
      }
      return;
    }

    if (key.startsWith(ImportedWorkfileReadJournalStore.prefix)) {
      final journal = ImportedWorkfileReadJournal.decode(value);
      if (key !=
          '${ImportedWorkfileReadJournalStore.prefix}${journal.workspaceId}') {
        throw const FormatException('Workfile history key changed.');
      }
      return;
    }

    if (key.startsWith(ImportedIndexReadJournalStore.prefix)) {
      final journal = ImportedIndexReadJournal.decode(value);
      if (key !=
          '${ImportedIndexReadJournalStore.prefix}${journal.workspaceId}') {
        throw const FormatException('Index-read history key changed.');
      }
      return;
    }

    if (key.startsWith(ModelSettingsStore.recoveryPrefix)) {
      ModelSettingsStore.validateRecoveryBackup(key, value);
      return;
    }
    if (key == 'studio.lastProject.v1') return;
    if (key.startsWith(HtmlApprovedPreviewAttemptJournal.prefix)) {
      final journal = HtmlApprovedPreviewAttemptJournal.decode(value);
      if (key !=
              '${HtmlApprovedPreviewAttemptJournal.prefix}${journal.projectId}' ||
          journal.attempts.isEmpty) {
        throw const FormatException('Approved attempt journal key mismatch.');
      }
      return;
    }
    if (key.startsWith(HtmlApprovedPreviewAttempt.prefix)) {
      final attempt = HtmlApprovedPreviewAttempt.decode(value);
      if (key != '${HtmlApprovedPreviewAttempt.prefix}${attempt.projectId}') {
        throw const FormatException('Approved attempt key mismatch.');
      }
      return;
    }
    if (key.startsWith(HtmlApprovedPreviewObservation.prefix)) {
      final observation = HtmlApprovedPreviewObservation.decode(value);
      if (key !=
          '${HtmlApprovedPreviewObservation.prefix}${observation.projectId}') {
        throw const FormatException(
          'Approved preview observation key mismatch.',
        );
      }
      return;
    }
    if (key.startsWith(HtmlReviewedPlanConsent.prefix)) {
      final decision = HtmlReviewedPlanConsent.decode(value);
      if (key != '${HtmlReviewedPlanConsent.prefix}${decision.projectId}') {
        throw const FormatException('Reviewed-plan decision key mismatch.');
      }
      return;
    }
    if (key.startsWith(HtmlReviewedCheckObservation.prefix)) {
      final id = key.substring(HtmlReviewedCheckObservation.prefix.length);
      if (!RegExp(r'^[A-Za-z0-9][A-Za-z0-9_-]{0,95}$').hasMatch(id)) {
        throw const FormatException('Invalid identity observation key.');
      }
      HtmlReviewedCheckObservation.decode(value);
      return;
    }
    if (key.startsWith(SavedReviewedHtml.prefix)) {
      final saved = SavedReviewedHtml.decode(value);
      if (key != '${SavedReviewedHtml.prefix}${saved.projectId}') {
        throw const FormatException('Reviewed HTML registration key mismatch.');
      }
      return;
    }
    if (key.startsWith(ImportedLinkedCommitSourceStore.prefix)) {
      final history = ImportedLinkedCommitSourceHistory.decode(value);
      if (key !=
          ImportedLinkedCommitSourceStore.key(
            history.latest.request.roots.root,
          )) {
        throw const FormatException('Linked source history identity changed.');
      }
      return;
    }
    if (key.startsWith(ImportedLinkedCommitEditStore.prefix)) {
      final record = ImportedLinkedCommitEditRecord.decode(value);
      if (key != ImportedLinkedCommitEditStore.key(record.root)) {
        throw const FormatException(
          'Linked proposed-copy history root does not match its key.',
        );
      }
      return;
    }
    if (key.startsWith(ImportedCommitEditStore.prefix)) {
      final record = ImportedCommitEditRecord.decode(value);
      if (key != ImportedCommitEditStore.key(record.root)) {
        throw const FormatException('Proposed-copy history identity changed.');
      }
      return;
    }
    if (key.startsWith(ImportedJointCommitEditStore.prefix)) {
      final record = ImportedJointCommitEditRecord.decode(value);
      if (key != ImportedJointCommitEditStore.key(record.root)) {
        throw const FormatException(
          'Joint proposed-copy history identity changed.',
        );
      }
      return;
    }
    if (key.startsWith(ImportedJointCommitCopyStore.prefix)) {
      final record = ImportedJointCommitCopyRecord.decode(value);
      if (key != ImportedJointCommitCopyStore.key(record.root)) {
        throw const FormatException(
          'Joint original-copy history root does not match its key.',
        );
      }
      return;
    }
    if (key.startsWith(ImportedLinkedCommitCopyStore.prefix)) {
      final record = ImportedLinkedCommitCopyRecord.decode(value);
      if (key != ImportedLinkedCommitCopyStore.key(record.root)) {
        throw const FormatException(
          'Linked copy history root does not match its key.',
        );
      }
      return;
    }
    if (key.startsWith(ImportedCommitCopyStore.prefix)) {
      final record = ImportedCommitCopyRecord.decode(value);
      if (key != ImportedCommitCopyStore.key(record.root)) {
        throw const FormatException('Immutable-copy history identity changed.');
      }
      return;
    }
    if (key.startsWith(ImportedJointCommitProposalStore.prefix)) {
      final record = ImportedJointCommitProposalRecord.decode(value);
      if (key != ImportedJointCommitProposalStore.key(record.root)) {
        throw const FormatException(
          'Joint comparison storage identity changed.',
        );
      }
      return;
    }
    if (key.startsWith(ImportedLinkedCommitProposalStore.prefix)) {
      final record = ImportedLinkedCommitProposalRecord.decode(value);
      if (key != ImportedLinkedCommitProposalStore.key(record.root)) {
        throw const FormatException(
          'Saved linked comparison identity changed.',
        );
      }
      return;
    }
    if (key.startsWith(ImportedCommitProposalStore.prefix)) {
      final record = ImportedCommitProposalRecord.decode(value);
      if (key != ImportedCommitProposalStore.key(record.root)) {
        throw const FormatException(
          'Saved committed comparison identity changed.',
        );
      }
      return;
    }
    if (key.startsWith(ImportedSourceProposalStore.prefix)) {
      final record = ImportedSourceProposalRecord.decode(value);
      if (key != ImportedSourceProposalStore.key(record.root)) {
        throw const FormatException(
          'Saved source comparison identity changed.',
        );
      }
      return;
    }
    if (key.startsWith(CandidateRepairLineage.prefix)) {
      final lineage = CandidateRepairLineage.decode(value);
      if (lineage.storageKey != key) {
        throw const FormatException('Candidate repair lineage key changed.');
      }
      return;
    }
    if (key.startsWith(SelectedRepairRequest.prefix)) {
      final origin = SelectedRepairRequest.decode(value);
      if (origin.storageKey != key) {
        throw const FormatException(
          'Selected repair storage identity changed.',
        );
      }
      return;
    }
    if (key.startsWith(CandidateRequestLineage.prefix)) {
      CandidateRequestLineageStore.decode(key, value);
      return;
    }
    if (key.startsWith(SessionProposalRequestStore.prefix)) {
      SessionProposalRequestStore.decode(key, value);
      return;
    }
    if (key.startsWith(AgentTaskDecision.prefix)) {
      AgentTaskDecisionStore.decode(key, value);
      return;
    }
    if (key.startsWith(AgentSessionPublicationStore.prefix)) {
      AgentSessionPublicationStore.decode(key, value);
      return;
    }
    if (key.startsWith(CandidateReopenContextStore.prefix)) {
      CandidateReopenContextStore.decode(key, value);
      return;
    }
    if (key.startsWith(AgentTaskHistoryStore.prefix)) {
      AgentTaskHistoryStore.decode(key, value);
      return;
    }
    if (key.startsWith(AgentSession.prefix) &&
        utf8.encode(value).length > AgentSession.maxEncodedBytes) {
      throw const FormatException('Agent session exceeds its storage bound.');
    }
    if (key.startsWith(AgentSessionCatalog.prefix) &&
        utf8.encode(value).length > AgentSessionCatalog.maxEncodedBytes) {
      throw const FormatException('Session catalog exceeds its storage bound.');
    }
    final decoded = jsonDecode(value);
    final source = _SingleRecord(key, value);
    if (key.startsWith(AgentSessionCatalog.prefix)) {
      final catalog = AgentSessionCatalog.fromJson(decoded);
      if (catalog.storageKey != key) {
        throw const FormatException('Session catalog identity mismatch.');
      }
    } else if (key.startsWith(AgentSession.prefix)) {
      final session = AgentSession.fromJson(decoded);
      if (session.storageKey != key) {
        throw const FormatException('Agent session identity mismatch.');
      }
    } else if (key.startsWith('studio.agentExecution.v1.')) {
      final checkpoint = AgentExecutionCheckpoint.fromJson(decoded);
      if (key != 'studio.agentExecution.v1.${checkpoint.taskId}') {
        throw const FormatException('Execution checkpoint identity mismatch.');
      }
    } else if (key.startsWith(HtmlSourceDraftStore.prefix)) {
      HtmlSourceDraftStore(
        source,
        key.substring(HtmlSourceDraftStore.prefix.length),
      ).load();
    } else if (key == AskStore.key) {
      AskStore.decode(value);
    } else if (key.startsWith('studio.historicalRevisions.v1.')) {
      PortableRevisionStore.decode(value);
    } else if (key.startsWith('studio.historicalDecision.v1.')) {
      PortableDecisionStore.decode(value);
    } else if (key.startsWith('studio.archive.v1.')) {
      PortableProjectArchive.decode(value);
    } else if (key.startsWith(ImportedAdvisoryStore.prefix)) {
      final record = ImportedAdvisoryRecord.decode(value);
      if (key != ImportedAdvisoryStore.key(record.root)) {
        throw const FormatException(
          'Imported advisory storage identity changed.',
        );
      }
    } else if (key.startsWith(SavedDartObservationStore.prefix)) {
      final record = SavedDartObservation.decode(value);
      if (key != SavedDartObservationStore.key(record.root)) {
        throw const FormatException(
          'Saved observation storage identity changed.',
        );
      }
    } else if (key.startsWith(SavedLinkedDartObservationStore.prefix)) {
      final record = SavedLinkedDartObservation.decode(value);
      if (key != SavedLinkedDartObservationStore.key(record.root)) {
        throw const FormatException(
          'Saved linked observation storage identity changed.',
        );
      }
    } else if (key.startsWith(PublicGitRefSelectionStore.prefix)) {
      final record = PublicGitRefSelection.decode(value);
      if (key != '${PublicGitRefSelectionStore.prefix}${record.workspaceId}') {
        throw const FormatException('Public branch storage identity changed.');
      }
    } else if (key.startsWith(ImportedPlanStore.prefix)) {
      ImportedPlan.fromJson(decoded as Map<String, dynamic>);
    } else if (key == InspectedFolderStore.key) {
      InspectedFolderStore(source).load();
    } else if (key == HtmlStarterStore.key) {
      HtmlStarterStore(source).load();
    } else if (key == 'studio.projects.v1') {
      StudioStore(source).load();
    } else if (key == ModelSettingsStore.presetsKey) {
      ModelSettingsStore.decodePresets(value);
    } else if (key == 'studio.localModel.v1') {
      ModelSettingsStore(source).load().endpoint;
    } else if (key == 'studio.runtimeSetup.v1') {
      RuntimeSetupStore(source).load();
    } else if (key.startsWith(ConversationStore.selectionPrefix)) {
      ConversationStore.decodeConnection(value);
    } else if (key.startsWith(ConversationStore.historyPrefix)) {
      ConversationStore(source)
          .load(key.substring(ConversationStore.historyPrefix.length));
    } else if (key.startsWith('studio.application.v1.')) {
      ApplicationStore(source).load(
        StudioProject(
          id: key.substring('studio.application.v1.'.length),
          name: 'Migration',
          description: '',
          type: 'Flutter',
          platforms: const [],
          location: '',
        ),
      );
      if (decoded is! Map ||
          decoded['revision'] is! int ||
          (decoded['revision'] as int) < 1) {
        throw const FormatException('Invalid saved application revision.');
      }
    } else if (key.startsWith('studio.namedChecks.v1.')) {
      NamedCheckObservationStore.decode(value);
    } else if (key.startsWith('studio.manualChecks.v1.')) {
      ManualCheckObservationStore.decode(value);
    } else if (key.startsWith('studio.requirements.v1.')) {
      RequirementsBoard.fromJson(decoded as Map<String, dynamic>);
    } else if (key.startsWith('studio.planApproval.v1.')) {
      PlanApproval.fromJson(decoded as Map<String, dynamic>);
    } else if (key.startsWith('studio.repairAttempts.v1.')) {
      RepairAttemptJournal.fromJson(decoded as Map<String, dynamic>);
    } else if (key.startsWith('studio.candidateRecovery.v1.')) {
      final acknowledgement = CandidateRecoveryAcknowledgement.fromJson(
        decoded,
      );
      if (key != 'studio.candidateRecovery.v1.${acknowledgement.dispatchId}') {
        throw const FormatException('Recovery acknowledgement key mismatch.');
      }
    } else if (key.startsWith('studio.candidateStop.v1.')) {
      final request = CandidateStopRequest.fromJson(decoded);
      if (key != 'studio.candidateStop.v1.${request.dispatchId}') {
        throw const FormatException('Candidate Stop request key mismatch.');
      }
    } else if (key.startsWith('studio.candidateChecks.v1.')) {
      CandidateVerificationJournal.fromJson(decoded as Map<String, dynamic>);
    } else if (key.startsWith('studio.generation.v1.') ||
        key.startsWith('studio.sourceCandidate.v1.') ||
        key.startsWith('studio.generationPrevious.v1.')) {
      GeneratedProject.fromJson(decoded as Map<String, dynamic>);
      SourceGenerationStore.parseHistory(decoded);
    } else {
      throw FormatException('Unsupported database record: $key');
    }
  }

  @override
  Future<void> refreshJointReview(
    String root, {
    required bool includeEdit,
  }) async {
    final copy = ImportedJointCommitCopyStore.key(root);
    final edit = ImportedJointCommitEditStore.key(root);
    await database.transaction((txn) async {
      // Finish both reads before publishing either journal to the viewer.
      final original = await _records.record(copy).get(txn);
      final proposed = includeEdit
          ? await _records.record(edit).get(txn)
          : null;
      _cacheHistory(copy, original);
      if (includeEdit) _cacheHistory(edit, proposed);
    });
  }

  static Future<void> _validateForPersistence(String key, String value) async {
    if (key.startsWith(ImportedLinkedCommitEditStore.prefix)) {
      await compute(_validateLinkedEditRecord, (key, value));
    } else {
      validate(key, value);
    }
  }

  @override
  Future<List<SessionProposalRequest>> readInitialHistory(
    String projectId,
    String sessionId,
  ) async {
    final key = SessionProposalRequestStore(this, projectId, sessionId).key;
    final raw = await _records.record(key).get(database);
    if (raw == null) return const [];
    return SessionProposalRequestStore.decode(key, raw).requests;
  }

  @override
  Future<SelectedRepairHistory> readRepairHistory(
    String projectId,
    String sessionId,
  ) => database.transaction(
    (txn) => SelectedRepairRequestStore.readSnapshot(
      projectId,
      sessionId,
      (key) => _records.record(key).get(txn),
    ),
  );

  @override
  Future<void> refreshJointEditHistory(String root) =>
      _refreshHistory(ImportedJointCommitEditStore.key(root));

  @override
  Future<void> refreshDiagnosticHistory(String key) async {
    if (!key.startsWith(SavedDartObservationStore.prefix) &&
        !key.startsWith(SavedLinkedDartObservationStore.prefix)) {
      throw ArgumentError('Expected a saved diagnostics history key.');
    }
    await _refreshHistory(key);
  }

  @override
  Future<void> refreshJointCopyHistory(String root) =>
      _refreshHistory(ImportedJointCommitCopyStore.key(root));

  @override
  Future<void> refreshAskHistory() => _refreshHistory(AskStore.key);

  @override
  Future<void> refreshProjectChatHistory(String key) async {
    if (!key.startsWith(ConversationStore.historyPrefix) ||
        key.length == ConversationStore.historyPrefix.length) {
      throw ArgumentError('Expected a project chat history key.');
    }
    final projectId = key.substring(ConversationStore.historyPrefix.length);
    await _refreshHistory(
      key,
      approvalKey: 'studio.planApproval.v1.$projectId',
    );
  }

  @override
  Future<void> refreshAdvisoryHistory(String key) async {
    if (!key.startsWith(ImportedAdvisoryStore.prefix)) {
      throw ArgumentError('Expected a saved advisory answer key.');
    }
    await _refreshHistory(key);
  }

  @override
  Future<void> refreshPublicBranch(String root) => _refreshCopyRows([
    PublicGitRefSelectionStore.key(root),
    InspectedFolderStore.key,
  ]);

  @override
  Future<void> refreshImportedPlan(String key) async {
    if (!key.startsWith(ImportedPlanStore.prefix)) {
      throw ArgumentError('Expected an imported plan key.');
    }
    await _refreshHistory(key);
  }

  @override
  LinkedOriginalReview watchLinkedOriginal(String root) {
    final key = ImportedLinkedCommitSourceStore.key(root);
    if (getString(key) == null) throw StateError('Missing linked original.');
    final marker = _linkedOriginals.putIfAbsent(key, Object.new);
    return LinkedOriginalReview(() => identical(_linkedOriginals[key], marker));
  }

  @override
  Future<void> refreshLinkedCommitSource(
    String root, {
    required bool includePlan,
  }) => _refreshCopyRows([
    ImportedLinkedCommitSourceStore.key(root),
    if (includePlan) ImportedPlanStore.key(root),
  ]);

  @override
  Future<void> refreshJointProposal(String root) =>
      _refreshHistory(ImportedJointCommitProposalStore.key(root));

  @override
  Future<void> refreshLinkedComparison(String key) async {
    if (!key.startsWith(ImportedLinkedCommitProposalStore.prefix)) {
      throw ArgumentError('Expected a linked comparison key.');
    }
    await _refreshHistory(key);
  }

  @override
  Future<void> refreshLinkedCopy(String root, {required bool includeReview}) =>
      _refreshCopyRows([
        ImportedLinkedCommitCopyStore.key(root),
        if (includeReview) ImportedLinkedCommitSourceStore.key(root),
        if (includeReview) ImportedLinkedCommitProposalStore.key(root),
        if (includeReview) ImportedPlanStore.key(root),
      ]);

  @override
  Future<void> refreshOriginalComparison(String key) async {
    if (!key.startsWith(ImportedCommitProposalStore.prefix)) {
      throw ArgumentError('Expected an original comparison key.');
    }
    await _refreshHistory(key);
  }

  @override
  Future<void> refreshOriginalCopy(
    String root, {
    required bool includeReview,
  }) => _refreshCopyRows([
    ImportedCommitCopyStore.key(root),
    if (includeReview) ImportedCommitProposalStore.key(root),
    if (includeReview) ImportedPlanStore.key(root),
  ]);

  @override
  Future<void> refreshOriginalEdit(
    String root, {
    required bool includeReview,
  }) => _refreshCopyRows([
    ImportedCommitEditStore.key(root),
    if (includeReview) ImportedCommitCopyStore.key(root),
    if (includeReview) ImportedCommitProposalStore.key(root),
    if (includeReview) ImportedPlanStore.key(root),
  ]);

  @override
  Future<void> refreshLinkedEdit(String root, {required bool includeReview}) =>
      _refreshCopyRows([
        ImportedLinkedCommitEditStore.key(root),
        if (includeReview) ImportedLinkedCommitCopyStore.key(root),
        if (includeReview) ImportedLinkedCommitSourceStore.key(root),
        if (includeReview) ImportedLinkedCommitProposalStore.key(root),
        if (includeReview) ImportedPlanStore.key(root),
      ]);

  @override
  Future<void> refreshEditComparison(String root, {required bool linked}) =>
      _refreshCopyRows([
        linked
            ? ImportedLinkedCommitCopyStore.key(root)
            : ImportedCommitCopyStore.key(root),
        linked
            ? ImportedLinkedCommitEditStore.key(root)
            : ImportedCommitEditStore.key(root),
      ]);

  Future<void> _refreshCopyRows(List<String> keys) async {
    await database.transaction((txn) async {
      final rows = {
        for (final key in keys) key: await _records.record(key).get(txn),
      };
      // Validate the linked edit journal off the UI isolate before publishing
      // any part of this snapshot. An invalid row must evict its old bytes.
      final invalid = <String>{};
      for (final entry in rows.entries) {
        final value = entry.value;
        if (value == null) continue;
        try {
          await _validateForPersistence(entry.key, value);
        } catch (_) {
          invalid.add(entry.key);
        }
      }
      rows.forEach((key, value) {
        _publishHistory(key, value, invalid: invalid.contains(key));
      });
    });
  }

  Future<void> _refreshHistory(String key, {String? approvalKey}) async {
    // Serialize the read and cache update with commits. A new Discuss turn
    // may leave the same Plan in place after its approval was withdrawn.
    await database.transaction((txn) async {
      final value = await _records.record(key).get(txn);
      final approval = approvalKey == null
          ? null
          : await _records.record(approvalKey).get(txn);
      _cacheHistory(key, value);
      if (approvalKey != null) _cacheHistory(approvalKey, approval);
    });
  }

  // Validate rows independently so an unreadable decision blocks approval
  // without hiding a valid conversation. Never fall back to stale bytes.
  void _cacheHistory(String key, String? value) {
    try {
      if (value != null) validate(key, value);
    } catch (_) {
      _publishHistory(key, value, invalid: true);
      return;
    }
    _publishHistory(key, value, invalid: false);
  }

  void _publishHistory(String key, String? value, {required bool invalid}) {
    if (_linkedOriginals.containsKey(key) &&
        (invalid || _values[key] != value)) {
      _linkedOriginals.remove(key);
    }
    if (invalid || value == null) {
      _values.remove(key);
    } else {
      _values[key] = value;
    }
    if (invalid) {
      _recordErrors[key] = const FormatException('Unreadable saved history.');
    } else {
      _recordErrors.remove(key);
    }
  }

  @override
  Future<void> commitRecords({
    required Map<String, String?> expected,
    required Map<String, String> updates,
    required void Function() authorize,
  }) async {
    for (final entry in updates.entries) {
      await _validateForPersistence(entry.key, entry.value);
    }
    await database.transaction((txn) async {
      for (final entry in expected.entries) {
        if (await _records.record(entry.key).get(txn) != entry.value) {
          throw RecordConflict();
        }
      }
      authorize();
      for (final entry in updates.entries) {
        await _records.record(entry.key).put(txn, entry.value);
      }
    });
    updates.forEach(
      (key, value) => _publishHistory(key, value, invalid: false),
    );
  }

  @override
  String? rawModelSettingsForRecovery() =>
      _values[ModelSettingsStore.activeKey];

  @override
  String? getString(String key) {
    final error = _recordErrors[key];
    if (error != null) throw error;
    return _values[key];
  }

  @override
  Future<bool> setString(String key, String value) async {
    await _validateForPersistence(key, value);
    await database.transaction((txn) => _records.record(key).put(txn, value));
    _publishHistory(key, value, invalid: false);
    return true;
  }
}

class _SingleRecord implements RecordStorage {
  _SingleRecord(this.key, this.value);
  final String key, value;
  @override
  String? getString(String key) => key == this.key ? value : null;
  @override
  Future<bool> setString(String key, String value) =>
      throw UnsupportedError('Read only');
}

void _validateLinkedEditRecord((String, String) entry) =>
    StudioDatabase.validate(entry.$1, entry.$2);

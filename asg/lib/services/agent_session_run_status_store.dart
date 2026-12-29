// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'dart:convert';

import '../models/agent_session.dart';
import '../models/agent_task_history.dart';
import '../models/agent_execution_checkpoint.dart';
import '../models/source_generation.dart';
import '../models/agent_session_run_status.dart';
import '../models/build_task.dart';
import '../models/structured_proposal_json.dart';
import '../models/candidate_verification_run.dart';
import 'agent_execution_checkpoint_store.dart';
import 'agent_task_decision_store.dart';
import '../models/agent_task_decision.dart';
import 'record_storage.dart';
import 'candidate_request_lineage_store.dart';
import 'candidate_repair_lineage_store.dart';
import '../models/candidate_repair_lineage.dart';
import '../models/candidate_request_lineage.dart';
import 'agent_task_history_store.dart';
import 'agent_session_publication_store.dart';
import '../models/agent_session_publication.dart';

/// Reads retained history only. Does not reopen/reconcile checkpoints or require
/// current execution approval, so revoked and cancelled history stays readable.
class AgentSessionRunStatusStore {
  AgentSessionRunStatusStore(this.records, this.projectId);
  final ConditionalRecordStorage records;
  final String projectId;

  List<AgentSessionRunStatus> load(AgentSession session) {
    final reads = _StatusReads(records);
    final result = AgentSessionRunStatusStore(reads, projectId)._load(session);
    try {
      reads.requireUnchanged();
      return result;
    } catch (_) {
      return List.unmodifiable(
        session.dispatches.map(AgentSessionRunStatus.unavailable),
      );
    }
  }

  List<AgentSessionRunStatus> _load(AgentSession session) {
    CandidateVerificationJournal? journal;
    try {
      final raw = records.getString(session.storageKey);
      if (session.projectId != projectId ||
          raw == null ||
          utf8.encode(raw).length > AgentSession.maxEncodedBytes ||
          jsonEncode(AgentSession.fromJson(jsonDecode(raw)).toJson()) !=
              jsonEncode(session.toJson())) {
        throw const FormatException();
      }
      final saved = records.getString('studio.candidateChecks.v1.$projectId');
      if (saved != null) {
        journal = CandidateVerificationJournal.fromJson(
          jsonDecode(saved) as Map<String, dynamic>,
        );
      }
    } catch (_) {
      // Never expose malformed bytes or replace the retained records.
    }
    return List.unmodifiable([
      for (final reference in session.dispatches)
        _read(session, reference, journal),
    ]);
  }

  // Compare the retained wire graph without consulting today's board or
  // reauthorizing it. The complete historical board is not stored in a run.
  bool _matchesApprovedGraph(
    AgentSession session,
    CandidateVerificationRun run,
  ) {
    final content = session.approval.content;
    final markers = RegExp(
      r'^```asg-build[^\r\n]*',
      multiLine: true,
    ).allMatches(content);
    final blocks = RegExp(
      r'^```asg-build\r?\n([\s\S]*?)^```[ \t]*\r?$',
      multiLine: true,
    ).allMatches(content);
    if (markers.length != 1 || blocks.length != 1) return false;
    final raw = blocks.single.group(1)!;
    rejectDuplicateJsonMembers(raw);
    final value = jsonDecode(raw);
    if (value is! Map ||
        value.length != 3 ||
        value['version'] is! int ||
        ![3, 4].contains(value['version']) ||
        value['adapter'] != 'flutter-starter') {
      return false;
    }
    final tasks = BuildTask.fromJson(value['tasks']);
    return jsonEncode(tasks.map((task) => task.toJson()).toList()) ==
        jsonEncode(run.snapshot.tasks?.map((task) => task.toJson()).toList());
  }

  AgentSessionRunStatus _read(
    AgentSession session,
    AgentSessionDispatch reference,
    CandidateVerificationJournal? journal,
  ) {
    try {
      final run = journal?.runs
          .where((run) => run.number == reference.runNumber)
          .single;
      final executionId = 'candidate-$projectId-${reference.runNumber}';
      final execution = AgentExecutionCheckpointStore(records)
          .load(executionId);
      final tasks = run?.snapshot.tasks;
      // The saved session references dispatch revision three. Later retry
      // cycles can reuse the task ID; their phases cannot describe this run.
      final elapsed = execution == null ? -1 : execution.revision - 3;
      final attributable =
          execution != null &&
          switch (execution.phase) {
            AgentExecutionPhase.created ||
            AgentExecutionPhase.planning => false,
            AgentExecutionPhase.executing || AgentExecutionPhase.recovering =>
              execution.dispatchId == reference.dispatchId,
            AgentExecutionPhase.verifying => elapsed == 1 || elapsed == 2,
            AgentExecutionPhase.reviewing => elapsed == 2 || elapsed == 3,
            AgentExecutionPhase.completed => elapsed == 3 || elapsed == 4,
            AgentExecutionPhase.awaitingApproval ||
            AgentExecutionPhase.cancelled => elapsed >= 2 && elapsed <= 4,
          };
      if (!attributable ||
          run == null ||
          tasks == null ||
          execution.revision < 3 ||
          run.finished == execution.requiresReconciliation ||
          (execution.phase == AgentExecutionPhase.completed &&
              (run.snapshot.phase != SourceGenerationPhase.ready ||
                  run.snapshot.pendingOperation.isNotEmpty)) ||
          (!execution.requiresReconciliation && execution.revision < 4) ||
          reference.dispatchId != '$executionId:3' ||
          run.dispatchId != reference.dispatchId ||
          run.snapshot.approval?.matches(session.approval) != true ||
          !_matchesApprovedGraph(session, run) ||
          !session.tasks.items.any(
            (task) => task.id == reference.boardTaskId,
          ) ||
          !tasks.any((task) => task.boardTaskId == reference.boardTaskId) ||
          session.tasks.items.any(
            (selected) => !tasks.any((task) => task.boardTaskId == selected.id),
          ) ||
          (execution.requiresReconciliation &&
              execution.dispatchId != reference.dispatchId)) {
        throw const FormatException();
      }
      AgentTaskHistory? taskHistory;
      try {
        final retained = AgentTaskHistoryStore(records, projectId).load(run);
        if (retained != null &&
            retained.session.sessionId == session.sessionId &&
            retained.session.projectId == session.projectId &&
            jsonEncode(retained.reference.toJson()) ==
                jsonEncode(reference.toJson()) &&
            jsonEncode(retained.session.tasks.toJson()) ==
                jsonEncode(session.tasks.toJson())) {
          // The history store verified the run and every result in order.
          // Keep command output out of the session overview.
          taskHistory = retained.withResultFlags([
            for (final step in run.snapshot.steps)
              (
                timedOut: step.timedOut,
                outputLimitExceeded: step.outputLimitExceeded,
                outputIncomplete: step.outputIncomplete,
              ),
          ]);
        }
      } catch (_) {
        // Missing/corrupt task history must not erase independent saved facts.
      }
      AgentSessionPublication? publication;
      try {
        publication = AgentSessionPublicationStore(
          records,
          projectId,
        ).load(session: session, run: run, execution: execution);
      } catch (_) {
        // Publication failure must not erase independent saved run/history facts.
      }
      AgentTaskDecision? decision;
      var decisionState = AgentSessionDecisionState.unavailable;
      try {
        decision = AgentTaskDecisionHistoryStore(
          records,
          projectId,
        ).load(session, reference.runNumber);
        decisionState = decision == null
            ? AgentSessionDecisionState.absent
            : AgentSessionDecisionState.recorded;
      } catch (_) {
        // Decision-only proof failure preserves independent retained facts.
      }
      CandidateRequestLineageReview? initialLineage;
      CandidateRepairLineageReview? repairLineage;
      try {
        final initialRaw = records.getString(
          '${CandidateRequestLineage.prefix}$projectId.${run.number}',
        );
        final repairRaw = records.getString(
          '${CandidateRepairLineage.prefix}$projectId.${run.number}',
        );
        if (initialRaw != null && repairRaw != null) {
          throw StateError('Conflicting optional candidate origins.');
        }
        final retained = initialRaw == null
            ? null
            : CandidateRequestLineageStore(records, projectId).load(run);
        if (retained != null &&
            retained.request.sessionId == session.sessionId &&
            retained.request.boardTaskId == reference.boardTaskId &&
            jsonEncode(retained.lineage.admissionSession.tasks.toJson()) ==
                jsonEncode(session.tasks.toJson())) {
          initialLineage = retained;
        }
        final repair = repairRaw == null
            ? null
            : CandidateRepairLineageStore(records, projectId).load(run);
        if (repair != null &&
            repair.origin.requestSession.sessionId == session.sessionId &&
            repair.origin.boardTaskId == reference.boardTaskId &&
            jsonEncode(repair.lineage.admissionSession.tasks.toJson()) ==
                jsonEncode(session.tasks.toJson())) {
          repairLineage = repair;
        }
      } catch (_) {
        initialLineage = null;
        repairLineage = null;
        // Optional proof failure preserves independent run and task facts.
      }
      return AgentSessionRunStatus.recorded(
        reference: reference,
        sourcePhase: run.snapshot.phase,
        executionPhase: execution.phase,
        pendingOperation: run.snapshot.pendingOperation,
        finished: run.finished,
        taskHistory: taskHistory,
        initialLineage: initialLineage,
        repairLineage: repairLineage,
        publication: publication,
        decision: decision,
        decisionState: decisionState,
      );
    } catch (_) {
      return AgentSessionRunStatus.unavailable(reference);
    }
  }
}

/// Read-only adapter captures the complete composed snapshot. Conditional writes
/// are deliberately unavailable, including checkpoint reopen/reconciliation.
final class _StatusReads implements ConditionalRecordStorage {
  _StatusReads(this.source);
  final RecordStorage source;
  final Map<String, String?> expected = {};
  bool changed = false;

  @override
  String? getString(String key) {
    final value = source.getString(key);
    if (expected.containsKey(key) && expected[key] != value) {
      changed = true;
      throw StateError('Saved history changed.');
    }
    expected[key] = value;
    return value;
  }

  void requireUnchanged() {
    if (changed ||
        expected.entries.any((e) => source.getString(e.key) != e.value)) {
      throw StateError('Saved history changed.');
    }
  }

  @override
  Future<bool> setString(String key, String value) =>
      throw StateError('History is read-only.');

  @override
  Future<void> commitRecords({
    required Map<String, String?> expected,
    required Map<String, String> updates,
    required void Function() authorize,
  }) => throw StateError('History is read-only.');
}

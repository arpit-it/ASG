// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import '../models/chat_message.dart';
import '../models/plan_task_proposal.dart';
import '../models/project.dart';
import '../models/requirements_board.dart';
import 'conversation_store.dart';
import 'plan_approval_store.dart';
import 'record_storage.dart';
import 'requirements_store.dart';

/// Captures raw planning inputs without changing the store's writer identity.
class _PlanTaskReads implements RecordStorage {
  _PlanTaskReads(this.source);
  final RecordStorage source;
  final _expected = <String, String?>{};
  Map<String, String?> get expected => Map.unmodifiable(_expected);

  @override
  String? getString(String key) {
    final value = source.getString(key);
    if (_expected.containsKey(key) && _expected[key] != value) {
      throw StateError('Planning inputs changed. Reopen review.');
    }
    _expected[key] = value;
    return value;
  }

  void requireUnchanged() {
    if (_expected.entries.any(
      (entry) => source.getString(entry.key) != entry.value,
    )) {
      throw StateError('Planning inputs changed. Reopen review.');
    }
  }

  @override
  Future<bool> setString(String key, String value) =>
      throw StateError('Planning input selection is read-only.');
}

class PlanTaskImport {
  PlanTaskImport(this.records);
  final RecordStorage records;

  RequirementsBoard _current(
    StudioProject project,
    List<ChatMessage> messages,
  ) {
    final approvals = PlanApprovalStore(records);
    final current = approvals.currentProject(project.id);
    final saved = ConversationStore(records).load(project.id);
    final index = PlanApprovalStore.latestPlan(messages);
    if (index < 0 ||
        index != PlanApprovalStore.latestPlan(saved) ||
        messages[index].content != saved[index].content ||
        messages[index].planContext != saved[index].planContext ||
        PlanApprovalStore.context(current) !=
            PlanApprovalStore.context(project) ||
        saved[index].planContext != approvals.contextFor(current)) {
      throw StateError(
        'Plan or requirements changed. Draft a current Plan before adding tasks.',
      );
    }
    return RequirementsStore(records).load(project.id);
  }

  PlanTaskProposal preview(StudioProject project, List<ChatMessage> messages) {
    final board = _current(project, messages);
    final proposal = PlanTaskProposal.parse(
      messages[PlanApprovalStore.latestPlan(messages)].content,
    );
    proposal.addTo(board);
    return proposal;
  }

  Future<void> add(StudioProject project, List<ChatMessage> messages) async {
    final selected = List<ChatMessage>.unmodifiable(messages);
    final reads = _PlanTaskReads(records);
    final current = PlanTaskImport(reads)._current(project, selected);
    final proposal = PlanTaskProposal.parse(
      selected[PlanApprovalStore.latestPlan(selected)].content,
    );
    await RequirementsStore(records).save(
      project.id,
      current,
      proposal.addTo(current),
      additionalExpectedInputs: reads.expected,
      authorize: reads.requireUnchanged,
    );
  }
}

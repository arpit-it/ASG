// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'dart:convert';

import 'package:asg/models/agent_session_binding.dart';
import 'package:asg/models/chat_message.dart';
import 'package:asg/models/source_generation.dart';
import 'package:asg/models/requirements_board.dart';
import 'package:asg/services/requirements_store.dart';
import 'package:asg/services/agent_session_store.dart';
import 'package:asg/services/plan_approval_store.dart';
import 'package:asg/services/conversation_store.dart';
import 'package:asg/services/session_proposal_request_store.dart';

// Only supplied memory setup executes; imported test mains are never invoked.
import 'approved_source_proposer_test.dart' show seed, originals;
import 'planning_conversation_test.dart' show project;
import 'source_candidate_native_acceptance_test.dart' show AtomicRecords;
import 'board_mapped_build_plan_test.dart' show boardContent;

/// Creates review consent for a concrete source edit, never tool execution.
Future<({AgentSessionBinding binding, String working})> sourceEditContext(
  AtomicRecords records,
) async {
  await seed(records);
  final requirements = RequirementsStore(records);
  final original = requirements.load(project.id);
  final data =
      jsonDecode(jsonEncode(original.toJson())) as Map<String, dynamic>;
  final requirement =
      (data['requirements'] as List).first as Map<String, dynamic>;
  requirement['title'] = 'Greeting source change';
  requirement['acceptance'] =
      'lib/main.dart main prints READY instead of remaining empty.';
  for (final task in data['tasks'] as List) {
    if (task['id'] == 'Tanalyze') task['title'] = 'Change lib/main.dart so void main prints READY exactly once. Replace the empty main body; retain valid Dart.';
  }
  await requirements.save(
    project.id,
    original,
    RequirementsBoard.fromJson(data),
  );
  final approvals = PlanApprovalStore(records);
  final messages = [
    ChatMessage(
      role: 'assistant',
      content: boardContent(),
      planContext: approvals.contextFor(project),
    ),
  ];
  await ConversationStore(records).save(project.id, messages);
  await approvals.save(project, messages, true);

  final session = await AgentSessionStore(records, project).create(
    'initial-request',
    RequirementsStore(records)
        .load(project.id)
        .tasks
        .map((task) => task.id)
        .toList(),
  );
  final working = jsonEncode(
    GeneratedProject(
      directory: '/working',
      sdk: '/sdk',
      python: 'python3',
      sources: {
        for (final e in originals.entries)
          e.key: SessionProposalRequestStore.fingerprint(e.value),
      },
    ).toJson(),
  );
  await records.setString('studio.generation.v1.${project.id}', working);
  return (
    binding: AgentSessionBinding.select(
      session: session,
      projectId: project.id,
      boardTaskId: 'Tanalyze',
    ),
    working: working,
  );
}

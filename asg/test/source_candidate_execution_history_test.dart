// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:convert';

import 'package:asg/controllers/source_candidate_controller.dart';
import 'package:asg/models/agent_execution_checkpoint.dart';
import 'package:asg/models/approved_source_proposal.dart';
import 'package:asg/models/build_plan.dart';
import 'package:asg/models/candidate_verification_run.dart';
import 'package:asg/models/source_edit_proposal.dart';
import 'package:asg/models/source_generation.dart';
import 'package:asg/services/agent_execution_checkpoint_store.dart';
import 'package:asg/services/application_store.dart';
import 'package:asg/services/generation_input.dart';
import 'package:asg/services/plan_approval_store.dart';
import 'package:asg/services/requirements_store.dart';
import 'package:flutter_test/flutter_test.dart';

import 'approved_source_proposer_test.dart' show seed;
import 'board_mapped_build_plan_test.dart' show boardContent, boardContract;
import 'planning_conversation_test.dart' show project;
import 'source_candidate_native_acceptance_test.dart' show AtomicRecords;
import 'source_generation_controller_test.dart' show FixtureHost;

void main() {
  late AtomicRecords records;
  late SourceCandidateController controller;
  late FixtureHost host;
  late CandidateVerificationRun run;
  late String key;

  setUp(() async {
    records = AtomicRecords();
    final contract = boardContract();
    final tasks = contract['tasks'] as List;
    final test = tasks[1];
    tasks[1] = tasks[2];
    tasks[2] = test;
    await seed(records, content: boardContent(contract));
    final approval = PlanApprovalStore(records).load(project.id)!;
    final plan = BuildPlan.parse(
      approval.content,
      board: RequirementsStore(records).load(project.id),
    );
    host = FixtureHost();
    controller = SourceCandidateController(
      project: project,
      records: records,
      host: host,
      candidate: GeneratedProject(
        directory: '/candidate',
        sdk: '/sdk',
        python: 'python3',
        confined: true,
        approval: approval,
        tasks: plan.tasks,
        sources: GenerationInput(
          project,
          ApplicationStore(records).load(project).definition,
        ).fingerprints,
      ),
      evidence: ApprovedSourceProposal(
        projectId: project.id,
        boardTaskId: 'Tanalyze',
        approval: approval,
        proposal: SourceEditProposal.parse(
          {
            'summary': 'Change',
            'changes': [
              {'path': 'lib/main.dart', 'before': 'a', 'after': 'b'},
            ],
          },
          originals: {'lib/main.dart': 'a'},
        ),
      ),
      publish: (_, _, _) => throw StateError('History cannot publish'),
    );
    await controller.verify(approved: true);
    expect(controller.error, isNull);
    run = controller.history.single;
    key = 'studio.agentExecution.v1.${run.dispatchId!.split(':').first}';
  });
  tearDown(() => controller.dispose());

  test(
    'newer completed dispatch is unavailable for the old finished run',
    () async {
      final store = AgentExecutionCheckpointStore(records);
      var checkpoint = store.load(run.dispatchId!.split(':').first)!;
      for (final phase in [
        AgentExecutionPhase.awaitingApproval,
        AgentExecutionPhase.executing,
        AgentExecutionPhase.verifying,
        AgentExecutionPhase.reviewing,
        AgentExecutionPhase.completed,
      ]) {
        checkpoint = await store.advance(checkpoint, phase, authorize: () {});
      }
      final before = Map.of(records.values);
      final calls = host.verifications;
      expect(controller.savedExecutionFor(run), isNull);
      expect(records.values, before);
      expect(host.verifications, calls);
    },
  );

  test('only unambiguous states reachable from the saved dispatch are visible', () {
    final parts = run.dispatchId!.split(':');
    final dispatched = AgentExecutionCheckpoint.fromJson({
      'version': 1,
      'taskId': parts.first,
      'revision': int.parse(parts.last),
      'phase': 'executing',
    });
    // Enumerate the real model graph, including retries. A phase/revision that
    // also follows a newer executing transition cannot identify the old run.
    var frontier = [(checkpoint: dispatched, sameDispatch: true)];
    final reachable = <String, Map<bool, AgentExecutionCheckpoint>>{};
    for (var depth = 0; depth <= 7; depth++) {
      final next =
          <({AgentExecutionCheckpoint checkpoint, bool sameDispatch})>[];
      for (final state in frontier) {
        final value = state.checkpoint;
        final identity = '${value.phase.name}:${value.revision}';
        final variants = reachable.putIfAbsent(identity, () => {});
        if (variants.containsKey(state.sameDispatch)) continue;
        variants[state.sameDispatch] = value;
        for (final phase in AgentExecutionPhase.values) {
          try {
            next.add((
              checkpoint: value.advance(phase),
              sameDispatch:
                  state.sameDispatch && phase != AgentExecutionPhase.executing,
            ));
          } on StateError {
            /* Not a legal edge. */
          }
        }
      }
      frontier = next;
    }
    expect(reachable['cancelled:8']!.keys.toSet(), {false, true});
    for (final entry in reachable.entries) {
      final value = entry.value.values.first;
      records.values[key] = jsonEncode(value.toJson());
      final before = Map.of(records.values);
      final observed = controller.savedExecutionFor(run);
      if (entry.value.containsKey(true) && !entry.value.containsKey(false)) {
        expect(observed?.toJson(), value.toJson(), reason: entry.key);
      } else {
        expect(observed, isNull, reason: entry.key);
      }
      expect(records.values, before, reason: entry.key);
    }
  });

  test(
    'legacy, missing, corrupt and cross-task evidence remains unavailable',
    () {
      final saved = records.values[key]!;
      final legacy = CandidateVerificationRun.fromJson(
        Map<String, dynamic>.from(run.toJson())..remove('dispatchId'),
      );
      expect(controller.savedExecutionFor(legacy), isNull);
      records.values.remove(key);
      expect(controller.savedExecutionFor(run), isNull);
      for (final raw in [
        'PRIVATE_CORRUPT',
        saved.replaceFirst('"taskId":"', '"taskId":"other-'),
      ]) {
        records.values[key] = raw;
        final before = Map.of(records.values);
        expect(controller.savedExecutionFor(run), isNull);
        expect(records.values, before);
      }
    },
  );
}

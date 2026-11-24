// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'package:asg/models/agent_execution_checkpoint.dart';
import 'package:asg/models/agent_session.dart';
import 'package:asg/models/agent_session_recovery_summary.dart';
import 'package:asg/models/agent_session_run_status.dart';
import 'package:asg/models/source_generation.dart';
import 'package:flutter_test/flutter_test.dart';

import 'agent_session_test.dart' show session;

void main() {
  final ref = AgentSessionDispatch.fromJson({
    'boardTaskId': 'T1',
    'runNumber': 1,
    'dispatchId': 'candidate-p-1:3',
  });
  AgentSessionRunStatus status(
    AgentExecutionPhase phase, {
    bool? finished = true,
    String pending = '',
  }) => AgentSessionRunStatus.recorded(
    reference: ref,
    sourcePhase: SourceGenerationPhase.failed,
    executionPhase: phase,
    pendingOperation: pending,
    finished: finished,
  );
  test('missing duplicate and foreign evidence stays unavailable', () {
    final selected = session().observe(ref);
    for (final statuses in <List<AgentSessionRunStatus>>[
      [],
      [AgentSessionRunStatus.unavailable(ref)],
      [
        status(AgentExecutionPhase.completed),
        status(AgentExecutionPhase.completed),
      ],
      [
        AgentSessionRunStatus.unavailable(
          AgentSessionDispatch.fromJson({
            'boardTaskId': 'T1',
            'runNumber': 2,
            'dispatchId': 'candidate-p-2:3',
          }),
        ),
      ],
    ]) {
      final value = AgentSessionRecoverySummary.fromStatuses(
        selected,
        statuses,
      );
      expect(value.unavailable, 1);
      expect(value.unresolved, 0);
    }
  });
  test('cancellation never hides pending execution or unknown completion', () {
    final selected = session().observe(ref).requestCancellation();
    for (final saved in [
      status(AgentExecutionPhase.executing),
      status(AgentExecutionPhase.recovering),
      status(AgentExecutionPhase.completed, pending: 'test'),
      status(AgentExecutionPhase.completed, finished: null),
      status(AgentExecutionPhase.completed, finished: false),
    ]) {
      final value = AgentSessionRecoverySummary.fromStatuses(selected, [saved]);
      expect(value.unresolved, 1);
      expect(value.unavailable, 0);
      expect(selected.cancellationRequested, isTrue);
    }
  });
  test('settled saved runs and empty sessions do not invent uncertainty', () {
    final selected = session().observe(ref);
    final before = selected.toJson();
    final value = AgentSessionRecoverySummary.fromStatuses(selected, [
      status(AgentExecutionPhase.completed),
    ]);
    expect(value.unresolved, 0);
    expect(value.unavailable, 0);
    expect(selected.toJson(), before);
    expect(
      AgentSessionRecoverySummary.fromStatuses(session(), []).unresolved,
      0,
    );
  });
}

// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'agent_execution_checkpoint.dart';
import 'agent_session.dart';
import 'agent_session_run_status.dart';

/// Saved uncertainty only. Counts grant no execution or reconciliation authority.
final class AgentSessionRecoverySummary {
  const AgentSessionRecoverySummary._(this.unresolved, this.unavailable);

  final int unresolved;
  final int unavailable;

  factory AgentSessionRecoverySummary.fromStatuses(
    AgentSession session,
    List<AgentSessionRunStatus> statuses,
  ) {
    var unresolved = 0, unavailable = 0;
    for (final reference in session.dispatches) {
      final matches = statuses.where(
        (status) =>
            status.reference.runNumber == reference.runNumber &&
            status.reference.boardTaskId == reference.boardTaskId &&
            status.reference.dispatchId == reference.dispatchId,
      );
      if (matches.length != 1 || !matches.single.available) {
        unavailable++;
        continue;
      }
      final status = matches.single;
      if (status.pendingOperation?.isNotEmpty == true ||
          status.executionPhase == AgentExecutionPhase.executing ||
          status.executionPhase == AgentExecutionPhase.recovering ||
          status.finished != true) {
        unresolved++;
      }
    }
    return AgentSessionRecoverySummary._(unresolved, unavailable);
  }
}

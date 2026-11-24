// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

enum AgentExecutionPhase {
  created,
  planning,
  awaitingApproval,
  executing,
  recovering,
  verifying,
  reviewing,
  completed,
  cancelled,
}

/// A persisted dispatch must be reconciled before it can be tried again.
final class AgentExecutionCheckpoint {
  AgentExecutionCheckpoint._(this.taskId, this.revision, this.phase);

  factory AgentExecutionCheckpoint.create(String taskId) {
    if (!isValidTaskId(taskId)) throw ArgumentError.value(taskId, 'taskId');
    return AgentExecutionCheckpoint._(taskId, 0, AgentExecutionPhase.created);
  }

  static bool isValidTaskId(String id) =>
      id.isNotEmpty &&
      id.length <= 128 &&
      !RegExp(r'[^a-zA-Z0-9_-]').hasMatch(id);

  /// Largest integer revision represented exactly by both native and web.
  static const maxRevision = 9007199254740991;

  final String taskId;
  final int revision;
  final AgentExecutionPhase phase;

  bool get requiresReconciliation =>
      phase == AgentExecutionPhase.executing ||
      phase == AgentExecutionPhase.recovering;

  /// Stable for the pending dispatch, including after reopening.
  String? get dispatchId => switch (phase) {
    AgentExecutionPhase.executing => '$taskId:$revision',
    AgentExecutionPhase.recovering => '$taskId:${revision - 1}',
    _ => null,
  };

  AgentExecutionCheckpoint advance(AgentExecutionPhase next) {
    final allowed = switch (phase) {
      AgentExecutionPhase.created => {
        AgentExecutionPhase.planning,
        AgentExecutionPhase.cancelled,
      },
      AgentExecutionPhase.planning => {
        AgentExecutionPhase.awaitingApproval,
        AgentExecutionPhase.cancelled,
      },
      AgentExecutionPhase.awaitingApproval => {
        AgentExecutionPhase.executing,
        AgentExecutionPhase.cancelled,
      },
      AgentExecutionPhase.executing => {
        AgentExecutionPhase.recovering,
        AgentExecutionPhase.verifying,
      },
      AgentExecutionPhase.recovering => {
        AgentExecutionPhase.verifying,
        AgentExecutionPhase.awaitingApproval,
        AgentExecutionPhase.cancelled,
      },
      AgentExecutionPhase.verifying => {
        AgentExecutionPhase.reviewing,
        AgentExecutionPhase.awaitingApproval,
        AgentExecutionPhase.cancelled,
      },
      AgentExecutionPhase.reviewing => {
        AgentExecutionPhase.completed,
        AgentExecutionPhase.awaitingApproval,
        AgentExecutionPhase.cancelled,
      },
      AgentExecutionPhase.completed ||
      AgentExecutionPhase.cancelled => const <AgentExecutionPhase>{},
    };
    if (!allowed.contains(next)) {
      throw StateError('Invalid execution transition.');
    }
    if (revision >= maxRevision) {
      throw StateError('Execution checkpoint revision exhausted.');
    }
    return AgentExecutionCheckpoint._(taskId, revision + 1, next);
  }

  Map<String, Object> toJson() => {
    'version': 1,
    'taskId': taskId,
    'revision': revision,
    'phase': phase.name,
  };

  factory AgentExecutionCheckpoint.fromJson(Object? value) {
    if (value
        case {
          'version': 1,
          'taskId': final String taskId,
          'revision': final int revision,
          'phase': final String phaseName,
        }
        when value.length == 4 &&
            isValidTaskId(taskId) &&
            revision >= 0 &&
            revision <= maxRevision) {
      for (final phase in AgentExecutionPhase.values) {
        // Version one has short initial gaps before retry/recovery cycles
        // make every later revision possible. Possibility is not an
        // authenticated transition history or permission to replay work.
        final reachable = switch (phase) {
          AgentExecutionPhase.created => revision == 0,
          AgentExecutionPhase.planning => revision == 1,
          AgentExecutionPhase.awaitingApproval =>
            revision == 2 || revision >= 5,
          AgentExecutionPhase.executing => revision == 3 || revision >= 6,
          AgentExecutionPhase.recovering => revision == 4 || revision >= 7,
          AgentExecutionPhase.verifying =>
            revision == 4 || revision == 5 || revision >= 7,
          AgentExecutionPhase.reviewing =>
            revision == 5 || revision == 6 || revision >= 8,
          AgentExecutionPhase.completed =>
            revision == 6 || revision == 7 || revision >= 9,
          AgentExecutionPhase.cancelled => revision >= 1 && revision != 4,
        };
        if (phase.name == phaseName && reachable) {
          return AgentExecutionCheckpoint._(taskId, revision, phase);
        }
      }
    }
    throw const FormatException('Invalid execution checkpoint.');
  }
}

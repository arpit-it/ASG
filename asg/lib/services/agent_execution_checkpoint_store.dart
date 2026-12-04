// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'dart:convert';

import '../models/agent_execution_checkpoint.dart';
import '../models/structured_proposal_json.dart';
import 'record_storage.dart';

final class AgentExecutionCheckpointStore {
  AgentExecutionCheckpointStore(this.records);

  final ConditionalRecordStorage records;

  String _key(String taskId) {
    if (!AgentExecutionCheckpoint.isValidTaskId(taskId)) {
      throw ArgumentError.value(taskId, 'taskId');
    }
    return 'studio.agentExecution.v1.$taskId';
  }

  AgentExecutionCheckpoint? load(String taskId) {
    final raw = records.getString(_key(taskId));
    return raw == null ? null : decode(raw, taskId);
  }

  /// Decode one captured wire record against its external task identity.
  /// Writers must still compare the exact captured bytes in their transaction.
  static AgentExecutionCheckpoint decode(String raw, String taskId) {
    final value = jsonDecode(raw);
    rejectDuplicateJsonMembers(raw);
    final checkpoint = AgentExecutionCheckpoint.fromJson(value);
    if (checkpoint.taskId != taskId) {
      throw const FormatException('Execution checkpoint identity mismatch.');
    }
    return checkpoint;
  }

  Future<AgentExecutionCheckpoint> create(String taskId) async {
    final checkpoint = AgentExecutionCheckpoint.create(taskId);
    final key = _key(taskId);
    await records.commitRecords(
      expected: {key: null},
      updates: {key: jsonEncode(checkpoint.toJson())},
      authorize: () {},
    );
    return checkpoint;
  }

  /// On restart, use this entry point before exposing the saved task for work.
  Future<AgentExecutionCheckpoint?> reopen(String taskId) async {
    final checkpoint = load(taskId);
    if (checkpoint?.phase == AgentExecutionPhase.executing) {
      return advance(checkpoint!, AgentExecutionPhase.recovering);
    }
    return checkpoint;
  }

  /// The caller supplies an approval or reconciliation check for those steps.
  Future<AgentExecutionCheckpoint> advance(
    AgentExecutionCheckpoint expected,
    AgentExecutionPhase next, {
    void Function()? authorize,
    String? reconciledDispatchId,
  }) async {
    if ((next == AgentExecutionPhase.executing ||
            expected.phase == AgentExecutionPhase.recovering) &&
        authorize == null) {
      throw StateError('Approval or reconciliation is required.');
    }
    if (expected.phase == AgentExecutionPhase.recovering &&
        reconciledDispatchId != expected.dispatchId) {
      throw StateError('Recovery evidence must match the pending dispatch.');
    }
    final key = _key(expected.taskId);
    final raw = records.getString(key);
    if (raw == null ||
        jsonEncode(decode(raw, expected.taskId).toJson()) !=
            jsonEncode(expected.toJson())) {
      throw StateError('Execution checkpoint changed.');
    }
    final checkpoint = expected.advance(next);
    // Preserve the exact observed bytes for conflict detection, even when the
    // accepted JSON representation differs from our canonical writer.
    await records.commitRecords(
      expected: {key: raw},
      updates: {key: jsonEncode(checkpoint.toJson())},
      authorize: authorize ?? () {},
    );
    return checkpoint;
  }
}

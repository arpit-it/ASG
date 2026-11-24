// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'dart:convert';

import 'package:asg/models/agent_execution_checkpoint.dart';
import 'package:flutter_test/flutter_test.dart';

const maxExactRevision = 9007199254740991;

Map<String, Object?> checkpointRecord(Object? revision) => {
  'version': 1,
  'taskId': 'fixture',
  'revision': revision,
  'phase': 'executing',
};

void main() {
  test('unsafe decoded revision values are refused on every runtime', () {
    for (final revision in [
      maxExactRevision + 1,
      -1,
      1.5,
      double.infinity,
      double.nan,
      true,
      '3',
      null,
    ]) {
      expect(
        () => AgentExecutionCheckpoint.fromJson(checkpointRecord(revision)),
        throwsFormatException,
      );
    }
  });

  test('revision exhaustion refuses before replacing the checkpoint', () {
    final raw = checkpointRecord(maxExactRevision);
    final current = AgentExecutionCheckpoint.fromJson(raw);
    expect(
      () => current.advance(AgentExecutionPhase.recovering),
      throwsStateError,
    );
    expect(current.toJson(), raw);
    expect(current.dispatchId, 'fixture:9007199254740991');
  });

  test('last exact increment preserves the pending dispatch identity', () {
    final current = AgentExecutionCheckpoint.fromJson(
      checkpointRecord(maxExactRevision - 1),
    );
    final recovering = current.advance(AgentExecutionPhase.recovering);
    expect(recovering.revision, maxExactRevision);
    expect(recovering.dispatchId, current.dispatchId);
    expect(
      AgentExecutionCheckpoint.fromJson(recovering.toJson()).toJson(),
      recovering.toJson(),
    );
    expect(
      () => recovering.advance(AgentExecutionPhase.awaitingApproval),
      throwsStateError,
    );
  });

  test('unsafe JSON integers cannot become accepted rounded identities', () {
    for (final wire in [
      '9007199254740992',
      '9007199254740993',
      '9223372036854775807',
    ]) {
      final raw = jsonDecode(
        '{"version":1,"taskId":"fixture","revision":$wire,"phase":"executing"}',
      );
      expect(
        () => AgentExecutionCheckpoint.fromJson(raw),
        throwsFormatException,
        reason: wire,
      );
    }
    final valid = jsonDecode(
      '{"version":1,"taskId":"fixture","revision":9007199254740991,"phase":"executing"}',
    );
    expect(AgentExecutionCheckpoint.fromJson(valid).revision, maxExactRevision);
  });
}

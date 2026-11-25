// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'dart:convert';

import 'package:asg/models/agent_execution_checkpoint.dart';
import 'package:asg/models/agent_recovery_decision.dart';
import 'package:flutter_test/flutter_test.dart';

const maxExactRevision = 9007199254740991;

Map<String, Object?> checkpointRecord(Object? revision) => {
  'version': 1,
  'taskId': 'fixture',
  'revision': revision,
  'phase': 'executing',
};

RecoveryDispatchIdentity recoveryIdentity(int revision) =>
    RecoveryDispatchIdentity(
      taskId: 'fixture',
      dispatchRevision: revision,
      operation: RecoveryOperation.resolve,
      sourceFingerprint: 'a' * 64,
      approvalFingerprint: 'b' * 64,
      hostSessionId: 'fixture_host',
    );

void main() {
  test('recovery identities reject revisions outside the portable domain', () {
    for (final revision in [0, -1, maxExactRevision + 1]) {
      expect(() => recoveryIdentity(revision), throwsArgumentError);
    }
    for (final wire in ['9007199254740992', '9007199254740993']) {
      final revision = int.parse(wire);
      expect(
        () => recoveryIdentity(revision),
        throwsArgumentError,
        reason: wire,
      );
    }
  });

  test('safe recovery identities remain exact and distinct', () {
    for (final revision in [1, 3, maxExactRevision - 1, maxExactRevision]) {
      final current = recoveryIdentity(revision);
      expect(current.dispatchRevision, revision);
      expect(current.dispatchId, 'fixture:$revision');
      expect(current.matches(recoveryIdentity(revision)), isTrue);
    }
    final last = recoveryIdentity(maxExactRevision);
    expect(last.dispatchId, 'fixture:9007199254740991');
    expect(last.matches(recoveryIdentity(maxExactRevision - 1)), isFalse);
  });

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

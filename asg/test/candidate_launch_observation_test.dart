// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'dart:convert';

import 'package:asg/models/agent_recovery_decision.dart';
import 'package:asg/models/candidate_launch_observation.dart';
import 'package:asg/models/candidate_operation_receipt.dart';
import 'package:flutter_test/flutter_test.dart';

CandidateLaunchObservation observation({int digits = 1}) =>
    CandidateLaunchObservation(
      context: CandidateReceiptContext(
        dispatchId: 'run:${'1' * digits}',
        sourceFingerprint: 'a' * 64,
        approvalFingerprint: 'b' * 64,
        executionFingerprint: 'c' * 64,
        hostSessionId: 'host',
      ),
      operation: RecoveryOperation.resolve,
    );

void main() {
  test('roundtrip binds context and each supported operation', () {
    final original = observation();
    for (final operation in RecoveryOperation.values) {
      final raw = {...original.toJson(), 'operation': operation.name};
      expect(raw['observation'], 'commandRootCreated');
      final restored = CandidateLaunchObservation.fromJson(
        jsonDecode(jsonEncode(raw)),
      );
      expect(restored.context.matches(original.context), isTrue);
      expect(restored.operation, operation);
      expect(restored.toJson(), raw);
      restored.requirePublishable();
    }
  });

  test('schema refuses unknown facts and malformed values privately', () {
    final raw = observation().toJson();
    for (final invalid in [
      null,
      [],
      {...raw, 'version': true},
      {...raw, 'version': 1.0},
      {...raw, 'version': 2},
      {...raw, 'operation': 'PRIVATE_INPUT'},
      {...raw, 'operation': null},
      {...raw, 'observation': 'cleanupConfirmed'},
      {...raw, 'observation': 'ownedProcessCreated'},
      {...raw, 'context': 'PRIVATE_INPUT'},
      {...raw, 'context': <String, Object>{}},
      {...raw}..remove('context'),
      {...raw, 'pid': 123},
      {...raw, 'exitCode': 0},
      {...raw, 'cleanupConfirmed': true},
      {...raw, 'currentlyOwned': true},
    ]) {
      expect(
        () => CandidateLaunchObservation.fromJson(invalid),
        throwsA(
          isA<FormatException>()
              .having(
                (e) => e.message,
                'fixed diagnostic',
                'Invalid saved launch observation.',
              )
              .having((e) => e.source, 'private source', isNull),
        ),
      );
    }
  });

  test('publication enforces exact encoded observation metadata budget', () {
    final base = utf8.encode(jsonEncode(observation().toJson())).length;
    final digits = CandidateLaunchObservation.metadataByteLimit - base + 1;
    final boundary = observation(digits: digits);
    expect(
      utf8.encode(jsonEncode(boundary.toJson())).length,
      CandidateLaunchObservation.metadataByteLimit,
    );
    boundary.requirePublishable();
    expect(
      observation(digits: digits + 1).requirePublishable,
      throwsFormatException,
    );
  });
}

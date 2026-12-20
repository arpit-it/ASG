// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:convert';

import 'package:asg/models/imported_joint_dart_diagnostics.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';

import 'imported_joint_dart_diagnostics_test.dart'
    show suppliedFinding, suppliedRequest, suppliedResult;

void main() {
  test('joint refusals match Python and grant no authority', () {
    const reasons = [
      'cleanup_uncertain',
      'deadline',
      'descriptor_limit',
      'input_changed',
      'invalid_output',
      'output_limit',
      'pending_copy',
      'protocol',
      'stopped',
      'unavailable',
      'unsupported_host',
      'unsupported_sdk',
    ];
    expect(
      ImportedJointDartDiagnosticsObservation.refusalReasons,
      reasons.toSet(),
    );
    final request = suppliedRequest();
    final frames = <String>[];
    for (final reason in reasons) {
      final stopped = reason == 'stopped';
      final frame = {
        ...suppliedResult(request),
        'status': stopped ? 'stopped' : 'unavailable',
        'reason': reason,
        'protocol_version': null,
      };
      final parsed = ImportedJointDartDiagnosticsObservation.fromJson(
        jsonEncode(frame),
        request: request,
      );
      frames.add(parsed.recordJson);
      expect(parsed.reason, reason);
      expect(parsed.status.name, frame['status']);
      expect(parsed.cleanupUncertain, reason == 'cleanup_uncertain');
      expect(parsed.diagnostics, isEmpty);
      expect([
        parsed.completed,
        parsed.sourceVerified,
        parsed.verifiesProject,
        parsed.authorizesRead,
        parsed.authorizesExecution,
        parsed.authorizesProjectExecution,
        parsed.authorizesMutation,
      ], everyElement(isFalse));
      for (final change in [
        {'status': stopped ? 'unavailable' : 'stopped'},
        {'reason': 'unknown'},
        {'protocol_version': '1.40.1'},
        {
          'diagnostics': [suppliedFinding(0, 1, 1)],
        },
        {'execution_authorized': true},
        {'mutation_authorized': true},
      ]) {
        expect(
          () => ImportedJointDartDiagnosticsObservation.fromJson(
            jsonEncode({...frame, ...change}),
            request: request,
          ),
          throwsFormatException,
          reason: '$reason ${change.keys.single}',
        );
      }
    }
    // Python uses the same sorted frames with no trailing newline.
    expect(
      sha256.convert(utf8.encode(frames.join('\n'))).toString(),
      '00d5b0490f0c3a5c993b40efc881e43f05dcae916176a425c54a3f7ab74a3752',
    );
  });
}

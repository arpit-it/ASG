// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:asg/models/imported_joint_dart_sdk_review.dart';
import 'package:asg/models/imported_joint_commit_edit_comparison_observation.dart';

import 'imported_joint_commit_edit_comparison_request_test.dart' show intent;
import 'imported_joint_commit_edit_comparison_observation_test.dart'
    show receipt;

ImportedJointDartSdkReviewRequest sdkRequest({String sdk = '/sdk'}) {
  final c = intent();
  return ImportedJointDartSdkReviewRequest.create(
    copyHistory: c.copyHistory,
    editHistory: c.editHistory,
    compared: c,
    observation: ImportedJointCommitEditComparisonObservation.fromJson(
      jsonEncode(receipt(c)),
      request: c,
    ),
    python: c.python,
    sdkRoot: sdk,
    reviewId: 'a' * 32,
  );
}

Map<String, Object?> refusedSdk(ImportedJointDartSdkReviewRequest r) => {
  ...r.responseBinding,
  'status': 'refused',
  'reason': 'stopped',
  'sdk_identity': null,
  'descriptor_peak': null,
  'read_bytes': null,
  'metadata_bytes': null,
  'source_verified': false,
  'project_verified': false,
  'mutation_authorized': false,
  'execution_authorized': false,
  'recorded_at': DateTime.utc(2026, 12, 17).toIso8601String(),
};
void main() {
  test(
    'strict nested joint SDK capsule retains provenance without consent',
    () {
      final r = sdkRequest();
      expect(r.authorizesRead, false);
      expect(r.authorizesExecution, false);
      expect(r.responseBinding['document_context_sha256'], isNotNull);
      expect(r.responseBinding['joint_history_sha256'], isNotNull);
      final c = r.comparison;
      expect(
        ImportedJointDartSdkReviewRequest.restore(
          r.requestJson,
          copyHistory: c.copyHistory,
          editHistory: c.editHistory,
          compared: c,
          observation: r.comparisonObservation,
          python: c.python,
        ).requestJson,
        r.requestJson,
      );
      final data = jsonDecode(r.requestJson) as Map<String, dynamic>;
      data['unknown_authority'] = true;
      expect(
        () => ImportedJointDartSdkReviewRequest.restore(
          jsonEncode(data),
          copyHistory: c.copyHistory,
          editHistory: c.editHistory,
          compared: c,
          observation: r.comparisonObservation,
          python: c.python,
        ),
        throwsFormatException,
      );
    },
  );
  for (final target in ['/project', '/output', '/trusted', '/sdk.app']) {
    test(
      'SDK protected root refuses $target',
      () => expect(() => sdkRequest(sdk: target), throwsFormatException),
    );
  }
  test('response mutation cannot retain reviewed or refusal provenance', () {
    final r = sdkRequest(), d = refusedSdk(sdkRequest());
    expect(
      ImportedJointDartSdkReviewObservation.fromJson(
        jsonEncode(d),
        request: r,
      ).reviewed,
      false,
    );
    d['document_context_sha256'] = '0' * 64;
    expect(
      () => ImportedJointDartSdkReviewObservation.fromJson(
        jsonEncode(d),
        request: r,
      ),
      throwsFormatException,
    );
  });
}

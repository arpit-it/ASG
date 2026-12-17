// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:asg/models/imported_joint_commit_copy_record.dart';
import 'package:asg/models/imported_joint_commit_edit_record.dart';
import 'package:asg/models/imported_joint_commit_edit_request.dart';
import 'package:asg/models/imported_joint_commit_edit_observation.dart';
import 'package:asg/models/imported_joint_commit_edit_comparison_request.dart';

import 'imported_joint_commit_edit_wire_test.dart'
    show jointEditRequest, jointEditReceiptData;

final at = DateTime.utc(2026, 11, 22);
ImportedJointCommitEditObservation jointEditReceipt(
  ImportedJointCommitEditRequest r,
) => ImportedJointCommitEditObservation.fromJson(
  jsonEncode(jointEditReceiptData(r)),
  request: r,
);
ImportedJointCommitEditRecord history(ImportedJointCommitEditRequest r) =>
    ImportedJointCommitEditRecord.empty(r.root)
        .begin(r, at)
        .settle(r, jointEditReceipt(r), at);
ImportedJointCommitEditComparisonRequest intent({
  ImportedJointCommitCopyRecord? copies,
  ImportedJointCommitEditRecord? edits,
  String? selected,
  String python = '/trusted/current-python',
  String id = 'f',
}) {
  final r = jointEditRequest();
  return ImportedJointCommitEditComparisonRequest.create(
    copyHistory: copies ?? r.copyHistory,
    editHistory: edits ?? history(r),
    selectedAttemptId: selected ?? r.attemptId,
    python: python,
    comparisonId: id * 32,
  );
}

ImportedJointCommitEditComparisonRequest restore(
  String raw, {
  ImportedJointCommitCopyRecord? copies,
  ImportedJointCommitEditRecord? edits,
  String python = '/trusted/current-python',
}) {
  final r = jointEditRequest();
  return ImportedJointCommitEditComparisonRequest.restore(
    raw,
    copyHistory: copies ?? r.copyHistory,
    editHistory: edits ?? history(r),
    python: python,
  );
}

void main() {
  test('exact real joint predecessor pair compactly binds all provenance without bodies or authority', () {
    final r = intent(),
        d = jsonDecode(r.requestJson) as Map<String, dynamic>,
        edit = jointEditRequest();
    expect(restore(r.requestJson).matches(r), isTrue);
    expect(
      d['document_context_sha256'],
      edit.saved.proposal.context.documentContextDigest,
    );
    expect(d['fresh_read_request_sha256'], edit.reviewed.digest);
    expect(
      d['fresh_read_receipt_sha256'],
      sha256.convert(utf8.encode(edit.observation.recordJson)).toString(),
    );
    expect(d['joint_context_sha256'], edit.saved.proposal.context.digest);
    expect(d['joint_plan_sha256'], edit.saved.proposal.planDigest);
    expect(d['joint_history_sha256'], edit.saved.digest);
    expect(d.containsKey('replacement'), isFalse);
    expect(d.containsKey('source_request'), isFalse);
    expect(d.containsKey('documents'), isFalse);
    expect(r.authorizesRead, isFalse);
    expect(r.authorizesExecution, isFalse);
    expect(r.authorizesMutation, isFalse);
    expect(r.refusalEnvelopeBytes, lessThanOrEqualTo(32768));
  });
  test(
    'every exact serialized identity and framing mutation refuses restoration',
    () {
      final r = intent(), d = jsonDecode(r.requestJson) as Map<String, dynamic>;
      for (final key in d.keys) {
        final changed = Map<String, dynamic>.of(d);
        final value = changed[key];
        changed[key] = value is bool
            ? !value
            : value is int
            ? value + 1
            : '$value-changed';
        expect(
          () => restore(jsonEncode(changed)),
          throwsFormatException,
          reason: key,
        );
        final missing = Map<String, dynamic>.of(d)..remove(key);
        expect(
          () => restore(jsonEncode(missing)),
          throwsFormatException,
          reason: key,
        );
      }
      for (final raw in [
        '${r.requestJson}\n',
        r.requestJson.replaceFirst('"version":1', '"version":1.0'),
        r.requestJson.replaceFirst('"version":1', '"version":true'),
        r.requestJson.replaceFirst('"version":1', '"version":1,"version":1'),
        'x' * 32769,
      ]) {
        expect(() => restore(raw), throwsFormatException);
      }
    },
  );
  test('cold pair selection requires prepared exact journals and selected attempt without recovery', () {
    final edit = jointEditRequest();
    for (final journal in [
      ImportedJointCommitEditRecord.empty(edit.root),
      ImportedJointCommitEditRecord.empty(edit.root).begin(edit, at),
    ]) {
      expect(() => intent(edits: journal), throwsFormatException);
    }
    expect(() => intent(selected: 'a' * 32), throwsFormatException);
    expect(
      () => intent(copies: ImportedJointCommitCopyRecord.empty(edit.root)),
      throwsFormatException,
    );
    expect(
      () => intent(
        copies: ImportedJointCommitCopyRecord.empty(edit.root)
            .begin(edit.copyHistory.lastPrepared!.request, at),
      ),
      throwsFormatException,
    );
  });
  test(
    'unsafe runtime and overlapping identity paths refuse before any read',
    () {
      for (final python in [
        '/project/python',
        '/common/python',
        '/output/python',
        '/proposed-output/python',
        'relative',
        '/trusted/python\n',
      ]) {
        expect(
          () => intent(python: python),
          throwsFormatException,
          reason: python,
        );
      }
      expect(() => intent(id: '0'), throwsFormatException);
      expect(
        () => ImportedJointCommitEditComparisonRequest.create(
          copyHistory: jointEditRequest().copyHistory,
          editHistory: history(jointEditRequest()),
          selectedAttemptId: jointEditRequest().attemptId,
          python: '/trusted/current-python',
          comparisonId: 'a' * 32 + '\n',
        ),
        throwsFormatException,
      );
    },
  );
}

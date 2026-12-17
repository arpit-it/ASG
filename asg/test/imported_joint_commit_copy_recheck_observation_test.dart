// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:convert';

import 'package:asg/models/imported_joint_commit_copy_record.dart';
import 'package:asg/models/imported_joint_commit_copy_recheck_observation.dart';
import 'package:asg/models/imported_joint_commit_copy_recheck_request.dart';
import 'package:flutter_test/flutter_test.dart';

import 'imported_joint_commit_copy_wire_test.dart' show jointCopyRequest;
import 'imported_joint_commit_copy_wire_test.dart' show linkedCopyReceipt;

ImportedJointCommitCopyRecheckRequest jointRecheckIntent() {
  final copy = jointCopyRequest(), at = DateTime.utc(2026, 11, 22);
  return ImportedJointCommitCopyRecheckRequest.create(
    history: ImportedJointCommitCopyRecord.empty('/project')
        .begin(copy, at)
        .settle(copy, linkedCopyReceipt(copy), at),
    python: '/trusted/python3',
    recheckId: 'c' * 32,
  );
}

Map<String, Object?> jointRecheckReceiptData(
  ImportedJointCommitCopyRecheckRequest r,
) => {
  'version': 1,
  'scope': 'imported-joint-commit-copy-recheck',
  'recheck_profile': ImportedJointCommitCopyRecheckRequest.profile,
  'request_sha256': r.digest,
  'recheck_id': r.recheckId,
  'root': r.root,
  'metadata_root': r.metadataRoot,
  'common_root': r.commonRoot,
  'python': r.python,
  'copy_path': r.copyPath,
  'copy_history_sha256': r.historyDigest,
  'copy_request_sha256': r.copyRequestDigest,
  'copy_receipt_sha256': r.copyReceiptDigest,
  'copy_attempt_id': r.copyAttemptId,
  'source_request_sha256': r.prepared.request.sourceRequestDigest,
  'source_record_sha256': r.prepared.request.sourceRecordDigest,
  'joint_context_sha256': r.prepared.request.contextDigest,
  'document_context_sha256': r.prepared.request.documentContextDigest,
  'joint_plan_sha256': r.prepared.request.planDigest,
  'joint_proposal_sha256': r.prepared.request.proposalDigest,
  'joint_history_sha256': r.prepared.request.historyDigest,
  'commit': r.commit,
  'expected_tree': r.tree,
  'expected_fingerprint': r.expectedFingerprint,
  'expected_files': r.expectedFiles,
  'expected_directories': r.expectedDirectories,
  'expected_bytes': r.expectedBytes,
  'status': 'matching',
  'observed_tree': r.tree,
  'observed_fingerprint': r.expectedFingerprint,
  'files': r.expectedFiles,
  'directories': r.expectedDirectories,
  'bytes': r.expectedBytes,
  'descriptor_peak': 12,
  'reason': null,
  'source_verified': false,
  'mutation_authorized': false,
  'execution_authorized': false,
  'working_tree': 'unknown',
  'conflict': 'unknown',
  'recorded_at': DateTime.utc(2026, 11, 22).toIso8601String(),
};

void main() {
  test('matching receipt is dated and bound with no future authority', () {
    final r = jointRecheckIntent(),
        data = jointRecheckReceiptData(jointRecheckIntent());
    final value = ImportedJointCommitCopyRecheckObservation.fromJson(
      jsonEncode(data),
      request: r,
    );
    expect(value.status, ImportedJointCommitCopyRecheckStatus.matching);
    expect(value.recordJson, jsonEncode(data));
    expect(value.recordedAt, DateTime.utc(2026, 11, 22));
    expect(value.requestDigest, r.digest);
    expect(value.files, r.expectedFiles);
    expect(value.directories, r.expectedDirectories);
    expect(value.bytes, r.expectedBytes);
    expect(value.observedTree, r.tree);
    expect(value.sourceVerified, false);
    expect(value.authorizesMutation, false);
    expect(value.authorizesExecution, false);
    expect(value.authorizesCommit, false);
    expect(value.authorizesModelSharing, false);
    expect(value.workingTree, 'unknown');
    expect(value.conflict, 'unknown');
  });
  test(
    'stable changed observations include empty trees and exact narrow caps',
    () {
      final r = jointRecheckIntent();
      for (final facts in [
        {'files': 0, 'directories': 1, 'bytes': 0},
        {'files': 2048, 'directories': 128, 'bytes': 262144},
      ]) {
        final data = jointRecheckReceiptData(r)
          ..addAll({
            'status': 'changed',
            'observed_tree': facts['files'] == 0
                ? '4b825dc642cb6eb9a060e54bf8d69288fbee4904'
                : 'a' * 40,
            'observed_fingerprint': 'd' * 64,
            ...facts,
            'descriptor_peak': 128,
          });
        final value = ImportedJointCommitCopyRecheckObservation.fromJson(
          jsonEncode(data),
          request: r,
        );
        expect(value.status, ImportedJointCommitCopyRecheckStatus.changed);
        expect(value.files, facts['files']);
      }
    },
  );
  test('all refusals suppress all observed facts including late cleanup uncertainty', () {
    final r = jointRecheckIntent();
    for (final reason
        in ImportedJointCommitCopyRecheckObservation.refusalReasons) {
      final data = jointRecheckReceiptData(r)
        ..addAll({
          'status': 'refused',
          'reason': reason,
          'observed_tree': null,
          'observed_fingerprint': null,
          'files': null,
          'directories': null,
          'bytes': null,
          'descriptor_peak': null,
        });
      final value = ImportedJointCommitCopyRecheckObservation.fromJson(
        jsonEncode(data),
        request: r,
      );
      expect(value.cleanupUncertain, reason == 'cleanup_uncertain');
      for (final entry in {
        'observed_tree': r.tree,
        'observed_fingerprint': r.expectedFingerprint,
        'files': 1,
        'directories': 1,
        'bytes': 0,
        'descriptor_peak': 1,
      }.entries) {
        expect(
          () => ImportedJointCommitCopyRecheckObservation.fromJson(
            jsonEncode({...data, entry.key: entry.value}),
            request: r,
          ),
          throwsFormatException,
        );
      }
    }
  });
  test('identity authority schema and canonical framing changes refuse', () {
    final r = jointRecheckIntent(),
        data = jointRecheckReceiptData(jointRecheckIntent());
    void refuses(String raw) => expect(
      () => ImportedJointCommitCopyRecheckObservation.fromJson(raw, request: r),
      throwsFormatException,
    );
    for (final key in data.keys.takeWhile((k) => k != 'status')) {
      final value = data[key];
      refuses(
        jsonEncode({...data, key: value is int ? value + 1 : '${value}x'}),
      );
    }
    for (final key in [
      'source_verified',
      'mutation_authorized',
      'execution_authorized',
    ]) {
      refuses(jsonEncode({...data, key: true}));
    }
    refuses(jsonEncode({...data, 'extra': false}));
    refuses(jsonEncode({...data, 'working_tree': 'clean'}));
    refuses(jsonEncode({...data, 'conflict': 'none'}));
    refuses(jsonEncode({...data, 'version': 1.0}));
    refuses(jsonEncode({...data, 'recorded_at': '2026-11-22T00:00:00Z'}));
    refuses('{"version":1,${jsonEncode(data).substring(1)}');
    refuses(const JsonEncoder.withIndent(' ').convert(data));
    refuses('${jsonEncode(data)}\n');
    refuses(' ' * 32769);
    final reordered = {
      for (final key in data.keys.toList().reversed) key: data[key],
    };
    refuses(jsonEncode(reordered));
    refuses(jsonEncode({...data, 'reason': 'é' * 17000}));
  });
  test('inconsistent matching changed and numeric facts refuse', () {
    final r = jointRecheckIntent(),
        data = jointRecheckReceiptData(jointRecheckIntent());
    for (final change in [
      {'status': 'changed'},
      {'reason': 'stopped'},
      {'status': 'prepared'},
      {'observed_tree': 'a' * 40},
      {'observed_fingerprint': 'd' * 64},
      {'files': r.expectedFiles + 1},
      {'directories': r.expectedDirectories + 1},
      {'bytes': r.expectedBytes + 1},
      {'descriptor_peak': 129},
      {'descriptor_peak': 0},
      {'files': true},
      {'directories': 1.0},
      {'bytes': 262145},
      {'observed_tree': 'z' * 40},
      {'observed_fingerprint': 'D' * 64},
    ]) {
      expect(
        () => ImportedJointCommitCopyRecheckObservation.fromJson(
          jsonEncode({...data, ...change}),
          request: r,
        ),
        throwsFormatException,
      );
    }
    final changed = {
      ...data,
      'status': 'changed',
      'observed_fingerprint': 'd' * 64,
    };
    for (final change in [
      {'observed_tree': '4b825dc642cb6eb9a060e54bf8d69288fbee4904'},
      {'files': 1, 'bytes': 32769},
      {'files': -1},
      {'files': 2049},
      {'directories': 0},
      {'directories': 129},
      {'bytes': -1},
      {'bytes': 262145},
      {'files': 0, 'bytes': 1},
    ]) {
      expect(
        () => ImportedJointCommitCopyRecheckObservation.fromJson(
          jsonEncode({...changed, ...change}),
          request: r,
        ),
        throwsFormatException,
      );
    }
  });
}

// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:asg/models/imported_joint_commit_edit_request.dart';
import 'package:asg/models/imported_joint_commit_edit_observation.dart';
import 'package:asg/models/imported_joint_commit_edit_record.dart';
import 'package:asg/models/imported_joint_commit_copy_recheck_observation.dart';

import 'imported_joint_commit_copy_recheck_observation_test.dart'
    show jointRecheckIntent, jointRecheckReceiptData;

ImportedJointCommitEditRequest jointEditRequest({
  String destination = '/proposed-output',
}) {
  final read = jointRecheckIntent();
  final saved = read.history.lastPrepared!.request.saved;
  return ImportedJointCommitEditRequest.create(
    copyHistory: read.history,
    saved: saved,
    currentPlan: saved.proposal.plan,
    reviewed: read,
    observation: ImportedJointCommitCopyRecheckObservation.fromJson(
      jsonEncode(jointRecheckReceiptData(read)),
      request: read,
    ),
    python: read.python,
    destination: destination,
    attemptId: 'd' * 32,
  );
}

Map<String, Object?> jointEditReceiptData(
  ImportedJointCommitEditRequest r, {
  String? reason,
}) => {
  'version': 1,
  'scope': 'imported-joint-commit-edit',
  'edit_profile': ImportedJointCommitEditRequest.profile,
  'request_sha256': r.digest,
  'attempt_id': r.attemptId,
  'root': r.root,
  'metadata_root': r.metadataRoot,
  'common_root': r.commonRoot,
  'python': r.python,
  'source_copy': r.sourceCopy,
  'destination': r.destination,
  'commit': r.commit,
  'original_tree': r.tree,
  'expected_source_fingerprint': r.expectedSourceFingerprint,
  'copy_history_sha256': r.copyHistoryDigest,
  'recheck_request_sha256': r.reviewed.digest,
  'recheck_observation_sha256': sha256
      .convert(utf8.encode(r.observation.recordJson))
      .toString(),
  'joint_history_sha256': r.historyDigest,
  'source_request_sha256': (jsonDecode(
    r.requestJson,
  ) as Map<String, dynamic>)['source_request_sha256'],
  'source_record_sha256': (jsonDecode(
    r.requestJson,
  ) as Map<String, dynamic>)['source_record_sha256'],
  'joint_context_sha256': (jsonDecode(
    r.requestJson,
  ) as Map<String, dynamic>)['joint_context_sha256'],
  'document_context_sha256': (jsonDecode(
    r.requestJson,
  ) as Map<String, dynamic>)['document_context_sha256'],
  'joint_plan_sha256':
      (jsonDecode(r.requestJson) as Map<String, dynamic>)['joint_plan_sha256'],
  'joint_proposal_sha256': (jsonDecode(
    r.requestJson,
  ) as Map<String, dynamic>)['joint_proposal_sha256'],
  'copy_request_sha256': (jsonDecode(
    r.requestJson,
  ) as Map<String, dynamic>)['copy_request_sha256'],
  'copy_receipt_sha256': (jsonDecode(
    r.requestJson,
  ) as Map<String, dynamic>)['copy_receipt_sha256'],
  'copy_attempt_id':
      (jsonDecode(r.requestJson) as Map<String, dynamic>)['copy_attempt_id'],

  'selected_path': r.selectedPath,
  'selected_mode': r.mode,
  'before_sha256': r.beforeHash,
  'after_sha256': r.afterHash,
  'after_byte_length': r.afterByteLength,
  'manifest_files': r.manifestFiles,
  'manifest_directories': r.manifestDirectories,
  'expected_proposed_bytes': r.expectedProposedBytes,
  'status': reason == null ? 'prepared' : 'refused',
  'reason': reason,
  'run_name': 'asg-self-candidate-1234abcd',
  'copy_path': reason == null
      ? '${r.destination}/asg-self-candidate-1234abcd/source-${r.commit}'
      : null,
  'fingerprint': reason == null ? 'd' * 64 : null,
  'tree': reason == null ? 'a' * 40 : null,
  'files': reason == null ? r.manifestFiles : null,
  'directories': reason == null ? r.manifestDirectories : null,
  'bytes': reason == null ? r.expectedProposedBytes : null,
  'changed_files': reason == null ? 1 : null,
  'added_files': reason == null ? 0 : null,
  'removed_files': reason == null ? 0 : null,
  'executable_changes': reason == null ? 0 : null,
  'descriptor_peak': reason == null ? 12 : null,
  'source_verified': false,
  'original_mutation_authorized': false,
  'execution_authorized': false,
  'working_tree': 'unknown',
  'conflict': 'unknown',
  'recorded_at': DateTime.utc(2026, 11, 22).toIso8601String(),
};
ImportedJointCommitEditObservation jointEditReceipt(
  ImportedJointCommitEditRequest r, {
  String? reason,
}) => ImportedJointCommitEditObservation.fromJson(
  jsonEncode(jointEditReceiptData(r, reason: reason)),
  request: r,
);
void main() {
  test('joint proposed-copy request and journal bind complete historical lineage without authority', () {
    final request = jointEditRequest();
    final d = jsonDecode(request.requestJson) as Map<String, dynamic>;
    expect(d['edit_profile'], 'explicit-joint-isolated-proposal-v1');
    expect(
      d['document_context_sha256'],
      request.saved.proposal.context.documentContextDigest,
    );
    expect(d['replacement'], request.saved.proposal.replacement);
    expect(request.authorizesMutation, false);
    expect(request.authorizesExecution, false);
    final journal = ImportedJointCommitEditRecord.empty(request.root)
        .begin(request, DateTime.utc(2026, 12, 18));
    expect(
      ImportedJointCommitEditRecord.decode(journal.recordJson)
          .latest!
          .request
          .requestJson,
      request.requestJson,
    );
    expect(journal.needsRecovery, true);
  });
  for (final path in [
    '/project',
    '/project/sub',
    '/output',
    '/trusted',
    '/proposed.app',
    '//other',
    '/other/../bad',
  ]) {
    test('protected target $path refuses', () {
      expect(() => jointEditRequest(destination: path), throwsFormatException);
    });
  }
  test('joint receipts reject unknown/cross-profile provenance', () {
    final r = jointEditRequest();
    final value = jointEditReceiptData(r);
    expect(jointEditReceipt(r).requestDigest, r.digest);
    expect(
      () => ImportedJointCommitEditObservation.fromJson(
        jsonEncode({
          ...value,
          'edit_profile': 'explicit-linked-isolated-proposal-v1',
        }),
        request: r,
      ),
      throwsFormatException,
    );
    for (final key in [
      'joint_context_sha256',
      'document_context_sha256',
      'joint_plan_sha256',
      'joint_proposal_sha256',
      'joint_history_sha256',
      'copy_request_sha256',
    ]) {
      expect(
        () => ImportedJointCommitEditObservation.fromJson(
          jsonEncode({...value, key: '0' * 64}),
          request: r,
        ),
        throwsFormatException,
      );
    }
    final pending = ImportedJointCommitEditRecord.empty(r.root)
        .begin(r, DateTime.utc(2026, 12, 18));
    expect(
      () => ImportedJointCommitEditRecord.decode(
        pending.recordJson.replaceFirst('"version":1', '"version":1.0'),
      ),
      throwsFormatException,
    );
  });
}

// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:asg/models/imported_linked_commit_copy_request.dart';
import 'package:asg/models/imported_linked_commit_copy_observation.dart';

import 'imported_linked_commit_copy_request_test.dart' show linkedCopyIntent;

Map<String, dynamic> linkedCopyReceiptData(
  ImportedLinkedCommitCopyRequest r, {
  String? reason,
}) {
  final prepared = reason == null;
  final source = jsonDecode(r.sourceRequestJson) as Map<String, dynamic>;
  return {
    'version': 1,
    'scope': 'imported-linked-commit-copy',
    'copy_profile': ImportedLinkedCommitCopyRequest.profile,
    'request_sha256': r.digest,
    'attempt_id': r.attemptId,
    'root': r.root,
    'metadata_root': r.metadataRoot,
    'common_root': r.commonRoot,
    'destination': r.destination,
    'commit': r.commit,
    'tree': r.tree,
    'source_request_sha256': r.sourceRequestDigest,
    'source_record_sha256': r.sourceRecordDigest,
    'context_sha256': r.contextDigest,
    'plan_sha256': r.planDigest,
    'proposal_sha256': r.proposalDigest,
    'history_sha256': r.historyDigest,
    'manifest_sha256': r.manifestDigest,
    'manifest_files': r.manifestFiles,
    'manifest_directories': r.manifestDirectories,
    'status': prepared ? 'prepared' : 'refused',
    'reason': reason,
    'run_name': 'asg-self-candidate-abcdef12',
    'copy_path': prepared
        ? '${r.destination}/asg-self-candidate-abcdef12/source-${r.commit}'
        : null,
    'fingerprint': prepared ? 'f' * 64 : null,
    'files': prepared ? r.manifestFiles : null,
    'directories': prepared ? r.manifestDirectories : null,
    'bytes': prepared ? 1024 : null,
    'index_sha256': prepared ? r.sourceRequest.indexHash : null,
    'index_byte_length': prepared ? r.sourceRequest.indexByteLength : null,
    'layout_acquisition': prepared ? source['layout_acquisition'] : null,
    'object_acquisition': prepared
        ? {
            'profile': 'bounded-loose-pack2-index2-v1',
            'loose_object_count': 5,
            'packed_object_count': 0,
            'encoded_bytes': 0,
            'expanded_bytes': 2048,
            'max_delta_depth': 0,
            'indexes': [],
            'whole_pack_integrity_verified': false,
          }
        : null,
    'object_count': prepared ? 5 : null,
    'object_bytes': prepared ? 2048 : null,
    'descriptor_peak': prepared ? 128 : null,
    'source_verified': false,
    'applies_replacement': false,
    'working_tree': 'unknown',
    'conflict': 'unknown',
    'recorded_at': DateTime.utc(2026, 11, 22).toIso8601String(),
  };
}

ImportedLinkedCommitCopyObservation linkedCopyReceipt(
  ImportedLinkedCommitCopyRequest r, {
  String? reason,
}) => ImportedLinkedCommitCopyObservation.fromJson(
  jsonEncode(linkedCopyReceiptData(r, reason: reason)),
  request: r,
);
void main() {
  test('prepared receipt binds all facts without granting authority', () {
    final r = linkedCopyIntent(), o = linkedCopyReceipt(linkedCopyIntent());
    expect(o.status, ImportedLinkedCommitCopyStatus.prepared);
    expect(o.reportedRun(r), '${r.destination}/asg-self-candidate-abcdef12');
    expect(o.reportedRun(linkedCopyIntent(id: 'b' * 32)), isNull);
    expect([
      o.sourceVerified,
      o.appliesReplacement,
      o.authorizesCopy,
      o.authorizesMutation,
      o.authorizesExecution,
      o.authorizesCommit,
    ], everyElement(false));
  });
  test(
    'tampered request facts counts proof authority and budgets fail closed',
    () {
      final r = linkedCopyIntent();
      final changes = <String, Object?>{
        'version': 1.0,
        'scope': 'imported-commit-copy',
        'copy_profile': 'old',
        'request_sha256': '0' * 64,
        'attempt_id': 'b' * 32,
        'root': '/other',
        'metadata_root': '/other',
        'common_root': '/other',
        'destination': '/other',
        'commit': '0' * 40,
        'tree': '0' * 40,
        'source_request_sha256': '0' * 64,
        'source_record_sha256': '0' * 64,
        'context_sha256': '0' * 64,
        'plan_sha256': '0' * 64,
        'proposal_sha256': '0' * 64,
        'history_sha256': '0' * 64,
        'manifest_sha256': '0' * 64,
        'manifest_files': 2.0,
        'manifest_directories': 2.0,
        'reason': 'cleanup_uncertain',
        'run_name': 'other',
        'copy_path': '/other',
        'fingerprint': 'x',
        'files': true,
        'directories': 0,
        'bytes': 262145,
        'index_sha256': '0' * 64,
        'index_byte_length': 1,
        'layout_acquisition': {},
        'object_count': 4,
        'object_bytes': 1,
        'descriptor_peak': 129,
        'source_verified': true,
        'applies_replacement': true,
        'working_tree': 'clean',
        'conflict': 'none',
        'recorded_at': '2026-11-22',
      };
      for (final e in changes.entries) {
        final d = linkedCopyReceiptData(r)..[e.key] = e.value;
        expect(
          () => ImportedLinkedCommitCopyObservation.fromJson(
            jsonEncode(d),
            request: r,
          ),
          throwsFormatException,
          reason: e.key,
        );
      }
    },
  );
  test('refusal retains inspectable run only and strict canonical wire', () {
    final r = linkedCopyIntent(),
        o = linkedCopyReceipt(linkedCopyIntent(), reason: 'cleanup_uncertain');
    expect(o.cleanupUncertain, true);
    expect(o.copyPath, isNull);
    final d = linkedCopyReceiptData(r, reason: 'stopped')..['bytes'] = 0;
    expect(
      () => ImportedLinkedCommitCopyObservation.fromJson(
        jsonEncode(d),
        request: r,
      ),
      throwsFormatException,
    );
    final raw = linkedCopyReceipt(r).recordJson;
    for (final bad in [
      ' $raw',
      raw.replaceFirst('"version":1', '"version":1,"version":1'),
      raw.replaceFirst('"version":1', '"unknown":0,"version":1'),
      ' ' * 32769,
    ]) {
      expect(
        () => ImportedLinkedCommitCopyObservation.fromJson(bad, request: r),
        throwsFormatException,
      );
    }
  });
  test('nested acquisition canonicality and independent bounds are strict', () {
    final r = linkedCopyIntent();
    for (final pair in <List<Object>>[
      ['loose_object_count', 71],
      ['expanded_bytes', 262145],
      ['whole_pack_integrity_verified', true],
      ['max_delta_depth', 1],
    ]) {
      final d = linkedCopyReceiptData(r);
      (d['object_acquisition'] as Map<String, dynamic>)[pair[0] as String] =
          pair[1];
      expect(
        () => ImportedLinkedCommitCopyObservation.fromJson(
          jsonEncode(d),
          request: r,
        ),
        throwsFormatException,
      );
    }
    final d = linkedCopyReceiptData(r),
        a = d['object_acquisition'] as Map<String, dynamic>;
    d['object_acquisition'] = {
      for (final k in a.keys.toList().reversed) k: a[k],
    };
    expect(
      () => ImportedLinkedCommitCopyObservation.fromJson(
        jsonEncode(d),
        request: r,
      ),
      throwsFormatException,
    );
  });
}

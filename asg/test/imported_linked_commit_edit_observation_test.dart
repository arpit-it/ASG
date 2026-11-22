// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:asg/models/imported_linked_commit_edit_request.dart';
import 'package:asg/models/imported_linked_commit_edit_observation.dart';
import 'package:flutter_test/flutter_test.dart';

import 'imported_linked_commit_edit_request_test.dart'
    show editBasis, editRequest;

Map<String, Object?> linkedEditReceiptData(
  ImportedLinkedCommitEditRequest r, {
  String? reason,
}) => {
  'version': 1,
  'scope': 'imported-linked-commit-edit',
  'edit_profile': ImportedLinkedCommitEditRequest.profile,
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
  'proposal_history_sha256': r.historyDigest,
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
ImportedLinkedCommitEditObservation linkedEditReceipt(
  ImportedLinkedCommitEditRequest r, {
  String? reason,
}) => ImportedLinkedCommitEditObservation.fromJson(
  jsonEncode(linkedEditReceiptData(r, reason: reason)),
  request: r,
);
void main() {
  test(
    'prepared output is exact request-bound dated data without authority',
    () {
      final r = editRequest(editBasis()),
          v = linkedEditReceipt(editRequest(editBasis()));
      expect(v.status, ImportedLinkedCommitEditStatus.prepared);
      expect(v.bytes, r.expectedProposedBytes);
      expect(v.files, r.manifestFiles);
      expect(v.directories, r.manifestDirectories);
      expect(v.fingerprint, isNot(r.expectedSourceFingerprint));
      expect(v.tree, isNot(r.tree));
      expect(v.recordJson, jsonEncode(linkedEditReceiptData(r)));
      expect(v.reportedRun(r), '${r.destination}/${v.runName}');
      expect(v.reportedRun(editRequest(editBasis(), attempt: 'e')), isNull);
      expect(v.sourceVerified, false);
      expect(v.authorizesMutation, false);
      expect(v.authorizesExecution, false);
      expect(v.authorizesCommit, false);
      expect(v.authorizesModelSharing, false);
      expect(v.workingTree, 'unknown');
      expect(v.conflict, 'unknown');
    },
  );
  test('refusals including cleanup uncertainty retain at most run identity and no prepared facts', () {
    final r = editRequest(editBasis());
    for (final reason in ImportedLinkedCommitEditObservation.refusalReasons) {
      final d = linkedEditReceiptData(r, reason: reason),
          v = linkedEditReceipt(r, reason: reason);
      expect(v.status, ImportedLinkedCommitEditStatus.refused);
      expect(v.cleanupUncertain, reason == 'cleanup_uncertain');
      expect(v.copyPath, isNull);
      expect(v.fingerprint, isNull);
      expect(v.tree, isNull);
      for (final key in [
        'copy_path',
        'fingerprint',
        'tree',
        'files',
        'directories',
        'bytes',
        'changed_files',
        'added_files',
        'removed_files',
        'executable_changes',
        'descriptor_peak',
      ]) {
        expect(
          () => ImportedLinkedCommitEditObservation.fromJson(
            jsonEncode({...d, key: linkedEditReceiptData(r)[key]}),
            request: r,
          ),
          throwsFormatException,
        );
      }
      expect(
        ImportedLinkedCommitEditObservation.fromJson(
          jsonEncode({...d, 'run_name': null}),
          request: r,
        ).reportedRun(r),
        isNull,
      );
    }
  });
  test('each bound fact and inconsistent prepared counters modes totals and trees refuse', () {
    final r = editRequest(editBasis()),
        d = linkedEditReceiptData(editRequest(editBasis()));
    void refuses(Map<String, Object?> changed) => expect(
      () => ImportedLinkedCommitEditObservation.fromJson(
        jsonEncode({...d, ...changed}),
        request: r,
      ),
      throwsFormatException,
    );
    for (final key in d.keys.takeWhile((k) => k != 'status')) {
      final value = d[key];
      refuses({key: value is int ? value + 1 : '${value}x'});
    }
    for (final changed in [
      {'bytes': r.expectedProposedBytes + 1},
      {'files': r.manifestFiles + 1},
      {'directories': r.manifestDirectories + 1},
      {'changed_files': 0},
      {'added_files': 1},
      {'removed_files': 1},
      {'executable_changes': 1},
      {'fingerprint': r.expectedSourceFingerprint},
      {'tree': r.tree},
      {'tree': '4b825dc642cb6eb9a060e54bf8d69288fbee4904'},
      {'tree': 'z' * 40},
      {'fingerprint': 'D' * 64},
      {'descriptor_peak': 0},
      {'descriptor_peak': 129},
      {'descriptor_peak': true},
      {'files': r.manifestFiles.toDouble()},
      {'copy_path': '/foreign/output'},
      {'run_name': 'other'},
      {'run_name': null},
      {'reason': 'cleanup_uncertain'},
      {'status': 'unknown'},
      {'source_verified': true},
      {'original_mutation_authorized': true},
      {'execution_authorized': true},
      {'working_tree': 'clean'},
      {'conflict': 'none'},
    ]) {
      refuses(changed);
    }
  });
  test(
    'canonical schema framing time duplicate unknown and UTF8 limits refuse',
    () {
      final r = editRequest(editBasis()),
          d = linkedEditReceiptData(editRequest(editBasis())),
          raw = jsonEncode(linkedEditReceiptData(editRequest(editBasis())));
      void refuses(String value) => expect(
        () => ImportedLinkedCommitEditObservation.fromJson(value, request: r),
        throwsFormatException,
      );
      refuses('{"version":1,${raw.substring(1)}');
      refuses('$raw\n');
      refuses(' ' * 32769);
      refuses(const JsonEncoder.withIndent(' ').convert(d));
      refuses(jsonEncode({...d, 'extra': false}));
      refuses(jsonEncode({...d, 'version': 1.0}));
      refuses(jsonEncode({...d, 'recorded_at': '2026-11-22T00:00:00Z'}));
      refuses(
        jsonEncode({for (final key in d.keys.toList().reversed) key: d[key]}),
      );
      refuses(jsonEncode({...d, 'reason': 'é' * 17000}));
    },
  );
}

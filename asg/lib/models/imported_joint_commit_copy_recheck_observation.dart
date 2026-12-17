// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:convert';

import 'imported_commit_source_observation.dart';
import 'imported_joint_commit_copy_recheck_request.dart';
import 'imported_joint_commit_copy_request.dart';
import 'structured_proposal_json.dart';

enum ImportedJointCommitCopyRecheckStatus { matching, changed, refused }

/// Dated supplied facts only. Parsing cannot establish host dispatch, current
/// consent, descriptor cleanup, an atomic filesystem read or future authority.
final class ImportedJointCommitCopyRecheckObservation {
  ImportedJointCommitCopyRecheckObservation._({
    required this.status,
    required this.requestDigest,
    required this.copyPath,
    required this.observedTree,
    required this.observedFingerprint,
    required this.files,
    required this.directories,
    required this.bytes,
    required this.descriptorPeak,
    required this.reason,
    required this.recordedAt,
    required this.recordJson,
  });
  static const responseLimit = 32 * 1024;
  static const refusalReasons = {
    'unavailable',
    'unsupported_host',
    'stopped',
    'deadline',
    'input_changed',
    'pending_copy',
    'output_limit',
    'descriptor_limit',
    'invalid_output',
    'cleanup_uncertain',
  };
  final ImportedJointCommitCopyRecheckStatus status;
  final String requestDigest, copyPath, recordJson;
  final String? observedTree, observedFingerprint, reason;
  final int? files, directories, bytes, descriptorPeak;
  final DateTime recordedAt;
  bool get cleanupUncertain => reason == 'cleanup_uncertain';
  bool get sourceVerified => false;
  bool get authorizesMutation => false;
  bool get authorizesExecution => false;
  bool get authorizesCommit => false;
  bool get authorizesModelSharing => false;
  String get workingTree => 'unknown';
  String get conflict => 'unknown';

  factory ImportedJointCommitCopyRecheckObservation.fromJson(
    String raw, {
    required ImportedJointCommitCopyRecheckRequest request,
  }) {
    try {
      if (raw.length > responseLimit ||
          utf8.encode(raw).length > responseLimit) {
        throw const FormatException();
      }
      rejectDuplicateJsonMembers(raw);
      final data = jsonDecode(raw);
      final bound = <String, Object?>{
        'version': 1,
        'scope': 'imported-joint-commit-copy-recheck',
        'recheck_profile': ImportedJointCommitCopyRecheckRequest.profile,
        'request_sha256': request.digest,
        'recheck_id': request.recheckId,
        'root': request.root,
        'metadata_root': request.metadataRoot,
        'common_root': request.commonRoot,
        'python': request.python,
        'copy_path': request.copyPath,
        'copy_history_sha256': request.historyDigest,
        'copy_request_sha256': request.copyRequestDigest,
        'copy_receipt_sha256': request.copyReceiptDigest,
        'copy_attempt_id': request.copyAttemptId,
        'source_request_sha256': request.prepared.request.sourceRequestDigest,
        'source_record_sha256': request.prepared.request.sourceRecordDigest,
        'joint_context_sha256': request.prepared.request.contextDigest,
        'document_context_sha256':
            request.prepared.request.documentContextDigest,
        'joint_plan_sha256': request.prepared.request.planDigest,
        'joint_proposal_sha256': request.prepared.request.proposalDigest,
        'joint_history_sha256': request.prepared.request.historyDigest,
        'commit': request.commit,
        'expected_tree': request.tree,
        'expected_fingerprint': request.expectedFingerprint,
        'expected_files': request.expectedFiles,
        'expected_directories': request.expectedDirectories,
        'expected_bytes': request.expectedBytes,
      };
      const facts = [
        'observed_tree',
        'observed_fingerprint',
        'files',
        'directories',
        'bytes',
        'descriptor_peak',
      ];
      final keys = [
        ...bound.keys,
        'status',
        ...facts,
        'reason',
        'source_verified',
        'mutation_authorized',
        'execution_authorized',
        'working_tree',
        'conflict',
        'recorded_at',
      ];
      if (data is! Map<String, dynamic> ||
          data.length != keys.length ||
          !data.keys.toSet().containsAll(keys)) {
        throw const FormatException();
      }
      for (final entry in bound.entries) {
        if (data[entry.key] != entry.value ||
            (entry.value is int && data[entry.key] is! int)) {
          throw const FormatException();
        }
      }
      if (data['source_verified'] != false ||
          data['mutation_authorized'] != false ||
          data['execution_authorized'] != false ||
          data['working_tree'] != 'unknown' ||
          data['conflict'] != 'unknown') {
        throw const FormatException();
      }
      final status = ImportedJointCommitCopyRecheckStatus.values.singleWhere(
        (s) => s.name == data['status'],
      );
      if (status == ImportedJointCommitCopyRecheckStatus.refused) {
        if (!refusalReasons.contains(data['reason']) ||
            facts.any((key) => data[key] != null)) {
          throw const FormatException();
        }
      } else {
        if (data['reason'] != null ||
            data['observed_tree'] is! String ||
            !ImportedCommitReadRequest.validCommit(
              data['observed_tree'] as String,
            ) ||
            data['observed_fingerprint'] is! String ||
            (data['observed_fingerprint'] as String).length != 64 ||
            !RegExp(r'^[a-f0-9]{64}$')
                .hasMatch(data['observed_fingerprint'] as String) ||
            data['files'] is! int ||
            data['files'] < 0 ||
            data['files'] > ImportedJointCommitCopyRequest.fileLimit ||
            data['directories'] is! int ||
            data['directories'] < 1 ||
            data['directories'] >
                ImportedJointCommitCopyRequest.directoryLimit ||
            data['bytes'] is! int ||
            data['bytes'] < 0 ||
            data['bytes'] >
                ImportedJointCommitCopyRequest.materializedByteLimit ||
            data['descriptor_peak'] is! int ||
            data['descriptor_peak'] < 1 ||
            data['descriptor_peak'] >
                ImportedJointCommitCopyRequest.descriptorLimit ||
            (data['files'] == 0 && data['bytes'] != 0) ||
            data['bytes'] >
                data['files'] * ImportedJointCommitCopyRequest.blobByteLimit ||
            ((data['observed_tree'] ==
                    '4b825dc642cb6eb9a060e54bf8d69288fbee4904') !=
                (data['files'] == 0 && data['directories'] == 1))) {
          throw const FormatException();
        }
        final sameFingerprint =
            data['observed_fingerprint'] == request.expectedFingerprint;
        final sameTree = data['observed_tree'] == request.tree;
        final sameCounts =
            data['files'] == request.expectedFiles &&
            data['directories'] == request.expectedDirectories &&
            data['bytes'] == request.expectedBytes;
        // The whole fingerprint includes all path/mode/body facts. Equal digest
        // with contradictory tree/count labels cannot be a stable observation.
        if ((sameFingerprint && (!sameTree || !sameCounts)) ||
            ((status == ImportedJointCommitCopyRecheckStatus.matching) !=
                sameFingerprint)) {
          throw const FormatException();
        }
      }
      if (data['recorded_at'] is! String) throw const FormatException();
      final at = DateTime.parse(data['recorded_at'] as String).toUtc();
      if (at.toIso8601String() != data['recorded_at']) {
        throw const FormatException();
      }
      final canonical = jsonEncode({for (final key in keys) key: data[key]});
      if (canonical != raw) throw const FormatException();
      return ImportedJointCommitCopyRecheckObservation._(
        status: status,
        requestDigest: request.digest,
        copyPath: request.copyPath,
        observedTree: data['observed_tree'] as String?,
        observedFingerprint: data['observed_fingerprint'] as String?,
        files: data['files'] as int?,
        directories: data['directories'] as int?,
        bytes: data['bytes'] as int?,
        descriptorPeak: data['descriptor_peak'] as int?,
        reason: data['reason'] as String?,
        recordedAt: at,
        recordJson: canonical,
      );
    } catch (_) {
      throw const FormatException('Invalid joint-copy recheck observation.');
    }
  }
}

// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:convert';

import 'package:crypto/crypto.dart';

import 'imported_commit_copy_request.dart';

import 'imported_commit_source_observation.dart';
import 'imported_joint_commit_edit_request.dart';
import 'structured_proposal_json.dart';

enum ImportedJointCommitEditStatus { prepared, refused }

/// Supplied dated output facts, never current consent, native proof or authority.
final class ImportedJointCommitEditObservation {
  ImportedJointCommitEditObservation._({
    required this.status,
    required this.requestDigest,
    required this.reason,
    required this.runName,
    required this.copyPath,
    required this.fingerprint,
    required this.tree,
    required this.files,
    required this.directories,
    required this.bytes,
    required this.descriptorPeak,
    required this.recordedAt,
    required this.recordJson,
  });
  static const responseLimit = 32 * 1024;
  static const refusalReasons = {
    'unavailable',
    'unsupported_host',
    'input_changed',
    'pending_copy',
    'invalid_output',
    'output_limit',
    'descriptor_limit',
    'stopped',
    'deadline',
    'cleanup_uncertain',
  };
  final ImportedJointCommitEditStatus status;
  final String requestDigest, recordJson;
  final String? reason, runName, copyPath, fingerprint, tree;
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
  String? reportedRun(ImportedJointCommitEditRequest request) =>
      request.digest == requestDigest && runName != null
      ? '${request.destination}/$runName'
      : null;

  factory ImportedJointCommitEditObservation.fromJson(
    String raw, {
    required ImportedJointCommitEditRequest request,
  }) {
    try {
      if (raw.length > responseLimit ||
          utf8.encode(raw).length > responseLimit) {
        throw const FormatException();
      }
      rejectDuplicateJsonMembers(raw);
      final data = jsonDecode(raw);
      final intent = jsonDecode(request.requestJson) as Map<String, dynamic>;
      final bound = <String, Object?>{
        'version': 1,
        'scope': 'imported-joint-commit-edit',
        'edit_profile': ImportedJointCommitEditRequest.profile,
        'request_sha256': request.digest,
        'attempt_id': request.attemptId,
        'root': request.root,
        'metadata_root': request.metadataRoot,
        'common_root': request.commonRoot,
        'python': request.python,
        'source_copy': request.sourceCopy,
        'destination': request.destination,
        'commit': request.commit,
        'original_tree': request.tree,
        'expected_source_fingerprint': request.expectedSourceFingerprint,
        'copy_history_sha256': request.copyHistoryDigest,
        'recheck_request_sha256': request.reviewed.digest,
        'recheck_observation_sha256': sha256
            .convert(utf8.encode(request.observation.recordJson))
            .toString(),
        'joint_history_sha256': request.historyDigest,
        'source_request_sha256': intent['source_request_sha256'],
        'source_record_sha256': intent['source_record_sha256'],
        'joint_context_sha256': intent['joint_context_sha256'],
        'document_context_sha256': intent['document_context_sha256'],
        'joint_plan_sha256': intent['joint_plan_sha256'],
        'joint_proposal_sha256': intent['joint_proposal_sha256'],
        'copy_request_sha256': intent['copy_request_sha256'],
        'copy_receipt_sha256': intent['copy_receipt_sha256'],
        'copy_attempt_id': intent['copy_attempt_id'],

        'selected_path': request.selectedPath,
        'selected_mode': request.mode,
        'before_sha256': request.beforeHash,
        'after_sha256': request.afterHash,
        'after_byte_length': request.afterByteLength,
        'manifest_files': request.manifestFiles,
        'manifest_directories': request.manifestDirectories,
        'expected_proposed_bytes': request.expectedProposedBytes,
      };
      const facts = [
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
      ];
      final keys = [
        ...bound.keys,
        'status',
        'reason',
        'run_name',
        ...facts,
        'source_verified',
        'original_mutation_authorized',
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
      for (final e in bound.entries) {
        if (data[e.key] != e.value || (e.value is int && data[e.key] is! int)) {
          throw const FormatException();
        }
      }
      if (data['source_verified'] != false ||
          data['original_mutation_authorized'] != false ||
          data['execution_authorized'] != false ||
          data['working_tree'] != 'unknown' ||
          data['conflict'] != 'unknown') {
        throw const FormatException();
      }
      final run = data['run_name'];
      if (run != null &&
          (run is! String ||
              !RegExp(r'^asg-self-candidate-[a-f0-9]{8}$').hasMatch(run))) {
        throw const FormatException();
      }
      final prepared = data['status'] == 'prepared';
      if (prepared) {
        if (run == null ||
            data['reason'] != null ||
            data['copy_path'] is! String ||
            !ImportedCommitCopyRequest.validPath(data['copy_path'] as String) ||
            data['copy_path'] !=
                '${request.destination}/$run/source-${request.commit}' ||
            data['fingerprint'] is! String ||
            !RegExp(r'^[a-f0-9]{64}$')
                .hasMatch(data['fingerprint'] as String) ||
            data['fingerprint'] == request.expectedSourceFingerprint ||
            data['tree'] is! String ||
            !ImportedCommitReadRequest.validCommit(data['tree'] as String) ||
            data['tree'] == request.tree ||
            data['tree'] == '4b825dc642cb6eb9a060e54bf8d69288fbee4904' ||
            data['files'] is! int ||
            data['files'] != request.manifestFiles ||
            data['directories'] is! int ||
            data['directories'] != request.manifestDirectories ||
            data['bytes'] is! int ||
            data['bytes'] != request.expectedProposedBytes ||
            data['changed_files'] is! int ||
            data['changed_files'] != 1 ||
            data['added_files'] is! int ||
            data['added_files'] != 0 ||
            data['removed_files'] is! int ||
            data['removed_files'] != 0 ||
            data['executable_changes'] is! int ||
            data['executable_changes'] != 0 ||
            data['descriptor_peak'] is! int ||
            data['descriptor_peak'] < 1 ||
            data['descriptor_peak'] > 128) {
          throw const FormatException();
        }
      } else if (data['status'] != 'refused' ||
          !refusalReasons.contains(data['reason']) ||
          facts.any((key) => data[key] != null)) {
        throw const FormatException();
      }
      if (data['recorded_at'] is! String) throw const FormatException();
      final at = DateTime.parse(data['recorded_at'] as String).toUtc();
      if (at.toIso8601String() != data['recorded_at']) {
        throw const FormatException();
      }
      final canonical = jsonEncode({for (final key in keys) key: data[key]});
      if (canonical != raw) throw const FormatException();
      return ImportedJointCommitEditObservation._(
        status: prepared
            ? ImportedJointCommitEditStatus.prepared
            : ImportedJointCommitEditStatus.refused,
        requestDigest: request.digest,
        reason: data['reason'] as String?,
        runName: run as String?,
        copyPath: data['copy_path'] as String?,
        fingerprint: data['fingerprint'] as String?,
        tree: data['tree'] as String?,
        files: data['files'] as int?,
        directories: data['directories'] as int?,
        bytes: data['bytes'] as int?,
        descriptorPeak: data['descriptor_peak'] as int?,
        recordedAt: at,
        recordJson: canonical,
      );
    } catch (_) {
      throw const FormatException('Invalid joint proposed-copy observation.');
    }
  }
}

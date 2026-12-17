// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:convert';

import 'imported_commit_copy_request.dart';
import 'imported_joint_commit_copy_request.dart';
import 'imported_head_index_observation.dart';
import 'imported_object_acquisition.dart';
import 'structured_proposal_json.dart';

enum ImportedJointCommitCopyStatus { prepared, refused }

/// Request-bound supplied data, never proof of dispatch, currentness or consent.
final class ImportedJointCommitCopyObservation {
  ImportedJointCommitCopyObservation._(
    this.status,
    this.recordJson,
    this.requestDigest,
    this.reason,
    this.runName,
    this.copyPath,
    this.fingerprint,
    this.files,
    this.directories,
    this.bytes,
    this.recordedAt,
  );
  static const responseLimit = 32 * 1024;
  final ImportedJointCommitCopyStatus status;
  final String recordJson, requestDigest;
  final String? reason, runName, copyPath, fingerprint;
  final int? files, directories, bytes;
  final DateTime recordedAt;
  bool get cleanupUncertain => reason == 'cleanup_uncertain';
  bool get sourceVerified => false;
  bool get appliesReplacement => false;
  bool get authorizesCopy => false;
  bool get authorizesMutation => false;
  bool get authorizesExecution => false;
  bool get authorizesCommit => false;
  String get workingTree => 'unknown';
  String get conflict => 'unknown';
  String? reportedRun(ImportedJointCommitCopyRequest request) =>
      request.digest == requestDigest && runName != null
      ? '${request.destination}/$runName'
      : null;

  factory ImportedJointCommitCopyObservation.fromJson(
    String raw, {
    required ImportedJointCommitCopyRequest request,
  }) {
    try {
      if (raw.length > responseLimit ||
          utf8.encode(raw).length > responseLimit) {
        throw const FormatException();
      }
      rejectDuplicateJsonMembers(raw);
      final d = jsonDecode(raw);
      final bound = <String, Object?>{
        'version': 1,
        'scope': 'imported-joint-commit-copy',
        'copy_profile': ImportedJointCommitCopyRequest.profile,
        'request_sha256': request.digest,
        'attempt_id': request.attemptId,
        'root': request.root,
        'metadata_root': request.metadataRoot,
        'common_root': request.commonRoot,
        'destination': request.destination,
        'commit': request.commit,
        'tree': request.tree,
        'source_request_sha256': request.sourceRequestDigest,
        'source_record_sha256': request.sourceRecordDigest,
        'joint_context_sha256': request.contextDigest,
        'document_context_sha256': request.documentContextDigest,
        'joint_plan_sha256': request.planDigest,
        'joint_proposal_sha256': request.proposalDigest,
        'joint_history_sha256': request.historyDigest,
        'manifest_sha256': request.manifestDigest,
        'manifest_files': request.manifestFiles,
        'manifest_directories': request.manifestDirectories,
      };
      const facts = [
        'copy_path',
        'fingerprint',
        'files',
        'directories',
        'bytes',
        'index_sha256',
        'index_byte_length',
        'layout_acquisition',
        'object_acquisition',
        'object_count',
        'object_bytes',
        'descriptor_peak',
      ];
      final keys = {
        ...bound.keys,
        'status',
        'reason',
        'run_name',
        ...facts,
        'source_verified',
        'applies_replacement',
        'working_tree',
        'conflict',
        'recorded_at',
      };
      if (d is! Map<String, dynamic> ||
          d.length != keys.length ||
          !d.keys.toSet().containsAll(keys)) {
        throw const FormatException();
      }
      for (final e in bound.entries) {
        if (d[e.key] != e.value || (e.value is int && d[e.key] is! int)) {
          throw const FormatException();
        }
      }
      if (d['source_verified'] != false ||
          d['applies_replacement'] != false ||
          d['working_tree'] != 'unknown' ||
          d['conflict'] != 'unknown') {
        throw const FormatException();
      }
      final run = d['run_name'];
      if (run != null &&
          (run is! String ||
              !RegExp(r'^asg-self-candidate-[a-f0-9]{8}$').hasMatch(run))) {
        throw const FormatException();
      }
      final prepared = d['status'] == 'prepared';
      if (prepared) {
        if (run == null ||
            d['reason'] != null ||
            d['copy_path'] !=
                '${request.destination}/$run/source-${request.commit}' ||
            !ImportedCommitCopyRequest.validPath(d['copy_path'] as String) ||
            d['fingerprint'] is! String ||
            !RegExp(r'^[a-f0-9]{64}$').hasMatch(d['fingerprint'] as String) ||
            d['files'] is! int ||
            d['files'] != request.manifestFiles ||
            d['directories'] is! int ||
            d['directories'] != request.manifestDirectories ||
            d['bytes'] is! int ||
            d['bytes'] <
                request.selectedFiles.fold<int>(
                  0,
                  (s, f) => s + f.source.byteLength,
                ) ||
            d['bytes'] > ImportedJointCommitCopyRequest.materializedByteLimit ||
            d['index_sha256'] != request.sourceRequest.indexHash ||
            d['index_byte_length'] is! int ||
            d['index_byte_length'] != request.sourceRequest.indexByteLength ||
            d['descriptor_peak'] is! int ||
            d['descriptor_peak'] < 1 ||
            d['descriptor_peak'] >
                ImportedJointCommitCopyRequest.descriptorLimit) {
          throw const FormatException();
        }
        ImportedLinkedHeadIndexAcquisition.decode(
          d['layout_acquisition'],
          request.sourceRequest.headRequest,
        );
        final source =
            jsonDecode(request.sourceRequestJson) as Map<String, dynamic>;
        // All three layout proofs must match this exact retained source read.
        if (jsonEncode(d['layout_acquisition']) !=
            jsonEncode(source['layout_acquisition'])) {
          throw const FormatException();
        }
        final acquisition = ImportedObjectAcquisition.fromMap(
          d['object_acquisition'],
        );
        final canonicalAcquisition = {
          'profile': ImportedObjectAcquisition.profile,
          'loose_object_count': acquisition.looseObjectCount,
          'packed_object_count': acquisition.packedObjectCount,
          'encoded_bytes': acquisition.encodedBytes,
          'expanded_bytes': acquisition.expandedBytes,
          'max_delta_depth': acquisition.maxDeltaDepth,
          'indexes': [
            for (final index in acquisition.indexes)
              {
                'index_sha256': index.indexHash,
                'index_byte_length': index.indexByteLength,
                'declared_pack_sha1': index.declaredPackChecksum,
                'pack_file_bytes': index.packFileBytes,
                'object_count': index.objectCount,
              },
          ],
          'whole_pack_integrity_verified': false,
        };
        if (jsonEncode(d['object_acquisition']) !=
            jsonEncode(canonicalAcquisition)) {
          throw const FormatException();
        }
        if (d['object_count'] is! int ||
            d['object_bytes'] is! int ||
            !acquisition.matchesTotals(
              count: d['object_count'] as int,
              bytes: d['object_bytes'] as int,
            )) {
          throw const FormatException();
        }
        final manifest = request.sourceRecord.observation.manifest;
        final unique = manifest.map((f) => f.gitBlob).toSet().length;
        final depth = manifest.fold<int>(
          0,
          (n, f) => f.path.split('/').length > n ? f.path.split('/').length : n,
        );
        final selected = <String, int>{
          for (final f in request.selectedFiles) f.gitBlob: f.source.byteLength,
        };
        if (acquisition.objectCount < 1 + depth + unique ||
            acquisition.expandedBytes <
                selected.values.fold<int>(0, (a, b) => a + b)) {
          throw const FormatException();
        }
      } else if (d['status'] != 'refused' ||
          !const {
            'input_changed',
            'object_unavailable',
            'invalid_object',
            'object_limit',
            'tree_limit',
            'output_limit',
            'descriptor_limit',
            'unsupported_layout',
            'unsupported_host',
            'destination_unavailable',
            'copy_unavailable',
            'output_changed',
            'stopped',
            'deadline',
            'cleanup_uncertain',
            'unavailable',
            'response_limit',
            'sources_limit',
          }.contains(d['reason']) ||
          facts.any((key) => d[key] != null)) {
        throw const FormatException();
      }
      if (d['recorded_at'] is! String) throw const FormatException();
      final at = DateTime.parse(d['recorded_at'] as String).toUtc();
      if (at.toIso8601String() != d['recorded_at']) {
        throw const FormatException();
      }
      final canonical = jsonEncode({
        ...bound,
        'status': d['status'],
        'reason': d['reason'],
        'run_name': run,
        for (final key in facts) key: d[key],
        'source_verified': false,
        'applies_replacement': false,
        'working_tree': 'unknown',
        'conflict': 'unknown',
        'recorded_at': at.toIso8601String(),
      });
      if (canonical != raw) throw const FormatException();
      return ImportedJointCommitCopyObservation._(
        prepared
            ? ImportedJointCommitCopyStatus.prepared
            : ImportedJointCommitCopyStatus.refused,
        canonical,
        request.digest,
        d['reason'] as String?,
        run as String?,
        d['copy_path'] as String?,
        d['fingerprint'] as String?,
        d['files'] as int?,
        d['directories'] as int?,
        d['bytes'] as int?,
        at,
      );
    } catch (_) {
      throw const FormatException(
        'Invalid joint original-baseline copy result.',
      );
    }
  }
}

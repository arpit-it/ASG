// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as path;

import 'imported_commit_copy_request.dart';
import 'imported_joint_commit_copy_record.dart';
import 'imported_joint_commit_edit_record.dart';
import 'structured_proposal_json.dart';

/// Supplied historical pair identity. Restoring or comparing it never restores
/// current consent, proves disk contents or authorizes reading/execution.
final class ImportedJointCommitEditComparisonRequest {
  ImportedJointCommitEditComparisonRequest._(
    this.copyHistory,
    this.editHistory,
    Map<String, Object> data,
    this.requestJson,
  ) : _data = Map.unmodifiable(data),
      digest = sha256.convert(utf8.encode(requestJson)).toString();

  static const profile = 'explicit-joint-proposed-copy-comparison-v1';
  static const byteLimit = 32 * 1024;
  static const observationFacts = [
    'original_tree',
    'proposed_tree',
    'original_fingerprint',
    'proposed_fingerprint',
    'original_files',
    'proposed_files',
    'original_directories',
    'proposed_directories',
    'original_bytes',
    'proposed_bytes',
    'original_selected',
    'proposed_selected',
    'selected_matches',
    'comparison',
    'descriptor_peak',
  ];
  final ImportedJointCommitCopyRecord copyHistory;
  final ImportedJointCommitEditRecord editHistory;
  final Map<String, Object> _data;
  final String requestJson, digest;
  String _string(String key) => _data[key]! as String;
  int _integer(String key) => _data[key]! as int;
  String get root => _string('root');
  String get metadataRoot => _string('metadata_root');
  String get commonRoot => _string('common_root');
  String get python => _string('python');
  String get comparisonId => _string('comparison_id');
  String get commit => _string('commit');
  String get originalDestination => _string('original_destination');
  String get originalRun => _string('original_run');
  String get originalCopy => _string('original_copy');
  String get proposedDestination => _string('proposed_destination');
  String get proposedRun => _string('proposed_run');
  String get proposedCopy => _string('proposed_copy');
  String get copyHistoryDigest => _string('copy_history_sha256');
  String get editHistoryDigest => _string('edit_history_sha256');
  String get copyAttemptId => _string('copy_attempt_id');
  String get editAttemptId => _string('edit_attempt_id');
  String get originalTree => _string('original_tree');
  String get proposedTree => _string('proposed_tree');
  String get expectedOriginalFingerprint => _string('original_fingerprint');
  String get expectedProposedFingerprint => _string('proposed_fingerprint');
  int get originalFiles => _integer('original_files');
  int get proposedFiles => _integer('proposed_files');
  int get originalDirectories => _integer('original_directories');
  int get proposedDirectories => _integer('proposed_directories');
  int get originalBytes => _integer('original_bytes');
  int get proposedBytes => _integer('proposed_bytes');
  String get selectedPath => _string('path');
  String get beforeMode => _string('before_mode');
  String get afterMode => _string('after_mode');
  String get beforeGitBlob => _string('before_git_blob');
  String get afterGitBlob => _string('after_git_blob');
  String get beforeHash => _string('before_sha256');
  String get afterHash => _string('after_sha256');
  int get beforeByteLength => _integer('before_byte_length');
  int get afterByteLength => _integer('after_byte_length');
  List<String> get protectedRoots =>
      List.unmodifiable([root, metadataRoot, commonRoot]);
  bool get sourceVerified => false;
  bool get authorizesRead => false;
  bool get authorizesMutation => false;
  bool get authorizesCommit => false;
  bool get authorizesExecution => false;
  bool get authorizesModelSharing => false;
  String get workingTree => 'unknown';
  String get conflict => 'unknown';

  /// Exact flat receipt identity; observed fields remain separate from labels.
  Map<String, Object> get responseBinding => Map.unmodifiable({
    'version': 1,
    'scope': 'imported-joint-commit-edit-comparison',
    'comparison_profile': profile,
    'request_sha256': digest,
    'comparison_id': comparisonId,
    'root': root,
    'metadata_root': metadataRoot,
    'common_root': commonRoot,
    'python': python,
    'original_copy': originalCopy,
    'proposed_copy': proposedCopy,
    'copy_history_sha256': copyHistoryDigest,
    'edit_history_sha256': editHistoryDigest,
    'copy_attempt_id': copyAttemptId,
    'edit_attempt_id': editAttemptId,
    for (final key in [
      'copy_request_sha256',
      'copy_receipt_sha256',
      'edit_request_sha256',
      'edit_receipt_sha256',
      'source_request_sha256',
      'source_record_sha256',
      'joint_context_sha256',
      'document_context_sha256',
      'joint_plan_sha256',
      'joint_proposal_sha256',
      'joint_history_sha256',
      'fresh_read_request_sha256',
      'fresh_read_receipt_sha256',
    ])
      key: _data[key]!,
    'expected_original_tree': originalTree,
    'expected_proposed_tree': proposedTree,
    'expected_original_fingerprint': expectedOriginalFingerprint,
    'expected_proposed_fingerprint': expectedProposedFingerprint,
  });

  /// Reserve an entire fact-clear refusal before a future host may dispatch.
  /// This is serialization capacity only, never a receipt or read permission.
  int get refusalEnvelopeBytes => utf8
      .encode(
        jsonEncode({
          ...responseBinding,
          'status': 'refused',
          'reason': 'cleanup_uncertain',
          for (final key in observationFacts) key: null,
          'source_verified': false,
          'mutation_authorized': false,
          'execution_authorized': false,
          'working_tree': 'unknown',
          'conflict': 'unknown',
          'recorded_at': '9999-12-31T23:59:59.123456Z',
        }),
      )
      .length;

  factory ImportedJointCommitEditComparisonRequest.create({
    required ImportedJointCommitCopyRecord copyHistory,
    required ImportedJointCommitEditRecord editHistory,
    required String selectedAttemptId,
    required String python,
    required String comparisonId,
  }) {
    try {
      final copies = ImportedJointCommitCopyRecord.decode(
        copyHistory.recordJson,
      );
      final edits = ImportedJointCommitEditRecord.decode(
        editHistory.recordJson,
      );
      final original = copies.lastPrepared, proposed = edits.lastPrepared;
      if (copies.needsRecovery ||
          edits.needsRecovery ||
          original == null ||
          proposed == null ||
          copies.root != edits.root ||
          proposed.request.attemptId != selectedAttemptId ||
          comparisonId.length != 32 ||
          !RegExp(r'^[a-f0-9]{32}$').hasMatch(comparisonId) ||
          comparisonId == '0' * 32 ||
          !ImportedCommitCopyRequest.validPath(python)) {
        throw const FormatException();
      }
      final source = original.request, before = original.observation!;
      final change = proposed.request, after = proposed.observation!;
      final beforeReceiptDigest = sha256
          .convert(utf8.encode(before.recordJson))
          .toString();
      if (change.copyHistory.recordJson != copies.recordJson ||
          change.copyHistoryDigest != copies.digest ||
          change.reviewed.copyAttemptId != source.attemptId ||
          change.reviewed.copyRequestDigest != source.digest ||
          change.reviewed.copyReceiptDigest != beforeReceiptDigest ||
          change.sourceCopy != before.copyPath ||
          change.commit != source.commit ||
          change.tree != source.tree ||
          change.expectedSourceFingerprint != before.fingerprint ||
          change.manifestFiles != source.manifestFiles ||
          change.manifestDirectories != source.manifestDirectories ||
          change.originalBytes != before.bytes ||
          after.files != source.manifestFiles ||
          after.directories != source.manifestDirectories ||
          after.bytes != change.expectedProposedBytes) {
        throw const FormatException();
      }
      final selected = source.selectedFiles.singleWhere(
        (v) => v.source.path == change.selectedPath,
      );
      final changeData = jsonDecode(change.requestJson) as Map<String, dynamic>;
      final selectedBlob = changeData['before_git_blob'];
      if (selected.mode != change.mode ||
          selected.gitBlob != selectedBlob ||
          selected.source.digest != change.beforeHash ||
          selected.source.byteLength != change.beforeByteLength ||
          before.fingerprint == after.fingerprint ||
          source.tree == after.tree ||
          change.beforeHash == change.afterHash) {
        throw const FormatException();
      }
      final paths = [
        source.root,
        source.metadataRoot,
        source.commonRoot,
        python,
        source.destination,
        before.copyPath!,
        change.destination,
        after.copyPath!,
      ];
      if (source.protectedRoots.any((root) => _overlaps(root, python)) ||
          paths.any((v) => !ImportedCommitCopyRequest.validPath(v)) ||
          [
            source.destination,
            before.copyPath!,
            change.destination,
            after.copyPath!,
          ].any(_bundle) ||
          _overlaps(source.destination, change.destination) ||
          [source.destination, change.destination].any(
            (destination) => [
              ...source.protectedRoots,
              python,
              path.posix.dirname(python),
            ].any((protected) => _overlaps(protected, destination)),
          )) {
        throw const FormatException();
      }
      final replacement = utf8.encode(change.replacement);
      final afterBlob = sha1.convert([
        ...utf8.encode('blob ${replacement.length}\u0000'),
        ...replacement,
      ]).toString();
      if (selectedBlob == afterBlob) throw const FormatException();
      final data = <String, Object>{
        'version': 1,
        'scope': 'imported-joint-commit-edit-comparison-request',
        'comparison_profile': profile,
        'root': copies.root,
        'metadata_root': source.metadataRoot,
        'common_root': source.commonRoot,
        'python': python,
        'comparison_id': comparisonId,
        'commit': source.commit,
        'original_destination': source.destination,
        'original_run': before.runName!,
        'original_copy': before.copyPath!,
        'proposed_destination': change.destination,
        'proposed_run': after.runName!,
        'proposed_copy': after.copyPath!,
        'copy_history_sha256': copies.digest,
        'copy_request_sha256': source.digest,
        'copy_receipt_sha256': beforeReceiptDigest,
        'copy_attempt_id': source.attemptId,
        'edit_history_sha256': edits.digest,
        'edit_request_sha256': change.digest,
        'edit_receipt_sha256': sha256
            .convert(utf8.encode(after.recordJson))
            .toString(),
        'edit_attempt_id': change.attemptId,
        'source_request_sha256': source.sourceRequestDigest,
        'source_record_sha256': source.sourceRecordDigest,
        'joint_context_sha256': change.saved.proposal.context.digest,
        'document_context_sha256':
            change.saved.proposal.context.documentContextDigest,
        'joint_plan_sha256': change.saved.proposal.planDigest,
        'joint_proposal_sha256': change.saved.proposal.digest,
        'joint_history_sha256': change.saved.digest,
        'fresh_read_request_sha256': change.reviewed.digest,
        'fresh_read_receipt_sha256': sha256
            .convert(utf8.encode(change.observation.recordJson))
            .toString(),
        'manifest_sha256': source.manifestDigest,
        'original_tree': source.tree,
        'proposed_tree': after.tree!,
        'original_fingerprint': before.fingerprint!,
        'proposed_fingerprint': after.fingerprint!,
        'original_files': before.files!,
        'proposed_files': after.files!,
        'original_directories': before.directories!,
        'proposed_directories': after.directories!,
        'original_bytes': before.bytes!,
        'proposed_bytes': after.bytes!,
        'path': change.selectedPath,
        'before_mode': change.mode,
        'before_git_blob': selectedBlob,
        'before_sha256': change.beforeHash,
        'before_byte_length': change.beforeByteLength,
        'after_mode': change.mode,
        'after_git_blob': afterBlob,
        'after_sha256': change.afterHash,
        'after_byte_length': replacement.length,
        'source_verified': false,
        'mutation_authorized': false,
        'execution_authorized': false,
      };
      final raw = jsonEncode(data);
      final result = ImportedJointCommitEditComparisonRequest._(
        copies,
        edits,
        data,
        raw,
      );
      if (utf8.encode(raw).length > byteLimit ||
          result.refusalEnvelopeBytes > byteLimit) {
        throw const FormatException();
      }
      return result;
    } catch (_) {
      throw const FormatException(
        'Confirmed linked copies and exact selected history are required.',
      );
    }
  }

  factory ImportedJointCommitEditComparisonRequest.restore(
    String raw, {
    required ImportedJointCommitCopyRecord copyHistory,
    required ImportedJointCommitEditRecord editHistory,
    required String python,
  }) {
    try {
      if (raw.length > byteLimit || utf8.encode(raw).length > byteLimit) {
        throw const FormatException();
      }
      rejectDuplicateJsonMembers(raw);
      final data = jsonDecode(raw);
      if (data is! Map<String, dynamic> ||
          data['edit_attempt_id'] is! String ||
          data['comparison_id'] is! String) {
        throw const FormatException();
      }
      final rebuilt = ImportedJointCommitEditComparisonRequest.create(
        copyHistory: copyHistory,
        editHistory: editHistory,
        selectedAttemptId: data['edit_attempt_id'] as String,
        python: python,
        comparisonId: data['comparison_id'] as String,
      );
      if (rebuilt.requestJson != raw) throw const FormatException();
      return rebuilt;
    } catch (_) {
      throw const FormatException('Invalid linked copy comparison request.');
    }
  }
  bool matches(ImportedJointCommitEditComparisonRequest other) =>
      requestJson == other.requestJson;
  static bool _overlaps(String a, String b) =>
      a.toLowerCase() == b.toLowerCase() ||
      path.posix.isWithin(a.toLowerCase(), b.toLowerCase()) ||
      path.posix.isWithin(b.toLowerCase(), a.toLowerCase());
  static bool _bundle(String value) => value
      .split('/')
      .any(
        (part) => [
          '.app',
          '.framework',
          '.bundle',
          '.plugin',
          '.xpc',
          '.appex',
        ].any(part.toLowerCase().endsWith),
      );
}

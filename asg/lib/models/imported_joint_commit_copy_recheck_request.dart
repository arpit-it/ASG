// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as path;

import 'imported_commit_copy_request.dart';
import 'imported_joint_commit_copy_record.dart';
import 'structured_proposal_json.dart';

/// Supplied read-only intent. Current consent, held identities and bounded reads
/// must still be established by the application and host before dispatch.
final class ImportedJointCommitCopyRecheckRequest {
  ImportedJointCommitCopyRecheckRequest._(
    this.history,
    this.python,
    this.recheckId,
    this.requestJson,
  ) : digest = sha256.convert(utf8.encode(requestJson)).toString();

  static const profile = 'explicit-joint-original-copy-recheck-v1';
  static const byteLimit = 32 * 1024;
  final ImportedJointCommitCopyRecord history;
  final String python, recheckId, requestJson, digest;
  ImportedJointCommitCopyAttempt get prepared => history.lastPrepared!;
  String get root => history.root;
  String get metadataRoot => prepared.request.metadataRoot;
  String get commonRoot => prepared.request.commonRoot;
  String get destination => prepared.request.destination;
  String get copyPath => prepared.observation!.copyPath!;
  String get runName => prepared.observation!.runName!;
  String get commit => prepared.request.commit;
  String get tree => prepared.request.tree;
  String get expectedFingerprint => prepared.observation!.fingerprint!;
  int get expectedFiles => prepared.observation!.files!;
  int get expectedDirectories => prepared.observation!.directories!;
  int get expectedBytes => prepared.observation!.bytes!;
  String get historyDigest => history.digest;
  String get copyRequestDigest => prepared.request.digest;
  String get copyReceiptDigest =>
      sha256.convert(utf8.encode(prepared.observation!.recordJson)).toString();
  String get copyAttemptId => prepared.request.attemptId;
  List<String> get protectedRoots => prepared.request.protectedRoots;
  bool get sourceVerified => false;
  bool get authorizesMutation => false;
  bool get authorizesExecution => false;
  bool get authorizesCommit => false;
  bool get authorizesModelSharing => false;
  String get workingTree => 'unknown';
  String get conflict => 'unknown';

  factory ImportedJointCommitCopyRecheckRequest.create({
    required ImportedJointCommitCopyRecord history,
    required String python,
    required String recheckId,
  }) {
    final checked = ImportedJointCommitCopyRecord.decode(history.recordJson);
    final prepared = checked.lastPrepared;
    if (checked.needsRecovery || prepared == null) {
      throw const FormatException(
        'A confirmed copy without recovery is required.',
      );
    }
    final original = prepared.request, receipt = prepared.observation!;
    if (!ImportedCommitCopyRequest.validPath(python) ||
        recheckId.length != 32 ||
        !RegExp(r'^[a-f0-9]{32}$').hasMatch(recheckId) ||
        recheckId == '0' * 32 ||
        original.protectedRoots.any((root) => _overlaps(root, python)) ||
        [
          python,
          path.posix.dirname(python),
        ].any((runtime) => _overlaps(original.destination, runtime))) {
      throw const FormatException('Invalid joint-copy recheck identity.');
    }
    final raw = jsonEncode({
      'version': 1,
      'scope': 'imported-joint-commit-copy-recheck-request',
      'recheck_profile': profile,
      'root': checked.root,
      'metadata_root': original.metadataRoot,
      'common_root': original.commonRoot,
      'python': python,
      'destination': original.destination,
      'copy_path': receipt.copyPath,
      'run_name': receipt.runName,
      'commit': original.commit,
      'tree': original.tree,
      'manifest_sha256': original.manifestDigest,
      'manifest_files': receipt.files,
      'manifest_directories': receipt.directories,
      'expected_fingerprint': receipt.fingerprint,
      'expected_bytes': receipt.bytes,
      'copy_history_sha256': checked.digest,
      'copy_request_sha256': original.digest,
      'copy_receipt_sha256': sha256
          .convert(utf8.encode(receipt.recordJson))
          .toString(),
      'copy_attempt_id': original.attemptId,
      'recheck_id': recheckId,
      'source_request_sha256': original.sourceRequestDigest,
      'source_record_sha256': original.sourceRecordDigest,
      'joint_context_sha256': original.contextDigest,
      'document_context_sha256': original.documentContextDigest,
      'joint_plan_sha256': original.planDigest,
      'joint_proposal_sha256': original.proposalDigest,
      'joint_history_sha256': original.historyDigest,
      'source_verified': false,
      'mutation_authorized': false,
      'execution_authorized': false,
    });
    if (raw.length > byteLimit || utf8.encode(raw).length > byteLimit) {
      throw const FormatException('Joint-copy recheck request is too large.');
    }
    return ImportedJointCommitCopyRecheckRequest._(
      checked,
      python,
      recheckId,
      raw,
    );
  }

  /// Reconstruct every fact from exact typed history and the caller's current
  /// trusted runtime. Digest labels alone cannot restore an admitted request.
  factory ImportedJointCommitCopyRecheckRequest.restore(
    String raw, {
    required ImportedJointCommitCopyRecord history,
    required String python,
  }) {
    try {
      if (raw.length > byteLimit || utf8.encode(raw).length > byteLimit) {
        throw const FormatException();
      }
      rejectDuplicateJsonMembers(raw);
      final data = jsonDecode(raw);
      if (data is! Map<String, dynamic> || data['recheck_id'] is! String) {
        throw const FormatException();
      }
      final rebuilt = ImportedJointCommitCopyRecheckRequest.create(
        history: history,
        python: python,
        recheckId: data['recheck_id'] as String,
      );
      if (rebuilt.requestJson != raw) throw const FormatException();
      return rebuilt;
    } catch (_) {
      throw const FormatException('Invalid joint-copy recheck request.');
    }
  }

  bool matches(ImportedJointCommitCopyRecheckRequest other) =>
      requestJson == other.requestJson;
  static bool _overlaps(String a, String b) {
    a = a.toLowerCase();
    b = b.toLowerCase();
    return path.posix.equals(a, b) ||
        path.posix.isWithin(a, b) ||
        path.posix.isWithin(b, a);
  }
}

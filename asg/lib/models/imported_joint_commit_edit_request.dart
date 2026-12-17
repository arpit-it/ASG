// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as path;

import 'imported_commit_copy_request.dart';
import 'imported_commit_edit_request.dart';
import 'imported_joint_commit_copy_record.dart';
import 'imported_joint_commit_copy_request.dart';
import 'imported_joint_commit_copy_recheck_request.dart';
import 'imported_joint_commit_copy_recheck_observation.dart';
import 'imported_joint_commit_proposal_record.dart';
import 'imported_plan.dart';
import 'structured_proposal_json.dart';

/// Supplied isolated-output intent. Equality/restore never establishes current
/// approval, fresh owned reads, consent, disk integrity or write authority.
final class ImportedJointCommitEditRequest {
  ImportedJointCommitEditRequest._({
    required this.copyHistory,
    required this.saved,
    required this.reviewed,
    required this.observation,
    required this.python,
    required this.destination,
    required this.attemptId,
    required this.expectedProposedBytes,
    required this.requestJson,
  }) : digest = sha256.convert(utf8.encode(requestJson)).toString();

  static const profile = 'explicit-joint-isolated-proposal-v1';
  static const byteLimit = 64 * 1024;
  final ImportedJointCommitCopyRecord copyHistory;
  final ImportedJointCommitProposalRecord saved;
  final ImportedJointCommitCopyRecheckRequest reviewed;
  final ImportedJointCommitCopyRecheckObservation observation;
  final String python, destination, attemptId, requestJson, digest;
  final int expectedProposedBytes;
  ImportedPlan get currentPlan => saved.proposal.plan;
  String get root => saved.root;
  String get metadataRoot => reviewed.metadataRoot;
  String get commonRoot => reviewed.commonRoot;
  String get sourceCopy => reviewed.copyPath;
  String get originalRun => reviewed.runName;
  String get originalDestination => reviewed.destination;
  String get commit => reviewed.commit;
  String get tree => reviewed.tree;
  String get expectedSourceFingerprint => reviewed.expectedFingerprint;
  int get originalBytes => reviewed.expectedBytes;
  int get manifestFiles => reviewed.expectedFiles;
  int get manifestDirectories => reviewed.expectedDirectories;
  String get selectedPath => saved.proposal.source.path;
  String get mode => copyHistory.lastPrepared!.request.selectedFiles
      .singleWhere((f) => f.source.path == selectedPath)
      .mode;
  String get beforeHash => saved.proposal.source.digest;
  int get beforeByteLength => saved.proposal.source.byteLength;
  String get replacement => saved.proposal.replacement;
  String get afterHash => sha256.convert(utf8.encode(replacement)).toString();
  int get afterByteLength => utf8.encode(replacement).length;
  String get historyDigest => saved.digest;
  String get copyHistoryDigest => copyHistory.digest;
  bool get sourceVerified => false;
  bool get authorizesCopy => false;
  bool get authorizesMutation => false;
  bool get authorizesCommit => false;
  bool get authorizesExecution => false;
  bool get authorizesModelSharing => false;
  String get workingTree => 'unknown';
  String get conflict => 'unknown';

  factory ImportedJointCommitEditRequest.create({
    required ImportedJointCommitCopyRecord copyHistory,
    required ImportedJointCommitProposalRecord saved,
    required ImportedPlan currentPlan,
    required ImportedJointCommitCopyRecheckRequest reviewed,
    required ImportedJointCommitCopyRecheckObservation observation,
    required String python,
    required String destination,
    required String attemptId,
  }) {
    try {
      final history = ImportedJointCommitCopyRecord.decode(
        copyHistory.recordJson,
      );
      final checked = ImportedJointCommitProposalRecord.decode(saved.encode());
      final original = history.lastPrepared;
      if (history.needsRecovery ||
          original == null ||
          !currentPlan.approved ||
          jsonEncode(currentPlan.toJson()) !=
              jsonEncode(checked.proposal.plan.toJson()) ||
          original.request.saved.encode() != checked.encode()) {
        throw const FormatException();
      }
      final read = ImportedJointCommitCopyRecheckRequest.restore(
        reviewed.requestJson,
        history: history,
        python: python,
      );
      final result = ImportedJointCommitCopyRecheckObservation.fromJson(
        observation.recordJson,
        request: read,
      );
      if (result.status != ImportedJointCommitCopyRecheckStatus.matching) {
        throw const FormatException();
      }
      final change = checked.proposal, source = checked.proposal.source;
      final before = source;
      final after = utf8.encode(change.replacement);
      final selected = original.request.selectedFiles.singleWhere(
        (f) => f.source.path == before.path,
      );
      final proposedBytes =
          read.expectedBytes - before.byteLength + after.length;
      if (selected.source.text != before.text ||
          selected.source.digest != before.digest ||
          selected.source.byteLength != before.byteLength ||
          change.replacement == before.text ||
          !ImportedCommitEditRequest.preservesFormat(
            before.text,
            change.replacement,
          ) ||
          proposedBytes < 0 ||
          proposedBytes >
              ImportedJointCommitCopyRequest.materializedByteLimit ||
          !ImportedCommitCopyRequest.validPath(destination) ||
          _bundle(destination) ||
          !RegExp(r'^[a-f0-9]{32}$').hasMatch(attemptId) ||
          attemptId == '0' * 32 ||
          [
            ...original.request.protectedRoots,
            python,
            path.posix.dirname(python),
            path.posix.dirname(read.copyPath),
          ].any((protected) => _overlaps(protected, destination))) {
        throw const FormatException();
      }
      final raw = jsonEncode({
        'version': 1,
        'scope': 'imported-joint-commit-edit-request',
        'edit_profile': profile,
        'root': checked.root,
        'metadata_root': read.metadataRoot,
        'common_root': read.commonRoot,
        'python': python,
        'original_destination': read.destination,
        'original_run': read.runName,
        'source_copy': read.copyPath,
        'destination': destination,
        'attempt_id': attemptId,
        'commit': read.commit,
        'tree': read.tree,
        'manifest_sha256': original.request.manifestDigest,
        'manifest_files': read.expectedFiles,
        'manifest_directories': read.expectedDirectories,
        'original_bytes': read.expectedBytes,
        'expected_proposed_bytes': proposedBytes,
        'copy_history_sha256': history.digest,
        'copy_request_sha256': read.copyRequestDigest,
        'copy_receipt_sha256': read.copyReceiptDigest,
        'copy_attempt_id': read.copyAttemptId,
        'recheck_request_sha256': read.digest,
        'recheck_observation_sha256': sha256
            .convert(utf8.encode(result.recordJson))
            .toString(),
        'recheck_id': read.recheckId,
        'source_request_sha256': original.request.sourceRequestDigest,
        'source_record_sha256': original.request.sourceRecordDigest,
        'joint_context_sha256': checked.proposal.context.digest,
        'document_context_sha256':
            checked.proposal.context.documentContextDigest,
        'joint_plan_sha256': change.planDigest,
        'joint_proposal_sha256': change.digest,
        'joint_history_sha256': checked.digest,
        'expected_source_fingerprint': read.expectedFingerprint,
        'path': before.path,
        'before_mode': selected.mode,
        'before_git_blob': selected.gitBlob,
        'before_sha256': before.digest,
        'before_byte_length': before.byteLength,
        'replacement': change.replacement,
        'after_sha256': sha256.convert(after).toString(),
        'after_byte_length': after.length,
        'source_verified': false,
        'original_mutation_authorized': false,
        'execution_authorized': false,
      });
      if (raw.length > byteLimit || utf8.encode(raw).length > byteLimit) {
        throw const FormatException();
      }
      return ImportedJointCommitEditRequest._(
        copyHistory: history,
        saved: checked,
        reviewed: read,
        observation: result,
        python: python,
        destination: destination,
        attemptId: attemptId,
        expectedProposedBytes: proposedBytes,
        requestJson: raw,
      );
    } catch (_) {
      throw const FormatException('Invalid joint isolated-copy request.');
    }
  }

  /// Rebuild all proof facts from strict typed inputs. Destination and attempt ID
  /// are supplied routing data, not restored one-use consent or permission.
  factory ImportedJointCommitEditRequest.restore(
    String raw, {
    required ImportedJointCommitCopyRecord copyHistory,
    required ImportedJointCommitProposalRecord saved,
    required ImportedPlan currentPlan,
    required ImportedJointCommitCopyRecheckRequest reviewed,
    required ImportedJointCommitCopyRecheckObservation observation,
    required String python,
  }) {
    try {
      if (raw.length > byteLimit || utf8.encode(raw).length > byteLimit) {
        throw const FormatException();
      }
      rejectDuplicateJsonMembers(raw);
      final data = jsonDecode(raw);
      if (data is! Map<String, dynamic> ||
          data['destination'] is! String ||
          data['attempt_id'] is! String) {
        throw const FormatException();
      }
      final rebuilt = ImportedJointCommitEditRequest.create(
        copyHistory: copyHistory,
        saved: saved,
        currentPlan: currentPlan,
        reviewed: reviewed,
        observation: observation,
        python: python,
        destination: data['destination'] as String,
        attemptId: data['attempt_id'] as String,
      );
      if (rebuilt.requestJson != raw) throw const FormatException();
      return rebuilt;
    } catch (_) {
      throw const FormatException('Invalid joint isolated-copy request.');
    }
  }
  bool matches(ImportedJointCommitEditRequest other) =>
      requestJson == other.requestJson;
  static bool _overlaps(String a, String b) {
    a = a.toLowerCase();
    b = b.toLowerCase();
    return path.posix.equals(a, b) ||
        path.posix.isWithin(a, b) ||
        path.posix.isWithin(b, a);
  }

  static bool _bundle(String value) => value
      .split('/')
      .any(
        (part) => const [
          '.app',
          '.framework',
          '.bundle',
          '.xctest',
          '.plugin',
          '.appex',
        ].any((suffix) => part.toLowerCase().endsWith(suffix)),
      );
}

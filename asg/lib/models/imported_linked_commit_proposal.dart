// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:convert';

import 'package:crypto/crypto.dart';

import 'imported_commit_source_observation.dart';
import 'imported_linked_commit_context.dart';
import 'imported_plan.dart';
import 'imported_source_proposal.dart';
import 'source_line_diff.dart';

/// Supplied historical changed-text review, never current consent, an applicable
/// patch, a baseline copy, a source write or an execution/model-sharing grant.
final class ImportedLinkedCommitProposal {
  ImportedLinkedCommitProposal._({
    required this.root,
    required this.contextDigest,
    required this.sourceRecordDigest,
    required this.planDigest,
    required this.source,
    required this.replacement,
    required this.afterHash,
    required this.afterByteLength,
    required this.recordJson,
    required this.digest,
    required this.diff,
  });

  // Reuse the pure text policy, never its working-source context, legacy
  // committed-source record schema or approval interpretation.
  static const textByteLimit = ImportedSourceProposal.textByteLimit;
  static const lineLimit = ImportedSourceProposal.lineLimit;
  static const recordByteLimit = 64 * 1024;
  static bool validText(String text) => ImportedSourceProposal.validText(text);

  final String root, contextDigest, sourceRecordDigest, planDigest;
  final ImportedCommitSourceFile source;
  final String replacement, afterHash, recordJson, digest;
  final int afterByteLength;
  final SourceLineDiff diff;
  bool get sourceVerified => false;
  bool get repositoryAuthenticated => false;
  bool get gitStateVerified => false;
  bool get authorizesMutation => false;
  bool get authorizesCommit => false;
  bool get authorizesExecution => false;
  bool get authorizesModelSharing => false;
  String get workingTree => 'unknown';
  String get conflict => 'unknown';
  bool matches(ImportedLinkedCommitProposal other) =>
      recordJson == other.recordJson;

  /// The caller must separately establish the exact current saved approved plan
  /// and unchanged app inputs. A supplied approved flag grants no current consent.
  factory ImportedLinkedCommitProposal.create({
    required ImportedLinkedCommitContext context,
    required ImportedPlan plan,
    required String path,
    required String replacement,
  }) {
    try {
      final checked = ImportedLinkedCommitContext.restore(context.recordJson);
      final checkedPlan = ImportedPlan.fromJson(plan.toJson());
      var text = utf8.decode(utf8.encode(checkedPlan.text));
      if (checkedPlan.text.startsWith('\ufeff')) text = '\ufeff$text';
      if (!checkedPlan.approved ||
          checkedPlan.context != checked.recordJson ||
          text != checkedPlan.text ||
          !validText(replacement)) {
        throw const FormatException();
      }
      final source = checked.files.singleWhere((f) => f.source.path == path);
      if (!validText(source.source.text) || source.source.text == replacement) {
        throw const FormatException();
      }
      final planDigest = sha256
          .convert(utf8.encode(jsonEncode(checkedPlan.toJson())))
          .toString();
      final bytes = utf8.encode(replacement);
      final afterHash = sha256.convert(bytes).toString();
      final raw = jsonEncode({
        'version': 1,
        'scope': 'imported-linked-commit-proposal',
        'source_verified': false,
        'repository_authenticated': false,
        'git_state_verified': false,
        'mutation_authorized': false,
        'commit_authorized': false,
        'execution_authorized': false,
        'model_sharing_authorized': false,
        'working_tree': 'unknown',
        'conflict': 'unknown',
        'root': checked.root,
        'context_sha256': checked.digest,
        'source_record_sha256': checked.sourceRecordDigest,
        'plan_sha256': planDigest,
        'commit': checked.commit,
        'tree': checked.tree,
        'manifest_sha256': checked.manifestDigest,
        'path': source.source.path,
        'before_mode': source.mode,
        'before_git_blob': source.gitBlob,
        'before_sha256': source.source.digest,
        'before_byte_length': source.source.byteLength,
        'after_sha256': afterHash,
        'after_byte_length': bytes.length,
        'replacement': replacement,
      });
      if (raw.length > recordByteLimit ||
          utf8.encode(raw).length > recordByteLimit) {
        throw const FormatException();
      }
      return ImportedLinkedCommitProposal._(
        root: checked.root,
        contextDigest: checked.digest,
        sourceRecordDigest: checked.sourceRecordDigest,
        planDigest: planDigest,
        source: source,
        replacement: replacement,
        afterHash: afterHash,
        afterByteLength: bytes.length,
        recordJson: raw,
        digest: sha256.convert(utf8.encode(raw)).toString(),
        diff: SourceLineDiff.compare(source.source.text, replacement),
      );
    } catch (_) {
      throw const FormatException(
        'Linked committed-source preview inputs are invalid or exceed local text limits.',
      );
    }
  }
}

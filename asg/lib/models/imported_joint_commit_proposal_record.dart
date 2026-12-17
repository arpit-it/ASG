// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:convert';

import 'package:crypto/crypto.dart';

import 'imported_joint_commit_proposal.dart';
import 'structured_proposal_json.dart';

/// A local historical comparison. No live plan/owner/copy authority is restored.
final class ImportedJointCommitProposalRecord {
  ImportedJointCommitProposalRecord._(
    this.proposal,
    this.recordedAt,
    this.recordJson,
  ) : digest = sha256.convert(utf8.encode(recordJson)).toString();
  static const byteLimit = 128 * 1024;
  factory ImportedJointCommitProposalRecord.create({
    required ImportedJointCommitProposal proposal,
    required DateTime recordedAt,
  }) => ImportedJointCommitProposalRecord.decode(
    jsonEncode({
      'version': 1,
      'scope': 'historical-imported-joint-commit-proposal',
      'root': proposal.root,
      'plan_raw': proposal.planRaw,
      'proposal': proposal.recordJson,
      'recorded_at': recordedAt.toUtc().toIso8601String(),
      'execution_authorized': false,
      'copy_authorized': false,
      'mutation_authorized': false,
    }),
  );
  factory ImportedJointCommitProposalRecord.decode(String raw) {
    try {
      if (raw.length > byteLimit || utf8.encode(raw).length > byteLimit) {
        throw const FormatException();
      }
      rejectDuplicateJsonMembers(raw);
      final d = jsonDecode(raw);
      const keys = {
        'version',
        'scope',
        'root',
        'plan_raw',
        'proposal',
        'recorded_at',
        'execution_authorized',
        'copy_authorized',
        'mutation_authorized',
      };
      if (d is! Map<String, dynamic> ||
          d.length != keys.length ||
          !d.keys.toSet().containsAll(keys) ||
          d['version'] is! int ||
          d['version'] != 1 ||
          d['scope'] != 'historical-imported-joint-commit-proposal' ||
          d['root'] is! String ||
          d['plan_raw'] is! String ||
          d['proposal'] is! String ||
          d['recorded_at'] is! String ||
          d['execution_authorized'] != false ||
          d['copy_authorized'] != false ||
          d['mutation_authorized'] != false) {
        throw const FormatException();
      }
      final proposalRaw = d['proposal'] as String;
      rejectDuplicateJsonMembers(proposalRaw);
      final p = jsonDecode(proposalRaw);
      if (p is! Map<String, dynamic> ||
          p['path'] is! String ||
          p['replacement'] is! String) {
        throw const FormatException();
      }
      final proposal = ImportedJointCommitProposal.fromHistoricalPlan(
        root: d['root'] as String,
        planRaw: d['plan_raw'] as String,
        path: p['path'] as String,
        replacement: p['replacement'] as String,
      );
      if (proposal.recordJson != proposalRaw) throw const FormatException();
      final time = DateTime.parse(d['recorded_at'] as String).toUtc();
      final canonical = jsonEncode({
        'version': 1,
        'scope': 'historical-imported-joint-commit-proposal',
        'root': proposal.root,
        'plan_raw': proposal.planRaw,
        'proposal': proposal.recordJson,
        'recorded_at': time.toIso8601String(),
        'execution_authorized': false,
        'copy_authorized': false,
        'mutation_authorized': false,
      });
      if (canonical != raw) throw const FormatException();
      return ImportedJointCommitProposalRecord._(proposal, time, raw);
    } catch (_) {
      throw const FormatException(
        'Saved joint comparison is invalid or oversized.',
      );
    }
  }
  final ImportedJointCommitProposal proposal;
  final DateTime recordedAt;
  final String recordJson, digest;
  String get root => proposal.root;
  String encode() => recordJson;
}

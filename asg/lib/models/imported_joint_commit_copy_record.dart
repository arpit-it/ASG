// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:convert';

import 'package:crypto/crypto.dart';

import 'imported_joint_commit_copy_observation.dart';
import 'imported_joint_commit_copy_request.dart';
import 'structured_proposal_json.dart';
import 'imported_linked_commit_source_history.dart';
import 'imported_commit_copy_request.dart';
import 'imported_joint_commit_proposal_record.dart';

enum ImportedJointCommitCopyPhase { pending, prepared, refused, unconfirmed }

/// Immutable operation history, never restart process ownership or current consent.
final class ImportedJointCommitCopyAttempt {
  const ImportedJointCommitCopyAttempt._(
    this.request,
    this.phase,
    this.observation,
    this.startedAt,
    this.finishedAt,
    this.acknowledgedAt,
  );
  final ImportedJointCommitCopyRequest request;
  final ImportedJointCommitCopyPhase phase;
  final ImportedJointCommitCopyObservation? observation;
  final DateTime startedAt;
  final DateTime? finishedAt, acknowledgedAt;
  bool get needsRecovery =>
      phase != ImportedJointCommitCopyPhase.prepared && acknowledgedAt == null;
  Map<String, Object?> toJson() => {
    'saved_comparison': request.saved.encode(),
    'source_record': request.sourceRecord.data,
    'request': request.requestJson,
    'phase': phase.name,
    'observation': observation?.recordJson,
    'startedAt': startedAt.toIso8601String(),
    'finishedAt': finishedAt?.toIso8601String(),
    'acknowledgedAt': acknowledgedAt?.toIso8601String(),
  };
}

final class ImportedJointCommitCopyRecord {
  ImportedJointCommitCopyRecord._(
    this.root,
    List<ImportedJointCommitCopyAttempt> attempts,
    this.recordJson,
    this.digest,
  ) : attempts = List.unmodifiable(attempts);
  static const byteLimit = 512 * 1024, attemptLimit = 16;
  // Reserve worst-case nested JSON escaping plus final/acknowledgement times
  // before host dispatch. No history/comparison is dropped to make room.
  static const settlementReserve =
      6 * ImportedJointCommitCopyObservation.responseLimit + 1024;
  final String root, recordJson, digest;
  final List<ImportedJointCommitCopyAttempt> attempts;
  ImportedJointCommitCopyAttempt? get latest =>
      attempts.isEmpty ? null : attempts.last;
  bool get needsRecovery => latest?.needsRecovery ?? false;
  bool get canBegin => !needsRecovery && attempts.length < attemptLimit;
  ImportedJointCommitCopyAttempt? get lastPrepared {
    for (final attempt in attempts.reversed) {
      if (attempt.phase == ImportedJointCommitCopyPhase.prepared) {
        return attempt;
      }
    }
    return null;
  }

  factory ImportedJointCommitCopyRecord.empty(String root) => _build(root, []);
  static ImportedJointCommitCopyRecord _build(
    String root,
    List<ImportedJointCommitCopyAttempt> attempts,
  ) => ImportedJointCommitCopyRecord.decode(
    jsonEncode({
      'version': 1,
      'scope': 'imported-joint-commit-copy-history',
      'root': root,
      'attempts': attempts.map((a) => a.toJson()).toList(),
    }),
  );

  ImportedJointCommitCopyRecord begin(
    ImportedJointCommitCopyRequest request,
    DateTime at,
  ) {
    if (!canBegin ||
        request.root != root ||
        attempts.any((a) => a.request.attemptId == request.attemptId)) {
      throw StateError(
        'Copy history requires recovery or has reached its limit.',
      );
    }
    return _build(root, [
      ...attempts,
      ImportedJointCommitCopyAttempt._(
        request,
        ImportedJointCommitCopyPhase.pending,
        null,
        at.toUtc(),
        null,
        null,
      ),
    ]);
  }

  ImportedJointCommitCopyRecord settle(
    ImportedJointCommitCopyRequest request,
    ImportedJointCommitCopyObservation? observation,
    DateTime at, {
    bool unconfirmed = false,
  }) {
    final last = latest;
    if (last == null ||
        last.phase != ImportedJointCommitCopyPhase.pending ||
        last.acknowledgedAt != null ||
        !last.request.matches(request) ||
        (!unconfirmed && observation == null)) {
      throw StateError('Copy attempt changed. Reload history.');
    }
    final checked = observation == null
        ? null
        : ImportedJointCommitCopyObservation.fromJson(
            observation.recordJson,
            request: request,
          );
    final phase = (unconfirmed || checked?.cleanupUncertain == true)
        ? ImportedJointCommitCopyPhase.unconfirmed
        : checked!.status == ImportedJointCommitCopyStatus.prepared
        ? ImportedJointCommitCopyPhase.prepared
        : ImportedJointCommitCopyPhase.refused;
    return _build(root, [
      ...attempts.take(attempts.length - 1),
      ImportedJointCommitCopyAttempt._(
        request,
        phase,
        checked,
        last.startedAt,
        at.toUtc(),
        null,
      ),
    ]);
  }

  /// Operator acknowledgement records inspection only; it promotes no receipt,
  /// replays no operation and cannot establish that a saved PID is safe to kill.
  ImportedJointCommitCopyRecord acknowledge(DateTime at) {
    final last = latest;
    if (last == null || !last.needsRecovery) {
      throw StateError('No unresolved copy attempt.');
    }
    return _build(root, [
      ...attempts.take(attempts.length - 1),
      ImportedJointCommitCopyAttempt._(
        last.request,
        last.phase,
        last.observation,
        last.startedAt,
        last.finishedAt,
        at.toUtc(),
      ),
    ]);
  }

  factory ImportedJointCommitCopyRecord.decode(String raw) {
    try {
      if (raw.length > byteLimit || utf8.encode(raw).length > byteLimit) {
        throw const FormatException();
      }
      final data = jsonDecode(raw);
      rejectDuplicateJsonMembers(raw);
      if (data is! Map<String, dynamic> ||
          data.length != 4 ||
          !data.keys.toSet().containsAll({
            'version',
            'scope',
            'root',
            'attempts',
          }) ||
          data['version'] is! int ||
          data['version'] != 1 ||
          data['scope'] != 'imported-joint-commit-copy-history' ||
          data['root'] is! String ||
          !ImportedCommitCopyRequest.validPath(data['root'] as String) ||
          data['attempts'] is! List ||
          (data['attempts'] as List).length > attemptLimit) {
        throw const FormatException();
      }
      final root = data['root'] as String,
          attempts = <ImportedJointCommitCopyAttempt>[];
      final ids = <String>{};
      for (final row in data['attempts'] as List) {
        if (row is! Map<String, dynamic> ||
            row.length != 8 ||
            !row.keys.toSet().containsAll({
              'saved_comparison',
              'source_record',
              'request',
              'phase',
              'observation',
              'startedAt',
              'finishedAt',
              'acknowledgedAt',
            }) ||
            row['saved_comparison'] is! String ||
            row['request'] is! String ||
            row['phase'] is! String) {
          throw const FormatException();
        }
        final request = ImportedJointCommitCopyRequest.restore(
          row['request'] as String,
          sourceRecord: ImportedLinkedCommitSourceRecord.decode(
            row['source_record'],
          ),
          saved: ImportedJointCommitProposalRecord.decode(
            row['saved_comparison'] as String,
          ),
        );
        if (request.root != root || !ids.add(request.attemptId)) {
          throw const FormatException();
        }
        final phase = ImportedJointCommitCopyPhase.values.singleWhere(
          (v) => v.name == row['phase'],
        );
        final observation = row['observation'] == null
            ? null
            : ImportedJointCommitCopyObservation.fromJson(
                row['observation'] as String,
                request: request,
              );
        if (observation != null &&
            observation.recordJson != row['observation']) {
          throw const FormatException();
        }
        final started = _time(row['startedAt']);
        final finished = row['finishedAt'] == null
            ? null
            : _time(row['finishedAt']);
        final acknowledged = row['acknowledgedAt'] == null
            ? null
            : _time(row['acknowledgedAt']);
        if ((finished != null && finished.isBefore(started)) ||
            (acknowledged != null &&
                acknowledged.isBefore(finished ?? started)) ||
            (phase == ImportedJointCommitCopyPhase.pending &&
                (finished != null || observation != null)) ||
            (phase != ImportedJointCommitCopyPhase.pending &&
                finished == null) ||
            (phase == ImportedJointCommitCopyPhase.prepared &&
                (observation?.status !=
                        ImportedJointCommitCopyStatus.prepared ||
                    acknowledged != null)) ||
            (phase == ImportedJointCommitCopyPhase.refused &&
                (observation?.status != ImportedJointCommitCopyStatus.refused ||
                    observation?.cleanupUncertain == true))) {
          throw const FormatException();
        }
        if (attempts.isNotEmpty &&
            (attempts.last.needsRecovery ||
                started.isBefore(
                  attempts.last.acknowledgedAt ??
                      attempts.last.finishedAt ??
                      attempts.last.startedAt,
                ))) {
          throw const FormatException();
        }
        attempts.add(
          ImportedJointCommitCopyAttempt._(
            request,
            phase,
            observation,
            started,
            finished,
            acknowledged,
          ),
        );
      }
      final canonical = jsonEncode({
        'version': 1,
        'scope': 'imported-joint-commit-copy-history',
        'root': root,
        'attempts': attempts.map((a) => a.toJson()).toList(),
      });
      if (canonical != raw ||
          (attempts.isNotEmpty &&
              attempts.last.phase == ImportedJointCommitCopyPhase.pending &&
              attempts.last.acknowledgedAt == null &&
              utf8.encode(raw).length + settlementReserve > byteLimit)) {
        throw const FormatException();
      }
      return ImportedJointCommitCopyRecord._(
        root,
        attempts,
        raw,
        sha256.convert(utf8.encode(raw)).toString(),
      );
    } catch (_) {
      throw const FormatException(
        'Saved joint original-baseline copy history is invalid.',
      );
    }
  }
  static DateTime _time(Object? value) {
    if (value is! String) throw const FormatException();
    final at = DateTime.parse(value).toUtc();
    if (at.toIso8601String() != value) throw const FormatException();
    return at;
  }
}

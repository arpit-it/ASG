// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:convert';

import 'package:crypto/crypto.dart';

import 'imported_linked_commit_copy_observation.dart';
import 'imported_linked_commit_copy_request.dart';
import 'structured_proposal_json.dart';
import 'imported_commit_copy_request.dart';
import 'imported_linked_commit_proposal_record.dart';

enum ImportedLinkedCommitCopyPhase { pending, prepared, refused, unconfirmed }

/// Immutable operation history, never restart process ownership or current consent.
final class ImportedLinkedCommitCopyAttempt {
  const ImportedLinkedCommitCopyAttempt._(
    this.request,
    this.phase,
    this.observation,
    this.startedAt,
    this.finishedAt,
    this.acknowledgedAt,
  );
  final ImportedLinkedCommitCopyRequest request;
  final ImportedLinkedCommitCopyPhase phase;
  final ImportedLinkedCommitCopyObservation? observation;
  final DateTime startedAt;
  final DateTime? finishedAt, acknowledgedAt;
  bool get needsRecovery =>
      phase != ImportedLinkedCommitCopyPhase.prepared && acknowledgedAt == null;
  Map<String, Object?> toJson() => {
    'saved_comparison': request.saved.encode(),
    'request': request.requestJson,
    'phase': phase.name,
    'observation': observation?.recordJson,
    'startedAt': startedAt.toIso8601String(),
    'finishedAt': finishedAt?.toIso8601String(),
    'acknowledgedAt': acknowledgedAt?.toIso8601String(),
  };
}

final class ImportedLinkedCommitCopyRecord {
  ImportedLinkedCommitCopyRecord._(
    this.root,
    List<ImportedLinkedCommitCopyAttempt> attempts,
    this.recordJson,
    this.digest,
  ) : attempts = List.unmodifiable(attempts);
  static const byteLimit = 512 * 1024, attemptLimit = 16;
  // Reserve worst-case nested JSON escaping plus final/acknowledgement times
  // before host dispatch. No history/comparison is dropped to make room.
  static const settlementReserve =
      6 * ImportedLinkedCommitCopyObservation.responseLimit + 1024;
  final String root, recordJson, digest;
  final List<ImportedLinkedCommitCopyAttempt> attempts;
  ImportedLinkedCommitCopyAttempt? get latest =>
      attempts.isEmpty ? null : attempts.last;
  bool get needsRecovery => latest?.needsRecovery ?? false;
  bool get canBegin => !needsRecovery && attempts.length < attemptLimit;
  ImportedLinkedCommitCopyAttempt? get lastPrepared {
    for (final attempt in attempts.reversed) {
      if (attempt.phase == ImportedLinkedCommitCopyPhase.prepared) {
        return attempt;
      }
    }
    return null;
  }

  factory ImportedLinkedCommitCopyRecord.empty(String root) => _build(root, []);
  static ImportedLinkedCommitCopyRecord _build(
    String root,
    List<ImportedLinkedCommitCopyAttempt> attempts,
  ) => ImportedLinkedCommitCopyRecord.decode(
    jsonEncode({
      'version': 1,
      'scope': 'imported-linked-commit-copy-history',
      'root': root,
      'attempts': attempts.map((a) => a.toJson()).toList(),
    }),
  );

  ImportedLinkedCommitCopyRecord begin(
    ImportedLinkedCommitCopyRequest request,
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
      ImportedLinkedCommitCopyAttempt._(
        request,
        ImportedLinkedCommitCopyPhase.pending,
        null,
        at.toUtc(),
        null,
        null,
      ),
    ]);
  }

  ImportedLinkedCommitCopyRecord settle(
    ImportedLinkedCommitCopyRequest request,
    ImportedLinkedCommitCopyObservation? observation,
    DateTime at, {
    bool unconfirmed = false,
  }) {
    final last = latest;
    if (last == null ||
        last.phase != ImportedLinkedCommitCopyPhase.pending ||
        last.acknowledgedAt != null ||
        !last.request.matches(request) ||
        (!unconfirmed && observation == null)) {
      throw StateError('Copy attempt changed. Reload history.');
    }
    final checked = observation == null
        ? null
        : ImportedLinkedCommitCopyObservation.fromJson(
            observation.recordJson,
            request: request,
          );
    final phase = (unconfirmed || checked?.cleanupUncertain == true)
        ? ImportedLinkedCommitCopyPhase.unconfirmed
        : checked!.status == ImportedLinkedCommitCopyStatus.prepared
        ? ImportedLinkedCommitCopyPhase.prepared
        : ImportedLinkedCommitCopyPhase.refused;
    return _build(root, [
      ...attempts.take(attempts.length - 1),
      ImportedLinkedCommitCopyAttempt._(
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
  ImportedLinkedCommitCopyRecord acknowledge(DateTime at) {
    final last = latest;
    if (last == null || !last.needsRecovery) {
      throw StateError('No unresolved copy attempt.');
    }
    return _build(root, [
      ...attempts.take(attempts.length - 1),
      ImportedLinkedCommitCopyAttempt._(
        last.request,
        last.phase,
        last.observation,
        last.startedAt,
        last.finishedAt,
        at.toUtc(),
      ),
    ]);
  }

  factory ImportedLinkedCommitCopyRecord.decode(String raw) {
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
          data['scope'] != 'imported-linked-commit-copy-history' ||
          data['root'] is! String ||
          !ImportedCommitCopyRequest.validPath(data['root'] as String) ||
          data['attempts'] is! List ||
          (data['attempts'] as List).length > attemptLimit) {
        throw const FormatException();
      }
      final root = data['root'] as String,
          attempts = <ImportedLinkedCommitCopyAttempt>[];
      final ids = <String>{};
      for (final row in data['attempts'] as List) {
        if (row is! Map<String, dynamic> ||
            row.length != 7 ||
            !row.keys.toSet().containsAll({
              'saved_comparison',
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
        final request = ImportedLinkedCommitCopyRequest.restore(
          row['request'] as String,
          saved: ImportedLinkedCommitProposalRecord.decode(
            row['saved_comparison'] as String,
          ),
        );
        if (request.root != root || !ids.add(request.attemptId)) {
          throw const FormatException();
        }
        final phase = ImportedLinkedCommitCopyPhase.values.singleWhere(
          (v) => v.name == row['phase'],
        );
        final observation = row['observation'] == null
            ? null
            : ImportedLinkedCommitCopyObservation.fromJson(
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
            (phase == ImportedLinkedCommitCopyPhase.pending &&
                (finished != null || observation != null)) ||
            (phase != ImportedLinkedCommitCopyPhase.pending &&
                finished == null) ||
            (phase == ImportedLinkedCommitCopyPhase.prepared &&
                (observation?.status !=
                        ImportedLinkedCommitCopyStatus.prepared ||
                    acknowledged != null)) ||
            (phase == ImportedLinkedCommitCopyPhase.refused &&
                (observation?.status !=
                        ImportedLinkedCommitCopyStatus.refused ||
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
          ImportedLinkedCommitCopyAttempt._(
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
        'scope': 'imported-linked-commit-copy-history',
        'root': root,
        'attempts': attempts.map((a) => a.toJson()).toList(),
      });
      if (canonical != raw ||
          (attempts.isNotEmpty &&
              attempts.last.phase == ImportedLinkedCommitCopyPhase.pending &&
              attempts.last.acknowledgedAt == null &&
              utf8.encode(raw).length + settlementReserve > byteLimit)) {
        throw const FormatException();
      }
      return ImportedLinkedCommitCopyRecord._(
        root,
        attempts,
        raw,
        sha256.convert(utf8.encode(raw)).toString(),
      );
    } catch (_) {
      throw const FormatException(
        'Saved linked original-baseline copy history is invalid.',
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

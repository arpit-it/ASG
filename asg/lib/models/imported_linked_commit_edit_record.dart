// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:convert';

import 'package:crypto/crypto.dart';

import 'imported_linked_commit_edit_observation.dart';
import 'imported_linked_commit_edit_request.dart';
import 'structured_proposal_json.dart';
import 'imported_commit_copy_request.dart';
import 'imported_linked_commit_copy_record.dart';
import 'imported_linked_commit_copy_recheck_request.dart';
import 'imported_linked_commit_copy_recheck_observation.dart';

enum ImportedLinkedCommitEditPhase { pending, prepared, refused, unconfirmed }

/// Immutable operation history, never restart process ownership or current consent.
final class ImportedLinkedCommitEditAttempt {
  const ImportedLinkedCommitEditAttempt._(
    this.request,
    this.phase,
    this.observation,
    this.startedAt,
    this.finishedAt,
    this.acknowledgedAt,
  );
  final ImportedLinkedCommitEditRequest request;
  final ImportedLinkedCommitEditPhase phase;
  final ImportedLinkedCommitEditObservation? observation;
  final DateTime startedAt;
  final DateTime? finishedAt, acknowledgedAt;
  bool get needsRecovery =>
      phase != ImportedLinkedCommitEditPhase.prepared && acknowledgedAt == null;
  Map<String, Object?> toJson() => {
    'copy_history': request.copyHistory.recordJson,
    'recheck_request': request.reviewed.requestJson,
    'recheck_observation': request.observation.recordJson,
    'request': request.requestJson,
    'phase': phase.name,
    'observation': observation?.recordJson,
    'startedAt': startedAt.toIso8601String(),
    'finishedAt': finishedAt?.toIso8601String(),
    'acknowledgedAt': acknowledgedAt?.toIso8601String(),
  };
}

final class ImportedLinkedCommitEditRecord {
  ImportedLinkedCommitEditRecord._(
    this.root,
    List<ImportedLinkedCommitEditAttempt> attempts,
    this.recordJson,
    this.digest,
  ) : attempts = List.unmodifiable(attempts);
  static const byteLimit = 1024 * 1024, attemptLimit = 16;
  // Reserve worst-case nested JSON escaping plus final/acknowledgement times
  // before host dispatch. No history/comparison is dropped to make room.
  static const settlementReserve =
      6 * ImportedLinkedCommitEditObservation.responseLimit + 1024;
  final String root, recordJson, digest;
  final List<ImportedLinkedCommitEditAttempt> attempts;
  ImportedLinkedCommitEditAttempt? get latest =>
      attempts.isEmpty ? null : attempts.last;
  bool get needsRecovery => latest?.needsRecovery ?? false;
  bool get canBegin => !needsRecovery && attempts.length < attemptLimit;
  ImportedLinkedCommitEditAttempt? get lastPrepared {
    for (final attempt in attempts.reversed) {
      if (attempt.phase == ImportedLinkedCommitEditPhase.prepared) {
        return attempt;
      }
    }
    return null;
  }

  factory ImportedLinkedCommitEditRecord.empty(String root) => _build(root, []);
  static ImportedLinkedCommitEditRecord _build(
    String root,
    List<ImportedLinkedCommitEditAttempt> attempts,
  ) => ImportedLinkedCommitEditRecord.decode(
    jsonEncode({
      'version': 1,
      'scope': 'imported-linked-commit-edit-history',
      'root': root,
      'attempts': attempts.map((a) => a.toJson()).toList(),
    }),
  );

  ImportedLinkedCommitEditRecord begin(
    ImportedLinkedCommitEditRequest request,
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
      ImportedLinkedCommitEditAttempt._(
        request,
        ImportedLinkedCommitEditPhase.pending,
        null,
        at.toUtc(),
        null,
        null,
      ),
    ]);
  }

  ImportedLinkedCommitEditRecord settle(
    ImportedLinkedCommitEditRequest request,
    ImportedLinkedCommitEditObservation? observation,
    DateTime at, {
    bool unconfirmed = false,
  }) {
    final last = latest;
    if (last == null ||
        last.phase != ImportedLinkedCommitEditPhase.pending ||
        last.acknowledgedAt != null ||
        !last.request.matches(request) ||
        (!unconfirmed && observation == null)) {
      throw StateError('Copy attempt changed. Reload history.');
    }
    final checked = observation == null
        ? null
        : ImportedLinkedCommitEditObservation.fromJson(
            observation.recordJson,
            request: request,
          );
    final phase = (unconfirmed || checked?.cleanupUncertain == true)
        ? ImportedLinkedCommitEditPhase.unconfirmed
        : checked!.status == ImportedLinkedCommitEditStatus.prepared
        ? ImportedLinkedCommitEditPhase.prepared
        : ImportedLinkedCommitEditPhase.refused;
    return _build(root, [
      ...attempts.take(attempts.length - 1),
      ImportedLinkedCommitEditAttempt._(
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
  ImportedLinkedCommitEditRecord acknowledge(DateTime at) {
    final last = latest;
    if (last == null || !last.needsRecovery) {
      throw StateError('No unresolved copy attempt.');
    }
    return _build(root, [
      ...attempts.take(attempts.length - 1),
      ImportedLinkedCommitEditAttempt._(
        last.request,
        last.phase,
        last.observation,
        last.startedAt,
        last.finishedAt,
        at.toUtc(),
      ),
    ]);
  }

  factory ImportedLinkedCommitEditRecord.decode(String raw) {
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
          data['scope'] != 'imported-linked-commit-edit-history' ||
          data['root'] is! String ||
          !ImportedCommitCopyRequest.validPath(data['root'] as String) ||
          data['attempts'] is! List ||
          (data['attempts'] as List).length > attemptLimit) {
        throw const FormatException();
      }
      final root = data['root'] as String,
          attempts = <ImportedLinkedCommitEditAttempt>[];
      final ids = <String>{};
      for (final row in data['attempts'] as List) {
        if (row is! Map<String, dynamic> ||
            row.length != 9 ||
            !row.keys.toSet().containsAll({
              'copy_history',
              'recheck_request',
              'recheck_observation',
              'request',
              'phase',
              'observation',
              'startedAt',
              'finishedAt',
              'acknowledgedAt',
            }) ||
            row['copy_history'] is! String ||
            row['recheck_request'] is! String ||
            row['recheck_observation'] is! String ||
            row['request'] is! String ||
            row['phase'] is! String) {
          throw const FormatException();
        }
        final original = ImportedLinkedCommitCopyRecord.decode(
          row['copy_history'] as String,
        );
        final rawRequest = row['request'] as String;
        if (rawRequest.length > ImportedLinkedCommitEditRequest.byteLimit ||
            utf8.encode(rawRequest).length >
                ImportedLinkedCommitEditRequest.byteLimit) {
          throw const FormatException();
        }
        rejectDuplicateJsonMembers(rawRequest);
        final requestData = jsonDecode(rawRequest);
        if (requestData is! Map<String, dynamic> ||
            requestData['python'] is! String ||
            original.lastPrepared == null) {
          throw const FormatException();
        }
        final python = requestData['python'] as String;
        final read = ImportedLinkedCommitCopyRecheckRequest.restore(
          row['recheck_request'] as String,
          history: original,
          python: python,
        );
        final observed = ImportedLinkedCommitCopyRecheckObservation.fromJson(
          row['recheck_observation'] as String,
          request: read,
        );
        final saved = original.lastPrepared!.request.saved;
        final request = ImportedLinkedCommitEditRequest.restore(
          rawRequest,
          copyHistory: original,
          saved: saved,
          currentPlan: saved.plan,
          reviewed: read,
          observation: observed,
          python: python,
        );

        if (request.root != root || !ids.add(request.attemptId)) {
          throw const FormatException();
        }
        final phase = ImportedLinkedCommitEditPhase.values.singleWhere(
          (v) => v.name == row['phase'],
        );
        final observation = row['observation'] == null
            ? null
            : ImportedLinkedCommitEditObservation.fromJson(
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
            (phase == ImportedLinkedCommitEditPhase.pending &&
                (finished != null || observation != null)) ||
            (phase != ImportedLinkedCommitEditPhase.pending &&
                finished == null) ||
            (phase == ImportedLinkedCommitEditPhase.prepared &&
                (observation?.status !=
                        ImportedLinkedCommitEditStatus.prepared ||
                    acknowledged != null)) ||
            (phase == ImportedLinkedCommitEditPhase.refused &&
                (observation?.status !=
                        ImportedLinkedCommitEditStatus.refused ||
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
          ImportedLinkedCommitEditAttempt._(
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
        'scope': 'imported-linked-commit-edit-history',
        'root': root,
        'attempts': attempts.map((a) => a.toJson()).toList(),
      });
      if (canonical != raw ||
          (attempts.isNotEmpty &&
              attempts.last.phase == ImportedLinkedCommitEditPhase.pending &&
              attempts.last.acknowledgedAt == null &&
              utf8.encode(raw).length + settlementReserve > byteLimit)) {
        throw const FormatException();
      }
      return ImportedLinkedCommitEditRecord._(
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

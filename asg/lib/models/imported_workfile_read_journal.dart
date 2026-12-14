// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:convert';

import 'package:crypto/crypto.dart';

import 'imported_workfile_comparison.dart';
import 'structured_proposal_json.dart';

enum ImportedWorkfileReadState {
  reserved,
  returned,
  failedLocally,
  stoppedLocally,
}

/// Writer-recorded aggregate metadata, never a restorable comparison result.
final class ImportedWorkfileReadSummary {
  ImportedWorkfileReadSummary._(
    this.observationDigest,
    this.status,
    this.returnedFileCount,
    this.aggregateBytes,
  );
  factory ImportedWorkfileReadSummary.fromObservation(
    ImportedWorkfileObservation value,
  ) => ImportedWorkfileReadSummary._(
    sha256.convert(utf8.encode(value.recordJson)).toString(),
    value.status,
    value.files.length,
    value.files.fold<int>(0, (sum, file) => sum + file.byteLength),
  );
  final String observationDigest;
  final ImportedWorkfileStatus status;
  final int returnedFileCount, aggregateBytes;
  Map<String, Object?> toJson() => {
    'observation_sha256': observationDigest,
    'status': status.name,
    'returned_file_count': returnedFileCount,
    'aggregate_bytes': aggregateBytes,
  };
  static ImportedWorkfileReadSummary _decode(Object? value) {
    final d = _object(value, const [
      'observation_sha256',
      'status',
      'returned_file_count',
      'aggregate_bytes',
    ]);
    final status = ImportedWorkfileStatus.values.byName(d['status'] as String);
    if (!_digest(d['observation_sha256']) ||
        d['returned_file_count'] is! int ||
        d['aggregate_bytes'] is! int) {
      throw const FormatException();
    }
    final count = d['returned_file_count'] as int,
        bytes = d['aggregate_bytes'] as int;
    if (status == ImportedWorkfileStatus.observed) {
      if (count < 1 ||
          count > 4 ||
          bytes < 0 ||
          bytes > ImportedWorkfileObservation.aggregateLimit ||
          bytes > count * ImportedWorkfileObservation.fileLimit) {
        throw const FormatException();
      }
    } else if (count != 0 || bytes != 0) {
      throw const FormatException();
    }
    return ImportedWorkfileReadSummary._(
      d['observation_sha256'] as String,
      status,
      count,
      bytes,
    );
  }
}

final class ImportedWorkfileReadAttempt {
  ImportedWorkfileReadAttempt._({
    required this.sequence,
    required this.comparisonId,
    required this.requestDigest,
    required this.inputDigest,
    required this.indexRequestDigest,
    required this.indexObservationDigest,
    required this.selectedCount,
    required this.linked,
    required this.startedAt,
    required this.finishedAt,
    required this.state,
    required this.summary,
  });
  final int sequence;
  final String comparisonId,
      requestDigest,
      inputDigest,
      indexRequestDigest,
      indexObservationDigest;
  final int selectedCount;
  final bool linked;
  final DateTime startedAt;
  final DateTime? finishedAt;
  final ImportedWorkfileReadState state;
  final ImportedWorkfileReadSummary? summary;
  Map<String, Object?> toJson() => {
    'sequence': sequence,
    'comparison_id': comparisonId,
    'request_sha256': requestDigest,
    'inputs_sha256': inputDigest,
    'index_request_sha256': indexRequestDigest,
    'index_observation_sha256': indexObservationDigest,
    'selected_count': selectedCount,
    'profile': linked ? 'linked' : 'direct',
    'started_at': startedAt.toIso8601String(),
    'finished_at': finishedAt?.toIso8601String(),
    'state': state.name,
    'summary': summary?.toJson(),
  };
  static ImportedWorkfileReadAttempt _decode(Object? value) {
    final d = _object(value, const [
      'sequence',
      'comparison_id',
      'request_sha256',
      'inputs_sha256',
      'index_request_sha256',
      'index_observation_sha256',
      'selected_count',
      'profile',
      'started_at',
      'finished_at',
      'state',
      'summary',
    ]);
    if (utf8.encode(jsonEncode(d)).length > 1024 ||
        !_integer(d['sequence']) ||
        d['comparison_id'] is! String ||
        !RegExp(r'^[a-f0-9]{32}$').hasMatch(d['comparison_id'] as String) ||
        d['comparison_id'] == '0' * 32 ||
        !_digest(d['request_sha256']) ||
        !_digest(d['inputs_sha256']) ||
        !_digest(d['index_request_sha256']) ||
        !_digest(d['index_observation_sha256']) ||
        d['selected_count'] is! int ||
        d['selected_count'] < 1 ||
        d['selected_count'] > 4 ||
        !const ['direct', 'linked'].contains(d['profile'])) {
      throw const FormatException();
    }
    final state = ImportedWorkfileReadState.values.byName(d['state'] as String);
    final start = _time(d['started_at']);
    final finish = d['finished_at'] == null ? null : _time(d['finished_at']);
    if ((state == ImportedWorkfileReadState.reserved) != (finish == null) ||
        (finish != null && finish.isBefore(start)) ||
        (state == ImportedWorkfileReadState.returned) !=
            (d['summary'] != null)) {
      throw const FormatException();
    }
    final summary = d['summary'] == null
        ? null
        : ImportedWorkfileReadSummary._decode(d['summary']);
    if (summary?.status == ImportedWorkfileStatus.observed &&
        summary!.returnedFileCount != d['selected_count']) {
      throw const FormatException();
    }
    return ImportedWorkfileReadAttempt._(
      sequence: d['sequence'] as int,
      comparisonId: d['comparison_id'] as String,
      requestDigest: d['request_sha256'] as String,
      inputDigest: d['inputs_sha256'] as String,
      indexRequestDigest: d['index_request_sha256'] as String,
      indexObservationDigest: d['index_observation_sha256'] as String,
      selectedCount: d['selected_count'] as int,
      linked: d['profile'] == 'linked',
      startedAt: start,
      finishedAt: finish,
      state: state,
      summary: summary,
    );
  }
}

final class ImportedWorkfileReadJournal {
  ImportedWorkfileReadJournal._(
    this.workspaceId,
    this.nextSequence,
    List<ImportedWorkfileReadAttempt> attempts,
    this.lastReturnedSequence,
  ) : attempts = List.unmodifiable(attempts);
  factory ImportedWorkfileReadJournal.empty(String workspaceId) =>
      ImportedWorkfileReadJournal.decode(
        jsonEncode({
          'version': 1,
          'workspace_id': workspaceId,
          'next_sequence': 1,
          'last_returned_sequence': null,
          'attempts': [],
        }),
      );
  static const maxSequence = 9007199254740991;
  static const byteLimit = 128 * 1024;
  final String workspaceId;
  final int nextSequence;
  final List<ImportedWorkfileReadAttempt> attempts;
  final int? lastReturnedSequence;
  String encode() => jsonEncode({
    'version': 1,
    'workspace_id': workspaceId,
    'next_sequence': nextSequence,
    'last_returned_sequence': lastReturnedSequence,
    'attempts': attempts.map((e) => e.toJson()).toList(),
  });
  factory ImportedWorkfileReadJournal.decode(String raw) {
    try {
      if (raw.length > byteLimit || utf8.encode(raw).length > byteLimit) {
        throw const FormatException();
      }
      rejectDuplicateJsonMembers(raw);
      final d = _object(jsonDecode(raw), const [
        'version',
        'workspace_id',
        'next_sequence',
        'last_returned_sequence',
        'attempts',
      ]);
      if (d['version'] is! int ||
          d['version'] != 1 ||
          d['workspace_id'] is! String ||
          !RegExp(r'^imported-[a-f0-9]{64}$')
              .hasMatch(d['workspace_id'] as String) ||
          !_integer(d['next_sequence']) ||
          d['attempts'] is! List) {
        throw const FormatException();
      }
      final entries = (d['attempts'] as List)
          .map(ImportedWorkfileReadAttempt._decode)
          .toList();
      if (entries.length > 65) throw const FormatException();
      var previous = 0, unknown = 0;
      final ids = <String>{};
      int? returned;
      for (final entry in entries) {
        if (entry.sequence <= previous ||
            entry.sequence >= (d['next_sequence'] as int) ||
            !ids.add(entry.comparisonId)) {
          throw const FormatException();
        }
        previous = entry.sequence;
        if (entry.state == ImportedWorkfileReadState.reserved) unknown++;
        if (entry.state == ImportedWorkfileReadState.returned) {
          returned = entry.sequence;
        }
      }
      final pointer = d['last_returned_sequence'];
      if (unknown > 32 ||
          (pointer != null && !_integer(pointer)) ||
          pointer != returned) {
        throw const FormatException();
      }
      final settled = entries
          .where((e) => e.state != ImportedWorkfileReadState.reserved)
          .toList();
      final retained = settled.reversed.take(32).map((e) => e.sequence).toSet();
      if (returned != null) retained.add(returned);
      if (settled.any((e) => !retained.contains(e.sequence))) {
        throw const FormatException();
      }
      return ImportedWorkfileReadJournal._(
        d['workspace_id'] as String,
        d['next_sequence'] as int,
        entries,
        pointer as int?,
      );
    } catch (_) {
      throw const FormatException('Saved workfile-read history is unreadable.');
    }
  }
  ImportedWorkfileReadJournal reserve({
    required String comparisonId,
    required String requestDigest,
    required String inputDigest,
    required String indexRequestDigest,
    required String indexObservationDigest,
    required int selectedCount,
    required bool linked,
    required DateTime startedAt,
  }) {
    if (nextSequence >= maxSequence ||
        attempts
                .where((e) => e.state == ImportedWorkfileReadState.reserved)
                .length >=
            32 ||
        attempts.any((e) => e.comparisonId == comparisonId)) {
      throw StateError(
        'Working-file comparison history cannot reserve another attempt.',
      );
    }
    final entry = ImportedWorkfileReadAttempt._(
      sequence: nextSequence,
      comparisonId: comparisonId,
      requestDigest: requestDigest,
      inputDigest: inputDigest,
      indexRequestDigest: indexRequestDigest,
      indexObservationDigest: indexObservationDigest,
      selectedCount: selectedCount,
      linked: linked,
      startedAt: startedAt.toUtc(),
      finishedAt: null,
      state: ImportedWorkfileReadState.reserved,
      summary: null,
    );
    return ImportedWorkfileReadJournal.decode(
      ImportedWorkfileReadJournal._(workspaceId, nextSequence + 1, [
        ...attempts,
        entry,
      ], lastReturnedSequence).encode(),
    );
  }

  ImportedWorkfileReadJournal finish(
    int sequence, {
    required ImportedWorkfileReadState state,
    required DateTime finishedAt,
    ImportedWorkfileReadSummary? summary,
  }) {
    final original = attempts.where((e) => e.sequence == sequence).single;
    if (original.state != ImportedWorkfileReadState.reserved ||
        state == ImportedWorkfileReadState.reserved ||
        (state == ImportedWorkfileReadState.returned) != (summary != null)) {
      throw StateError('Attempt cannot settle.');
    }
    final replacement = ImportedWorkfileReadAttempt._(
      sequence: sequence,
      comparisonId: original.comparisonId,
      requestDigest: original.requestDigest,
      inputDigest: original.inputDigest,
      indexRequestDigest: original.indexRequestDigest,
      indexObservationDigest: original.indexObservationDigest,
      selectedCount: original.selectedCount,
      linked: original.linked,
      startedAt: original.startedAt,
      finishedAt: finishedAt.toUtc(),
      state: state,
      summary: summary,
    );
    final all = attempts
        .map((e) => e.sequence == sequence ? replacement : e)
        .toList();
    final returns = all.where(
      (e) => e.state == ImportedWorkfileReadState.returned,
    );
    final pin = returns.isEmpty ? null : returns.last.sequence;
    final keep = all
        .where((e) => e.state != ImportedWorkfileReadState.reserved)
        .toList()
        .reversed
        .take(32)
        .map((e) => e.sequence)
        .toSet();
    if (pin != null) keep.add(pin);
    final retained = all
        .where(
          (e) =>
              e.state == ImportedWorkfileReadState.reserved ||
              keep.contains(e.sequence),
        )
        .toList();
    return ImportedWorkfileReadJournal.decode(
      ImportedWorkfileReadJournal._(
        workspaceId,
        nextSequence,
        retained,
        pin,
      ).encode(),
    );
  }
}

Map<String, dynamic> _object(Object? value, List<String> keys) {
  if (value is! Map<String, dynamic> ||
      value.length != keys.length ||
      !value.keys.toSet().containsAll(keys)) {
    throw const FormatException();
  }
  return value;
}

bool _digest(Object? value) =>
    value is String && RegExp(r'^[a-f0-9]{64}$').hasMatch(value);
bool _integer(Object? value) =>
    value is int &&
    value > 0 &&
    value <= ImportedWorkfileReadJournal.maxSequence;
DateTime _time(Object? value) {
  if (value is! String) throw const FormatException();
  final time = DateTime.parse(value);
  if (!time.isUtc || time.toIso8601String() != value) {
    throw const FormatException();
  }
  return time;
}

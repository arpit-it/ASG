// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:convert';

import 'package:crypto/crypto.dart';

import 'imported_index_observation.dart';
import 'structured_proposal_json.dart';

enum ImportedIndexReadState {
  reserved,
  returned,
  failedLocally,
  stoppedLocally,
}

/// Writer-recorded metadata only. It cannot reconstruct or authenticate a result.
final class ImportedIndexReadSummary {
  ImportedIndexReadSummary._(
    this.observationDigest,
    this.status,
    this.indexHash,
    this.indexBytes,
    this.entryCount,
  );
  factory ImportedIndexReadSummary.fromObservation(
    ImportedIndexObservation value,
  ) => ImportedIndexReadSummary._(
    sha256.convert(utf8.encode(value.recordJson)).toString(),
    value.status,
    value.indexHash,
    value.indexByteLength,
    value.entries.length,
  );
  final String observationDigest;
  final ImportedIndexStatus status;
  final String? indexHash;
  final int? indexBytes;
  final int entryCount;
  Map<String, Object?> toJson() => {
    'observation_sha256': observationDigest,
    'status': status.name,
    'index_sha256': indexHash,
    'index_bytes': indexBytes,
    'entry_count': entryCount,
  };
  static ImportedIndexReadSummary _decode(Object? value) {
    final d = _object(value, const [
      'observation_sha256',
      'status',
      'index_sha256',
      'index_bytes',
      'entry_count',
    ]);
    final status = ImportedIndexStatus.values.byName(d['status'] as String);
    if (!_digest(d['observation_sha256']) ||
        d['entry_count'] is! int ||
        (d['entry_count'] as int) < 0 ||
        (d['entry_count'] as int) > 2048) {
      throw const FormatException();
    }
    if (status == ImportedIndexStatus.observed) {
      if (!_digest(d['index_sha256']) ||
          d['index_bytes'] is! int ||
          (d['index_bytes'] as int) < 32 ||
          (d['index_bytes'] as int) > 256 * 1024) {
        throw const FormatException();
      }
    } else if (d['index_sha256'] != null ||
        d['index_bytes'] != null ||
        d['entry_count'] != 0) {
      throw const FormatException();
    }
    return ImportedIndexReadSummary._(
      d['observation_sha256'] as String,
      status,
      d['index_sha256'] as String?,
      d['index_bytes'] as int?,
      d['entry_count'] as int,
    );
  }
}

final class ImportedIndexReadAttempt {
  ImportedIndexReadAttempt._({
    required this.sequence,
    required this.readId,
    required this.requestDigest,
    required this.inputDigest,
    required this.linked,
    required this.startedAt,
    required this.finishedAt,
    required this.state,
    required this.summary,
  });
  final int sequence;
  final String readId, requestDigest, inputDigest;
  final bool linked;
  final DateTime startedAt;
  final DateTime? finishedAt;
  final ImportedIndexReadState state;
  final ImportedIndexReadSummary? summary;
  Map<String, Object?> toJson() => {
    'sequence': sequence,
    'read_id': readId,
    'request_sha256': requestDigest,
    'inputs_sha256': inputDigest,
    'profile': linked ? 'linked' : 'direct',
    'started_at': startedAt.toIso8601String(),
    'finished_at': finishedAt?.toIso8601String(),
    'state': state.name,
    'summary': summary?.toJson(),
  };
  static ImportedIndexReadAttempt _decode(Object? value) {
    final d = _object(value, const [
      'sequence',
      'read_id',
      'request_sha256',
      'inputs_sha256',
      'profile',
      'started_at',
      'finished_at',
      'state',
      'summary',
    ]);
    if (utf8.encode(jsonEncode(d)).length > 1024 ||
        !_integer(d['sequence']) ||
        d['read_id'] is! String ||
        !RegExp(r'^[a-f0-9]{32}$').hasMatch(d['read_id'] as String) ||
        d['read_id'] == '0' * 32 ||
        !_digest(d['request_sha256']) ||
        !_digest(d['inputs_sha256']) ||
        !const ['direct', 'linked'].contains(d['profile'])) {
      throw const FormatException();
    }
    final state = ImportedIndexReadState.values.byName(d['state'] as String);
    final start = _time(d['started_at']);
    final finish = d['finished_at'] == null ? null : _time(d['finished_at']);
    if ((state == ImportedIndexReadState.reserved) != (finish == null) ||
        (finish != null && finish.isBefore(start)) ||
        (state == ImportedIndexReadState.returned) != (d['summary'] != null)) {
      throw const FormatException();
    }
    return ImportedIndexReadAttempt._(
      sequence: d['sequence'] as int,
      readId: d['read_id'] as String,
      requestDigest: d['request_sha256'] as String,
      inputDigest: d['inputs_sha256'] as String,
      linked: d['profile'] == 'linked',
      startedAt: start,
      finishedAt: finish,
      state: state,
      summary: d['summary'] == null
          ? null
          : ImportedIndexReadSummary._decode(d['summary']),
    );
  }
}

final class ImportedIndexReadJournal {
  ImportedIndexReadJournal._(
    this.workspaceId,
    this.nextSequence,
    List<ImportedIndexReadAttempt> attempts,
    this.lastReturnedSequence,
  ) : attempts = List.unmodifiable(attempts);
  factory ImportedIndexReadJournal.empty(String workspaceId) =>
      ImportedIndexReadJournal.decode(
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
  final List<ImportedIndexReadAttempt> attempts;
  final int? lastReturnedSequence;
  String encode() => jsonEncode({
    'version': 1,
    'workspace_id': workspaceId,
    'next_sequence': nextSequence,
    'last_returned_sequence': lastReturnedSequence,
    'attempts': attempts.map((e) => e.toJson()).toList(),
  });
  factory ImportedIndexReadJournal.decode(String raw) {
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
          .map(ImportedIndexReadAttempt._decode)
          .toList();
      if (entries.length > 65) throw const FormatException();
      var previous = 0, unknown = 0;
      final ids = <String>{};
      int? returned;
      for (final entry in entries) {
        if (entry.sequence <= previous ||
            entry.sequence >= (d['next_sequence'] as int) ||
            !ids.add(entry.readId)) {
          throw const FormatException();
        }
        previous = entry.sequence;
        if (entry.state == ImportedIndexReadState.reserved) unknown++;
        if (entry.state == ImportedIndexReadState.returned) {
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
          .where((e) => e.state != ImportedIndexReadState.reserved)
          .toList();
      final retained = settled.reversed.take(32).map((e) => e.sequence).toSet();
      if (returned != null) retained.add(returned);
      if (settled.any((e) => !retained.contains(e.sequence))) {
        throw const FormatException();
      }
      return ImportedIndexReadJournal._(
        d['workspace_id'] as String,
        d['next_sequence'] as int,
        entries,
        pointer as int?,
      );
    } catch (_) {
      throw const FormatException('Saved index-read history is unreadable.');
    }
  }
  ImportedIndexReadJournal reserve({
    required String readId,
    required String requestDigest,
    required String inputDigest,
    required bool linked,
    required DateTime startedAt,
  }) {
    if (nextSequence >= maxSequence ||
        attempts
                .where((e) => e.state == ImportedIndexReadState.reserved)
                .length >=
            32 ||
        attempts.any((e) => e.readId == readId)) {
      throw StateError('Index-read history cannot reserve another attempt.');
    }
    final entry = ImportedIndexReadAttempt._(
      sequence: nextSequence,
      readId: readId,
      requestDigest: requestDigest,
      inputDigest: inputDigest,
      linked: linked,
      startedAt: startedAt.toUtc(),
      finishedAt: null,
      state: ImportedIndexReadState.reserved,
      summary: null,
    );
    return ImportedIndexReadJournal.decode(
      ImportedIndexReadJournal._(workspaceId, nextSequence + 1, [
        ...attempts,
        entry,
      ], lastReturnedSequence).encode(),
    );
  }

  ImportedIndexReadJournal finish(
    int sequence, {
    required ImportedIndexReadState state,
    required DateTime finishedAt,
    ImportedIndexReadSummary? summary,
  }) {
    final original = attempts.where((e) => e.sequence == sequence).single;
    if (original.state != ImportedIndexReadState.reserved ||
        state == ImportedIndexReadState.reserved ||
        (state == ImportedIndexReadState.returned) != (summary != null)) {
      throw StateError('Attempt cannot settle.');
    }
    final replacement = ImportedIndexReadAttempt._(
      sequence: sequence,
      readId: original.readId,
      requestDigest: original.requestDigest,
      inputDigest: original.inputDigest,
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
      (e) => e.state == ImportedIndexReadState.returned,
    );
    final pin = returns.isEmpty ? null : returns.last.sequence;
    final keep = all
        .where((e) => e.state != ImportedIndexReadState.reserved)
        .toList()
        .reversed
        .take(32)
        .map((e) => e.sequence)
        .toSet();
    if (pin != null) keep.add(pin);
    final retained = all
        .where(
          (e) =>
              e.state == ImportedIndexReadState.reserved ||
              keep.contains(e.sequence),
        )
        .toList();
    return ImportedIndexReadJournal.decode(
      ImportedIndexReadJournal._(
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
    value is int && value > 0 && value <= ImportedIndexReadJournal.maxSequence;
DateTime _time(Object? value) {
  if (value is! String) throw const FormatException();
  final time = DateTime.parse(value);
  if (!time.isUtc || time.toIso8601String() != value) {
    throw const FormatException();
  }
  return time;
}

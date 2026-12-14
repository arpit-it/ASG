// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:convert';

import 'package:crypto/crypto.dart';

import 'imported_head_index_observation.dart';
import 'structured_proposal_json.dart';

enum ImportedHeadIndexReadState {
  reserved,
  returned,
  failedLocally,
  stoppedLocally,
}

/// Writer-recorded aggregate metadata, not repository authentication or replay.
final class ImportedHeadIndexReadSummary {
  ImportedHeadIndexReadSummary._(
    this.observationDigest,
    this.status,
    this.returnedFileCount,
    this.objectCount,
    this.objectBytes,
  );
  factory ImportedHeadIndexReadSummary.fromObservation(
    ImportedHeadIndexObservation value,
  ) => ImportedHeadIndexReadSummary._(
    sha256.convert(utf8.encode(value.recordJson)).toString(),
    value.status,
    value.files.length,
    value.objectCount,
    value.objectBytes,
  );
  final String observationDigest;
  final ImportedHeadIndexStatus status;
  final int returnedFileCount, objectCount, objectBytes;
  Map<String, Object?> toJson() => {
    'observation_sha256': observationDigest,
    'status': status.name,
    'returned_file_count': returnedFileCount,
    'object_count': objectCount,
    'object_bytes': objectBytes,
  };
  static ImportedHeadIndexReadSummary _decode(Object? value) {
    final d = _object(value, const [
      'observation_sha256',
      'status',
      'returned_file_count',
      'object_count',
      'object_bytes',
    ]);
    final status = ImportedHeadIndexStatus.values.byName(d['status'] as String);
    if (!_digest(d['observation_sha256']) ||
        d['returned_file_count'] is! int ||
        d['object_count'] is! int ||
        d['object_bytes'] is! int) {
      throw const FormatException();
    }
    final files = d['returned_file_count'] as int,
        count = d['object_count'] as int,
        bytes = d['object_bytes'] as int;
    if (status == ImportedHeadIndexStatus.observed) {
      if (files < 1 ||
          files > 4 ||
          count < 2 ||
          count > ImportedHeadIndexObservation.objectCountLimit ||
          bytes < 1 ||
          bytes > ImportedHeadIndexObservation.objectByteLimit) {
        throw const FormatException();
      }
    } else if (files != 0 || count != 0 || bytes != 0) {
      throw const FormatException();
    }
    return ImportedHeadIndexReadSummary._(
      d['observation_sha256'] as String,
      status,
      files,
      count,
      bytes,
    );
  }
}

final class ImportedHeadIndexReadAttempt {
  ImportedHeadIndexReadAttempt._({
    required this.sequence,
    required this.readId,
    required this.requestDigest,
    required this.inputDigest,
    required this.workfileRequestDigest,
    required this.workfileObservationDigest,
    required this.selectedCount,
    required this.linked,
    required this.startedAt,
    required this.finishedAt,
    required this.state,
    required this.summary,
  });
  final int sequence;
  final String readId,
      requestDigest,
      inputDigest,
      workfileRequestDigest,
      workfileObservationDigest;
  final int selectedCount;
  final bool linked;
  final DateTime startedAt;
  final DateTime? finishedAt;
  final ImportedHeadIndexReadState state;
  final ImportedHeadIndexReadSummary? summary;
  Map<String, Object?> toJson() => {
    'sequence': sequence,
    'read_id': readId,
    'request_sha256': requestDigest,
    'inputs_sha256': inputDigest,
    'workfile_request_sha256': workfileRequestDigest,
    'workfile_observation_sha256': workfileObservationDigest,
    'selected_count': selectedCount,
    'profile': linked ? 'linked' : 'direct',
    'started_at': startedAt.toIso8601String(),
    'finished_at': finishedAt?.toIso8601String(),
    'state': state.name,
    'summary': summary?.toJson(),
  };
  static ImportedHeadIndexReadAttempt _decode(Object? value) {
    final d = _object(value, const [
      'sequence',
      'read_id',
      'request_sha256',
      'inputs_sha256',
      'workfile_request_sha256',
      'workfile_observation_sha256',
      'selected_count',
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
        !_digest(d['workfile_request_sha256']) ||
        !_digest(d['workfile_observation_sha256']) ||
        d['selected_count'] is! int ||
        d['selected_count'] < 1 ||
        d['selected_count'] > 4 ||
        !const ['direct', 'linked'].contains(d['profile'])) {
      throw const FormatException();
    }
    final state = ImportedHeadIndexReadState.values.byName(
      d['state'] as String,
    );
    final start = _time(d['started_at']);
    final finish = d['finished_at'] == null ? null : _time(d['finished_at']);
    if ((state == ImportedHeadIndexReadState.reserved) != (finish == null) ||
        (finish != null && finish.isBefore(start)) ||
        (state == ImportedHeadIndexReadState.returned) !=
            (d['summary'] != null)) {
      throw const FormatException();
    }
    final summary = d['summary'] == null
        ? null
        : ImportedHeadIndexReadSummary._decode(d['summary']);
    if (summary?.status == ImportedHeadIndexStatus.observed &&
        summary!.returnedFileCount != d['selected_count']) {
      throw const FormatException();
    }
    return ImportedHeadIndexReadAttempt._(
      sequence: d['sequence'] as int,
      readId: d['read_id'] as String,
      requestDigest: d['request_sha256'] as String,
      inputDigest: d['inputs_sha256'] as String,
      workfileRequestDigest: d['workfile_request_sha256'] as String,
      workfileObservationDigest: d['workfile_observation_sha256'] as String,
      selectedCount: d['selected_count'] as int,
      linked: d['profile'] == 'linked',
      startedAt: start,
      finishedAt: finish,
      state: state,
      summary: summary,
    );
  }
}

final class ImportedHeadIndexReadJournal {
  ImportedHeadIndexReadJournal._(
    this.workspaceId,
    this.nextSequence,
    List<ImportedHeadIndexReadAttempt> attempts,
    this.lastReturnedSequence,
  ) : attempts = List.unmodifiable(attempts);
  factory ImportedHeadIndexReadJournal.empty(String workspaceId) =>
      ImportedHeadIndexReadJournal.decode(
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
  final List<ImportedHeadIndexReadAttempt> attempts;
  final int? lastReturnedSequence;
  String encode() => jsonEncode({
    'version': 1,
    'workspace_id': workspaceId,
    'next_sequence': nextSequence,
    'last_returned_sequence': lastReturnedSequence,
    'attempts': attempts.map((e) => e.toJson()).toList(),
  });
  factory ImportedHeadIndexReadJournal.decode(String raw) {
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
          .map(ImportedHeadIndexReadAttempt._decode)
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
        if (entry.state == ImportedHeadIndexReadState.reserved) unknown++;
        if (entry.state == ImportedHeadIndexReadState.returned) {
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
          .where((e) => e.state != ImportedHeadIndexReadState.reserved)
          .toList();
      final retained = settled.reversed.take(32).map((e) => e.sequence).toSet();
      if (returned != null) retained.add(returned);
      if (settled.any((e) => !retained.contains(e.sequence))) {
        throw const FormatException();
      }
      return ImportedHeadIndexReadJournal._(
        d['workspace_id'] as String,
        d['next_sequence'] as int,
        entries,
        pointer as int?,
      );
    } catch (_) {
      throw const FormatException(
        'Saved head-index-read history is unreadable.',
      );
    }
  }
  ImportedHeadIndexReadJournal reserve({
    required String readId,
    required String requestDigest,
    required String inputDigest,
    required String workfileRequestDigest,
    required String workfileObservationDigest,
    required int selectedCount,
    required bool linked,
    required DateTime startedAt,
  }) {
    if (nextSequence >= maxSequence ||
        attempts
                .where((e) => e.state == ImportedHeadIndexReadState.reserved)
                .length >=
            32 ||
        attempts.any((e) => e.readId == readId)) {
      throw StateError(
        'Declared-object read history cannot reserve another attempt.',
      );
    }
    final entry = ImportedHeadIndexReadAttempt._(
      sequence: nextSequence,
      readId: readId,
      requestDigest: requestDigest,
      inputDigest: inputDigest,
      workfileRequestDigest: workfileRequestDigest,
      workfileObservationDigest: workfileObservationDigest,
      selectedCount: selectedCount,
      linked: linked,
      startedAt: startedAt.toUtc(),
      finishedAt: null,
      state: ImportedHeadIndexReadState.reserved,
      summary: null,
    );
    return ImportedHeadIndexReadJournal.decode(
      ImportedHeadIndexReadJournal._(workspaceId, nextSequence + 1, [
        ...attempts,
        entry,
      ], lastReturnedSequence).encode(),
    );
  }

  ImportedHeadIndexReadJournal finish(
    int sequence, {
    required ImportedHeadIndexReadState state,
    required DateTime finishedAt,
    ImportedHeadIndexReadSummary? summary,
  }) {
    final original = attempts.where((e) => e.sequence == sequence).single;
    if (original.state != ImportedHeadIndexReadState.reserved ||
        state == ImportedHeadIndexReadState.reserved ||
        (state == ImportedHeadIndexReadState.returned) != (summary != null)) {
      throw StateError('Attempt cannot settle.');
    }
    final replacement = ImportedHeadIndexReadAttempt._(
      sequence: sequence,
      readId: original.readId,
      requestDigest: original.requestDigest,
      inputDigest: original.inputDigest,
      workfileRequestDigest: original.workfileRequestDigest,
      workfileObservationDigest: original.workfileObservationDigest,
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
      (e) => e.state == ImportedHeadIndexReadState.returned,
    );
    final pin = returns.isEmpty ? null : returns.last.sequence;
    final keep = all
        .where((e) => e.state != ImportedHeadIndexReadState.reserved)
        .toList()
        .reversed
        .take(32)
        .map((e) => e.sequence)
        .toSet();
    if (pin != null) keep.add(pin);
    final retained = all
        .where(
          (e) =>
              e.state == ImportedHeadIndexReadState.reserved ||
              keep.contains(e.sequence),
        )
        .toList();
    return ImportedHeadIndexReadJournal.decode(
      ImportedHeadIndexReadJournal._(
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
    value <= ImportedHeadIndexReadJournal.maxSequence;
DateTime _time(Object? value) {
  if (value is! String) throw const FormatException();
  final time = DateTime.parse(value);
  if (!time.isUtc || time.toIso8601String() != value) {
    throw const FormatException();
  }
  return time;
}

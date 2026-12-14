// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:convert';

import 'package:crypto/crypto.dart';

import 'imported_workspace_inventory_observation.dart';
import 'structured_proposal_json.dart';

enum ImportedWorkspaceInventoryReadState {
  reserved,
  returned,
  failedLocally,
  stoppedLocally,
}

/// Names-only writer metadata. Counts cannot establish Git untracked/deleted state.
final class ImportedWorkspaceInventoryReadSummary {
  ImportedWorkspaceInventoryReadSummary._(
    this.observationDigest,
    this.status,
    this.observedFileCount,
    this.indexedFileCount,
    this.indexPathsNotSeenCount,
  );
  factory ImportedWorkspaceInventoryReadSummary.fromObservation(
    ImportedWorkspaceInventoryObservation value,
  ) => ImportedWorkspaceInventoryReadSummary._(
    sha256.convert(utf8.encode(value.recordJson)).toString(),
    value.status,
    value.files.length,
    value.files.where((f) => f.indexed).length,
    value.indexPathsNotSeen.length,
  );
  final String observationDigest;
  final ImportedWorkspaceInventoryStatus status;
  final int observedFileCount, indexedFileCount, indexPathsNotSeenCount;
  Map<String, Object?> toJson() => {
    'observation_sha256': observationDigest,
    'status': status.name,
    'observed_file_count': observedFileCount,
    'indexed_file_count': indexedFileCount,
    'index_paths_not_seen_count': indexPathsNotSeenCount,
  };
  static ImportedWorkspaceInventoryReadSummary _decode(Object? value) {
    final d = _object(value, const [
      'observation_sha256',
      'status',
      'observed_file_count',
      'indexed_file_count',
      'index_paths_not_seen_count',
    ]);
    final status = ImportedWorkspaceInventoryStatus.values.byName(
      d['status'] as String,
    );
    if (!_digest(d['observation_sha256']) ||
        d['observed_file_count'] is! int ||
        d['indexed_file_count'] is! int ||
        d['index_paths_not_seen_count'] is! int) {
      throw const FormatException();
    }
    final files = d['observed_file_count'] as int,
        indexed = d['indexed_file_count'] as int,
        missing = d['index_paths_not_seen_count'] as int;
    if (status == ImportedWorkspaceInventoryStatus.observed) {
      if (indexed < 0 ||
          files < indexed ||
          files > 128 ||
          missing < 0 ||
          files + missing > 256) {
        throw const FormatException();
      }
    } else if (files != 0 || indexed != 0 || missing != 0) {
      throw const FormatException();
    }
    return ImportedWorkspaceInventoryReadSummary._(
      d['observation_sha256'] as String,
      status,
      files,
      indexed,
      missing,
    );
  }
}

final class ImportedWorkspaceInventoryReadAttempt {
  ImportedWorkspaceInventoryReadAttempt._({
    required this.sequence,
    required this.inventoryId,
    required this.requestDigest,
    required this.inputDigest,
    required this.indexRequestDigest,
    required this.indexObservationDigest,
    required this.selectedScopeCount,
    required this.linked,
    required this.startedAt,
    required this.finishedAt,
    required this.state,
    required this.summary,
  });
  final int sequence;
  final String inventoryId,
      requestDigest,
      inputDigest,
      indexRequestDigest,
      indexObservationDigest;
  final int selectedScopeCount;
  final bool linked;
  final DateTime startedAt;
  final DateTime? finishedAt;
  final ImportedWorkspaceInventoryReadState state;
  final ImportedWorkspaceInventoryReadSummary? summary;
  Map<String, Object?> toJson() => {
    'sequence': sequence,
    'inventory_id': inventoryId,
    'request_sha256': requestDigest,
    'inputs_sha256': inputDigest,
    'index_request_sha256': indexRequestDigest,
    'index_observation_sha256': indexObservationDigest,
    'selected_scope_count': selectedScopeCount,
    'profile': linked ? 'linked' : 'direct',
    'started_at': startedAt.toIso8601String(),
    'finished_at': finishedAt?.toIso8601String(),
    'state': state.name,
    'summary': summary?.toJson(),
  };
  static ImportedWorkspaceInventoryReadAttempt _decode(Object? value) {
    final d = _object(value, const [
      'sequence',
      'inventory_id',
      'request_sha256',
      'inputs_sha256',
      'index_request_sha256',
      'index_observation_sha256',
      'selected_scope_count',
      'profile',
      'started_at',
      'finished_at',
      'state',
      'summary',
    ]);
    if (utf8.encode(jsonEncode(d)).length > 1024 ||
        !_integer(d['sequence']) ||
        d['inventory_id'] is! String ||
        !RegExp(r'^[a-f0-9]{32}$').hasMatch(d['inventory_id'] as String) ||
        d['inventory_id'] == '0' * 32 ||
        !_digest(d['request_sha256']) ||
        !_digest(d['inputs_sha256']) ||
        !_digest(d['index_request_sha256']) ||
        !_digest(d['index_observation_sha256']) ||
        d['selected_scope_count'] is! int ||
        d['selected_scope_count'] < 1 ||
        d['selected_scope_count'] > 4 ||
        !const ['direct', 'linked'].contains(d['profile'])) {
      throw const FormatException();
    }
    final state = ImportedWorkspaceInventoryReadState.values.byName(
      d['state'] as String,
    );
    final start = _time(d['started_at']);
    final finish = d['finished_at'] == null ? null : _time(d['finished_at']);
    if ((state == ImportedWorkspaceInventoryReadState.reserved) !=
            (finish == null) ||
        (finish != null && finish.isBefore(start)) ||
        (state == ImportedWorkspaceInventoryReadState.returned) !=
            (d['summary'] != null)) {
      throw const FormatException();
    }
    final summary = d['summary'] == null
        ? null
        : ImportedWorkspaceInventoryReadSummary._decode(d['summary']);
    return ImportedWorkspaceInventoryReadAttempt._(
      sequence: d['sequence'] as int,
      inventoryId: d['inventory_id'] as String,
      requestDigest: d['request_sha256'] as String,
      inputDigest: d['inputs_sha256'] as String,
      indexRequestDigest: d['index_request_sha256'] as String,
      indexObservationDigest: d['index_observation_sha256'] as String,
      selectedScopeCount: d['selected_scope_count'] as int,
      linked: d['profile'] == 'linked',
      startedAt: start,
      finishedAt: finish,
      state: state,
      summary: summary,
    );
  }
}

final class ImportedWorkspaceInventoryReadJournal {
  ImportedWorkspaceInventoryReadJournal._(
    this.workspaceId,
    this.nextSequence,
    List<ImportedWorkspaceInventoryReadAttempt> attempts,
    this.lastReturnedSequence,
  ) : attempts = List.unmodifiable(attempts);
  factory ImportedWorkspaceInventoryReadJournal.empty(String workspaceId) =>
      ImportedWorkspaceInventoryReadJournal.decode(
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
  final List<ImportedWorkspaceInventoryReadAttempt> attempts;
  final int? lastReturnedSequence;
  String encode() => jsonEncode({
    'version': 1,
    'workspace_id': workspaceId,
    'next_sequence': nextSequence,
    'last_returned_sequence': lastReturnedSequence,
    'attempts': attempts.map((e) => e.toJson()).toList(),
  });
  factory ImportedWorkspaceInventoryReadJournal.decode(String raw) {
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
          .map(ImportedWorkspaceInventoryReadAttempt._decode)
          .toList();
      if (entries.length > 65) throw const FormatException();
      var previous = 0, unknown = 0;
      final ids = <String>{};
      int? returned;
      for (final entry in entries) {
        if (entry.sequence <= previous ||
            entry.sequence >= (d['next_sequence'] as int) ||
            !ids.add(entry.inventoryId)) {
          throw const FormatException();
        }
        previous = entry.sequence;
        if (entry.state == ImportedWorkspaceInventoryReadState.reserved) {
          unknown++;
        }
        if (entry.state == ImportedWorkspaceInventoryReadState.returned) {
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
          .where((e) => e.state != ImportedWorkspaceInventoryReadState.reserved)
          .toList();
      final retained = settled.reversed.take(32).map((e) => e.sequence).toSet();
      if (returned != null) retained.add(returned);
      if (settled.any((e) => !retained.contains(e.sequence))) {
        throw const FormatException();
      }
      return ImportedWorkspaceInventoryReadJournal._(
        d['workspace_id'] as String,
        d['next_sequence'] as int,
        entries,
        pointer as int?,
      );
    } catch (_) {
      throw const FormatException(
        'Saved workspace-inventory-read history is unreadable.',
      );
    }
  }
  ImportedWorkspaceInventoryReadJournal reserve({
    required String inventoryId,
    required String requestDigest,
    required String inputDigest,
    required String indexRequestDigest,
    required String indexObservationDigest,
    required int selectedScopeCount,
    required bool linked,
    required DateTime startedAt,
  }) {
    if (nextSequence >= maxSequence ||
        attempts
                .where(
                  (e) =>
                      e.state == ImportedWorkspaceInventoryReadState.reserved,
                )
                .length >=
            32 ||
        attempts.any((e) => e.inventoryId == inventoryId)) {
      throw StateError(
        'Workspace inventory history cannot reserve another attempt.',
      );
    }
    final entry = ImportedWorkspaceInventoryReadAttempt._(
      sequence: nextSequence,
      inventoryId: inventoryId,
      requestDigest: requestDigest,
      inputDigest: inputDigest,
      indexRequestDigest: indexRequestDigest,
      indexObservationDigest: indexObservationDigest,
      selectedScopeCount: selectedScopeCount,
      linked: linked,
      startedAt: startedAt.toUtc(),
      finishedAt: null,
      state: ImportedWorkspaceInventoryReadState.reserved,
      summary: null,
    );
    return ImportedWorkspaceInventoryReadJournal.decode(
      ImportedWorkspaceInventoryReadJournal._(workspaceId, nextSequence + 1, [
        ...attempts,
        entry,
      ], lastReturnedSequence).encode(),
    );
  }

  ImportedWorkspaceInventoryReadJournal finish(
    int sequence, {
    required ImportedWorkspaceInventoryReadState state,
    required DateTime finishedAt,
    ImportedWorkspaceInventoryReadSummary? summary,
  }) {
    final original = attempts.where((e) => e.sequence == sequence).single;
    if (original.state != ImportedWorkspaceInventoryReadState.reserved ||
        state == ImportedWorkspaceInventoryReadState.reserved ||
        (state == ImportedWorkspaceInventoryReadState.returned) !=
            (summary != null)) {
      throw StateError('Attempt cannot settle.');
    }
    final replacement = ImportedWorkspaceInventoryReadAttempt._(
      sequence: sequence,
      inventoryId: original.inventoryId,
      requestDigest: original.requestDigest,
      inputDigest: original.inputDigest,
      indexRequestDigest: original.indexRequestDigest,
      indexObservationDigest: original.indexObservationDigest,
      selectedScopeCount: original.selectedScopeCount,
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
      (e) => e.state == ImportedWorkspaceInventoryReadState.returned,
    );
    final pin = returns.isEmpty ? null : returns.last.sequence;
    final keep = all
        .where((e) => e.state != ImportedWorkspaceInventoryReadState.reserved)
        .toList()
        .reversed
        .take(32)
        .map((e) => e.sequence)
        .toSet();
    if (pin != null) keep.add(pin);
    final retained = all
        .where(
          (e) =>
              e.state == ImportedWorkspaceInventoryReadState.reserved ||
              keep.contains(e.sequence),
        )
        .toList();
    return ImportedWorkspaceInventoryReadJournal.decode(
      ImportedWorkspaceInventoryReadJournal._(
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
    value <= ImportedWorkspaceInventoryReadJournal.maxSequence;
DateTime _time(Object? value) {
  if (value is! String) throw const FormatException();
  final time = DateTime.parse(value);
  if (!time.isUtc || time.toIso8601String() != value) {
    throw const FormatException();
  }
  return time;
}

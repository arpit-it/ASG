// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:convert';

import 'package:crypto/crypto.dart';

import '../models/imported_index_observation.dart';
import '../models/imported_index_read_journal.dart';
import 'imported_index_store.dart';
import 'inspected_folder_store.dart';
import 'record_storage.dart';

/// Ephemeral capability belonging to this store and one original live request.
/// Neither this capability nor its frozen input bytes are serialized.
final class ImportedIndexReadReservation {
  ImportedIndexReadReservation._(
    this._owner,
    this._selection,
    this._journal,
    this._raw,
    this.sequence,
    this._authorize,
    this._settlementAuthorize,
    this._lease,
  );
  final ImportedIndexReadJournalStore _owner;
  final ImportedIndexSelection _selection;
  final ImportedIndexReadJournal _journal;
  final String _raw;
  final int sequence;
  final void Function() _authorize, _settlementAuthorize;
  final Object _lease;
  bool _attempted = false;
  bool get finishAttempted => _attempted;
}

class ImportedIndexReadJournalStore {
  ImportedIndexReadJournalStore(
    this.records,
    this.root, {
    DateTime Function()? clock,
  }) : _clock = clock ?? DateTime.now;
  final RecordStorage records;
  final String root;
  final DateTime Function() _clock;
  static const prefix = 'studio.importedIndexReads.v1.';
  static String key(String root) =>
      '$prefix${InspectedFolderStore.workspaceId(root)}';
  ConditionalRecordStorage get _atomic {
    final value = records;
    if (value is! ConditionalRecordStorage) {
      throw StateError('Conditional storage required.');
    }
    return value;
  }

  /// Reads only this session snapshot, never a physical refresh or durable ack.
  ImportedIndexReadJournal load() {
    final raw = records.getString(key(root));
    return _decode(raw);
  }

  ImportedIndexReadJournal _decode(String? raw) {
    final value = raw == null
        ? ImportedIndexReadJournal.empty(InspectedFolderStore.workspaceId(root))
        : ImportedIndexReadJournal.decode(raw);
    if (value.workspaceId != InspectedFolderStore.workspaceId(root)) {
      throw const FormatException('Index history identity changed.');
    }
    return value;
  }

  static String inputDigest(Map<String, String?> inputs) {
    if (inputs.length != 2 ||
        !inputs.containsKey(ImportedIndexStore.runtimeKey) ||
        !inputs.containsKey(InspectedFolderStore.key)) {
      throw StateError('Unexpected index inputs.');
    }
    return sha256
        .convert(
          utf8.encode(
            jsonEncode({
              'scope': 'imported-index-read-inputs-v1',
              'runtime': inputs[ImportedIndexStore.runtimeKey],
              'folders': inputs[InspectedFolderStore.key],
            }),
          ),
        )
        .toString();
  }

  Future<ImportedIndexReadReservation> reserve(
    ImportedIndexSelection selected, {
    required void Function() authorize,
    required void Function() settlementAuthorize,
    required Object lease,
  }) async {
    void originalAuthorize() {
      ImportedIndexStore(records).requireLease(lease);
      authorize();
    }

    originalAuthorize();
    final request = ImportedIndexReadRequest.restore(
      selected.request.requestJson,
    );
    if (request.root != root || !request.matches(selected.request)) {
      throw StateError('Read identity changed.');
    }
    final recordKey = key(root);
    final prior = records.getString(recordKey);
    final journal = _decode(prior);
    final next = journal.reserve(
      readId: request.readId,
      requestDigest: request.digest,
      inputDigest: inputDigest(selected.inputs),
      linked: !request.directDirectory,
      startedAt: _clock(),
    );
    final raw = next.encode();
    await _atomic.commitRecords(
      expected: {...selected.inputs, recordKey: prior},
      updates: {recordKey: raw},
      authorize: originalAuthorize,
    );
    // Successful completion plus exact readback is required. Snapshot equality
    // alone after a thrown commit is never treated as acknowledgment.
    originalAuthorize();
    if (records.getString(recordKey) != raw) {
      throw StateError('Reservation acknowledgment changed.');
    }
    return ImportedIndexReadReservation._(
      this,
      selected,
      next,
      raw,
      journal.nextSequence,
      authorize,
      settlementAuthorize,
      lease,
    );
  }

  Future<ImportedIndexReadJournal> finish(
    ImportedIndexReadReservation reservation, {
    ImportedIndexObservation? observation,
    ImportedIndexReadState? localState,
  }) async {
    if (!identical(reservation._owner, this) || reservation._attempted) {
      throw StateError('Reservation already closed.');
    }
    // Consume before validation or any await; no fallback or acknowledgment retry.
    reservation._attempted = true;
    void authorize() {
      ImportedIndexStore(records).requireLease(reservation._lease);
      if (observation == null) {
        reservation._settlementAuthorize();
      } else {
        reservation._authorize();
      }
    }

    authorize();
    ImportedIndexReadSummary? summary;
    ImportedIndexReadState state;
    if (observation != null && localState == null) {
      final typed = ImportedIndexObservation.fromJson(
        observation.recordJson,
        request: reservation._selection.request,
      );
      summary = ImportedIndexReadSummary.fromObservation(typed);
      state = ImportedIndexReadState.returned;
    } else if (observation == null &&
        const [
          ImportedIndexReadState.failedLocally,
          ImportedIndexReadState.stoppedLocally,
        ].contains(localState)) {
      state = localState!;
    } else {
      throw StateError('Invalid read outcome.');
    }
    final next = reservation._journal.finish(
      reservation.sequence,
      state: state,
      finishedAt: _clock(),
      summary: summary,
    );
    final raw = next.encode(), recordKey = key(root);
    await _atomic.commitRecords(
      expected: {
        if (observation != null) ...reservation._selection.inputs,
        recordKey: reservation._raw,
      },
      updates: {recordKey: raw},
      authorize: authorize,
    );
    authorize();
    if (records.getString(recordKey) != raw) {
      throw StateError('Outcome acknowledgment changed.');
    }
    return next;
  }
}

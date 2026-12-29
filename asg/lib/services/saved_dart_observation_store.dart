// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:convert';

import 'package:crypto/crypto.dart';

import '../models/imported_commit_edit_comparison.dart';
import '../models/saved_dart_observation.dart';
import 'imported_dart_diagnostics_store.dart';
import 'inspected_folder_store.dart';
import 'record_storage.dart';

/// Frozen explicit-save review, including the prior slot and current inputs.
final class SavedDartObservationSelection {
  SavedDartObservationSelection._(
    this._owner,
    this.record,
    this.previous,
    Map<String, String?> expected,
  ) : _expected = Map.unmodifiable(expected);
  final Object _owner;
  final SavedDartObservation record;
  final SavedDartObservation? previous;
  final Map<String, String?> _expected;
}

class SavedDartObservationStore {
  SavedDartObservationStore(this.records);
  final RecordStorage records;
  final Object _owner = Object();
  static const prefix = 'studio.savedDartObservation.v1.';
  static String key(String root) =>
      '$prefix${InspectedFolderStore.workspaceId(root)}';

  Future<SavedDartObservation?> reload(String root) async {
    final storage = records;
    if (storage is DiagnosticHistoryStorage) {
      await storage.refreshDiagnosticHistory(key(root));
    }
    return load(root);
  }

  SavedDartObservation? load(String root) {
    final raw = records.getString(key(root));
    if (raw == null) return null;
    final record = SavedDartObservation.decode(raw);
    if (record.root != root) {
      throw const FormatException('Saved observation workspace changed.');
    }
    return record;
  }

  SavedDartObservationSelection select(
    SavedDartObservation record, {
    required ImportedCommitEditComparisonObservation comparisonObservation,
    required SavedDartObservation? expectedPrevious,
  }) {
    final selected = ImportedDartDiagnosticsStore(records)
        .select(record.request.comparison, comparisonObservation);
    if (sha256
            .convert(utf8.encode(comparisonObservation.recordJson))
            .toString() !=
        record.request.comparisonReceiptDigest) {
      throw StateError('Comparison evidence changed.');
    }
    final target = key(record.root), raw = records.getString(key(record.root));
    final previous = load(record.root);
    if (previous?.recordJson != raw ||
        expectedPrevious?.recordJson != raw ||
        (expectedPrevious != null && expectedPrevious.root != record.root)) {
      throw StateError(
        'Saved observation changed. Reload historical evidence.',
      );
    }
    final expected = {...selected.inputs, target: raw};
    _require(expected);
    return SavedDartObservationSelection._(_owner, record, previous, expected);
  }

  void _require(Map<String, String?> expected, {String? except}) {
    if (expected.entries.any(
      (e) => e.key != except && records.getString(e.key) != e.value,
    )) {
      throw StateError('Saved observation inputs changed.');
    }
  }

  Future<SavedDartObservation> save(
    SavedDartObservationSelection selection, {
    required bool consent,
    required bool Function() authorized,
  }) async {
    final storage = records;
    if (storage is! ConditionalRecordStorage ||
        !identical(selection._owner, _owner) ||
        !consent ||
        !authorized()) {
      throw StateError(
        'Explicit current save consent and transactional storage are required.',
      );
    }
    final record = selection.record, target = key(selection.record.root);
    _require(selection._expected, except: target);
    // An exact retry observes the retained fact without another write.
    if (records.getString(target) == record.recordJson) {
      // Cached equality is not proof of the retained native fact.
      await storage.commitRecords(
        expected: {...selection._expected, target: record.recordJson},
        updates: const {},
        authorize: () {
          if (!authorized()) {
            throw StateError('Save confirmation was withdrawn.');
          }
        },
      );
      if (records.getString(target) != record.recordJson) {
        throw StateError('Saved observation changed during confirmation.');
      }
      return load(record.root)!;
    }
    _require(selection._expected);
    await storage.commitRecords(
      expected: selection._expected,
      updates: {target: record.recordJson},
      authorize: () {
        if (!authorized()) throw StateError('Save confirmation was withdrawn.');
      },
    );
    if (records.getString(target) != record.recordJson) {
      throw StateError(
        'Saved observation could not be confirmed. Reload historical evidence.',
      );
    }
    return load(record.root)!;
  }
}

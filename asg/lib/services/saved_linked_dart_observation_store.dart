// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import '../models/saved_linked_dart_observation.dart';
import 'imported_linked_dart_diagnostics_store.dart';
import 'inspected_folder_store.dart';
import 'record_storage.dart';

/// Frozen explicit-save review, including the prior slot and current inputs.
final class SavedLinkedDartObservationSelection {
  SavedLinkedDartObservationSelection._(
    this._owner,
    this.record,
    this.previous,
    Map<String, String?> expected,
  ) : _expected = Map.unmodifiable(expected);
  final Object _owner;
  final SavedLinkedDartObservation record;
  final SavedLinkedDartObservation? previous;
  final Map<String, String?> _expected;
}

class SavedLinkedDartObservationStore {
  SavedLinkedDartObservationStore(
    this.records, {
    ImportedLinkedDartDiagnosticsStore? diagnostics,
  }) : diagnostics = diagnostics ?? ImportedLinkedDartDiagnosticsStore(records);
  final ImportedLinkedDartDiagnosticsStore diagnostics;
  final RecordStorage records;
  final Object _owner = Object();
  static const prefix = 'studio.savedLinkedDartObservation.v1.';
  static String key(String root) =>
      '$prefix${InspectedFolderStore.workspaceId(root)}';

  Future<SavedLinkedDartObservation?> reload(String root) async {
    final storage = records;
    if (storage is DiagnosticHistoryStorage) {
      await storage.refreshDiagnosticHistory(key(root));
    }
    return load(root);
  }

  SavedLinkedDartObservation? load(String root) {
    final raw = records.getString(key(root));
    if (raw == null) return null;
    final record = SavedLinkedDartObservation.decode(raw);
    if (record.root != root) {
      throw const FormatException('Saved observation workspace changed.');
    }
    return record;
  }

  Future<SavedLinkedDartObservationSelection> select(
    SavedLinkedDartObservation record, {
    required SavedLinkedDartObservation? expectedPrevious,
    required void Function() alive,
  }) async {
    if (!identical(diagnostics.records, records)) {
      throw StateError('History and diagnostics storage must match.');
    }
    final lease = diagnostics.acquire();
    try {
      alive();
      final selected = await diagnostics.select(
        record.request.comparison,
        record.request.sdkReviewRequest.comparisonObservation,
        lease: lease,
        alive: alive,
      );
      await diagnostics.verify(selected, alive, lease: lease);
      alive();
      final target = key(record.root),
          raw = records.getString(key(record.root));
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
      return SavedLinkedDartObservationSelection._(
        _owner,
        record,
        previous,
        expected,
      );
    } finally {
      diagnostics.release(lease);
    }
  }

  void _require(Map<String, String?> expected, {String? except}) {
    if (expected.entries.any(
      (e) => e.key != except && records.getString(e.key) != e.value,
    )) {
      throw StateError('Saved observation inputs changed.');
    }
  }

  Future<SavedLinkedDartObservation> save(
    SavedLinkedDartObservationSelection selection, {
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

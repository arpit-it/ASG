// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'package:asg/services/record_storage.dart';
import 'package:asg/services/saved_dart_observation_store.dart';
import 'package:asg/services/imported_commit_edit_comparison_store.dart';
import 'package:flutter_test/flutter_test.dart';

import 'saved_dart_observation_test.dart' show savedObservationFixture;

class SaveBoundaryRecords implements ConditionalRecordStorage {
  SaveBoundaryRecords(this.inner);
  final ConditionalRecordStorage inner;
  Future<void> Function()? beforeCommit;
  void Function()? afterCommit;
  bool dropCommit = false, failAfterCommit = false;
  @override
  String? getString(String key) => inner.getString(key);
  @override
  Future<bool> setString(String key, String value) =>
      inner.setString(key, value);
  @override
  Future<void> commitRecords({
    required Map<String, String?> expected,
    required Map<String, String> updates,
    required void Function() authorize,
  }) async {
    await beforeCommit?.call();
    if (dropCommit) {
      authorize();
      return;
    }
    await inner.commitRecords(
      expected: expected,
      updates: updates,
      authorize: authorize,
    );
    afterCommit?.call();
    if (failAfterCommit && updates.isNotEmpty) {
      throw StateError('private delivery fault');
    }
  }
}

void main() {
  test(
    'exact retry rechecks authorization at its read-only transaction boundary',
    () async {
      final f = await savedObservationFixture(),
          records = SaveBoundaryRecords(f.records),
          store = SavedDartObservationStore(records);
      final selected = store.select(
        f.record,
        comparisonObservation: f.comparison,
        expectedPrevious: null,
      );
      await store.save(selected, consent: true, authorized: () => true);
      final before = Map.of(f.records.values);
      var allowed = true;
      records.beforeCommit = () async {
        allowed = false;
      };
      await expectLater(
        store.save(selected, consent: true, authorized: () => allowed),
        throwsStateError,
      );
      expect(f.records.values, before);
    },
  );

  test('denied consent writes nothing; accepted save changes only history slot and retry is read-only', () async {
    final f = await savedObservationFixture(),
        store = SavedDartObservationStore(f.records);
    f.records.updatesSeen.clear();
    final before = Map.of(f.records.values);
    final selected = store.select(
      f.record,
      comparisonObservation: f.comparison,
      expectedPrevious: null,
    );
    await expectLater(
      store.save(selected, consent: false, authorized: () => true),
      throwsStateError,
    );
    expect(f.records.values, before);
    expect(f.records.updatesSeen, isEmpty);
    final saved = await store.save(
      selected,
      consent: true,
      authorized: () => true,
    );
    final expected = {
      ...before,
      SavedDartObservationStore.key('/project'): f.record.recordJson,
    };
    expect(saved.recordJson, f.record.recordJson);
    expect(f.records.values, expected);
    expect(f.records.updatesSeen, hasLength(1));
    await store.save(selected, consent: true, authorized: () => true);
    expect(f.records.values, expected);
    expect(f.records.updatesSeen.where((m) => m.isNotEmpty), hasLength(1));
    expect(f.records.updatesSeen.last, isEmpty);
    f.records.values[ImportedCommitEditComparisonStore.runtimeKey] = 'changed';
    expect(store.load('/project')!.recordJson, f.record.recordJson);
    expect(
      () => store.select(
        f.record,
        comparisonObservation: f.comparison,
        expectedPrevious: saved,
      ),
      throwsA(anything),
    );
  });
  test('selection belongs to its store and replacement protects exact previous record', () async {
    final f = await savedObservationFixture(),
        other = await savedObservationFixture(run: 'c');
    final store = SavedDartObservationStore(f.records);
    final first = store.select(
      f.record,
      comparisonObservation: f.comparison,
      expectedPrevious: null,
    );
    await expectLater(
      SavedDartObservationStore(f.records)
          .save(first, consent: true, authorized: () => true),
      throwsStateError,
    );
    await store.save(first, consent: true, authorized: () => true);
    expect(
      () => store.select(
        other.record,
        comparisonObservation: f.comparison,
        expectedPrevious: null,
      ),
      throwsStateError,
    );
    final replacement = store.select(
      other.record,
      comparisonObservation: f.comparison,
      expectedPrevious: f.record,
    );
    await store.save(replacement, consent: true, authorized: () => true);
    expect(store.load('/project')!.recordJson, other.record.recordJson);
  });
  test('corrupt or foreign workspace slot is never overwritten', () async {
    final f = await savedObservationFixture(),
        store = SavedDartObservationStore(f.records);
    final key = SavedDartObservationStore.key('/project');
    f.records.values[key] = 'private-corrupt-history';
    final before = Map.of(f.records.values);
    expect(() => store.load('/project'), throwsFormatException);
    expect(
      () => store.select(
        f.record,
        comparisonObservation: f.comparison,
        expectedPrevious: null,
      ),
      throwsFormatException,
    );
    expect(f.records.values, before);
    f.records.values[SavedDartObservationStore.key('/foreign')] =
        f.record.recordJson;
    expect(() => store.load('/foreign'), throwsFormatException);
  });
  test(
    'changed read-set or competing slot refuses without extra writes',
    () async {
      for (final key in [
        ImportedCommitEditComparisonStore.runtimeKey,
        SavedDartObservationStore.key('/project'),
      ]) {
        final f = await savedObservationFixture(),
            other = await savedObservationFixture(run: 'c');
        final records = SaveBoundaryRecords(f.records),
            store = SavedDartObservationStore(records);
        final selected = store.select(
          f.record,
          comparisonObservation: f.comparison,
          expectedPrevious: null,
        );
        records.beforeCommit = () async {
          f.records.values[key] =
              key == SavedDartObservationStore.key('/project')
              ? other.record.recordJson
              : 'changed';
        };
        await expectLater(
          store.save(selected, consent: true, authorized: () => true),
          throwsStateError,
        );
        expect(
          f.records.values[key],
          key == SavedDartObservationStore.key('/project')
              ? other.record.recordJson
              : 'changed',
        );
        if (key != SavedDartObservationStore.key('/project')) {
          expect(store.load('/project'), isNull);
        }
      }
    },
  );
  test(
    'withdrawal at commit and unconfirmed write do not report success',
    () async {
      final f = await savedObservationFixture();
      final records = SaveBoundaryRecords(f.records),
          store = SavedDartObservationStore(records);
      final selected = store.select(
        f.record,
        comparisonObservation: f.comparison,
        expectedPrevious: null,
      );
      final before = Map.of(f.records.values);
      var alive = true;
      records.beforeCommit = () async {
        alive = false;
      };
      await expectLater(
        store.save(selected, consent: true, authorized: () => alive),
        throwsStateError,
      );
      expect(f.records.values, before);
      records.beforeCommit = null;
      records.dropCommit = true;
      await expectLater(
        store.save(selected, consent: true, authorized: () => true),
        throwsStateError,
      );
      expect(f.records.values, before);
    },
  );
  test(
    'lost acknowledgement can retry exact bytes without duplicate write',
    () async {
      final f = await savedObservationFixture();
      final records = SaveBoundaryRecords(f.records)..failAfterCommit = true;
      final store = SavedDartObservationStore(records);
      final selected = store.select(
        f.record,
        comparisonObservation: f.comparison,
        expectedPrevious: null,
      );
      f.records.updatesSeen.clear();
      await expectLater(
        store.save(selected, consent: true, authorized: () => true),
        throwsStateError,
      );
      expect(f.records.updatesSeen, hasLength(1));
      final saved = await store.save(
        selected,
        consent: true,
        authorized: () => true,
      );
      expect(saved.recordJson, f.record.recordJson);
      expect(f.records.updatesSeen.where((m) => m.isNotEmpty), hasLength(1));
      expect(f.records.updatesSeen.last, isEmpty);
    },
  );
}

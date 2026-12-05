// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:asg/models/imported_linked_dart_diagnostics.dart';
import 'package:asg/models/saved_linked_dart_observation.dart';
import 'package:asg/services/saved_linked_dart_observation_store.dart';
import 'package:asg/services/imported_linked_dart_diagnostics_store.dart';
import 'package:asg/services/imported_linked_commit_edit_comparison_store.dart';

import 'imported_linked_commit_edit_comparison_store_test.dart'
    show Records, ready;
import 'imported_linked_dart_diagnostics_test.dart'
    show Fixture, diagnosticsData, row;

class SavingRecords extends Records {
  bool drop = false;
  Future<void> Function()? beforeUpdate, afterUpdate;
  int saves = 0;
  @override
  Future<void> commitRecords({
    required Map<String, String?> expected,
    required Map<String, String> updates,
    required void Function() authorize,
  }) async {
    if (updates.isNotEmpty) await beforeUpdate?.call();
    beforeCommit?.call();
    authorize();
    if (expected.entries.any((e) => values[e.key] != e.value)) {
      throw StateError('Changed');
    }
    writes.add(Map.of(updates));
    if (updates.isNotEmpty) {
      saves++;
      if (!drop) values.addAll(updates);
      await afterUpdate?.call();
    }
  }
}

SavedLinkedDartObservation linkedSavedFixture({String status = 'clean'}) {
  final r = Fixture().diagnostics();
  final data = diagnosticsData(r)..['status'] = status;
  if (status != 'clean') {
    data['diagnostics'] = [
      row(
        code: status == 'incomplete'
            ? 'uri_does_not_exist'
            : 'unused_local_variable',
      ),
    ];
  }
  return SavedLinkedDartObservation.capture(
    ImportedLinkedDartDiagnosticsObservation.fromJson(
      jsonEncode(data),
      request: r,
    ),
  );
}

SavedLinkedDartObservationStore savingStore(SavingRecords r) =>
    SavedLinkedDartObservationStore(
      r,
      diagnostics: ImportedLinkedDartDiagnosticsStore(
        r,
        selectionRunner: (job) async => runLinkedComparisonSelectionJob(job),
      ),
    );
void main() {
  test(
    'linked exact retry rechecks authorization without another write',
    () async {
      final records = SavingRecords()..values.addAll(ready().values),
          store = savingStore(records),
          f = linkedSavedFixture();
      final selected = await store.select(
        f,
        expectedPrevious: null,
        alive: () {},
      );
      await store.save(selected, consent: true, authorized: () => true);
      final before = Map.of(records.values);
      var allowed = true;
      records.beforeCommit = () {
        allowed = false;
      };
      await expectLater(
        store.save(selected, consent: true, authorized: () => allowed),
        throwsStateError,
      );
      expect(records.values, before);
      expect(records.saves, 1);
    },
  );

  test('explicit save only, exact retry no additional write and foreign owner refusal', () async {
    final r = SavingRecords()..values.addAll(ready().values),
        s = savingStore(r),
        f = linkedSavedFixture();
    final before = Map.of(r.values),
        selected = await s.select(f, expectedPrevious: null, alive: () {});
    expect(r.values, before);
    expect(s.diagnostics.readBusy, false);
    await expectLater(
      s.save(selected, consent: false, authorized: () => true),
      throwsStateError,
    );
    expect(r.values, before);
    await expectLater(
      savingStore(r).save(selected, consent: true, authorized: () => true),
      throwsStateError,
    );
    await s.save(selected, consent: true, authorized: () => true);
    expect(r.values, {
      ...before,
      SavedLinkedDartObservationStore.key(f.root): f.recordJson,
    });
    await s.save(selected, consent: true, authorized: () => true);
    expect(r.saves, 1);
    expect(s.load(f.root)!.recordJson, f.recordJson);
  });
  test('changed durable input, competing slot, withdrawn authority and unconfirmed write fail closed', () async {
    for (final mode in ['input', 'slot', 'withdraw', 'drop']) {
      final r = SavingRecords()..values.addAll(ready().values),
          s = savingStore(r),
          f = linkedSavedFixture();
      final selected = await s.select(f, expectedPrevious: null, alive: () {});
      var allowed = true;
      if (mode == 'drop') r.drop = true;
      r.beforeCommit = () {
        if (mode == 'input') r.values[r.values.keys.first] = 'changed';
        if (mode == 'slot') {
          r.values[SavedLinkedDartObservationStore.key(f.root)] = 'competing';
        }
        if (mode == 'withdraw') allowed = false;
      };
      await expectLater(
        s.save(selected, consent: true, authorized: () => allowed),
        throwsStateError,
      );
      if (mode != 'slot') {
        expect(r.values[SavedLinkedDartObservationStore.key(f.root)], isNull);
      }
    }
  });
  test('corrupt previous slot refuses selection and preserves bytes', () async {
    final r = SavingRecords()..values.addAll(ready().values),
        s = savingStore(r),
        f = linkedSavedFixture();
    r.values[SavedLinkedDartObservationStore.key(f.root)] = 'corrupt';
    await expectLater(
      s.select(f, expectedPrevious: null, alive: () {}),
      throwsFormatException,
    );
    expect(r.values[SavedLinkedDartObservationStore.key(f.root)], 'corrupt');
    expect(s.diagnostics.readBusy, false);
  });
}

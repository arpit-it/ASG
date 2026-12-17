// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';
import 'dart:io';

import 'package:sembast/sembast_io.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:asg/services/studio_database.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:asg/services/imported_joint_dart_sdk_review_store.dart';
import 'package:asg/services/imported_joint_commit_edit_comparison_store.dart';

import 'imported_joint_commit_edit_comparison_store_test.dart'
    show ready, Records;
import 'imported_joint_commit_edit_comparison_request_test.dart' show intent;
import 'imported_joint_commit_edit_comparison_controller_test.dart'
    show observed;

class LastReadRecords extends Records {
  String? watched;
  int reads = 0;
  bool live = true;
  @override
  String? getString(String key) {
    final value = super.getString(key);
    if (key == watched && ++reads == 3) live = false;
    return value;
  }

  void alive() {
    if (!live) throw StateError('retired at last getter');
  }
}

void main() {
  test('SDK codec checks all nine inputs after its background reply without releasing ownership', () async {
    for (var index = 0; index < 9; index++) {
      final records = ready(), c = intent();
      final entered = Completer<void>(), gate = Completer<void>();
      final store = ImportedJointDartSdkReviewStore(
        records,
        selectionRunner: (job) async => runJointComparisonSelectionJob(job),
        sdkRequestRunner: (job) async {
          entered.complete();
          await gate.future;
          return runJointSdkRequestJob(job);
        },
      );
      final lease = store.acquire();
      try {
        final selected = await store.select(
          c,
          observed(c),
          lease: lease,
          alive: () {},
        );
        final checked = expectLater(
          store.sdkReviewRequest(
            selected,
            sdkRoot: '/sdk',
            reviewId: 'a' * 32,
            lease: lease,
            alive: () {},
          ),
          throwsStateError,
        );
        await entered.future;
        expect(() => store.acquire(), throwsStateError);
        final key = selected.inputs.keys.elementAt(index);
        records.values[key] = '${records.values[key] ?? ''}changed';
        gate.complete();
        await checked;
        expect(store.readBusy, true);
        expect(records.writes, isEmpty);
      } finally {
        if (!gate.isCompleted) gate.complete();
        store.release(lease);
      }
    }
  });
  test(
    'SDK codec return rejects retirement, lost lease and substituted output',
    () async {
      for (final mode in ['retired', 'lease', 'output']) {
        final records = ready(), c = intent();
        final entered = Completer<void>(), gate = Completer<void>();
        var live = true;
        void alive() {
          if (!live) throw StateError('retired');
        }

        final store = ImportedJointDartSdkReviewStore(
          records,
          selectionRunner: (job) async => runJointComparisonSelectionJob(job),
          sdkRequestRunner: (job) async {
            entered.complete();
            await gate.future;
            return runJointSdkRequestJob(
              mode == 'output'
                  ? JointSdkRequestJob(
                      compared: job.compared,
                      observation: job.observation,
                      sdkRoot: '/other-sdk',
                      reviewId: job.reviewId,
                    )
                  : job,
            );
          },
        );
        final lease = store.acquire();
        Object? replacement;
        try {
          final selected = await store.select(
            c,
            observed(c),
            lease: lease,
            alive: alive,
          );
          final checked = expectLater(
            store.sdkReviewRequest(
              selected,
              sdkRoot: '/sdk',
              reviewId: 'a' * 32,
              lease: lease,
              alive: alive,
            ),
            throwsStateError,
          );
          await entered.future;
          if (mode == 'retired') live = false;
          if (mode == 'lease') {
            store.release(lease);
            replacement = store.acquire();
          }
          gate.complete();
          await checked;
          store.release(lease);
          if (replacement != null) expect(store.readBusy, true);
          expect(records.writes, isEmpty);
        } finally {
          if (!gate.isCompleted) gate.complete();
          store.release(replacement ?? lease);
        }
      }
    },
  );
  test(
    'SDK selection is exact nine raw read-only CAS and foreign store refused',
    () async {
      final records = ready(), c = intent();
      final store = ImportedJointDartSdkReviewStore(
        records,
        selectionRunner: (j) async => runJointComparisonSelectionJob(j),
      );
      final lease = store.acquire();
      try {
        final selected = await store.select(
          c,
          observed(c),
          lease: lease,
          alive: () {},
        );
        expect(selected.inputs.length, 9);
        await store.verify(selected, () {}, lease: lease);
        final request = await store.sdkReviewRequest(
          selected,
          sdkRoot: '/sdk',
          reviewId: 'a' * 32,
          lease: lease,
          alive: () {},
        );
        expect(request.comparison.matches(c), true);
        final foreign = ImportedJointDartSdkReviewStore(records);
        await expectLater(
          foreign.verify(selected, () {}, lease: lease),
          throwsStateError,
        );
        expect(records.writes.every((x) => x.isEmpty), true);
        records.values['studio.importedPlan.v1'] = 'irrelevant';
        final key = selected.inputs.entries
            .firstWhere((e) => e.value == null)
            .key;
        records.values[key] = 'changed';
        await expectLater(
          store.verify(selected, () {}, lease: lease),
          throwsStateError,
        );
      } finally {
        store.release(lease);
      }
    },
  );
  test('real cold SDK identity selection reopens with one zero-update verification and unchanged physical map', () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final dir = await Directory.systemTemp.createTemp(
      'asg-joint-comparison-db-',
    );
    final databasePath = '${dir.path}/records.db';
    var db = await databaseFactoryIo.openDatabase(databasePath);
    final rows = StoreRef<String, String>('records');
    try {
      var actual = await StudioDatabase.migrate(db, prefs);
      for (final entry in ready().values.entries) {
        await actual.setString(entry.key, entry.value);
      }
      await db.close();
      db = await databaseFactoryIo.openDatabase(databasePath);
      actual = await StudioDatabase.migrate(db, prefs);
      final before = {
        for (final row in await rows.find(db)) row.key: row.value,
      };
      final store = ImportedJointDartSdkReviewStore(actual),
          lease = store.acquire(),
          r = intent();
      try {
        final selected = await store.select(
          r,
          observed(r),
          lease: lease,
          alive: () {},
        );
        await store.verify(selected, () {}, lease: lease);
        expect(
          selected.request.responseBinding['document_context_sha256'],
          isNotEmpty,
        );
        expect({
          for (final row in await rows.find(db)) row.key: row.value,
        }, before);
      } finally {
        store.release(lease);
      }
    } finally {
      await db.close();
      await dir.delete(recursive: true);
    }
  });

  test('last SDK request getter withdrawal refuses direct caller', () async {
    final records = ready(), c = intent();
    final store = ImportedJointDartSdkReviewStore(
      records,
      selectionRunner: (j) async => runJointComparisonSelectionJob(j),
    );
    final lease = store.acquire();
    bool live = true;
    void alive() {
      if (!live) throw StateError('retired');
    }

    try {
      final selected = await store.select(
        c,
        observed(c),
        lease: lease,
        alive: alive,
      );
      records.trigger = selected.inputs.keys.last;
      records.onGet = () => live = false;
      await expectLater(
        store.sdkReviewRequest(
          selected,
          sdkRoot: '/sdk',
          reviewId: 'a' * 32,
          lease: lease,
          alive: alive,
        ),
        throwsStateError,
      );
      expect(records.writes.every((x) => x.isEmpty), true);
    } finally {
      store.release(lease);
    }
  });
  test(
    'last select getter cannot return current after caller retirement',
    () async {
      final records = LastReadRecords()..values.addAll(ready().values);
      final c = intent();
      records.watched = records.values.keys.first;
      final store = ImportedJointDartSdkReviewStore(
        records,
        selectionRunner: (j) async => runJointComparisonSelectionJob(j),
      );
      final lease = store.acquire();
      try {
        await expectLater(
          store.select(c, observed(c), lease: lease, alive: records.alive),
          throwsStateError,
        );
        expect(records.live, false);
      } finally {
        store.release(lease);
      }
    },
  );
}

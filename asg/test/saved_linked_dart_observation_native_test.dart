// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:io';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:sembast/sembast_io.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:asg/controllers/imported_linked_dart_diagnostics_controller.dart';
import 'package:asg/services/studio_database.dart';
import 'package:asg/services/saved_linked_dart_observation_store.dart';
import 'package:asg/services/imported_linked_dart_diagnostics_store.dart';
import 'package:asg/services/imported_linked_commit_edit_comparison_store.dart';
import 'package:asg/services/imported_linked_commit_copy_store.dart';
import 'package:asg/services/imported_linked_commit_edit_store.dart';

import 'imported_linked_commit_edit_comparison_store_test.dart' show ready;
import 'imported_linked_dart_diagnostics_controller_test.dart'
    show Host, analyzed, close, reviewed, sdkReady;
import 'saved_linked_dart_observation_store_test.dart' show linkedSavedFixture;
import 'saved_dart_observation_native_test.dart' show nativeRows;

enum _SaveStep { reload, prepare, confirm, withdraw }

void _receiptRecoveryTests(bool original) {
  final saved = linkedSavedFixture(status: 'incomplete');
  final key = original
      ? ImportedLinkedCommitCopyStore.key(saved.root)
      : ImportedLinkedCommitEditStore.key(saved.root);
  final row = StoreRef<String, String>('records').record(key);
  const sdk = '/installed/dart-sdk';
  late Database db;
  late StudioDatabase peer, viewer;
  late Map<String, String> before;
  late Host host;
  late ImportedLinkedDartDiagnosticsController owner;
  void Function()? onSelection;

  setUp(() async {
    final dir = await Directory.systemTemp.createTemp('asg-linked-receipt-');
    addTearDown(() => dir.delete(recursive: true));
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    db = await databaseFactoryIo.openDatabase('${dir.path}/records.db');
    addTearDown(db.close);
    peer = await StudioDatabase.migrate(db, prefs);

    for (final entry in ready().values.entries) {
      await peer.setString(entry.key, entry.value);
    }
    await peer.setString(
      SavedLinkedDartObservationStore.key(saved.root),
      saved.recordJson,
    );
    before = await nativeRows(db);
    viewer = await StudioDatabase.migrate(db, prefs);
    host = Host();
    onSelection = null;
    owner = ImportedLinkedDartDiagnosticsController(
      compared: saved.request.comparison,
      observation: saved.request.sdkReviewRequest.comparisonObservation,
      store: ImportedLinkedDartDiagnosticsStore(
        viewer,
        selectionRunner: (job) async {
          onSelection?.call();
          return runLinkedComparisonSelectionJob(job);
        },
      ),
      host: host,
    );
    addTearDown(() => close(owner));
  });

  Future<void> damageReceipt(bool corrupt) async {
    if (corrupt) {
      await row.put(db, '{');
    } else {
      await row.delete(db);
    }
  }

  Future<void> restoreAndReload() async {
    await peer.setString(key, before[key]!);
    await owner.load();
    expect(owner.canPrepareSdkReview, isTrue, reason: owner.error);
    expect(owner.canReviewSdk, isFalse);
    expect(owner.canDiagnose, isFalse);
    expect(owner.savedObservation!.recordJson, saved.recordJson);
  }

  for (final (corrupt, timing) in [
    (true, 'on reload'),
    (false, 'on reload'),
    (false, 'before SDK review'),
    (true, 'during SDK review'),
  ]) {
    final failure = corrupt ? 'corrupt' : 'missing';
    test(
      'diagnostics recovers a $failure receipt $timing after peer repair',
      () async {
        await owner.load();
        final old = (await owner.prepareSdkReview(sdk))!;
        final during = timing == 'during SDK review';
        if (during) {
          host.review = (request) async {
            await damageReceipt(corrupt);
            return reviewed(request);
          };
        } else {
          await damageReceipt(corrupt);
        }
        if (timing == 'on reload') {
          // The comparison page shares this cache and observes the damaged row.
          await viewer.refreshEditComparison(saved.root, linked: true);
          await owner.load();
        } else {
          // Only the transaction sees the peer change. The cache looks valid.
          await owner.reviewSdk(old);
          host.review = null;
        }
        final calls = during ? 1 : 0;
        expect(host.reviews, calls);
        expect(owner.error, isNotNull);
        expect(owner.lastSdkReview, isNull);
        expect(owner.diagnosticRequest, isNull);
        expect(owner.stale, isTrue);
        expect(owner.canPrepareSdkReview, isFalse);
        expect(owner.preparedSdkRequest, isNull);
        expect(owner.savedObservation!.recordJson, saved.recordJson);
        expect(await row.get(db), corrupt ? '{' : null);

        await restoreAndReload();
        final fresh = (await owner.prepareSdkReview(sdk))!;
        expect(fresh.reviewId, isNot(old.reviewId));
        await owner.reviewSdk(old);
        expect(host.reviews, calls);
        expect(owner.sdkReviewCurrent, isFalse);
        await owner.reviewSdk(fresh);
        expect(owner.sdkReviewCurrent, isTrue, reason: owner.error);
        expect(host.reviews, calls + 1);
        expect(host.analyses, 0);
        expect(await nativeRows(db), before);
      },
    );
  }

  for (final corrupt in [false, true]) {
    final failure = corrupt ? 'corrupt' : 'missing';
    for (final during in [false, true]) {
      final timing = during ? 'during' : 'before';
      test(
        '$failure receipt $timing analysis rejects the stale result',
        () async {
          await owner.load();
          final old = (await owner.prepareSdkReview(sdk))!;
          await owner.reviewSdk(old);
          final previous = owner.lastSdkReview!;
          final request = owner.diagnosticRequest!;
          if (during) {
            host.analysis = (request) async {
              await damageReceipt(corrupt);
              return analyzed(request);
            };
          } else {
            await damageReceipt(corrupt);
          }
          await owner.diagnose(request);
          host.analysis = null;
          final calls = during ? 1 : 0;
          expect(host.analyses, calls);
          expect(host.reviews, 1);
          expect(owner.error, isNotNull);
          expect(owner.lastSdkReview, same(previous));
          expect(owner.sdkReviewCurrent, isFalse);
          expect(owner.resultCurrent, isFalse);
          expect(owner.lastObserved, isNull);
          expect(owner.canPrepareSave, isFalse);
          expect(owner.diagnosticRequest, isNull);
          expect(owner.stale, isTrue);
          expect(owner.canPrepareSdkReview, isFalse);
          expect(owner.preparedSdkRequest, isNull);
          expect(owner.savedObservation!.recordJson, saved.recordJson);
          expect(await row.get(db), corrupt ? '{' : null);

          await restoreAndReload();
          final fresh = (await owner.prepareSdkReview(sdk))!;
          expect(fresh.reviewId, isNot(old.reviewId));
          await owner.reviewSdk(old);
          expect(host.reviews, 1);
          expect(owner.sdkReviewCurrent, isFalse);
          await owner.reviewSdk(fresh);
          expect(owner.sdkReviewCurrent, isTrue, reason: owner.error);
          expect(host.reviews, 2);
          expect(owner.diagnosticRequest!.runId, isNot(request.runId));
          await owner.diagnose(request);
          expect(host.analyses, calls);
          expect(owner.canDiagnose, isTrue);
          await owner.diagnose(owner.diagnosticRequest!);
          expect(host.analyses, calls + 1);
          expect(owner.resultCurrent, isTrue, reason: owner.error);
          expect(await nativeRows(db), before);
        },
      );
    }
  }

  for (final (corrupt, step) in [
    (false, _SaveStep.reload),
    (true, _SaveStep.reload),
    (false, _SaveStep.prepare),
    (true, _SaveStep.confirm),
    (false, _SaveStep.withdraw),
  ]) {
    final failure = corrupt ? 'corrupt' : 'missing';
    test(
      '$failure receipt at save ${step.name} requires fresh consent for retained history',
      () async {
        await sdkReady(owner);
        await owner.diagnose(owner.diagnosticRequest!);
        expect(owner.resultCurrent, isTrue);
        final previous = owner.result!;
        final oldSave = step == _SaveStep.prepare
            ? null
            : (await owner.prepareObservationSave())!;
        await damageReceipt(corrupt);
        final changed = await nativeRows(db);
        switch (step) {
          case _SaveStep.reload:
            await owner.load();
          case _SaveStep.prepare:
            expect(await owner.prepareObservationSave(), isNull);
            expect(owner.saveError, isNotNull);
          case _SaveStep.withdraw:
            // Withdraw after the write failed, during read-only verification.
            onSelection = owner.withdrawObservationSave;
            expect(
              await owner.saveObservation(oldSave!, consent: true),
              isFalse,
            );
            onSelection = null;
            expect(owner.saveError, contains('withdrawn'));
          case _SaveStep.confirm:
            expect(
              await owner.saveObservation(oldSave!, consent: true),
              isFalse,
            );
            expect(owner.saveError, isNotNull);
        }
        expect(await nativeRows(db), changed);
        expect(owner.stale, isTrue);
        expect(owner.canPrepareSdkReview, isFalse);
        expect(owner.canPrepareSave, isFalse);
        expect(owner.resultCurrent, isFalse);
        expect(owner.sdkReviewCurrent, isFalse);
        expect(owner.result, same(previous));
        expect(owner.savedObservation!.recordJson, saved.recordJson);
        await restoreAndReload();
        expect(owner.canPrepareSave, isTrue);
        expect(owner.resultCurrent, isFalse);
        final freshSave = (await owner.prepareObservationSave())!;
        if (oldSave != null) {
          expect(freshSave, isNot(same(oldSave)));
          expect(freshSave.record.recordJson, oldSave.record.recordJson);
          expect(await owner.saveObservation(oldSave, consent: true), isFalse);
        }
        expect(await nativeRows(db), before);
        expect(
          await owner.saveObservation(freshSave, consent: true),
          isTrue,
          reason: owner.saveError,
        );
        expect(await owner.saveObservation(freshSave, consent: true), isFalse);
        expect(await nativeRows(db), {
          ...before,
          SavedLinkedDartObservationStore.key(saved.root):
              freshSave.record.recordJson,
        });
        expect(owner.canPrepareSave, isFalse);
        expect(owner.canDiagnose, isFalse);
        expect(owner.resultCurrent, isFalse);
        expect(host.analyses, 1);
        expect(host.reviews, 1);
      },
    );
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  group('original copy', () => _receiptRecoveryTests(true));
  group('proposed copy', () => _receiptRecoveryTests(false));

  for (final corrupt in [false, true]) {
    test(
      'linked history reload reads durable peer changes after a stale save, corrupt=$corrupt',
      () async {
        final root = await Directory.systemTemp.createTemp(
          'asg-linked-reload-',
        );
        addTearDown(() => root.delete(recursive: true));
        SharedPreferences.setMockInitialValues({});
        final prefs = await SharedPreferences.getInstance();
        final db = await databaseFactoryIo.openDatabase(
          '${root.path}/records.db',
        );
        addTearDown(db.close);
        final records = await StudioDatabase.migrate(db, prefs);
        for (final entry in ready().values.entries) {
          await records.setString(entry.key, entry.value);
        }
        final prior = linkedSavedFixture(status: 'incomplete');
        final slot = SavedLinkedDartObservationStore.key(prior.root);
        await records.setString(slot, prior.recordJson);
        final peer = await StudioDatabase.migrate(db, prefs);
        ImportedLinkedDartDiagnosticsStore diagnostics(StudioDatabase cache) =>
            ImportedLinkedDartDiagnosticsStore(
              cache,
              selectionRunner: (job) async =>
                  runLinkedComparisonSelectionJob(job),
            );
        final host = Host();
        final controller = ImportedLinkedDartDiagnosticsController(
          compared: prior.request.comparison,
          observation: prior.request.sdkReviewRequest.comparisonObservation,
          store: diagnostics(records),
          host: host,
        );
        addTearDown(() => close(controller));
        await sdkReady(controller);
        await controller.diagnose(controller.diagnosticRequest!);
        final result = controller.result!;
        final review = (await controller.prepareObservationSave())!;
        expect(review.previous!.recordJson, prior.recordJson);

        final newer = linkedSavedFixture(status: 'issues');
        if (corrupt) {
          await StoreRef<String, String>('records')
              .record(slot)
              .put(db, 'corrupt linked history');
        } else {
          final writer = SavedLinkedDartObservationStore(
            peer,
            diagnostics: diagnostics(peer),
          );
          final replacement = await writer.select(
            newer,
            expectedPrevious: prior,
            alive: () {},
          );
          await writer.save(replacement, consent: true, authorized: () => true);
        }
        final afterPeer = await nativeRows(db);
        expect(records.getString(slot), prior.recordJson);
        expect(await controller.saveObservation(review, consent: true), false);
        expect(controller.saveError, isNotNull);
        // The slot changed but the comparison and the current SDK read did not.
        expect(controller.resultCurrent, isTrue);
        expect(controller.sdkReviewCurrent, isTrue);
        expect(controller.stale, isFalse);
        expect(await nativeRows(db), afterPeer);

        await controller.reloadSavedObservation();
        expect(await controller.saveObservation(review, consent: true), false);
        if (corrupt) {
          expect(controller.savedHistoryError, isNotNull);
          expect(controller.savedObservation, isNull);
          expect(controller.canPrepareSave, false);
        } else {
          expect(controller.savedHistoryError, isNull);
          expect(controller.savedObservation!.recordJson, newer.recordJson);
          final fresh = (await controller.prepareObservationSave())!;
          expect(fresh.previous!.recordJson, newer.recordJson);
          expect(
            await controller.saveObservation(fresh, consent: false),
            false,
          );
        }
        expect(controller.result, same(result));
        expect(host.reviews, 1);
        expect(host.analyses, 1);
        expect(await nativeRows(db), afterPeer);
      },
    );
  }
  for (final mode in ['slot', 'corrupt', 'input']) {
    test(
      'exact retry rechecks native records behind stale cache mode=$mode',
      () async {
        final root = await Directory.systemTemp.createTemp(
          'asg-history-retry-',
        );
        SharedPreferences.setMockInitialValues({});
        final prefs = await SharedPreferences.getInstance();
        var db = await databaseFactoryIo.openDatabase(
          '${root.path}/records.db',
        );
        try {
          final f = linkedSavedFixture(),
              other = linkedSavedFixture(status: 'issues');
          var records = await StudioDatabase.migrate(db, prefs);
          for (final e in ready().values.entries) {
            await records.setString(e.key, e.value);
          }
          final store = SavedLinkedDartObservationStore(
                records,
                diagnostics: ImportedLinkedDartDiagnosticsStore(
                  records,
                  selectionRunner: (job) async =>
                      runLinkedComparisonSelectionJob(job),
                ),
              ),
              selected = await store.select(
                f,
                expectedPrevious: null,
                alive: () {},
              );
          await store.save(selected, consent: true, authorized: () => true);
          final savedMap = await nativeRows(db);
          await store.save(selected, consent: true, authorized: () => true);
          expect(await nativeRows(db), savedMap);
          final slot = SavedLinkedDartObservationStore.key(f.root),
              key = mode == 'input'
                  ? ImportedLinkedCommitEditComparisonStore.runtimeKey
                  : slot;
          final changed = mode == 'input'
              ? jsonEncode({
                  ...jsonDecode(records.getString(key)!)
                      as Map<String, dynamic>,
                  'python': '/changed/python',
                })
              : mode == 'corrupt'
              ? 'corrupt retry record'
              : other.recordJson;
          await StoreRef<String, String>('records')
              .record(key)
              .put(db, changed);
          final expected = await nativeRows(db);
          await expectLater(
            store.save(selected, consent: true, authorized: () => true),
            throwsStateError,
          );
          expect(await nativeRows(db), expected);
          await db.close();
          db = await databaseFactoryIo.openDatabase('${root.path}/records.db');
          records = await StudioDatabase.migrate(db, prefs);
          final reopened = SavedLinkedDartObservationStore(records);
          if (mode == 'corrupt') {
            expect(() => reopened.load(f.root), throwsFormatException);
          } else {
            expect(reopened.load(f.root)!.recordJson, expected[slot]);
          }
          expect(await nativeRows(db), expected);
        } finally {
          await db.close();
          await root.delete(recursive: true);
        }
      },
    );
  }

  for (final corrupt in [false, true]) {
    test('native backing data protection corrupt=$corrupt', () async {
      final root = await Directory.systemTemp.createTemp(
        'asg-linked-history-conflict-',
      );
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      var db = await databaseFactoryIo.openDatabase('${root.path}/records.db');
      try {
        var records = await StudioDatabase.migrate(db, prefs);
        for (final e in ready().values.entries) {
          await records.setString(e.key, e.value);
        }
        final f = linkedSavedFixture();
        final store = SavedLinkedDartObservationStore(
          records,
          diagnostics: ImportedLinkedDartDiagnosticsStore(
            records,
            selectionRunner: (job) async =>
                runLinkedComparisonSelectionJob(job),
          ),
        );
        final selected = await store.select(
          f,
          expectedPrevious: null,
          alive: () {},
        );
        final key = SavedLinkedDartObservationStore.key(f.root);
        await StoreRef<String, String>('records')
            .record(key)
            .put(
              db,
              corrupt
                  ? 'corrupt linked history'
                  : linkedSavedFixture(status: 'issues').recordJson,
            );
        final expected = await nativeRows(db);
        await expectLater(
          store.save(selected, consent: true, authorized: () => true),
          throwsStateError,
        );
        expect(await nativeRows(db), expected);
        await db.close();
        db = await databaseFactoryIo.openDatabase('${root.path}/records.db');
        records = await StudioDatabase.migrate(db, prefs);
        final reopened = SavedLinkedDartObservationStore(records);
        if (corrupt) {
          expect(() => reopened.load(f.root), throwsFormatException);
        } else {
          expect(reopened.load(f.root)!.recordJson, expected[key]);
        }
        expect(await nativeRows(db), expected);
      } finally {
        await db.close();
        await root.delete(recursive: true);
      }
    });
  }
  for (final status in ['clean', 'issues', 'incomplete']) {
    test(
      'native linked $status history reopens exact bytes and rejects foreign slot',
      () async {
        final root = await Directory.systemTemp.createTemp(
          'asg-linked-history-',
        );
        SharedPreferences.setMockInitialValues({});
        final prefs = await SharedPreferences.getInstance();
        var db = await databaseFactoryIo.openDatabase(
          '${root.path}/records.db',
        );
        try {
          var records = await StudioDatabase.migrate(db, prefs);
          for (final e in ready().values.entries) {
            await records.setString(e.key, e.value);
          }
          final f = linkedSavedFixture(status: status);
          final store = SavedLinkedDartObservationStore(
            records,
            diagnostics: ImportedLinkedDartDiagnosticsStore(
              records,
              selectionRunner: (job) async =>
                  runLinkedComparisonSelectionJob(job),
            ),
          );
          final before = await nativeRows(db),
              selected = await store.select(
                f,
                expectedPrevious: null,
                alive: () {},
              );
          await expectLater(
            store.save(selected, consent: false, authorized: () => true),
            throwsStateError,
          );
          expect(await nativeRows(db), before);
          await store.save(selected, consent: true, authorized: () => true);
          final expected = {
            ...before,
            SavedLinkedDartObservationStore.key(f.root): f.recordJson,
          };
          expect(await nativeRows(db), expected);
          await db.close();
          db = await databaseFactoryIo.openDatabase('${root.path}/records.db');
          records = await StudioDatabase.migrate(db, prefs);
          expect(
            SavedLinkedDartObservationStore(records).load(f.root)!.recordJson,
            f.recordJson,
          );
          await expectLater(
            records.setString(
              SavedLinkedDartObservationStore.key('/foreign'),
              f.recordJson,
            ),
            throwsFormatException,
          );
          expect(await nativeRows(db), expected);
        } finally {
          await db.close();
          await root.delete(recursive: true);
        }
      },
    );
  }
}

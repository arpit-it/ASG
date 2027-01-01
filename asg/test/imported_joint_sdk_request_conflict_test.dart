// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';
import 'dart:io';

import 'package:asg/controllers/imported_joint_dart_sdk_review_controller.dart';
import 'package:asg/services/imported_joint_dart_sdk_review_store.dart';
import 'package:asg/services/inspected_folder_store.dart';
import 'package:asg/services/studio_database.dart';
import 'package:asg/views/imported_joint_dart_sdk_review_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sembast/sembast_io.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'imported_joint_commit_edit_comparison_controller_test.dart'
    show observed;
import 'imported_joint_commit_edit_comparison_request_test.dart' show intent;
import 'imported_joint_commit_edit_comparison_store_test.dart'
    show Records, ready;
import 'imported_joint_dart_sdk_review_controller_test.dart'
    show SdkHost, controller;

class _DelayedConfirmation extends Records {
  final confirmed = Completer<void>();
  final resume = Completer<void>();

  @override
  Future<void> commitRecords({
    required Map<String, String?> expected,
    required Map<String, String> updates,
    required void Function() authorize,
  }) async {
    await super.commitRecords(
      expected: expected,
      updates: updates,
      authorize: authorize,
    );
    if (writes.length == 2) {
      confirmed.complete();
      await resume.future;
    }
  }
}

void main() {
  testWidgets('an observed conflict revokes the open SDK read dialog', (
    tester,
  ) async {
    final records = ready(), host = SdkHost()..reviewed = true;
    final owner = controller(records, host);
    await owner.load('/sdk');
    final old = owner.request!;
    await tester.pumpWidget(
      MaterialApp(home: ImportedJointDartSdkReviewScreen(controller: owner)),
    );
    final review = find.widgetWithText(FilledButton, 'Review SDK identity');
    await tester.tap(review);
    await tester.pumpAndSettle();
    expect(find.text('Read SDK identity?'), findsOneWidget);
    final before = records.writes.length;
    const key = InspectedFolderStore.key;
    final original = records.values[key]!;
    for (final value in ['[]', original]) {
      records.values[key] = value;
      owner.update();
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    }
    await tester.tap(find.text('Read SDK identity'));
    await tester.pumpAndSettle();
    expect(host.calls, 0);
    expect(records.writes, hasLength(before));
    expect(tester.widget<FilledButton>(review).onPressed, isNull);
    expect(owner.store.readBusy, isFalse);
    expect(owner.request, isNull);

    await owner.load('/sdk');
    await tester.pumpAndSettle();
    expect(owner.request!.digest, old.digest);
    expect(owner.request, isNot(same(old)));
    await owner.reviewSdk(old);
    expect(host.calls, 0);
    await tester.pumpAndSettle();
    await tester.tap(review);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Read SDK identity'));
    await tester.pumpAndSettle();
    expect(host.calls, 1);
    expect(owner.resultCurrent, isTrue);
    expect(records.writes, everyElement(isEmpty));
    await tester.pumpWidget(const SizedBox());
    await owner.cleanupFuture;
  });

  test(
    'an observed conflict cannot retire a reentrant SDK preparation',
    () async {
      final records = ready(), host = SdkHost();
      final owner = controller(records, host);
      addTearDown(() async {
        owner.dispose();
        await owner.cleanupFuture;
      });
      await owner.load('/sdk');
      const key = InspectedFolderStore.key;
      final original = records.values[key]!;
      records.values[key] = '[]';
      late Future<void> refresh;
      records.trigger = key;
      records.onGet = () {
        records.values[key] = original;
        refresh = owner.load('/other');
      };
      expect(owner.canReview, isFalse);
      await refresh;
      expect(owner.canReview, isTrue);
      expect(owner.request!.sdkRoot, '/other');
      expect(owner.error, isNull);
      expect(host.calls, 0);
      expect(owner.store.readBusy, isFalse);
    },
  );

  test(
    'an observed conflict keeps the previous SDK result historical',
    () async {
      final records = ready(), host = SdkHost()..reviewed = true;
      final owner = controller(records, host);
      addTearDown(() async {
        owner.dispose();
        await owner.cleanupFuture;
      });
      await owner.load('/sdk');
      await owner.reviewSdk(owner.request!);
      final previous = owner.result!;
      await owner.load('/other');
      final pending = owner.request!;
      var notifications = 0;
      owner.addListener(() => notifications++);
      const key = InspectedFolderStore.key;
      final original = records.values[key]!;
      records.values[key] = '[]';
      expect(owner.stale, isTrue);
      records.values[key] = original;
      expect(owner.canReview, isFalse);
      expect(notifications, 0);
      expect(owner.result, same(previous));
      expect(owner.lastObserved, same(previous));
      expect(owner.resultCurrent, isFalse);
      await owner.reviewSdk(pending);
      expect(host.calls, 1);
      expect(records.writes, everyElement(isEmpty));
    },
  );

  test('retrying a rejected request needs fresh consent even with identical inputs', () async {
    final records = ready(), host = SdkHost()..reviewed = true;
    final owner = controller(records, host);
    addTearDown(() async {
      owner.dispose();
      await owner.cleanupFuture;
    });
    await owner.load('/sdk');
    final old = owner.request!;
    var checks = 0;
    records.beforeCommit = () {
      if (++checks == 2) throw StateError('changed');
    };
    await owner.load('/sdk');
    expect(owner.request, isNull);
    expect(owner.canReview, isFalse);
    expect(owner.store.readBusy, isFalse);

    records.beforeCommit = null;
    await owner.load('/sdk');
    final next = owner.request!;
    expect(next.requestJson, old.requestJson);
    expect(next, isNot(same(old)));
    expect(owner.canReview, isTrue);
    await owner.reviewSdk(old);
    expect(host.calls, 0);
    await owner.reviewSdk(next);
    expect(owner.resultCurrent, isTrue);
    expect(host.calls, 1);
    expect(records.writes, everyElement(isEmpty));
  });

  for (final changed in [true, false]) {
    test(
      'SDK request checks the saved pair after preparation with ${changed ? 'changed' : 'unchanged'} durable folders',
      () async {
        SharedPreferences.setMockInitialValues({});
        final prefs = await SharedPreferences.getInstance();
        final dir = await Directory.systemTemp.createTemp('asg-sdk-request-');
        final file = '${dir.path}/records.db';
        var db = await databaseFactoryIo.openDatabase(file);
        addTearDown(() async {
          await db.close();
          await dir.delete(recursive: true);
        });
        final records = StoreRef<String, String>('records');
        final metadata = StoreRef<String, int>('metadata');
        Future<Map<String, Object>> snapshot() async => {
          for (final row in await metadata.find(db))
            'metadata/${row.key}': row.value,
          for (final row in await records.find(db)) row.key: row.value,
        };
        final seed = await StudioDatabase.migrate(db, prefs);
        for (final entry in ready().values.entries) {
          await seed.setString(entry.key, entry.value);
        }
        await db.close();
        db = await databaseFactoryIo.openDatabase(file);
        final current = await StudioDatabase.migrate(db, prefs);
        final other = await StudioDatabase.migrate(db, prefs);
        final expected = await snapshot();
        final original = current.getString(InspectedFolderStore.key);
        final pair = intent(), host = SdkHost()..reviewed = true;
        var prepared = 0;
        final store = ImportedJointDartSdkReviewStore(
          current,
          sdkRequestRunner: (job) async {
            final request = runJointSdkRequestJob(job);
            if (++prepared == 2 && changed) {
              // The other session commits while the request is still pending.
              await other.setString(InspectedFolderStore.key, '[]');
            }
            return request;
          },
        );
        final owner = ImportedJointDartSdkReviewController(
          compared: pair,
          observation: observed(pair),
          store: store,
          host: host,
          comparisonId: () => pair.comparisonId,
        );
        addTearDown(() async {
          if (!owner.isDisposed) owner.dispose();
          await owner.cleanupFuture;
        });
        await owner.load('/sdk');
        final first = owner.request!;
        await owner.reviewSdk(first);
        final observation = owner.result!;
        expect(owner.resultCurrent, isTrue);
        expect(await snapshot(), expected);

        await owner.load('/sdk');
        if (changed) expected[InspectedFolderStore.key] = '[]';
        expect(await snapshot(), expected);
        expect(current.getString(InspectedFolderStore.key), original);
        expect(prepared, 2);
        expect(owner.canReview, !changed);
        expect(owner.request != null, !changed);
        expect(owner.error != null, changed);
        expect(owner.resultCurrent, isFalse);
        expect(owner.result, same(observation));
        expect(owner.resultRequest, same(first));
        expect(owner.lastObserved, same(observation));
        expect(store.readBusy, isFalse);
        expect(host.calls, 1);
        if (!changed) {
          expect(owner.request!.requestJson, first.requestJson);
          expect(owner.request, isNot(same(first)));
        }
        await owner.reviewSdk(first);
        expect(host.calls, 1);
        owner.dispose();
        await owner.cleanupFuture;
        await db.close();
        db = await databaseFactoryIo.openDatabase(file);
        await StudioDatabase.migrate(db, prefs);
        expect(await snapshot(), expected);
      },
    );
  }

  for (final action in ['Stop', 'edit', 'dispose']) {
    test(
      '$action withdraws a prepared SDK request at the final confirmation',
      () async {
        final records = _DelayedConfirmation()..values.addAll(ready().values);
        final host = SdkHost();
        final owner = controller(records, host);
        final loading = owner.load('/sdk');
        addTearDown(() async {
          if (!records.resume.isCompleted) records.resume.complete();
          await loading;
          if (!owner.isDisposed) owner.dispose();
          await owner.cleanupFuture;
        });
        await Future.any([records.confirmed.future, loading]);
        expect(records.confirmed.isCompleted, isTrue);
        expect(owner.request, isNull);
        expect(owner.canStopPreparation, isTrue);
        switch (action) {
          case 'Stop':
            await owner.stop();
          case 'edit':
            owner.sdkFolderEdited();
          case 'dispose':
            owner.dispose();
            await owner.cleanupFuture;
        }
        expect(owner.store.readBusy, isTrue);
        expect(owner.store.acquire, throwsStateError);
        records.resume.complete();
        await loading;
        expect(owner.store.readBusy, isFalse);
        expect(owner.request, isNull);
        expect(owner.canReview, isFalse);
        expect(owner.error, isNull);
        expect(owner.preparationStopped, action == 'Stop');
        if (!owner.isDisposed) {
          await owner.load('/other');
          expect(owner.request!.sdkRoot, '/other');
          expect(owner.canReview, isTrue);
        }
        expect(host.calls, 0);
        expect(host.cancels, 0);
        expect(records.writes, everyElement(isEmpty));
      },
    );
  }

  testWidgets('a failed final check leaves SDK review disabled', (
    tester,
  ) async {
    final records = ready(), host = SdkHost();
    final owner = controller(records, host);
    var checks = 0;
    records.beforeCommit = () {
      if (++checks == 2) throw StateError('private conflict');
    };
    await tester.pumpWidget(
      MaterialApp(home: ImportedJointDartSdkReviewScreen(controller: owner)),
    );
    await tester.enterText(find.byType(TextField), '/sdk');
    // Editing invalidates the old Prepare callback until the next frame.
    await tester.pump();
    await tester.tap(find.text('Prepare SDK identity review'));
    await tester.pumpAndSettle();
    final review = find.widgetWithText(FilledButton, 'Review SDK identity');
    expect(tester.widget<FilledButton>(review).onPressed, isNull);
    expect(find.textContaining('Review SHA-256:'), findsNothing);
    expect(checks, 2);
    expect(find.textContaining('cannot be read'), findsOneWidget);
    expect(find.textContaining('private conflict'), findsNothing);
    expect(host.calls, 0);
    expect(records.writes, everyElement(isEmpty));
    await tester.pumpWidget(const SizedBox());
    await owner.cleanupFuture;
  });
}

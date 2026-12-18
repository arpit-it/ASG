// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';
import 'dart:io';

import 'package:asg/controllers/imported_joint_dart_sdk_review_controller.dart';
import 'package:asg/services/imported_joint_commit_edit_comparison_store.dart'
    show runJointComparisonSelectionJob;
import 'package:asg/services/imported_joint_dart_sdk_review_store.dart';
import 'package:asg/services/inspected_folder_store.dart';
import 'package:asg/services/studio_database.dart';
import 'package:asg/views/imported_joint_dart_sdk_review_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sembast/sembast_io.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'imported_joint_commit_edit_comparison_screen_test.dart' show reveal;
import 'imported_joint_dart_sdk_review_controller_test.dart' show SdkHost;
import 'imported_joint_dart_review_intent_test.dart' show previewOwner;
import 'imported_joint_commit_edit_comparison_controller_test.dart'
    show observed;
import 'imported_joint_commit_edit_comparison_store_test.dart' show ready;
import 'imported_joint_commit_edit_comparison_request_test.dart' show intent;

void main() {
  for (final getter in ['result', 'preview']) {
    test(
      'a conflict seen only through the $getter cannot revive after restoration',
      () async {
        final records = ready(), host = SdkHost()..reviewed = true;
        final owner = previewOwner(records, host);
        addTearDown(() async {
          owner.dispose();
          await owner.cleanupFuture;
        });
        await owner.load('/sdk');
        final request = owner.request!;
        await owner.reviewSdk(request);
        final receipt = owner.result!;
        await owner.previewDiagnostics(receipt);
        final digest = owner.diagnosticsPreview!.digest;
        final original = records.values[InspectedFolderStore.key]!;
        final checked = records.writes.length;
        var notifications = 0;
        owner.addListener(() => notifications++);

        records.values[InspectedFolderStore.key] = '[]';
        if (getter == 'result') {
          expect(owner.resultCurrent, isFalse);
        } else {
          expect(owner.diagnosticsPreview, isNull);
        }
        records.values[InspectedFolderStore.key] = original;
        expect(owner.resultCurrent, isFalse);
        expect(owner.diagnosticsPreview, isNull);
        expect(owner.result, same(receipt));
        expect(owner.resultRequest, same(request));
        expect(owner.lastObserved, same(receipt));
        expect(notifications, 0);
        await owner.previewDiagnostics(receipt);
        expect(records.writes, hasLength(checked));
        expect(owner.diagnosticsPreview, isNull);
        expect(owner.store.readBusy, isFalse);

        await owner.load('/sdk');
        expect(owner.request!.requestJson, request.requestJson);
        expect(owner.resultCurrent, isFalse);
        expect(host.calls, 1);
        await owner.reviewSdk(owner.request!);
        expect(owner.resultCurrent, isTrue);
        expect(owner.diagnosticsPreview, isNull);
        await owner.previewDiagnostics(owner.result!);
        expect(owner.diagnosticsPreview!.digest, isNot(digest));
        expect(host.calls, 2);
        expect(records.writes, everyElement(isEmpty));
      },
    );
  }

  testWidgets(
    'rebuilding after a saved folder conflict keeps only SDK history',
    (tester) async {
      tester.view.physicalSize = const Size(1200, 2400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final records = ready(), host = SdkHost()..reviewed = true;
      final owner = previewOwner(records, host);
      await owner.load('/sdk');
      await owner.reviewSdk(owner.request!);
      final receipt = owner.result!;
      await owner.previewDiagnostics(receipt);
      final action = find.text('Preview diagnostics request');
      final digest = find.text(
        'Request SHA-256: ${owner.diagnosticsPreview!.digest}',
      );
      final historical = find.textContaining('Historical SDK observation');
      final checked = records.writes.length;
      var notifications = 0;
      owner.addListener(() => notifications++);
      Future<void> render() async {
        await tester.pumpWidget(
          MaterialApp(
            home: ImportedJointDartSdkReviewScreen(controller: owner),
          ),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
      }

      await render();
      expect(digest, findsOneWidget);
      final original = records.values[InspectedFolderStore.key]!;
      for (final folders in ['[]', original]) {
        records.values[InspectedFolderStore.key] = folders;
        await render();
        expect(historical, findsOneWidget);
        expect(action, findsNothing);
        expect(digest, findsNothing);
      }
      expect(notifications, 0);
      expect(owner.result, same(receipt));
      expect(host.calls, 1);
      expect(records.writes, hasLength(checked));
      await tester.pumpWidget(const SizedBox());
      await owner.cleanupFuture;
    },
  );

  for (final mode in ['Stop', 'new preview']) {
    test('an interrupted input getter cannot retire a later $mode', () async {
      final records = ready(), host = SdkHost()..reviewed = true;
      final owner = previewOwner(records, host);
      addTearDown(() async {
        owner.dispose();
        await owner.cleanupFuture;
      });
      await owner.load('/sdk');
      await owner.reviewSdk(owner.request!);
      final receipt = owner.result!;
      late Future<void> later;
      records.trigger = InspectedFolderStore.key;
      records.onGet = () {
        later = mode == 'Stop'
            ? owner.stop()
            : owner.previewDiagnostics(receipt);
        throw StateError('private stale getter');
      };
      if (mode == 'Stop') {
        await owner.previewDiagnostics(receipt);
        expect(owner.preparationStopped, isTrue);
        expect(owner.diagnosticsPreview, isNull);
      } else {
        expect(owner.resultCurrent, isFalse);
      }
      await later;
      expect(owner.resultCurrent, isTrue);
      expect(owner.error, isNull);
      if (mode == 'Stop') await owner.previewDiagnostics(receipt);
      expect(owner.diagnosticsPreview, isNotNull);
      expect(owner.store.readBusy, isFalse);
      expect(host.calls, 1);
      expect(host.cancels, 0);
      expect(records.writes, everyElement(isEmpty));
    });
  }

  for (final phase in ['entry', 'first check', 'preparation', 'last check']) {
    test(
      'restoring session inputs after conflict at $phase cannot revive a review',
      () async {
        final records = ready(), host = SdkHost()..reviewed = true;
        final original = records.values[InspectedFolderStore.key]!;
        void changeFolders() => records.values[InspectedFolderStore.key] = '[]';
        var conflict = false;
        final owner = previewOwner(
          records,
          host,
          runner: (job) async {
            if (conflict && phase == 'preparation') changeFolders();
            return runJointDiagnosticsIntentJob(job);
          },
        );
        addTearDown(() async {
          owner.dispose();
          await owner.cleanupFuture;
        });
        await owner.load('/sdk');
        await owner.reviewSdk(owner.request!);
        final result = owner.result!;
        await owner.previewDiagnostics(result);
        expect(owner.diagnosticsPreview, isNotNull);
        conflict = true;
        var checks = 0;
        if (phase == 'entry') changeFolders();
        records.beforeCommit = () {
          checks++;
          if ((checks == 1 && phase == 'first check') ||
              (checks == 2 && phase == 'last check')) {
            changeFolders();
          }
        };
        await owner.previewDiagnostics(result);
        expect(owner.resultCurrent, isFalse);
        expect(owner.diagnosticsPreview, isNull);
        expect(owner.error, contains('could not be confirmed'));
        records.beforeCommit = null;
        records.values[InspectedFolderStore.key] = original;
        expect(owner.resultCurrent, isFalse);
        await owner.previewDiagnostics(result);
        expect(owner.diagnosticsPreview, isNull);
        expect(owner.lastObserved, same(result));
        expect(host.calls, 1);
        expect(owner.store.readBusy, isFalse);
        expect(records.writes, everyElement(isEmpty));
      },
    );
  }

  for (final failedCheck in [1, 2]) {
    testWidgets(
      'failed saved input check $failedCheck replaces preview action with history',
      (tester) async {
        final records = ready(), host = SdkHost()..reviewed = true;
        final owner = previewOwner(records, host);
        await owner.load('/sdk');
        await owner.reviewSdk(owner.request!);
        final result = owner.result!;
        await tester.pumpWidget(
          MaterialApp(
            home: ImportedJointDartSdkReviewScreen(controller: owner),
          ),
        );
        final preview = find.text('Preview diagnostics request');
        await reveal(tester, preview);
        var checks = 0;
        records.beforeCommit = () {
          if (++checks == failedCheck) throw StateError('private conflict');
        };

        await tester.tap(preview);
        await tester.pumpAndSettle();
        await reveal(tester, find.textContaining('Historical SDK observation'));
        expect(preview, findsNothing);
        expect(find.textContaining('private conflict'), findsNothing);
        expect(owner.result, same(result));
        expect(host.calls, 1);
        expect(owner.store.readBusy, isFalse);
        expect(checks, failedCheck);
        await tester.pumpWidget(const SizedBox());
        await owner.cleanupFuture;
      },
    );
  }

  for (final phase in [
    'unchanged',
    'before preparation',
    'after preparation',
    'after display',
    'before recheck',
    'during recheck',
  ]) {
    final initialConflict =
        phase == 'before preparation' || phase == 'after preparation';
    final recheckConflict =
        phase == 'before recheck' || phase == 'during recheck';
    final changed = initialConflict || recheckConflict;
    test(
      'SDK preview rechecks the reopened database with folder list $phase',
      () async {
        SharedPreferences.setMockInitialValues({});
        final prefs = await SharedPreferences.getInstance();
        final dir = await Directory.systemTemp.createTemp('asg-sdk-preview-');
        final file = '${dir.path}/records.db';
        var db = await databaseFactoryIo.openDatabase(file);
        final rows = StoreRef<String, String>('records');
        final metadata = StoreRef<String, int>('metadata');
        Future<Map<String, Object>> snapshot() async => {
          for (final row in await metadata.find(db))
            'metadata/${row.key}': row.value,
          for (final row in await rows.find(db)) row.key: row.value,
        };
        addTearDown(() async {
          await db.close();
          await dir.delete(recursive: true);
        });
        final seed = await StudioDatabase.migrate(db, prefs);
        for (final entry in ready().values.entries) {
          await seed.setString(entry.key, entry.value);
        }
        await db.close();
        db = await databaseFactoryIo.openDatabase(file);
        final current = await StudioDatabase.migrate(db, prefs);
        final other = await StudioDatabase.migrate(db, prefs);
        final r = intent(), host = SdkHost()..reviewed = true;
        var prepared = 0;
        final expected = await snapshot();
        final original = expected[InspectedFolderStore.key]! as String;
        Future<void> replaceFolders() async {
          expect(await snapshot(), expected);
          await other.setString(InspectedFolderStore.key, '[]');
          expect(current.getString(InspectedFolderStore.key), isNot('[]'));
          expected[InspectedFolderStore.key] = '[]';
          expect(await snapshot(), expected);
        }

        final store = ImportedJointDartSdkReviewStore(
          current,
          diagnosticsRunner: (job) async {
            prepared++;
            final intent = runJointDiagnosticsIntentJob(job);
            if (phase == 'after preparation' ||
                (phase == 'during recheck' && prepared == 2)) {
              await replaceFolders();
            }
            return intent;
          },
        );
        final owner = ImportedJointDartSdkReviewController(
          compared: r,
          observation: observed(r),
          store: store,
          host: host,
          comparisonId: () => r.comparisonId,
        );
        addTearDown(() async {
          if (!owner.isDisposed) {
            owner.dispose();
          }
          await owner.cleanupFuture;
        });
        await owner.load('/sdk');
        await owner.reviewSdk(owner.request!);
        final observation = owner.result!;
        if (phase == 'before preparation') {
          await replaceFolders();
        }
        // The synchronous store still has the snapshot read before the dialog.
        expect(owner.resultCurrent, isTrue);

        await owner.previewDiagnostics(observation);
        final shown = owner.diagnosticsPreview;
        expect(shown != null, !initialConflict);
        if (phase == 'unchanged' || recheckConflict) {
          if (phase == 'before recheck') await replaceFolders();
          expect(owner.diagnosticsReview, (preview: shown, details: null));
          await owner.recheckDiagnostics(observation, shown!);
          if (recheckConflict) {
            expect(owner.diagnosticsReview, isNull);
          } else {
            expect(owner.diagnosticsReview!.preview, shown);
            expect(
              owner.diagnosticsReview!.details!.requestDigest,
              shown.digest,
            );
            expect(
              owner.diagnosticsReview!.details!.sdkDigest,
              observation.sdk!.digest,
            );
          }
        }
        final expectedRuns = switch (phase) {
          'before preparation' => 0,
          'unchanged' || 'during recheck' => 2,
          _ => 1,
        };
        if (changed) {
          expect(owner.error, isNotNull);
        }
        expect(owner.result, same(observation));
        expect(store.readBusy, isFalse);
        expect(host.calls, 1);
        expect(await snapshot(), expected);
        expect(prepared, expectedRuns);
        expect(owner.lastObserved, same(observation));
        expect(
          owner.resultCurrent,
          !changed,
          reason: 'A failed durable comparison must mark the prior review historical.',
        );
        if (changed) {
          // Even restoring the old bytes must not revive a withdrawn review.
          await other.setString(InspectedFolderStore.key, original);
          expected[InspectedFolderStore.key] = original;
        } else if (phase == 'after display') {
          // Only the displayed preview witnesses this session's folder change.
          await current.setString(InspectedFolderStore.key, '[]');
          expect(owner.diagnosticsPreview, isNull);
          expect(await snapshot(), {
            ...expected,
            InspectedFolderStore.key: '[]',
          });
          await current.setString(InspectedFolderStore.key, original);
        }
        if (phase != 'unchanged') {
          expect(await snapshot(), expected);
          expect(owner.diagnosticsPreview, isNull);
          expect(owner.resultCurrent, isFalse);
          if (shown != null) {
            await owner.recheckDiagnostics(observation, shown);
            expect(owner.diagnosticsReview, isNull);
          }
          await owner.previewDiagnostics(observation);
          expect(owner.diagnosticsPreview, isNull);
          expect(owner.resultCurrent, isFalse);
          expect(owner.lastObserved, same(observation));
          expect(prepared, expectedRuns);
          expect(host.calls, 1);
          expect(store.readBusy, isFalse);
        }
        owner.dispose();
        await owner.cleanupFuture;
        await db.close();
        db = await databaseFactoryIo.openDatabase(file);
        await StudioDatabase.migrate(db, prefs);
        expect(await snapshot(), expected);
      },
    );
  }

  test(
    'failed selection cannot revive the saved SDK review on retry',
    () async {
      final records = ready(), host = SdkHost()..reviewed = true;
      final request = intent();
      var reject = false;
      final store = ImportedJointDartSdkReviewStore(
        records,
        selectionRunner: (job) async {
          if (reject) {
            throw const FormatException('private selection fixture');
          }
          return runJointComparisonSelectionJob(job);
        },
      );
      final owner = ImportedJointDartSdkReviewController(
        compared: request,
        observation: observed(request),
        store: store,
        host: host,
        comparisonId: () => request.comparisonId,
      );
      addTearDown(() async {
        owner.dispose();
        await owner.cleanupFuture;
      });
      await owner.load('/sdk');
      await owner.reviewSdk(owner.request!);
      final receipt = owner.result!;
      expect(owner.resultCurrent, isTrue);
      reject = true;
      await owner.previewDiagnostics(receipt);
      expect(owner.error, contains('could not be confirmed'));
      expect(owner.error, isNot(contains('private')));
      expect(owner.resultCurrent, isFalse);
      expect(owner.lastObserved, same(receipt));
      expect(store.readBusy, isFalse);
      reject = false;
      await owner.previewDiagnostics(receipt);
      expect(owner.diagnosticsPreview, isNull);
      expect(owner.resultCurrent, isFalse);
      expect(host.calls, 1);
      expect(records.writes, everyElement(isEmpty));
    },
  );

  for (final phase in [
    'before entry',
    'busy notification',
    'changed inputs',
    'Stop',
  ]) {
    test('checked preview recheck with foreign worker at $phase', () async {
      final records = ready(), host = SdkHost()..reviewed = true;
      var runs = 0;
      final owner = previewOwner(
        records,
        host,
        runner: (job) async {
          runs++;
          return runJointDiagnosticsIntentJob(job);
        },
      );
      addTearDown(() async {
        owner.dispose();
        await owner.cleanupFuture;
      });
      await owner.load('/sdk');
      await owner.reviewSdk(owner.request!);
      final receipt = owner.result!;
      await owner.previewDiagnostics(receipt);
      final shown = owner.diagnosticsPreview!;
      await owner.recheckDiagnostics(receipt, shown);
      await owner.reviewFileChanges(receipt, shown);
      final checked = owner.diagnosticsReview!, file = owner.fileReview!;
      final writes = records.writes.length, prepared = runs;
      final folders = records.values[InspectedFolderStore.key]!;
      late Object foreign;
      void onBusy() {
        if (!owner.busy) return;
        owner.removeListener(onBusy);
        foreign = owner.store.acquire();
        if (phase == 'changed inputs') {
          records.values[InspectedFolderStore.key] = '[]';
        }
        if (phase == 'Stop') unawaited(owner.stop());
      }

      if (phase == 'before entry') {
        foreign = owner.store.acquire();
      } else {
        owner.addListener(onBusy);
      }
      try {
        await owner.recheckDiagnostics(receipt, shown);
        owner.store.requireLease(foreign);
        expect(records.writes, hasLength(writes));
        expect(runs, prepared);
      } finally {
        owner.store.release(foreign);
      }
      // Restoring bytes must not revive a conflict witnessed by the recheck.
      records.values[InspectedFolderStore.key] = folders;
      expect(owner.result, same(receipt));
      expect(owner.resultCurrent, phase != 'changed inputs');
      expect(owner.preparationStopped, phase == 'Stop');
      if (phase == 'changed inputs' || phase == 'Stop') {
        expect(owner.diagnosticsReview, isNull);
        expect(owner.fileReview, isNull);
      } else {
        expect(owner.diagnosticsReview, checked);
        expect(owner.fileReview, file);
        await owner.recheckDiagnostics(receipt, shown);
        expect(runs, prepared + 1);
        expect(owner.diagnosticsReview, checked);
        expect(owner.error, isNull);
      }
      expect(owner.store.readBusy, isFalse);
      expect(host.calls, 1);
      expect(host.cancels, 0);
      expect(records.writes, everyElement(isEmpty));
    });
  }

  for (final mode in ['Stop', 'foreign lease', 'codec error', 'wrong run']) {
    test(
      'preview $mode preserves the current SDK observation and allows retry',
      () async {
        final records = ready(), host = SdkHost()..reviewed = true;
        var first = true;
        final owner = previewOwner(
          records,
          host,
          runner: (job) async {
            if (first && mode == 'codec error') {
              throw StateError('private codec fixture');
            }
            return runJointDiagnosticsIntentJob(
              first && mode == 'wrong run'
                  ? (receipt: job.receipt, review: job.review, runId: 'c' * 32)
                  : job,
            );
          },
        );
        addTearDown(() async {
          owner.dispose();
          await owner.cleanupFuture;
        });
        await owner.load('/sdk');
        await owner.reviewSdk(owner.request!);
        final receipt = owner.result!;
        if (mode == 'Stop') {
          records.beforeCommit = () {
            unawaited(owner.stop());
          };
        }
        final lease = mode == 'foreign lease' ? owner.store.acquire() : null;
        await owner.previewDiagnostics(receipt);
        if (lease != null) {
          owner.store.requireLease(lease);
          owner.store.release(lease);
        }
        expect(owner.resultCurrent, isTrue);
        expect(owner.result, same(receipt));
        expect(owner.diagnosticsPreview, isNull);
        expect(owner.error, isNot(contains('private')));
        records.beforeCommit = null;
        first = false;
        await owner.previewDiagnostics(receipt);
        expect(owner.diagnosticsPreview, isNotNull);
        expect(host.calls, 1);
        expect(host.cancels, 0);
        expect(records.writes, everyElement(isEmpty));
      },
    );
  }
}

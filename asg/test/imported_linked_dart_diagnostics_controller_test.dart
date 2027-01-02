// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';

import 'dart:convert';

import 'saved_linked_dart_observation_store_test.dart'
    show SavingRecords, linkedSavedFixture;

import 'package:asg/services/saved_linked_dart_observation_store.dart';
import 'package:asg/services/imported_linked_dart_diagnostics_store.dart';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/foundation.dart' show FlutterError;
import 'package:asg/controllers/imported_linked_dart_diagnostics_controller.dart';
import 'package:asg/models/imported_linked_dart_diagnostics.dart';
import 'package:asg/services/imported_linked_dart_diagnostics_host.dart';
import 'package:asg/services/record_storage.dart'
    show CopyReviewStorage, SourceReadScope;
import 'package:asg/services/inspected_folder_store.dart';
import 'package:asg/services/imported_linked_commit_edit_comparison_store.dart';

import 'imported_linked_dart_diagnostics_test.dart'
    show Fixture, reviewData, diagnosticsData;
import 'imported_linked_dart_diagnostics_store_test.dart'
    show storeFor, recordsForDiagnosticFixture;
import 'imported_linked_commit_edit_comparison_store_test.dart'
    show Records, ready;

class Host implements ImportedLinkedDartDiagnosticsHost {
  @override
  bool supported = true;
  @override
  bool analysisSupported = true;
  @override
  bool cleanupConfirmed = true;
  int reviews = 0, analyses = 0, cancels = 0, recoveries = 0, disposals = 0;
  bool confirmsRecovery = true;
  Future<ImportedLinkedDartSdkReviewObservation> Function(
    ImportedLinkedDartSdkReviewRequest,
  )?
  review;
  Future<ImportedLinkedDartDiagnosticsObservation> Function(
    ImportedLinkedDartDiagnosticsRequest,
  )?
  analysis;
  Future<void> Function()? cancelling, recovering, disposing;
  @override
  Future<ImportedLinkedDartSdkReviewObservation> reviewSdk(
    ImportedLinkedDartSdkReviewRequest r,
  ) async {
    reviews++;
    return await (review?.call(r) ?? Future.value(reviewed(r)));
  }

  @override
  Future<ImportedLinkedDartDiagnosticsObservation> diagnose(
    ImportedLinkedDartDiagnosticsRequest r,
  ) async {
    analyses++;
    return await (analysis?.call(r) ?? Future.value(analyzed(r)));
  }

  @override
  Future<void> cancel() async {
    cancels++;
    await cancelling?.call();
  }

  @override
  Future<void> recover() async {
    recoveries++;
    await recovering?.call();
    cleanupConfirmed = confirmsRecovery;
  }

  @override
  Future<void> dispose() async {
    disposals++;
    await disposing?.call();
  }
}

ImportedLinkedDartSdkReviewObservation reviewed(
  ImportedLinkedDartSdkReviewRequest r, {
  String? reason,
}) {
  final data = reviewData(r);
  if (reason != null) {
    data['status'] = 'refused';
    data['reason'] = reason;
    for (final k in [
      'sdk_identity',
      'descriptor_peak',
      'read_bytes',
      'metadata_bytes',
    ]) {
      data[k] = null;
    }
  }
  return ImportedLinkedDartSdkReviewObservation.fromJson(
    jsonEncode(data),
    request: r,
  );
}

ImportedLinkedDartDiagnosticsObservation analyzed(
  ImportedLinkedDartDiagnosticsRequest r, {
  String? reason,
}) {
  final data = diagnosticsData(r);
  if (reason != null) {
    data['status'] = reason == 'stopped' ? 'stopped' : 'unavailable';
    data['reason'] = reason;
    data['protocol_version'] = null;
  }
  return ImportedLinkedDartDiagnosticsObservation.fromJson(
    jsonEncode(data),
    request: r,
  );
}

ImportedLinkedDartDiagnosticsController controller(
  Records records,
  Host host, {
  Fixture? fixture,
}) {
  final f = fixture ?? Fixture();
  var review = 0, run = 100;
  return ImportedLinkedDartDiagnosticsController(
    compared: f.compared,
    observation: f.observed,
    store: storeFor(records),
    host: host,
    reviewId: () => (++review).toRadixString(16).padLeft(32, '0'),
    runId: () => (++run).toRadixString(16).padLeft(32, '0'),
  );
}

Future<void> until(bool Function() check) async {
  for (var i = 0; i < 1000 && !check(); i++) {
    await Future<void>.delayed(Duration.zero);
  }
  expect(check(), true);
}

Future<void> sdkReady(ImportedLinkedDartDiagnosticsController c) async {
  await c.load();
  final r = await c.prepareSdkReview('/installed/dart-sdk');
  expect(r, isNotNull);
  await c.reviewSdk(r!);
}

Future<void> close(ImportedLinkedDartDiagnosticsController c) async {
  c.dispose();
  await c.cleanupFuture;
}

class _RefreshingRecords extends Records implements CopyReviewStorage {
  final entered = Completer<(String, bool)>();
  final gate = Completer<void>();

  @override
  Future<void> refreshEditComparison(String root, {required bool linked}) {
    entered.complete((root, linked));
    return gate.future;
  }
}

class TrackedCleanupStore extends ImportedLinkedDartDiagnosticsStore {
  TrackedCleanupStore(super.records);
  Object? acquired;
  @override
  Object acquire() => acquired = super.acquire();
}

class _DatabaseSnapshot extends Records implements SourceReadScope {
  _DatabaseSnapshot(this.sourceReadScope);
  @override
  final Object sourceReadScope;
}

void main() {
  test('peer waits for cancellation after a stopped SDK review', () async {
    final scope = Object(), gate = Completer<void>();
    final first = _DatabaseSnapshot(scope)..values.addAll(ready().values);
    final second = _DatabaseSnapshot(scope)..values.addAll(first.values);
    final peer = storeFor(second);
    final frame = Completer<ImportedLinkedDartSdkReviewObservation>();
    final host = Host()
      ..review = ((_) => frame.future)
      ..cancelling = (() => gate.future);
    final owner = controller(first, host);
    addTearDown(() => close(owner));
    await owner.load();
    final request = (await owner.prepareSdkReview('/sdk'))!;
    final pending = owner.reviewSdk(request);
    await until(() => host.reviews == 1);
    final stopping = owner.stop();
    try {
      frame.complete(reviewed(request));
      await pending;
      expect(peer.acquire, throwsStateError);
    } finally {
      gate.complete();
      await stopping;
    }
    final lease = peer.acquire();
    peer.release(lease);
  });
  test('peer cannot acquire while diagnostics disposes', () async {
    final scope = Object(), gate = Completer<void>();
    final first = _DatabaseSnapshot(scope)..values.addAll(ready().values);
    final second = _DatabaseSnapshot(scope)..values.addAll(first.values);
    final peer = storeFor(second);
    final host = Host()..disposing = (() => gate.future);
    final owner = controller(first, host);
    await owner.load();
    owner.dispose();
    try {
      expect(storeFor(first).readBusy, isTrue);
      expect(peer.acquire, throwsStateError);
    } finally {
      gate.complete();
      await owner.cleanupFuture;
    }
    final lease = peer.acquire();
    peer.release(lease);
  });

  for (final action in ['Stop', 'dispose', 'storage failure']) {
    test('$action during receipt refresh prevents SDK selection', () async {
      final fixture = Fixture(), host = Host();
      final records = _RefreshingRecords()..values.addAll(ready().values);
      var selections = 0;
      final store = storeFor(
        records,
        runner: (job) async {
          selections++;
          return runLinkedComparisonSelectionJob(job);
        },
      );
      final owner = ImportedLinkedDartDiagnosticsController(
        compared: fixture.compared,
        observation: fixture.observed,
        store: store,
        host: host,
      );
      final loading = owner.load();
      expect(await records.entered.future, (fixture.compared.root, true));
      expect(store.readBusy, isTrue);
      if (action == 'Stop') await owner.stop();
      if (action == 'dispose') owner.dispose();
      expect(store.readBusy, isTrue);
      if (action == 'storage failure') {
        records.gate.completeError(StateError('Cannot read receipts'));
      } else {
        records.gate.complete();
      }
      await loading;
      await owner.cleanupFuture;
      expect(store.readBusy, isFalse);
      expect(owner.canPrepareSdkReview, isFalse);
      if (action != 'dispose') expect(owner.error, isNotNull);
      expect((selections, host.reviews, host.analyses), (0, 0, 0));
      expect(records.writes, isEmpty);
      if (action != 'dispose') await close(owner);
    });
  }

  test(
    'saved history is readable while a different worker owns the comparison',
    () async {
      final records = ready(), host = Host();
      final saved = linkedSavedFixture(status: 'issues');
      records.values[SavedLinkedDartObservationStore.key(saved.root)] =
          saved.recordJson;
      final other = storeFor(records);
      final lease = other.acquire();
      final c = controller(records, host);
      try {
        await c.load();
        expect(c.workerBlocked, isTrue);
        expect(c.savedObservation?.recordJson, saved.recordJson);
        expect(c.canPrepareSdkReview, isFalse);
        expect(c.canDiagnose, isFalse);
        expect(host.reviews, 0);
        expect(host.analyses, 0);
        other.requireLease(lease);
      } finally {
        other.release(lease);
        await close(c);
      }
    },
  );

  test('retained original cleanup waits every frame and notifies only live requester', () async {
    final records = ready(), host = Host(), nextHost = Host();
    final frame = Completer<ImportedLinkedDartSdkReviewObservation>();
    final disposal = Completer<void>();
    host.review = (_) => frame.future;
    host.disposing = () async {
      await disposal.future;
      throw StateError('Uncertain disposal');
    };
    final old = controller(records, host), next = controller(records, nextHost);
    final before = Map.of(records.values);
    var oldUpdates = 0, nextUpdates = 0;
    old.addListener(() => oldUpdates++);
    next.addListener(() => nextUpdates++);
    await old.load();
    final scope = (await old.prepareSdkReview('/sdk'))!;
    final pending = old.reviewSdk(scope);
    await until(() => host.reviews == 1);
    old.dispose();
    final atDisposal = oldUpdates;
    await next.load();
    expect(next.hasRetainedCleanup, true);
    expect(next.canRecoverRetainedCleanup, false);
    await next.recoverRetainedCleanup();
    expect(host.recoveries, 0);
    disposal.complete();
    await old.cleanupFuture;
    expect(next.canRecoverRetainedCleanup, false);
    final updatesBeforeFrame = nextUpdates;
    frame.complete(reviewed(scope, reason: 'cleanup_uncertain'));
    await pending;
    expect(nextUpdates, greaterThan(updatesBeforeFrame));
    expect(next.canRecoverRetainedCleanup, true);
    expect(oldUpdates, atDisposal);
    await next.recoverRetainedCleanup();
    expect(host.recoveries, 1);
    expect(nextHost.recoveries, 0);
    expect(next.store.readBusy, false);
    expect(next.sdkReviewCurrent, false);
    expect(next.canDiagnose, false);
    expect(next.hasRetainedCleanup, false);
    expect(records.values, before);
    await close(next);
  });
  test('retained cleanup waits an original cancellation frame after disposal and work settle', () async {
    final records = ready(), host = Host();
    final frame = Completer<ImportedLinkedDartSdkReviewObservation>();
    final cancellation = Completer<void>();
    host.review = (_) => frame.future;
    host.cancelling = () => cancellation.future;
    final old = controller(records, host), next = controller(records, Host());
    await old.load();
    final scope = (await old.prepareSdkReview('/sdk'))!;
    final pending = old.reviewSdk(scope);
    await until(() => host.reviews == 1);
    final stop = old.stop();
    await until(() => host.cancels == 1);
    old.dispose();
    await old.cleanupFuture;
    frame.complete(reviewed(scope, reason: 'cleanup_uncertain'));
    await pending;
    expect(next.canRecoverRetainedCleanup, false);
    await next.recoverRetainedCleanup();
    expect(host.recoveries, 0);
    cancellation.complete();
    await stop;
    expect(next.canRecoverRetainedCleanup, true);
    await next.recoverRetainedCleanup();
    expect(host.recoveries, 1);
    expect(next.store.readBusy, false);
    await close(next);
  });
  test('retained cleanup failure retries original host and refuses other store identity', () async {
    final records = ready(),
        host = Host()
          ..disposing = () async {
            throw StateError('Uncertain');
          };
    final old = controller(records, host), nextHost = Host();
    await old.load();
    old.dispose();
    await old.cleanupFuture;
    final next = controller(records, nextHost),
        other = controller(ready(), Host());
    expect(next.canRecoverRetainedCleanup, true);
    expect(other.hasRetainedCleanup, false);
    final foreignScope = controller(
      records,
      Host(),
      fixture: Fixture(editDestination: '/foreign-output'),
    );
    expect(foreignScope.hasRetainedCleanup, false);
    await foreignScope.recoverRetainedCleanup();
    await close(foreignScope);
    await other.recoverRetainedCleanup();
    host.recovering = () async {
      throw StateError('PRIVATE_RECOVERY');
    };
    await next.recoverRetainedCleanup();
    expect(next.store.readBusy, true);
    expect(next.canRecoverRetainedCleanup, true);
    expect(next.error, isNot(contains('PRIVATE_RECOVERY')));
    host.recovering = null;
    host.confirmsRecovery = false;
    await next.recoverRetainedCleanup();
    expect(next.store.readBusy, true);
    expect(next.canRecoverRetainedCleanup, true);
    host.confirmsRecovery = true;
    await next.recoverRetainedCleanup();
    expect(host.recoveries, 3);
    expect(nextHost.recoveries, 0);
    expect(next.store.readBusy, false);
    await close(next);
    await close(other);
  });
  for (final disposeRequester in [false, true]) {
    test(
      'retained cleanup serializes requesters and survives requester withdrawal dispose=$disposeRequester',
      () async {
        final records = ready(),
            host = Host()
              ..disposing = () async {
                throw StateError('Uncertain');
              };
        final old = controller(records, host);
        await old.load();
        old.dispose();
        await old.cleanupFuture;
        final aHost = Host(), bHost = Host();
        final a = controller(records, aHost), b = controller(records, bHost);
        final gate = Completer<void>();
        host.recovering = () => gate.future;
        final pending = a.recoverRetainedCleanup();
        await until(() => host.recoveries == 1);
        expect(b.canRecoverRetainedCleanup, false);
        await b.recoverRetainedCleanup();
        var notifications = 0;
        a.addListener(() => notifications++);
        if (disposeRequester) {
          a.dispose();
          await a.cleanupFuture;
        } else {
          await a.stop();
        }
        final afterWithdrawal = notifications;
        expect(b.store.readBusy, true);
        gate.complete();
        await pending;
        expect(host.recoveries, 1);
        expect(
          aHost.recoveries + bHost.recoveries + aHost.cancels + bHost.cancels,
          0,
        );
        expect(b.store.readBusy, false);
        expect(b.canDiagnose, false);
        if (disposeRequester) {
          expect(notifications, afterWithdrawal);
        } else {
          await close(a);
        }
        await close(b);
      },
    );
  }
  test('retained cleanup refuses lost actual lease proof without affecting its replacement', () async {
    final records = ready(),
        fixture = Fixture(),
        host = Host()
          ..disposing = () async {
            throw StateError('Uncertain');
          };
    final tracked = TrackedCleanupStore(records);
    final old = ImportedLinkedDartDiagnosticsController(
      compared: fixture.compared,
      observation: fixture.observed,
      store: tracked,
      host: host,
    );
    await old.load();
    old.dispose();
    await old.cleanupFuture;
    final actual = tracked.acquired!;
    // Explicit reconciliation of this disposable test lease only. No native work.
    tracked.release(actual);
    final replacement = storeFor(records),
        replacementLease = replacement.acquire();
    final next = controller(records, Host());
    expect(next.hasRetainedCleanup, false);
    await next.recoverRetainedCleanup();
    expect(host.recoveries, 0);
    replacement.requireLease(replacementLease);
    expect(replacement.readBusy, true);
    replacement.release(replacementLease);
    await close(next);
  });
  test(
    'living owner and unrelated source lease never offer retained recovery',
    () async {
      final records = ready(), host = Host(), c = controller(records, Host());
      final source = storeFor(records), token = source.acquire();
      expect(c.hasRetainedCleanup, false);
      await c.recoverRetainedCleanup();
      expect(host.recoveries, 0);
      source.requireLease(token);
      source.release(token);
      final live = controller(records, host);
      await live.load();
      final gate = Completer<ImportedLinkedDartSdkReviewObservation>();
      host.review = (_) => gate.future;
      final scope = (await live.prepareSdkReview('/sdk'))!;
      final pending = live.reviewSdk(scope);
      await until(() => host.reviews == 1);
      expect(live.store.readBusy, true);
      expect(c.hasRetainedCleanup, false);
      await c.recoverRetainedCleanup();
      expect(host.recoveries, 0);
      gate.complete(reviewed(scope));
      await pending;
      await close(live);
      await close(c);
    },
  );
  test(
    'busy or stale captured scope cannot change or revive consent',
    () async {
      final fixture = Fixture(capturedSupport: true), host = Host();
      final records = recordsForDiagnosticFixture(fixture);
      final c = controller(records, host, fixture: fixture);
      await c.load();
      c.setIncludeCapturedSupport(true);
      final review = await c.prepareSdkReview('/installed/dart-sdk');
      final gate = Completer<ImportedLinkedDartSdkReviewObservation>();
      host.review = (_) => gate.future;
      final running = c.reviewSdk(review!);
      await until(() => host.reviews == 1);
      c.setIncludeCapturedSupport(false);
      expect(c.includeCapturedSupport, true);
      gate.complete(reviewed(review));
      await running;
      final captured = c.diagnosticRequest!;
      expect(captured.supportManifest, isNotNull);
      records.values[InspectedFolderStore.key] = '[]';
      c.setIncludeCapturedSupport(false);
      expect(c.includeCapturedSupport, true);
      expect(c.canDiagnose, false);
      await c.diagnose(captured);
      expect(host.analyses, 0);
      await close(c);
    },
  );

  test('captured scope changes revoke exact consent and preserve completed history', () async {
    final f = Fixture(capturedSupport: true), host = Host();
    final c = controller(recordsForDiagnosticFixture(f), host, fixture: f);
    await sdkReady(c);
    expect(c.canIncludeCapturedSupport, true);
    final plain = c.diagnosticRequest!;
    await c.diagnose(plain);
    final historical = c.lastObserved;
    c.setIncludeCapturedSupport(true);
    expect(c.includeCapturedSupport, true);
    expect(c.diagnosticRequest, isNull);
    expect(c.sdkReviewCurrent, false);
    expect(c.resultCurrent, false);
    expect(identical(c.lastObserved, historical), true);
    final review = await c.prepareSdkReview('/installed/dart-sdk');
    await c.reviewSdk(review!);
    final captured = c.diagnosticRequest!;
    expect(captured.supportManifest!.files.single.path, 'lib/helper.dart');
    expect(
      captured.supportManifest!.recordJson,
      c.capturedSupportManifest!.recordJson,
    );
    c.setIncludeCapturedSupport(false);
    expect(c.diagnosticRequest, isNull);
    expect(identical(c.lastObserved, historical), true);
    await c.diagnose(captured);
    expect(host.analyses, 1);
    await close(c);
  });

  test(
    'unavailable captured peers cannot widen default linked consent',
    () async {
      final c = controller(ready(), Host());
      await sdkReady(c);
      final request = c.diagnosticRequest;
      expect(request, isNotNull);
      expect(c.includeCapturedSupport, false);
      expect(c.canIncludeCapturedSupport, false);
      c.setIncludeCapturedSupport(true);
      expect(c.includeCapturedSupport, false);
      expect(identical(c.diagnosticRequest, request), true);
      expect(request!.supportManifest, isNull);
      c.dispose();
      await c.cleanupFuture;
    },
  );

  for (final action in ['retry', 'withdraw', 'Stop', 'dispose']) {
    test(
      '$action during failed save input verification preserves ownership',
      () async {
        final records = SavingRecords()..values.addAll(ready().values);
        final fixture = Fixture(), host = Host();
        final entered = Completer<void>(), resume = Completer<void>();
        var checking = false;
        final store = storeFor(
          records,
          runner: (job) async {
            if (checking) {
              entered.complete();
              await resume.future;
            }
            return runLinkedComparisonSelectionJob(job);
          },
        );
        final owner = ImportedLinkedDartDiagnosticsController(
          compared: fixture.compared,
          observation: fixture.observed,
          store: store,
          host: host,
        );
        await sdkReady(owner);
        await owner.diagnose(owner.diagnosticRequest!);
        final result = owner.result!;
        final selection = (await owner.prepareObservationSave())!;
        records.beforeUpdate = () async {
          checking = true;
          throw StateError('Transient write failure');
        };
        final pending = owner.saveObservation(selection, consent: true);
        await entered.future;
        expect(store.readBusy, isTrue);
        expect(owner.busy, isTrue);
        expect(await owner.saveObservation(selection, consent: true), isFalse);
        if (action == 'withdraw') owner.withdrawObservationSave();
        if (action == 'Stop') await owner.stop();
        if (action == 'dispose') {
          owner.dispose();
          await owner.cleanupFuture;
        }
        expect(store.readBusy, isTrue);
        checking = false;
        resume.complete();
        expect(await pending, isFalse);
        expect(store.readBusy, isFalse);
        expect(records.saves, 0);
        expect(owner.result, same(result));
        expect((host.reviews, host.analyses), (1, 1));
        records.beforeUpdate = null;
        if (action == 'retry') {
          expect(owner.resultCurrent, isTrue);
          expect(owner.saveError, contains('Save could not be confirmed'));
          expect(await owner.saveObservation(selection, consent: true), isTrue);
          expect(records.saves, 1);
        } else {
          if (action == 'withdraw') {
            expect(owner.saveError, contains('withdrawn'));
            expect(owner.resultCurrent, isTrue);
          }
          if (action == 'Stop') expect(owner.resultCurrent, isFalse);
          expect(
            await owner.saveObservation(selection, consent: true),
            isFalse,
          );
          expect(records.saves, 0);
        }
        if (action != 'dispose') await close(owner);
      },
    );
  }

  for (final afterCommit in [false, true]) {
    test(
      'dispose during linked save releases idle cleanup lease afterCommit=$afterCommit',
      () async {
        final records = SavingRecords()..values.addAll(ready().values),
            host = Host();
        final c = controller(records, host);
        await sdkReady(c);
        await c.diagnose(c.diagnosticRequest!);
        final selected = await c.prepareObservationSave(),
            entered = Completer<void>(),
            gate = Completer<void>();
        Future<void> pause() async {
          entered.complete();
          await gate.future;
        }

        if (afterCommit) {
          records.afterUpdate = pause;
        } else {
          records.beforeUpdate = pause;
        }
        final saving = c.saveObservation(selected!, consent: true);
        await entered.future;
        c.dispose();
        await c.cleanupFuture;
        gate.complete();
        expect(await saving, false);
        expect(c.store.readBusy, false);
        expect(records.saves, afterCommit ? 1 : 0);
        final next = controller(records, Host());
        await next.load();
        expect(next.savedObservation != null, afterCommit);
        expect(next.canDiagnose, false);
        await close(next);
      },
    );
  }

  test('history saving requires separate consent and cold reload restores no authority', () async {
    final records = SavingRecords()..values.addAll(ready().values);
    final host = Host(), c = controller(records, Host());
    await sdkReady(c);
    await c.diagnose(c.diagnosticRequest!);
    final before = Map.of(records.values);
    final selected = await c.prepareObservationSave();
    expect(selected, isNotNull);
    expect(records.values, before);
    expect(await c.saveObservation(selected!, consent: false), false);
    expect(records.values, before);
    final next = await c.prepareObservationSave();
    expect(await c.saveObservation(next!, consent: true), true);
    final saved = c.savedObservation!;
    expect(records.saves, 1);
    await close(c);
    final reopened = controller(records, host);
    await reopened.load();
    expect(reopened.savedObservation!.recordJson, saved.recordJson);
    expect(reopened.canDiagnose, false);
    expect(reopened.sdkReviewCurrent, false);
    expect(host.reviews, 0);
    expect(host.analyses, 0);
    records.values[InspectedFolderStore.key] = '[]';
    await reopened.load();
    expect(reopened.savedObservation!.recordJson, saved.recordJson);
    await close(reopened);
  });
  test('save withdrawal at notification and corrupt history preserve diagnostic result', () async {
    final records = SavingRecords()..values.addAll(ready().values);
    final c = controller(records, Host());
    await sdkReady(c);
    await c.diagnose(c.diagnosticRequest!);
    final selected = await c.prepareObservationSave();
    c.addListener(() {
      if (c.saving) c.withdrawObservationSave();
    });
    expect(await c.saveObservation(selected!, consent: true), false);
    expect(records.saves, 0);
    expect(c.result!.completed, true);
    records.values[SavedLinkedDartObservationStore.key(c.compared.root)] =
        'corrupt';
    await c.reloadSavedObservation();
    expect(c.savedHistoryError, isNotNull);
    expect(c.canPrepareSave, false);
    expect(c.result!.completed, true);
    await close(c);
  });

  test(
    'folder edit during history reload revokes the current SDK selection',
    () async {
      final records = ready(), host = Host(), c = controller(records, host);
      addTearDown(c.dispose);
      await c.load();
      await sdkReady(c);
      final old = c.diagnosticRequest!;
      final reload = c.reloadSavedObservation();
      expect(c.busy, isTrue);
      c.clearReview();
      await reload;
      expect(c.sdkReviewCurrent, isFalse);
      expect(c.diagnosticRequest, isNull);
      expect(c.canDiagnose, isFalse);
      await c.diagnose(old);
      expect(host.analyses, 0);
      expect(c.canPrepareSdkReview, isTrue);
    },
  );

  test('load prepare and dialog cancellation perform no SDK IO; exact review and diagnostic are single-use', () async {
    final records = ready(),
        host = Host(),
        c = controller(records, host),
        before = Map.of(records.values);
    await c.load();
    final old = await c.prepareSdkReview('/installed/dart-sdk');
    expect(host.reviews, 0);
    expect(host.analyses, 0);
    c.clearReview();
    await c.reviewSdk(old!);
    expect(host.reviews, 0);
    final r = await c.prepareSdkReview('/installed/dart-sdk');
    await c.reviewSdk(r!);
    expect(c.sdkReviewCurrent, true);
    final d = c.diagnosticRequest!;
    await c.diagnose(d);
    expect(c.resultCurrent, true);
    expect(c.lastObserved, c.result);
    await c.diagnose(d);
    await c.reviewSdk(r);
    expect(host.reviews, 1);
    expect(host.analyses, 1);
    expect(records.values, before);
    expect(records.writes, everyElement(isEmpty));
    await close(c);
  });
  test(
    'equal-wire reprepare and reload revoke stale dialog object identities',
    () async {
      final host = Host(), c = controller(ready(), host);
      await c.load();
      final old = await c.prepareSdkReview('/installed/dart-sdk');
      await c.load();
      await c.prepareSdkReview('/installed/dart-sdk');
      await c.reviewSdk(old!);
      expect(host.reviews, 0);
      await close(c);
    },
  );
  test(
    'unsupported SDK and analysis-disabled hosts never dispatch native methods',
    () async {
      final unsupported = Host()..supported = false,
          c = controller(ready(), unsupported);
      await c.load();
      expect(await c.prepareSdkReview('/sdk'), isNull);
      expect(unsupported.reviews, 0);
      await close(c);
      final host = Host()..analysisSupported = false,
          other = controller(ready(), host);
      await sdkReady(other);
      expect(other.diagnosticRequest, isNull);
      expect(other.sdkReviewCurrent, true);
      expect(other.canDiagnose, false);
      await other.diagnose(Fixture().diagnostics());
      expect(host.analyses, 0);
      await close(other);
    },
  );
  test('disabled analysis preserves completed history and consumes the pending scope', () async {
    final records = SavingRecords()..values.addAll(ready().values);
    final host = Host(), c = controller(records, host);
    await sdkReady(c);
    await c.diagnose(c.diagnosticRequest!);
    final completed = c.lastObserved!;
    final selected = (await c.prepareObservationSave())!;
    expect(await c.saveObservation(selected, consent: true), true);
    final saved = c.savedObservation!.recordJson;
    final fresh = (await c.prepareSdkReview('/installed/dart-sdk'))!;
    await c.reviewSdk(fresh);
    final pending = c.diagnosticRequest!;
    final before = Map.of(records.values);
    host.analysisSupported = false;
    await c.diagnose(pending);
    expect(host.analyses, 1);
    expect(c.diagnosticRequest, isNull);
    expect(c.resultCurrent, false);
    expect(c.lastObserved, same(completed));
    expect(c.savedObservation!.recordJson, saved);
    expect(records.values, before);
    expect(records.saves, 1);
    host.analysisSupported = true;
    await c.diagnose(pending);
    expect(host.analyses, 1);
    expect(records.values, before);
    await close(c);
    final disabled = Host()..analysisSupported = false;
    final reopened = controller(records, disabled);
    await reopened.load();
    expect(reopened.savedObservation!.recordJson, saved);
    expect(reopened.canDiagnose, false);
    expect(disabled.reviews, 0);
    expect(disabled.analyses, 0);
    expect(records.values, before);
    await close(reopened);
  });

  test(
    'durable mutations before and during SDK read discard current facts',
    () async {
      final records = ready(), host = Host(), c = controller(records, host);
      await c.load();
      final r = await c.prepareSdkReview('/sdk');
      records.values[InspectedFolderStore.key] = '[]';
      await c.reviewSdk(r!);
      expect(host.reviews, 0);
      await close(c);
      final next = ready(),
          gate = Completer<ImportedLinkedDartSdkReviewObservation>(),
          h = Host()..review = (r) => gate.future,
          other = controller(next, h);
      await other.load();
      final scope = (await other.prepareSdkReview('/sdk'))!;
      final pending = other.reviewSdk(scope);
      await until(() => h.reviews == 1);
      next.values[InspectedFolderStore.key] = '[]';
      gate.complete(reviewed(scope));
      await pending;
      expect(other.sdkReviewCurrent, false);
      expect(other.diagnosticRequest, isNull);
      expect(other.lastSdkReview, isNull);
      expect(other.store.readBusy, false);
      await close(other);
    },
  );
  test('SDK refusal and later diagnostic failure preserve last successful history without current authority', () async {
    final host = Host(), c = controller(ready(), host);
    await sdkReady(c);
    final sdk = c.lastSdkReview;
    await c.diagnose(c.diagnosticRequest!);
    final previous = c.lastObserved;
    host.review = (r) async => reviewed(r, reason: 'unsupported_sdk');
    final fresh = (await c.prepareSdkReview('/installed/dart-sdk'))!;
    await c.reviewSdk(fresh);
    expect(c.sdkReviewCurrent, false);
    expect(c.lastSdkReview, sdk);
    expect(c.lastObserved, previous);
    expect(c.resultCurrent, false);
    expect(c.diagnosticRequest, isNull);
    host.review = null;
    await c.prepareSdkReview('/installed/dart-sdk');
    await c.reviewSdk(c.preparedSdkRequest!);
    host.analysis = (r) async => analyzed(r, reason: 'protocol');
    await c.diagnose(c.diagnosticRequest!);
    expect(c.result!.completed, false);
    expect(c.lastObserved, previous);
    await close(c);
  });
  test('Stop consumes intent and late SDK completion cannot publish or release during pending cancel', () async {
    final gate = Completer<ImportedLinkedDartSdkReviewObservation>(),
        cancel = Completer<void>(),
        host = Host()
          ..review = ((r) => gate.future)
          ..cancelling = () => cancel.future;
    final c = controller(ready(), host);
    await c.load();
    final r = (await c.prepareSdkReview('/sdk'))!;
    final pending = c.reviewSdk(r);
    await until(() => host.reviews == 1);
    final stopping = c.stop();
    gate.complete(reviewed(r));
    await pending;
    expect(c.store.readBusy, true);
    expect(c.diagnosticRequest, isNull);
    expect(c.lastSdkReview, isNull);
    cancel.complete();
    await stopping;
    expect(c.store.readBusy, false);
    await close(c);
  });
  test('cleanup receipt latches ownership despite host flag; explicit recovery reloads fresh state', () async {
    final host = Host()
          ..review = (r) async => reviewed(r, reason: 'cleanup_uncertain'),
        c = controller(ready(), host);
    await sdkReady(c);
    expect(c.cleanupUncertain, true);
    expect(c.store.readBusy, true);
    expect(c.canPrepareSdkReview, false);
    expect(() => c.store.acquire(), throwsStateError);
    await c.load();
    expect(host.reviews, 1);
    await c.recover();
    expect(host.recoveries, 1);
    expect(c.cleanupUncertain, false);
    expect(c.store.readBusy, false);
    expect(c.canPrepareSdkReview, true);
    expect(c.preparedSdkRequest, isNull);
    await close(c);
  });
  test('throw after uncertain native cleanup retains global ownership until explicit recovery', () async {
    final host = Host();
    host.review = (r) async {
      host.cleanupConfirmed = false;
      throw StateError('Owned worker failure');
    };
    final c = controller(ready(), host);
    await c.load();
    final r = (await c.prepareSdkReview('/sdk'))!;
    await c.reviewSdk(r);
    expect(host.reviews, 1);
    expect(c.cleanupUncertain, true);
    expect(c.store.readBusy, true);
    host.recovering = () async {
      throw StateError('Unknown cleanup');
    };
    await c.recover();
    expect(c.cleanupUncertain, true);
    expect(c.store.readBusy, true);
    host.recovering = null;
    await c.recover();
    expect(c.cleanupUncertain, false);
    expect(c.store.readBusy, false);
    await close(c);
  });
  test('dispose holds lease until both host cleanup and pending SDK frame settle, with no late notifications', () async {
    final gate = Completer<ImportedLinkedDartSdkReviewObservation>(),
        disposed = Completer<void>(),
        host = Host()
          ..review = ((r) => gate.future)
          ..disposing = () => disposed.future;
    final c = controller(ready(), host);
    await c.load();
    final r = (await c.prepareSdkReview('/sdk'))!;
    var notifications = 0;
    c.addListener(() => notifications++);
    final pending = c.reviewSdk(r);
    await until(() => host.reviews == 1);
    c.dispose();
    final count = notifications;
    disposed.complete();
    await c.cleanupFuture;
    expect(c.store.readBusy, true);
    gate.complete(reviewed(r));
    await pending;
    expect(c.store.readBusy, false);
    expect(c.lastSdkReview, isNull);
    expect(notifications, count);
  });
  test('late uncertain receipt after dispose keeps lease even when dispose cleanup completed first', () async {
    final gate = Completer<ImportedLinkedDartSdkReviewObservation>(),
        host = Host()..review = (r) => gate.future,
        c = controller(ready(), host);
    await c.load();
    final r = (await c.prepareSdkReview('/sdk'))!;
    final pending = c.reviewSdk(r);
    await until(() => host.reviews == 1);
    c.dispose();
    await c.cleanupFuture;
    gate.complete(reviewed(r, reason: 'cleanup_uncertain'));
    await pending;
    expect(c.cleanupUncertain, true);
    expect(c.store.readBusy, true);
    // A disposed owner cannot recover on behalf of a new controller. Explicit test reconciliation only.
    // This disposable in-memory fixture deliberately retains uncertain ownership.
  });
  test('late diagnostic input changes discard new result and preserve prior completed history', () async {
    final records = ready(), host = Host(), c = controller(records, host);
    await sdkReady(c);
    await c.diagnose(c.diagnosticRequest!);
    final old = c.lastObserved;
    final r = (await c.prepareSdkReview('/installed/dart-sdk'))!;
    await c.reviewSdk(r);
    final gate = Completer<ImportedLinkedDartDiagnosticsObservation>();
    host.analysis = (r) => gate.future;
    final scope = c.diagnosticRequest!,
        pending = c.diagnose(c.diagnosticRequest!);
    await until(() => host.analyses == 2);
    records.values[InspectedFolderStore.key] = '[]';
    gate.complete(analyzed(scope));
    await pending;
    expect(c.lastObserved, old);
    expect(c.resultCurrent, false);
    expect(c.diagnosticRequest, isNull);
    expect(c.store.readBusy, false);
    await close(c);
  });
  test('failed cancel retains ownership after late completion until explicit recovery', () async {
    final gate = Completer<ImportedLinkedDartSdkReviewObservation>(),
        host = Host();
    host.review = (r) => gate.future;
    host.cancelling = () async {
      throw StateError('Cancel uncertain');
    };
    final c = controller(ready(), host);
    await c.load();
    final r = (await c.prepareSdkReview('/sdk'))!;
    final pending = c.reviewSdk(r);
    await until(() => host.reviews == 1);
    await c.stop();
    gate.complete(reviewed(r));
    await pending;
    expect(c.cleanupUncertain, true);
    expect(c.store.readBusy, true);
    await c.recover();
    expect(c.store.readBusy, false);
    await close(c);
  });
  test('dispose failure retains idle cleanup lease and never emits late notifications', () async {
    final host = Host()
          ..disposing = () async {
            throw StateError('Disposal uncertain');
          },
        c = controller(ready(), host);
    await c.load();
    c.dispose();
    await c.cleanupFuture;
    expect(c.cleanupUncertain, true);
    expect(c.store.readBusy, true);
  });
  test(
    'recovery cannot clear a concurrent disposal failure or late Stop',
    () async {
      for (final dispose in [false, true]) {
        final host = Host()
              ..review = (r) async => reviewed(r, reason: 'cleanup_uncertain'),
            c = controller(ready(), host);
        await sdkReady(c);
        final recovery = Completer<void>();
        host.recovering = () => recovery.future;
        final pending = c.recover();
        await until(() => host.recoveries == 1);
        if (dispose) {
          host.disposing = () async {
            throw StateError('Disposal uncertain');
          };
          c.dispose();
          await c.cleanupFuture;
        } else {
          await c.stop();
        }
        recovery.complete();
        await pending;
        expect(c.cleanupUncertain, true);
        expect(c.store.readBusy, true);
        if (!dispose) {
          await c.recover();
          expect(c.cleanupUncertain, false);
          await close(c);
        }
      }
    },
  );
  test('dispose during async selection has zero host reads and retains lease until codec settles', () async {
    final f = Fixture(),
        records = ready(),
        gate = Completer<void>(),
        host = Host();
    final store = storeFor(
      records,
      runner: (job) async {
        await gate.future;
        return runLinkedComparisonSelectionJob(job);
      },
    );
    final c = ImportedLinkedDartDiagnosticsController(
      compared: f.compared,
      observation: f.observed,
      store: store,
      host: host,
    );
    final pending = c.load();
    await until(() => c.busy);
    c.dispose();
    await c.cleanupFuture;
    expect(store.readBusy, true);
    gate.complete();
    await pending;
    expect(store.readBusy, false);
    expect(host.reviews, 0);
    expect(host.analyses, 0);
  });
  test('equal canonical cloned SDK and diagnostic requests cannot substitute consent objects', () async {
    final records = ready(),
        host = Host(),
        c = controller(records, host),
        f = Fixture();
    await c.load();
    final r = (await c.prepareSdkReview('/installed/dart-sdk'))!;
    final clone = f.restoreReview(r.requestJson);
    expect(clone.matches(r), true);
    await c.reviewSdk(clone);
    expect(host.reviews, 0);
    await c.reviewSdk(r);
    final d = c.diagnosticRequest!;
    final dclone = ImportedLinkedDartDiagnosticsRequest.restore(
      d.requestJson,
      copyHistory: c.compared.copyHistory,
      editHistory: c.compared.editHistory,
      compared: c.compared,
      observation: c.observation,
      python: c.compared.python,
      sdkReviewRequest: r,
      sdkReviewObservation: c.sdkReview!,
    );
    expect(dclone.matches(d), true);
    await c.diagnose(dclone);
    expect(host.analyses, 0);
    await c.diagnose(d);
    expect(host.analyses, 1);
    await close(c);
  });
  test('a failed dispatch attempt consumes its exact scope even if durable inputs or capability later revert', () async {
    final records = ready(), host = Host(), c = controller(records, host);
    await c.load();
    final r = (await c.prepareSdkReview('/sdk'))!;
    final folders = records.values[InspectedFolderStore.key]!;
    records.values[InspectedFolderStore.key] = '[]';
    await c.reviewSdk(r);
    records.values[InspectedFolderStore.key] = folders;
    expect(c.preparedSdkRequest, isNull);
    await c.reviewSdk(r);
    expect(host.reviews, 0);
    final fresh = (await c.prepareSdkReview('/sdk'))!;
    await c.reviewSdk(fresh);
    final d = c.diagnosticRequest!;
    host.analysisSupported = false;
    await c.diagnose(d);
    host.analysisSupported = true;
    expect(c.diagnosticRequest, isNull);
    await c.diagnose(d);
    expect(host.analyses, 0);
    await close(c);
  });
  for (final analysisSupported in [false, true]) {
    test(
      'analysis preparation cannot revoke a confirmed SDK read (supported=$analysisSupported)',
      () async {
        final fixture = Fixture(),
            records = ready(),
            host = Host()..analysisSupported = analysisSupported;
        var preparations = 0;
        final c = ImportedLinkedDartDiagnosticsController(
          compared: fixture.compared,
          observation: fixture.observed,
          store: storeFor(records),
          host: host,
          reviewId: () => 'e' * 32,
          runId: () {
            preparations++;
            throw StateError('Analysis scope cannot be prepared');
          },
        );
        await sdkReady(c);
        expect(c.sdkReviewCurrent, true);
        expect(c.lastSdkReview, same(c.sdkReview));
        expect(c.diagnosticRequest, isNull);
        expect(preparations, analysisSupported ? 1 : 0);
        expect(c.error, analysisSupported ? isNotNull : isNull);
        expect(c.canDiagnose, false);
        expect(host.analyses, 0);
        expect(c.store.readBusy, false);
        await close(c);
      },
    );
  }
  for (final fromStop in [false, true]) {
    test(
      'linked diagnostics listener retirement is safe fromStop=$fromStop',
      () async {
        final records = ready(),
            host = Host(),
            gate = Completer<ImportedLinkedDartSdkReviewObservation>();
        host.review = (_) => gate.future;
        final c = controller(records, host);
        await c.load();
        final request = await c.prepareSdkReview('/installed/dart-sdk');
        final before = Map.of(records.values),
            errors = <Object>[],
            oldHandler = FlutterError.onError;
        FlutterError.onError = (details) => errors.add(details.exception);
        addTearDown(() => FlutterError.onError = oldHandler);
        c.addListener(() {
          if (c.busy && (fromStop ? !c.canStop : c.canStop)) c.dispose();
        });
        final pending = c.reviewSdk(request!);
        if (fromStop) {
          await until(() => host.reviews == 1);
          await c.stop();
        }
        gate.complete(reviewed(request));
        await pending;
        await c.cleanupFuture;
        expect(errors, isEmpty);
        expect(c.isDisposed, true);
        expect(c.store.readBusy, false);
        expect(host.disposals, 1);
        expect(host.recoveries, 0);
        expect(host.analyses, 0);
        expect(records.values, before);
        expect(records.writes, everyElement(isEmpty));
      },
    );
  }
  test('retained cleanup hub listener can retire without adopting original ownership', () async {
    final records = ready(), oldHost = Host(), nextHost = Host();
    oldHost.disposing = () async {
      throw StateError('private retained failure');
    };
    final old = controller(records, oldHost),
        next = controller(records, nextHost);
    await old.load();
    final before = Map.of(records.values),
        errors = <Object>[],
        oldHandler = FlutterError.onError;
    FlutterError.onError = (details) => errors.add(details.exception);
    addTearDown(() => FlutterError.onError = oldHandler);
    next.addListener(() {
      if (next.hasRetainedCleanup) next.dispose();
    });
    old.dispose();
    await old.cleanupFuture;
    await next.cleanupFuture;
    expect(errors, isEmpty);
    expect(next.isDisposed, true);
    expect(old.store.readBusy, true);
    expect(nextHost.recoveries, 0);
    expect(oldHost.recoveries, 0);
    expect(nextHost.disposals, 1);
    final requester = controller(records, Host());
    expect(requester.canRecoverRetainedCleanup, true);
    await requester.recoverRetainedCleanup();
    expect(oldHost.recoveries, 1);
    expect(old.store.readBusy, false);
    expect(records.values, before);
    expect(records.writes, everyElement(isEmpty));
    await close(requester);
  });
  test('Stop notification exposes the original cancellation future before listeners run', () async {
    final records = ready(),
        host = Host(),
        gate = Completer<ImportedLinkedDartSdkReviewObservation>(),
        ack = Completer<void>();
    host.review = (_) => gate.future;
    host.cancelling = () => ack.future;
    final c = controller(records, host);
    await c.load();
    final request = await c.prepareSdkReview('/installed/dart-sdk');
    final pending = c.reviewSdk(request!);
    await until(() => host.reviews == 1);
    Future<void>? notifiedCleanup;
    var stoppedNotifications = 0;
    c.addListener(() {
      if (c.busy && !c.canStop) {
        stoppedNotifications++;
        notifiedCleanup = c.cleanupFuture;
      }
    });
    final stopping = c.stop();
    final seen = notifiedCleanup;
    ack.complete();
    await stopping;
    gate.complete(reviewed(request));
    await pending;
    expect(stoppedNotifications, greaterThan(0));
    expect(seen, isNotNull);
    expect(host.cancels, 1);
    await close(c);
  });
}

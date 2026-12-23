// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';
import 'dart:convert';

import 'imported_joint_commit_edit_comparison_controller_test.dart' as pair;

import 'package:flutter_test/flutter_test.dart';
import 'package:asg/controllers/imported_joint_dart_sdk_review_controller.dart';
import 'package:asg/models/imported_joint_dart_sdk_review.dart';
import 'package:asg/services/imported_joint_dart_sdk_review_host.dart';
import 'package:asg/services/imported_joint_dart_sdk_review_store.dart';
import 'package:asg/services/imported_joint_commit_edit_comparison_store.dart';

import 'imported_joint_commit_edit_comparison_store_test.dart'
    show Records, ready;
import 'imported_joint_commit_edit_comparison_request_test.dart' show intent;
import 'imported_joint_commit_edit_comparison_controller_test.dart'
    show observed;
import 'imported_joint_dart_sdk_review_wire_test.dart' show refusedSdk;

class SdkHost implements ImportedJointDartSdkReviewHost {
  @override
  bool supported = true;
  @override
  bool cleanupConfirmed = true;
  @override
  ImportedJointDartSdkReviewObservation? lastObservation;
  int calls = 0, cancels = 0, disposals = 0;
  Completer<ImportedJointDartSdkReviewObservation>? held;
  bool reviewed = false;
  @override
  Future<ImportedJointDartSdkReviewObservation> reviewSdk(
    ImportedJointDartSdkReviewRequest r,
  ) async {
    calls++;
    final result =
        await (held?.future ??
            Future.value(
              ImportedJointDartSdkReviewObservation.fromJson(
                jsonEncode(reviewed ? reviewedSdk(r) : refusedSdk(r)),
                request: r,
              ),
            ));
    lastObservation = result;
    return result;
  }

  @override
  Future<void> cancel() async {
    cancels++;
  }

  @override
  Future<void> dispose() async {
    disposals++;
  }
}

Map<String, Object?> reviewedSdk(ImportedJointDartSdkReviewRequest r) => {
  ...refusedSdk(r),
  'status': 'reviewed',
  'reason': null,
  'sdk_identity': jsonEncode({
    'root': r.sdkRoot,
    'version': '3.12.0',
    'runtime_sha256': '1' * 64,
    'analyzer_sha256': '2' * 64,
    'library_manifest_sha256': '3' * 64,
    'library_files': 1,
    'library_bytes': 0,
  }),
  'descriptor_peak': 20,
  'read_bytes': 100,
  'metadata_bytes': 100,
};
ImportedJointDartSdkReviewController controller(Records r, SdkHost h) {
  final c = intent();
  return ImportedJointDartSdkReviewController(
    compared: c,
    observation: observed(c),
    store: ImportedJointDartSdkReviewStore(
      r,
      selectionRunner: (j) async => runJointComparisonSelectionJob(j),
      sdkRequestRunner: (j) async => runJointSdkRequestJob(j),
    ),
    host: h,
    comparisonId: () => 'a' * 32,
  );
}

void main() {
  test('folder edits retire dated results without discarding them', () async {
    final records = ready(), host = SdkHost()..reviewed = true;
    final c = controller(records, host);
    await c.load('/sdk');
    final first = c.request!;
    await c.reviewSdk(first);
    final observation = c.result!;
    expect(c.resultCurrent, isTrue);
    c.sdkFolderEdited();
    expect(c.request, isNull);
    expect(c.resultCurrent, isFalse);
    expect(c.result, same(observation));
    expect(c.lastObserved, same(observation));
    expect(c.resultRequest, same(first));
    await c.load('/sdk');
    expect(c.request, isNot(same(first)));
    await c.reviewSdk(first);
    expect(host.calls, 1);
    expect(c.canReview, isTrue);
    c.dispose();
    await c.cleanupFuture;
  });

  test('a late folder edit cannot publish a pending read or release its lease early', () async {
    final records = ready(), host = SdkHost()..held = Completer();
    final c = controller(records, host);
    await c.load('/sdk');
    final request = c.request!;
    final pending = c.reviewSdk(request);
    while (host.calls == 0 && c.busy) {
      await Future<void>.delayed(Duration.zero);
    }
    expect(host.calls, 1);
    c.sdkFolderEdited();
    expect(c.store.readBusy, isTrue);
    expect(c.request, isNull);
    host.held!.complete(
      ImportedJointDartSdkReviewObservation.fromJson(
        jsonEncode(reviewedSdk(request)),
        request: request,
      ),
    );
    await pending;
    expect(c.store.readBusy, isFalse);
    expect(c.result, isNull);
    expect(c.resultCurrent, isFalse);
    expect(c.canReview, isFalse);
    c.dispose();
    await c.cleanupFuture;
  });

  test(
    'failed preparation clears old folder and preserves dated evidence',
    () async {
      final records = ready(), host = SdkHost()..reviewed = true;
      final c = controller(records, host);
      await c.load('/sdk');
      final prior = c.request!;
      await c.reviewSdk(prior);
      final dated = c.result!;
      expect(c.resultCurrent, true);
      await c.load('relative');
      expect(c.error, isNotNull);
      expect(c.request, isNull);
      expect(c.result, same(dated));
      expect(c.resultRequest, same(prior));
      expect(c.resultCurrent, false);
      expect(c.canReview, false);
      expect(host.calls, 1);
      c.dispose();
      await c.cleanupFuture;
    },
  );

  for (final dispose in [true, false]) {
    test(
      dispose
          ? 'disposal during SDK codec keeps the lease until its pure frame settles'
          : 'editing during preparation keeps the lease and discards the pending request',
      () async {
        final records = ready(), host = SdkHost(), compared = intent();
        final entered = Completer<void>(), gate = Completer<void>();
        final store = ImportedJointDartSdkReviewStore(
          records,
          selectionRunner: (j) async => runJointComparisonSelectionJob(j),
          sdkRequestRunner: (j) async {
            if (!entered.isCompleted) entered.complete();
            await gate.future;
            return runJointSdkRequestJob(j);
          },
        );
        final owner = ImportedJointDartSdkReviewController(
          compared: compared,
          observation: observed(compared),
          store: store,
          host: host,
          comparisonId: () => 'a' * 32,
        );
        final loading = owner.load('/sdk');
        await entered.future;
        if (dispose) {
          owner.dispose();
          await owner.cleanupFuture;
        } else {
          owner.sdkFolderEdited();
        }
        expect(store.readBusy, true);
        expect(() => store.acquire(), throwsStateError);
        gate.complete();
        await loading;
        expect(store.readBusy, false);
        expect(owner.request, isNull);
        expect(host.calls, 0);
        if (!dispose) {
          expect(owner.canReview, isFalse);
          expect(owner.error, isNull);
          await owner.load('/other');
          expect(owner.request!.sdkRoot, '/other');
          expect(host.calls, 0);
          await owner.reviewSdk(owner.request!);
          expect(host.calls, 1);
          owner.dispose();
          await owner.cleanupFuture;
        }
      },
    );
  }
  test('prepare grants no dispatch; separate explicit action validates current raw', () async {
    final r = ready(), h = SdkHost(), c = controller(ready(), SdkHost());
    c.dispose();
    await c.cleanupFuture;
    final active = controller(r, h);
    await active.load('/sdk');
    expect(active.canReview, true);
    expect(h.calls, 0);
    await active.reviewSdk(active.request!);
    expect(h.calls, 1);
    expect(active.result!.reason, 'stopped');
    expect(r.writes.every((x) => x.isEmpty), true);
    active.dispose();
    await active.cleanupFuture;
  });
  test('withdrawn runtime inputs refuse dispatch', () async {
    final r = ready(), h = SdkHost(), c = controller(r, h);
    await c.load('/sdk');
    final req = c.request!;
    r.values[ImportedJointCommitEditComparisonStore.runtimeKey] = 'changed';
    await c.reviewSdk(req);
    expect(h.calls, 0);
    c.dispose();
    await c.cleanupFuture;
  });
  test('foreign lease preserves exact consent until one dispatch and refuses replay', () async {
    final records = ready(), host = SdkHost(), c = controller(records, host);
    await c.load('/sdk');
    final request = c.request!;
    final foreign = c.store.acquire();
    await c.reviewSdk(request);
    expect(host.calls, 0);
    expect(c.result, isNull);
    expect(c.resultCurrent, false);
    expect(c.workerBlocked, true);
    expect(c.busy, false);
    expect(c.request, same(request));
    c.store.requireLease(foreign);
    expect(() => c.store.acquire(), throwsStateError);
    c.store.release(foreign);
    expect(c.canReview, true);
    await c.reviewSdk(request);
    expect(host.calls, 1);
    expect(c.canReview, false);
    await c.reviewSdk(request);
    expect(host.calls, 1);
    expect(records.writes.every((writes) => writes.isEmpty), true);
    c.dispose();
    await c.cleanupFuture;
  });
  test('idle Stop and disposal cannot release another worker lease', () async {
    final records = ready(), host = SdkHost(), c = controller(records, host);
    await c.load('/sdk');
    final foreign = c.store.acquire();
    expect(c.canStop, false);
    await c.stop();
    expect(host.cancels, 0);
    c.store.requireLease(foreign);
    c.dispose();
    await c.cleanupFuture;
    expect(host.calls, 0);
    expect(host.disposals, 1);
    expect(c.resultCurrent, false);
    c.store.requireLease(foreign);
    expect(() => c.store.acquire(), throwsStateError);
    c.store.release(foreign);
    final next = c.store.acquire();
    c.store.release(next);
    expect(records.writes.every((writes) => writes.isEmpty), true);
  });
  test('Stop reports uncertain SDK cleanup before late success', () async {
    final h = SdkHost()..held = Completer();
    final c = controller(ready(), h);
    addTearDown(() async {
      c.dispose();
      await c.cleanupFuture;
    });
    await c.load('/sdk');
    final req = c.request!;
    final pending = c.reviewSdk(req);
    try {
      while (h.calls == 0) {
        await Future<void>.delayed(Duration.zero);
      }
      h.lastObservation = ImportedJointDartSdkReviewObservation.fromJson(
        jsonEncode({...refusedSdk(req), 'reason': 'cleanup_uncertain'}),
        request: req,
      );
      await c.stop();
      expect(h.cancels, 1);
      expect(c.cleanupUncertain, isTrue);
      expect(c.store.acquire, throwsStateError);
      expect(c.error, contains('cleanup is unconfirmed'));
    } finally {
      h.held!.complete(
        ImportedJointDartSdkReviewObservation.fromJson(
          jsonEncode(reviewedSdk(req)),
          request: req,
        ),
      );
      await pending;
    }
    expect(c.error, contains('cleanup is unconfirmed'));
    expect(c.resultCurrent, isFalse);
    expect(c.store.acquire, throwsStateError);
  });
  test('Stop holds source lease until late frame settles and cannot publish current', () async {
    final r = ready(), h = SdkHost()..held = Completer(), c = controller(r, h);
    await c.load('/sdk');
    final req = c.request!;
    final pending = c.reviewSdk(req);
    while (h.calls == 0) {
      await Future<void>.delayed(Duration.zero);
    }
    await c.stop();
    expect(h.cancels, 1);
    expect(() => c.store.acquire(), throwsStateError);
    h.held!.complete(
      ImportedJointDartSdkReviewObservation.fromJson(
        jsonEncode(refusedSdk(req)),
        request: req,
      ),
    );
    await pending;
    expect(c.resultCurrent, false);
    final lease = c.store.acquire();
    c.store.release(lease);
    c.dispose();
    await c.cleanupFuture;
  });
  test(
    'reentrant SDK owner disposal at busy notification dispatches nothing',
    () async {
      final r = ready(), h = SdkHost(), c = controller(r, h);
      await c.load('/sdk');
      final req = c.request!;
      bool fired = false;
      c.addListener(() {
        if (!fired && c.busy) {
          fired = true;
          c.dispose();
        }
      });
      await c.reviewSdk(req);
      await c.cleanupFuture;
      expect(fired, true);
      expect(h.calls, 0);
      expect(c.resultCurrent, false);
      expect(h.disposals, 1);
    },
  );
  test('held ACK withdraws new read owner without current success', () async {
    final r = ready(), h = SdkHost(), c = controller(r, h);
    await c.load('/sdk');
    final req = c.request!;
    r.beforeCommit = () {
      c.dispose();
    };
    await c.reviewSdk(req);
    await c.cleanupFuture;
    expect(h.calls, 0);
    expect(c.resultCurrent, false);
  });

  test(
    'independent new SDK owner preserves dated success on later stopped read',
    () async {
      final records = ready(),
          h = SdkHost()..reviewed = true,
          c = controller(records, h);
      await c.load('/sdk');
      await c.reviewSdk(c.request!);
      expect(c.result!.reviewed, true);
      expect(c.resultCurrent, true);
      final previous = c.result;
      await c.load('/sdk');
      h.held = Completer();
      final req = c.request!;
      final pending = c.reviewSdk(req);
      while (h.calls < 2) {
        await Future<void>.delayed(Duration.zero);
      }
      await c.stop();
      h.held!.complete(
        ImportedJointDartSdkReviewObservation.fromJson(
          jsonEncode(refusedSdk(req)),
          request: req,
        ),
      );
      await pending;
      expect(c.lastObserved, same(previous));
      expect(c.resultCurrent, false);
      c.dispose();
      await c.cleanupFuture;
    },
  );
  test('parent disposal after immutable handoff does not revoke new explicit SDK read', () async {
    final records = ready(), parent = pair.controller(records, pair.Host());
    await parent.load();
    await parent.compare(parent.request!);
    final h = SdkHost()..reviewed = true;
    final own = ImportedJointDartSdkReviewController(
      compared: parent.resultRequest!,
      observation: parent.result!,
      store: ImportedJointDartSdkReviewStore(
        records,
        selectionRunner: (j) async => runJointComparisonSelectionJob(j),
      ),
      host: h,
    );
    parent.dispose();
    await parent.cleanupFuture;
    await own.load('/sdk');
    expect(own.canReview, true);
    expect(h.calls, 0);
    await own.reviewSdk(own.request!);
    expect(h.calls, 1);
    expect(own.result!.reviewed, true);
    own.dispose();
    await own.cleanupFuture;
  });
}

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
  test(
    'disposal during SDK codec keeps the lease until its pure frame settles',
    () async {
      final records = ready(), host = SdkHost(), compared = intent();
      final entered = Completer<void>(), gate = Completer<void>();
      final store = ImportedJointDartSdkReviewStore(
        records,
        selectionRunner: (j) async => runJointComparisonSelectionJob(j),
        sdkRequestRunner: (j) async {
          entered.complete();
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
      owner.dispose();
      await owner.cleanupFuture;
      expect(store.readBusy, true);
      expect(() => store.acquire(), throwsStateError);
      gate.complete();
      await loading;
      expect(store.readBusy, false);
      expect(owner.request, isNull);
      expect(host.calls, 0);
    },
  );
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
  test('withdraw before dispatch and foreign lease both refuse', () async {
    final r = ready(), h = SdkHost(), c = controller(r, h);
    await c.load('/sdk');
    final req = c.request!;
    r.values[ImportedJointCommitEditComparisonStore.runtimeKey] = 'changed';
    await c.reviewSdk(req);
    expect(h.calls, 0);
    c.dispose();
    await c.cleanupFuture;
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

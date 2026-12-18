// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';
import 'dart:convert';

import 'package:asg/controllers/imported_joint_dart_sdk_review_controller.dart';
import 'package:asg/models/imported_joint_dart_diagnostics.dart';
import 'package:asg/models/original_dart_staging_request.dart';
import 'package:asg/services/imported_joint_commit_edit_comparison_store.dart';
import 'package:asg/services/imported_joint_dart_sdk_review_store.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';

import 'imported_joint_dart_sdk_review_controller_test.dart'
    show controller, SdkHost;
import 'imported_joint_commit_edit_comparison_store_test.dart'
    show Records, ready;
import 'imported_joint_commit_edit_comparison_request_test.dart' show intent;
import 'imported_joint_commit_edit_comparison_observation_test.dart'
    as comparison;
import 'imported_joint_commit_edit_comparison_controller_test.dart'
    show observed;

ImportedJointDartSdkReviewController previewOwner(
  Records records,
  SdkHost host, {
  Future<ImportedJointDartDiagnosticsRequest> Function(
    JointDiagnosticsIntentJob,
  )?
  runner,
}) {
  final comparison = intent();
  return ImportedJointDartSdkReviewController(
    compared: comparison,
    observation: observed(comparison),
    host: host,
    comparisonId: () => 'a' * 32,
    store: ImportedJointDartSdkReviewStore(
      records,
      selectionRunner: (job) async => runJointComparisonSelectionJob(job),
      sdkRequestRunner: (job) async => runJointSdkRequestJob(job),
      diagnosticsRunner:
          runner ?? (job) async => runJointDiagnosticsIntentJob(job),
    ),
  );
}

void main() {
  test(
    'same bytes after another review cannot replay the old preview action',
    () async {
      final records = ready(), host = SdkHost()..reviewed = true;
      final c = controller(records, host);
      addTearDown(() async {
        c.dispose();
        await c.cleanupFuture;
      });
      await c.load('/sdk');
      await c.reviewSdk(c.request!);
      final old = c.result!;
      await c.previewDiagnostics(old);
      final first = c.diagnosticsPreview!;
      final selected = c.compared.editHistory.attempts.singleWhere(
        (a) => a.request.attemptId == c.compared.editAttemptId,
      );
      final bytes = utf8.encode(selected.request.replacement);
      expect(first, (
        selectedPath: c.compared.selectedPath,
        digest: first.digest,
        proposedByteLength: bytes.length,
        proposedSha256: sha256.convert(bytes).toString(),
      ));
      await c.load('/sdk');
      expect(c.diagnosticsPreview, isNull);
      await c.reviewSdk(c.request!);
      expect(old.request.requestJson, c.request!.requestJson);
      expect(old, isNot(same(c.result)));
      final writes = records.writes.length;
      await c.previewDiagnostics(old);
      expect(records.writes, hasLength(writes));
      expect(c.diagnosticsPreview, isNull);
      await c.previewDiagnostics(c.result!);
      final second = c.diagnosticsPreview!;
      expect(second.digest, isNot(first.digest));
      await c.recheckDiagnostics(old, second);
      expect(c.diagnosticsReview, (preview: second, details: null));
      expect(records.writes, hasLength(writes + 2));
      expect(second.proposedByteLength, first.proposedByteLength);
      expect(second.proposedSha256, first.proposedSha256);
      expect(host.calls, 2);
      await c.recheckDiagnostics(c.result!, second);
      final checked = c.diagnosticsReview!;
      expect(await c.prepareOriginalRequest(old, second), isNull);
      expect(await c.prepareOriginalRequest(c.result!, first), isNull);
      expect(c.diagnosticsReview, checked);
      records.values.clear();
      expect(c.diagnosticsPreview, isNull);
      await c.previewDiagnostics(c.result!);
      expect(c.diagnosticsPreview, isNull);
      expect(records.writes, hasLength(writes + 4));
    },
  );

  test(
    'Stop at the preparation notification prevents storage or SDK work',
    () async {
      final records = ready(), host = SdkHost()..reviewed = true;
      final c = previewOwner(records, host);
      addTearDown(() async {
        c.dispose();
        await c.cleanupFuture;
      });
      void stopWhenReady() {
        if (c.canStopPreparation) unawaited(c.stop());
      }

      c.addListener(stopWhenReady);
      await c.load('/sdk');
      expect(c.request, isNull);
      expect(c.preparationStopped, isTrue);
      expect(records.writes, isEmpty);
      expect(c.store.readBusy, isFalse);
      c.removeListener(stopWhenReady);
      await c.load('/sdk');
      await c.reviewSdk(c.request!);
      final current = c.result!;
      final count = records.writes.length;
      c.addListener(stopWhenReady);
      await c.previewDiagnostics(current);
      expect(records.writes, hasLength(count));
      expect(c.diagnosticsPreview, isNull);
      expect(c.preparationStopped, isTrue);
      c.removeListener(stopWhenReady);
      await c.previewDiagnostics(current);
      expect(c.preparationStopped, isFalse);
      final shown = c.diagnosticsPreview!;
      final before = records.writes.length;
      c.addListener(stopWhenReady);
      await c.recheckDiagnostics(current, shown);
      expect(records.writes, hasLength(before));
      expect(c.diagnosticsReview, isNull);
      expect(c.preparationStopped, isTrue);
      expect(c.resultCurrent, isTrue);
      expect(host.calls, 1);
      expect(host.cancels, 0);
    },
  );

  const interruptions = [
    'folder edit',
    'dispose',
    'wrong run',
    'Stop during preview',
    'Stop at final check',
    'late commit',
    'changed records',
    'success',
  ];
  for (final (action, mode) in [
    for (final action in ['preview', 'recheck', 'original'])
      for (final mode in interruptions) (action, mode),
  ]) {
    test('pending diagnostics $action with $mode', () async {
      var preparingInitialPreview = action != 'preview';
      final records = ready(), host = SdkHost()..reviewed = true;
      final started = Completer<JointDiagnosticsIntentJob>();
      final pending = Completer<ImportedJointDartDiagnosticsRequest>();
      final c = previewOwner(
        records,
        host,
        runner: (job) {
          if (preparingInitialPreview) {
            return Future.value(runJointDiagnosticsIntentJob(job));
          }
          started.complete(job);
          return pending.future;
        },
      );
      addTearDown(() async {
        if (!c.isDisposed) c.dispose();
        await c.cleanupFuture;
      });
      await c.load('/sdk');
      await c.reviewSdk(c.request!);
      final receipt = c.result!;
      if (preparingInitialPreview) {
        await c.previewDiagnostics(receipt);
        if (action == 'original') {
          await c.recheckDiagnostics(receipt, c.diagnosticsPreview!);
        }
        preparingInitialPreview = false;
      }
      final shown = c.diagnosticsPreview;
      Future<JointDartStagingRequest?> prepare() async {
        if (action == 'original') {
          return c.prepareOriginalRequest(receipt, shown!);
        }
        if (action == 'recheck') {
          await c.recheckDiagnostics(receipt, shown!);
        } else {
          await c.previewDiagnostics(receipt);
        }
        return null;
      }

      final future = prepare();
      final job = await started.future;
      expect(c.busy, isTrue);
      expect(c.canStop, isTrue);
      expect(c.canStopPreparation, isTrue);
      await c.previewDiagnostics(receipt);
      if (shown != null) {
        expect(c.diagnosticsReview, isNull);
        await c.recheckDiagnostics(receipt, shown);
      }
      await c.load('/other');
      expect(c.request, same(job.review));
      expect(c.diagnosticsPreview, isNull);
      if (mode == 'Stop during preview') {
        await c.stop();
        await c.stop();
        expect(c.canStop, isFalse);
        expect(c.busy, isTrue);
      }
      if (mode == 'Stop at final check') {
        records.beforeCommit = () {
          unawaited(c.stop());
          expect(c.store.acquire, throwsStateError);
        };
      }
      if (mode == 'dispose') c.dispose();
      if (mode == 'folder edit') c.sdkFolderEdited();
      if (mode == 'late commit') records.beforeCommit = c.sdkFolderEdited;
      if (mode == 'changed records') records.values.clear();
      expect(c.store.acquire, throwsStateError);
      pending.complete(
        runJointDiagnosticsIntentJob(
          mode == 'wrong run'
              ? (
                  receipt: job.receipt,
                  review: job.review,
                  runId: job.runId == 'c' * 32 ? 'd' * 32 : 'c' * 32,
                )
              : job,
        ),
      );
      final packet = await future;
      if (action != 'original' || mode != 'success') expect(packet, isNull);
      if (mode.startsWith('Stop ')) {
        expect(c.preparationStopped, isTrue);
        expect(c.resultCurrent, isTrue);
        expect(c.result, same(receipt));
      }
      expect(c.canStop, isFalse);
      expect(c.store.readBusy, isFalse);
      expect(c.busy, isFalse);
      expect(host.calls, 1);
      expect(host.cancels, 0);
      expect(records.writes.every((m) => m.isEmpty), isTrue);
      if (mode == 'success') {
        final prepared = runJointDiagnosticsIntentJob(job);
        expect(
          c.diagnosticsReview!.details,
          action == 'preview' ? null : prepared.reviewDetails,
        );
        if (action == 'original') {
          expect(packet!.requestJson, prepared.requestJson);
        }
        if (shown != null) expect(c.diagnosticsPreview, shown);
        expect(c.diagnosticsPreview!.digest, prepared.digest);
      } else {
        expect(c.diagnosticsPreview, isNull);
      }
      if (mode == 'wrong run' || mode == 'changed records') {
        expect(c.error, contains('Could not prepare'));
      } else {
        expect(c.error, isNull);
      }
    });
  }

  test(
    'joint diagnostics intent with original selection and lineage',
    () async {
      final records = ready(), host = SdkHost()..reviewed = true;
      var codecCalls = 0;
      final owner = previewOwner(
        records,
        host,
        runner: (job) async {
          codecCalls++;
          return runJointDiagnosticsIntentJob(job);
        },
      );
      addTearDown(() async {
        owner.dispose();
        await owner.cleanupFuture;
      });
      await owner.load('/sdk');
      await owner.reviewSdk(owner.request!);
      final store = owner.store;
      Future<ImportedJointDartSdkReviewSelection> capture(
        ImportedJointDartSdkReviewStore source, {
        bool otherPair = false,
        bool otherReceipt = false,
      }) async {
        final pair = otherPair ? intent(id: 'd') : owner.compared;
        final observation = otherReceipt
            ? comparison.parse({
                ...comparison.receipt(pair),
                'recorded_at': '2026-11-23T00:00:00.000Z',
              }, pair)
            : observed(pair);
        final lease = source.acquire();
        try {
          return await source.select(
            pair,
            observation,
            lease: lease,
            alive: () {},
          );
        } finally {
          source.release(lease);
        }
      }

      Future<ImportedJointDartDiagnosticsRequest> prepare(
        ImportedJointDartSdkReviewSelection selected,
      ) => store.prepareDiagnosticsIntent(
        selected: selected,
        review: owner.request!,
        receipt: owner.result!,
        runId: 'b' * 32,
        // Exercise the store's checks independently of the owner's live checks.
        requireCurrent: () {},
      );

      final selected = await capture(store);
      final commits = records.writes.length;
      Future<void> expectRefused(
        ImportedJointDartSdkReviewSelection candidate,
      ) async {
        await expectLater(
          prepare(candidate),
          throwsA(isA<JointSdkSelectionUnconfirmed>()),
        );
        expect(codecCalls, 0);
        expect(records.writes, hasLength(commits));
        expect(store.readBusy, isFalse);
      }

      final foreign = await capture(ImportedJointDartSdkReviewStore(records));
      expect(foreign.inputs, selected.inputs);
      await expectRefused(foreign);
      await expectRefused(await capture(store, otherPair: true));
      await expectRefused(await capture(store, otherReceipt: true));

      // These saved records are frozen even though they are not encoded in
      // the comparison request. A fresh selection would hide a prior change.
      final optional = selected.inputs.keys.where(
        (key) => selected.inputs[key] == null,
      );
      expect(optional, hasLength(5));
      for (final key in optional) {
        records.values[key] = 'changed';
        await expectRefused(selected);
        records.values.remove(key);
      }
      final result = await prepare(selected);
      expect(result.sdkReviewObservation.recordJson, owner.result!.recordJson);
      expect(codecCalls, 1);
      expect(records.writes, hasLength(commits + 2));
      expect(records.writes, everyElement(isEmpty));
      expect(store.readBusy, isFalse);
      expect(host.calls, 1);
    },
  );

  for (final mode in [
    'current',
    'withdraw before codec',
    'withdraw after codec',
    'dispose after codec',
    'foreign lease',
    'refused receipt',
    'mismatched receipt',
    'invalid run',
    for (var i = 0; i < 9; i++) 'changed input $i',
  ]) {
    test('joint diagnostics intent with $mode', () async {
      final records = ready(),
          host = SdkHost()..reviewed = mode != 'refused receipt';
      final owner = controller(records, host);
      addTearDown(() async {
        if (!owner.isDisposed) owner.dispose();
        await owner.cleanupFuture;
      });
      await owner.load('/sdk');
      final request = owner.request!;
      await owner.reviewSdk(request);
      final receipt = owner.result!;
      final store = owner.store;
      expect(store.readBusy, isFalse);

      if (mode == 'mismatched receipt') await owner.load('/another-sdk');
      final selectionLease = store.acquire();
      final selected = await store.select(
        owner.compared,
        owner.observation,
        lease: selectionLease,
        alive: () {},
      );
      final inputs = selected.inputs;
      store.release(selectionLease);
      expect(inputs, hasLength(9));
      final other = mode == 'foreign lease' ? store.acquire() : null;
      var commits = 0, currentChecks = 0;
      records.beforeCommit = () {
        commits++;
        expect(store.readBusy, isTrue);
        expect(store.acquire, throwsStateError);
        if (mode == 'withdraw before codec' && commits == 1) {
          owner.sdkFolderEdited();
        }
        if (commits != 2) return;
        if (mode == 'withdraw after codec') owner.sdkFolderEdited();
        if (mode == 'dispose after codec') owner.dispose();
        if (mode.startsWith('changed input ')) {
          final key = inputs.keys.elementAt(int.parse(mode.split(' ').last));
          records.values[key] = 'changed';
        }
      };
      final pending = store.prepareDiagnosticsIntent(
        selected: selected,
        review: mode == 'mismatched receipt' ? owner.request! : request,
        receipt: receipt,
        runId: mode == 'invalid run' ? '0' * 32 : 'b' * 32,
        requireCurrent: () {
          currentChecks++;
          // For raw changes the store must detect the mismatch itself.
          if (mode.startsWith('changed input ')) return;
          if (owner.isDisposed ||
              owner.busy ||
              owner.cleanupUncertain ||
              !identical(owner.request, request) ||
              !identical(owner.result, receipt) ||
              !owner.resultCurrent) {
            throw StateError('SDK review withdrawn.');
          }
        },
      );
      if (mode == 'current') {
        final data = await pending;
        final packet = OriginalDartStagingRequest.joint(data);
        expect(data.runId, 'b' * 32);
        expect(data.sdkReviewRequest.requestJson, request.requestJson);
        expect(data.sdkReviewObservation.recordJson, receipt.recordJson);
        expect(data.selectedPath, owner.compared.selectedPath);
        expect(data.authorizesMutation, isFalse);
        expect(packet.authorizesRead, isFalse);
        expect(packet.authorizesExecution, isFalse);
        expect(packet.establishesOwnership, isFalse);
        expect(commits, 2);
      } else {
        await expectLater(
          pending,
          mode == 'invalid run' ? throwsFormatException : throwsStateError,
        );
        if (mode == 'mismatched receipt' ||
            mode == 'refused receipt' ||
            other != null) {
          expect(commits, 0);
          if (other == null) expect(currentChecks, 0);
        }
        if (mode == 'withdraw before codec' || mode == 'invalid run') {
          expect(commits, 1);
        }
        if (mode.endsWith('after codec') || mode.startsWith('changed input ')) {
          expect(commits, 2);
        }
      }
      if (other != null) {
        store.requireLease(other);
        store.release(other);
      }
      expect(store.readBusy, isFalse);
      expect(host.calls, 1);
      expect(records.writes.every((m) => m.isEmpty), isTrue);
    });
  }
}

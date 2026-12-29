// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';
import 'dart:convert';

import 'imported_dart_diagnostics_test.dart' show supportDiagnosticsFixture;

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/foundation.dart' show FlutterError;
import 'package:asg/controllers/imported_dart_diagnostics_controller.dart';
import 'package:asg/models/imported_commit_edit_comparison.dart';
import 'package:asg/models/imported_dart_diagnostics.dart';
import 'package:asg/services/imported_dart_diagnostics_host.dart';
import 'package:asg/services/imported_dart_diagnostics_store.dart';
import 'package:asg/services/record_storage.dart';
import 'package:asg/services/saved_dart_observation_store.dart';

import 'saved_dart_observation_store_test.dart' show SaveBoundaryRecords;

import 'package:asg/services/imported_commit_copy_store.dart';
import 'package:asg/services/imported_commit_edit_store.dart';
import 'package:asg/services/imported_commit_edit_comparison_store.dart';
import 'package:asg/services/inspected_folder_store.dart';

import 'imported_commit_copy_controller_test.dart' show CopyRecords, waitUntil;
import 'imported_commit_edit_comparison_controller_test.dart'
    show comparisonRecords, comparisonResult;

ImportedDartSdkIdentity diagnosticSdk([String root = '/trusted/sdk']) =>
    ImportedDartSdkIdentity.create(
      root: root,
      version: '3.13.5',
      runtimeHash: 'a' * 64,
      analyzerHash: 'b' * 64,
      libraryHash: 'c' * 64,
      libraryFiles: 1,
      libraryBytes: 100,
    );
ImportedDartDiagnosticsObservation diagnosticResult(
  ImportedDartDiagnosticsRequest r, {
  String status = 'clean',
}) => ImportedDartDiagnosticsObservation.fromJson(
  jsonEncode({
    'version': 1,
    'scope': 'imported-dart-diagnostics',
    'request_sha256': r.digest,
    'run_id': r.runId,
    'comparison_request_sha256': r.comparison.digest,
    'sdk_identity_sha256': r.sdk.digest,
    'selected_path': r.selectedPath,
    'source_sha256': sha256.convert(utf8.encode(r.replacement)).toString(),
    'status': status,
    'reason': status == 'clean' ? null : 'unavailable',
    'protocol_version': status == 'clean' ? '1.40.1' : null,
    'diagnostics': [],
    'source_verified': false,
    'project_verified': false,
    'mutation_authorized': false,
    'execution_authorized': false,
    'recorded_at': DateTime.utc(2026).toIso8601String(),
  }),
  request: r,
);

class DiagnosticHost implements ImportedDartDiagnosticsHost {
  int reviews = 0, calls = 0, cancels = 0, disposals = 0;
  Future<void> Function()? cancellation, disposal;
  String resultStatus = 'clean';
  ImportedDartSdkIdentity Function(String)? sdkForRoot;
  bool clean = true, fail = false, failCleanup = false, available = true;
  Completer<ImportedDartSdkIdentity>? reviewGate;
  Completer<ImportedDartDiagnosticsObservation>? gate;
  void Function()? onReview, onRead;
  @override
  bool get supported => available;
  @override
  bool get cleanupConfirmed => clean;
  @override
  ImportedDartDiagnosticsObservation? get lastObservation => null;
  @override
  Future<ImportedDartSdkIdentity> reviewSdk({
    required ImportedCommitEditComparisonRequest comparison,
    required String sdkRoot,
  }) async {
    reviews++;
    onReview?.call();
    return reviewGate == null
        ? (sdkForRoot?.call(sdkRoot) ?? diagnosticSdk(sdkRoot))
        : await reviewGate!.future;
  }

  @override
  Future<ImportedDartDiagnosticsObservation> diagnose(
    ImportedDartDiagnosticsRequest r,
  ) async {
    calls++;
    onRead?.call();
    if (fail) throw StateError('private');
    return gate == null
        ? diagnosticResult(r, status: resultStatus)
        : await gate!.future;
  }

  @override
  Future<void> cancel() async {
    cancels++;
    await cancellation?.call();
    if (failCleanup) throw StateError('unknown cleanup');
    clean = true;
    if (gate != null && !gate!.isCompleted) {
      gate!.completeError(StateError('stopped'));
    }
    if (reviewGate != null && !reviewGate!.isCompleted) {
      reviewGate!.completeError(StateError('stopped'));
    }
  }

  @override
  Future<void> dispose() async {
    disposals++;
    if (disposal != null) {
      await disposal!();
      return;
    }
    await cancel();
  }
}

ImportedDartDiagnosticsController diagnosticController(
  CopyRecords r,
  DiagnosticHost h, {
  String status = 'matching',
  SavedDartObservationStore? savedObservations,
}) {
  final compared = ImportedCommitEditComparisonStore(r)
      .read('/project', 'd' * 32)
      .request;
  return ImportedDartDiagnosticsController(
    comparison: compared,
    observation: comparisonResult(compared, status: status),
    store: ImportedDartDiagnosticsStore(r),
    host: h,
    savedObservations: savedObservations,
    runId: () => 'e' * 32,
  );
}

Future<
  ({
    ImportedDartDiagnosticsController controller,
    CopyRecords records,
    DiagnosticHost host,
  })
>
supportControllerFixture() async {
  final f = supportDiagnosticsFixture(),
      records = await comparisonRecords(),
      host = DiagnosticHost();
  records.values[ImportedCommitCopyStore.key(f.compared.root)] =
      f.copies.recordJson;
  records.values[ImportedCommitEditStore.key(f.compared.root)] =
      f.edits.recordJson;
  final c = ImportedDartDiagnosticsController(
    comparison: f.compared,
    observation: f.observed,
    store: ImportedDartDiagnosticsStore(records),
    host: host,
    runId: () => 'f' * 32,
  );
  return (controller: c, records: records, host: host);
}

class FramedDiagnosticsStore extends ImportedDartDiagnosticsStore {
  FramedDiagnosticsStore(super.records);
  String? hold, entered;
  Completer<void>? fence;
  int verifies = 0;
  Object? acquired;
  @override
  Object acquire() => acquired = super.acquire();
  Future<void> waitFrame(String frame) async {
    if (hold == frame) {
      entered = frame;
      await fence!.future;
    }
  }

  @override
  Future<void> verify(
    ImportedCommitEditComparisonSelection selected,
    void Function() alive,
  ) async {
    final frame = ++verifies == 1 ? 'pre' : 'post';
    await waitFrame(frame);
    await super.verify(selected, alive);
    await waitFrame('${frame}Ack');
  }
}

ImportedDartDiagnosticsController framedDiagnostics(
  CopyRecords records,
  DiagnosticHost host,
  FramedDiagnosticsStore store,
) {
  final compared = ImportedCommitEditComparisonStore(records)
      .read('/project', 'd' * 32)
      .request;
  return ImportedDartDiagnosticsController(
    comparison: compared,
    observation: comparisonResult(compared),
    store: store,
    host: host,
    runId: () => 'e' * 32,
  );
}

class DelayedHistory extends CopyRecords implements DiagnosticHistoryStorage {
  Completer<void>? refreshGate;
  int reads = 0;
  @override
  Future<void> refreshDiagnosticHistory(String key) async {
    reads++;
    await refreshGate?.future;
  }
}

void main() {
  test('pending history refresh blocks new work and ignores a late error after disposal', () async {
    final records = DelayedHistory()
      ..values.addAll((await comparisonRecords()).values);
    final host = DiagnosticHost();
    final c = diagnosticController(records, host);
    await c.load();
    expect(records.reads, 1);
    final gate = records.refreshGate = Completer<void>();
    var updates = 0;
    c.addListener(() => updates++);
    final refreshing = c.reloadSavedObservation();
    expect(c.busy, isTrue);
    expect(c.canReview, isFalse);
    await c.reloadSavedObservation();
    await c.reviewSdk('/trusted/sdk');
    expect(records.reads, 2);
    expect(host.reviews, 0);
    c.dispose();
    final retired = updates;
    gate.completeError(StateError('private read error'));
    await refreshing;
    await c.cleanupFuture;
    expect(updates, retired);
    expect(c.savedHistoryError, isNull);
    expect(host.calls, 0);
  });

  test('support opt-in revokes the exact legacy intent and cannot restore consent from history', () async {
    final f = await supportControllerFixture(), c = f.controller;
    addTearDown(c.dispose);
    await c.load();
    expect(c.canIncludeCapturedSupport, true);
    expect(c.includeCapturedSupport, false);
    await c.reviewSdk('/trusted/sdk');
    final old = c.request!;
    expect(old.supportManifest, isNull);
    c.setIncludeCapturedSupport(true);
    expect(c.request, isNull);
    expect(c.canDiagnose, false);
    await c.diagnose(old);
    expect(f.host.calls, 0);
    await c.reviewSdk('/trusted/sdk');
    final current = c.request!;
    expect(current.supportManifest!.selectedPath, 'lib/src/main.dart');
    expect(current.supportManifest!.files.single.path, 'lib/src/helper.dart');
    final before = Map.of(f.records.values);
    await c.diagnose(current);
    expect(f.host.calls, 1);
    expect(f.records.values, before);
    c.setIncludeCapturedSupport(false);
    expect(c.canDiagnose, false);
    expect(c.lastObservedRequest!.supportManifest, isNotNull);
  });

  test(
    'repeated save withdrawal is idempotent under listener notification',
    () async {
      final records = await comparisonRecords(),
          c = diagnosticController(records, DiagnosticHost());
      addTearDown(c.dispose);
      await c.load();
      await c.reviewSdk('/trusted/sdk');
      await c.diagnose(c.request!);
      final selected = c.prepareObservationSave()!,
          before = Map.of(records.values);
      var calls = 0;
      c.addListener(() {
        if (c.saving && calls < 4) {
          calls++;
          c.withdrawObservationSave();
        }
      });
      expect(await c.saveObservation(selected, consent: true), false);
      expect(calls, 2);
      expect(c.saving, false);
      expect(records.values, before);
      final previous = c.saveError;
      c.withdrawObservationSave();
      expect(c.saveError, previous);
      expect(records.values, before);
    },
  );

  test(
    'saved observation needs separate consent and reopening is historical only',
    () async {
      final r = await comparisonRecords(), h = DiagnosticHost();
      final c = diagnosticController(r, h);
      await c.load();
      final opening = Map.of(r.values);
      expect(c.savedObservation, isNull);
      expect(c.prepareObservationSave(), isNull);
      expect(r.values, opening);
      await c.reviewSdk('/trusted/sdk');
      await c.diagnose(c.request!);
      final before = Map.of(r.values);
      final declined = c.prepareObservationSave()!;
      expect(await c.saveObservation(declined, consent: false), isFalse);
      expect(await c.saveObservation(declined, consent: true), isFalse);
      expect(r.values, before);
      final selected = c.prepareObservationSave()!;
      expect(await c.saveObservation(selected, consent: true), isTrue);
      final raw = c.savedObservation!.recordJson;
      expect(r.values, {
        ...before,
        SavedDartObservationStore.key('/project'): raw,
      });
      expect(c.canPrepareSave, isFalse);
      expect(h.calls, 1);
      expect(h.reviews, 1);
      c.dispose();
      final nextHost = DiagnosticHost(),
          reopened = diagnosticController(r, nextHost);
      await reopened.load();
      expect(reopened.savedObservation!.recordJson, raw);
      expect(reopened.request, isNull);
      expect(reopened.result, isNull);
      expect(reopened.canDiagnose, isFalse);
      expect(reopened.canPrepareSave, isFalse);
      expect(nextHost.calls, 0);
      expect(nextHost.reviews, 0);
      r.values[ImportedCommitEditComparisonStore.runtimeKey] = 'changed';
      await reopened.load();
      expect(reopened.error, isNotNull);
      expect(reopened.savedObservation!.recordJson, raw);
      expect(reopened.canDiagnose, isFalse);
      reopened.dispose();
    },
  );
  test('SDK edits revoke pending save dialog and failed save retries without diagnosis', () async {
    final r = await comparisonRecords(), h = DiagnosticHost();
    final records = SaveBoundaryRecords(r)..dropCommit = true;
    final c = diagnosticController(
      r,
      h,
      savedObservations: SavedDartObservationStore(records),
    );
    addTearDown(c.dispose);
    await c.load();
    await c.reviewSdk('/trusted/sdk');
    await c.diagnose(c.request!);
    final staleDialog = c.prepareObservationSave()!;
    c.clearReview();
    expect(await c.saveObservation(staleDialog, consent: true), isFalse);
    final before = Map.of(r.values), completed = c.lastObserved;
    final selected = c.prepareObservationSave()!;
    expect(await c.saveObservation(selected, consent: true), isFalse);
    expect(c.saveError, isNotNull);
    expect(c.lastObserved, same(completed));
    expect(c.savedObservation, isNull);
    expect(r.values, before);
    records.dropCommit = false;
    expect(c.prepareObservationSave(), same(selected));
    expect(await c.saveObservation(selected, consent: true), isTrue);
    expect(h.calls, 1);
    expect(h.reviews, 1);
  });
  test('listener withdrawal before save entry cannot publish', () async {
    final r = await comparisonRecords(), h = DiagnosticHost();
    final c = diagnosticController(r, h);
    addTearDown(c.dispose);
    await c.load();
    await c.reviewSdk('/trusted/sdk');
    await c.diagnose(c.request!);
    final selected = c.prepareObservationSave()!, before = Map.of(r.values);
    var notifications = 0, withdrawn = false;
    c.addListener(() {
      notifications++;
      if (c.saving && !withdrawn) {
        withdrawn = true;
        c.withdrawObservationSave();
      }
    });
    expect(await c.saveObservation(selected, consent: true), isFalse);
    expect(withdrawn, isTrue);
    expect(c.saving, isFalse);
    expect(notifications, greaterThanOrEqualTo(2));
    expect(r.values, before);
  });
  for (final dispose in [false, true]) {
    for (final afterCommit in [false, true]) {
      test(
        'save interrupted dispose=$dispose afterCommit=$afterCommit preserves transaction boundary',
        () async {
          final r = await comparisonRecords(), h = DiagnosticHost();
          final records = SaveBoundaryRecords(r);
          final c = diagnosticController(
            r,
            h,
            savedObservations: SavedDartObservationStore(records),
          );
          await c.load();
          await c.reviewSdk('/trusted/sdk');
          await c.diagnose(c.request!);
          final selected = c.prepareObservationSave()!,
              before = Map.of(r.values);
          void interrupt() {
            if (dispose) {
              c.dispose();
            } else {
              c.withdrawObservationSave();
            }
          }

          if (afterCommit) {
            records.afterCommit = interrupt;
          } else {
            records.beforeCommit = () async {
              interrupt();
            };
          }
          expect(await c.saveObservation(selected, consent: true), isFalse);
          expect(
            r.values,
            afterCommit
                ? {
                    ...before,
                    SavedDartObservationStore.key('/project'):
                        selected.record.recordJson,
                  }
                : before,
          );
          expect(h.calls, 1);
          if (!c.isDisposed) c.dispose();
          final reopened = diagnosticController(r, DiagnosticHost());
          await reopened.load();
          expect(
            reopened.savedObservation?.recordJson,
            afterCommit ? selected.record.recordJson : null,
          );
          expect(reopened.canDiagnose, isFalse);
          reopened.dispose();
        },
      );
    }
  }
  test('corrupt saved slot does not block readonly diagnostics or allow replacement', () async {
    final r = await comparisonRecords(), h = DiagnosticHost();
    final key = SavedDartObservationStore.key('/project');
    r.values[key] = 'private-corrupt-history';
    final c = diagnosticController(r, h);
    addTearDown(c.dispose);
    await c.load();
    expect(c.savedHistoryError, isNotNull);
    expect(c.savedHistoryError, isNot(contains('private-corrupt-history')));
    expect(c.canReview, isTrue);
    await c.reviewSdk('/trusted/sdk');
    await c.diagnose(c.request!);
    expect(c.resultCurrent, isTrue);
    expect(c.canPrepareSave, isFalse);
    expect(c.prepareObservationSave(), isNull);
    expect(r.values[key], 'private-corrupt-history');
  });

  test(
    'unavailable retry preserves the successful observation paired request',
    () async {
      final r = await comparisonRecords(), h = DiagnosticHost();
      final c = diagnosticController(r, h);
      addTearDown(c.dispose);
      await c.load();
      await c.reviewSdk('/trusted/sdk-A');
      await c.diagnose(c.request!);
      final historical = c.result!, originalRequest = c.resultRequest!;
      final before = Map.of(r.values);
      expect(c.lastObservedRequest, same(originalRequest));
      expect(c.lastObservedRequest!.digest, historical.requestDigest);
      await c.reviewSdk('/trusted/sdk-B');
      h.resultStatus = 'unavailable';
      await c.diagnose(c.request!);
      expect(c.result!.status, ImportedDartDiagnosticsStatus.unavailable);
      expect(c.resultRequest!.sdk.root, '/trusted/sdk-B');
      expect(c.lastObserved, same(historical));
      expect(c.lastObservedRequest, same(originalRequest));
      expect(c.lastObservedRequest!.digest, historical.requestDigest);
      expect(c.lastObservedRequest!.digest, isNot(c.resultRequest!.digest));
      expect(c.lastObservedRequest!.sdk.root, '/trusted/sdk-A');
      expect(r.values, before);
      expect(h.reviews, 2);
      expect(h.calls, 2);
      h.resultStatus = 'clean';
      await c.reviewSdk('/trusted/sdk-C');
      await c.diagnose(c.request!);
      expect(c.lastObserved, same(c.result));
      expect(c.lastObservedRequest, same(c.resultRequest));
      expect(c.lastObservedRequest!.sdk.root, '/trusted/sdk-C');
      expect(c.lastObservedRequest!.digest, c.lastObserved!.requestDigest);
      final retained = c.lastObserved, retainedRequest = c.lastObservedRequest;
      await c.reviewSdk('/trusted/sdk-D');
      h.fail = true;
      await c.diagnose(c.request!);
      expect(c.lastObserved, same(retained));
      expect(c.lastObservedRequest, same(retainedRequest));
      expect(r.values, before);
    },
  );

  test('cleared SDK review retires applicability but preserves observed diagnostics', () async {
    final r = await comparisonRecords(), h = DiagnosticHost();
    final c = diagnosticController(r, h);
    addTearDown(c.dispose);
    await c.load();
    await c.reviewSdk('/trusted/sdk');
    await c.diagnose(c.request!);
    final result = c.result, request = c.resultRequest;
    final before = Map.of(r.values);
    expect(c.resultCurrent, isTrue);
    c.clearReview();
    expect(c.request, isNull);
    expect(c.resultCurrent, isFalse);
    expect(c.result, same(result));
    expect(c.resultRequest, same(request));
    expect(c.lastObserved, same(result));
    expect(c.canDiagnose, isFalse);
    expect(h.reviews, 1);
    expect(h.calls, 1);
    expect(r.values, before);
    await c.reviewSdk('/trusted/other-sdk');
    expect(c.resultCurrent, isFalse);
    expect(c.request!.sdk.root, '/trusted/other-sdk');
    await c.diagnose(c.request!);
    expect(c.resultCurrent, isTrue);
    expect(c.resultRequest!.sdk.root, '/trusted/other-sdk');
    expect(h.reviews, 2);
    expect(h.calls, 2);
    expect(r.values, before);
  });

  test('loading never launches; SDK review and exact consent produce one bounded observation with zero writes', () async {
    final r = await comparisonRecords(),
        h = DiagnosticHost(),
        c = diagnosticController(await comparisonRecords(), DiagnosticHost());
    c.dispose();
    final live = diagnosticController(r, h);
    await live.load();
    expect(h.reviews, 0);
    expect(h.calls, 0);
    expect(live.canReview, true);
    expect(live.canDiagnose, false);
    await live.reviewSdk('/trusted/sdk');
    final reviewed = live.request!;
    expect(h.reviews, 1);
    expect(live.canDiagnose, true);
    await live.diagnose(
      ImportedDartDiagnosticsRequest.restore(reviewed.requestJson),
    );
    expect(h.calls, 0);
    await live.diagnose(reviewed);
    expect(h.calls, 1);
    expect(live.resultCurrent, true);
    expect(live.lastObserved, live.result);
    expect(live.request, isNull);
    expect(live.canDiagnose, false);
    expect(r.updatesSeen.every((m) => m.isEmpty), true);
    live.dispose();
  });
  test('changed or refused comparisons and all four durable changes block dispatch', () async {
    for (final status in ['changed', 'refused']) {
      final r = await comparisonRecords(), h = DiagnosticHost();
      final c = diagnosticController(r, h, status: status);
      await c.load();
      expect(c.canReview, false);
      expect(h.calls, 0);
      c.dispose();
    }
    for (final key in [
      ImportedCommitCopyStore.key('/project'),
      ImportedCommitEditStore.key('/project'),
      ImportedCommitEditComparisonStore.runtimeKey,
      InspectedFolderStore.key,
    ]) {
      final r = await comparisonRecords(), h = DiagnosticHost();
      final c = diagnosticController(r, h);
      await c.load();
      r.values[key] = 'changed';
      await c.reviewSdk('/trusted/sdk');
      expect(h.reviews, 0);
      expect(c.stale, true);
      expect(r.updatesSeen.every((m) => m.isEmpty), true);
      c.dispose();
    }
  });
  test(
    'SDK review completion and diagnostics completion recheck durable inputs',
    () async {
      for (final duringReview in [true, false]) {
        final r = await comparisonRecords(), h = DiagnosticHost();
        final c = diagnosticController(r, h);
        await c.load();
        if (duringReview) {
          h.onReview = () => r.values[InspectedFolderStore.key] = 'changed';
          await c.reviewSdk('/trusted/sdk');
          expect(c.request, isNull);
          expect(h.calls, 0);
        } else {
          await c.reviewSdk('/trusted/sdk');
          h.onRead = () =>
              r.values[ImportedCommitEditComparisonStore.runtimeKey] =
                  'changed';
          await c.diagnose(c.request!);
          expect(c.resultCurrent, false);
          expect(c.result, isNull);
        }
        expect(r.updatesSeen.every((m) => m.isEmpty), true);
        c.dispose();
      }
    },
  );
  test(
    'review worker shares source lease and Stop prevents late reviewed intent',
    () async {
      final r = await comparisonRecords(),
          h = DiagnosticHost()..reviewGate = Completer();
      final c = diagnosticController(r, h);
      await c.load();
      final pending = c.reviewSdk('/trusted/sdk');
      await waitUntil(() => h.reviews == 1);
      expect(ImportedDartDiagnosticsStore(r).readBusy, true);
      final other = diagnosticController(r, DiagnosticHost());
      await other.load();
      expect(other.canReview, false);
      await c.stop();
      await pending;
      expect(c.request, isNull);
      expect(c.resultCurrent, false);
      expect(ImportedDartDiagnosticsStore(r).readBusy, false);
      c.dispose();
      other.dispose();
    },
  );
  test(
    'dispose cancels in-flight diagnostics and cannot promote late result',
    () async {
      final r = await comparisonRecords(),
          h = DiagnosticHost()..gate = Completer();
      final c = diagnosticController(r, h);
      await c.load();
      await c.reviewSdk('/trusted/sdk');
      final p = c.diagnose(c.request!);
      await waitUntil(() => h.calls == 1);
      c.dispose();
      await p;
      await Future<void>.delayed(Duration.zero);
      expect(c.result, isNull);
      expect(ImportedDartDiagnosticsStore(r).readBusy, false);
    },
  );
  test('failed retry preserves previous observation as historical and unknown cleanup holds lease', () async {
    final r = await comparisonRecords(), h = DiagnosticHost();
    final c = diagnosticController(r, h);
    await c.load();
    await c.reviewSdk('/trusted/sdk');
    await c.diagnose(c.request!);
    final previous = c.lastObserved;
    await c.reviewSdk('/trusted/sdk');
    h.fail = true;
    h.onRead = () => h.clean = false;
    h.failCleanup = true;
    await c.diagnose(c.request!);
    expect(c.lastObserved, same(previous));
    expect(c.resultCurrent, false);
    expect(c.cleanupUncertain, true);
    expect(ImportedDartDiagnosticsStore(r).readBusy, true);
    expect(c.canReview, false);
    h.failCleanup = false;
    h.clean = true;
    c.dispose();
    await Future<void>.delayed(Duration.zero);
    expect(ImportedDartDiagnosticsStore(r).readBusy, false);
  });
  for (final diagnosing in [false, true]) {
    for (final phase in ['pre', 'preAck', 'post', 'postAck']) {
      test(
        'diagnostics original $phase response retained after clean disposal diagnose=$diagnosing',
        () async {
          final records = await comparisonRecords(), host = DiagnosticHost();
          final store = FramedDiagnosticsStore(records),
              c = framedDiagnostics(records, host, store);
          await c.load();
          await c.reviewSdk('/trusted/sdk');
          await c.diagnose(c.request!);
          final save = c.prepareObservationSave();
          expect(save, isNotNull);
          expect(await c.saveObservation(save!, consent: true), true);
          final old = c.lastObserved,
              oldRequest = c.lastObservedRequest,
              saved = c.savedObservation,
              before = Map.of(records.values);
          await c.load();
          if (diagnosing) await c.reviewSdk('/trusted/sdk');
          store.verifies = 0;
          store.hold = phase;
          store.fence = Completer<void>();
          records.updatesSeen.clear();
          final reviews = host.reviews, calls = host.calls;
          var settled = false;
          final pending =
              (diagnosing
                      ? c.diagnose(c.request!)
                      : c.reviewSdk('/trusted/sdk'))
                  .then((_) {
                    settled = true;
                  });
          try {
            await waitUntil(() => store.entered == phase);
            expect(host.cleanupConfirmed, true);
            c.dispose();
            await waitUntil(() => host.disposals == 1);
            await Future<void>.delayed(Duration.zero);
            expect(settled, false);
            expect(c.busy, true);
            expect(store.readBusy, true);
            expect(
              () => ImportedDartDiagnosticsStore(records).acquire(),
              throwsStateError,
            );
          } finally {
            store.fence!.complete();
            await pending;
            c.dispose();
          }
          expect(store.readBusy, false);
          expect(c.resultCurrent, false);
          expect(c.lastObserved, same(old));
          expect(c.lastObservedRequest, same(oldRequest));
          expect(c.savedObservation?.recordJson, saved?.recordJson);
          expect(records.values, before);
          expect(records.updatesSeen, everyElement(isEmpty));
          expect(
            host.reviews,
            reviews + (!diagnosing && phase.startsWith('post') ? 1 : 0),
          );
          expect(
            host.calls,
            calls + (diagnosing && phase.startsWith('post') ? 1 : 0),
          );
        },
      );
    }
  }
  for (final disposeFirst in [false, true]) {
    test(
      'crossed original diagnostics cleanup retains all frames disposeFirst=$disposeFirst',
      () async {
        final r = await comparisonRecords(), h = DiagnosticHost();
        final own = FramedDiagnosticsStore(r), c = framedDiagnostics(r, h, own);
        await c.load();
        await c.reviewSdk('/trusted/sdk');
        own.verifies = 0;
        own.hold = 'pre';
        own.fence = Completer<void>();
        final cancelAck = Completer<void>(), disposeAck = Completer<void>();
        h.cancellation = () => cancelAck.future;
        h.disposal = () => disposeAck.future;
        final before = Map.of(r.values), pending = c.diagnose(c.request!);
        await waitUntil(() => own.entered == 'pre');
        final stopping = c.stop();
        await waitUntil(() => h.cancels == 1);
        c.dispose();
        await waitUntil(() => h.disposals == 1);
        own.fence!.complete();
        await Future<void>.delayed(Duration.zero);
        expect(own.readBusy, true);
        if (disposeFirst) {
          disposeAck.complete();
          await c.cleanupFuture;
        } else {
          cancelAck.complete();
          await stopping;
        }
        expect(own.readBusy, true);
        if (disposeFirst) {
          cancelAck.complete();
          await stopping;
        } else {
          disposeAck.complete();
          await c.cleanupFuture;
        }
        await pending;
        expect(own.readBusy, false);
        expect(h.calls, 0);
        expect(r.values, before);
        expect(r.updatesSeen, everyElement(isEmpty));
      },
    );
  }
  test(
    'failed Stop keeps diagnostics cleanup warning after verification',
    () async {
      final r = await comparisonRecords(), h = DiagnosticHost();
      final store = FramedDiagnosticsStore(r),
          c = framedDiagnostics(r, h, store);
      addTearDown(() async {
        h.cancellation = null;
        c.dispose();
        await c.cleanupFuture;
      });
      await c.load();
      await c.reviewSdk('/trusted/sdk');
      store.verifies = 0;
      store.hold = 'pre';
      store.fence = Completer<void>();
      h.cancellation = () async => throw StateError('private cancel');
      final pending = c.diagnose(c.request!);
      try {
        await waitUntil(() => store.entered == 'pre');
        await c.stop();
      } finally {
        store.fence!.complete();
        await pending;
      }
      expect(h.calls, 0);
      expect(h.cleanupConfirmed, isTrue);
      expect(c.cleanupUncertain, isTrue);
      expect(store.readBusy, isTrue);
      expect(c.canReview, isFalse);
      expect(c.error, contains('cleanup is unconfirmed'));
      expect(c.error, isNot(contains('private')));
    },
  );
  for (final lateCancel in [false, true]) {
    test(
      'failed original diagnostics cleanup remains sticky lateCancel=$lateCancel',
      () async {
        final r = await comparisonRecords(), h = DiagnosticHost();
        final store = FramedDiagnosticsStore(r),
            c = framedDiagnostics(r, h, store);
        await c.load();
        await c.reviewSdk('/trusted/sdk');
        store.verifies = 0;
        store.hold = 'pre';
        store.fence = Completer<void>();
        final cancelAck = Completer<void>(), disposeAck = Completer<void>();
        h.cancellation = () => cancelAck.future;
        h.disposal = () => disposeAck.future;
        final pending = c.diagnose(c.request!);
        await waitUntil(() => store.entered == 'pre');
        final stopping = c.stop();
        await waitUntil(() => h.cancels == 1);
        c.dispose();
        await waitUntil(() => h.disposals == 1);
        if (lateCancel) {
          disposeAck.complete();
          await c.cleanupFuture;
          cancelAck.completeError(StateError('private late cancel'));
        } else {
          cancelAck.complete();
          await stopping;
          disposeAck.completeError(StateError('private late dispose'));
        }
        await stopping;
        await c.cleanupFuture;
        store.fence!.complete();
        await pending;
        expect(c.cleanupUncertain, true);
        expect(store.readBusy, true);
        expect(
          () => ImportedDartDiagnosticsStore(r).acquire(),
          throwsStateError,
        );
        store.release(
          store.acquired!,
        ); // Reconcile only this fixture's original token.
      },
    );
  }
  test(
    'lost original diagnostics token never releases replacement owner',
    () async {
      final r = await comparisonRecords(), h = DiagnosticHost();
      final store = FramedDiagnosticsStore(r),
          c = framedDiagnostics(r, h, store);
      await c.load();
      await c.reviewSdk('/trusted/sdk');
      store.verifies = 0;
      store.hold = 'pre';
      store.fence = Completer<void>();
      final before = Map.of(r.values), pending = c.diagnose(c.request!);
      await waitUntil(() => store.entered == 'pre');
      store.release(store.acquired!);
      final replacement = ImportedDartDiagnosticsStore(r),
          token = replacement.acquire();
      try {
        store.fence!.complete();
        await pending;
        c.dispose();
        await c.cleanupFuture;
        replacement.requireLease(token);
        expect(c.cleanupUncertain, true);
        expect(h.calls, 0);
        expect(r.values, before);
      } finally {
        replacement.release(token);
      }
    },
  );
  test(
    'coalesced automatic diagnostics cleanup announces Stop immediately',
    () async {
      final r = await comparisonRecords(), h = DiagnosticHost();
      final store = FramedDiagnosticsStore(r),
          c = framedDiagnostics(r, h, store);
      await c.load();
      await c.reviewSdk('/trusted/sdk');
      final ack = Completer<void>();
      h.cancellation = () => ack.future;
      h.onRead = () {
        h.clean = false;
      };
      h.fail = true;
      final pending = c.diagnose(c.request!);
      await waitUntil(() => h.cancels == 1);
      expect(c.canStop, true);
      var notifications = 0;
      c.addListener(() {
        notifications++;
      });
      final stopping = c.stop();
      expect(c.canStop, false);
      expect(notifications, 1);
      expect(c.busy, true);
      await c.stop();
      expect(h.cancels, 1);
      ack.complete();
      await stopping;
      await pending;
      expect(store.readBusy, false);
      expect(c.resultCurrent, false);
      expect(r.updatesSeen, everyElement(isEmpty));
      c.dispose();
      await c.cleanupFuture;
    },
  );
  for (final fromStop in [false, true]) {
    test(
      'diagnostics notification retirement is safe fromStop=$fromStop',
      () async {
        final r = await comparisonRecords(), h = DiagnosticHost();
        final store = FramedDiagnosticsStore(r),
            c = framedDiagnostics(r, h, store);
        await c.load();
        await c.reviewSdk('/trusted/sdk');
        store.verifies = 0;
        store.hold = 'pre';
        store.fence = Completer<void>();
        final errors = <Object>[], oldHandler = FlutterError.onError;
        FlutterError.onError = (details) => errors.add(details.exception);
        addTearDown(() => FlutterError.onError = oldHandler);
        c.addListener(() {
          if (fromStop ? c.busy && !c.canStop : c.canStop) c.dispose();
        });
        final pending = c.diagnose(c.request!);
        if (fromStop) {
          await waitUntil(() => store.entered == 'pre');
          await c.stop();
        }
        store.fence!.complete();
        await pending;
        await c.cleanupFuture;
        expect(errors, isEmpty);
        expect(c.isDisposed, true);
        expect(store.readBusy, false);
        expect(h.calls, 0);
        expect(h.disposals, 1);
        expect(r.updatesSeen, everyElement(isEmpty));
      },
    );
  }
  for (final phase in ['post', 'postAck']) {
    test(
      'Stop during settled-host $phase preserves historical observation and ownership',
      () async {
        final r = await comparisonRecords(), h = DiagnosticHost();
        final store = FramedDiagnosticsStore(r),
            c = framedDiagnostics(r, h, store);
        await c.load();
        await c.reviewSdk('/trusted/sdk');
        await c.diagnose(c.request!);
        final old = c.lastObserved, before = Map.of(r.values);
        await c.load();
        await c.reviewSdk('/trusted/sdk');
        store.verifies = 0;
        store.hold = phase;
        store.fence = Completer<void>();
        final pending = c.diagnose(c.request!);
        await waitUntil(() => store.entered == phase);
        await c.stop();
        expect(c.busy, true);
        expect(c.canStop, false);
        expect(store.readBusy, true);
        expect(
          () => ImportedDartDiagnosticsStore(r).acquire(),
          throwsStateError,
        );
        store.fence!.complete();
        await pending;
        expect(c.lastObserved, same(old));
        expect(c.result, same(old));
        expect(c.resultCurrent, false);
        expect(store.readBusy, false);
        expect(r.values, before);
        expect(r.updatesSeen, everyElement(isEmpty));
        c.dispose();
        await c.cleanupFuture;
      },
    );
  }
  test(
    'SDK review busy notification retires safely without dispatch',
    () async {
      final records = await comparisonRecords(), host = DiagnosticHost();
      final store = FramedDiagnosticsStore(records),
          c = framedDiagnostics(records, host, store);
      await c.load();
      final errors = <Object>[],
          oldHandler = FlutterError.onError,
          before = Map.of(records.values);
      FlutterError.onError = (details) => errors.add(details.exception);
      addTearDown(() => FlutterError.onError = oldHandler);
      c.addListener(() {
        if (c.canStop) c.dispose();
      });
      await c.reviewSdk('/trusted/sdk');
      await c.cleanupFuture;
      expect(errors, isEmpty);
      expect(host.reviews, 0);
      expect(host.calls, 0);
      expect(store.readBusy, false);
      expect(records.values, before);
    },
  );
  test('local observation save notification disposal adds no source lease or helper replay', () async {
    final records = await comparisonRecords(), host = DiagnosticHost();
    final store = FramedDiagnosticsStore(records),
        c = framedDiagnostics(records, host, store);
    await c.load();
    await c.reviewSdk('/trusted/sdk');
    await c.diagnose(c.request!);
    final selected = c.prepareObservationSave()!,
        before = Map.of(records.values),
        token = store.acquired,
        calls = host.calls,
        reviews = host.reviews;
    final errors = <Object>[], oldHandler = FlutterError.onError;
    FlutterError.onError = (details) => errors.add(details.exception);
    addTearDown(() => FlutterError.onError = oldHandler);
    c.addListener(() {
      if (c.saving) c.dispose();
    });
    expect(await c.saveObservation(selected, consent: true), false);
    await c.cleanupFuture;
    expect(errors, isEmpty);
    expect(store.acquired, same(token));
    expect(store.readBusy, false);
    expect(host.calls, calls);
    expect(host.reviews, reviews);
    expect(records.values, before);
    expect(c.canStop, false);
  });
}

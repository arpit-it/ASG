// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';
import 'dart:convert';

import 'imported_dart_diagnostics_test.dart' show supportDiagnosticsFixture;

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:asg/controllers/imported_dart_diagnostics_controller.dart';
import 'package:asg/models/imported_commit_edit_comparison.dart';
import 'package:asg/models/imported_dart_diagnostics.dart';
import 'package:asg/services/imported_dart_diagnostics_host.dart';
import 'package:asg/services/imported_dart_diagnostics_store.dart';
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
  int reviews = 0, calls = 0;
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
  Future<void> dispose() => cancel();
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

void main() {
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
}

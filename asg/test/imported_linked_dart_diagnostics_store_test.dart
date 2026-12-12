// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:asg/services/imported_linked_dart_diagnostics_store.dart';
import 'package:asg/services/imported_linked_commit_edit_comparison_store.dart';
import 'package:asg/services/imported_linked_commit_edit_store.dart';
import 'package:asg/services/imported_linked_commit_copy_store.dart';
import 'package:asg/models/runtime_setup.dart';
import 'package:asg/services/inspected_folder_store.dart';
import 'package:asg/models/imported_linked_commit_edit_comparison_request.dart';
import 'package:asg/models/imported_linked_commit_edit_comparison_observation.dart';

import 'imported_linked_dart_diagnostics_test.dart'
    show Fixture, reviewObservation;
import 'imported_linked_commit_edit_comparison_store_test.dart'
    show Records, ready;
import 'imported_linked_commit_edit_comparison_observation_test.dart'
    show receipt;

ImportedLinkedDartDiagnosticsStore storeFor(
  Records records, {
  Future<ImportedLinkedCommitEditComparisonRequest> Function(
    LinkedComparisonSelectionJob,
  )?
  runner,
}) => ImportedLinkedDartDiagnosticsStore(
  records,
  selectionRunner:
      runner ?? (job) async => runLinkedComparisonSelectionJob(job),
);
Records recordsForDiagnosticFixture(Fixture fixture) {
  final c = fixture.compared;
  return Records()
    ..values.addAll({
      ImportedLinkedCommitCopyStore.key(c.root): c.copyHistory.recordJson,
      ImportedLinkedCommitEditStore.key(c.root): c.editHistory.recordJson,
      InspectedFolderStore.key: jsonEncode([c.root]),
      ImportedLinkedCommitEditComparisonStore.runtimeKey: jsonEncode(
        RuntimeSetup(python: c.python).toJson(),
      ),
    });
}

void main() {
  test('eligible captured manifest freezes peer identities without widening the default', () async {
    final f = Fixture(capturedSupport: true),
        records = recordsForDiagnosticFixture(Fixture(capturedSupport: true));
    final store = storeFor(records), lease = store.acquire();
    final before = Map.of(records.values);
    final selected = await store.select(
      f.compared,
      f.observed,
      lease: lease,
      alive: () {},
    );
    final frozen = store.capturedSupportManifest(selected);
    expect(frozen.files.single.path, 'lib/helper.dart');
    final review = store.sdkReviewRequest(
      selected,
      sdkRoot: '/installed/dart-sdk',
      reviewId: 'a' * 32,
      lease: lease,
    );
    final plain = store.diagnosticsRequest(
      selected,
      sdkReviewRequest: review,
      sdkReviewObservation: reviewObservation(review),
      runId: 'b' * 32,
      lease: lease,
    );
    final captured = store.diagnosticsRequest(
      selected,
      sdkReviewRequest: review,
      sdkReviewObservation: reviewObservation(review),
      runId: 'c' * 32,
      lease: lease,
      includeCapturedSupport: true,
    );
    expect(plain.supportManifest, isNull);
    expect(captured.supportManifest!.recordJson, frozen.recordJson);
    expect(captured.digest, isNot(plain.digest));
    expect(records.values, before);
    expect(records.writes, everyElement(isEmpty));
    store.release(lease);
  });

  test('current four-input selection holds shared lease and constructs exact SDK/diagnostic scopes with zero writes', () async {
    final f = Fixture(),
        records = ready(),
        store = storeFor(records),
        lease = store.acquire(),
        before = Map.of(records.values);
    final selected = await store.select(
      f.compared,
      f.observed,
      lease: lease,
      alive: () {},
    );
    expect(selected.request.matches(f.compared), true);
    expect(selected.inputs.length, 4);
    expect(() => selected.inputs.clear(), throwsUnsupportedError);
    await store.verify(selected, () {}, lease: lease);
    final review = store.sdkReviewRequest(
      selected,
      sdkRoot: '/installed/dart-sdk',
      reviewId: 'a' * 32,
      lease: lease,
    );
    final diagnostic = store.diagnosticsRequest(
      selected,
      sdkReviewRequest: review,
      sdkReviewObservation: reviewObservation(review),
      runId: 'b' * 32,
      lease: lease,
    );
    expect(diagnostic.matches(f.diagnostics(reviewed: review)), true);
    expect(diagnostic.supportManifest, isNull);
    expect(
      () => store.diagnosticsRequest(
        selected,
        sdkReviewRequest: review,
        sdkReviewObservation: reviewObservation(review),
        runId: 'c' * 32,
        lease: lease,
        includeCapturedSupport: true,
      ),
      throwsFormatException,
    );

    expect(
      () => ImportedLinkedCommitEditStore(records).acquire(),
      throwsStateError,
    );
    expect(records.values, before);
    expect(records.writes, everyElement(isEmpty));
    store.release(lease);
    expect(store.readBusy, false);
  });
  test(
    'each durable input mutation during selection refuses without writes',
    () async {
      final f = Fixture();
      for (final key in ready().values.keys) {
        final records = ready(),
            gate = Completer<void>(),
            store = storeFor(
              records,
              runner: (job) async {
                await gate.future;
                return runLinkedComparisonSelectionJob(job);
              },
            ),
            lease = store.acquire();
        final pending = store.select(
          f.compared,
          f.observed,
          lease: lease,
          alive: () {},
        );
        records.values[key] = 'changed';
        gate.complete();
        await expectLater(pending, throwsStateError);
        expect(records.writes, isEmpty);
        store.release(lease);
      }
    },
  );
  test('corrupt histories and folder/runtime loss remain unchanged and cannot admit a scope', () async {
    final f = Fixture();
    for (final key in ready().values.keys) {
      final records = ready()..values[key] = 'corrupt',
          store = storeFor(records),
          lease = store.acquire(),
          before = Map.of(records.values);
      await expectLater(
        store.select(f.compared, f.observed, lease: lease, alive: () {}),
        throwsA(anything),
      );
      expect(records.values, before);
      expect(records.writes, isEmpty);
      store.release(lease);
    }
  });
  test(
    'foreign or nonmatching comparison receipt cannot join current journals',
    () async {
      final f = Fixture(),
          records = ready(),
          store = storeFor(records),
          lease = store.acquire();
      final data = receipt(f.compared)
        ..['status'] = 'refused'
        ..['reason'] = 'unavailable';
      for (final k
          in ImportedLinkedCommitEditComparisonRequest.observationFacts) {
        data[k] = null;
      }
      final refused = ImportedLinkedCommitEditComparisonObservation.fromJson(
        jsonEncode(data),
        request: f.compared,
      );
      await expectLater(
        store.select(f.compared, refused, lease: lease, alive: () {}),
        throwsStateError,
      );
      store.release(lease);
    },
  );
  test(
    'verification fences final CAS mutations and stale store factories refuse',
    () async {
      final f = Fixture(),
          records = ready(),
          store = storeFor(records),
          lease = store.acquire();
      final selected = await store.select(
        f.compared,
        f.observed,
        lease: lease,
        alive: () {},
      );
      records.beforeCommit = () =>
          records.values[InspectedFolderStore.key] = '[]';
      await expectLater(
        store.verify(selected, () {}, lease: lease),
        throwsStateError,
      );
      expect(
        () => store.sdkReviewRequest(
          selected,
          sdkRoot: '/sdk',
          reviewId: 'a' * 32,
          lease: lease,
        ),
        throwsStateError,
      );
      store.release(lease);
      expect(records.writes, isEmpty);
    },
  );
  test('alive and foreign lease gates apply after async decoding', () async {
    final f = Fixture(), records = ready(), gate = Completer<void>();
    var alive = true;
    final store = storeFor(
          records,
          runner: (job) async {
            await gate.future;
            return runLinkedComparisonSelectionJob(job);
          },
        ),
        lease = store.acquire();
    final pending = store.select(
      f.compared,
      f.observed,
      lease: lease,
      alive: () {
        if (!alive) throw StateError('Disposed');
      },
    );
    alive = false;
    gate.complete();
    await expectLater(pending, throwsStateError);
    store.release(lease);
    await expectLater(
      store.select(f.compared, f.observed, lease: Object(), alive: () {}),
      throwsStateError,
    );
    expect(records.writes, isEmpty);
  });
}

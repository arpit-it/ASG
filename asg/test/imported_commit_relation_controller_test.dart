// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';
import 'dart:convert';

import 'package:asg/controllers/imported_index_controller.dart';
import 'package:asg/controllers/imported_workfile_controller.dart';
import 'package:asg/models/imported_head_index_observation.dart';
import 'package:asg/services/imported_index_store.dart';
import 'package:asg/services/imported_workfile_store.dart';
import 'package:asg/services/imported_head_index_store.dart';

import 'imported_head_index_observation_test.dart'
    show headIndexRequest, headIndexObservationData;
import 'imported_index_controller_test.dart' as baseline;
import 'imported_workfile_controller_test.dart' as previous;

import 'package:flutter_test/flutter_test.dart';
import 'package:asg/controllers/imported_commit_relation_controller.dart';
import 'package:asg/controllers/imported_head_index_controller.dart';
import 'package:asg/models/imported_commit_relation.dart';
import 'package:asg/services/imported_commit_relation_host.dart';
import 'package:asg/services/imported_commit_relation_store.dart';
import 'package:asg/services/public_git_ref_selection_store.dart';
import 'package:asg/services/inspected_folder_store.dart';
import 'package:asg/services/record_storage.dart';

import 'imported_plan_test.dart' show Records;

import 'imported_commit_relation_test.dart' show relationReply;
import 'imported_head_index_controller_test.dart'
    show journalController, HeadIndexHost;
import 'imported_index_controller_test.dart' show indexRecords;
import 'imported_commit_proposal_controller_test.dart' show ProposalRecords;
import 'public_git_ref_local_source_selection_test.dart' show publicLocalRecord;

class RelationHost implements ImportedCommitRelationHost {
  int calls = 0, cancels = 0;
  bool failCancel = false;
  bool clean = true, unknown = false, fail = false;
  Completer<void>? gate;
  void Function()? onRead;
  @override
  bool get supported => true;
  @override
  bool get cleanupConfirmed => clean;
  @override
  ImportedCommitRelationObservation? get lastObservation => null;
  @override
  Future<ImportedCommitRelationObservation> inspect(
    ImportedCommitRelationRequest r,
  ) async {
    calls++;
    onRead?.call();
    await gate?.future;
    if (fail) throw StateError('PRIVATE');
    return ImportedCommitRelationObservation.fromJson(
      jsonEncode(
        unknown
            ? {
                ...relationReply(r),
                'status': 'unknown',
                'reason': 'bounds',
                'relationship': 'unknown',
                'common_oid': null,
                'local_distance': null,
                'historical_distance': null,
                'commit_count': 0,
              }
            : relationReply(r),
      ),
      request: r,
    );
  }

  @override
  Future<void> cancel() async {
    cancels++;
    if (failCancel) throw StateError("private cancellation");
    clean = true;
    if (gate != null && !gate!.isCompleted) gate!.complete();
  }

  @override
  Future<void> dispose() => cancel();
}

Future<
  (
    ProposalRecords,
    ImportedHeadIndexController,
    RelationHost,
    ImportedCommitRelationController,
  )
>
relationFixture() async {
  final r = await indexRecords(),
      h = await journalController(r, HeadIndexHost());
  await h.inspect((await h.prepare())!, confirmed: true);
  r.values[PublicGitRefSelectionStore.key('/project')] = publicLocalRecord();
  final host = RelationHost(),
      c = ImportedCommitRelationController(
        head: h,
        store: ImportedCommitRelationStore(r),
        host: host,
      );
  addTearDown(() async {
    c.dispose();
    await c.cleanupFuture;
    h.dispose();
    await h.cleanupFuture;
  });
  return (r, h, host, c);
}

class SuppliedRelationHead extends ImportedHeadIndexController {
  SuppliedRelationHead(RecordStorage r, ImportedWorkfileController workfile)
    : super(
        root: '/project',
        store: ImportedHeadIndexStore(r),
        host: HeadIndexHost(),
        workfile: workfile,
      );
  final ImportedHeadIndexRequest evidenceRequest = headIndexRequest();
  late final evidence = ImportedHeadIndexObservation.fromJson(
    jsonEncode(headIndexObservationData(evidenceRequest)),
    request: evidenceRequest,
  );
  @override
  bool get observationCurrent => !isDisposed;
  @override
  ImportedHeadIndexRequest? get resultRequest => evidenceRequest;
  @override
  ImportedHeadIndexObservation? get observation => evidence;
}

Future<
  (
    ProposalRecords,
    ImportedHeadIndexController,
    RelationHost,
    ImportedCommitRelationController,
  )
>
relationWidgetFixture() async {
  final r = await indexRecords();
  final index = ImportedIndexController(
    root: '/project',
    store: ImportedIndexStore(r),
    host: baseline.IndexHost(),
  );
  final work = ImportedWorkfileController(
    root: '/project',
    store: ImportedWorkfileStore(r),
    host: previous.WorkfileHost(),
    index: index,
  );
  final h = SuppliedRelationHead(r, work), host = RelationHost();
  r.values[PublicGitRefSelectionStore.key('/project')] = publicLocalRecord();
  return (
    r,
    h,
    host,
    ImportedCommitRelationController(
      head: h,
      store: ImportedCommitRelationStore(r),
      host: host,
    ),
  );
}

void main() {
  test(
    'foreign records and plain nonconditional backend refuse before worker',
    () async {
      final (r, h, host, c) = await relationFixture();
      final foreign = ProposalRecords()..values.addAll(r.values);
      expect(
        () => ImportedCommitRelationController(
          head: h,
          store: ImportedCommitRelationStore(foreign),
          host: host,
        ),
        throwsStateError,
      );
      expect(host.calls, 0);
      final plain = Records()..values.addAll(r.values);
      final parent = SuppliedRelationHead(plain, h.workfile);
      final other = ImportedCommitRelationController(
        head: parent,
        store: ImportedCommitRelationStore(plain),
        host: host,
      );
      expect(await other.prepare(), isNull);
      expect(host.calls, 0);
      expect(plain.writes, 0);
      other.dispose();
      await other.cleanupFuture;
      parent.dispose();
      await parent.cleanupFuture;
      expect(c.isDisposed, false);
    },
  );

  test('preparing and cancelling grants no file read and does not write app records', () async {
    final (r, _, host, c) = await relationFixture();
    r.updatesSeen.clear();
    final before = Map.of(r.values);
    final request = await c.prepare();
    expect(request, isNotNull);
    expect(host.calls, 0);
    await c.inspect(request!, confirmed: false);
    expect(host.calls, 0);
    expect(r.values, before);
    expect(
      r.updatesSeen.every((v) => v.isEmpty),
      true,
    ); // Only zero-update durable fences are allowed.
  });
  test('exact changed deleted public, workspace and runtime refuse before dispatch', () async {
    for (final key in [
      PublicGitRefSelectionStore.key('/project'),
      InspectedFolderStore.key,
      'studio.runtimeSetup.v1',
    ]) {
      final (r, _, host, c) = await relationFixture();
      final request = (await c.prepare())!;
      r.values.remove(key);
      await c.inspect(request, confirmed: true);
      expect(host.calls, 0);
      expect(c.error, isNotNull);
    }
  });
  test(
    'late result cannot publish after exact public record changes',
    () async {
      final (r, _, host, c) = await relationFixture();
      final request = (await c.prepare())!;
      host.onRead = () => r.values[PublicGitRefSelectionStore.key('/project')] =
          '${publicLocalRecord()} ';
      await c.inspect(request, confirmed: true);
      expect(host.calls, 1);
      expect(c.observation, isNull);
      expect(c.error, isNotNull);
      expect(c.store.readBusy, false);
    },
  );
  test(
    'unknown and transport failure preserve previous successful evidence',
    () async {
      final (_, _, host, c) = await relationFixture();
      await c.inspect((await c.prepare())!, confirmed: true);
      final old = c.observation;
      host.unknown = true;
      await c.inspect((await c.prepare())!, confirmed: true);
      expect(c.observation!.observed, false);
      expect(c.observation!.localDistance, isNull);
      expect(c.lastObserved, same(old));
      expect(c.observationCurrent, true);
      host.fail = true;
      await c.inspect((await c.prepare())!, confirmed: true);
      expect(c.lastObserved, same(old));
      expect(c.observationCurrent, false);
    },
  );
  test(
    'failed relationship Stop retains warning and previous evidence',
    () async {
      final (records, _, host, c) = await relationFixture();
      await c.inspect((await c.prepare())!, confirmed: true);
      final previous = c.lastObserved!;
      final request = (await c.prepare())!;
      final gate = Completer<void>();
      records.gate = gate;
      host.failCancel = true;
      final pending = c.inspect(request, confirmed: true);
      try {
        await c.cancel();
        expect(
          c.error,
          contains('Could not confirm that the relationship check stopped'),
        );
      } finally {
        host.failCancel = false;
        gate.complete();
        await pending;
      }
      expect(
        c.error,
        contains('Could not confirm that the relationship check stopped'),
      );
      expect(c.error, isNot(contains('private')));
      expect(host.calls, 1);
      expect(c.cleanupUncertain, isTrue);
      expect(c.store.readBusy, isTrue);
      expect(c.canPrepare, isFalse);
      expect(c.lastObserved, same(previous));
      expect(c.observationCurrent, isFalse);
    },
  );
  test(
    'Stop during verification prevents dispatch and permits retry',
    () async {
      final (records, _, host, c) = await relationFixture();
      final request = (await c.prepare())!;
      final gate = Completer<void>();
      records.gate = gate;
      final pending = c.inspect(request, confirmed: true);
      try {
        await c.cancel();
        expect(c.error, contains('stopped'));
        expect(c.store.readBusy, isTrue);
      } finally {
        gate.complete();
        await pending;
      }
      expect(host.calls, 0);
      expect(host.cancels, 1);
      expect(c.error, contains('stopped'));
      expect(c.store.readBusy, isFalse);
      records.gate = null;
      await c.inspect((await c.prepare())!, confirmed: true);
      expect(c.error, isNull);
      expect(c.observationCurrent, isTrue);
    },
  );
  test(
    'Stop and reentrant disposal retain output and release only settled worker',
    () async {
      final (_, _, host, c) = await relationFixture();
      await c.inspect((await c.prepare())!, confirmed: true);
      final old = c.observation;
      host.gate = Completer();
      final request = (await c.prepare())!;
      final pending = c.inspect(request, confirmed: true);
      while (host.calls < 2) {
        await Future<void>.delayed(Duration.zero);
      }
      await c.cancel();
      await pending;
      expect(c.error, contains('stopped'));
      expect(c.observation, same(old));
      expect(c.observationCurrent, false);
      expect(c.store.readBusy, false);
      host.gate = null;
      c.addListener(() {
        if (c.busy) c.dispose();
      });
      await c.prepare();
      await c.cleanupFuture;
      expect(c.isDisposed, true);
      expect(host.calls, 2);
    },
  );
  test(
    'withdrawn HEAD and pending atomic acknowledgement cannot publish',
    () async {
      final (r, h, host, c) = await relationFixture();
      final request = (await c.prepare())!;
      final gate = Completer<void>();
      r.gate = gate;
      final pending = c.inspect(request, confirmed: true);
      h.setCommonRoot('/changed');
      gate.complete();
      await pending;
      expect(host.calls, 0);
      expect(c.observation, isNull);
      expect(c.error, isNotNull);
    },
  );
}

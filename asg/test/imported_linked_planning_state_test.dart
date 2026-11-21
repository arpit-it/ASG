// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:asg/controllers/imported_plan_controller.dart';
import 'package:asg/controllers/imported_head_index_controller.dart';
import 'package:asg/controllers/imported_linked_commit_source_controller.dart';
import 'package:asg/models/imported_commit_context.dart';
import 'package:asg/models/imported_linked_commit_context.dart';
import 'package:asg/models/imported_linked_commit_source_history.dart';
import 'package:asg/models/requirements_board.dart';
import 'package:asg/services/imported_linked_commit_source_store.dart';
import 'package:asg/services/imported_plan_store.dart';
import 'package:asg/services/requirements_store.dart';
import 'package:asg/services/record_storage.dart';
import 'package:asg/services/inspected_folder_store.dart';

import 'imported_commit_proposal_controller_test.dart' show ProposalRecords;
import 'imported_commit_copy_controller_test.dart' show waitUntil;
import 'imported_index_controller_test.dart' show indexRecords;
import 'imported_linked_commit_source_controller_test.dart'
    show SourceHost, readyHead, sourceController, readSource, closeSource;
import 'imported_linked_commit_context_test.dart'
    show planningInspection, planningSource;

Future<
  ({
    ProposalRecords records,
    ImportedHeadIndexController head,
    ImportedLinkedCommitSourceController source,
    SourceHost host,
  })
>
readyPlanning() async {
  final records = await indexRecords(), host = SourceHost();
  final head = await readyHead(records);
  final source = sourceController(records, head, host);
  await readSource(source);
  expect(source.error, null);
  records.updatesSeen.clear();
  return (records: records, head: head, source: source, host: host);
}

Future<ImportedLinkedCommitContext> handoff(
  ImportedLinkedCommitSourceController source,
) async {
  final context = await source.preparePlanning(planningInspection());
  expect(context, isNotNull);
  final result = await source.reviewPlanning(context!, confirmed: true);
  expect(result, same(context));
  return result!;
}

void replaceHistory(ProposalRecords records) {
  final record = planningSource(id: 'b');
  records.values[ImportedLinkedCommitSourceStore.key(
    '/project',
  )] = ImportedLinkedCommitSourceHistory(
    latest: record,
    lastObserved: record,
  ).recordJson;
}

class NonAtomic implements RecordStorage {
  NonAtomic(this.records);
  final ProposalRecords records;
  int writes = 0;
  @override
  String? getString(String key) => records.getString(key);
  @override
  Future<bool> setString(String key, String value) async {
    writes++;
    return records.setString(key, value);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('planning handoff is exact one-use app-only consent without another source read or write', () async {
    final f = await readyPlanning(),
        before = Map<String, String>.of((await indexRecords()).values);
    final values = Map.of(f.records.values), calls = f.host.calls;
    final cancelled = await f.source.preparePlanning(planningInspection());
    expect(cancelled, isNotNull);
    expect(f.source.confirming, true);
    expect(await f.source.reviewPlanning(cancelled!, confirmed: false), null);
    expect(await f.source.reviewPlanning(cancelled, confirmed: true), null);
    final selected = await f.source.preparePlanning(planningInspection());
    final restored = ImportedLinkedCommitContext.restore(selected!.recordJson);
    expect(await f.source.reviewPlanning(restored, confirmed: true), null);
    expect(
      await f.source.reviewPlanning(selected, confirmed: true),
      same(selected),
    );
    expect(await f.source.reviewPlanning(selected, confirmed: true), null);
    expect(f.host.calls, calls);
    expect(f.records.values, values);
    expect(f.records.updatesSeen, everyElement(isEmpty));
    for (final entry in before.entries) {
      expect(f.records.values[entry.key], entry.value);
    }
    expect(f.source.store.readBusy, false);
    closeSource(f.source, f.head);
  });
  test('historical reopened or latest refused source cannot hand off cached success', () async {
    final f = await readyPlanning();
    f.source.dispose();
    await Future<void>.delayed(Duration.zero);
    final host = SourceHost();
    final reopened =
        ImportedLinkedCommitSourceController(
            root: '/project',
            head: f.head,
            store: ImportedLinkedCommitSourceStore(f.records),
            host: host,
            readId: () => 'e' * 32,
          )
          ..setCommit('b' * 40)
          ..setPaths(['lib/main.dart']);
    expect(reopened.lastObserved, isNotNull);
    expect(reopened.canPreparePlanning, false);
    expect(await reopened.preparePlanning(planningInspection()), null);
    expect(host.calls, 0);
    await readSource(reopened);
    expect(reopened.canPreparePlanning, true);
    host.refused = true;
    await readSource(reopened);
    expect(reopened.lastObserved!.observed, true);
    expect(reopened.observation!.observed, false);
    expect(reopened.canPreparePlanning, false);
    expect(await reopened.preparePlanning(planningInspection()), null);
    closeSource(reopened, f.head);
  });
  test('history runtime requirements parent and selection changes invalidate a pending review', () async {
    for (final mode in [
      'history',
      'runtime',
      'requirements',
      'head',
      'commit',
      'paths',
    ]) {
      final f = await readyPlanning();
      final context = await f.source.preparePlanning(planningInspection());
      if (mode == 'history') replaceHistory(f.records);
      if (mode == 'runtime') {
        f.records.values[ImportedLinkedCommitSourceStore.runtimeKey] = '{}';
      }
      if (mode == 'requirements') {
        f.records.values[RequirementsStore.key(
          InspectedFolderStore.workspaceId('/project'),
        )] = jsonEncode(
          RequirementsBoard(revision: 1).toJson(),
        );
      }
      if (mode == 'head') f.head.setCommonRoot('/other');
      if (mode == 'commit') f.source.setCommit('d' * 40);
      if (mode == 'paths') f.source.setPaths(['lib/other.dart']);
      expect(
        await f.source.reviewPlanning(context!, confirmed: true),
        null,
        reason: mode,
      );
      expect(f.host.calls, 1);
      expect(
        f.records.values.containsKey(ImportedPlanStore.key('/project')),
        false,
      );
      expect(f.source.store.readBusy, false);
      closeSource(f.source, f.head);
    }
  });
  test('Stop disposal and final idle notification cannot return a pending planning capture', () async {
    for (final mode in [
      'stop-prepare',
      'dispose-prepare',
      'stop-review',
      'dispose-review',
      'idle-dispose',
    ]) {
      final f = await readyPlanning();
      ImportedLinkedCommitContext? selected;
      if (mode.endsWith('review') || mode == 'idle-dispose') {
        selected = await f.source.preparePlanning(planningInspection());
      }
      if (mode != 'idle-dispose') f.records.gate = Completer();
      var armed = false;
      if (mode == 'idle-dispose') {
        f.source.addListener(() {
          if (armed && !f.source.busy) {
            f.source.dispose();
          }
        });
        armed = true;
      }
      final pending = selected == null
          ? f.source.preparePlanning(planningInspection())
          : f.source.reviewPlanning(selected, confirmed: true);
      if (mode != 'idle-dispose') {
        await waitUntil(() => f.source.busy && f.source.store.readBusy);
        if (mode.startsWith('stop')) {
          await f.source.cancel();
        } else {
          f.source.dispose();
        }
        f.records.gate!.complete();
      }
      expect(await pending, null, reason: mode);
      expect(f.host.calls, 1);
      expect(f.source.store.readBusy, false);
      expect(f.records.updatesSeen, everyElement(isEmpty));
      closeSource(f.source, f.head);
    }
  });
  test('typed snapshot saves linked context and a new read cannot reuse old approval or legacy proposal route', () async {
    final f = await readyPlanning();
    final captured = await handoff(f.source);
    final plan = ImportedPlanController(
      '/project',
      ImportedPlanStore(f.records, capturedLinkedCommit: captured),
      inspection: planningInspection(),
    );
    await plan.load();
    expect(plan.capturedLinkedCommit, same(captured));
    expect(plan.capturedCommit, null);
    expect(plan.capturedSource, null);
    await plan.saveDraft('Review linked historical bytes');
    expect(plan.error, null);
    expect(plan.plan!.context, captured.recordJson);
    expect(plan.current, true);
    expect(plan.approved, false);
    await plan.decide(true);
    expect(plan.approved, true);
    expect(plan.canReviewCommittedProposal, false);
    final oldRaw = f.records.getString(ImportedPlanStore.key('/project'));
    await readSource(f.source);
    expect(plan.approved, false);
    final next = await handoff(f.source);
    expect(next.digest, isNot(captured.digest));
    final reopened = ImportedPlanController(
      '/project',
      ImportedPlanStore(f.records, capturedLinkedCommit: next),
      inspection: planningInspection(),
    );
    await reopened.load();
    expect(reopened.approved, false);
    expect(reopened.canReviewCommittedProposal, false);
    await reopened.decide(true);
    expect(reopened.approved, false);
    expect(f.records.getString(ImportedPlanStore.key('/project')), oldRaw);
    await reopened.saveDraft('Review new read identity');
    expect(reopened.error, null);
    expect(reopened.plan!.context, next.recordJson);
    expect(reopened.approved, false);
    await reopened.decide(true);
    expect(reopened.approved, true);
    expect(reopened.canReviewCommittedProposal, false);
    expect(f.host.calls, 2);
    plan.dispose();
    reopened.dispose();
    closeSource(f.source, f.head);
  });
  test('shared read ownership atomic storage and save failures preserve the previous plan', () async {
    final f = await readyPlanning();
    final captured = await handoff(f.source);
    final store = ImportedPlanStore(f.records, capturedLinkedCommit: captured);
    final plan = ImportedPlanController(
      '/project',
      store,
      inspection: planningInspection(),
    );
    await plan.load();
    await plan.saveDraft('Previous draft');
    expect(plan.error, null);
    final before = f.records.getString(ImportedPlanStore.key('/project'));
    final token = f.source.store.acquire();
    await plan.saveDraft('Blocked by other source worker');
    expect(f.records.getString(ImportedPlanStore.key('/project')), before);
    f.source.store.release(token);
    f.records.failWrites = true;
    await plan.saveDraft('Failed save');
    expect(f.records.getString(ImportedPlanStore.key('/project')), before);
    f.records.failWrites = false;
    final nonAtomic = NonAtomic(f.records);
    final unsupported = ImportedPlanStore(
      nonAtomic,
      capturedLinkedCommit: captured,
    );
    await expectLater(
      unsupported.save(
        planningInspection(),
        plan.plan,
        'No atomic grant',
        approved: false,
      ),
      throwsStateError,
    );
    expect(nonAtomic.writes, 0);
    expect(ImportedLinkedCommitSourceStore(nonAtomic).readBusy, false);
    expect(f.source.store.readBusy, false);
    plan.dispose();
    closeSource(f.source, f.head);
  });
  test('pending plan saves fence source history runtime folder requirements and disposal atomically', () async {
    for (final mode in [
      'history',
      'runtime',
      'folder',
      'requirements',
      'dispose',
    ]) {
      final f = await readyPlanning();
      final captured = await handoff(f.source);
      final plan = ImportedPlanController(
        '/project',
        ImportedPlanStore(f.records, capturedLinkedCommit: captured),
        inspection: planningInspection(),
      );
      await plan.load();
      await plan.saveDraft('Previous');
      final old = f.records.getString(ImportedPlanStore.key('/project'));
      f.records.updatesSeen.clear();
      f.records.writeGate = Completer();
      final pending = plan.saveDraft('Unconfirmed update');
      await waitUntil(() => f.records.updatesSeen.any((v) => v.isNotEmpty));
      if (mode == 'history') replaceHistory(f.records);
      if (mode == 'runtime') {
        f.records.values[ImportedLinkedCommitSourceStore.runtimeKey] = '{}';
      }
      if (mode == 'folder') f.records.values[InspectedFolderStore.key] = '[]';
      if (mode == 'requirements') {
        f.records.values[RequirementsStore.key(
          InspectedFolderStore.workspaceId('/project'),
        )] = jsonEncode(
          RequirementsBoard(revision: 1).toJson(),
        );
      }
      if (mode == 'dispose') plan.dispose();
      f.records.writeGate!.complete();
      await pending;
      expect(
        f.records.getString(ImportedPlanStore.key('/project')),
        old,
        reason: mode,
      );
      expect(f.source.store.readBusy, false);
      expect(f.host.calls, 1);
      if (!plan.isDisposed) plan.dispose();
      closeSource(f.source, f.head);
    }
  });
  test(
    'store rejects incomplete source snapshots and mixed capture types',
    () async {
      final f = await readyPlanning();
      final context = await handoff(f.source);
      expect(
        () => f.source.store.readPlanning(
          source: context.sourceRecord,
          inspection: planningInspection(),
          expectedInputs: {},
        ),
        throwsStateError,
      );
      final old = ImportedCommitContext.capture(
        inspection: planningInspection(),
        requirements: RequirementsBoard(),
        request: context.sourceRecord.request.commitRequest,
        observation: context.sourceRecord.observation.source!,
      );
      expect(
        () => ImportedPlanStore(
          f.records,
          capturedCommit: old,
          capturedLinkedCommit: context,
        ),
        throwsArgumentError,
      );
      closeSource(f.source, f.head);
    },
  );
  test(
    'another worker acquired by final notification prevents planning handoff',
    () async {
      final f = await readyPlanning();
      final context = await f.source.preparePlanning(planningInspection());
      Object? otherLease;
      var armed = true;
      f.source.addListener(() {
        if (armed && !f.source.busy) {
          armed = false;
          otherLease = f.source.store.acquire();
        }
      });
      expect(await f.source.reviewPlanning(context!, confirmed: true), null);
      expect(f.source.store.readBusy, true);
      f.source.store.release(otherLease!);
      closeSource(f.source, f.head);
    },
  );
}

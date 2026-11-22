// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:asg/models/imported_linked_commit_copy_request.dart';
import 'package:asg/models/imported_linked_commit_edit_request.dart';
import 'package:asg/models/imported_linked_commit_edit_record.dart';
import 'package:asg/models/imported_linked_commit_copy_recheck_request.dart';
import 'package:asg/models/imported_linked_commit_copy_recheck_observation.dart';
import 'package:asg/services/imported_linked_commit_copy_store.dart';
import 'package:asg/services/imported_linked_commit_edit_store.dart';
import 'package:asg/services/studio_database.dart';
import 'package:asg/services/inspected_folder_store.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sembast/sembast_io.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'imported_linked_commit_proposal_state_test.dart'
    show readyPreview, PreviewFixture, changeInput;
import 'imported_linked_commit_context_test.dart' show planningInspection;
import 'imported_linked_commit_copy_observation_test.dart'
    show linkedCopyReceipt;
import 'imported_linked_commit_copy_recheck_observation_test.dart'
    show linkedRecheckReceiptData;
import 'imported_linked_commit_edit_observation_test.dart'
    show linkedEditReceipt;
import 'imported_linked_commit_edit_request_test.dart'
    show editBasis, editRequest;

Future<PreviewFixture> readyOriginalCopy() async {
  final f = await readyPreview();
  await f.c.preview(
    'lib/main.dart',
    '${f.context.files.single.source.text}// replacement\r\n',
  );
  await f.c.save(f.c.proposal!);
  final copies = ImportedLinkedCommitCopyStore(f.records),
      selected = copies.read(planningInspection());
  final r = ImportedLinkedCommitCopyRequest.create(
    saved: selected.saved,
    destination: '/owned-output',
    attemptId: 'a' * 32,
  );
  final token = copies.acquire();
  try {
    final pending = await copies.begin(
      selected,
      r,
      DateTime.utc(2026, 11, 22),
      () {},
      lease: token,
    );
    await copies.complete(
      pending,
      r,
      linkedCopyReceipt(r),
      DateTime.utc(2026, 11, 22),
      () {},
      lease: token,
    );
  } finally {
    copies.release(token);
  }
  f.records.updatesSeen.clear();
  return f;
}

ImportedLinkedCommitEditRequest selectedRequest(
  ImportedLinkedCommitEditSelection s,
) {
  final read = ImportedLinkedCommitCopyRecheckRequest.create(
    history: s.copyHistory,
    python: s.python,
    recheckId: 'b' * 32,
  );
  final observed = ImportedLinkedCommitCopyRecheckObservation.fromJson(
    jsonEncode(linkedRecheckReceiptData(read)),
    request: read,
  );
  return ImportedLinkedCommitEditRequest.create(
    copyHistory: s.copyHistory,
    saved: s.saved,
    currentPlan: s.saved.plan,
    reviewed: read,
    observation: observed,
    python: s.python,
    destination: '/proposal-output',
    attemptId: 'd' * 32,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final at = DateTime.utc(2026, 11, 22);
  test('pending is durable before possible dispatch, receipt completes and old source/copy/comparison remain unchanged', () async {
    final f = await readyOriginalCopy(),
        store = ImportedLinkedCommitEditStore(
          (await readyOriginalCopy()).records,
        );
    final own = ImportedLinkedCommitEditStore(f.records), token = own.acquire();
    addTearDown(() => own.release(token));
    final selected = await own.read(planningInspection(), lease: token),
        r = selectedRequest(await own.read(planningInspection(), lease: token));
    final before = Map.of(f.records.values);
    final pending = await own.begin(selected, r, at, () {}, lease: token);
    expect(
      (await own.history('/project')).record.latest!.phase,
      ImportedLinkedCommitEditPhase.pending,
    );
    expect(pending.history.canBegin, false);
    expect(() => pending.inputs.clear(), throwsUnsupportedError);
    expect(
      f.records.getString(ImportedLinkedCommitCopyStore.key('/project')),
      before[ImportedLinkedCommitCopyStore.key('/project')],
    );
    final done = await own.complete(
      pending,
      r,
      linkedEditReceipt(r),
      at,
      () {},
      lease: token,
    );
    expect(done.lastPrepared!.request.digest, r.digest);
    expect(f.calls(), 1);
    expect(store.readBusy, false);
    for (final key in before.keys) {
      expect(f.records.values[key], before[key]);
    }
    expect(
      ImportedLinkedCommitEditStore.prefix,
      isNot('studio.importedCommitEdit.v1.'),
    );
  });
  test('all changed current inputs prevent pending publication and preserve original history', () async {
    for (final mode in [
      'source',
      'runtime',
      'folder',
      'requirements',
      'plan-text',
      'plan-time',
      'plan-decision',
      'history',
    ]) {
      final f = await readyOriginalCopy(),
          store = ImportedLinkedCommitEditStore(
            (await readyOriginalCopy()).records,
          );
      final own = ImportedLinkedCommitEditStore(f.records),
          token = own.acquire();
      try {
        final selected = await own.read(planningInspection(), lease: token),
            r = selectedRequest(
              await own.read(planningInspection(), lease: token),
            );
        changeInput(f.records, mode);
        await expectLater(
          own.begin(selected, r, at, () {}, lease: token),
          throwsStateError,
          reason: mode,
        );
        expect((await own.history('/project')).record.attempts, isEmpty);
        expect(store.readBusy, false);
      } finally {
        own.release(token);
      }
    }
  });
  test(
    'codec gap changed journal and disposal cannot publish pending work',
    () async {
      for (final mode in ['input', 'disposed', 'lease']) {
        final f = await readyOriginalCopy();
        var alive = true;
        final gate = Completer<void>();
        final own = ImportedLinkedCommitEditStore(
              f.records,
              journalRunner: (job) async {
                if (job.action == LinkedEditJournalAction.begin) {
                  await gate.future;
                }
                return runLinkedEditJournalJob(job);
              },
            ),
            token = ImportedLinkedCommitCopyStore(f.records).acquire();
        final selected = await own.read(planningInspection(), lease: token),
            r = selectedRequest(
              await own.read(planningInspection(), lease: token),
            );
        final future = own.begin(selected, r, at, () {
          if (!alive) throw StateError('disposed');
        }, lease: token);
        await Future<void>.delayed(Duration.zero);
        if (mode == 'input') changeInput(f.records, 'plan-time');
        if (mode == 'disposed') alive = false;
        if (mode == 'lease') own.release(token);
        gate.complete();
        await expectLater(future, throwsStateError);
        expect((await own.history('/project')).record.attempts, isEmpty);
        own.release(token);
      }
    },
  );
  test('transaction authorization repeats disposal lease and input fences after await', () async {
    for (final mode in ['input', 'disposed', 'lease', 'failed']) {
      final f = await readyOriginalCopy(),
          own = ImportedLinkedCommitEditStore(
            (await readyOriginalCopy()).records,
          );
      final store = ImportedLinkedCommitEditStore(f.records),
          token = store.acquire();
      var alive = true;
      final selected = await store.read(planningInspection(), lease: token),
          r = selectedRequest(
            await store.read(planningInspection(), lease: token),
          );
      f.records.writeGate = Completer<void>();
      final future = store.begin(selected, r, at, () {
        if (!alive) throw StateError('disposed');
      }, lease: token);
      while (f.records.updatesSeen.isEmpty) {
        await Future<void>.delayed(Duration.zero);
      }
      if (mode == 'input') changeInput(f.records, 'plan-time');
      if (mode == 'disposed') alive = false;
      if (mode == 'lease') store.release(token);
      if (mode == 'failed') f.records.failWrites = true;
      f.records.writeGate!.complete();
      await expectLater(future, throwsStateError);
      expect((await store.history('/project')).record.attempts, isEmpty);
      expect(own.readBusy, false);
      store.release(token);
    }
  });
  test('failed completion preserves durable pending; recovery outlives changed plan without promotion', () async {
    final f = await readyOriginalCopy(),
        store = ImportedLinkedCommitEditStore(
          (await readyOriginalCopy()).records,
        );
    final own = ImportedLinkedCommitEditStore(f.records), token = own.acquire();
    addTearDown(() => own.release(token));
    final selected = await own.read(planningInspection(), lease: token),
        r = selectedRequest(await own.read(planningInspection(), lease: token));
    final pending = await own.begin(selected, r, at, () {}, lease: token),
        raw = pending.history.recordJson;
    f.records.failWrites = true;
    await expectLater(
      own.complete(pending, r, linkedEditReceipt(r), at, () {}, lease: token),
      throwsStateError,
    );
    expect(
      f.records.getString(ImportedLinkedCommitEditStore.key('/project')),
      raw,
    );
    f.records.failWrites = false;
    changeInput(f.records, 'plan-time');
    await expectLater(
      own.complete(pending, r, linkedEditReceipt(r), at, () {}, lease: token),
      throwsStateError,
    );
    final recovered = await own.recover(
      pending,
      r,
      linkedEditReceipt(r),
      at,
      () {},
      lease: token,
    );
    expect(recovered.latest!.phase, ImportedLinkedCommitEditPhase.unconfirmed);
    expect(recovered.lastPrepared, isNull);
    final ack = await own.acknowledge(
      await own.history('/project'),
      at,
      () {},
      lease: token,
    );
    expect(ack.latest!.phase, ImportedLinkedCommitEditPhase.unconfirmed);
    expect(ack.lastPrepared, isNull);
    expect(store.readBusy, false);
  });
  test('history-only reads need no current approval/runtime; async changed/corrupt records are retained', () async {
    final r = editRequest(editBasis()),
        pending = ImportedLinkedCommitEditRecord.empty('/project')
            .begin(editRequest(editBasis()), at);
    final f = await readyOriginalCopy();
    f.records.values.clear();
    f.records.values[ImportedLinkedCommitEditStore.key('/project')] =
        pending.recordJson;
    final own = ImportedLinkedCommitEditStore(f.records),
        read = await own.history('/project');
    expect(read.record.latest!.request.digest, r.digest);
    f.records.values[ImportedLinkedCommitEditStore.key('/project')] =
        'corrupt raw';
    await expectLater(own.history('/project'), throwsStateError);
    expect(
      f.records.values[ImportedLinkedCommitEditStore.key('/project')],
      'corrupt raw',
    );
    final changing = ImportedLinkedCommitEditStore(
      f.records,
      journalRunner: (job) async {
        final value = runLinkedEditJournalJob(job);
        f.records.values[ImportedLinkedCommitEditStore.key('/project')] =
            'changed during codec';
        return value;
      },
    );
    f.records.values[ImportedLinkedCommitEditStore.key('/project')] =
        pending.recordJson;
    await expectLater(changing.history('/project'), throwsStateError);
  });
  test('production database reopens retained proofs and preserves corrupt/foreign scoped rows', () async {
    final made = await Directory.systemTemp.createTemp(
          'asg-linked-edit-state-',
        ),
        base = Directory(await Directory(made.path).resolveSymbolicLinks());
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    var db = await databaseFactoryIo.openDatabase('${base.path}/app.db');
    try {
      var records = await StudioDatabase.migrate(db, prefs);
      final r = editRequest(editBasis()),
          pending = ImportedLinkedCommitEditRecord.empty('/project')
              .begin(editRequest(editBasis()), at),
          key = ImportedLinkedCommitEditStore.key('/project');
      await InspectedFolderStore(records).save('/project');
      await records.setString(key, pending.recordJson);
      final scoped = StoreRef<String, String>('records'),
          bad = ImportedLinkedCommitEditStore.key('/bad'),
          foreign = ImportedLinkedCommitEditStore.key('/foreign');
      await scoped.record(bad).put(db, 'corrupt owned journal');
      await scoped.record(foreign).put(db, pending.recordJson);
      await db.close();
      db = await databaseFactoryIo.openDatabase('${base.path}/app.db');
      records = await StudioDatabase.migrate(db, prefs);
      final restored = (await ImportedLinkedCommitEditStore(
        records,
      ).history('/project')).record;
      expect(restored.latest!.request.digest, r.digest);
      expect(
        restored.latest!.request.copyHistory.recordJson,
        r.copyHistory.recordJson,
      );
      expect(restored.lastPrepared, isNull);
      expect(InspectedFolderStore(records).load(), contains('/project'));
      for (final root in ['/bad', '/foreign']) {
        await expectLater(
          ImportedLinkedCommitEditStore(records).history(root),
          throwsStateError,
        );
      }
      expect(await scoped.record(bad).get(db), 'corrupt owned journal');
      expect(await scoped.record(foreign).get(db), pending.recordJson);
    } finally {
      await db.close();
      await base.delete(recursive: true);
    }
  });
}

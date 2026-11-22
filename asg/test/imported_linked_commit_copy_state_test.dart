// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';
import 'dart:io';

import 'package:sembast/sembast_io.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:asg/services/inspected_folder_store.dart';

import 'imported_linked_commit_copy_request_test.dart' show linkedCopyIntent;

import 'package:flutter_test/flutter_test.dart';
import 'package:asg/models/imported_linked_commit_copy_request.dart';
import 'package:asg/models/imported_linked_commit_copy_record.dart';
import 'package:asg/services/imported_linked_commit_copy_store.dart';
import 'package:asg/services/imported_linked_commit_proposal_store.dart';
import 'package:asg/services/studio_database.dart';

import 'imported_linked_commit_proposal_state_test.dart'
    show readyPreview, changeInput;
import 'imported_linked_commit_context_test.dart' show planningInspection;
import 'imported_linked_commit_copy_observation_test.dart'
    show linkedCopyReceipt;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final at = DateTime.utc(2026, 11, 22);
  test('pending is committed atomically before possible host work and separate from comparison', () async {
    final f = await readyPreview();
    await f.c.preview('lib/main.dart', '// replacement');
    await f.c.save(f.c.proposal!);
    final store = ImportedLinkedCommitCopyStore(f.records),
        selected = ImportedLinkedCommitCopyStore(f.records)
            .read(planningInspection());
    final r = ImportedLinkedCommitCopyRequest.create(
      saved: selected.saved,
      destination: '/owned-output',
      attemptId: 'a' * 32,
    );
    final lease = store.acquire();
    addTearDown(() => store.release(lease));
    final pending = await store.begin(selected, r, at, () {}, lease: lease);
    expect(
      store.history('/project').record.latest!.phase,
      ImportedLinkedCommitCopyPhase.pending,
    );
    expect(pending.history.canBegin, false);
    expect(
      f.records.getString(ImportedLinkedCommitProposalStore.key('/project')),
      selected.saved.encode(),
    );
    final done = await store.complete(
      pending,
      r,
      linkedCopyReceipt(r),
      at,
      () {},
      lease: lease,
    );
    expect(done.lastPrepared!.request.digest, r.digest);
    expect(f.calls(), 1); // Existing read fixture only, no copy/model host.
    expect(
      ImportedLinkedCommitCopyStore.prefix,
      isNot('studio.importedCommitCopy.v1.'),
    );
  });
  test('each current input mutation invalidates pending admission and preserves history', () async {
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
      final f = await readyPreview();
      await f.c.preview('lib/main.dart', '// replacement');
      await f.c.save(f.c.proposal!);
      final store = ImportedLinkedCommitCopyStore(f.records),
          selected = ImportedLinkedCommitCopyStore(f.records)
              .read(planningInspection());
      final r = ImportedLinkedCommitCopyRequest.create(
        saved: selected.saved,
        destination: '/owned-output',
        attemptId: 'a' * 32,
      );
      final lease = store.acquire();
      changeInput(f.records, mode);
      await expectLater(
        store.begin(selected, r, at, () {}, lease: lease),
        throwsStateError,
        reason: mode,
      );
      expect(store.history('/project').record.attempts, isEmpty);
      store.release(lease);
    }
  });
  test(
    'transaction gap disposal and lost worker lease refuse writes',
    () async {
      for (final mode in ['changed', 'disposed', 'lease', 'failure']) {
        final f = await readyPreview();
        await f.c.preview('lib/main.dart', '// replacement');
        await f.c.save(f.c.proposal!);
        final store = ImportedLinkedCommitCopyStore(f.records),
            selected = ImportedLinkedCommitCopyStore(f.records)
                .read(planningInspection());
        final r = ImportedLinkedCommitCopyRequest.create(
          saved: selected.saved,
          destination: '/owned-output',
          attemptId: 'a' * 32,
        );
        final lease = store.acquire();
        var alive = true;
        f.records.writeGate = Completer<void>();
        final future = store.begin(selected, r, at, () {
          if (!alive) throw StateError('disposed');
        }, lease: lease);
        await Future<void>.delayed(Duration.zero);
        if (mode == 'changed') changeInput(f.records, 'plan-time');
        if (mode == 'disposed') alive = false;
        if (mode == 'lease') store.release(lease);
        if (mode == 'failure') f.records.failWrites = true;
        f.records.writeGate!.complete();
        await expectLater(future, throwsStateError);
        expect(store.history('/project').record.attempts, isEmpty);
        store.release(lease);
      }
    },
  );
  test('recovery survives changed plan without promoting receipt and CAS retains durable pending on failure', () async {
    final f = await readyPreview();
    await f.c.preview('lib/main.dart', '// replacement');
    await f.c.save(f.c.proposal!);
    final store = ImportedLinkedCommitCopyStore(f.records),
        selected = ImportedLinkedCommitCopyStore(f.records)
            .read(planningInspection());
    final r = ImportedLinkedCommitCopyRequest.create(
      saved: selected.saved,
      destination: '/owned-output',
      attemptId: 'a' * 32,
    );
    final lease = store.acquire();
    addTearDown(() => store.release(lease));
    final pending = await store.begin(selected, r, at, () {}, lease: lease);
    final raw = store.history('/project').record.recordJson;
    changeInput(f.records, 'plan-time');
    await expectLater(
      store.complete(pending, r, linkedCopyReceipt(r), at, () {}, lease: lease),
      throwsStateError,
    );
    expect(store.history('/project').record.recordJson, raw);
    f.records.failWrites = true;
    await expectLater(
      store.recover(pending, r, linkedCopyReceipt(r), at, () {}, lease: lease),
      throwsStateError,
    );
    expect(store.history('/project').record.recordJson, raw);
    f.records.failWrites = false;
    final recovered = await store.recover(
      pending,
      r,
      linkedCopyReceipt(r),
      at,
      () {},
      lease: lease,
    );
    expect(recovered.latest!.phase, ImportedLinkedCommitCopyPhase.unconfirmed);
    expect(recovered.lastPrepared, isNull);
    await store.acknowledge(store.history('/project'), at, () {}, lease: lease);
    expect(
      store.history('/project').record.latest!.phase,
      ImportedLinkedCommitCopyPhase.unconfirmed,
    );
  });
  test('database registry validates linked copy root and refuses malformed records', () {
    final key = ImportedLinkedCommitCopyStore.key('/project'),
        value = ImportedLinkedCommitCopyRecord.empty('/project').recordJson;
    StudioDatabase.validate(key, value);
    expect(
      () => StudioDatabase.validate(
        ImportedLinkedCommitCopyStore.key('/other'),
        value,
      ),
      throwsFormatException,
    );
    expect(() => StudioDatabase.validate(key, '{}'), throwsFormatException);
  });
  test('actual database reopen retains pending comparison and scopes corrupt foreign histories', () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final base = await Directory.systemTemp.createTemp('asg-linked-copy-db-');
    var db = await databaseFactoryIo.openDatabase('${base.path}/app.db');
    final scoped = StoreRef<String, String>('records');
    try {
      var records = await StudioDatabase.migrate(db, prefs);
      await InspectedFolderStore(records).save('/project');
      final r = linkedCopyIntent(),
          key = ImportedLinkedCommitCopyStore.key('/project');
      final pending = ImportedLinkedCommitCopyRecord.empty('/project')
          .begin(r, at);
      await records.setString(key, pending.recordJson);
      await expectLater(
        records.setString(key, 'corrupt replacement'),
        throwsFormatException,
      );
      final badKey = ImportedLinkedCommitCopyStore.key('/bad'),
          foreignKey = ImportedLinkedCommitCopyStore.key('/foreign');
      await scoped.record(badKey).put(db, 'corrupt owned journal');
      await scoped.record(foreignKey).put(db, pending.recordJson);
      await db.close();
      db = await databaseFactoryIo.openDatabase('${base.path}/app.db');
      records = await StudioDatabase.migrate(db, prefs);
      final reopened = ImportedLinkedCommitCopyStore(records)
          .history('/project')
          .record;
      expect(reopened.needsRecovery, true);
      expect(reopened.latest!.request.saved.encode(), r.saved.encode());
      expect(reopened.lastPrepared, isNull);
      expect(InspectedFolderStore(records).load(), contains('/project'));
      for (final root in ['/bad', '/foreign']) {
        expect(
          () => ImportedLinkedCommitCopyStore(records).history(root),
          throwsStateError,
        );
      }
      expect(await scoped.record(badKey).get(db), 'corrupt owned journal');
      expect(await scoped.record(foreignKey).get(db), pending.recordJson);
    } finally {
      await db.close();
      await base.delete(recursive: true);
    }
  });
}

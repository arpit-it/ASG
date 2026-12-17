// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';
import 'dart:io';

import 'package:sembast/sembast_io.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:asg/services/studio_database.dart';
import 'package:asg/services/imported_linked_commit_source_store.dart';
import 'package:asg/services/imported_plan_store.dart';
import 'package:asg/services/imported_joint_commit_proposal_store.dart';
import 'package:asg/services/requirements_store.dart';
import 'package:asg/services/public_git_ref_selection_store.dart';

import 'package:asg/models/imported_joint_commit_copy_record.dart';
import 'package:asg/models/runtime_setup.dart';
import 'package:asg/services/imported_joint_commit_copy_recheck_store.dart';
import 'package:asg/services/imported_joint_commit_copy_store.dart';
import 'package:asg/services/imported_commit_copy_recheck_store.dart';
import 'package:asg/services/inspected_folder_store.dart';
import 'package:asg/services/record_storage.dart';
import 'package:asg/services/runtime_setup_store.dart';
import 'package:flutter_test/flutter_test.dart';

import 'imported_joint_commit_copy_recheck_observation_test.dart'
    show jointRecheckIntent;
import 'imported_joint_commit_copy_recheck_request_test.dart'
    show jointSecondRequest;

class JointRecheckRecords implements ConditionalRecordStorage {
  final values = <String, String>{};
  final updatesSeen = <Map<String, String>>[];
  Completer<void>? gate;
  bool fail = false;
  void Function()? afterCommit, onGet, beforeAuthorize;
  String? trigger;
  @override
  String? getString(String key) {
    final value = values[key];
    if (key == trigger) {
      trigger = null;
      onGet?.call();
    }
    return value;
  }

  @override
  Future<bool> setString(String key, String value) async {
    values[key] = value;
    return true;
  }

  @override
  Future<void> commitRecords({
    required Map<String, String?> expected,
    required Map<String, String> updates,
    required void Function() authorize,
  }) async {
    final hook = beforeAuthorize;
    beforeAuthorize = null;
    hook?.call();
    authorize();
    await gate?.future;
    if (fail || expected.entries.any((e) => values[e.key] != e.value)) {
      throw StateError('transaction refused');
    }
    authorize();
    updatesSeen.add(Map.of(updates));
    values.addAll(updates);
    afterCommit?.call();
  }
}

class PlainRecheckRecords implements RecordStorage {
  PlainRecheckRecords(this.values);
  final Map<String, String> values;
  int reads = 0, writes = 0;
  @override
  String? getString(String key) {
    reads++;
    return values[key];
  }

  @override
  Future<bool> setString(String key, String value) async {
    writes++;
    return true;
  }
}

Future<JointRecheckRecords> jointRecheckRecords() async {
  final records = JointRecheckRecords();
  await InspectedFolderStore(records).save('/project');
  await RuntimeSetupStore(records)
      .save(const RuntimeSetup(python: '/trusted/python3'));
  records.values[ImportedJointCommitCopyStore.key('/project')] =
      jointRecheckIntent().history.recordJson;
  records.updatesSeen.clear();
  return records;
}

void main() {
  test('plain storage cannot admit read consent or produce writes', () async {
    final seeded = await jointRecheckRecords(),
        plain = PlainRecheckRecords(seeded.values);
    final store = ImportedJointCommitCopyRecheckStore(plain),
        lease = store.acquire();
    try {
      expect(
        () => store.read('/project', 'a' * 32, lease: lease),
        throwsStateError,
      );
      expect(plain.writes, 0);
      expect(plain.reads, 0);
    } finally {
      store.release(lease);
    }
  });
  test(
    'real database cold reopen rechecks historical journal with zero mutations',
    () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final dir = await Directory.systemTemp.createTemp(
        'asg-joint-recheck-db-',
      );
      final path = '${dir.path}/records.db';
      var db = await databaseFactoryIo.openDatabase(path);
      final rows = StoreRef<String, String>('records');
      try {
        var actual = await StudioDatabase.migrate(db, prefs);
        final seeded = await jointRecheckRecords();
        for (final entry in seeded.values.entries) {
          await actual.setString(entry.key, entry.value);
        }
        await db.close();
        db = await databaseFactoryIo.openDatabase(path);
        actual = await StudioDatabase.migrate(db, prefs);
        final before = {
          for (final row in await rows.find(db)) row.key: row.value,
        };
        final store = ImportedJointCommitCopyRecheckStore(actual),
            lease = store.acquire();
        try {
          final selected = store.read('/project', 'a' * 32, lease: lease);
          expect(
            selected.request.prepared.request.documentContextDigest,
            isNotEmpty,
          );
          await store.verify(selected, () {}, lease: lease);
          expect({
            for (final row in await rows.find(db)) row.key: row.value,
          }, before);
        } finally {
          store.release(lease);
        }
      } finally {
        await db.close();
        await dir.delete(recursive: true);
      }
    },
  );
  test('optional historical current inputs freeze independently and refuse mid-CAS changes', () async {
    for (final key in [
      ImportedLinkedCommitSourceStore.key('/project'),
      ImportedPlanStore.key('/project'),
      ImportedJointCommitProposalStore.key('/project'),
      RequirementsStore.key(InspectedFolderStore.workspaceId('/project')),
      PublicGitRefSelectionStore.key('/project'),
    ]) {
      final records = await jointRecheckRecords();
      records.values[key] = 'different historical current snapshot';
      final store = ImportedJointCommitCopyRecheckStore(records),
          lease = store.acquire();
      try {
        final selected = store.read('/project', 'a' * 32, lease: lease);
        await store.verify(selected, () {}, lease: lease);
        records.gate = Completer<void>();
        final pending = store.verify(selected, () {}, lease: lease);
        records.values[key] = 'changed during CAS';
        records.gate!.complete();
        await expectLater(pending, throwsStateError);
        expect(records.updatesSeen.every((u) => u.isEmpty), isTrue);
      } finally {
        store.release(lease);
      }
    }
  });
  test(
    'last durable getter withdrawal is checked after record reads',
    () async {
      final records = await jointRecheckRecords(),
          store = ImportedJointCommitCopyRecheckStore(
            await jointRecheckRecords(),
          );
      final own = ImportedJointCommitCopyRecheckStore(records),
          lease = own.acquire();
      try {
        final selected = own.read('/project', 'a' * 32, lease: lease);
        var alive = true;
        records.trigger = selected.inputs.keys.last;
        records.onGet = () {
          alive = false;
        };
        await expectLater(
          own.verify(selected, () {
            if (!alive) throw StateError('retired');
          }, lease: lease),
          throwsStateError,
        );
        expect(records.updatesSeen, isEmpty);
        expect(store.readBusy, isFalse);
      } finally {
        own.release(lease);
      }
    },
  );
  test('foreign store selection refuses before durable admission', () async {
    final records = await jointRecheckRecords();
    final first = ImportedJointCommitCopyRecheckStore(records),
        second = ImportedJointCommitCopyRecheckStore(records);
    final lease = first.acquire();
    try {
      final selected = first.read('/project', 'a' * 32, lease: lease);
      await expectLater(
        second.verify(selected, () {}, lease: lease),
        throwsStateError,
      );
      expect(records.updatesSeen, isEmpty);
    } finally {
      first.release(lease);
    }
  });
  test('exact saved history folder and current runtime use only zero-update CAS and shared lease', () async {
    final r = await jointRecheckRecords(),
        s = ImportedJointCommitCopyRecheckStore(await jointRecheckRecords());
    final store = ImportedJointCommitCopyRecheckStore(r), token = storeToken(r);
    addTearDown(() => store.release(token));
    final before = Map.of(r.values);
    final selected = store.read('/project', 'a' * 32, lease: token);
    expect(selected.inputs.length, 8);
    expect(() => selected.inputs.clear(), throwsUnsupportedError);
    await store.verify(selected, () {}, lease: token);
    await store.verify(
      selected,
      () {},
      lease: token,
    ); // before and after future host
    expect(r.values, before);
    expect(r.updatesSeen.length, 2);
    expect(r.updatesSeen.every((m) => m.isEmpty), true);
    expect(store.readBusy, true);
    expect(s.readBusy, false);
    expect(() => ImportedCommitCopyRecheckStore(r).acquire(), throwsStateError);
    store.release(token);
    expect(
      () => store.read('/project', 'a' * 32, lease: token),
      throwsStateError,
    );
    expect(store.readBusy, false);
  });
  test('history-only read survives missing runtime and registration without native IO', () async {
    final r = await jointRecheckRecords(),
        store = ImportedJointCommitCopyRecheckStore(
          await jointRecheckRecords(),
        );
    final own = ImportedJointCommitCopyRecheckStore(r),
        raw = own.history('/project').record.recordJson;
    r.values.remove(ImportedJointCommitCopyRecheckStore.runtimeKey);
    r.values.remove(InspectedFolderStore.key);
    expect(own.history('/project').record.recordJson, raw);
    expect(store.history('/project').record.recordJson, raw);
    expect(r.updatesSeen, isEmpty);
  });
  test('each saved input change and corrupt unresolved history refuse without writes', () async {
    for (final key in [
      ImportedJointCommitCopyStore.key('/project'),
      ImportedJointCommitCopyRecheckStore.runtimeKey,
      InspectedFolderStore.key,
    ]) {
      final r = await jointRecheckRecords(),
          store = ImportedJointCommitCopyRecheckStore(
            await jointRecheckRecords(),
          );
      final own = ImportedJointCommitCopyRecheckStore(r), token = own.acquire();
      final selected = own.read('/project', 'a' * 32, lease: token);
      r.values[key] = 'changed';
      await expectLater(
        own.verify(selected, () {}, lease: token),
        throwsA(anything),
      );
      expect(r.updatesSeen, isEmpty);
      own.release(token);
      expect(store.readBusy, false);
    }
    final r = await jointRecheckRecords(),
        own = ImportedJointCommitCopyRecheckStore(await jointRecheckRecords());
    final store = ImportedJointCommitCopyRecheckStore(r),
        token = store.acquire(),
        key = ImportedJointCommitCopyStore.key('/project');
    addTearDown(() => store.release(token));
    final ready = jointRecheckIntent().history;
    for (final raw in [
      null,
      'private corrupt raw',
      ready.begin(jointSecondRequest(), DateTime.utc(2026, 11, 22)).recordJson,
    ]) {
      if (raw == null) {
        r.values.remove(key);
      } else {
        r.values[key] = raw;
      }
      expect(
        () => store.read('/project', 'a' * 32, lease: token),
        throwsA(anything),
      );
      expect(r.values[key], raw);
    }
    expect(r.updatesSeen, isEmpty);
    expect(own.readBusy, false);
  });
  test('transaction gaps fence input changes disposal released lease failures and post-commit races', () async {
    for (final mode in ['input', 'disposed', 'lease', 'failed', 'after']) {
      final r = await jointRecheckRecords(),
          store = ImportedJointCommitCopyRecheckStore(
            await jointRecheckRecords(),
          );
      final own = ImportedJointCommitCopyRecheckStore(r), token = own.acquire();
      final selected = own.read('/project', 'a' * 32, lease: token),
          before = Map.of(r.values);
      r.gate = Completer<void>();
      var alive = true;
      final future = own.verify(selected, () {
        if (!alive) throw StateError('disposed');
      }, lease: token);
      await Future<void>.delayed(Duration.zero);
      if (mode == 'input') r.values[InspectedFolderStore.key] = 'changed';
      if (mode == 'disposed') alive = false;
      if (mode == 'lease') own.release(token);
      if (mode == 'failed') r.fail = true;
      if (mode == 'after') {
        r.afterCommit = () => r.values[InspectedFolderStore.key] = 'changed';
      }
      r.gate!.complete();
      await expectLater(future, throwsStateError);
      expect(
        r.values[ImportedJointCommitCopyStore.key('/project')],
        before[ImportedJointCommitCopyStore.key('/project')],
      );
      expect(r.updatesSeen.every((m) => m.isEmpty), true);
      own.release(token);
      expect(store.readBusy, false);
    }
  });
  test('mismatched clicked journal and new recovery never retarget a reviewed request', () async {
    final r = await jointRecheckRecords(),
        store = ImportedJointCommitCopyRecheckStore(r),
        token = storeToken(r);
    addTearDown(() => store.release(token));
    expect(
      () => store.read(
        '/project',
        'a' * 32,
        lease: token,
        expectedHistoryDigest: 'f' * 64,
      ),
      throwsStateError,
    );
    final selected = store.read('/project', 'a' * 32, lease: token);
    final old = ImportedJointCommitCopyRecord.decode(
      r.values[ImportedJointCommitCopyStore.key('/project')]!,
    );
    r.values[ImportedJointCommitCopyStore.key('/project')] = old
        .begin(jointSecondRequest(), DateTime.utc(2026, 11, 22))
        .recordJson;
    await expectLater(
      store.verify(selected, () {}, lease: token),
      throwsA(anything),
    );
    expect(r.updatesSeen, isEmpty);
  });
}

Object storeToken(JointRecheckRecords records) =>
    ImportedJointCommitCopyRecheckStore(records).acquire();

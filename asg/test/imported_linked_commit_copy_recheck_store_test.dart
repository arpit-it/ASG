// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';

import 'package:asg/models/imported_linked_commit_copy_record.dart';
import 'package:asg/models/runtime_setup.dart';
import 'package:asg/services/imported_linked_commit_copy_recheck_store.dart';
import 'package:asg/services/imported_linked_commit_copy_store.dart';
import 'package:asg/services/imported_commit_copy_recheck_store.dart';
import 'package:asg/services/inspected_folder_store.dart';
import 'package:asg/services/record_storage.dart';
import 'package:asg/services/runtime_setup_store.dart';
import 'package:flutter_test/flutter_test.dart';

import 'imported_linked_commit_copy_recheck_observation_test.dart'
    show linkedRecheckIntent;
import 'imported_linked_commit_copy_request_test.dart' show linkedCopyIntent;

class LinkedRecheckRecords implements ConditionalRecordStorage {
  final values = <String, String>{};
  final updatesSeen = <Map<String, String>>[];
  Completer<void>? gate;
  bool fail = false;
  void Function()? afterCommit;
  @override
  String? getString(String key) => values[key];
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

Future<LinkedRecheckRecords> linkedRecheckRecords() async {
  final records = LinkedRecheckRecords();
  await InspectedFolderStore(records).save('/project');
  await RuntimeSetupStore(records)
      .save(const RuntimeSetup(python: '/trusted/python3'));
  records.values[ImportedLinkedCommitCopyStore.key('/project')] =
      linkedRecheckIntent().history.recordJson;
  records.updatesSeen.clear();
  return records;
}

void main() {
  test('exact saved history folder and current runtime use only zero-update CAS and shared lease', () async {
    final r = await linkedRecheckRecords(),
        s = ImportedLinkedCommitCopyRecheckStore(await linkedRecheckRecords());
    final store = ImportedLinkedCommitCopyRecheckStore(r),
        token = storeToken(r);
    addTearDown(() => store.release(token));
    final before = Map.of(r.values);
    final selected = store.read('/project', 'a' * 32, lease: token);
    expect(selected.inputs.length, 3);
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
    final r = await linkedRecheckRecords(),
        store = ImportedLinkedCommitCopyRecheckStore(
          await linkedRecheckRecords(),
        );
    final own = ImportedLinkedCommitCopyRecheckStore(r),
        raw = own.history('/project').record.recordJson;
    r.values.remove(ImportedLinkedCommitCopyRecheckStore.runtimeKey);
    r.values.remove(InspectedFolderStore.key);
    expect(own.history('/project').record.recordJson, raw);
    expect(store.history('/project').record.recordJson, raw);
    expect(r.updatesSeen, isEmpty);
  });
  test('each saved input change and corrupt unresolved history refuse without writes', () async {
    for (final key in [
      ImportedLinkedCommitCopyStore.key('/project'),
      ImportedLinkedCommitCopyRecheckStore.runtimeKey,
      InspectedFolderStore.key,
    ]) {
      final r = await linkedRecheckRecords(),
          store = ImportedLinkedCommitCopyRecheckStore(
            await linkedRecheckRecords(),
          );
      final own = ImportedLinkedCommitCopyRecheckStore(r),
          token = own.acquire();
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
    final r = await linkedRecheckRecords(),
        own = ImportedLinkedCommitCopyRecheckStore(
          await linkedRecheckRecords(),
        );
    final store = ImportedLinkedCommitCopyRecheckStore(r),
        token = store.acquire(),
        key = ImportedLinkedCommitCopyStore.key('/project');
    addTearDown(() => store.release(token));
    final ready = linkedRecheckIntent().history;
    for (final raw in [
      null,
      'private corrupt raw',
      ready
          .begin(linkedCopyIntent(id: 'b' * 32), DateTime.utc(2026, 11, 22))
          .recordJson,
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
      final r = await linkedRecheckRecords(),
          store = ImportedLinkedCommitCopyRecheckStore(
            await linkedRecheckRecords(),
          );
      final own = ImportedLinkedCommitCopyRecheckStore(r),
          token = own.acquire();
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
        r.values[ImportedLinkedCommitCopyStore.key('/project')],
        before[ImportedLinkedCommitCopyStore.key('/project')],
      );
      expect(r.updatesSeen.every((m) => m.isEmpty), true);
      own.release(token);
      expect(store.readBusy, false);
    }
  });
  test('mismatched clicked journal and new recovery never retarget a reviewed request', () async {
    final r = await linkedRecheckRecords(),
        store = ImportedLinkedCommitCopyRecheckStore(r),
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
    final old = ImportedLinkedCommitCopyRecord.decode(
      r.values[ImportedLinkedCommitCopyStore.key('/project')]!,
    );
    r.values[ImportedLinkedCommitCopyStore.key('/project')] = old
        .begin(linkedCopyIntent(id: 'b' * 32), DateTime.utc(2026, 11, 22))
        .recordJson;
    await expectLater(
      store.verify(selected, () {}, lease: token),
      throwsA(anything),
    );
    expect(r.updatesSeen, isEmpty);
  });
}

Object storeToken(LinkedRecheckRecords records) =>
    ImportedLinkedCommitCopyRecheckStore(records).acquire();

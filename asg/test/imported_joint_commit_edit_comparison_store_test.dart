// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:sembast/sembast_io.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:asg/services/studio_database.dart';
import 'package:asg/services/imported_linked_commit_source_store.dart';
import 'package:asg/services/imported_joint_commit_proposal_store.dart';
import 'package:asg/services/imported_plan_store.dart';
import 'package:asg/services/requirements_store.dart';
import 'package:asg/services/public_git_ref_selection_store.dart';

import 'package:flutter_test/flutter_test.dart';
import 'package:asg/models/runtime_setup.dart';
import 'package:asg/services/imported_joint_commit_copy_store.dart';
import 'package:asg/services/imported_joint_commit_edit_store.dart';
import 'package:asg/services/imported_joint_commit_edit_comparison_store.dart';
import 'package:asg/services/inspected_folder_store.dart';
import 'package:asg/services/record_storage.dart';

import 'imported_joint_commit_edit_comparison_request_test.dart' show intent;

class Records implements ConditionalRecordStorage {
  final values = <String, String>{};
  final writes = <Map<String, String>>[];
  void Function()? beforeCommit, onGet;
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
    throw StateError('No writes permitted.');
  }

  @override
  Future<void> commitRecords({
    required Map<String, String?> expected,
    required Map<String, String> updates,
    required void Function() authorize,
  }) async {
    beforeCommit?.call();
    authorize();
    if (expected.entries.any((e) => values[e.key] != e.value)) {
      throw StateError('CAS changed.');
    }
    writes.add(Map.of(updates));
    if (updates.isNotEmpty) {
      throw StateError('Comparison cannot write.');
    }
  }
}

class PlainRecords implements RecordStorage {
  int reads = 0, writes = 0;
  @override
  String? getString(String key) {
    reads++;
    return null;
  }

  @override
  Future<bool> setString(String key, String value) async {
    writes++;
    return true;
  }
}

Records ready() {
  final r = intent(), records = Records();
  records.values.addAll({
    ImportedJointCommitCopyStore.key(r.root): r.copyHistory.recordJson,
    ImportedJointCommitEditStore.key(r.root): r.editHistory.recordJson,
    InspectedFolderStore.key: jsonEncode([r.root]),
    ImportedJointCommitEditComparisonStore.runtimeKey: jsonEncode(
      RuntimeSetup(python: r.python).toJson(),
    ),
  });
  return records;
}

void main() {
  test('plain storage refuses before durable reads or writes', () async {
    final records = PlainRecords(),
        store = ImportedJointCommitEditComparisonStore(PlainRecords());
    final own = ImportedJointCommitEditComparisonStore(records),
        lease = own.acquire(),
        r = intent();
    try {
      await expectLater(
        own.read(
          r.root,
          lease: lease,
          selectedAttemptId: r.editAttemptId,
          comparisonId: r.comparisonId,
          alive: () {},
        ),
        throwsStateError,
      );
      expect(records.reads, 0);
      expect(records.writes, 0);
      expect(store.readBusy, isFalse);
    } finally {
      own.release(lease);
    }
  });

  test('real cold database pair reopens with one zero-update verification and unchanged physical map', () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final dir = await Directory.systemTemp.createTemp(
      'asg-joint-comparison-db-',
    );
    final databasePath = '${dir.path}/records.db';
    var db = await databaseFactoryIo.openDatabase(databasePath);
    final rows = StoreRef<String, String>('records');
    try {
      var actual = await StudioDatabase.migrate(db, prefs);
      for (final entry in ready().values.entries) {
        await actual.setString(entry.key, entry.value);
      }
      await db.close();
      db = await databaseFactoryIo.openDatabase(databasePath);
      actual = await StudioDatabase.migrate(db, prefs);
      final before = {
        for (final row in await rows.find(db)) row.key: row.value,
      };
      final store = ImportedJointCommitEditComparisonStore(actual),
          lease = store.acquire(),
          r = intent();
      try {
        final selected = await store.read(
          r.root,
          lease: lease,
          selectedAttemptId: r.editAttemptId,
          comparisonId: r.comparisonId,
          alive: () {},
        );
        await store.verify(selected, () {}, lease: lease);
        expect(
          selected.request.responseBinding['document_context_sha256'],
          isNotEmpty,
        );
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
  });
  test('foreign exact-byte store selection refuses before CAS', () async {
    final records = ready(),
        first = ImportedJointCommitEditComparisonStore(ready());
    final own = ImportedJointCommitEditComparisonStore(records),
        foreign = ImportedJointCommitEditComparisonStore(records),
        lease = own.acquire(),
        r = intent();
    try {
      final selected = await own.read(
        r.root,
        lease: lease,
        selectedAttemptId: r.editAttemptId,
        comparisonId: r.comparisonId,
        alive: () {},
      );
      await expectLater(
        foreign.verify(selected, () {}, lease: lease),
        throwsStateError,
      );
      expect(records.writes, isEmpty);
      expect(first.readBusy, isFalse);
    } finally {
      own.release(lease);
    }
  });
  test('optional current provenance is historical frozen-only and changes inside CAS refuse', () async {
    for (final key in [
      ImportedLinkedCommitSourceStore.key('/project'),
      ImportedJointCommitProposalStore.key('/project'),
      ImportedPlanStore.key('/project'),
      RequirementsStore.key(InspectedFolderStore.workspaceId('/project')),
      PublicGitRefSelectionStore.key('/project'),
    ]) {
      final records = ready();
      records.values[key] = 'different current historical snapshot';
      final own = ImportedJointCommitEditComparisonStore(records),
          lease = own.acquire(),
          r = intent();
      try {
        final selected = await own.read(
          r.root,
          lease: lease,
          selectedAttemptId: r.editAttemptId,
          comparisonId: r.comparisonId,
          alive: () {},
        );
        await own.verify(selected, () {}, lease: lease);
        records.beforeCommit = () {
          records.values[key] = 'changed during CAS';
        };
        await expectLater(
          own.verify(selected, () {}, lease: lease),
          throwsStateError,
        );
        expect(records.writes, everyElement(isEmpty));
      } finally {
        own.release(lease);
      }
    }
  });

  test('strict pair journals and fixed current provenance; shared lease and zero-update CAS', () async {
    final records = ready(),
        store = ImportedJointCommitEditComparisonStore(ready());
    final own = ImportedJointCommitEditComparisonStore(records),
        lease = own.acquire();
    addTearDown(() => own.release(lease));
    final r = intent();
    final selected = await own.read(
      r.root,
      lease: lease,
      selectedAttemptId: r.editAttemptId,
      comparisonId: r.comparisonId,
      alive: () {},
    );
    expect(selected.request.matches(r), true);
    expect(() => selected.inputs.clear(), throwsUnsupportedError);
    await own.verify(selected, () {}, lease: lease);
    expect(records.writes, [isEmpty]);
    expect(store.readBusy, false);
    expect(
      () => ImportedJointCommitEditStore(records).acquire(),
      throwsStateError,
    );
  });
  test('each current raw input change during async decoding refuses and never writes', () async {
    for (final key in ready().values.keys) {
      final records = ready(), gate = Completer<void>();
      final store = ImportedJointCommitEditComparisonStore(
        records,
        selectionRunner: (job) async {
          await gate.future;
          return runJointComparisonSelectionJob(job);
        },
      );
      final lease = store.acquire(), r = intent();
      final pending = store.read(
        r.root,
        lease: lease,
        selectedAttemptId: r.editAttemptId,
        comparisonId: r.comparisonId,
        alive: () {},
      );
      records.values[key] = 'changed';
      gate.complete();
      await expectLater(pending, throwsStateError);
      store.release(lease);
      expect(records.writes, isEmpty);
    }
  });
  test(
    'disposal during codec and input changes at final CAS block publication',
    () async {
      final records = ready(), gate = Completer<void>();
      var alive = true;
      final store = ImportedJointCommitEditComparisonStore(
            records,
            selectionRunner: (job) async {
              await gate.future;
              return runJointComparisonSelectionJob(job);
            },
          ),
          r = intent();
      final lease = store.acquire();
      void check() {
        if (!alive) {
          throw StateError('Disposed.');
        }
      }

      final pending = store.read(
        r.root,
        lease: lease,
        selectedAttemptId: r.editAttemptId,
        comparisonId: r.comparisonId,
        alive: check,
      );
      alive = false;
      gate.complete();
      await expectLater(pending, throwsStateError);
      alive = true;
      final selected = await store.read(
        r.root,
        lease: lease,
        selectedAttemptId: r.editAttemptId,
        comparisonId: r.comparisonId,
        alive: check,
      );
      records.beforeCommit = () =>
          records.values[InspectedFolderStore.key] = '[]';
      await expectLater(
        store.verify(selected, check, lease: lease),
        throwsStateError,
      );
      expect(records.writes, isEmpty);
      store.release(lease);
    },
  );
  test(
    'corrupt saved journals remain untouched and unknown attempt refuses',
    () async {
      final r = intent();
      for (final key in [
        ImportedJointCommitCopyStore.key(r.root),
        ImportedJointCommitEditStore.key(r.root),
      ]) {
        final records = ready()..values[key] = '{"corrupt":true}';
        final store = ImportedJointCommitEditComparisonStore(records),
            lease = store.acquire();
        final before = Map.of(records.values);
        await expectLater(
          store.read(
            r.root,
            lease: lease,
            selectedAttemptId: r.editAttemptId,
            comparisonId: r.comparisonId,
            alive: () {},
          ),
          throwsFormatException,
        );
        expect(records.values, before);
        expect(records.writes, isEmpty);
        store.release(lease);
      }
      final store = ImportedJointCommitEditComparisonStore(ready()),
          lease = store.acquire();
      await expectLater(
        store.read(
          r.root,
          lease: lease,
          selectedAttemptId: 'e' * 32,
          comparisonId: r.comparisonId,
          alive: () {},
        ),
        throwsFormatException,
      );
      store.release(lease);
    },
  );
}

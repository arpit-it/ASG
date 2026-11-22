// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:asg/models/runtime_setup.dart';
import 'package:asg/services/imported_linked_commit_copy_store.dart';
import 'package:asg/services/imported_linked_commit_edit_store.dart';
import 'package:asg/services/imported_linked_commit_edit_comparison_store.dart';
import 'package:asg/services/inspected_folder_store.dart';
import 'package:asg/services/record_storage.dart';

import 'imported_linked_commit_edit_comparison_request_test.dart' show intent;

class Records implements ConditionalRecordStorage {
  final values = <String, String>{};
  final writes = <Map<String, String>>[];
  void Function()? beforeCommit;
  @override
  String? getString(String key) => values[key];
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

Records ready() {
  final r = intent(), records = Records();
  records.values.addAll({
    ImportedLinkedCommitCopyStore.key(r.root): r.copyHistory.recordJson,
    ImportedLinkedCommitEditStore.key(r.root): r.editHistory.recordJson,
    InspectedFolderStore.key: jsonEncode([r.root]),
    ImportedLinkedCommitEditComparisonStore.runtimeKey: jsonEncode(
      RuntimeSetup(python: r.python).toJson(),
    ),
  });
  return records;
}

void main() {
  test('strict current journals plus folder/runtime only; shared lease and zero-update CAS', () async {
    final records = ready(),
        store = ImportedLinkedCommitEditComparisonStore(ready());
    final own = ImportedLinkedCommitEditComparisonStore(records),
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
      () => ImportedLinkedCommitEditStore(records).acquire(),
      throwsStateError,
    );
  });
  test('each current raw input change during async decoding refuses and never writes', () async {
    for (final key in ready().values.keys) {
      final records = ready(), gate = Completer<void>();
      final store = ImportedLinkedCommitEditComparisonStore(
        records,
        selectionRunner: (job) async {
          await gate.future;
          return runLinkedComparisonSelectionJob(job);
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
      final store = ImportedLinkedCommitEditComparisonStore(
            records,
            selectionRunner: (job) async {
              await gate.future;
              return runLinkedComparisonSelectionJob(job);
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
        ImportedLinkedCommitCopyStore.key(r.root),
        ImportedLinkedCommitEditStore.key(r.root),
      ]) {
        final records = ready()..values[key] = '{"corrupt":true}';
        final store = ImportedLinkedCommitEditComparisonStore(records),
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
      final store = ImportedLinkedCommitEditComparisonStore(ready()),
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

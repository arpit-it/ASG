// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:convert';

import 'package:asg/models/public_git_ref_local_source_selection.dart';
import 'package:asg/services/public_git_ref_selection_store.dart';
import 'package:asg/services/imported_linked_commit_source_store.dart';
import 'package:asg/models/imported_linked_commit_source_observation.dart';
import 'package:flutter_test/flutter_test.dart';

import 'imported_index_controller_test.dart' show indexRecords;
import 'imported_head_index_controller_test.dart' show closeWorkfile;
import 'imported_linked_commit_source_controller_test.dart' show readyHead;
import 'imported_linked_commit_source_wire_test.dart' show linkedSourceData;
import 'public_git_ref_local_source_selection_test.dart' show publicLocalRecord;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('optional typed public target adds exactly its own raw record to existing source readset', () async {
    final records = await indexRecords();
    final key = PublicGitRefSelectionStore.key('/project');
    records.values[key] = publicLocalRecord();
    final head = await readyHead(records),
        store = ImportedLinkedCommitSourceStore(records);
    final target = store.capturePublicTarget('/project');
    final manual = store.read(
      root: '/project',
      headRequest: head.resultRequest!,
      headObservation: head.observation!,
      commit: 'b' * 40,
      paths: ['lib/main.dart'],
      readId: '1' * 32,
    );
    final selected = store.read(
      root: '/project',
      headRequest: head.resultRequest!,
      headObservation: head.observation!,
      commit: 'b' * 40,
      paths: ['lib/main.dart'],
      readId: '1' * 32,
      publicTarget: target,
    );
    expect(manual.inputs.containsKey(key), isFalse);
    expect(selected.inputs, {...manual.inputs, key: target.recordJson});
    expect(selected.publicTarget, same(target));
    await store.verify(selected, () {});
    records.values[key] = '${target.recordJson} ';
    await expectLater(store.verify(selected, () {}), throwsStateError);
    head.dispose();
    closeWorkfile(head.workfile);
  });
  test('foreign record and wrong commit cannot expand source scope', () async {
    final records = await indexRecords();
    records.values[PublicGitRefSelectionStore.key('/project')] =
        publicLocalRecord();
    final head = await readyHead(records),
        store = ImportedLinkedCommitSourceStore(records);
    final target = store.capturePublicTarget('/project');
    final foreign = PublicGitRefLocalSourceSelection.capture(
      publicLocalRecord(root: '/other'),
      workspaceId: PublicGitRefSelectionStore.key('/other')
          .substring(PublicGitRefSelectionStore.prefix.length),
    );
    for (final v in [target, foreign]) {
      expect(
        () => store.read(
          root: '/project',
          headRequest: head.resultRequest!,
          headObservation: head.observation!,
          commit: v == target ? 'c' * 40 : 'b' * 40,
          paths: ['lib/main.dart'],
          readId: '1' * 32,
          publicTarget: v,
        ),
        throwsStateError,
      );
    }
    expect(
      records.values.containsKey(
        ImportedLinkedCommitSourceStore.key('/project'),
      ),
      isFalse,
    );
    head.dispose();
    closeWorkfile(head.workfile);
  });
  test(
    'atomic source save refuses a public record replaced at authorization',
    () async {
      final records = await indexRecords();
      final key = PublicGitRefSelectionStore.key('/project');
      records.values[key] = publicLocalRecord();
      final head = await readyHead(records),
          store = ImportedLinkedCommitSourceStore(records);
      final target = store.capturePublicTarget('/project');
      final selected = store.read(
        root: '/project',
        headRequest: head.resultRequest!,
        headObservation: head.observation!,
        commit: target.commit,
        paths: ['lib/main.dart'],
        readId: '1' * 32,
        publicTarget: target,
      );
      final observation = ImportedLinkedCommitSourceObservation.fromJson(
        jsonEncode(linkedSourceData(selected.request)),
        request: selected.request,
      );
      var calls = 0;
      await expectLater(
        store.save(selected, observation, () {
          calls++;
          if (calls == 2) {
            records.values[key] = publicLocalRecord(branch: 'changed');
          }
        }),
        throwsStateError,
      );
      expect(
        records.values.containsKey(
          ImportedLinkedCommitSourceStore.key('/project'),
        ),
        isFalse,
      );
      head.dispose();
      closeWorkfile(head.workfile);
    },
  );
}

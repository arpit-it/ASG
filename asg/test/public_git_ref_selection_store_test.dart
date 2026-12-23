// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:convert';

import 'package:asg/services/record_storage.dart';
import 'package:asg/services/inspected_folder_store.dart';
import 'package:asg/services/public_git_ref_selection_store.dart';
import 'package:flutter_test/flutter_test.dart';

import 'public_git_ref_test.dart';

class PublicRecords implements ConditionalRecordStorage {
  final values = <String, String>{
    InspectedFolderStore.key: jsonEncode(['/workspace']),
  };
  Future<void> Function()? beforeAuthorize, afterCommit;
  bool fail = false;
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
    if (fail) throw StateError('PRIVATE_COMMIT');
    await beforeAuthorize?.call();
    if (expected.entries.any((e) => values[e.key] != e.value)) {
      throw StateError('CAS');
    }
    authorize();
    values.addAll(updates);
    await afterCommit?.call();
  }
}

class PublicLegacyRecords implements RecordStorage {
  final values = <String, String>{
    InspectedFolderStore.key: jsonEncode(['/workspace']),
  };
  @override
  String? getString(String key) => values[key];
  @override
  Future<bool> setString(String key, String value) =>
      throw StateError('Legacy writes forbidden');
}

void main() {
  for (final workspace in [true, false]) {
    test(
      'final page check cannot overwrite changed records workspace=$workspace',
      () async {
        final records = PublicRecords();
        final store = PublicGitRefSelectionStore(records, '/workspace');
        final key = PublicGitRefSelectionStore.key('/workspace');
        var committing = false;
        records.beforeAuthorize = () async {
          committing = true;
        };
        await expectLater(
          store.save(
            publicObservation(),
            store.capture(),
            authorize: () {},
            stillCurrent: () {
              if (committing) {
                if (workspace) {
                  records.values[InspectedFolderStore.key] = '[]';
                } else {
                  records.values[key] = 'newer selection';
                }
              }
              return true;
            },
          ),
          throwsStateError,
        );
        expect(
          records.values[key],
          workspace ? isNull : equals('newer selection'),
        );
      },
    );
  }

  test(
    'nonconditional storage cannot publish or fall back to unsafe writes',
    () async {
      final r = PublicLegacyRecords(),
          s = PublicGitRefSelectionStore(r, '/workspace');
      final before = Map.of(r.values);
      await expectLater(
        s.save(publicObservation(), s.capture(), authorize: () {}),
        throwsStateError,
      );
      expect(r.values, before);
    },
  );
  test('explicit atomic selection changes only own safe record', () async {
    final r = PublicRecords(),
        s = PublicGitRefSelectionStore(PublicRecords(), '/workspace');
    expect(s.load(), isNull);
    final store = PublicGitRefSelectionStore(r, '/workspace');
    final snap = store.capture();
    expect(r.values.length, 1);
    await store.save(publicObservation(), snap, authorize: () {});
    expect(store.load()!.observation.commit, 'a' * 40);
    expect(r.values.keys.toSet(), {
      InspectedFolderStore.key,
      PublicGitRefSelectionStore.key('/workspace'),
    });
    expect(r.values.values.join(), isNot(contains('PRIVATE')));
  });
  test(
    'wrong snapshot and changed prior/folder refuse without overwriting',
    () async {
      for (final change in ['prior', 'folders', 'owner']) {
        final r = PublicRecords(),
            s = PublicGitRefSelectionStore(PublicRecords(), '/workspace');
        final store = PublicGitRefSelectionStore(r, '/workspace');
        final snap = change == 'owner' ? s.capture() : store.capture();
        if (change == 'prior') {
          r.values[PublicGitRefSelectionStore.key('/workspace')] =
              publicSelection().encode();
        }
        if (change == 'folders') r.values[InspectedFolderStore.key] = '[]';
        final before = Map.of(r.values);
        await expectLater(
          store.save(publicObservation(), snap, authorize: () {}),
          throwsStateError,
        );
        expect(r.values, before);
      }
    },
  );
  test('postcommit replacement refuses confirmed publication and preserves newer record', () async {
    final r = PublicRecords(),
        store = PublicGitRefSelectionStore(PublicRecords(), '/workspace');
    expect(store.capture(), isNotNull);
    final s = PublicGitRefSelectionStore(r, '/workspace'),
        snapshot = s.capture();
    r.afterCommit = () async {
      r.values[PublicGitRefSelectionStore.key('/workspace')] = 'newer';
    };
    await expectLater(
      s.save(publicObservation(), snapshot, authorize: () {}),
      throwsStateError,
    );
    expect(r.values[PublicGitRefSelectionStore.key('/workspace')], 'newer');
  });
}

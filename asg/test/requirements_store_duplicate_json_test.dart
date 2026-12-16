// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:convert';

import 'package:asg/models/requirements_board.dart';
import 'package:asg/services/record_storage.dart';
import 'package:asg/services/requirements_store.dart';
import 'package:flutter_test/flutter_test.dart';

class Records implements ConditionalRecordStorage {
  final values = <String, String>{'unrelated': 'retained'};
  int commits = 0;
  @override
  String? getString(String key) => values[key];
  @override
  Future<bool> setString(String key, String value) async =>
      throw StateError('Unexpected legacy write');
  @override
  Future<void> commitRecords({
    required Map<String, String?> expected,
    required Map<String, String> updates,
    required void Function() authorize,
  }) async {
    commits++;
    if (expected.entries.any((e) => values[e.key] != e.value)) {
      throw StateError('Conflict');
    }
    authorize();
    values.addAll(updates);
  }
}

RequirementsBoard board({int revision = 1, String title = 'Requirement'}) =>
    RequirementsBoard(
      revision: revision,
      requirements: [
        ProjectRequirement(
          id: 'R1',
          title: title,
          acceptance: 'Works',
          criteria: [
            AcceptanceCriterionDefinition(id: 'C1', text: 'Criterion'),
          ],
        ),
      ],
      tasks: [DevelopmentTask(id: 'T1', requirementId: 'R1', title: 'Task')],
    );
void main() {
  final clean = jsonEncode(board().toJson());
  final corruptions = {
    'revision': clean.replaceFirst('"revision":', '"revision":99,"revision":'),
    'escaped version': clean.replaceFirst(
      '"version":',
      '"ver\\u0073ion":2,"version":',
    ),
    'requirement title': clean.replaceFirst(
      '"title":"Requirement"',
      '"title":"Conflicting","title":"Requirement"',
    ),
    'task status': clean.replaceFirst('"status":', '"status":"done","status":'),
    'criterion text': clean.replaceFirst(
      '"text":',
      '"text":"Conflicting","text":',
    ),
  };
  for (final entry in corruptions.entries) {
    for (final action in ['load', 'save']) {
      test('${entry.key} duplicate refuses $action before writes', () async {
        final records = Records();
        records.values[RequirementsStore.key('project')] = entry.value;
        final before = Map.of(records.values);
        final store = RequirementsStore(records);
        if (action == 'load') {
          expect(() => store.load('project'), throwsFormatException);
        } else {
          await expectLater(
            store.save('project', board(), board(title: 'Edited')),
            throwsFormatException,
          );
        }
        expect(records.values, before);
        expect(records.commits, 0);
      });
    }
  }
  test(
    'valid board load and explicit edit retain revision semantics',
    () async {
      final records = Records();
      records.values[RequirementsStore.key('project')] = clean;
      final store = RequirementsStore(records);
      expect(store.load('project').toJson(), board().toJson());
      final saved = await store.save(
        'project',
        board(),
        board(title: 'Edited'),
      );
      expect(saved.toJson(), board(revision: 2, title: 'Edited').toJson());
      expect(store.load('project').toJson(), saved.toJson());
      expect(records.commits, 1);
      expect(records.values['unrelated'], 'retained');
    },
  );
}

// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';
import 'dart:convert';

import 'package:asg/controllers/requirements_controller.dart';
import 'package:asg/models/requirements_board.dart';
import 'package:asg/services/record_storage.dart';
import 'package:asg/services/requirements_store.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';

class LegacyBoardRecords implements RecordStorage {
  final values = <String, String>{'unrelated': 'preserved'};
  int writes = 0;
  bool failWrites = false;
  @override
  String? getString(String key) => values[key];
  @override
  Future<bool> setString(String key, String value) async {
    if (failWrites) return false;
    writes++;
    values[key] = value;
    return true;
  }
}

class ConditionalBoardRecords extends LegacyBoardRecords
    implements ConditionalRecordStorage {
  Completer<void>? admission, acknowledgment, entered, committed;
  @override
  Future<void> commitRecords({
    required Map<String, String?> expected,
    required Map<String, String> updates,
    void Function()? authorize,
  }) async {
    entered?.complete();
    await admission?.future;
    if (expected.entries.any((e) => values[e.key] != e.value)) {
      throw StateError('private conflict');
    }
    authorize?.call();
    if (failWrites) throw StateError('private backend failure');
    writes++;
    values.addAll(updates);
    committed?.complete();
    await acknowledgment?.future;
  }
}

ProjectRequirement requirement([String title = 'Original requirement']) =>
    ProjectRequirement(
      id: 'R1',
      title: title,
      acceptance: 'Preserve tested output',
    );
RequirementsBoard seedBoard() => RequirementsBoard(
  revision: 4,
  requirements: [requirement()],
  tasks: [
    DevelopmentTask(
      id: 'T1',
      requirementId: 'R1',
      title: 'First',
      status: TaskStatus.done,
    ),
    DevelopmentTask(
      id: 'T2',
      requirementId: 'R1',
      title: 'Dependent',
      dependencies: ['T1'],
      status: TaskStatus.done,
    ),
  ],
);
RequirementsController boardController(LegacyBoardRecords records) {
  records.values[RequirementsStore.key('project')] = jsonEncode(
    seedBoard().toJson(),
  );
  return RequirementsController('project', RequirementsStore(records))..load();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('optional store authorization refuses before legacy dispatch and at conditional admission', () async {
    for (final conditional in [false, true]) {
      final records = conditional
          ? ConditionalBoardRecords()
          : LegacyBoardRecords();
      final c = boardController(records),
          before = Map.of(records.values),
          store = RequirementsStore(records);
      expect(
        () => store.save(
          'project',
          c.board!,
          seedBoard(),
          authorize: () {
            throw StateError('retired');
          },
        ),
        throwsStateError,
      );
      expect(records.values, before);
      expect(records.writes, 0);
      c.dispose();
    }
    final records = ConditionalBoardRecords();
    final c = boardController(records),
        before = Map.of(records.values),
        store = RequirementsStore(records);
    var active = true;
    records.entered = Completer();
    records.admission = Completer();
    final pending = store.save(
      'project',
      c.board!,
      seedBoard(),
      authorize: () {
        if (!active) throw StateError('retired');
      },
    );
    final refused = expectLater(pending, throwsStateError);
    await records.entered!.future;
    active = false;
    records.admission!.complete();
    await refused;
    expect(records.values, before);
    expect(records.writes, 0);
    c.dispose();
  });
  test('same-session writer serialization and legacy callback omission remain compatible', () async {
    final legacy = LegacyBoardRecords();
    final lc = boardController(legacy), ls = RequirementsStore(legacy);
    final saved = await ls.save('project', lc.board!, seedBoard());
    expect(saved.revision, 5);
    lc.dispose();
    final records = ConditionalBoardRecords();
    final c = boardController(records),
        other = RequirementsController('project', RequirementsStore(records))
          ..load();
    records.entered = Completer();
    records.admission = Completer();
    final pending = c.saveRequirement(requirement('First'), editing: true);
    await records.entered!.future;
    expect(
      await other.saveRequirement(requirement('Second'), editing: true),
      false,
    );
    expect(records.writes, 0);
    records.admission!.complete();
    expect(await pending, true);
    expect(records.writes, 1);
    expect(
      RequirementsStore(records).load('project').requirements.single.title,
      'First',
    );
    c.dispose();
    other.dispose();
  });
  for (final conditional in [false, true]) {
    test(
      'busy retirement prevents ${conditional ? 'conditional' : 'legacy'} writes',
      () async {
        final records = conditional
            ? ConditionalBoardRecords()
            : LegacyBoardRecords();
        final c = boardController(records), before = Map.of(records.values);
        final prior = c.board,
            errors = <FlutterErrorDetails>[],
            old = FlutterError.onError;
        FlutterError.onError = errors.add;
        try {
          c.addListener(() {
            if (c.busy) c.dispose();
          });
          expect(
            await c.saveRequirement(requirement('Changed'), editing: true),
            false,
          );
          expect(errors, isEmpty);
          expect(records.values, before);
          expect(records.writes, 0);
          expect(c.board, same(prior));
          await c.saveTask(
            DevelopmentTask(id: 'T3', requirementId: 'R1', title: 'Retired'),
          );
          expect(records.values, before);
        } finally {
          FlutterError.onError = old;
          c.dispose();
        }
      },
    );
  }
  test('retirement before conditional admission preserves complete map and revision', () async {
    final records = ConditionalBoardRecords();
    final c = boardController(records),
        prior = c.board,
        before = Map.of(records.values);
    records.entered = Completer();
    records.admission = Completer();
    final pending = c.saveRequirement(requirement('Changed'), editing: true);
    await records.entered!.future;
    c.dispose();
    records.admission!.complete();
    expect(await pending, false);
    expect(records.values, before);
    expect(records.writes, 0);
    expect(c.board, same(prior));
  });
  test('already committed acknowledgment remains historical without retired promotion', () async {
    final records = ConditionalBoardRecords();
    final c = boardController(records), prior = c.board;
    records.committed = Completer();
    records.acknowledgment = Completer();
    final pending = c.saveRequirement(requirement('Committed'), editing: true);
    await records.committed!.future;
    final committed = Map.of(records.values);
    expect(RequirementsStore(records).load('project').revision, 5);
    c.dispose();
    records.acknowledgment!.complete();
    expect(await pending, false);
    expect(records.values, committed);
    expect(c.board, same(prior));
    expect(records.writes, 1);
    final reopened = RequirementsController(
      'project',
      RequirementsStore(records),
    )..load();
    expect(reopened.board!.revision, 5);
    expect(reopened.board!.requirements.single.title, 'Committed');
    reopened.dispose();
  });
  test(
    'final notification retirement preserves legitimate committed board',
    () async {
      final records = ConditionalBoardRecords();
      final c = boardController(records);
      final errors = <FlutterErrorDetails>[], old = FlutterError.onError;
      FlutterError.onError = errors.add;
      try {
        c.addListener(() {
          if (!c.busy) c.dispose();
        });
        expect(
          await c.saveRequirement(requirement('Committed'), editing: true),
          true,
        );
        expect(errors, isEmpty);
        expect(c.isDisposed, true);
        expect(c.board!.revision, 5);
        expect(
          c.board!.toJson(),
          RequirementsStore(records).load('project').toJson(),
        );
      } finally {
        FlutterError.onError = old;
        c.dispose();
      }
    },
  );
  test('normal save reopens dependents and failure retry preserves loaded revision', () async {
    final records = ConditionalBoardRecords();
    final c = boardController(records),
        before = Map.of(records.values),
        prior = c.board;
    records.failWrites = true;
    expect(
      await c.saveRequirement(requirement('Changed'), editing: true),
      false,
    );
    expect(records.values, before);
    expect(c.board, same(prior));
    expect(c.error, isNot(contains('private')));
    records.failWrites = false;
    expect(
      await c.saveRequirement(requirement('Changed'), editing: true),
      true,
    );
    expect(c.board!.revision, 5);
    expect(c.board!.tasks.every((t) => t.status == TaskStatus.queued), true);
    c.dispose();
  });
  test(
    'stale editors and durable conflicts preserve previous loaded board',
    () async {
      final records = ConditionalBoardRecords();
      final c = boardController(records),
          other = RequirementsController('project', RequirementsStore(records))
            ..load();
      expect(
        await other.saveRequirement(requirement('Other'), editing: true),
        true,
      );
      final before = Map.of(records.values), prior = c.board;
      expect(
        await c.saveRequirement(requirement('Stale'), editing: true),
        false,
      );
      expect(records.values, before);
      expect(c.board, same(prior));
      c.load();
      records.entered = Completer();
      records.admission = Completer();
      final pending = c.saveRequirement(requirement('Pending'), editing: true);
      await records.entered!.future;
      records.values[RequirementsStore.key('project')] = jsonEncode(
        seedBoard().toJson(),
      );
      final conflicting = Map.of(records.values);
      records.admission!.complete();
      expect(await pending, false);
      expect(records.values, conflicting);
      c.dispose();
      other.dispose();
    },
  );
}

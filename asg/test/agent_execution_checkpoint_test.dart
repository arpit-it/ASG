// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'dart:convert';
import 'dart:io';

import 'package:asg/models/agent_execution_checkpoint.dart';
import 'package:asg/services/agent_execution_checkpoint_store.dart';
import 'package:asg/services/studio_database.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sembast/sembast_io.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'source_candidate_native_acceptance_test.dart' show AtomicRecords;

void main() {
  test(
    'ambiguous duplicate checkpoint members never load or advance',
    () async {
      const key = 'studio.agentExecution.v1.task';
      final expected = AgentExecutionCheckpoint.fromJson({
        'version': 1,
        'taskId': 'task',
        'revision': 3,
        'phase': 'executing',
      });
      for (final raw in [
        '{"version":1,"taskId":"task","revision":3,"phase":"executing","phase":"executing"}',
        '{"version":1,"taskId":"task","revision":3,"phase":"planning","phase":"executing"}',
        r'{"version":1,"taskId":"task","revision":3,"ph\u0061se":"executing","phase":"executing"}',
      ]) {
        final records = AtomicRecords()..values[key] = raw;
        final store = AgentExecutionCheckpointStore(records);
        final before = Map.of(records.values);
        expect(() => store.load('task'), throwsFormatException);
        await expectLater(
          store.advance(expected, AgentExecutionPhase.recovering),
          throwsFormatException,
        );
        expect(records.values, before);
      }
    },
  );
  test(
    'exact checkpoint bytes still conflict after a concurrent format change',
    () async {
      const key = 'studio.agentExecution.v1.task';
      final expected = AgentExecutionCheckpoint.fromJson({
        'version': 1,
        'taskId': 'task',
        'revision': 3,
        'phase': 'executing',
      });
      final records = AtomicRecords()
        ..values[key] = jsonEncode(expected.toJson());
      final changed = const JsonEncoder.withIndent('  ')
          .convert(expected.toJson());
      var reachedCommit = false;
      var authorized = false;
      records.beforeCommit = () async {
        reachedCommit = true;
        records.values[key] = changed;
      };
      await expectLater(
        AgentExecutionCheckpointStore(records).advance(
          expected,
          AgentExecutionPhase.recovering,
          authorize: () {
            authorized = true;
          },
        ),
        throwsStateError,
      );
      expect(reachedCommit, isTrue);
      expect(authorized, isFalse);
      expect(records.values, {key: changed});
    },
  );
  for (final style in ['canonical', 'whitespace', 'reordered']) {
    test(
      'accepted $style checkpoint reopens with its dispatch identity',
      () async {
        SharedPreferences.setMockInitialValues({});
        final prefs = await SharedPreferences.getInstance();
        final folder = await Directory.systemTemp.createTemp(
          'asg-checkpoint-json-',
        );
        final file = '${folder.path}/studio.db';
        var db = await databaseFactoryIo.openDatabase(file);
        try {
          var records = await StudioDatabase.migrate(db, prefs);
          var store = AgentExecutionCheckpointStore(records);
          await store.create('unrelated');
          final unrelated = records.getString(
            'studio.agentExecution.v1.unrelated',
          );
          var checkpoint = await store.create('wire-task');
          checkpoint = await store.advance(
            checkpoint,
            AgentExecutionPhase.planning,
          );
          checkpoint = await store.advance(
            checkpoint,
            AgentExecutionPhase.awaitingApproval,
          );
          checkpoint = await store.advance(
            checkpoint,
            AgentExecutionPhase.executing,
            authorize: () {},
          );
          final raw = switch (style) {
            'whitespace' => const JsonEncoder.withIndent(
              '  ',
            ).convert(checkpoint.toJson()),
            'reordered' => jsonEncode({
              'phase': checkpoint.phase.name,
              'revision': checkpoint.revision,
              'taskId': checkpoint.taskId,
              'version': 1,
            }),
            _ => jsonEncode(checkpoint.toJson()),
          };
          const key = 'studio.agentExecution.v1.wire-task';
          expect(await records.setString(key, raw), isTrue);
          await db.close();
          db = await databaseFactoryIo.openDatabase(file);
          records = await StudioDatabase.migrate(db, prefs);
          store = AgentExecutionCheckpointStore(records);
          expect(records.getString(key), raw);
          expect(store.load('wire-task')!.toJson(), checkpoint.toJson());
          final recovering = (await store.reopen('wire-task'))!;
          expect(recovering.phase, AgentExecutionPhase.recovering);
          expect(recovering.dispatchId, checkpoint.dispatchId);
          expect(recovering.revision, checkpoint.revision + 1);
          expect(
            records.getString('studio.agentExecution.v1.unrelated'),
            unrelated,
          );
          final retained = records.getString(key);
          await expectLater(
            store.advance(checkpoint, AgentExecutionPhase.verifying),
            throwsStateError,
          );
          await expectLater(
            store.advance(recovering, AgentExecutionPhase.awaitingApproval),
            throwsStateError,
          );
          await expectLater(
            store.advance(
              recovering,
              AgentExecutionPhase.awaitingApproval,
              authorize: () {},
              reconciledDispatchId: 'another:3',
            ),
            throwsStateError,
          );
          expect(records.getString(key), retained);
        } finally {
          await db.close();
          await folder.delete(recursive: true);
        }
      },
    );
  }
  TestWidgetsFlutterBinding.ensureInitialized();

  test('premature phases and repeated planning are corrupt evidence', () {
    final minimums = {
      AgentExecutionPhase.created: 0,
      AgentExecutionPhase.planning: 1,
      AgentExecutionPhase.awaitingApproval: 2,
      AgentExecutionPhase.executing: 3,
      AgentExecutionPhase.recovering: 4,
      AgentExecutionPhase.verifying: 4,
      AgentExecutionPhase.reviewing: 5,
      AgentExecutionPhase.completed: 6,
      AgentExecutionPhase.cancelled: 1,
    };
    for (final entry in minimums.entries) {
      for (var revision = 0; revision < entry.value; revision++) {
        expect(
          () => AgentExecutionCheckpoint.fromJson({
            'version': 1,
            'taskId': 'task',
            'revision': revision,
            'phase': entry.key.name,
          }),
          throwsFormatException,
          reason: '${entry.key.name} at $revision',
        );
      }
    }
    for (final phase in [
      AgentExecutionPhase.created,
      AgentExecutionPhase.planning,
    ]) {
      expect(
        () => AgentExecutionCheckpoint.fromJson({
          'version': 1,
          'taskId': 'task',
          'revision': 2,
          'phase': phase.name,
        }),
        throwsFormatException,
      );
    }
  });

  test('saved phases match reachable version one lifecycle states', () {
    var frontier = [AgentExecutionCheckpoint.create('task')];
    for (var revision = 0; revision <= 32; revision++) {
      final reachable = frontier.map((c) => c.phase).toSet();
      for (final phase in AgentExecutionPhase.values) {
        final raw = {
          'version': 1,
          'taskId': 'task',
          'revision': revision,
          'phase': phase.name,
        };
        if (reachable.contains(phase)) {
          expect(AgentExecutionCheckpoint.fromJson(raw).toJson(), raw);
        } else {
          expect(
            () => AgentExecutionCheckpoint.fromJson(raw),
            throwsFormatException,
            reason: '${phase.name} at $revision',
          );
        }
      }
      final next = <AgentExecutionPhase, AgentExecutionCheckpoint>{};
      for (final checkpoint in frontier) {
        for (final phase in AgentExecutionPhase.values) {
          try {
            final advanced = checkpoint.advance(phase);
            next[advanced.phase] = advanced;
          } on StateError {
            // Compare parsing against actual legal transitions, not thresholds.
          }
        }
      }
      frontier = next.values.toList();
    }
  });

  test(
    'large legal revisions preserve identities without revision-sized work',
    () {
      const revision = 1000000000000;
      for (final phase in AgentExecutionPhase.values) {
        final raw = {
          'version': 1,
          'taskId': 'task',
          'revision': revision,
          'phase': phase.name,
        };
        if (phase == AgentExecutionPhase.created ||
            phase == AgentExecutionPhase.planning) {
          expect(
            () => AgentExecutionCheckpoint.fromJson(raw),
            throwsFormatException,
          );
        } else {
          final checkpoint = AgentExecutionCheckpoint.fromJson(raw);
          expect(checkpoint.toJson(), raw);
          if (phase == AgentExecutionPhase.executing) {
            expect(checkpoint.dispatchId, 'task:$revision');
          }
          if (phase == AgentExecutionPhase.recovering) {
            expect(checkpoint.dispatchId, 'task:${revision - 1}');
          }
        }
      }
    },
  );

  test('legal retry and recovery transition paths still round-trip', () {
    var frontier = [AgentExecutionCheckpoint.create('task')];
    final seen = <String>{};
    for (var depth = 0; depth <= 14; depth++) {
      final next = <AgentExecutionCheckpoint>[];
      for (final checkpoint in frontier) {
        expect(
          AgentExecutionCheckpoint.fromJson(checkpoint.toJson()).toJson(),
          checkpoint.toJson(),
        );
        if (checkpoint.requiresReconciliation) {
          expect(checkpoint.dispatchId, matches(r'^task:[1-9][0-9]*$'));
        }
        for (final phase in AgentExecutionPhase.values) {
          try {
            final advanced = checkpoint.advance(phase);
            if (seen.add('${advanced.revision}:${advanced.phase.name}')) {
              next.add(advanced);
            }
          } on StateError {
            // Invalid transitions are refused by the existing lifecycle.
          }
        }
      }
      frontier = next;
    }
    expect(seen, contains('6:completed'));
    expect(seen, contains('6:executing'));
    expect(seen, contains('7:recovering'));
  });

  test('native corrupt or exhausted records stay preserved', () async {
    SharedPreferences.setMockInitialValues({});
    final folder = await Directory.systemTemp.createTemp('asg-corrupt-phase-');
    var db = await databaseFactoryIo.openDatabase('${folder.path}/studio.db');
    try {
      final initialRecords = await StudioDatabase.migrate(
        db,
        await SharedPreferences.getInstance(),
      );
      await AgentExecutionCheckpointStore(initialRecords).create('unrelated');
      final key = 'studio.agentExecution.v1.task';
      final rawStore = StoreRef<String, String>('records').record(key);
      for (final (phase, revision) in [
        ('recovering', 1),
        ('completed', 1),
        ('awaitingApproval', 3),
        ('awaitingApproval', 4),
        ('executing', 4),
        ('executing', 5),
        ('recovering', 5),
        ('recovering', 6),
        ('verifying', 6),
        ('reviewing', 7),
        ('completed', 8),
        ('cancelled', 4),
        ('executing', AgentExecutionCheckpoint.maxRevision),
        ('executing', AgentExecutionCheckpoint.maxRevision + 1),
        ('recovering', 0x7fffffffffffffff),
      ]) {
        final raw = jsonEncode({
          'version': 1,
          'taskId': 'task',
          'revision': revision,
          'phase': phase,
        });
        await rawStore.put(db, raw);
        await db.close();
        db = await databaseFactoryIo.openDatabase('${folder.path}/studio.db');
        final records = await StudioDatabase.migrate(
          db,
          await SharedPreferences.getInstance(),
        );
        await expectLater(
          AgentExecutionCheckpointStore(records).reopen('task'),
          revision == AgentExecutionCheckpoint.maxRevision
              ? throwsStateError
              : throwsFormatException,
        );
        expect(await rawStore.get(db), raw);
        expect(
          AgentExecutionCheckpointStore(records).load('unrelated')!.phase,
          AgentExecutionPhase.created,
        );
      }
    } finally {
      await db.close();
      await folder.delete(recursive: true);
    }
  });

  test(
    'interrupted dispatch survives restart and requires reconciliation',
    () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final dir = await Directory.systemTemp.createTemp(
        'asg-agent-checkpoint-',
      );
      addTearDown(() => dir.delete(recursive: true));
      final path = '${dir.path}/studio.db';
      var db = await databaseFactoryIo.openDatabase(path);
      addTearDown(() => db.close());
      var store = AgentExecutionCheckpointStore(
        await StudioDatabase.migrate(db, prefs),
      );
      final created = await store.create('task-1');
      await expectLater(store.create('task-1'), throwsStateError);
      await expectLater(
        store.advance(created, AgentExecutionPhase.completed),
        throwsStateError,
      );
      final planning = await store.advance(
        created,
        AgentExecutionPhase.planning,
      );
      await expectLater(
        store.advance(created, AgentExecutionPhase.planning),
        throwsStateError,
      );
      final pending = await store.advance(
        planning,
        AgentExecutionPhase.awaitingApproval,
      );
      await expectLater(
        store.advance(pending, AgentExecutionPhase.executing),
        throwsStateError,
      );
      final dispatched = await store.advance(
        pending,
        AgentExecutionPhase.executing,
        authorize: () {},
      );
      await db.close();

      db = await databaseFactoryIo.openDatabase(path);
      store = AgentExecutionCheckpointStore(
        await StudioDatabase.migrate(db, prefs),
      );
      final recovering = (await store.reopen('task-1'))!;
      expect(recovering.phase, AgentExecutionPhase.recovering);
      expect(recovering.revision, dispatched.revision + 1);
      expect(dispatched.dispatchId, isNotNull);
      expect(recovering.dispatchId, dispatched.dispatchId);
      expect((await store.reopen('task-1'))!.revision, recovering.revision);
      await expectLater(
        store.advance(
          recovering,
          AgentExecutionPhase.executing,
          authorize: () {},
        ),
        throwsStateError,
      );
      await expectLater(
        store.advance(recovering, AgentExecutionPhase.awaitingApproval),
        throwsStateError,
      );
      await expectLater(
        store.advance(
          recovering,
          AgentExecutionPhase.awaitingApproval,
          reconciledDispatchId: recovering.dispatchId,
          authorize: () => throw StateError('Dispatch still unresolved'),
        ),
        throwsStateError,
      );
      for (final id in [null, 'different-task:3']) {
        await expectLater(
          store.advance(
            recovering,
            AgentExecutionPhase.awaitingApproval,
            reconciledDispatchId: id,
            authorize: () {},
          ),
          throwsStateError,
        );
      }
      expect(store.load('task-1')!.requiresReconciliation, isTrue);
      final reconciled = await store.advance(
        recovering,
        AgentExecutionPhase.awaitingApproval,
        reconciledDispatchId: recovering.dispatchId,
        authorize: () {},
      );
      expect(reconciled.requiresReconciliation, isFalse);
      await expectLater(
        store.advance(reconciled, AgentExecutionPhase.executing),
        throwsStateError,
      );
      var completed = await store.advance(
        reconciled,
        AgentExecutionPhase.executing,
        authorize: () {},
      );
      completed = await store.advance(completed, AgentExecutionPhase.verifying);
      completed = await store.advance(completed, AgentExecutionPhase.reviewing);
      completed = await store.advance(completed, AgentExecutionPhase.completed);
      await db.close();
      db = await databaseFactoryIo.openDatabase(path);
      store = AgentExecutionCheckpointStore(
        await StudioDatabase.migrate(db, prefs),
      );
      final reopened = (await store.reopen('task-1'))!;
      expect(reopened.toJson(), completed.toJson());
      expect(reopened.requiresReconciliation, isFalse);
      await expectLater(
        store.advance(
          reopened,
          AgentExecutionPhase.executing,
          authorize: () {},
        ),
        throwsStateError,
      );
      expect(store.load('task-1')!.toJson(), completed.toJson());
    },
  );
}

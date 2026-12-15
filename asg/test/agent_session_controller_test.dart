// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'dart:async';
import 'dart:convert';

import 'package:asg/controllers/agent_session_controller.dart';
import 'package:asg/models/agent_session.dart';
import 'package:asg/models/agent_session_run_status.dart';
import 'package:asg/services/agent_session_run_status_store.dart';
import 'package:asg/services/agent_session_store.dart';
import 'package:asg/services/agent_task_history_store.dart';
import 'package:asg/services/conversation_store.dart';
import 'package:asg/services/plan_approval_store.dart';
import 'package:flutter_test/flutter_test.dart';

import 'approved_source_proposer_test.dart' show seed;
import 'agent_session_store_test.dart' show savedRun;
import 'planning_conversation_test.dart' show project;
import 'source_candidate_native_acceptance_test.dart' show AtomicRecords;

class LostAcknowledgementRecords extends AtomicRecords {
  bool loseAcknowledgement = false;
  var commits = 0;

  @override
  Future<void> commitRecords({
    required Map<String, String?> expected,
    required Map<String, String> updates,
    required void Function() authorize,
  }) async {
    commits++;
    await super.commitRecords(
      expected: expected,
      updates: updates,
      authorize: authorize,
    );
    if (loseAcknowledgement) throw StateError('PRIVATE_LOST_ACKNOWLEDGEMENT');
  }
}

class CallbackStatusStore extends AgentSessionRunStatusStore {
  CallbackStatusStore(super.records, super.projectId);
  void Function()? onLoad;
  @override
  List<AgentSessionRunStatus> load(AgentSession session) {
    final result = super.load(session);
    onLoad?.call();
    return result;
  }
}

void main() {
  for (final operation in ['remember', 'cancel']) {
    for (final loseAcknowledgement in [false, true]) {
      test(
        '$operation acknowledgement lost=$loseAcknowledgement reloads without replay',
        () async {
          final records = LostAcknowledgementRecords();
          await seed(records);
          final store = AgentSessionStore(records, project);
          final c = AgentSessionController(
            store,
            createSessionId: () => 'existing',
          )..load();
          addTearDown(c.dispose);
          expect(await c.create(approved: true), isTrue);
          final original = c.selected!;
          if (operation == 'remember') {
            records.values.remove('${AgentSessionCatalog.prefix}${project.id}');
            c.load();
            expect(c.canRemember, isTrue);
          }
          final before = Map.of(records.values);
          final commits = records.commits;
          records.loseAcknowledgement = loseAcknowledgement;
          final succeeded = operation == 'remember'
              ? await c.rememberSelected()
              : await c.requestCancellation();
          expect(succeeded, !loseAcknowledgement);
          expect(records.commits, commits + 1);
          final retained = Map.of(records.values);
          expect(retained, isNot(equals(before)));
          if (operation == 'remember') {
            expect(store.sessionIds(), ['existing']);
            expect(store.load('existing')!.toJson(), original.toJson());
          } else {
            expect(store.load('existing')!.cancellationRequested, isTrue);
            if (loseAcknowledgement) {
              expect(c.selected!.cancellationRequested, isFalse);
            }
          }
          if (loseAcknowledgement) {
            expect(c.error, contains('could not be confirmed'));
            expect(c.error, isNot(contains('PRIVATE')));
          }
          c.load();
          expect(c.error, isNull);
          expect(records.values, retained);
          expect(records.commits, commits + 1);
          if (operation == 'remember') {
            expect(c.canRemember, isFalse);
          } else {
            expect(c.selected!.cancellationRequested, isTrue);
          }
        },
      );
    }
  }
  for (final mode in ['normal', 'closed', 'approval', 'lostAcknowledgement']) {
    test('session transaction $mode preserves commit uncertainty', () async {
      final records = LostAcknowledgementRecords();
      await seed(records);
      final store = AgentSessionStore(records, project);
      final c = AgentSessionController(
        store,
        createSessionId: () => 'transaction-session',
      )..load();
      final gate = Completer<void>();
      final entered = Completer<void>();
      records.beforeCommit = () async {
        entered.complete();
        await gate.future;
      };
      final pending = c.create(approved: true);
      await entered.future;
      if (mode == 'closed') c.dispose();
      if (mode == 'approval') {
        records.values.remove('studio.planApproval.v1.${project.id}');
      }
      if (mode == 'lostAcknowledgement') records.loseAcknowledgement = true;
      gate.complete();
      try {
        final succeeded = await pending;
        final saved = store.load('transaction-session');
        expect(succeeded, mode == 'normal');
        expect(c.busy, isFalse);
        if (mode == 'approval') {
          expect(saved, isNull);
          expect(store.sessionIds(), isEmpty);
        } else {
          expect(saved, isNotNull);
          expect(store.sessionIds(), ['transaction-session']);
        }
        if (mode == 'lostAcknowledgement') {
          expect(c.selected, isNull);
          expect(c.error, contains('could not be confirmed'));
          expect(c.error, contains('Reload sessions'));
          expect(c.error, isNot(contains('PRIVATE')));
          expect(c.error, isNot(contains('was not saved')));
          final beforeReload = Map.of(records.values);
          final commits = records.commits;
          c.load();
          expect(c.sessions.single.sessionId, 'transaction-session');
          c.open('transaction-session');
          expect(c.selected!.sessionId, 'transaction-session');
          expect(records.values, beforeReload);
          expect(records.commits, commits);
        }
      } finally {
        if (!c.isDisposed) c.dispose();
        if (!gate.isCompleted) gate.complete();
      }
    });
  }
  late AtomicRecords records;
  late AgentSessionStore store;
  late AgentSessionController controller;
  var next = 0;
  setUp(() async {
    records = AtomicRecords();
    await seed(records);
    store = AgentSessionStore(records, project);
    next = 0;
    controller = AgentSessionController(
      store,
      createSessionId: () => 's${++next}',
    );
    controller.load();
  });
  tearDown(() {
    if (!controller.isDisposed) controller.dispose();
  });

  test('scoped history refresh preserves choices and approval state; failed reload retains snapshot', () async {
    await controller.create(approved: true);
    final selected = controller.selected!;
    controller.toggleTask('Tbuild', false);
    final choices = Set.of(controller.selectedTaskIds);
    final tasks = controller.tasks;
    final approvalError = controller.approvalError;
    records.values.remove('studio.planApproval.v1.${project.id}');
    final before = Map.of(records.values);
    controller.refreshSelectedHistory(selected.sessionId);
    expect(controller.selected!.sessionId, selected.sessionId);
    expect(controller.selectedTaskIds, choices);
    expect(controller.tasks, same(tasks));
    expect(controller.approvalError, approvalError);
    expect(records.values, before);
    final snapshot = controller.selected;
    records.values[selected.storageKey] = '{private malformed';
    controller.refreshSelectedHistory(selected.sessionId);
    expect(controller.selected, same(snapshot));
    expect(controller.error, contains('new history is unavailable'));
    expect(controller.error, isNot(contains('private')));
    controller.refreshSelectedHistory('another-session');
    expect(controller.selected, same(snapshot));
    controller.dispose();
    controller.refreshSelectedHistory(selected.sessionId);
    expect(controller.selected, same(snapshot));
  });

  test('scoped refresh suppresses disposal or another selection during synchronous loading', () async {
    await controller.create(approved: true);
    final first = controller.selected!;
    await controller.create(approved: true);
    final second = controller.selected!;
    final statuses = CallbackStatusStore(records, project.id);
    final other = AgentSessionController(store, runStatusStore: statuses)
      ..open(first.sessionId);
    var notices = 0;
    other.addListener(() => notices++);
    statuses.onLoad = () {
      statuses.onLoad = null;
      other.open(second.sessionId);
    };
    other.refreshSelectedHistory(first.sessionId);
    expect(other.selected!.sessionId, second.sessionId);
    expect(notices, 1);
    final retained = other.selected;
    statuses.onLoad = other.dispose;
    other.refreshSelectedHistory(second.sessionId);
    expect(other.selected, same(retained));
    expect(notices, 1);
  });

  test('overview refreshes selected history without dispatch and clears on another session', () async {
    await controller.create(approved: true);
    final initial = controller.selected!;
    final run = await savedRun(records);
    final observed = await store.observeRun(initial, 'Tanalyze', run);
    final histories = AgentTaskHistoryStore(records, project.id);
    records.values[histories.keyFor(run.number)] = jsonEncode(
      AgentTaskHistoryStore.start(observed, run).toJson(),
    );
    final before = Map.of(records.values);
    controller.open(initial.sessionId);
    expect(controller.runStatuses.single.available, isTrue);
    expect(controller.runStatuses.single.pendingOperation, 'resolve');
    expect(controller.runStatuses.single.taskHistory!.observations.length, 2);
    controller.load();
    expect(records.values, before);
    expect(() => controller.runStatuses.clear(), throwsUnsupportedError);
    await controller.create(approved: true);
    expect(controller.runStatuses, isEmpty);
    controller.open(initial.sessionId);
    records.values.remove('studio.agentExecution.v1.candidate-${project.id}-1');
    controller.load();
    expect(controller.runStatuses.single.available, isFalse);
    final count = controller.runStatuses.length;
    controller.dispose();
    controller.open(controller.selected!.sessionId);
    expect(controller.runStatuses.length, count);
  });

  test('review selection is explicit, read-only and rejects stale or cancelled context', () async {
    expect(controller.selectForSourceReview(), isNull);
    await controller.create(approved: true);
    final selected = controller.selected!;
    final before = Map.of(records.values);
    expect(controller.selectForSourceReview()!.toJson(), selected.toJson());
    expect(records.values, before);
    await store.requestCancellation(selected);
    expect(controller.selectForSourceReview(), isNull);
    controller.open(selected.sessionId);
    expect(controller.selectForSourceReview(), isNull);
    expect(controller.error, isNotNull);
  });

  test(
    'load/open are read-only and explicit create preserves prior records',
    () async {
      final before = Map.of(records.values);
      expect(controller.tasks, hasLength(4));
      expect(await controller.create(approved: false), isFalse);
      expect(records.values, before);
      expect(await controller.create(approved: true), isTrue);
      expect(controller.selected!.sessionId, 's1');
      expect(controller.sessions, hasLength(1));
      for (final entry in before.entries) {
        expect(records.values[entry.key], entry.value);
      }
      final saved = Map.of(records.values);
      controller.open('s1');
      controller.load();
      expect(records.values, saved);
      expect(() => controller.sessions.clear(), throwsUnsupportedError);
      expect(() => controller.selectedTaskIds.clear(), throwsUnsupportedError);
    },
  );

  test(
    'dependency selection stays closed and empty selection cannot create',
    () async {
      controller.toggleTask('Tresolve', false);
      expect(controller.selectedTaskIds, isEmpty);
      expect(controller.canCreate, isFalse);
      controller.toggleTask('Tbuild', true);
      expect(
        controller.selectedTaskIds,
        containsAll(['Tresolve', 'Tanalyze', 'Ttest', 'Tbuild']),
      );
      controller.toggleTask('unknown', true);
      expect(controller.selectedTaskIds, hasLength(4));
    },
  );

  test('save failure retains visible state and duplicate clicks do not publish twice', () async {
    final gate = Completer<void>();
    records.beforeCommit = () => gate.future;
    final pending = controller.create(approved: true);
    expect(controller.busy, isTrue);
    expect(controller.selected, isNull);
    expect(await controller.create(approved: true), isFalse);
    controller.toggleTask('Tresolve', false);
    expect(controller.selectedTaskIds, hasLength(4));
    records.failCommit = true;
    gate.complete();
    expect(await pending, isFalse);
    expect(controller.selected, isNull);
    expect(controller.sessions, isEmpty);
    expect(controller.error, contains('could not be confirmed'));
    expect(store.sessionIds(), isEmpty);
    records.beforeCommit = null;
    records.failCommit = false;
    expect(await controller.create(approved: true), isTrue);
    expect(controller.sessions.single.sessionId, 's2');
  });

  test(
    'late committed save after disposal cannot update or notify closed UI',
    () async {
      final gate = Completer<void>();
      records.beforeCommit = () => gate.future;
      var notifications = 0;
      controller.addListener(() => notifications++);
      final pending = controller.create(approved: true);
      final before = notifications;
      controller.dispose();
      gate.complete();
      expect(await pending, isFalse);
      expect(notifications, before);
      expect(controller.selected, isNull);
      expect(store.load('s1'), isNotNull);
    },
  );

  test('revoked approval blocks new sessions but permits retained cancellation intent', () async {
    await controller.create(approved: true);
    final value = controller.selected!;
    await PlanApprovalStore(records)
        .save(project, ConversationStore(records).load(project.id), false);
    controller.load();
    expect(controller.approvalError, isNotNull);
    expect(controller.canCreate, isFalse);
    expect(controller.sessions.single.sessionId, value.sessionId);
    final before = Map.of(records.values);
    expect(await controller.requestCancellation(), isTrue);
    expect(controller.selected!.cancellationRequested, isTrue);
    for (final entry in before.entries.where(
      (entry) => entry.key != value.storageKey,
    )) {
      expect(records.values[entry.key], entry.value);
    }
    expect(await controller.requestCancellation(), isFalse);
  });

  test(
    'corrupt list/records stay recoverable through explicit ID opening',
    () async {
      await controller.create(approved: true);
      final saved = controller.selected!;
      records.values['${AgentSessionCatalog.prefix}${project.id}'] =
          '{private-list';
      final before = Map.of(records.values);
      controller.load();
      expect(controller.historyError, isNotNull);
      expect(controller.canCreate, isFalse);
      controller.open(saved.sessionId);
      expect(controller.selected!.sessionId, saved.sessionId);
      expect(controller.canRemember, isFalse);
      controller.open('missing');
      expect(controller.error, isNotNull);
      expect(records.values, before);
      records.values.remove('${AgentSessionCatalog.prefix}${project.id}');
      controller.load();
      controller.open(saved.sessionId);
      expect(controller.canRemember, isTrue);
      expect(await controller.rememberSelected(), isTrue);
      expect(controller.sessions.single.sessionId, saved.sessionId);
      records.values[saved.storageKey] = '{private-record';
      controller.load();
      expect(controller.unavailableIds, [saved.sessionId]);
      expect('${controller.error}', isNot(contains('private-record')));
      expect(records.values[saved.storageKey], '{private-record');
    },
  );
  test(
    'missing selected record is explicit and last visible snapshot is retained',
    () async {
      await controller.create(approved: true);
      final selected = controller.selected!;
      records.values.remove(selected.storageKey);
      final before = Map.of(records.values);
      controller.load();
      expect(controller.unavailableIds, [selected.sessionId]);
      expect(controller.error, contains('last visible snapshot'));
      expect(controller.selected!.toJson(), selected.toJson());
      expect(records.values, before);
    },
  );

  test(
    'full catalog disables creation while existing sessions remain readable',
    () async {
      final ids = controller.selectedTaskIds.toList();
      for (var i = 0; i < AgentSessionCatalog.maxSessions; i++) {
        await store.create('capacity-$i', ids);
      }
      controller.load();
      expect(controller.sessionLimitReached, isTrue);
      expect(controller.canCreate, isFalse);
      final before = Map.of(records.values);
      expect(await controller.create(approved: true), isFalse);
      controller.open('capacity-0');
      expect(controller.selected!.sessionId, 'capacity-0');
      expect(records.values, before);
    },
  );
  test(
    'history errors clear only task details and disposed reads notify nobody',
    () async {
      await controller.create(approved: true);
      final run = await savedRun(records);
      final selected = await store.observeRun(
        controller.selected!,
        'Tanalyze',
        run,
      );
      final histories = AgentTaskHistoryStore(records, project.id);
      records.values[histories.keyFor(run.number)] = jsonEncode(
        AgentTaskHistoryStore.start(selected, run).toJson(),
      );
      controller.open(selected.sessionId);
      expect(controller.runStatuses.single.taskHistory, isNotNull);
      records.values[histories.keyFor(run.number)] = '{private-history-token';
      final before = Map.of(records.values);
      controller.load();
      expect(controller.runStatuses.single.available, isTrue);
      expect(controller.runStatuses.single.taskHistory, isNull);
      expect(controller.error, isNull);
      expect(records.values, before);
      var notifications = 0;
      controller.addListener(() => notifications++);
      controller.dispose();
      controller.load();
      controller.open(selected.sessionId);
      expect(notifications, 0);
      expect(records.values, before);
    },
  );
}

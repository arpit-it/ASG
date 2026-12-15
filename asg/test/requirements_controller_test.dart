// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';
import 'dart:convert';

import 'package:asg/controllers/requirements_controller.dart';
import 'package:asg/models/requirements_board.dart';
import 'package:asg/models/project.dart';
import 'package:asg/services/requirements_store.dart';
import 'package:asg/services/plan_approval_store.dart';
import 'package:asg/services/record_storage.dart';
import 'package:flutter_test/flutter_test.dart';

class LegacyRecords implements RecordStorage {
  final values = <String, String>{'unrelated': 'preserved'};
  int writes = 0;
  @override
  String? getString(String key) => values[key];
  @override
  Future<bool> setString(String key, String value) async {
    writes++;
    values[key] = value;
    return true;
  }
}

class Records extends LegacyRecords implements ConditionalRecordStorage {
  final durable = <String, String>{};
  int attempts = 0;
  Map<String, String?>? lastExpected;
  Map<String, String>? lastUpdates;
  Completer<void>? entered, admission, committed, ack;
  bool lostAck = false;
  @override
  Future<void> commitRecords({
    required Map<String, String?> expected,
    required Map<String, String> updates,
    required void Function() authorize,
  }) async {
    attempts++;
    lastExpected = Map.of(expected);
    lastUpdates = Map.of(updates);
    entered?.complete();
    await admission?.future;
    if (expected.entries.any((e) => durable[e.key] != e.value)) {
      throw StateError('stale durable record');
    }
    authorize();
    writes++;
    durable.addAll(updates);
    values.addAll(updates);
    committed?.complete();
    await ack?.future;
    if (lostAck) {
      throw StateError('acknowledgment lost');
    }
  }
}

const project = StudioProject(
  id: 'project',
  name: 'Project',
  description: '',
  type: 'Flutter',
  platforms: ['Web'],
  location: '',
);
ProjectRequirement requirement(String id) => ProjectRequirement(
  id: id,
  title: 'Requirement $id',
  acceptance: 'Retain verified work',
  checks: [
    const AcceptanceCheckDefinition(
      id: 'C1',
      type: AcceptanceCheckType.automated,
      expectation: 'First check',
      target: FlutterTestTarget(file: 'test/supplied_test.dart', name: 'first'),
    ),
    const AcceptanceCheckDefinition(
      id: 'C2',
      type: AcceptanceCheckType.automated,
      expectation: 'Second check',
      target: FlutterTestTarget(
        file: 'test/supplied_test.dart',
        name: 'second',
      ),
    ),
  ],
  criteria: [
    AcceptanceCriterionDefinition(
      id: 'A1',
      text: 'Authored criterion',
      checkIds: ['C1'],
    ),
  ],
);
RequirementsBoard board() => RequirementsBoard(
  revision: 4,
  requirements: [
    for (final id in ['R1', 'R2', 'R3']) requirement(id),
  ],
  tasks: [
    DevelopmentTask(
      id: 'T1',
      requirementId: 'R1',
      title: 'First',
      status: TaskStatus.done,
    ),
    DevelopmentTask(
      id: 'T2',
      requirementId: 'R2',
      title: 'Middle',
      dependencies: ['T1'],
      status: TaskStatus.done,
    ),
    DevelopmentTask(
      id: 'T3',
      requirementId: 'R3',
      title: 'Last',
      dependencies: ['T2'],
      status: TaskStatus.done,
    ),
  ],
);
const key = 'studio.requirements.v1.project';
RequirementsController controller(LegacyRecords records) {
  final raw =
      '${const JsonEncoder.withIndent('  ').convert(board().toJson())}\n';
  records.values[key] = raw;
  if (records is Records) {
    records.durable.addAll(records.values);
  }
  return RequirementsController(project.id, RequirementsStore(records))..load();
}

void main() {
  for (final id in ['T1', 'T2']) {
    test(
      'unchanged task $id preserves ordered bytes revision statuses and planning inputs',
      () async {
        final r = Records(), c = controller(r), before = Map.of(r.values);
        final identity = PlanApprovalStore(r).contextFor(project);
        final original = c.board!.tasks.singleWhere((v) => v.id == id);
        expect(
          await c.saveTask(
            DevelopmentTask.fromJson(original.toJson()),
            editing: true,
          ),
          true,
        );
        expect(c.board!.tasks.map((v) => v.id), ['T1', 'T2', 'T3']);
        expect(c.board!.tasks.every((v) => v.status == TaskStatus.done), true);
        expect(c.board!.revision, 4);
        expect(r.values, before);
        expect(r.durable, before);
        expect(r.lastExpected, {key: before[key]});
        expect(r.lastUpdates, {key: before[key]});
        expect(r.attempts, 1);
        expect(PlanApprovalStore(r).contextFor(project), identity);
        c.dispose();
      },
    );
  }
  test(
    'unchanged queued task preserves active and blocked dependent work',
    () async {
      final r = Records(), c = controller(r);
      final original = board();
      final selected = RequirementsBoard(
        revision: 4,
        requirements: original.requirements,
        tasks: [
          original.tasks[0].withStatus(TaskStatus.queued),
          original.tasks[1].withStatus(TaskStatus.inProgress),
          original.tasks[2].withStatus(TaskStatus.blocked),
        ],
      );
      final raw =
          '${const JsonEncoder.withIndent('  ').convert(selected.toJson())}\n';
      r.values[key] = raw;
      r.durable[key] = raw;
      c.load();
      final before = Map.of(r.values),
          identity = PlanApprovalStore(r).contextFor(project);
      expect(await c.saveTask(c.board!.tasks.first, editing: true), true);
      expect(c.board!.tasks.map((v) => v.status), [
        TaskStatus.queued,
        TaskStatus.inProgress,
        TaskStatus.blocked,
      ]);
      expect(c.board!.revision, 4);
      expect(r.values, before);
      expect(r.durable, before);
      expect(PlanApprovalStore(r).contextFor(project), identity);
      c.dispose();
    },
  );
  test(
    'explicit task reopen still advances and queues its dependents in place',
    () async {
      final r = Records(), c = controller(r);
      expect(
        await c.saveTask(
          c.board!.tasks.first.withStatus(TaskStatus.queued),
          editing: true,
        ),
        true,
      );
      expect(c.board!.tasks.map((v) => v.id), ['T1', 'T2', 'T3']);
      expect(c.board!.tasks.every((v) => v.status == TaskStatus.queued), true);
      expect(c.board!.revision, 5);
      expect(r.writes, 1);
      c.dispose();
    },
  );

  for (final id in ['R1', 'R2']) {
    test(
      'no-op $id edit preserves order complete raw revision task status and plan identity via actual CAS',
      () async {
        final r = Records(),
            c = controller(r),
            before = Map.of(r.values),
            identity = PlanApprovalStore(r).contextFor(project);
        final original = c.board!.requirements.singleWhere((v) => v.id == id);
        expect(
          await c.saveRequirement(
            ProjectRequirement.fromJson(original.toJson()),
            editing: true,
          ),
          true,
        );
        expect(c.board!.requirements.map((v) => v.id), ['R1', 'R2', 'R3']);
        expect(c.board!.revision, 4);
        expect(c.board!.tasks.every((v) => v.status == TaskStatus.done), true);
        expect(r.values, before);
        expect(r.durable, before);
        expect(r.attempts, 1);
        expect(r.writes, 1);
        expect(r.lastExpected, {key: before[key]});
        expect(r.lastUpdates, {key: before[key]});
        expect(PlanApprovalStore(r).contextFor(project), identity);
        c.dispose();
      },
    );
  }
  for (final field in [
    'title',
    'acceptance',
    'check',
    'target',
    'criterion',
    'mapping',
    'rule',
  ]) {
    test(
      '$field change keeps requirement order and reopens every transitive dependent',
      () async {
        final r = Records(), c = controller(r);
        final data = jsonDecode(
          jsonEncode(c.board!.requirements.first.toJson()),
        ) as Map<String, dynamic>;
        switch (field) {
          case 'title':
            data['title'] = 'Changed title';
          case 'acceptance':
            data['acceptance'] = 'Changed acceptance';
          case 'check':
            data['checks'][0]['expectation'] = 'Changed check';
          case 'target':
            data['checks'][0]['target']['name'] = 'changed target';
          case 'criterion':
            data['criteria'][0]['text'] = 'Changed criterion';
          case 'mapping':
            data['criteria'][0]['checkIds'] = ['C2'];
          case 'rule':
            data['criteria'][0]['verificationRule'] = 'allMappedNamedTests';
        }
        expect(
          await c.saveRequirement(
            ProjectRequirement.fromJson(data),
            editing: true,
          ),
          true,
        );
        expect(c.board!.revision, 5);
        expect(c.board!.requirements.map((v) => v.id), ['R1', 'R2', 'R3']);
        expect(
          c.board!.tasks.every((v) => v.status == TaskStatus.queued),
          true,
        );
        expect(r.writes, 1);
        c.dispose();
      },
    );
  }
  test('stale durable bytes refuse even when cached board is semantically unchanged', () async {
    final r = Records(), c = controller(r);
    r.durable[key] = jsonEncode(
      RequirementsBoard(
        revision: 5,
        requirements: board().requirements,
        tasks: board().tasks,
      ).toJson(),
    );
    final cache = Map.of(r.values), durable = Map.of(r.durable);
    expect(
      await c.saveRequirement(c.board!.requirements.first, editing: true),
      false,
    );
    expect(r.attempts, 1);
    expect(r.writes, 0);
    expect(r.values, cache);
    expect(r.durable, durable);
    expect(c.board!.revision, 4);
    c.dispose();
  });
  test('busy notification withdrawal refuses no-op before storage', () async {
    final r = Records(), c = controller(r);
    final before = Map.of(r.values);
    final original = c.board!.requirements.first;
    c.addListener(() {
      if (c.busy) c.dispose();
    });
    expect(await c.saveRequirement(original, editing: true), false);
    expect(r.attempts, 0);
    expect(r.values, before);
  });
  test('delayed same-byte admission rechecks retired original owner and writer serialization', () async {
    final r = Records(),
        c = controller(r),
        other = RequirementsController(project.id, RequirementsStore(r))
          ..load();
    final before = Map.of(r.values);
    r.entered = Completer();
    r.admission = Completer();
    final pending = c.saveRequirement(
      c.board!.requirements.first,
      editing: true,
    );
    try {
      await r.entered!.future.timeout(const Duration(seconds: 1));
      expect(
        await other.saveRequirement(
          other.board!.requirements.first,
          editing: true,
        ),
        false,
      );
      expect(r.attempts, 1);
      c.dispose();
      r.admission!.complete();
      expect(await pending, false);
      expect(r.values, before);
      expect(r.durable, before);
      expect(r.writes, 0);
    } finally {
      if (!r.admission!.isCompleted) r.admission!.complete();
      await pending;
      if (!c.isDisposed) c.dispose();
      other.dispose();
    }
  });
  test(
    'already committed same-byte completion after closure remains historical',
    () async {
      final r = Records(), c = controller(r);
      final before = Map.of(r.values), loaded = c.board;
      r.committed = Completer();
      r.ack = Completer();
      final pending = c.saveRequirement(
        c.board!.requirements.first,
        editing: true,
      );
      try {
        await r.committed!.future.timeout(const Duration(seconds: 1));
        c.dispose();
        r.ack!.complete();
        expect(await pending, false);
        expect(r.values, before);
        expect(r.durable, before);
        expect(r.writes, 1);
        expect(c.board, same(loaded));
      } finally {
        if (!r.ack!.isCompleted) r.ack!.complete();
        await pending;
        if (!c.isDisposed) c.dispose();
      }
    },
  );
  test(
    'lost acknowledgment is not early success despite identical stored bytes',
    () async {
      final r = Records(), c = controller(r);
      final before = Map.of(r.values), loaded = c.board;
      r.lostAck = true;
      expect(
        await c.saveRequirement(c.board!.requirements.first, editing: true),
        false,
      );
      expect(r.attempts, 1);
      expect(r.writes, 1);
      expect(r.values, before);
      expect(r.durable, before);
      expect(c.board, same(loaded));
      expect(c.error, contains('could not be saved'));
      final identity = PlanApprovalStore(r).contextFor(project);
      r.lostAck = false;
      expect(
        await c.saveRequirement(c.board!.requirements.first, editing: true),
        true,
      );
      expect(r.attempts, 2);
      expect(r.writes, 2);
      expect(r.values, before);
      expect(r.durable, before);
      expect(c.board!.revision, 4);
      expect(PlanApprovalStore(r).contextFor(project), identity);
      expect(c.error, isNull);
      c.dispose();
    },
  );
  test('legacy no-op still writes identical bytes and default store save advances revision', () async {
    final r = LegacyRecords(), c = controller(r);
    final before = Map.of(r.values);
    expect(
      await c.saveRequirement(c.board!.requirements.first, editing: true),
      true,
    );
    expect(r.values, before);
    expect(r.writes, 1);
    final saved = await RequirementsStore(r)
        .save(project.id, c.board!, c.board!);
    expect(saved.revision, 5);
    expect(r.writes, 2);
    c.dispose();
  });
  test('semantically equal but different durable raw bytes still refuse original CAS', () async {
    final r = Records(), c = controller(r);
    r.durable[key] = '${r.durable[key]} ';
    final cache = Map.of(r.values), durable = Map.of(r.durable);
    expect(
      await c.saveRequirement(c.board!.requirements[1], editing: true),
      false,
    );
    expect(r.attempts, 1);
    expect(r.writes, 0);
    expect(r.values, cache);
    expect(r.durable, durable);
    c.dispose();
  });
  test(
    'middle real edit reopens only affected task and downstream dependents',
    () async {
      final r = Records(), c = controller(r);
      final data = Map<String, dynamic>.from(c.board!.requirements[1].toJson())
        ..['title'] = 'Changed middle';
      expect(
        await c.saveRequirement(
          ProjectRequirement.fromJson(data),
          editing: true,
        ),
        true,
      );
      expect(c.board!.requirements.map((v) => v.id), ['R1', 'R2', 'R3']);
      expect(c.board!.tasks.map((v) => v.status), [
        TaskStatus.done,
        TaskStatus.queued,
        TaskStatus.queued,
      ]);
      expect(c.board!.revision, 5);
      c.dispose();
    },
  );
  test(
    'adds and task saves retain default revision advancing behavior',
    () async {
      final r = Records(), c = controller(r);
      expect(await c.saveRequirement(requirement('R4')), true);
      expect(c.board!.revision, 5);
      expect(c.board!.requirements.map((v) => v.id), ['R1', 'R2', 'R3', 'R4']);
      expect(c.board!.tasks.every((v) => v.status == TaskStatus.done), true);
      final changedTask = Map<String, dynamic>.from(
        c.board!.tasks.first.toJson(),
      )..['title'] = 'Actually changed task';
      expect(
        await c.saveTask(DevelopmentTask.fromJson(changedTask), editing: true),
        true,
      );
      expect(c.board!.revision, 6);
      expect(r.attempts, 2);
      expect(r.writes, 2);
      c.dispose();
    },
  );
  test(
    'opt-in without an existing record still persists an advancing board',
    () async {
      final r = Records();
      r.durable.addAll(r.values);
      final original = RequirementsBoard();
      final saved = await RequirementsStore(r)
          .save(project.id, original, original, preserveUnchanged: true);
      expect(saved.revision, 1);
      expect(r.attempts, 1);
      expect(r.writes, 1);
      expect(r.lastExpected, {key: null});
      expect(r.lastUpdates!.keys, [key]);
    },
  );
}

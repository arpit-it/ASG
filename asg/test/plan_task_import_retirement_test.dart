// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'dart:async';
import 'dart:convert';

import 'package:asg/controllers/chat_controller.dart';
import 'package:asg/models/chat_message.dart';
import 'package:asg/models/project.dart';
import 'package:asg/models/requirements_board.dart';
import 'package:asg/services/conversation_store.dart';
import 'package:asg/services/plan_approval_store.dart';
import 'package:asg/services/record_storage.dart';
import 'package:asg/services/requirements_store.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';

const project = StudioProject(
  id: 'project',
  name: 'Project',
  description: '',
  type: 'Flutter',
  platforms: ['Web'],
  location: '',
);

class TaskRecords implements ConditionalRecordStorage {
  final values = <String, String>{};
  int attempts = 0, writes = 0;
  Completer<void>? entered, gate;
  bool fail = false, lostAck = false;
  Map<String, String>? lastUpdates;
  @override
  String? getString(String key) => values[key];
  @override
  Future<bool> setString(String key, String value) async =>
      throw StateError('Use CAS');
  @override
  Future<void> commitRecords({
    required Map<String, String?> expected,
    required Map<String, String> updates,
    required void Function() authorize,
  }) async {
    attempts++;
    lastUpdates = Map.of(updates);
    entered?.complete();
    await gate?.future;
    if (fail || expected.entries.any((e) => values[e.key] != e.value)) {
      throw StateError('PRIVATE_TASK_FAILURE');
    }
    authorize();
    writes++;
    values.addAll(updates);
    if (lostAck) throw StateError('PRIVATE_TASK_ACK');
  }
}

TaskRecords seed() {
  final records = TaskRecords();
  final board = RequirementsBoard(
    revision: 3,
    requirements: [
      ProjectRequirement(
        id: 'R1',
        title: 'Retain work',
        acceptance: 'Add current tasks',
      ),
    ],
    tasks: [
      DevelopmentTask(
        id: 'Existing',
        requirementId: 'R1',
        title: 'Previous task',
        status: TaskStatus.done,
      ),
    ],
  );
  records.values.addAll({
    'studio.projects.v1': jsonEncode([project.toJson()]),
    RequirementsStore.key(project.id): jsonEncode(board.toJson()),
    'studio.generation.v1.project': 'RETAINED_WORKING_BYTES',
    'unrelated': 'retained',
  });
  final plan = ChatMessage(
    role: 'assistant',
    content: '```asg-tasks\n{"version":1,"tasks":[{"id":"Added","requirementId":"R1","title":"New task","dependencies":["Existing"]}]}\n```',
    planContext: PlanApprovalStore(records).contextFor(project),
  );
  records.values['studio.chat.v1.project'] = jsonEncode([plan.toJson()]);
  return records;
}

void main() {
  test(
    'busy notification retirement admits no proposed-task storage action',
    () async {
      final records = seed();
      var providers = 0;
      final chat = ChatController(
        project,
        openStore: () async => ConversationStore(records),
        createProvider: (_) {
          providers++;
          throw StateError('No inference');
        },
      );
      await chat.load();
      expect(chat.canAddPlanTasks, true);
      final before = Map.of(records.values);
      final errors = <FlutterErrorDetails>[];
      final previous = FlutterError.onError;
      FlutterError.onError = errors.add;
      try {
        chat.addListener(() {
          if (chat.busy) chat.dispose();
        });
        await chat.addPlanTasks();
        expect(
          {
            'frameworkErrors': errors.length,
            'attempts': records.attempts,
            'writes': records.writes,
          },
          {'frameworkErrors': 0, 'attempts': 0, 'writes': 0},
        );
        expect(records.values, before);
        expect(chat.isDisposed, true);
        expect(chat.error, isNull);
        expect(providers, 0);
        await chat.addPlanTasks();
        expect(records.attempts, 0);
      } finally {
        FlutterError.onError = previous;
        chat.dispose();
      }
    },
  );
  for (final outcome in ['success', 'failure', 'lost acknowledgment']) {
    test(
      'admitted task import $outcome after disposal settles historically without replay',
      () async {
        final records = seed();
        var providers = 0;
        final chat = ChatController(
          project,
          openStore: () async => ConversationStore(records),
          createProvider: (_) {
            providers++;
            throw StateError('No inference');
          },
        );
        await chat.load();
        final before = Map.of(records.values);
        records.entered = Completer<void>();
        records.gate = Completer<void>();
        records.fail = outcome == 'failure';
        records.lostAck = outcome == 'lost acknowledgment';
        final pending = chat.addPlanTasks();
        try {
          await records.entered!.future.timeout(const Duration(seconds: 2));
          chat.dispose();
          final error = chat.error;
          records.gate!.complete();
          await pending;
          expect(records.attempts, 1);
          expect(records.writes, outcome == 'failure' ? 0 : 1);
          expect(
            records.values,
            outcome == 'failure'
                ? before
                : {...before, ...records.lastUpdates!},
          );
          expect(records.lastUpdates!.keys, [
            RequirementsStore.key(project.id),
          ]);
          final saved = RequirementsStore(records).load(project.id);
          expect(saved.revision, outcome == 'failure' ? 3 : 4);
          expect(saved.tasks.first.status, TaskStatus.done);
          if (outcome != 'failure') {
            expect(saved.tasks.last.id, 'Added');
            expect(saved.tasks.last.status, TaskStatus.queued);
          }
          expect(chat.error, error);
          expect(providers, 0);
          await chat.addPlanTasks();
          expect(records.attempts, 1);
        } finally {
          if (!records.gate!.isCompleted) records.gate!.complete();
          await pending;
          chat.dispose();
        }
      },
    );
  }
}

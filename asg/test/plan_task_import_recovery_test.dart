// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'dart:convert';

import 'package:asg/controllers/chat_controller.dart';
import 'package:asg/models/chat_message.dart';
import 'package:asg/models/plan_approval.dart';
import 'package:asg/models/project.dart';
import 'package:asg/models/requirements_board.dart';
import 'package:asg/services/conversation_store.dart';
import 'package:asg/services/plan_approval_store.dart';
import 'package:asg/services/record_storage.dart';
import 'package:asg/services/requirements_store.dart';
import 'package:asg/views/model_chat.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

const project = StudioProject(
  id: 'project',
  name: 'Project',
  description: '',
  type: 'Flutter',
  platforms: ['Web'],
  location: '',
);
const historyKey = 'studio.chat.v1.project';
const approvalKey = 'studio.planApproval.v1.project';

class RecoveryRecords implements ConditionalRecordStorage {
  RecoveryRecords(this.durable, {required this.updateCacheOnLostAck})
    : values = Map.of(durable);
  final Map<String, String> durable, values;
  final bool updateCacheOnLostAck;
  bool loseNextBoardAck = false;
  int attempts = 0, writes = 0;
  @override
  String? getString(String key) => values[key];
  @override
  Future<bool> setString(String key, String value) async =>
      throw StateError('Use supplied CAS');
  @override
  Future<void> commitRecords({
    required Map<String, String?> expected,
    required Map<String, String> updates,
    required void Function() authorize,
  }) async {
    attempts++;
    if (expected.entries.any((e) => durable[e.key] != e.value)) {
      throw StateError('PRIVATE_DURABLE_CONFLICT');
    }
    authorize();
    durable.addAll(updates);
    if (updates.isNotEmpty) writes++;
    final lost =
        loseNextBoardAck &&
        updates.containsKey(RequirementsStore.key(project.id));
    if (!lost || updateCacheOnLostAck) values.addAll(updates);
    if (lost) {
      loseNextBoardAck = false;
      throw StateError('PRIVATE_LOST_ACK');
    }
  }
}

RequirementsBoard board({bool imported = false}) => RequirementsBoard(
  revision: imported ? 4 : 3,
  requirements: [
    ProjectRequirement(
      id: 'R1',
      title: 'Retain work',
      acceptance: 'Add reviewed tasks',
    ),
  ],
  tasks: [
    DevelopmentTask(
      id: 'Existing',
      requirementId: 'R1',
      title: 'Previous task',
      status: TaskStatus.done,
    ),
    if (imported)
      DevelopmentTask(
        id: 'Added',
        requirementId: 'R1',
        title: 'New task',
        dependencies: ['Existing'],
      ),
  ],
);

RecoveryRecords seed(bool updateCache) {
  final records = RecoveryRecords({}, updateCacheOnLostAck: updateCache);
  records.values.addAll({
    'studio.projects.v1': jsonEncode([project.toJson()]),
    RequirementsStore.key(project.id): jsonEncode(board().toJson()),
    'studio.generation.v1.project': 'RETAINED_WORKING_BYTES',
    'unrelated': 'retained',
  });
  final message = ChatMessage(
    role: 'assistant',
    content: '```asg-tasks\n{"version":1,"tasks":[{"id":"Added","requirementId":"R1","title":"New task","dependencies":["Existing"]}]}\n```',
    planContext: PlanApprovalStore(records).contextFor(project),
  );
  records.values[historyKey] = jsonEncode([message.toJson()]);
  records.values[approvalKey] = jsonEncode(
    PlanApproval(
      messageIndex: 0,
      content: message.content,
      context: message.planContext!,
      approved: true,
      recordedAt: DateTime.utc(2026, 12, 15),
    ).toJson(),
  );
  records.durable.addAll(records.values);
  return records;
}

void main() {
  for (final updateCache in [true, false]) {
    testWidgets(
      'active task import lost ACK with ${updateCache ? 'updated' : 'stale'} cache preserves durable tasks without replay',
      (tester) async {
        tester.view.physicalSize = const Size(900, 1500);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        final records = seed(updateCache), before = <String, String>{};
        before.addAll(records.durable);
        var providers = 0;
        ChatController open(RecoveryRecords storage) => ChatController(
          project,
          openStore: () async => ConversationStore(storage),
          createProvider: (_) {
            providers++;
            throw StateError('No inference is permitted');
          },
        )..selectMode(ConversationMode.plan);
        final chat = open(records);
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: ModelChat(project: project, controller: chat),
            ),
          ),
        );
        await tester.pumpAndSettle();
        final add = find.text('Add proposed tasks to board');
        TextButton button() => tester.widget<TextButton>(
          find.widgetWithText(TextButton, 'Add proposed tasks to board'),
        );
        expect(chat.planApproved, true);
        expect(button().onPressed, isNotNull);
        records.loseNextBoardAck = true;
        await tester.tap(add);
        await tester.pumpAndSettle();
        final expected = {
          ...before,
          RequirementsStore.key(project.id): jsonEncode(
            board(imported: true).toJson(),
          ),
        };
        expect(records.durable, expected);
        expect(records.attempts, 1);
        expect(records.writes, 1);
        expect(chat.error, contains('Task import could not be confirmed'));
        expect(
          find.textContaining('Task import could not be confirmed'),
          findsOneWidget,
        );
        expect(
          '${chat.error} ${chat.requestDiagnostic}',
          isNot(contains('PRIVATE')),
        );
        expect(chat.error, contains('Tasks may already have been saved'));
        expect(chat.error, isNot(contains('could not be saved')));
        expect(chat.error, contains('Reopen the project'));
        expect(
          chat.error,
          isNot(contains('existing task records have not been replaced')),
        );
        expect(records.durable[historyKey], before[historyKey]);
        expect(records.durable[approvalKey], before[approvalKey]);
        expect(providers, 0);
        if (updateCache) {
          expect(chat.canAddPlanTasks, false);
          expect(chat.planApproved, false);
          expect(chat.outdatedApproval, true);
          expect(button().onPressed, isNull);
          await chat.addPlanTasks();
          expect(records.attempts, 1);
        } else {
          // The session snapshot is stale, not a claim about physical durability.
          expect(chat.canAddPlanTasks, true);
          expect(button().onPressed, isNotNull);
          await tester.tap(add);
          await tester.pumpAndSettle();
          expect(records.attempts, 2);
          expect(records.writes, 1);
        }
        expect(records.durable, expected);
        expect(providers, 0);
        await tester.pumpWidget(const SizedBox.shrink());
        expect(chat.isDisposed, true);
        // A new supplied memory snapshot is an explicit fresh read, not a physical
        // database reopen and never acknowledgment inferred from old cached bytes.
        final freshRecords = RecoveryRecords(
          records.durable,
          updateCacheOnLostAck: true,
        );
        final fresh = open(freshRecords);
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: ModelChat(project: project, controller: fresh),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(
          jsonEncode(fresh.messages.map((m) => m.toJson()).toList()),
          before[historyKey],
        );
        expect(fresh.planApproved, false);
        expect(fresh.outdatedApproval, true);
        expect(fresh.canAddPlanTasks, false);
        expect(button().onPressed, isNull);
        expect(
          find.text('Earlier approval is outdated. Review a current draft.'),
          findsOneWidget,
        );
        final saved = RequirementsStore(freshRecords).load(project.id);
        expect(saved.toJson(), board(imported: true).toJson());
        expect(saved.tasks.map((t) => t.id).toSet().length, saved.tasks.length);
        expect(freshRecords.attempts, 0);
        expect(freshRecords.writes, 0);
        expect(freshRecords.durable, expected);
        expect(providers, 0);
        await tester.pumpWidget(const SizedBox.shrink());
        expect(fresh.isDisposed, true);
      },
    );
  }
}

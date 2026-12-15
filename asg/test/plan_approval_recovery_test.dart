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
const approvalKey = 'studio.planApproval.v1.project';
const historyKey = 'studio.chat.v1.project';
const affirmative = 'Latest saved plan approved for these requirements.';
const negative =
    'No current plan approval. Only newly saved Plan drafts can be approved.';

class ApprovalRecords implements ConditionalRecordStorage {
  ApprovalRecords(this.durable, {required this.updateCacheOnLostAck})
    : values = Map.of(durable);
  final Map<String, String> durable, values;
  final bool updateCacheOnLostAck;
  int attempts = 0, writes = 0;
  bool loseNextDecisionAck = false, failNextDecision = false;
  Map<String, String>? lastUpdates;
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
      throw StateError('PRIVATE_INPUT_CONFLICT');
    }
    authorize();
    if (failNextDecision && updates.containsKey(approvalKey)) {
      failNextDecision = false;
      throw StateError('PRIVATE_PRECOMMIT_FAILURE');
    }
    lastUpdates = Map.of(updates);
    durable.addAll(updates);
    if (updates.isNotEmpty) writes++;
    final lost = loseNextDecisionAck && updates.containsKey(approvalKey);
    if (!lost || updateCacheOnLostAck) values.addAll(updates);
    if (lost) {
      loseNextDecisionAck = false;
      throw StateError('PRIVATE_LOST_ACK');
    }
  }
}

ApprovalRecords seed({required bool granting, required bool updateCache}) {
  final records = ApprovalRecords({}, updateCacheOnLostAck: updateCache);
  final board = RequirementsBoard(
    revision: 3,
    requirements: [
      ProjectRequirement(
        id: 'R1',
        title: 'Retain decision',
        acceptance: 'Review saved Plan',
      ),
    ],
    tasks: const [],
  );
  records.values.addAll({
    'studio.projects.v1': jsonEncode([project.toJson()]),
    RequirementsStore.key(project.id): jsonEncode(board.toJson()),
    'studio.generation.v1.project': 'RETAINED_WORKING_BYTES',
    'unrelated': 'retained',
  });
  final message = ChatMessage(
    role: 'assistant',
    content: 'Current advisory Plan for review only.',
    planContext: PlanApprovalStore(records).contextFor(project),
  );
  records.values[historyKey] = jsonEncode([message.toJson()]);
  records.values[approvalKey] = jsonEncode(
    PlanApproval(
      messageIndex: 0,
      content: message.content,
      context: message.planContext!,
      approved: !granting,
      recordedAt: DateTime.utc(2026, 12, 15),
    ).toJson(),
  );
  records.durable.addAll(records.values);
  return records;
}

void main() {
  for (final granting in [true, false]) {
    testWidgets(
      '${granting ? 'grant' : 'withdraw'} precommit failure keeps explicit same-action retry available',
      (tester) async {
        tester.view.physicalSize = const Size(900, 1500);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        final records = seed(granting: granting, updateCache: true);
        final before = Map.of(records.durable);
        var providers = 0;
        final chat = ChatController(
          project,
          openStore: () async => ConversationStore(records),
          createProvider: (_) {
            providers++;
            throw StateError('No inference');
          },
        )..selectMode(ConversationMode.plan);
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: ModelChat(project: project, controller: chat),
            ),
          ),
        );
        await tester.pumpAndSettle();
        final action = find.text(
          granting ? 'Approve latest saved plan' : 'Withdraw approval',
        );
        records.failNextDecision = true;
        await tester.tap(action);
        await tester.pumpAndSettle();
        expect(chat.error, isNotNull);
        expect(records.durable, before);
        expect(records.writes, 0);
        expect(records.attempts, 1);
        expect(chat.planApproved, !granting);
        await tester.tap(action);
        await tester.pumpAndSettle();
        expect(chat.error, isNull);
        expect(chat.planApproved, granting);
        expect(find.text(granting ? affirmative : negative), findsOneWidget);
        expect(records.attempts, 2);
        expect(records.writes, 1);
        expect(records.durable, {...before, ...records.lastUpdates!});
        expect(providers, 0);
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  }

  for (final granting in [true, false]) {
    for (final updateCache in [true, false]) {
      testWidgets(
        '${granting ? 'grant' : 'withdraw'} committed lost ACK with ${updateCache ? 'updated' : 'stale'} cache presents uncertain decision',
        (tester) async {
          tester.view.physicalSize = const Size(900, 1500);
          tester.view.devicePixelRatio = 1;
          addTearDown(tester.view.resetPhysicalSize);
          addTearDown(tester.view.resetDevicePixelRatio);
          final records = seed(granting: granting, updateCache: updateCache),
              before = <String, String>{};
          before.addAll(records.durable);
          var providers = 0;
          ChatController open(ApprovalRecords storage) => ChatController(
            project,
            openStore: () async => ConversationStore(storage),
            createProvider: (_) {
              providers++;
              throw StateError('No inference permitted');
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
          expect(chat.planApproved, !granting);
          records.loseNextDecisionAck = true;
          await tester.tap(
            find.text(
              granting ? 'Approve latest saved plan' : 'Withdraw approval',
            ),
          );
          await tester.pumpAndSettle();
          final saved = PlanApproval.fromJson(
            jsonDecode(records.durable[approvalKey]!) as Map<String, dynamic>,
          );
          expect(saved.approved, granting);
          expect(saved.content, chat.messages.single.content);
          expect(saved.context, chat.messages.single.planContext);
          expect(records.lastUpdates!.keys, [approvalKey]);
          final committed = {
            ...before,
            approvalKey: jsonEncode(saved.toJson()),
          };
          expect(records.durable, committed);
          expect(
            records.values[approvalKey],
            updateCache ? committed[approvalKey] : before[approvalKey],
          );
          expect(records.attempts, 1);
          expect(records.writes, 1);
          expect(providers, 0);
          expect(
            '${chat.error} ${chat.requestDiagnostic}',
            isNot(contains('PRIVATE')),
          );
          final error = chat.error ?? '';
          final presentation = {
            'uncertainConfirmation': error.contains('could not be confirmed'),
            'neutralVisible': find
                .textContaining('Plan approval update could not be confirmed')
                .evaluate()
                .isNotEmpty,
            'mayAlreadyBeSaved': error.contains('may already'),
            'reopenDirection': error.contains('Reopen'),
            'claimsPriorUnchanged': error.contains('have not been replaced'),
            'affirmativeVisible': find.text(affirmative).evaluate().isNotEmpty,
            'negativeVisible': find.text(negative).evaluate().isNotEmpty,
          };
          await tester.pumpWidget(const SizedBox.shrink());
          expect(chat.isDisposed, true);
          // Explicit new supplied snapshot, not physical database or cache-equality
          // proof. It must reveal the actual stored decision without replay.
          final freshRecords = ApprovalRecords(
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
          expect(fresh.planApproved, granting);
          expect(fresh.error, isNull);
          expect(fresh.approvalError, isNull);
          expect(find.text(granting ? affirmative : negative), findsOneWidget);
          expect(
            jsonEncode(fresh.messages.map((m) => m.toJson()).toList()),
            before[historyKey],
          );
          expect(freshRecords.durable, committed);
          expect(freshRecords.attempts, 0);
          expect(freshRecords.writes, 0);
          expect(providers, 0);
          await tester.pumpWidget(const SizedBox.shrink());
          expect(fresh.isDisposed, true);
          expect(presentation, {
            'uncertainConfirmation': true,
            'neutralVisible': true,
            'mayAlreadyBeSaved': true,
            'reopenDirection': true,
            'claimsPriorUnchanged': false,
            'affirmativeVisible': false,
            'negativeVisible': false,
          });
        },
      );
    }
  }
}

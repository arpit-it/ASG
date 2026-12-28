// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'dart:convert';
import 'dart:io';

import 'package:asg/controllers/chat_controller.dart';
import 'package:asg/models/project.dart';
import 'package:asg/services/conversation_store.dart';
import 'package:asg/services/studio_database.dart';
import 'package:asg/services/studio_store.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sembast/sembast_io.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'initial_request_live_readiness_test.dart' show readyLiveMetadataClient;
import 'live_model_config.dart';
import 'planning_conversation_test.dart' show project;
import 'streaming_model_test.dart' show frame, sseClient;

Stream<List<int>> _suppliedReply() async* {
  for (final text in ['Which day should ', 'the week start on?']) {
    yield utf8.encode(
      frame('message', {
        'model': liveModelId,
        'choices': [
          {
            'delta': {'content': text},
          },
        ],
      }),
    );
  }
  yield utf8.encode('data: [DONE]\n\n');
}

Future<void> _exerciseDiscuss({required bool live}) async {
  final root = await Directory.systemTemp.createTemp('asg-discuss-');
  addTearDown(() => root.delete(recursive: true));
  final path = '${root.path}/studio.db';
  SharedPreferences.setMockInitialValues({});
  final preferences = await SharedPreferences.getInstance();
  var requests = 0;
  const question =
      'Ask one short clarifying question about the start of the week for this weekly planner. Include the word week.';
  late String answer;

  // Close the first database and controller completely before opening the next.
  for (final reopen in [false, true]) {
    final db = await databaseFactoryIo.openDatabase(path);
    try {
      final records = await StudioDatabase.migrate(db, preferences);
      if (!reopen) {
        await selectLiveModel(
          records,
          createMetadataClient: live ? null : readyLiveMetadataClient,
        );
        await StudioStore(records).save([project]);
      }
      final saved = StudioStore(records).load().single;
      expect(saved.id, project.id);
      final controller = ChatController(
        saved,
        openStore: () async => ConversationStore(records),
        createProvider: (config) {
          requests++;
          if (reopen || requests != 1) throw StateError('Unexpected replay');
          return LiveResponseModelProvider(
            config,
            client: live ? null : sseClient(_suppliedReply()),
            maxTokens: config.chatOutputTokens,
            idleTimeout: ChatController.inactivityLimit,
            totalTimeout: ChatController.requestLimit,
          );
        },
      );
      try {
        await controller.load();
        expect(controller.mode, ConversationMode.discuss);
        if (!reopen) {
          final drafts = <String>{};
          controller.addListener(() {
            if (controller.draftResponse.isNotEmpty) {
              drafts.add(controller.draftResponse);
            }
          });
          expect(await controller.send(question), isTrue);
          expect(controller.error, isNull);
          expect(drafts.length, greaterThan(1));
          answer = drafts.last.trim();
          expect(answer.toLowerCase().contains('week'), isTrue);
          expect(answer.contains('?'), isTrue);
        }
        expect(requests, 1);
        expect(controller.messages, hasLength(2));
        expect(controller.messages.first.role, 'user');
        expect(controller.messages.first.content == question, isTrue);
        final reply = controller.messages.last;
        expect(reply.role, 'assistant');
        expect(reply.content == answer, isTrue);
        expect(reply.planContext, isNull);
        expect(reply.modelRequest?.model, liveModelId);
        expect(reply.modelRequest?.responseModel, liveModelId);
      } finally {
        controller.dispose();
      }
    } finally {
      await db.close();
    }
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('Discuss streaming fixture survives native database reopen', () {
    return _exerciseDiscuss(live: false);
  });

  test(
    'real local Qwen Discuss streams one project reply and survives native reopen',
    () async {
      final previous = HttpOverrides.current;
      HttpOverrides.global = null;
      try {
        await _exerciseDiscuss(live: true);
      } finally {
        HttpOverrides.global = previous;
      }
    },
    skip: !const bool.fromEnvironment('ASG_REAL_INFERENCE'),
    timeout: const Timeout(Duration(minutes: 4)),
  );
}

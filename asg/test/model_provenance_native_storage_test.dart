// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

@TestOn('vm')
library;

import 'dart:io';

import 'package:asg/controllers/ask_controller.dart';
import 'package:asg/controllers/chat_controller.dart';
import 'package:asg/models/ask_conversation.dart';
import 'package:asg/models/chat_message.dart';
import 'package:asg/models/local_model_config.dart';
import 'package:asg/models/model_request_provenance.dart';
import 'package:asg/models/project.dart';
import 'package:asg/services/ask_store.dart';
import 'package:asg/services/conversation_store.dart';
import 'package:asg/services/model_settings_store.dart';
import 'package:asg/services/studio_database.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sembast/sembast_io.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'stale database snapshots cannot route a retry or new project prompt',
    () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final dir = await Directory.systemTemp.createTemp('asg-destination-');
      final path = '${dir.path}/records.db';
      var db = await databaseFactoryIo.openDatabase(path);
      try {
        final first = await StudioDatabase.migrate(db, prefs);
        await AskStore(first).save([], [
          AskConversation(
            id: 'ask-1',
            messages: [
              const ChatMessage(role: 'user', content: 'Retained question'),
            ],
          ),
        ]);
        const project = StudioProject(
          id: 'project',
          name: 'Project',
          description: '',
          type: 'Flutter',
          platforms: ['Web'],
          location: '',
        );
        var calls = 0;
        Never refuse(LocalModelConfig config) {
          calls++;
          throw StateError('Unexpected model request');
        }

        final ask = AskController(AskStore(first), createProvider: refuse);
        await ask.load();
        final chat = ChatController(
          project,
          openStore: () async => ConversationStore(first),
          createProvider: refuse,
        );
        addTearDown(ask.dispose);
        addTearDown(chat.dispose);
        await chat.load();
        final second = await StudioDatabase.migrate(db, prefs);
        await ModelSettingsStore(second)
            .save(const LocalModelConfig(model: 'changed'));
        expect(first.getString(ModelSettingsStore.activeKey), isNull);
        await ask.retryAnswer();
        expect(ask.error, contains('Reopen'));
        expect(await chat.send('New question'), false);
        expect(chat.error, contains('reopen'));
        expect(calls, 0);
        await db.close();
        db = await databaseFactoryIo.openDatabase(path);
        final reopened = await StudioDatabase.migrate(db, prefs);
        expect(ModelSettingsStore(reopened).load().model, 'changed');
        expect(
          AskStore(reopened).load().single.messages.single.content,
          'Retained question',
        );
        expect(ConversationStore(reopened).load(project.id), isEmpty);
      } finally {
        await db.close();
        await dir.delete(recursive: true);
      }
    },
  );

  test('native database reopens completed request metadata with legacy replies intact', () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final dir = await Directory.systemTemp.createTemp(
      'asg-request-provenance-',
    );
    final path = '${dir.path}/records.db';
    var db = await databaseFactoryIo.openDatabase(path);
    try {
      final records = await StudioDatabase.migrate(db, prefs);
      await ConversationStore(records).save('project', [
        const ChatMessage(role: 'assistant', content: 'Legacy'),
        const ChatMessage(
          role: 'assistant',
          content: 'Completed',
          modelRequest: ModelRequestProvenance(
            model: 'requested-model',
            outputTokens: 1024,
          ),
        ),
      ]);
      await db.close();
      db = await databaseFactoryIo.openDatabase(path);
      final reopened = await StudioDatabase.migrate(db, prefs);
      final saved = ConversationStore(reopened).load('project');
      expect(saved.first.modelRequest, isNull);
      expect(saved.last.modelRequest!.model, 'requested-model');
      expect(saved.last.modelRequest!.outputTokens, 1024);
    } finally {
      await db.close();
      await dir.delete(recursive: true);
    }
  });
}

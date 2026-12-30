// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'dart:io';

import 'package:asg/controllers/ask_controller.dart';
import 'package:asg/models/ask_conversation.dart';
import 'package:asg/models/chat_message.dart';
import 'package:asg/models/model_request_provenance.dart';
import 'package:asg/services/ask_store.dart';
import 'package:asg/services/studio_database.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sembast/sembast_io.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'ask_storage_cases.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'Ask real disk database survives two reopens and corrupt-record isolation',
    () async {
      final dir = await Directory.systemTemp.createTemp('asg-ask-storage-');
      try {
        await verifyAskStorage(databaseFactoryIo, '${dir.path}/ask.db');
      } finally {
        await dir.delete(recursive: true);
      }
    },
  );

  for (final peer in [false, true]) {
    final writer = peer ? 'a second adapter' : 'the same adapter';
    for (final pending in [false, true]) {
      final change = pending
          ? 'answers a pending question'
          : 'creates a thread';
      test(
        'Ask reopens the saved reply when $writer $change',
        () => _verifyReopen(peer: peer, pending: pending),
      );
    }
  }
}

Future<void> _verifyReopen({required bool peer, required bool pending}) async {
  final dir = await Directory.systemTemp.createTemp('asg-ask-reopen-');
  addTearDown(() => dir.delete(recursive: true));
  final path = '${dir.path}/ask.db';
  SharedPreferences.setMockInitialValues({});
  final prefs = await SharedPreferences.getInstance();
  var db = await databaseFactoryIo.openDatabase(path);
  addTearDown(() => db.close());
  final first = await StudioDatabase.migrate(db, prefs);
  const otherKey = 'studio.chat.v1.unrelated';
  const otherValue = '[{"role":"user","content":"Separate project"}]';
  await first.setString(otherKey, otherValue);

  const question = ChatMessage(role: 'user', content: 'Explain streams');
  const answer = ChatMessage(
    role: 'assistant',
    content: 'A stream delivers events. Ω',
    modelRequest: ModelRequestProvenance(
      model: 'fixture-model',
      responseModel: 'fixture-model',
      outputTokens: 512,
    ),
  );
  final before = [
    if (pending) AskConversation(id: 'ask-1', messages: [question]),
  ];
  final after = [
    AskConversation(id: 'ask-1', messages: [question, answer]),
  ];
  if (pending) await AskStore(first).save([], before);

  var providers = 0;
  Future<AskController> open(StudioDatabase records) async {
    final controller = AskController(
      AskStore(records),
      createProvider: (_) {
        providers++;
        throw StateError('Unexpected model request');
      },
    );
    addTearDown(controller.dispose);
    await controller.load();
    return controller;
  }

  final rows = StoreRef<String, String>('records');
  final saved = AskStore.encode(after);
  Future<void> verifyRows() async {
    expect(await rows.record(AskStore.key).get(db) == saved, isTrue);
    expect(await rows.record(otherKey).get(db) == otherValue, isTrue);
  }

  void verifyReply(AskController controller) {
    expect(controller.ready, isTrue);
    expect(controller.error, isNull);
    expect(controller.messages.length, 2);
    expect(controller.selectedId, 'ask-1');
    expect(controller.messages.first.role, 'user');
    expect(controller.messages.first.content == question.content, isTrue);
    final reply = controller.messages.last;
    expect(reply.role, 'assistant');
    expect(reply.content == answer.content, isTrue);
    expect(reply.modelRequest?.model, 'fixture-model');
    expect(reply.modelRequest?.responseModel, 'fixture-model');
    expect(reply.modelRequest?.outputTokens, 512);
    expect(controller.canRetryAnswer, isFalse);
  }

  final current = await open(first);
  expect(current.ready, isTrue);
  expect(current.messages.length, pending ? 1 : 0);
  final writer = peer ? await StudioDatabase.migrate(db, prefs) : first;
  await AskStore(writer).save(before, after);

  // A screen still holding the old snapshot must not overwrite or replay it.
  if (pending) {
    expect(current.canRetryAnswer, isTrue);
    await current.retryAnswer();
    expect(current.error, isNotNull);
  }
  expect(await current.send('Stale follow-up'), isFalse);
  expect(providers, 0);
  await verifyRows();

  final reopened = await open(first);
  await current.load();
  await verifyRows();
  await db.close();
  db = await databaseFactoryIo.openDatabase(path);
  final cold = await open(await StudioDatabase.migrate(db, prefs));
  await verifyRows();
  expect(providers, 0);
  verifyReply(cold);
  verifyReply(reopened);
  verifyReply(current);
}

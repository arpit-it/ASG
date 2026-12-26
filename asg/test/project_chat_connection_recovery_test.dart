// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'dart:convert';

import 'package:asg/controllers/chat_controller.dart';
import 'package:asg/models/local_model_config.dart';
import 'package:asg/models/model_connection_preset.dart';
import 'package:asg/models/project.dart';
import 'package:asg/services/conversation_store.dart';
import 'package:asg/services/model_settings_store.dart';
import 'package:asg/services/record_storage.dart';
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
const prior = ModelConnectionPreset(
  name: 'Prior',
  config: LocalModelConfig(model: 'prior-model'),
);
const next = ModelConnectionPreset(
  name: 'Next',
  config: LocalModelConfig(model: 'next-model'),
);
const selectionKey = '${ConversationStore.selectionPrefix}project';
String selection(ModelConnectionPreset? value) =>
    jsonEncode({'version': 1, 'preset': value?.toJson()});

class ConnectionRecords implements ConditionalRecordStorage {
  ConnectionRecords(this.durable, {required this.updateCacheOnLostAck})
    : values = Map.of(durable);
  final Map<String, String> values, durable;
  final bool updateCacheOnLostAck;
  int attempts = 0, writes = 0;
  bool loseNextSelectionAck = false, failNextSelection = false;
  Map<String, String>? lastUpdates;
  @override
  String? getString(String key) => values[key];
  @override
  Future<bool> setString(String key, String value) async {
    values[key] = value;
    durable[key] = value;
    return true;
  }

  @override
  Future<void> commitRecords({
    required Map<String, String?> expected,
    required Map<String, String> updates,
    required void Function() authorize,
  }) async {
    attempts++;
    if (expected.entries.any((e) => durable[e.key] != e.value)) {
      throw StateError('PRIVATE_SELECTION_CONFLICT');
    }
    authorize();
    if (failNextSelection && updates.containsKey(selectionKey)) {
      failNextSelection = false;
      throw StateError('PRIVATE_PRECOMMIT_FAILURE');
    }
    lastUpdates = Map.of(updates);
    durable.addAll(updates);
    if (updates.isNotEmpty) writes++;
    final lost = loseNextSelectionAck && updates.containsKey(selectionKey);
    if (!lost || updateCacheOnLostAck) values.addAll(updates);
    if (lost) {
      loseNextSelectionAck = false;
      throw StateError('PRIVATE_LOST_ACK');
    }
  }
}

Future<ConnectionRecords> seed({
  required bool global,
  required bool updateCache,
}) async {
  final records = ConnectionRecords({}, updateCacheOnLostAck: updateCache);
  await ModelSettingsStore(records)
      .save(const LocalModelConfig(model: 'global-model'));
  await ModelSettingsStore(records).savePresets([next]);
  final extras = {
    selectionKey: selection(global ? null : prior),
    'studio.chat.v1.project': jsonEncode([
      {'role': 'user', 'content': 'Retained question'},
      {'role': 'assistant', 'content': 'Retained answer'},
    ]),
    'studio.generation.v1.project': 'RETAINED_WORKING_BYTES',
    'unrelated': 'retained',
  };
  records.values.addAll(extras);
  records.durable.addAll(extras);
  records.attempts = records.writes = 0;
  return records;
}

void main() {
  for (final global in [false, true]) {
    testWidgets(
      '${global ? 'global' : 'preset'} selection precommit failure permits explicit retry without inference',
      (tester) async {
        tester.view.physicalSize = const Size(900, 1500);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        final records = await seed(global: global, updateCache: true);
        final before = Map.of(records.durable);
        var providers = 0;
        final chat = ChatController(
          project,
          openStore: () async => ConversationStore(records),
          createProvider: (_) {
            providers++;
            throw StateError('No inference');
          },
        );
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: ModelChat(project: project, controller: chat),
            ),
          ),
        );
        await tester.pumpAndSettle();
        records.failNextSelection = true;
        await chat.choosePreset(chat.presets.single);
        await tester.pumpAndSettle();
        expect(records.durable, before);
        expect(records.writes, 0);
        expect(chat.error, isNotNull);
        expect(await chat.send('Unconfirmed selection'), false);
        expect(records.attempts, 1);
        expect(chat.canChooseConnection, true);
        await chat.choosePreset(chat.presets.single);
        await tester.pumpAndSettle();
        expect(chat.error, isNull);
        expect(chat.connectionPreset!.config.model, 'next-model');
        expect(find.text('Selected: Next · next-model'), findsOneWidget);
        expect(records.durable, {...before, selectionKey: selection(next)});
        expect(records.writes, 1);
        expect(records.attempts, 2);
        expect(providers, 0);
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
    for (final updateCache in [true, false]) {
      testWidgets(
        '${global ? 'global' : 'preset'} selection committed lost ACK ${updateCache ? 'updated' : 'stale'} cache qualifies last loaded choice',
        (tester) async {
          tester.view.physicalSize = const Size(900, 1500);
          tester.view.devicePixelRatio = 1;
          addTearDown(tester.view.resetPhysicalSize);
          addTearDown(tester.view.resetDevicePixelRatio);
          final records = await seed(global: global, updateCache: updateCache);
          final before = Map.of(records.durable);
          var providers = 0;
          ChatController open(ConnectionRecords storage) => ChatController(
            project,
            openStore: () async => ConversationStore(storage),
            createProvider: (_) {
              providers++;
              throw StateError('No inference');
            },
          );
          final chat = open(records);
          await tester.pumpWidget(
            MaterialApp(
              home: Scaffold(
                body: ModelChat(project: project, controller: chat),
              ),
            ),
          );
          await tester.pumpAndSettle();
          await tester.tap(find.text('Project advisory-chat connection'));
          await tester.pumpAndSettle();
          records.loseNextSelectionAck = true;
          await chat.choosePreset(chat.presets.single);
          await tester.pumpAndSettle();
          expect(await chat.send('Unconfirmed selection'), false);
          expect(
            tester.widget<TextField>(find.byType(TextField)).enabled,
            false,
          );
          expect(
            tester
                .widget<IconButton>(find.widgetWithIcon(IconButton, Icons.send))
                .onPressed,
            isNull,
          );
          final committed = {...before, selectionKey: selection(next)};
          expect(records.lastUpdates!.keys, [selectionKey]);
          expect(records.durable, committed);
          expect(
            records.values[selectionKey],
            updateCache ? committed[selectionKey] : before[selectionKey],
          );
          expect(
            chat.connectionPreset?.config.model,
            global ? isNull : 'prior-model',
          );
          expect(records.attempts, 1);
          expect(records.writes, 1);
          expect(providers, 0);
          expect(
            '${chat.error} ${chat.requestDiagnostic}',
            isNot(contains('PRIVATE')),
          );
          final error = chat.error ?? '';
          final tile = tester.widget<ExpansionTile>(
            find.byKey(const ValueKey('projectChatConnectionSettings')),
          );
          final subtitle = (tile.subtitle! as Text).data!;
          final choice = tester.widget<DropdownButton<Object>>(
            find.byKey(const ValueKey('projectChatConnection')),
          );
          final currentItem = choice.items!.singleWhere(
            (item) => item.value == choice.value,
          );
          final selectedLabel = (currentItem.child as Text).data!;
          final presentation = {
            'uncertain': error.contains('could not be confirmed'),
            'maySaved': error.contains('may already'),
            'reopen': error.contains('Reopen'),
            'qualifiedSubtitle': subtitle.contains('Last loaded'),
            'qualifiedDropdown': selectedLabel.contains('Last loaded'),
            'currentModelClaim': find
                .textContaining('Requested model:')
                .evaluate()
                .isNotEmpty,
            'currentGlobalClaim': find
                .text(
                  'Discuss, Plan and Review use current global settings for each request.',
                )
                .evaluate()
                .isNotEmpty,
          };
          await tester.pumpWidget(const SizedBox.shrink());
          expect(chat.isDisposed, true);
          // Explicit new supplied memory snapshot, not physical database reopen.
          final freshRecords = ConnectionRecords(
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
          expect(fresh.connectionPreset!.config.model, 'next-model');
          expect(fresh.error, isNull);
          expect(
            tester.widget<TextField>(find.byType(TextField)).enabled,
            true,
          );
          expect(
            tester
                .widget<IconButton>(find.widgetWithIcon(IconButton, Icons.send))
                .onPressed,
            isNotNull,
          );
          expect(find.text('Selected: Next · next-model'), findsOneWidget);
          expect(freshRecords.durable, committed);
          expect(freshRecords.writes, 0);
          expect(freshRecords.attempts, 0);
          expect(providers, 0);
          await tester.pumpWidget(const SizedBox.shrink());
          expect(presentation, {
            'uncertain': true,
            'maySaved': true,
            'reopen': true,
            'qualifiedSubtitle': true,
            'qualifiedDropdown': true,
            'currentModelClaim': false,
            'currentGlobalClaim': false,
          });
        },
      );
    }
  }
}

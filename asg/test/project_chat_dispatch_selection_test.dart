// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'dart:async';
import 'dart:convert';

import 'package:asg/controllers/chat_controller.dart';
import 'package:asg/models/local_model_config.dart';
import 'package:asg/models/model_connection_preset.dart';
import 'package:asg/models/project.dart';
import 'package:asg/services/conversation_store.dart';
import 'package:asg/services/model_provider.dart';
import 'package:asg/services/model_settings_store.dart';
import 'package:asg/services/record_storage.dart';
import 'package:flutter_test/flutter_test.dart';

import 'project_chat_connection_recovery_test.dart' as recovery;

const project = StudioProject(
  id: 'project',
  name: 'Project',
  description: '',
  type: 'Flutter',
  platforms: ['Web'],
  location: '',
);
const original = ModelConnectionPreset(
  name: 'Original',
  config: LocalModelConfig(model: 'original-model', chatOutputTokens: 512),
);
const replacement = ModelConnectionPreset(
  name: 'Replacement',
  config: LocalModelConfig(model: 'replacement-model', chatOutputTokens: 1024),
);
String selection(ModelConnectionPreset? value) =>
    jsonEncode({'version': 1, 'preset': value?.toJson()});
const connectionKey = '${ConversationStore.selectionPrefix}project';
const historyKey = 'studio.chat.v1.project';

class ChatRecords implements ConditionalRecordStorage {
  final values = <String, String>{'unrelated': 'retained'};
  final updates = <Map<String, String>>[];
  Completer<void>? committed, acknowledgment;
  bool pausePrompt = false;
  bool pauseDispatch = false;
  @override
  String? getString(String key) => values[key];
  @override
  Future<bool> setString(String key, String value) async {
    values[key] = value;
    return true;
  }

  @override
  Future<void> commitRecords({
    required Map<String, String?> expected,
    required Map<String, String> updates,
    required void Function() authorize,
  }) async {
    if (pauseDispatch && updates.isEmpty) {
      committed!.complete();
      await acknowledgment!.future;
    }
    if (expected.entries.any((e) => values[e.key] != e.value)) {
      throw StateError('Private stale history');
    }
    authorize();
    if (updates.isNotEmpty) this.updates.add(Map.of(updates));
    values.addAll(updates);
    if (pausePrompt && updates.containsKey(historyKey)) {
      pausePrompt = false;
      committed!.complete();
      await acknowledgment!.future;
    }
  }
}

class Reply implements ModelResponseIdentityProvider {
  Reply(this.model, {this.gate});
  final String model;
  final Completer<void>? gate;
  final started = Completer<void>();
  int requests = 0, cancellations = 0;
  @override
  String? completedResponseModel;
  @override
  Stream<String> generate(String prompt) async* {
    requests++;
    started.complete();
    await gate?.future;
    yield 'Supplied answer';
    completedResponseModel = model;
  }

  @override
  Future<void> cancel() async {
    cancellations++;
  }
}

Future<ChatRecords> seed() async {
  final records = ChatRecords();
  await ModelSettingsStore(records)
      .save(const LocalModelConfig(model: 'global-model'));
  records.values[connectionKey] = selection(original);
  return records;
}

void main() {
  for (final afterSave in [false, true]) {
    for (final source in ['preset', 'absent selection', 'global config']) {
      test(
        'durable $source change behind stale cache ${afterSave ? 'keeps accepted prompt' : 'refuses prompt'} without inference',
        () async {
          final records = await recovery.seed(
            global: source != 'preset',
            updateCache: false,
          );
          if (source == 'absent selection') {
            records.values.remove(connectionKey);
            records.durable.remove(connectionKey);
          }
          final configs = <String>[];
          ChatController open(recovery.ConnectionRecords storage) =>
              ChatController(
                project,
                openStore: () async => ConversationStore(storage),
                createProvider: (config) {
                  configs.add(config.model);
                  return Reply(config.model);
                },
              );
          final chat = open(records);
          addTearDown(chat.dispose);
          await chat.load();
          final before = Map.of(records.durable);
          final key = source == 'global config'
              ? ModelSettingsStore.activeKey
              : connectionKey;
          final changed = source == 'global config'
              ? before[key]!.replaceFirst('global-model', 'new-global')
              : selection(replacement);
          if (afterSave) {
            chat.addListener(() {
              if (chat.messages.length == 3) records.durable[key] = changed;
            });
          } else {
            records.durable[key] = changed;
          }
          expect(await chat.send('New question'), afterSave);
          expect(configs, isEmpty);
          expect(chat.error, contains('reopen'));
          expect(
            '${chat.error} ${chat.requestDiagnostic}',
            isNot(contains('PRIVATE')),
          );
          expect(records.values[key], before[key]);
          expect(records.writes, afterSave ? 1 : 0);
          expect(chat.messages.map((m) => m.content), [
            'Retained question',
            'Retained answer',
            if (afterSave) 'New question',
          ]);
          expect(records.durable, {
            ...before,
            key: changed,
            if (afterSave) historyKey: records.values[historyKey],
          });
          final reopened = open(
            recovery.ConnectionRecords(
              records.durable,
              updateCacheOnLostAck: true,
            ),
          );
          addTearDown(reopened.dispose);
          await reopened.load();
          expect(await reopened.send('Fresh question'), true);
          expect(
            configs.single,
            source == 'global config' ? 'new-global' : 'replacement-model',
          );
          expect(
            reopened.messages.last.modelRequest!.responseModel,
            configs.single,
          );
        },
      );
    }
  }

  test(
    'explicit project snapshot ignores unrelated global and catalog changes',
    () async {
      final records = await recovery.seed(global: false, updateCache: false);
      final chat = ChatController(
        project,
        openStore: () async => ConversationStore(records),
        createProvider: (config) => Reply(config.model),
      );
      addTearDown(chat.dispose);
      await chat.load();
      records.durable.remove(ModelSettingsStore.activeKey);
      records.durable.remove(ModelSettingsStore.presetsKey);
      expect(await chat.send('Use project snapshot'), true);
      expect(chat.messages.last.modelRequest!.responseModel, 'prior-model');
      expect(records.writes, 2);
      expect(records.durable.containsKey(ModelSettingsStore.activeKey), false);
      expect(records.durable.containsKey(ModelSettingsStore.presetsKey), false);
    },
  );

  for (final dispose in [false, true]) {
    test(
      '${dispose ? 'disposal' : 'Stop'} during durable dispatch check keeps only the accepted prompt',
      () async {
        final records = await seed();
        var providers = 0;
        final chat = ChatController(
          project,
          openStore: () async => ConversationStore(records),
          createProvider: (config) {
            providers++;
            return Reply(config.model);
          },
        );
        await chat.load();
        records.pauseDispatch = true;
        records.committed = Completer<void>();
        records.acknowledgment = Completer<void>();
        final pending = chat.send('Accepted before dispatch');
        try {
          await records.committed!.future.timeout(const Duration(seconds: 2));
          if (dispose) {
            chat.dispose();
          } else {
            chat.cancelGeneration();
          }
          expect(await pending.timeout(const Duration(seconds: 2)), true);
          expect(chat.busy, false);
          expect(records.acknowledgment!.isCompleted, false);
          // The detached read may still report a conflict after Stop.
          if (!dispose) records.values[connectionKey] = selection(replacement);
          records.acknowledgment!.complete();
          await Future<void>.delayed(Duration.zero);
          expect(providers, 0);
          expect(chat.error, isNull);
          expect(records.updates.single.keys, [historyKey]);
          expect(chat.messages.single.content, 'Accepted before dispatch');
        } finally {
          if (!records.acknowledgment!.isCompleted) {
            records.acknowledgment!.complete();
          }
          await pending;
          chat.dispose();
        }
      },
    );
  }

  testWidgets('a stalled dispatch check times out without losing the prompt', (
    tester,
  ) async {
    final records = await seed();
    var providers = 0;
    final chat = ChatController(
      project,
      openStore: () async => ConversationStore(records),
      createProvider: (config) {
        providers++;
        return Reply(config.model);
      },
    );
    await chat.load();
    records.pauseDispatch = true;
    records.committed = Completer<void>();
    records.acknowledgment = Completer<void>();
    final pending = chat.send('Accepted before timeout');
    try {
      await tester.pump();
      expect(records.committed!.isCompleted, true);
      await tester.pump(ChatController.requestLimit);
      expect(chat.busy, false);
      expect(await pending, true);
      expect(chat.error, contains('reopen'));
      records.acknowledgment!.complete();
      await tester.pump();
      expect(providers, 0);
      expect(records.updates.single.keys, [historyKey]);
      expect(chat.messages.single.content, 'Accepted before timeout');
    } finally {
      if (!records.acknowledgment!.isCompleted) {
        records.acknowledgment!.complete();
      }
      await pending;
      chat.dispose();
    }
  });

  for (final notify in [false, true]) {
    test(
      'cached route changed by provider ${notify ? 'notification' : 'factory'} refuses generation',
      () async {
        final records = await seed();
        if (notify) records.values.remove(connectionKey);
        final provider = Reply(notify ? 'global-model' : 'original-model');
        var created = false;
        final chat = ChatController(
          project,
          openStore: () async => ConversationStore(records),
          createProvider: (_) {
            created = true;
            if (!notify) records.values[connectionKey] = selection(replacement);
            return provider;
          },
        );
        addTearDown(chat.dispose);
        await chat.load();
        if (notify) {
          chat.addListener(() {
            if (created) records.values.remove(ModelSettingsStore.activeKey);
          });
        }
        expect(await chat.send('Accepted before provider creation'), true);
        expect(created, true);
        expect(provider.requests, 0);
        expect(provider.cancellations, 1);
        expect(chat.error, contains('reopen'));
        expect(records.updates.single.keys, [historyKey]);
      },
    );
  }
  for (final mutation in ['replace', 'delete', 'corrupt']) {
    test(
      'selection $mutation during prompt acknowledgment refuses stale dispatch until explicit reload',
      () async {
        final records = await seed();
        final configs = <LocalModelConfig>[];
        final chat = ChatController(
          project,
          openStore: () async => ConversationStore(records),
          createProvider: (config) {
            configs.add(config);
            return Reply(config.model);
          },
        );
        await chat.load();
        final before = Map.of(records.values);
        records.pausePrompt = true;
        records.committed = Completer<void>();
        records.acknowledgment = Completer<void>();
        final pending = chat.send('Accepted original question');
        try {
          await records.committed!.future.timeout(const Duration(seconds: 2));
          if (mutation == 'replace') {
            records.values[connectionKey] = selection(replacement);
          } else if (mutation == 'delete') {
            records.values.remove(connectionKey);
          } else {
            records.values[connectionKey] = '{PRIVATE_INVALID_SELECTION';
          }
          final expected = Map.of(records.values);
          records.acknowledgment!.complete();
          expect(await pending, true); // Prompt was already durably accepted.
          expect(
            {
              'providers': configs.length,
              'assistantReplies': chat.messages
                  .where((m) => m.role == 'assistant')
                  .length,
            },
            {'providers': 0, 'assistantReplies': 0},
          );
          expect(chat.messages.single.content, 'Accepted original question');
          expect(chat.hasUnsavedResponse, false);
          expect(records.values, expected);
          expect(records.updates, hasLength(1));
          expect(records.updates.single.keys, [historyKey]);
          expect(chat.error, contains('reopen'));
          expect(
            '${chat.error} ${chat.requestDiagnostic}',
            isNot(contains('PRIVATE')),
          );
          expect(records.values['unrelated'], before['unrelated']);
          // A stale in-memory selection never silently reroutes the next send.
          expect(await chat.send('Still stale'), false);
          expect(configs, isEmpty);
          expect(records.values, expected);
          if (mutation == 'corrupt') {
            await chat.load();
            expect(chat.connectionError, isNotNull);
            records.values[connectionKey] = selection(replacement);
          }
          await chat.load();
          expect(await chat.send('Explicitly reopened question'), true);
          final requested = mutation == 'delete'
              ? 'global-model'
              : 'replacement-model';
          expect(configs.single.model, requested);
          expect(chat.messages.last.modelRequest!.model, requested);
          expect(chat.messages.last.modelRequest!.responseModel, requested);
        } finally {
          if (!records.acknowledgment!.isCompleted) {
            records.acknowledgment!.complete();
          }
          await pending;
          chat.dispose();
        }
      },
    );
  }
  for (final dispose in [false, true]) {
    test(
      'held prompt ACK ${dispose ? 'disposal' : 'Stop'} still refuses provider dispatch',
      () async {
        final records = await seed();
        var providers = 0;
        final chat = ChatController(
          project,
          openStore: () async => ConversationStore(records),
          createProvider: (config) {
            providers++;
            return Reply(config.model);
          },
        );
        await chat.load();
        records.pausePrompt = true;
        records.committed = Completer<void>();
        records.acknowledgment = Completer<void>();
        final pending = chat.send('Accepted before owner action');
        try {
          await records.committed!.future.timeout(const Duration(seconds: 2));
          final committed = Map.of(records.values);
          if (dispose) {
            chat.dispose();
          } else {
            chat.cancelGeneration();
          }
          records.acknowledgment!.complete();
          expect(await pending, !dispose);
          expect(providers, 0);
          expect(records.values, committed);
          expect(records.updates, hasLength(1));
          expect(
            ConversationStore(records).load(project.id).single.content,
            'Accepted before owner action',
          );
          expect(chat.messages, dispose ? isEmpty : hasLength(1));
        } finally {
          if (!records.acknowledgment!.isCompleted) {
            records.acknowledgment!.complete();
          }
          await pending;
          chat.dispose();
        }
      },
    );
  }
  test(
    'accepted-prompt notification selection change refuses provider creation',
    () async {
      final records = await seed();
      var providers = 0, changed = false;
      final chat = ChatController(
        project,
        openStore: () async => ConversationStore(records),
        createProvider: (config) {
          providers++;
          return Reply(config.model);
        },
      );
      await chat.load();
      chat.addListener(() {
        if (!changed && chat.messages.length == 1) {
          changed = true;
          records.values[connectionKey] = selection(replacement);
        }
      });
      try {
        expect(await chat.send('Accepted notification question'), true);
        expect(changed, true);
        expect(providers, 0);
        expect(chat.messages.single.content, 'Accepted notification question');
        expect(records.updates, hasLength(1));
        expect(records.values[connectionKey], selection(replacement));
      } finally {
        chat.dispose();
      }
    },
  );
  test('selection changed after dispatch retains frozen config and response identity', () async {
    final records = await seed();
    final provider = Reply('original-model', gate: Completer<void>());
    final configs = <LocalModelConfig>[];
    final chat = ChatController(
      project,
      openStore: () async => ConversationStore(records),
      createProvider: (config) {
        configs.add(config);
        return provider;
      },
    );
    await chat.load();
    final pending = chat.send('Already dispatched question');
    try {
      await provider.started.future.timeout(const Duration(seconds: 2));
      records.values[connectionKey] = selection(replacement);
      provider.gate!.complete();
      expect(await pending, true);
      expect(configs.single.model, 'original-model');
      expect(provider.requests, 1);
      expect(chat.messages.last.modelRequest!.model, 'original-model');
      expect(chat.messages.last.modelRequest!.responseModel, 'original-model');
      expect(records.values[connectionKey], selection(replacement));
      expect(provider.cancellations, 1);
    } finally {
      if (!provider.gate!.isCompleted) provider.gate!.complete();
      await pending;
      chat.dispose();
    }
  });
}

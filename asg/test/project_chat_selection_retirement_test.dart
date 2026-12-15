// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'dart:async';
import 'dart:convert';

import 'package:asg/controllers/chat_controller.dart';
import 'package:asg/models/local_model_config.dart';
import 'package:asg/models/model_connection_preset.dart';
import 'package:asg/models/project.dart';
import 'package:asg/services/conversation_store.dart';
import 'package:asg/services/model_settings_store.dart';
import 'package:asg/services/model_provider.dart';
import 'package:asg/services/record_storage.dart';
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
const prior = ModelConnectionPreset(
  name: 'Prior',
  config: LocalModelConfig(model: 'prior-model'),
);
const next = ModelConnectionPreset(
  name: 'Next',
  config: LocalModelConfig(model: 'next-model'),
);
const selectionKey = '${ConversationStore.selectionPrefix}project';
String selection(ModelConnectionPreset value) =>
    jsonEncode({'version': 1, 'preset': value.toJson()});

class SelectionRecords implements ConditionalRecordStorage {
  final values = <String, String>{};
  int attempts = 0, writes = 0;
  Completer<void>? entered, gate;
  bool fail = false, lostAck = false, failResponse = false;
  Map<String, String>? lastUpdates;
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
    attempts++;
    lastUpdates = Map.of(updates);
    entered?.complete();
    await gate?.future;
    if (fail ||
        (failResponse &&
            (updates['studio.chat.v1.project']?.contains(
                  'Completed retry answer',
                ) ??
                false)) ||
        expected.entries.any((e) => values[e.key] != e.value)) {
      throw StateError('PRIVATE_SELECTION_FAILURE');
    }
    authorize();
    writes++;
    values.addAll(updates);
    if (lostAck) throw StateError('PRIVATE_SELECTION_ACK');
  }
}

Future<SelectionRecords> seed() async {
  final records = SelectionRecords();
  await ModelSettingsStore(records)
      .save(const LocalModelConfig(model: 'global-model'));
  await ModelSettingsStore(records).savePresets([next]);
  records.values.addAll({
    selectionKey: selection(prior),
    'studio.chat.v1.project': jsonEncode([
      {'role': 'user', 'content': 'Prior question'},
      {'role': 'assistant', 'content': 'Prior answer'},
    ]),
    'studio.generation.v1.project': 'RETAINED_WORKING_BYTES',
    'unrelated': 'retained',
  });
  records.attempts = records.writes = 0;
  return records;
}

class RetryReply implements ModelResponseIdentityProvider {
  int factories = 0, requests = 0;
  @override
  String? completedResponseModel;
  @override
  Stream<String> generate(String prompt) async* {
    requests++;
    yield 'Completed retry answer';
    completedResponseModel = 'prior-model';
  }

  @override
  Future<void> cancel() async {
    completedResponseModel = null;
  }
}

Future<ChatController> completedUnsaved(
  SelectionRecords records,
  RetryReply provider,
) async {
  final chat = ChatController(
    project,
    openStore: () async => ConversationStore(records),
    createProvider: (_) {
      provider.factories++;
      return provider;
    },
  );
  await chat.load();
  records.failResponse = true;
  await chat.send('Accepted retry question');
  records.failResponse = false;
  expect(chat.unsavedResponse!.content, 'Completed retry answer');
  expect(chat.unsavedResponse!.modelRequest!.responseModel, 'prior-model');
  expect(provider.requests, 1);
  return chat;
}

void main() {
  test(
    'retry-saving busy listener retirement starts no new history CAS',
    () async {
      final records = await seed(), provider = RetryReply();
      final chat = await completedUnsaved(records, provider);
      final before = Map.of(records.values), response = chat.unsavedResponse;
      final attempts = records.attempts, writes = records.writes;
      final errors = <FlutterErrorDetails>[];
      final previous = FlutterError.onError;
      FlutterError.onError = errors.add;
      try {
        chat.addListener(() {
          if (chat.busy) chat.dispose();
        });
        await chat.retrySavingResponse();
        expect(
          {
            'frameworkErrors': errors.length,
            'newAttempts': records.attempts - attempts,
            'newWrites': records.writes - writes,
            'providers': provider.factories,
          },
          {
            'frameworkErrors': 0,
            'newAttempts': 0,
            'newWrites': 0,
            'providers': 1,
          },
        );
        expect(records.values, before);
        expect(chat.unsavedResponse, same(response));
        expect(chat.unsavedResponse!.modelRequest!.model, 'prior-model');
        expect(
          chat.unsavedResponse!.modelRequest!.responseModel,
          'prior-model',
        );
        expect(provider.requests, 1);
      } finally {
        FlutterError.onError = previous;
        chat.dispose();
      }
    },
  );
  for (final outcome in ['success', 'failure', 'lost acknowledgment']) {
    test(
      'admitted retry-saving $outcome after closure keeps historical result without replay',
      () async {
        final records = await seed(), provider = RetryReply();
        final chat = await completedUnsaved(records, provider);
        final before = Map.of(records.values), response = chat.unsavedResponse;
        final attempts = records.attempts, writes = records.writes;
        records.entered = Completer<void>();
        records.gate = Completer<void>();
        records.fail = outcome == 'failure';
        records.lostAck = outcome == 'lost acknowledgment';
        final pending = chat.retrySavingResponse();
        try {
          await records.entered!.future.timeout(const Duration(seconds: 2));
          chat.dispose();
          final error = chat.error;
          records.gate!.complete();
          await pending;
          expect(records.attempts, attempts + 1);
          expect(records.writes, writes + (outcome == 'failure' ? 0 : 1));
          final expected = outcome == 'failure'
              ? before
              : {...before, ...records.lastUpdates!};
          expect(records.values, expected);
          expect(records.lastUpdates!.keys, ['studio.chat.v1.project']);
          expect(chat.unsavedResponse, same(response));
          expect(chat.error, error);
          expect(provider.factories, 1);
          expect(provider.requests, 1);
          final saved = ConversationStore(records).load(project.id);
          expect(
            saved.last.content,
            outcome == 'failure'
                ? 'Accepted retry question'
                : 'Completed retry answer',
          );
          if (outcome != 'failure') {
            expect(saved.last.modelRequest!.model, 'prior-model');
            expect(saved.last.modelRequest!.responseModel, 'prior-model');
          }
          await chat.retrySavingResponse();
          expect(records.attempts, attempts + 1);
        } finally {
          if (!records.gate!.isCompleted) {
            records.gate!.complete();
          }
          await pending;
          chat.dispose();
        }
      },
    );
  }

  for (final finalNotification in [false, true]) {
    test(
      'selection ${finalNotification ? 'final' : 'busy'} notification disposal is safe and respects admission',
      () async {
        final records = await seed(), before = <String, String>{};
        var providers = 0, retired = false;
        final chat = ChatController(
          project,
          openStore: () async => ConversationStore(records),
          createProvider: (_) {
            providers++;
            throw StateError('No inference');
          },
        );
        await chat.load();
        before.addAll(records.values);
        final errors = <FlutterErrorDetails>[];
        final previous = FlutterError.onError;
        FlutterError.onError = errors.add;
        try {
          chat.addListener(() {
            if (!retired && (finalNotification ? !chat.busy : chat.busy)) {
              retired = true;
              chat.dispose();
            }
          });
          await chat.choosePreset(chat.presets.single);
          expect(
            {
              'frameworkErrors': errors.length,
              'attempts': records.attempts,
              'writes': records.writes,
            },
            {
              'frameworkErrors': 0,
              'attempts': finalNotification ? 1 : 0,
              'writes': finalNotification ? 1 : 0,
            },
          );
          expect(chat.isDisposed, true);
          expect(
            chat.connectionPreset!.config.model,
            finalNotification ? 'next-model' : 'prior-model',
          );
          expect(
            records.values,
            finalNotification
                ? {...before, selectionKey: selection(next)}
                : before,
          );
          expect(providers, 0);
          await chat.choosePreset(null);
          expect(records.attempts, finalNotification ? 1 : 0);
        } finally {
          FlutterError.onError = previous;
          if (!retired) chat.dispose();
        }
      },
    );
  }
  for (final outcome in ['success', 'failure', 'lost acknowledgment']) {
    test(
      'already admitted selection $outcome after disposal retains historical outcome without late activation',
      () async {
        final records = await seed();
        var providers = 0;
        ChatController open() => ChatController(
          project,
          openStore: () async => ConversationStore(records),
          createProvider: (_) {
            providers++;
            throw StateError('No inference');
          },
        );
        final chat = open();
        await chat.load();
        final before = Map.of(records.values);
        records.entered = Completer<void>();
        records.gate = Completer<void>();
        records.fail = outcome == 'failure';
        records.lostAck = outcome == 'lost acknowledgment';
        final pending = chat.choosePreset(chat.presets.single);
        try {
          await records.entered!.future.timeout(const Duration(seconds: 2));
          chat.dispose();
          final error = chat.error;
          records.gate!.complete();
          await pending;
          expect(chat.connectionPreset!.config.model, 'prior-model');
          expect(chat.error, error);
          expect(records.attempts, 1);
          expect(records.writes, outcome == 'failure' ? 0 : 1);
          final expected = outcome == 'failure'
              ? before
              : {...before, selectionKey: selection(next)};
          expect(records.values, expected);
          expect(providers, 0);
          records.entered = null;
          final reopened = open();
          try {
            await reopened.load();
            expect(
              reopened.connectionPreset!.config.model,
              outcome == 'failure' ? 'prior-model' : 'next-model',
            );
            expect(reopened.messages.map((m) => m.content), [
              'Prior question',
              'Prior answer',
            ]);
            expect(records.values, expected);
            expect(records.attempts, 1);
            expect(providers, 0);
          } finally {
            reopened.dispose();
          }
        } finally {
          if (!records.gate!.isCompleted) records.gate!.complete();
          await pending;
          chat.dispose();
        }
      },
    );
  }
}

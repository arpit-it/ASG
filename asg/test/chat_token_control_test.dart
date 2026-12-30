// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'dart:convert';

import 'package:asg/controllers/ask_controller.dart';
import 'package:asg/controllers/chat_controller.dart';
import 'package:asg/models/local_model_config.dart';
import 'package:asg/models/chat_message.dart';
import 'package:asg/services/ask_store.dart';
import 'package:asg/services/conversation_store.dart';
import 'package:asg/services/record_storage.dart';
import 'package:asg/services/local_model.dart';
import 'package:asg/services/model_settings_store.dart';
import 'package:asg/views/model_settings.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'chat_diagnostics_test.dart' show project;

void main() {
  late SharedPreferences prefs;
  late ModelSettingsStore settings;
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    prefs = await SharedPreferences.getInstance();
    settings = ModelSettingsStore.fromPreferences(prefs);
  });

  test('legacy default and every supported chat ceiling round-trip', () async {
    await prefs.setString(
      'studio.localModel.v1',
      jsonEncode({'baseUrl': 'http://127.0.0.1:8765/v1', 'model': 'legacy'}),
    );
    expect(settings.load().chatOutputTokens, 1536);
    for (final value in LocalModelConfig.chatTokenOptions) {
      await settings.save(LocalModelConfig(chatOutputTokens: value));
      expect(
        ModelSettingsStore.fromPreferences(prefs).load().chatOutputTokens,
        value,
      );
    }
    final saved = prefs.getString('studio.localModel.v1');
    for (final value in [0, -1, 511, 4096]) {
      await expectLater(
        settings.save(LocalModelConfig(chatOutputTokens: value)),
        throwsFormatException,
      );
      expect(prefs.getString('studio.localModel.v1'), saved);
    }
  });

  test(
    'invalid durable limits are refused without replacing records',
    () async {
      for (final value in [null, '512', 512.0, true, 0, 4096]) {
        final raw = jsonEncode({
          'baseUrl': 'http://127.0.0.1:8765/v1',
          'model': 'local',
          'chatOutputTokens': value,
        });
        await prefs.setString('studio.localModel.v1', raw);
        expect(settings.load, throwsFormatException);
        expect(prefs.getString('studio.localModel.v1'), raw);
      }
    },
  );

  test('managed project chat ignores old fixed settings and persists automatic provenance', () async {
    await settings.save(const LocalModelConfig(chatOutputTokens: 512));
    final controller = ChatController(
      project,
      openStore: () async => ConversationStore.fromPreferences(prefs),
      createProvider: (config) => LocalModelProvider.chat(
        config,
        client: MockClient((request) async {
          expect(jsonDecode(request.body), isNot(contains('max_tokens')));
          return http.Response(
            'data: {"choices":[{"delta":{"content":"Done"}}]}\n\ndata: [DONE]\n\n',
            200,
            headers: {
              'content-type': 'text/event-stream',
              'x-asg-chat-context': 'checkpoint',
            },
          );
        }),
      ),
    );
    addTearDown(controller.dispose);
    await controller.load();
    expect(controller.requestLimits, contains('remaining model context'));
    expect(await controller.send('Long input ' * 1000), isTrue);
    expect(controller.error, isNull);
    await controller.load();
    expect(controller.messages.last.modelRequest!.checkpointChat, isTrue);
  });

  for (final managed in [true, false]) {
    test(
      'reopened Ask and project follow-ups after a long reply, managed=$managed',
      () async {
        final answer = List.generate(720, (i) => '${i + 1}: READY').join('\n');
        const question = 'List the status of all 720 lines.';
        const followUp = 'Explain line 310.';
        final prompts = <String>[];
        LocalModelProvider create(LocalModelConfig config) =>
            LocalModelProvider.chat(
              config,
              client: MockClient((request) async {
                final body = jsonDecode(request.body) as Map<String, Object?>;
                final messages = (body['messages'] as List<Object?>)
                    .cast<Map<String, Object?>>();
                prompts.add(messages.single['content'] as String);
                final reply = prompts.length <= 2 ? answer : 'Reviewed';
                final event = jsonEncode({
                  'model': config.model,
                  'choices': [
                    {
                      'delta': {'content': reply},
                      'finish_reason': 'stop',
                    },
                  ],
                });
                return http.Response(
                  'data: $event\n\ndata: [DONE]\n\n',
                  200,
                  headers: {
                    'content-type': 'text/event-stream',
                    if (config.checkpointChat)
                      'x-asg-chat-context': 'checkpoint',
                  },
                );
              }),
            );

        await settings.save(const LocalModelConfig());
        for (final reopen in [false, true]) {
          if (reopen && !managed) {
            await settings.save(const LocalModelConfig(model: 'legacy'));
          }
          final ask = AskController(
            AskStore(PreferenceRecords(prefs)),
            createProvider: create,
          )..load();
          final chat = ChatController(
            project,
            openStore: () async => ConversationStore.fromPreferences(prefs),
            createProvider: create,
          );
          try {
            await chat.load();
            if (reopen) {
              expect(prompts, hasLength(2));
              for (final history in [ask.messages, chat.messages]) {
                expect(history.last.content == answer, isTrue);
                expect(history.last.modelRequest?.checkpointChat, isTrue);
              }
            }
            final text = reopen ? followUp : question;
            expect(await ask.send(text), isTrue);
            expect(ask.error, isNull);
            expect(await chat.send(text), isTrue);
            expect(chat.error, isNull);
          } finally {
            ask.dispose();
            chat.dispose();
          }
        }
        expect(prompts, hasLength(4));
        for (final prompt in prompts.skip(2)) {
          expect(prompt.contains('user: $followUp'), isTrue);
          if (managed) {
            expect(
              prompt.contains(
                'user: $question\nassistant: $answer\nuser: $followUp',
              ),
              isTrue,
            );
          } else {
            expect(prompt.contains('Older messages omitted'), isTrue);
            expect(prompt.contains('READY'), isFalse);
            expect(prompt.contains(question), isFalse);
          }
        }
      },
    );
  }

  for (final truncated in [false, true]) {
    test(
      'managed chat suggests a smaller request after truncated=$truncated',
      () async {
        LocalModelProvider create(
          LocalModelConfig config,
        ) => LocalModelProvider.chat(
          config,
          client: MockClient(
            (_) async => http.Response(
              truncated
                  ? 'data: {"choices":[{"delta":{"content":"Partial"}}]}\n\n'
                        'data: {"choices":[{"finish_reason":"length"}]}\n\n'
                  : 'event: error\ndata: {"code":"request_token_limit"}\n\n',
              200,
              headers: {
                'content-type': 'text/event-stream',
                'x-asg-chat-context': 'checkpoint',
              },
            ),
          ),
        );
        final ask = AskController(
          AskStore(PreferenceRecords(prefs)),
          createProvider: create,
        )..load();
        final chat = ChatController(
          project,
          openStore: () async => ConversationStore.fromPreferences(prefs),
          createProvider: create,
        );
        addTearDown(ask.dispose);
        addTearDown(chat.dispose);
        await chat.load();
        expect(await ask.send('Explain this'), isTrue);
        expect(await chat.send('Explain this'), isTrue);
        for (final message in [ask.error, chat.error]) {
          expect(message, contains('smaller'));
          expect(
            message,
            contains(truncated ? 'output limit' : 'model context'),
          );
          expect(message, isNot(contains('chat output limit')));
        }
        expect(ask.canRetryAnswer, isTrue);
        expect(chat.canSend, isTrue);
        ask.load();
        await chat.load();
        expect(ask.messages.single.content, 'Explain this');
        expect(chat.messages.single.content, 'Explain this');
      },
    );
  }

  test('other chat connections reload saved ceiling for each actual transport request', () async {
    await settings.save(
      const LocalModelConfig(model: 'legacy', chatOutputTokens: 512),
    );
    final sent = <int>[];
    final controller = ChatController(
      project,
      openStore: () async => ConversationStore.fromPreferences(prefs),
      createProvider: (config) => LocalModelProvider(
        config,
        maxTokens: config.chatOutputTokens,
        client: MockClient((request) async {
          sent.add((jsonDecode(request.body) as Map)['max_tokens'] as int);
          return http.Response(
            jsonEncode({
              'choices': [
                {
                  'message': {'content': 'Completed'},
                },
              ],
            }),
            200,
          );
        }),
      ),
    );
    await controller.load();
    expect(controller.requestLimits, contains('512 output tokens'));
    await controller.send('First');
    await settings.save(
      const LocalModelConfig(model: 'legacy', chatOutputTokens: 1024),
    );
    await controller.send('Second');
    expect(sent, [512, 1024]);
    expect(controller.requestLimits, contains('1024 output tokens'));
    expect(controller.messages, hasLength(4));
    controller.dispose();
  });

  testWidgets('selected chat limit saves and reopens in settings', (
    tester,
  ) async {
    const exact = ' 模型 🚀 ';
    await settings.save(const LocalModelConfig(model: exact));
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: ModelSettings(store: settings)),
      ),
    );
    final dropdown = find.byType(DropdownButtonFormField<int>);
    await tester.ensureVisible(dropdown);
    await tester.tap(dropdown);
    await tester.pumpAndSettle();
    await tester.tap(find.text('512').last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(settings.load().chatOutputTokens, 512);
    expect(settings.load().model, exact);
    await tester.pumpWidget(const SizedBox());
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: ModelSettings(store: settings)),
      ),
    );
    expect(find.text('512'), findsOneWidget);
    expect(find.text(exact), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
  testWidgets('settings save rejects controls at the edge of a model ID', (
    tester,
  ) async {
    await settings.save(const LocalModelConfig(model: 'working'));
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: ModelSettings(store: settings)),
      ),
    );
    final model = find.widgetWithText(TextField, 'Exact server model ID');
    final input = tester.widget<TextField>(model).controller!;
    input.text = '\tPRIVATE';
    await tester.pump();
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(settings.load().model, 'working');
    expect(find.textContaining('Invalid connection settings'), findsOneWidget);

    input.text = ' 模型 🚀 ';
    await tester.pump();
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(settings.load().model, ' 模型 🚀 ');
  });

  testWidgets('corrupt saved token limit is visible and cannot be overwritten', (
    tester,
  ) async {
    const raw =
        '{"baseUrl":"http://127.0.0.1:8765/v1","model":"local","chatOutputTokens":0}';
    await prefs.setString('studio.localModel.v1', raw);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: ModelSettings(store: settings)),
      ),
    );
    expect(find.textContaining('could not be loaded'), findsOneWidget);
    expect(
      tester
          .widget<FilledButton>(find.widgetWithText(FilledButton, 'Save'))
          .onPressed,
      isNull,
    );
    expect(prefs.getString('studio.localModel.v1'), raw);
    expect(tester.takeException(), isNull);
  });
  test(
    'corrupt model settings retain history and safely refuse new model work',
    () async {
      final store = ConversationStore.fromPreferences(prefs);
      await store.save(project.id, [
        const ChatMessage(role: 'assistant', content: 'saved history'),
      ]);
      for (final raw in [
        '{"baseUrl":"http://127.0.0.1:8765/v1","model":"local","chatOutputTokens":0}',
        'private-sentinel-invalid-json',
      ]) {
        await prefs.setString('studio.localModel.v1', raw);
        var requests = 0;
        final controller = ChatController(
          project,
          openStore: () async => store,
          createProvider: (_) {
            requests++;
            throw StateError('must not start');
          },
        );
        await controller.load();
        expect(controller.ready, isTrue);
        expect(controller.messages.single.content, 'saved history');
        expect(
          controller.requestLimits,
          contains('settings could not be loaded'),
        );
        expect(await controller.send('new prompt'), isFalse);
        expect(requests, 0);
        expect(controller.error, contains('settings could not be loaded'));
        expect(controller.error, isNot(contains('private-sentinel')));
        expect(store.load(project.id).single.content, 'saved history');
        expect(prefs.getString('studio.localModel.v1'), raw);
        controller.dispose();
      }
    },
  );
}

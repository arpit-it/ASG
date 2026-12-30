// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'dart:async';
import 'dart:convert';

import 'package:asg/controllers/ask_controller.dart';
import 'package:asg/models/ask_conversation.dart';
import 'package:asg/models/chat_message.dart';
import 'package:asg/models/local_model_config.dart';
import 'package:asg/services/model_settings_store.dart';
import 'package:asg/services/ask_store.dart';
import 'package:asg/services/local_model.dart';
import 'package:asg/services/model_provider.dart';
import 'package:asg/services/record_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'local_model_test.dart' show HeaderOnlyClient, drainResponse;

class AskRecords implements RecordStorage {
  final values = <String, String>{};
  int writes = 0;
  int? failWrite;
  Completer<void>? gate;
  @override
  String? getString(String key) => values[key];
  @override
  Future<bool> setString(String key, String value) async {
    writes++;
    await gate?.future;
    if (writes == failWrite) return false;
    values[key] = value;
    return true;
  }
}

class PendingAskRecords extends AskRecords implements AskHistoryStorage {
  int reads = 0;
  var read = Completer<void>();

  @override
  Future<void> refreshAskHistory() {
    reads++;
    return read.future;
  }
}

class AskProvider implements ModelResponseIdentityProvider {
  @override
  String? completedResponseModel;
  final stream = StreamController<String>();
  final prompts = <String>[];
  bool cancelled = false;
  bool failCancel = false;
  @override
  Stream<String> generate(String prompt) {
    prompts.add(prompt);
    return stream.stream;
  }

  @override
  Future<void> cancel() async {
    cancelled = true;
    if (failCancel) throw StateError('private cancel error');
  }
}

Future<void> tick() => Future<void>.delayed(Duration.zero);
void main() {
  for (final dispose in [true, false]) {
    test(
      'Ask load blocks replay until refresh settles, dispose=$dispose',
      () async {
        final pending = PendingAskRecords();
        final ask = AskController(AskStore(pending));
        addTearDown(() {
          if (!ask.isDisposed) ask.dispose();
        });
        pending.values[AskStore.key] = AskStore.encode([
          AskConversation(
            id: 'ask-1',
            messages: const [
              ChatMessage(role: 'user', content: 'Previous question'),
            ],
          ),
        ]);
        pending.read.complete();
        await ask.load();
        expect(ask.canRetryAnswer, isTrue);
        pending.read = Completer<void>();
        final loading = ask.load();
        expect(ask.loadingHistory, isTrue);
        expect(ask.canChangeConversation, isFalse);
        expect(ask.canRetryAnswer, isFalse);
        expect(await ask.send('Blocked'), isFalse);
        expect(await ask.retryAnswer(), isFalse);
        await ask.load();
        expect(pending.reads, 2);
        if (dispose) ask.dispose();
        pending.read.completeError(StateError('PRIVATE_STORAGE_FAILURE'));
        await loading;
        expect(ask.ready, isFalse);
        expect(ask.canSend, isFalse);
        expect(ask.error, dispose ? isNull : contains('could not be loaded'));
        expect(ask.error, isNot(contains('PRIVATE_STORAGE_FAILURE')));
        if (!dispose) {
          pending.values.remove(AskStore.key);
          pending.read = Completer<void>()..complete();
          await ask.load();
          expect(ask.error, isNull);
          expect(ask.canSend, isTrue);
          expect(ask.messages, isEmpty);
          expect(ask.selectedId, isNull);
        }
        expect(pending.writes, 0);
      },
    );
  }

  late AskRecords records;
  late AskProvider provider;
  late AskController controller;
  setUp(() {
    records = AskRecords();
    provider = AskProvider();
    controller = AskController(
      AskStore(records),
      createProvider: (_) => provider,
    )..load();
  });
  tearDown(() {
    if (!controller.isDisposed) controller.dispose();
  });
  test('Stop during retry admission prevents provider dispatch', () async {
    records.values[AskStore.key] = AskStore.encode([
      AskConversation(
        id: 'ask-1',
        messages: [ChatMessage(role: 'user', content: 'Saved question')],
      ),
    ]);
    final before = Map<String, String>.from(records.values);
    var factories = 0;
    final ask = AskController(
      AskStore(records),
      createProvider: (_) {
        factories++;
        return provider;
      },
    )..load();
    ask.select('ask-1');
    var stopped = false;
    ask.addListener(() {
      if (ask.busy && !ask.saving && !stopped) {
        stopped = true;
        ask.stop();
        unawaited(provider.stream.close());
      }
    });
    try {
      expect(
        await ask.retryAnswer().timeout(const Duration(seconds: 1)),
        isTrue,
      );
      expect(stopped, isTrue);
      expect(factories, 0);
      expect(provider.prompts, isEmpty);
      expect(records.values, before);
      expect(ask.busy, isFalse);
      expect(ask.error, contains('Ask stopped'));
    } finally {
      ask.dispose();
    }
  });
  for (final disposing in [false, true]) {
    test(
      'withdrawal during provider creation dispatches nothing dispose=$disposing',
      () async {
        provider.failCancel = true;
        records.values[AskStore.key] = AskStore.encode([
          AskConversation(
            id: 'ask-1',
            messages: [ChatMessage(role: 'user', content: 'Saved question')],
          ),
        ]);
        final before = Map<String, String>.from(records.values);
        late AskController ask;
        var withdraw = true;
        ask = AskController(
          AskStore(records),
          createProvider: (_) {
            if (withdraw) {
              if (disposing) {
                ask.dispose();
              } else {
                ask.stop();
              }
            }
            return provider;
          },
        )..load();
        ask.select('ask-1');
        try {
          expect(await ask.retryAnswer(), isTrue);
          await tick();
          expect(provider.prompts, isEmpty);
          expect(provider.cancelled, isTrue);
          expect(records.values, before);
          expect(ask.busy, isFalse);
          expect('${ask.error}', isNot(contains('private cancel error')));
          if (!disposing) {
            withdraw = false;
            provider.cancelled = false;
            final retry = ask.retryAnswer();
            provider.stream.add('Fresh answer');
            await provider.stream.close();
            expect(await retry, isTrue);
            expect(provider.prompts, hasLength(1));
            expect(ask.messages.last.content, 'Fresh answer');
          }
        } finally {
          if (!ask.isDisposed) ask.dispose();
        }
      },
    );
  }
  test('Ask snapshots each requested model before initial save and restores metadata', () async {
    final settings = ModelSettingsStore(records);
    await settings.save(
      const LocalModelConfig(model: 'first', chatOutputTokens: 512),
    );
    provider.completedResponseModel = 'first';
    records.gate = Completer<void>();
    final first = controller.send('first question');
    records.values['studio.localModel.v1'] = jsonEncode({
      'baseUrl': 'http://127.0.0.1:8765/v1',
      'model': 'second',
      'chatOutputTokens': 1024,
    });
    records.gate!.complete();
    await tick();
    provider.stream.add('first answer');
    await provider.stream.close();
    await first;
    final reopened = AskController(
      AskStore(records),
      createProvider: (config) {
        expect(config.model, 'second');
        expect(config.chatOutputTokens, 1024);
        return AskProvider()
          ..stream.add('second answer')
          ..stream.close();
      },
    )..load();
    await reopened.send('second question');
    final saved = AskStore(records)
        .load()
        .single
        .messages
        .where((m) => m.role == 'assistant')
        .toList();
    expect(saved.map((m) => m.modelRequest!.model), ['first', 'second']);
    expect(saved.map((m) => m.modelRequest!.responseModel), ['first', null]);
    expect(saved.map((m) => m.modelRequest!.outputTokens), [512, 1024]);
    expect(provider.prompts.single, isNot(contains('modelRequest')));
    reopened.dispose();
  });
  test(
    'Ask preserves the question when a model mismatch requires retry',
    () async {
      await ModelSettingsStore(records)
          .save(const LocalModelConfig(model: 'chosen'));
      provider.completedResponseModel = 'other';
      final sent = controller.send('question');
      await tick();
      provider.stream.add('wrong answer');
      await provider.stream.close();
      await sent;
      expect(controller.error, contains('different model'));
      expect(controller.unsavedReply, isNull);
      expect(AskStore(records).load().single.messages.map((m) => m.content), [
        'question',
      ]);
      expect(provider.cancelled, isTrue);

      provider = AskProvider()..completedResponseModel = 'chosen';
      final retried = controller.retryAnswer();
      await tick();
      provider.stream.add('right answer');
      await provider.stream.close();
      await retried;
      final saved = AskStore(records).load().single.messages;
      expect(saved.map((m) => m.content), ['question', 'right answer']);
      expect(saved.last.modelRequest!.responseModel, 'chosen');
    },
  );
  test('corrupt Ask provenance refuses overwrite and preserves original data', () async {
    const raw =
        '{"version":1,"conversations":[{"id":"ask-1","messages":[{"role":"user","content":"q"},{"role":"assistant","content":"a","modelRequest":null}]}]}';
    records.values[AskStore.key] = raw;
    controller.load();
    expect(controller.ready, isFalse);
    expect(await controller.send('overwrite'), isFalse);
    expect(records.values[AskStore.key], raw);
    expect(provider.prompts, isEmpty);
  });
  test('zero-project stream saves before inference, follow-up and separate history', () async {
    records.values['studio.chat.v1.project'] = 'private project discussion';
    final first = controller.send('Explain futures');
    await tick();
    expect(records.writes, 1);
    expect(controller.messages.single.content, 'Explain futures');
    provider.stream.add('A future ');
    await tick();
    expect(controller.draft, 'A future ');
    provider.stream.add('completes once.');
    await provider.stream.close();
    expect(await first, isTrue);
    expect(controller.messages.last.content, 'A future completes once.');
    final p2 = AskProvider();
    final reopened = AskController(AskStore(records), createProvider: (_) => p2)
      ..load();
    expect(reopened.messages.length, 2);
    final follow = reopened.send('And errors?');
    await tick();
    expect(p2.prompts.single, contains('A future completes once.'));
    expect(p2.prompts.single, isNot(contains('private project discussion')));
    p2.stream.add('Use try/catch.');
    await p2.stream.close();
    await follow;
    reopened.select(null);
    expect(reopened.messages, isEmpty);
    reopened.select(reopened.history.single.id);
    expect(reopened.messages.length, 4);
    expect(
      records.values['studio.chat.v1.project'],
      'private project discussion',
    );
    reopened.dispose();
  });
  test(
    'invalid input refuses but a long saved conversation can continue',
    () async {
      expect(await controller.send('  '), isFalse);
      expect(records.writes, 0);
      final saved = AskConversation(
        id: 'ask-1',
        messages: [
          for (var i = 0; i < 100; i++) ...[
            const ChatMessage(role: 'user', content: 'Initial'),
            ChatMessage(role: 'assistant', content: 'a' * 240),
          ],
        ],
      );
      records.values[AskStore.key] = AskStore.encode([saved]);
      controller.load();
      provider.stream.add('**Done**');
      unawaited(provider.stream.close());
      expect(await controller.send('follow up'), isTrue);
      final prompt = provider.prompts.single;
      expect(prompt, contains('You are Code'));
      expect(prompt, contains('Automated Software Generator'));
      expect(prompt, contains('Older messages omitted'));
      expect(prompt, contains('user: follow up'));
      expect(prompt.length, lessThan(4096));
      controller.load();
      expect(controller.messages, hasLength(202));
      expect(controller.messages.last.content, '**Done**');
    },
  );
  test(
    'initial save failure retains unsent input and starts no inference',
    () async {
      records.failWrite = 1;
      expect(await controller.send('question'), isFalse);
      expect(controller.messages, isEmpty);
      expect(provider.prompts, isEmpty);
      expect(controller.error, contains('could not be saved or prepared'));
    },
  );
  test('final save failure retries without inference and blocks switching/new send', () async {
    records.failWrite = 2;
    final send = controller.send('question');
    await tick();
    provider.stream.add('completed answer');
    await provider.stream.close();
    await send;
    expect(controller.unsavedAnswer, 'completed answer');
    final captured = controller.unsavedReply!.modelRequest!;
    expect(captured.model, isNotEmpty);
    records.values['studio.localModel.v1'] = '{broken';
    expect(controller.messages.length, 1);
    controller.select(null);
    expect(controller.selectedId, 'ask-1');
    expect(await controller.send('duplicate'), isFalse);
    records.failWrite = null;
    await controller.retrySaving();
    expect(controller.unsavedAnswer, isNull);
    expect(controller.messages.length, 2);
    expect(provider.prompts.length, 1);
    expect(controller.messages.last.modelRequest!.toJson(), captured.toJson());
    expect(
      AskStore(records).load().single.messages.last.content,
      'completed answer',
    );
  });
  test(
    'offline errors sanitize details; retry uses saved question once',
    () async {
      final send = controller.send('question');
      await tick();
      provider.stream.addError(StateError('sensitive prompt http://private'));
      await send;
      expect(controller.error, isNot(contains('sensitive')));
      expect(controller.messages.length, 1);
      expect(controller.canRetryAnswer, isTrue);
      // A second independent screen/provider demonstrates reopen retry.
      final p2 = AskProvider();
      final reopened = AskController(
        AskStore(records),
        createProvider: (_) => p2,
      )..load();
      final retry = reopened.retryAnswer();
      await tick();
      p2.stream.add('Recovered');
      await p2.stream.close();
      await retry;
      expect(reopened.messages.length, 2);
      expect(reopened.messages.where((m) => m.role == 'user').length, 1);
      reopened.dispose();
    },
  );
  testWidgets(
    'Ask can retry a stalled checkpoint reply before the old stream closes',
    (tester) async {
      final body = StreamController<List<int>>();
      const headers = {
        'content-type': 'text/event-stream',
        'x-asg-chat-context': 'checkpoint',
      };
      final client = HeaderOnlyClient(
        http.StreamedResponse(body.stream, 200, headers: headers),
      );
      var attempts = 0;
      String chunk(String text) =>
          'data: {"model":"${LocalModelConfig.defaultModel}","choices":[{"delta":{"content":"$text"}}]}\n\n';
      final ask = AskController(
        AskStore(records),
        createProvider: (config) => LocalModelProvider(
          config,
          checkpointChat: true,
          totalTimeout: const Duration(seconds: 2),
          client: ++attempts == 1
              ? client
              : MockClient(
                  (_) async => http.Response(
                    '${chunk("complete")}data: [DONE]\n\n',
                    200,
                    headers: headers,
                  ),
                ),
        ),
      )..load();
      try {
        final sending = ask.send('Keep my question');
        await tester.pump();
        await drainResponse(tester, () => body.hasListener);
        expect(body.hasListener, isTrue);
        body.add(utf8.encode(chunk('partial')));
        await tester.pump();
        await drainResponse(tester, () => ask.draft.isNotEmpty);
        expect(ask.draft, 'partial');
        for (var i = 0; i < 4; i++) {
          await tester.pump(const Duration(milliseconds: 500));
          body.add(utf8.encode('event: ping\ndata: {}\n\n'));
          await tester.pump();
        }
        await drainResponse(tester, () => !ask.busy);
        expect(ask.canRetryAnswer, isTrue);
        expect(await sending, isTrue);
        expect(ask.draft, isEmpty);
        expect(ask.error, contains('timed out'));
        expect(
          AskStore(records).load().single.messages.single.content,
          'Keep my question',
        );
        expect(client.closes, 1);
        final retry = ask.retryAnswer();
        await tester.pump();
        await drainResponse(tester, () => !ask.busy);
        expect(ask.busy, isFalse);
        expect(await retry, isTrue);
        expect(ask.error, isNull);
        body.add(utf8.encode(chunk('late')));
        await tester.pump();
        expect(attempts, 2);
        expect(AskStore(records).load().single.messages.map((m) => m.content), [
          'Keep my question',
          'complete',
        ]);
      } finally {
        ask.dispose();
        unawaited(body.close());
        await tester.pump();
      }
    },
  );
  test('Stop immediately ends stalled stream, discards partial and permits new context', () async {
    provider.failCancel = true;
    final send = controller.send('question');
    await tick();
    provider.stream.add('partial');
    await tick();
    controller.stop();
    await send;
    expect(provider.cancelled, isTrue);
    expect(controller.busy, isFalse);
    expect(controller.draft, isEmpty);
    expect(controller.messages.length, 1);
    provider.stream.add('late');
    await tick();
    expect(controller.unsavedAnswer, isNull);
    controller.select(null);
    expect(controller.messages, isEmpty);
    await provider.stream.close();
  });
  for (final status in [429, 503]) {
    test(
      'Ask keeps one saved question for manual retry after HTTP $status',
      () async {
        final store = AskStore(records);
        final requests = <String>[];
        final ask = AskController(
          store,
          createProvider: (config) => LocalModelProvider(
            config,
            client: MockClient((request) async {
              requests.add(request.body);
              if (requests.length == 1) {
                return http.Response('HTTP 429 busy private-body', status);
              }
              return http.Response(
                '{"choices":[{"message":{"content":"Recovered"},"finish_reason":"stop"}]}',
                200,
              );
            }),
          ),
        )..load();
        addTearDown(ask.dispose);

        expect(await ask.send('private-question'), isTrue);
        expect(requests, hasLength(1));
        expect(ask.busy, isFalse);
        expect(ask.canRetryAnswer, isTrue);
        expect(ask.draft, isEmpty);
        expect(ask.unsavedAnswer, isNull);
        expect(store.load().single.messages.single.content, 'private-question');
        expect(ask.error, isNot(contains('private-')));
        expect(ask.error, contains('Retry answer'));
        if (status == 429) {
          expect(ask.error, contains('busy'));
          expect(ask.error, contains('question is saved'));
          expect(ask.error, isNot(contains('model settings')));
        } else {
          expect(ask.error, isNot(contains('busy')));
          expect(ask.error, contains('model settings'));
        }

        records.failWrite = 2;
        expect(await ask.retryAnswer(), isTrue);
        expect(requests, hasLength(2));
        expect(requests.last, requests.first);
        expect(ask.error, contains('could not be saved'));
        expect(ask.unsavedAnswer, 'Recovered');
        expect(ask.canRetryAnswer, isFalse);
        await ask.retrySaving();
        expect(ask.error, isNull);
        expect(requests, hasLength(2));
        expect(store.load().single.messages.map((m) => m.content), [
          'private-question',
          'Recovered',
        ]);
      },
    );
  }

  test(
    'Ask explains a truncated stream and retries the saved question',
    () async {
      final prompts = <Object?>[];
      final ask = AskController(
        AskStore(records),
        createProvider: (config) => LocalModelProvider(
          config,
          client: MockClient((request) async {
            prompts.add((jsonDecode(request.body) as Map)['messages']);
            final first = prompts.length == 1;
            String event(Map<String, Object?> payload) =>
                'data: ${jsonEncode(payload)}\n\n';
            final contentEvent = event({
              'model': config.model,
              'choices': [
                {
                  'delta': {'content': first ? 'Partial' : 'Complete'},
                },
              ],
            });
            final finishEvent = event({
              'model': config.model,
              'choices': [
                {'finish_reason': first ? 'length' : 'stop'},
              ],
            });
            return http.Response(
              '$contentEvent${finishEvent}data: [DONE]\n\n',
              200,
              headers: {'content-type': 'text/event-stream'},
            );
          }),
        ),
      )..load();
      addTearDown(ask.dispose);

      expect(await ask.send('Explain the trade-off'), isTrue);
      expect(ask.error, contains('model output limit'));
      expect(ask.error, contains('shorter question in a new conversation'));
      expect(ask.draft, isEmpty);
      expect(ask.canRetryAnswer, isTrue);
      expect(ask.messages.map((message) => message.content), [
        'Explain the trade-off',
      ]);

      expect(await ask.retryAnswer(), isTrue);
      expect(ask.error, isNull);
      expect(prompts, hasLength(2));
      expect(prompts.last, prompts.first);
      final reopened = AskController(AskStore(records))..load();
      addTearDown(reopened.dispose);
      expect(reopened.messages.map((message) => message.content), [
        'Explain the trade-off',
        'Complete',
      ]);
    },
  );

  test('Ask preserves a question after a structured token refusal', () async {
    for (final streaming in [false, true]) {
      final storage = AskRecords();
      final ask = AskController(
        AskStore(storage),
        createProvider: (config) => LocalModelProvider(
          config,
          client: MockClient((_) async {
            final refusal = jsonEncode({
              'code': 'request_token_limit',
              if (streaming) 'reason': 'input_ceiling',
              'error': 'private server details',
            });
            return streaming
                ? http.Response(
                    'event: error\ndata: $refusal\n\n',
                    200,
                    headers: {'content-type': 'text/event-stream'},
                  )
                : http.Response(refusal, 400);
          }),
        ),
      )..load();
      addTearDown(ask.dispose);
      expect(await ask.send('My question'), isTrue);
      expect(ask.error, contains('model token limit'));
      expect(
        ask.error,
        streaming ? isNot(contains('lower')) : contains('lower'),
      );
      expect(ask.error, isNot(contains('private server details')));
      expect(ask.canRetryAnswer, isTrue);
      expect(
        AskStore(storage).load().single.messages.single.content,
        'My question',
      );
    }
  });

  test(
    'absolute deadline ends stalled stream and preserves saved question',
    () async {
      final timed = AskController(
        AskStore(records),
        createProvider: (_) => provider,
        requestLimit: const Duration(milliseconds: 10),
      )..load();
      await timed.send('timeout question');
      expect(timed.error, contains('timed out'));
      expect(provider.cancelled, isTrue);
      expect(timed.messages.length, 1);
      timed.dispose();
    },
  );
  test(
    'dispose pending save never starts provider or emits notifications',
    () async {
      records.gate = Completer<void>();
      final send = controller.send('question');
      controller.dispose();
      records.gate!.complete();
      await send;
      expect(provider.prompts, isEmpty);
      expect(
        AskStore(records).load().single.messages.single.content,
        'question',
      );
    },
  );
  test(
    'dispose during stream discards late output and releases provider',
    () async {
      final send = controller.send('question');
      await tick();
      controller.dispose();
      await send;
      provider.stream.add('late');
      await provider.stream.close();
      expect(provider.cancelled, isTrue);
      expect(AskStore(records).load().single.messages.length, 1);
    },
  );
  test('corrupt history fails closed without overwrite; stale concurrent save refused', () async {
    records.values[AskStore.key] = '{broken';
    controller.load();
    expect(controller.ready, isFalse);
    expect(await controller.send('question'), isFalse);
    expect(records.values[AskStore.key], '{broken');
    records.values.remove(AskStore.key);
    controller.load();
    final other = AskController(
      AskStore(records),
      createProvider: (_) => provider,
    )..load();
    records.values[AskStore.key] = AskStore.encode([
      AskConversation(
        id: 'ask-1',
        messages: [const ChatMessage(role: 'user', content: 'other window')],
      ),
    ]);
    expect(await other.send('overwrite'), isFalse);
    expect(
      AskStore(records).load().single.messages.single.content,
      'other window',
    );
    other.dispose();
  });
  test('invalid model settings block before question save', () async {
    records.values['studio.localModel.v1'] = '{broken';
    expect(await controller.send('question'), isFalse);
    expect(records.writes, 0);
    expect(provider.prompts, isEmpty);
  });
  test(
    'large questions and answers persist past the old character limits',
    () async {
      final question = 'x' * 32001;
      final answer = 'y' * 48001;
      provider.stream.add(answer);
      unawaited(provider.stream.close());
      expect(await controller.send(question), isTrue);
      controller.load();
      expect(controller.messages.first.content, question);
      expect(controller.messages.last.content, answer);
    },
  );

  test('new questions retain more than 100 saved conversations', () async {
    records.values[AskStore.key] = AskStore.encode([
      for (var i = 1; i <= 100; i++)
        AskConversation(
          id: 'ask-$i',
          messages: const [ChatMessage(role: 'user', content: 'Earlier')],
        ),
    ]);
    controller.load();
    controller.select(null);
    provider.stream.add('New answer');
    unawaited(provider.stream.close());
    expect(await controller.send('Next'), isTrue);
    controller.load();
    expect(controller.history, hasLength(101));
    expect(controller.history.first.id, 'ask-1');
    expect(controller.messages.last.content, 'New answer');
  });
  test('Ask schema rejects project authority, duplicate identity and future versions', () {
    expect(
      () => AskStore.decode('{"version":2,"conversations":[]}'),
      throwsFormatException,
    );
    final c = AskConversation(
      id: 'ask-1',
      messages: [const ChatMessage(role: 'user', content: 'q')],
    );
    expect(
      () => AskStore.decode(AskStore.encode([c, c])),
      throwsFormatException,
    );
    expect(
      () => AskConversation(
        id: 'ask-1',
        messages: [
          const ChatMessage(
            role: 'assistant',
            content: 'q',
            planContext: 'authority',
          ),
        ],
      ),
      throwsFormatException,
    );
  });
}

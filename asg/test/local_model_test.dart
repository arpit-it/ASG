// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'dart:convert';
import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:asg/services/local_model.dart';
import 'package:asg/models/generation_event.dart';
import 'package:asg/models/local_model_config.dart';
import 'package:asg/services/model_settings_store.dart';

class HeaderOnlyClient extends http.BaseClient {
  HeaderOnlyClient(this.response);
  final http.StreamedResponse response;
  int closes = 0;
  http.BaseRequest? request;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest value) async {
    request = value;
    return response;
  }

  @override
  void close() {
    closes++;
  }
}

// On web, stream cancellation and async generator completion can cross
// between browser tasks and the test clock. Leave elapsed test time unchanged.
Future<void> drainResponse(WidgetTester tester, bool Function() settled) async {
  for (var i = 0; i < 10 && !settled(); i++) {
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pump();
  }
}

void main() {
  test(
    'Stop from the first Thinking listener prevents HTTP dispatch',
    () async {
      final client = HeaderOnlyClient(
        http.StreamedResponse(
          Stream.value(
            utf8.encode('{"choices":[{"message":{"content":"late"}}]}'),
          ),
          200,
        ),
      );
      final provider = LocalModelProvider(
        const LocalModelConfig(),
        client: client,
      );
      addTearDown(provider.cancel);
      final phases = <GenerationPhase>[];
      await provider.generateEvents('question').forEach((event) {
        phases.add(event.phase);
        if (phases.length == 1) unawaited(provider.cancel());
      });

      expect(phases, [GenerationPhase.thinking]);
      expect(client.request, isNull);
      expect(client.closes, 1);
      expect(provider.completedResponseModel, isNull);
      expect(provider.completedMetrics, isNull);
    },
  );

  for (final name in ['ping', 'status', 'error']) {
    test('empty SSE $name ends at the blank line', () async {
      final wire =
          'event: $name\r\n: heartbeat\r\n\r\n'
          'data: {"model":"selected","choices":[{"delta":{"content":"first"}}]}\n\n'
          'data: {"choices":[{"delta":{"content":" second"}}]}\n\n'
          'data: [DONE]\n\n';
      final provider = LocalModelProvider(
        const LocalModelConfig(model: 'selected'),
        client: MockClient(
          (_) async => http.Response(
            wire,
            200,
            headers: {'content-type': 'text/event-stream'},
          ),
        ),
      );
      addTearDown(provider.cancel);
      final answer = provider.generate('test').join();
      if (name == 'error') {
        await expectLater(answer, throwsStateError);
        expect(provider.completedResponseModel, isNull);
        expect(provider.completedMetrics, isNull);
      } else {
        expect(await answer, 'first second');
        expect(provider.completedResponseModel, 'selected');
      }
    });
  }

  test('a null choice list cannot confirm a streamed answer', () async {
    const wire =
        'data: {"model":"selected","choices":[{"delta":{"content":"partial"}}]}\n\n'
        'data: {"choices":null}\n\ndata: [DONE]\n\n';
    final provider = LocalModelProvider(
      const LocalModelConfig(model: 'selected'),
      client: MockClient(
        (_) async => http.Response(
          wire,
          200,
          headers: {'content-type': 'text/event-stream'},
        ),
      ),
    );
    addTearDown(provider.cancel);
    await expectLater(provider.generate('test').join(), throwsStateError);
    expect(provider.completedResponseModel, isNull);
    expect(provider.completedMetrics, isNull);
  });

  for (final streaming in [false, true]) {
    for (final index in [0, 1, -1, 0.5, '0', null, false, 'multiple']) {
      test(
        'single choice index=${jsonEncode(index)} streaming=$streaming',
        () async {
          final choice = {
            'index': index == 'multiple' ? 0 : index,
            (streaming ? 'delta' : 'message'): {'content': 'PRIVATE_ANSWER'},
            'finish_reason': 'stop',
          };
          final reply = jsonEncode({
            'model': 'selected',
            'choices': [
              choice,
              if (index == 'multiple') {...choice, 'index': 1},
            ],
            'metrics': {
              'finish_reason': 'stop',
              'prompt_tokens': 7,
              'completion_tokens': 2,
            },
          });
          final provider = LocalModelProvider(
            const LocalModelConfig(model: 'selected'),
            client: MockClient(
              (_) async => http.Response(
                streaming
                    ? 'data: {"choices":[]}\n\ndata: $reply\n\ndata: [DONE]\n\n'
                    : reply,
                200,
                headers: {
                  'content-type': streaming
                      ? 'text/event-stream'
                      : 'application/json',
                },
              ),
            ),
          );
          addTearDown(provider.cancel);
          final answer = provider.generate('PRIVATE_PROMPT').join();
          if (index == 0) {
            expect(await answer, 'PRIVATE_ANSWER');
            expect(provider.completedResponseModel, 'selected');
            expect(provider.completedMetrics?.promptTokens, 7);
          } else {
            await expectLater(
              answer,
              throwsA(
                isA<StateError>().having(
                  (e) => e.message,
                  'private diagnostic',
                  isNot(contains('PRIVATE')),
                ),
              ),
            );
            expect(provider.completedResponseModel, isNull);
            expect(provider.completedMetrics, isNull);
          }
        },
      );
    }
  }

  for (final fixture in <(String, bool)>[
    ('text/event-stream', true),
    ('Text/Event-Stream; Charset=UTF-8', true),
    (' TEXT/EVENT-STREAM ; charset=utf-8', true),
    ('application/json; note="text/event-stream"', false),
    ('application/text/event-stream', false),
    ('text/event-stream-extra', false),
    ('', false),
  ]) {
    final (mediaType, streaming) = fixture;
    test('exact response media type $mediaType', () async {
      final wire = streaming
          ? 'data: ${jsonEncode({
              'model': 'selected',
              'choices': [
                {
                  'delta': {'content': 'answer'},
                },
              ],
            })}\n\ndata: [DONE]\n\n'
          : jsonEncode({
              'model': 'selected',
              'choices': [
                {
                  'message': {'content': 'answer'},
                  'finish_reason': 'stop',
                },
              ],
            });
      final provider = LocalModelProvider(
        const LocalModelConfig(model: 'selected'),
        client: HeaderOnlyClient(
          http.StreamedResponse(
            Stream.value(utf8.encode(wire)),
            200,
            headers: {'content-type': mediaType},
          ),
        ),
      );
      try {
        expect(await provider.generate('fixed').join(), 'answer');
        expect(provider.completedResponseModel, 'selected');
      } finally {
        await provider.cancel();
      }
    });
  }
  for (final type in ['application/json', 'text/event-stream']) {
    testWidgets('$type empty chunks cannot extend inactivity', (tester) async {
      final body = StreamController<List<int>>();
      final client = HeaderOnlyClient(
        http.StreamedResponse(
          body.stream,
          200,
          headers: {'content-type': type},
        ),
      );
      final provider = LocalModelProvider(
        const LocalModelConfig(model: 'selected'),
        client: client,
        idleTimeout: const Duration(seconds: 1),
      );
      Object? failure;
      var done = false;
      final work = provider
          .generate('prompt')
          .join()
          .then<void>(
            (_) => done = true,
            onError: (Object error) {
              failure = error;
              done = true;
            },
          );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
      body.add(utf8.encode(' '));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
      expect(body.hasListener, isTrue);
      body.add(const <int>[]);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      unawaited(body.close());
      await drainResponse(tester, () => done);
      expect(done, isTrue);
      await work;
      expect(failure, isA<TimeoutException>());
      expect(client.closes, greaterThanOrEqualTo(1));
      expect(provider.completedResponseModel, isNull);
      expect(provider.completedMetrics, isNull);
    });
  }

  for (final mode in ['thinking', 'stalled', 'progress', 'fixed', 'Stop']) {
    testWidgets('SSE text progress deadline: $mode', (tester) async {
      final body = StreamController<List<int>>();
      final client = HeaderOnlyClient(
        http.StreamedResponse(
          body.stream,
          200,
          headers: {
            'content-type': 'text/event-stream',
            'x-asg-chat-context': 'checkpoint',
          },
        ),
      );
      final provider = LocalModelProvider(
        const LocalModelConfig(),
        client: client,
        checkpointChat: mode != 'fixed',
        idleTimeout: const Duration(milliseconds: 800),
        totalTimeout: const Duration(seconds: 2),
      );
      final text = <String>[];
      final errors = <Object>[];
      var done = false;
      provider
          .generateEvents('question')
          .listen(
            (event) {
              if (event.text.isNotEmpty) text.add(event.text);
            },
            onError: errors.add,
            onDone: () => done = true,
          );
      await tester.pump();
      await drainResponse(tester, () => body.hasListener);
      const token =
          'data: {"model":"${LocalModelConfig.defaultModel}","choices":[{"delta":{"content":"a"}}]}\n\n';
      const heartbeat =
          'event: ping\ndata: {}\n\nevent: status\ndata: {"phase":"writing"}\n\n';
      const end = 'data: [DONE]\n\n';
      Future<void> emit(String event) async {
        body.add(utf8.encode(event));
        await tester.pump();
      }

      try {
        if (mode != 'thinking') {
          await emit(token);
          await drainResponse(tester, () => text.isNotEmpty);
          expect(text, ['a']);
        }
        if (mode == 'Stop') await provider.cancel();
        // Keep the byte stream active for twice the generation interval.
        final writing = mode == 'progress' || mode == 'fixed';
        for (var i = 0; i < 8; i++) {
          await tester.pump(const Duration(milliseconds: 500));
          if (done) break;
          await emit(writing ? token : heartbeat);
        }
        if (mode == 'progress') await emit(end);
        await drainResponse(tester, () => done);
        expect(done, isTrue);
        if (mode == 'progress') {
          expect(text, hasLength(9));
          expect(errors, isEmpty);
          expect(
            provider.completedResponseModel,
            LocalModelConfig.defaultModel,
          );
          expect(client.closes, 0);
        } else {
          final received = text.toList();
          await emit('$token$end');
          await tester.pump(provider.totalTimeout);
          expect(text, received);
          expect(errors, mode == 'Stop' ? isEmpty : [isA<TimeoutException>()]);
          expect(client.closes, 1);
          expect(provider.completedResponseModel, isNull);
          expect(provider.completedMetrics, isNull);
        }
      } finally {
        await provider.cancel();
        unawaited(body.close());
        await tester.pump();
      }
    });
  }

  for (final lateError in [false, true]) {
    testWidgets(
      'Stop settles before a stalled body or deadline, late error=$lateError',
      (tester) async {
        final body = StreamController<List<int>>();
        final client = HeaderOnlyClient(
          http.StreamedResponse(body.stream, 200),
        );
        final provider = LocalModelProvider(
          const LocalModelConfig(model: 'selected'),
          client: client,
          totalTimeout: const Duration(seconds: 1),
        );
        final output = <String>[];
        final errors = <Object>[];
        var done = false;
        provider
            .generateEvents('check')
            .listen(
              (event) {
                if (event.text.isNotEmpty) output.add(event.text);
              },
              onError: errors.add,
              onDone: () => done = true,
            );
        await tester.pump();
        expect(body.hasListener, isTrue);
        var aborted = false;
        (client.request! as http.AbortableRequest).abortTrigger!.then(
          (_) => aborted = true,
        );
        await provider.cancel();
        await provider.cancel();
        await tester.pump();
        final settledAtStop = done;
        await tester.pump(const Duration(seconds: 2));
        if (lateError) {
          body.addError(StateError('PRIVATE_LATE_BODY'));
        } else {
          body.add(
            utf8.encode(
              '{"model":"selected","choices":[{"message":{"content":"late"}}]}',
            ),
          );
        }
        unawaited(body.close());
        await tester.pump();
        expect(errors, isEmpty, reason: 'Stop must disarm the deadline.');
        expect(settledAtStop, isTrue);
        expect(aborted, isTrue);
        expect(client.closes, 1);
        expect(output, isEmpty);
        expect(provider.completedResponseModel, isNull);
        expect(provider.completedMetrics, isNull);
      },
    );
  }

  for (final mode in ['progress', 'idle-gap', 'total-limit', 'cancel']) {
    testWidgets('nonstream JSON inactivity respects byte progress $mode', (
      tester,
    ) async {
      final body = StreamController<List<int>>();
      final client = HeaderOnlyClient(
        http.StreamedResponse(
          body.stream,
          200,
          headers: {'content-type': 'application/json'},
        ),
      );
      final provider = LocalModelProvider(
        const LocalModelConfig(model: 'selected'),
        client: client,
        idleTimeout: const Duration(seconds: 1),
        totalTimeout: Duration(seconds: mode == 'total-limit' ? 2 : 10),
      );
      String? answer;
      Object? failure;
      var finished = false;
      final work = provider
          .generate('PRIVATE_FIXED_PROMPT')
          .join()
          .then(
            (value) {
              answer = value;
              finished = true;
            },
            onError: (Object error) {
              failure = error;
              finished = true;
            },
          );
      await tester.pump();
      var aborted = false;
      (client.request! as http.AbortableRequest).abortTrigger!.then(
        (_) => aborted = true,
      );
      final bytes = utf8.encode(
        jsonEncode({
          'model': 'selected',
          'choices': [
            {
              'message': {'content': 'answer'},
              'finish_reason': 'stop',
            },
          ],
          'metrics': {
            'finish_reason': 'stop',
            'prompt_tokens': 1,
            'completion_tokens': 1,
          },
        }),
      );
      try {
        if (mode == 'progress') {
          for (var index = 0; index < 4; index++) {
            await tester.pump(const Duration(milliseconds: 600));
            body.add(
              bytes.sublist(
                bytes.length * index ~/ 4,
                bytes.length * (index + 1) ~/ 4,
              ),
            );
            await tester.pump();
            expect(provider.completedResponseModel, isNull);
            expect(provider.completedMetrics, isNull);
          }
        } else {
          await tester.pump(const Duration(milliseconds: 600));
          body.add(bytes.sublist(0, bytes.length ~/ 4));
          await tester.pump();
          if (mode == 'idle-gap') {
            await tester.pump(const Duration(milliseconds: 1100));
          } else if (mode == 'total-limit') {
            for (var index = 1; index < 3; index++) {
              await tester.pump(const Duration(milliseconds: 600));
              body.add(
                bytes.sublist(
                  bytes.length * index ~/ 4,
                  bytes.length * (index + 1) ~/ 4,
                ),
              );
              await tester.pump();
            }
            await tester.pump(const Duration(milliseconds: 250));
          } else {
            await provider.cancel();
            body.addError(StateError('PRIVATE_LATE_BODY'));
          }
        }
        unawaited(body.close());
        await drainResponse(tester, () => finished);
        expect(
          finished,
          isTrue,
          reason: 'Response EOF or refusal must settle the public request.',
        );
        await work;
        if (mode == 'progress') {
          expect(failure, isNull);
          expect(answer, 'answer');
          expect(provider.completedResponseModel, 'selected');
          expect(provider.completedMetrics?.promptTokens, 1);
        } else {
          expect(answer, mode == 'cancel' ? '' : isNull);
          if (mode == 'cancel') {
            expect(failure, isNull);
          } else {
            expect(failure, isA<TimeoutException>());
            expect('$failure', isNot(contains('PRIVATE')));
          }
          expect(aborted, isTrue);
          expect(client.closes, greaterThanOrEqualTo(1));
          expect(provider.completedResponseModel, isNull);
          expect(provider.completedMetrics, isNull);
        }
      } finally {
        unawaited(provider.cancel());
        if (!body.isClosed) unawaited(body.close());
        await tester.pump();
      }
    });
  }

  for (final inputCeiling in [true, false]) {
    test(
      'HTTP 400 keeps typed token-limit reason inputCeiling=$inputCeiling',
      () async {
        final provider = LocalModelProvider(
          const LocalModelConfig(),
          client: MockClient(
            (_) async => http.Response(
              jsonEncode({
                'code': 'request_token_limit',
                'reason': inputCeiling ? 'input_ceiling' : 'output_ceiling',
                'private': 'PRIVATE_SERVER_DETAIL',
              }),
              400,
            ),
          ),
        );
        try {
          await expectLater(
            provider.generate('fixed').join(),
            throwsA(
              isA<ModelRequestLimitFailure>()
                  .having((e) => e.inputCeiling, 'input ceiling', inputCeiling)
                  .having(
                    (e) => e.message,
                    'private diagnostic',
                    isNot(contains('PRIVATE_SERVER_DETAIL')),
                  ),
            ),
          );
        } finally {
          await provider.cancel();
        }
      },
    );
  }

  test(
    'refused provider does not cancel an independent successful request',
    () async {
      final refusedBody = StreamController<List<int>>.broadcast();
      final acceptedBody = StreamController<List<int>>();
      final refusedClient = HeaderOnlyClient(
        http.StreamedResponse(refusedBody.stream, 429),
      );
      final acceptedClient = HeaderOnlyClient(
        http.StreamedResponse(acceptedBody.stream, 200),
      );
      final refused = LocalModelProvider(
        const LocalModelConfig(),
        client: refusedClient,
      );
      final accepted = LocalModelProvider(
        const LocalModelConfig(model: 'selected'),
        client: acceptedClient,
      );
      final answer = accepted.generate('fixed').join();
      try {
        await expectLater(refused.generate('fixed').join(), throwsStateError);
        expect(refusedClient.closes, 1);
        await refused.cancel();
        expect(refusedClient.closes, 1);
        expect(acceptedClient.closes, 0);
        acceptedBody.add(
          utf8.encode(
            jsonEncode({
              'model': 'selected',
              'choices': [
                {
                  'message': {'content': 'independent answer'},
                  'finish_reason': 'stop',
                },
              ],
            }),
          ),
        );
        await acceptedBody.close();
        expect(await answer, 'independent answer');
        expect(accepted.completedResponseModel, 'selected');
      } finally {
        await refused.cancel();
        await accepted.cancel();
        if (!acceptedBody.isClosed) await acceptedBody.close();
        await refusedBody.close();
      }
    },
  );

  for (final status in [401, 429, 500, 503]) {
    testWidgets('HTTP $status refusal does not wait for a stalled body', (
      tester,
    ) async {
      var listened = false;
      final body = StreamController<List<int>>(
        onListen: () {
          listened = true;
        },
      );
      final client = HeaderOnlyClient(
        http.StreamedResponse(body.stream, status),
      );
      final provider = LocalModelProvider(
        const LocalModelConfig(),
        client: client,
        totalTimeout: const Duration(seconds: 3),
        idleTimeout: const Duration(milliseconds: 10),
      );
      Object? failure;
      var finished = false;
      provider
          .generate('PRIVATE_PROMPT')
          .join()
          .then(
            (_) {
              finished = true;
            },
            onError: (Object error) {
              failure = error;
              finished = true;
            },
          );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 20));
      try {
        await drainResponse(tester, () => finished);
        expect(finished, isTrue, reason: 'Refusal headers need no body');
        expect(listened, isFalse);
        expect(client.closes, 1);
        expect(client.request, isA<http.AbortableRequest>());
        var requestAborted = false;
        (client.request! as http.AbortableRequest).abortTrigger!.then((_) {
          requestAborted = true;
        });
        await tester.pump();
        expect(requestAborted, isTrue);
        expect(failure, isA<StateError>());
        expect('$failure', isNot(contains('PRIVATE_PROMPT')));
        expect(failure is ModelBusyFailure, status == 429);
        expect('$failure', contains(status == 429 ? 'busy' : 'HTTP $status'));
        expect(provider.completedResponseModel, isNull);
        expect(provider.completedMetrics, isNull);
      } finally {
        unawaited(provider.cancel());
        unawaited(body.close());
        await tester.pump();
      }
    });
  }

  test('local model settings persist', () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    const config = LocalModelConfig(model: 'qwen-local');
    await ModelSettingsStore.fromPreferences(prefs).save(config);
    expect(
      ModelSettingsStore.fromPreferences(prefs).load().model,
      'qwen-local',
    );
  });
  test('reject remote endpoints before sending prompts', () {
    expect(
      () => const LocalModelConfig(baseUrl: 'https://example.com/v1').endpoint,
      throwsFormatException,
    );
    expect(
      () =>
          const LocalModelConfig(baseUrl: 'http://127.0.0.1:8080/v1/').endpoint
              .toString(),
      returnsNormally,
    );
  });
  test('uses selected model and decodes real API response shape', () async {
    final client = MockClient((request) async {
      expect(request.url.path, '/v1/chat/completions');
      final body = jsonDecode(request.body) as Map;
      expect(body['model'], 'qwen-test');
      return http.Response(
        jsonEncode({
          'choices': [
            {
              'message': {'content': 'Ready'},
            },
          ],
        }),
        200,
      );
    });
    final provider = LocalModelProvider(
      const LocalModelConfig(model: 'qwen-test'),
      client: client,
    );
    expect(await provider.generate('Hello').join(), 'Ready');
    await provider.cancel();
    expect(provider.generate('Again').join(), throwsStateError);
  });
  test('server failures remain failures', () async {
    final provider = LocalModelProvider(
      const LocalModelConfig(),
      client: MockClient((_) async => http.Response('error', 500)),
    );
    await expectLater(provider.generate('Hello').join(), throwsStateError);
    await provider.cancel();
  });
  test(
    'untrusted response and transport failures omit private content',
    () async {
      const secret = 'PRIVATE_PROMPT_SECRET_169';
      final clients = <http.Client>[
        MockClient(
          (_) async => http.Response(
            'data: {"error":"$secret"}\n\n',
            200,
            headers: {'content-type': 'text/event-stream'},
          ),
        ),
        MockClient(
          (_) async => http.Response(
            'data: $secret\n\n',
            200,
            headers: {'content-type': 'text/event-stream'},
          ),
        ),
        MockClient((_) async => http.Response(secret, 200)),
        MockClient(
          (_) async => http.Response(jsonEncode({'choices': secret}), 200),
        ),
        MockClient((_) async => throw http.ClientException(secret)),
        MockClient((_) async => throw StateError(secret)),
        MockClient((_) async => throw TimeoutException(secret)),
      ];
      for (var i = 0; i < clients.length; i++) {
        final provider = LocalModelProvider(
          const LocalModelConfig(),
          client: clients[i],
        );
        Object? failure;
        try {
          await provider.generate(secret).join();
        } catch (error) {
          failure = error;
        } finally {
          await provider.cancel();
        }
        expect(failure, isNotNull, reason: 'case $i');
        expect('$failure', isNot(contains(secret)), reason: 'case $i');
        expect(
          '$failure',
          anyOf(contains('runtime'), contains('local server')),
        );
        if (i == clients.length - 1) expect(failure, isA<TimeoutException>());
      }
    },
  );
  test(
    'safe busy and truncated guidance survives the privacy boundary',
    () async {
      for (final (response, guidance) in [
        (http.Response('private server detail', 429), 'busy'),
        (
          http.Response(
            jsonEncode({
              'choices': [
                {'finish_reason': 'length'},
              ],
            }),
            200,
          ),
          'truncated',
        ),
      ]) {
        final provider = LocalModelProvider(
          const LocalModelConfig(),
          client: MockClient((_) async => response),
        );
        await expectLater(
          provider.generate('Hello').join(),
          throwsA(
            isA<StateError>().having(
              (e) => e.message,
              'guidance',
              contains(guidance),
            ),
          ),
        );
        await provider.cancel();
      }
    },
  );
}

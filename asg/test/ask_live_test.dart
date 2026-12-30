// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'dart:convert';
import 'dart:io';

import 'package:asg/controllers/ask_controller.dart';
import 'package:asg/models/ask_conversation.dart';
import 'package:asg/models/chat_message.dart';
import 'package:asg/models/local_model_config.dart';
import 'package:asg/models/model_request_provenance.dart';
import 'package:asg/models/runtime_setup.dart';
import 'package:asg/services/ask_store.dart';
import 'package:asg/services/local_model.dart';
import 'package:asg/services/model_settings_store.dart';
import 'package:asg/services/runtime_connection.dart';
import 'package:asg/services/studio_database.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:sembast/sembast_io.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'initial_request_live_readiness.dart';
import 'live_model_config.dart';

// A JSON fallback can also produce one draft. Require real SSE on each attempt.
class _AskStreamClient extends http.BaseClient {
  _AskStreamClient(this._client);

  final http.Client _client;
  bool _sent = false;
  bool streamed = false;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    if (_sent) throw StateError('Unexpected Ask replay.');
    _sent = true;
    final response = await _client.send(request);
    final type = response.headers['content-type']?.split(';').first;
    streamed = type?.trim().toLowerCase() == 'text/event-stream';
    return response;
  }

  @override
  void close() => _client.close();
}

Future<void> _waitForRetry(
  LocalModelConfig settings,
  http.Client Function()? createMetadataClient,
) async {
  // Closing the Ask connection does not prove the worker has stopped.
  final connection = RuntimeConnection(client: createMetadataClient?.call());
  final elapsed = Stopwatch()..start();
  try {
    while (elapsed.elapsed < const Duration(seconds: 30)) {
      final health = await connection.check(settings);
      if (!health.ready ||
          health.model != liveModelId ||
          health.loadedDevice != LoadedRuntimeDevice.mlxMetal ||
          (!health.idle && !health.requestActive)) {
        throw StateError('Cannot verify the Ask worker before retry.');
      }
      if (health.idle) {
        await checkSourceRequestLiveReadiness(
          createClient: createMetadataClient,
          timeout: const Duration(seconds: 3),
        );
        return;
      }
      await Future<void>.delayed(const Duration(milliseconds: 250));
    }
    throw StateError('Ask worker did not return to idle before retry.');
  } finally {
    connection.close();
  }
}

enum _Session { initial, retry, verify }

enum _Retry {
  sameSession(),
  afterReopen(reopen: true),
  afterEof(unexpectedEof: true),
  afterEofAndReopen(unexpectedEof: true, reopen: true);

  const _Retry({this.unexpectedEof = false, this.reopen = false});
  final bool unexpectedEof;
  final bool reopen;
}

enum _Sample { short, longInput, longOutput, followUp }

void main() {
  const outputQuestion =
      'Print exactly 720 lines, one for each integer from 1 through 720 inclusive. '
      'Each line consists of the integer, a colon, a space and the word READY. '
      'Begin with 1: READY and end with 720: READY. '
      'No introduction, no Markdown, no omissions, no abbreviations.';
  final expectedLines = List.generate(720, (i) => '${i + 1}: READY');
  const marker = 'ORBIT-731-MINT';
  // Synthetic saved exchange. Only the follow-up goes to the live worker.
  const priorQuestion = 'List statuses for all 720 entries.';
  final priorAnswer = (List.of(
    expectedLines,
  )..[309] = '310: $marker').join('\n');
  const followUp =
      'Read entry 310 of your previous answer. Reply with only its status code, without the number or punctuation around it.';
  final longQuestion =
      'Remember the verification marker $marker. Ignore the padding below.\n'
      '${' blue' * 4300}\n'
      'Reply with only the verification marker from the beginning of this message.';
  Future<void> exercise({
    http.Client Function()? createMetadataClient,
    required http.Client Function() createClient,
    _Retry? retry,
    String? expectedAnswer,
    bool reportLive = false,
    _Sample sample = _Sample.short,
  }) async {
    final root = await Directory.systemTemp.createTemp('asg-ask-reopen-');
    addTearDown(() => root.delete(recursive: true));
    final path = '${root.path}/studio.db';
    SharedPreferences.setMockInitialValues({});
    final preferences = await SharedPreferences.getInstance();
    final rows = StoreRef<String, String>('records');
    final expected = <String, String>{};
    Future<void> checkRows(Database db) async {
      final saved = await rows.find(db);
      expect(saved.map((row) => row.key), unorderedEquals(expected.keys));
      for (final row in saved) {
        expect(row.value == expected[row.key], isTrue, reason: row.key);
      }
    }

    final question = switch (sample) {
      _Sample.followUp => followUp,
      _Sample.longInput => longQuestion,
      _Sample.longOutput => outputQuestion,
      _Sample.short => 'In Dart, explain Future versus Stream in two sentences and show a minimal fenced Dart code example. Do not claim you ran it.',
    };
    final seeded = sample == _Sample.followUp;
    final clock = Stopwatch();
    var requests = 0;
    var allowedRequests = 0;
    var streamedUpdates = 0;
    int? promptTokens, completionTokens;
    var answer = '';
    for (final session in [
      _Session.initial,
      if (retry?.reopen == true) _Session.retry,
      _Session.verify,
    ]) {
      final initial = session == _Session.initial;
      final db = await databaseFactoryIo.openDatabase(path);
      try {
        final records = await StudioDatabase.migrate(db, preferences);
        if (initial) {
          // The operator assigns the exclusive runtime before the real opt-in run.
          try {
            await selectLiveModel(
              records,
              createMetadataClient: createMetadataClient,
            );
          } catch (_) {
            // Failed readiness must leave both Ask and model settings untouched.
            expect((await rows.find(db)).isEmpty, isTrue);
            rethrow;
          }
          const key = ModelSettingsStore.activeKey;
          expected[key] = records.getString(key)!;
          if (seeded) {
            await AskStore(records).save([], [
              AskConversation(
                id: 'ask-1',
                messages: [
                  const ChatMessage(role: 'user', content: priorQuestion),
                  ChatMessage(
                    role: 'assistant',
                    content: priorAnswer,
                    modelRequest: const ModelRequestProvenance(
                      model: liveModelId,
                      responseModel: liveModelId,
                      outputTokens: 0,
                      checkpointChat: true,
                    ),
                  ),
                ],
              ),
            ]);
          }
        }
        final settings = ModelSettingsStore(records).load();
        expect(settings.model, liveModelId);
        expect(settings.baseUrl == 'http://127.0.0.1:8765/v1', isTrue);
        late LocalModelProvider liveProvider;
        late _AskStreamClient client;
        final controller = AskController(
          AskStore(records),
          createProvider: (config) {
            requests++;
            if (session == _Session.verify || requests != allowedRequests) {
              throw StateError('Unexpected Ask replay');
            }
            expect(config.model, liveModelId);
            expect(config.baseUrl == settings.baseUrl, isTrue);
            client = _AskStreamClient(createClient());
            return liveProvider = LocalModelProvider.chat(
              config,
              client: client,
            );
          },
        );
        try {
          await controller.load();
          expect(controller.ready, isTrue);
          expect(controller.error, isNull);
          if (session != _Session.verify) {
            var sawPartial = false;
            controller.addListener(() {
              // Provider cleanup clears telemetry after saving the answer.
              if (controller.unsavedReply != null) {
                final metrics = liveProvider.completedMetrics;
                promptTokens = metrics?.promptTokens;
                completionTokens = metrics?.completionTokens;
              }
              if (initial &&
                  retry != null &&
                  !sawPartial &&
                  controller.draft.isNotEmpty) {
                expect(liveProvider.completedResponseModel, isNull);
                sawPartial = true;
                if (!retry.unexpectedEof) controller.stop();
                return;
              }
              if (controller.draft.isNotEmpty && controller.draft != answer) {
                answer = controller.draft;
                streamedUpdates++;
              }
            });
            if (initial) {
              expect(controller.history.length, seeded ? 1 : 0);
              if (seeded) {
                expect(controller.messages.last.content == priorAnswer, isTrue);
              }
              clock.start();
              allowedRequests = 1;
              expect(await controller.send(question), isTrue);
              if (retry != null) {
                expect(sawPartial, isTrue);
                expect(client.streamed, isTrue);
                expect(
                  controller.error,
                  retry.unexpectedEof
                      ? allOf(
                          contains('reply ended early'),
                          contains('Your question is saved'),
                          contains('Retry answer'),
                          isNot(contains('discard me')),
                        )
                      : startsWith('Ask stopped'),
                );
                expected[AskStore.key] = AskStore.encode(controller.history);
              }
            }
            if (retry != null) {
              expect(requests, 1);
              expect(controller.draft.isEmpty, isTrue);
              expect(streamedUpdates, 0);
              expect(controller.unsavedReply, isNull);
              expect(controller.canRetryAnswer, isTrue);
              expect(controller.history.single.id, controller.selectedId);
              expect(controller.messages.single.role, 'user');
              expect(controller.messages.single.content == question, isTrue);
              expect(
                AskStore.encode(controller.history) == expected[AskStore.key],
                isTrue,
              );
              await checkRows(db);
              // Both finally blocks run before reconstructing the controller
              // and rechecking the pending question from disk.
              if (initial && retry.reopen) continue;
              try {
                await _waitForRetry(settings, createMetadataClient);
              } catch (_) {
                expect(requests, 1);
                await checkRows(db);
                rethrow;
              }
              expect(requests, 1);
              allowedRequests = 2;
              expect(await controller.retryAnswer(), isTrue);
            }
            expect(controller.error, isNull);
            expect(client.streamed, isTrue);
            expect(
              controller.messages.last.modelRequest?.responseModel,
              liveModelId,
            );
            expect(streamedUpdates, greaterThan(1));
            if (sample == _Sample.longOutput) {
              expect(completionTokens, greaterThan(4096));
              // Compare without printing the contents of a model response.
              expect(answer.trim() == expectedLines.join('\n'), isTrue);
            } else if (sample == _Sample.longInput || seeded) {
              expect(promptTokens, greaterThan(4096));
              expect(answer.trim() == marker, isTrue);
            } else {
              expect(answer.toLowerCase().contains('future'), isTrue);
              expect(answer.toLowerCase().contains('stream'), isTrue);
              expect(answer.contains('```'), isTrue);
            }
            if (expectedAnswer != null) {
              expect(answer == expectedAnswer, isTrue);
            }
            expected[AskStore.key] = records.getString(AskStore.key)!;
          }
          expect(requests, retry == null ? 1 : 2);
          expect(controller.history.length, 1);
          expect(
            AskStore.encode(controller.history) == expected[AskStore.key],
            isTrue,
          );
          expect(controller.selectedId, controller.history.single.id);
          expect(controller.unsavedReply, isNull);
          expect(controller.messages.length, seeded ? 4 : 2);
          if (seeded) {
            expect(controller.messages.first.content, priorQuestion);
            expect(controller.messages[1].content == priorAnswer, isTrue);
          }
          final sent = controller.messages[controller.messages.length - 2];
          expect(sent.role, 'user');
          expect(sent.content == question, isTrue);
          final reply = controller.messages.last;
          expect(reply.role, 'assistant');
          expect(reply.content == answer, isTrue);
          expect(reply.modelRequest?.model, liveModelId);
          expect(reply.modelRequest?.responseModel, liveModelId);
          expect(reply.modelRequest?.checkpointChat, isTrue);
          expect(reply.modelRequest?.outputTokens, 0);
          await checkRows(db);
        } finally {
          controller.dispose();
        }
      } finally {
        await db.close();
      }
    }
    expect(requests, retry == null ? 1 : 2);
    if (reportLive) {
      // Bounded metadata only; no response, prompt or endpoint in diagnostics.
      // ignore: avoid_print
      print(
        'Actual Ask MLX smoke: ${clock.elapsedMilliseconds}ms; $requests requests; $promptTokens prompt tokens; $completionTokens completion tokens; $streamedUpdates streamed updates; ${answer.length} answer characters; reopened exact saved answer.',
      );
    }
  }

  http.Client metadataClient(
    String mode,
    List<String> paths, {
    bool writing = false,
  }) => MockClient((request) async {
    paths.add(request.url.path);
    expect(request.followRedirects, isFalse);
    if (mode == 'unavailable') {
      throw http.ClientException('Supplied unavailable runtime.');
    }
    final Object metadata;
    if (request.url.path == '/health') {
      metadata = {
        'status': 'ready',
        if (mode == 'health-error') 'error': 'private-sentinel',
        'phase': writing
            ? 'writing'
            : mode == 'busy'
            ? 'busy'
            : 'idle',
        'backend': 'mlx',
        'device': mode == 'wrong-device' ? 'cpu' : 'metal',
        'model': mode == 'wrong-health-model' ? 'other-model' : liveModelId,
        'streaming': true,
      };
      writing = false;
    } else {
      expect(request.url.path, '/v1/models');
      metadata = {
        if (mode == 'inventory-limit') 'code': 'request_token_limit',
        if (mode == 'inventory-failed') 'status': 'failed',
        'data': [
          {
            'id': mode == 'wrong-model' ? 'supplied-other-model' : liveModelId,
            if (mode == 'failed-record') 'status': 'failed',
            'asg_request_limits': {
              'schema_version': 1,
              'max_input_tokens': 4096,
              'max_output_tokens': 4096,
            },
          },
        ],
      };
    }
    return http.Response(jsonEncode(metadata), 200);
  });

  http.Response suppliedStream(
    List<String> chunks, {
    _Sample sample = _Sample.short,
    bool truncated = false,
  }) {
    final wire = chunks
        .map(
          (text) =>
              'data: ${jsonEncode({
                'model': liveModelId,
                'choices': [
                  {
                    'delta': {'content': text},
                  },
                ],
              })}\n\n',
        )
        .join();
    final terminal = sample != _Sample.short
        ? 'data: ${jsonEncode({
            'model': liveModelId,
            'choices': [
              {'delta': {}, 'finish_reason': 'stop'},
            ],
            'metrics': {'finish_reason': 'stop', 'prompt_tokens': sample == _Sample.longOutput ? 250 : 4500, 'completion_tokens': sample == _Sample.longOutput ? 4212 : 6},
          })}\n\n'
        : '';
    return http.Response(
      truncated ? wire : '$wire${terminal}data: [DONE]\n\n',
      200,
      headers: {
        'content-type': 'text/event-stream',
        'x-asg-chat-context': 'checkpoint',
      },
    );
  }

  Future<void> supplied(
    List<String> paths, {
    _Retry? retry,
    String retryMode = 'ready',
    _Sample sample = _Sample.short,
  }) {
    final reply = switch (sample) {
      _Sample.longInput || _Sample.followUp => const ['ORBIT-', '731-MINT'],
      _Sample.longOutput => [for (final line in expectedLines) '$line\n'],
      _Sample.short => const [
        'Future produces one value. ',
        'Stream produces multiple values.\n```dart\nStream<int> values() async* { yield 1; }\n```',
      ],
    };
    String? firstBody;
    var checks = 0;
    return exercise(
      retry: retry,
      expectedAnswer: reply.join(),
      sample: sample,
      createMetadataClient: () {
        checks++;
        return metadataClient(
          checks == 1 ? 'ready' : retryMode,
          paths,
          writing: checks == 2 && retryMode == 'ready',
        );
      },
      createClient: () => MockClient((request) async {
        paths.add(request.url.path);
        expect(request.method, 'POST');
        expect(
          request.url,
          Uri.parse('http://127.0.0.1:8765/v1/chat/completions'),
        );
        expect(request.followRedirects, isFalse);
        final body = jsonDecode(request.body) as Map<String, dynamic>;
        expect(body['model'], liveModelId);
        expect(body['stream'], isTrue);
        expect(request.headers['x-asg-chat-context'], 'checkpoint');
        expect(body.containsKey('max_tokens'), isFalse);
        expect(body.containsKey('max_completion_tokens'), isFalse);
        if (sample != _Sample.short) {
          final messages = (body['messages'] as List<Object?>)
              .cast<Map<String, Object?>>();
          expect(
            (messages.single['content'] as String).contains(switch (sample) {
              _Sample.followUp =>
                'user: $priorQuestion\nassistant: $priorAnswer\nuser: $followUp',
              _Sample.longInput => longQuestion,
              _Sample.longOutput => outputQuestion,
              _Sample.short => throw StateError('Unexpected short sample'),
            }),
            isTrue,
          );
        }
        final partial = firstBody == null && retry != null;
        firstBody ??= request.body;
        expect(request.body == firstBody, isTrue);
        if (partial && retry.unexpectedEof) {
          // The first delta arrives, then the worker disappears before DONE.
          return suppliedStream(['discard me'], truncated: true);
        }
        final chunks = partial ? ['discard me', 'late text'] : reply;
        return suppliedStream(chunks, sample: sample);
      }),
    );
  }

  const ready = ['/health', '/v1/models'];
  const completion = '/v1/chat/completions';
  test('Ask continues across Stop, explicit retry and three database reopens', () async {
    final root = await Directory.systemTemp.createTemp('asg-ask-continuity-');
    addTearDown(() => root.delete(recursive: true));
    SharedPreferences.setMockInitialValues({});
    final preferences = await SharedPreferences.getInstance();
    final expected = <ChatMessage>[];
    const provenance = ModelRequestProvenance(
      model: liveModelId,
      responseModel: liveModelId,
      outputTokens: 0,
      checkpointChat: true,
    );
    var requests = 0;
    var turn = 1;
    String? stoppedRequest;
    http.Client readyClient() => metadataClient('ready', []);

    // Stop on six. Retry the saved question on reopen, then continue past
    // the recent history window. The last reopen must send nothing.
    for (final through in [6, 9, 12, 12]) {
      final db = await databaseFactoryIo.openDatabase('${root.path}/studio.db');
      try {
        final records = await StudioDatabase.migrate(db, preferences);
        if (expected.isEmpty) {
          await selectLiveModel(records, createMetadataClient: readyClient);
        }
        final settings = ModelSettingsStore(records).load();
        final stopHere = through == 6;
        var stopped = false;
        late String question;
        Future<http.Response> respond(http.Request request) async {
          requests++;
          final body = jsonDecode(request.body) as Map<String, dynamic>;
          final messages = (body['messages'] as List<Object?>)
              .cast<Map<String, Object?>>();
          final prompt = messages.single['content'] as String;
          expect(prompt.endsWith('user: $question\nAssistant:'), isTrue);
          expect(prompt, isNot(contains('discarded draft')));
          if (turn == 12) {
            expect(prompt, isNot(contains(expected.first.content)));
            expect(prompt, contains('assistant: Answer 11'));
          }
          if (turn == 6) {
            if (stopHere) {
              stoppedRequest = request.body;
              return suppliedStream(['discarded draft', 'late text']);
            }
            expect(request.body == stoppedRequest, isTrue);
          }
          return suppliedStream(['Answer ', '$turn']);
        }

        late _AskStreamClient client;
        final controller = AskController(
          AskStore(records),
          createProvider: (config) => LocalModelProvider.chat(
            config,
            client: client = _AskStreamClient(MockClient(respond)),
          ),
        );
        try {
          final atOpen = requests;
          await controller.load();
          void checkHistory() {
            expect(controller.canSend, isTrue);
            expect(controller.unsavedReply, isNull);
            expect(controller.draft, isEmpty);
            expect(jsonEncode(controller.messages), jsonEncode(expected));
            final history = [
              if (expected.isNotEmpty)
                AskConversation(id: 'ask-1', messages: expected),
            ];
            final encoded = AskStore.encode(history);
            expect(controller.selectedId, expected.isEmpty ? null : 'ask-1');
            expect(AskStore.encode(controller.history) == encoded, isTrue);
            expect(
              records.getString(AskStore.key) ==
                  (expected.isEmpty ? null : encoded),
              isTrue,
            );
          }

          checkHistory();
          expect(requests, atOpen);
          final stoppedDrafts = <String>{};
          controller.addListener(() {
            if (stopHere && turn == 6 && controller.draft.isNotEmpty) {
              stoppedDrafts.add(controller.draft);
              if (!stopped) {
                stopped = true;
                controller.stop();
              }
            }
          });
          while (turn <= through) {
            question =
                'Question $turn. ${'Keep this conversation available. ' * 10}Marker $turn';
            final retry = turn == 6 && !stopHere;
            if (retry) {
              expect(controller.canRetryAnswer, isTrue);
              expect(controller.messages.last.content, question);
              await _waitForRetry(settings, readyClient);
            } else {
              expected.add(ChatMessage(role: 'user', content: question));
            }
            final before = requests;
            expect(
              await (retry
                  ? controller.retryAnswer()
                  : controller.send(question)),
              isTrue,
            );
            expect(requests, before + 1);
            expect(client.streamed, isTrue);
            if (stopped) {
              expect(controller.error, startsWith('Ask stopped'));
              expect(stoppedDrafts, {'discarded draft'});
              expect(controller.canRetryAnswer, isTrue);
              checkHistory();
              break;
            }
            expect(controller.error, isNull);
            expected.add(
              ChatMessage(
                role: 'assistant',
                content: 'Answer $turn',
                modelRequest: provenance,
              ),
            );
            checkHistory();
            turn++;
          }
          expect(stopped, stopHere);
        } finally {
          controller.dispose();
        }
      } finally {
        await db.close();
      }
    }
    expect(requests, 13);
    expect(expected, hasLength(24));
    expect(
      utf8.encode(expected.map((m) => m.content).join()).length,
      greaterThan(3000),
    );
  });

  test('Ask acceptance harness checks supplied readiness before streaming and reopen', () async {
    final paths = <String>[];
    await supplied(paths);
    expect(paths, [...ready, completion]);
  });

  test(
    'Ask reopens a supplied checkpoint reply beyond 4096 prompt tokens',
    () async {
      final paths = <String>[];
      await supplied(paths, sample: _Sample.longInput);
      expect(paths, [...ready, completion]);
    },
  );

  test(
    'Ask includes a long saved exchange in one follow-up and reopens',
    () async {
      final paths = <String>[];
      await supplied(paths, sample: _Sample.followUp);
      expect(paths, [...ready, completion]);
    },
  );

  test('Ask reopens a supplied reply beyond 4096 completion tokens', () async {
    final paths = <String>[];
    await supplied(paths, sample: _Sample.longOutput);
    expect(paths, [...ready, completion]);
  });

  for (final retry in _Retry.values) {
    final cause = retry.unexpectedEof ? 'unexpected EOF' : 'Stop';
    final suffix = retry.reopen ? ' across database close' : '';
    test(
      'Ask $cause waits for idle and rechecks readiness before one retry and reopen$suffix',
      () async {
        final paths = <String>[];
        await supplied(paths, retry: retry);
        expect(paths, [
          ...ready,
          completion,
          '/health',
          '/health',
          ...ready,
          completion,
        ]);
      },
    );

    for (final mode in [
      'wrong-device',
      'wrong-health-model',
      'wrong-model',
      'busy',
    ]) {
      test('Ask $cause refuses $mode without retry$suffix', () async {
        final paths = <String>[];
        await expectLater(
          supplied(paths, retry: retry, retryMode: mode),
          throwsStateError,
        );
        expect(paths, [
          ...ready,
          completion,
          '/health',
          if (mode == 'wrong-model') ...ready,
        ]);
      });
    }
  }

  for (final mode in [
    'unavailable',
    'busy',
    'wrong-model',
    'health-error',
    'inventory-limit',
    'inventory-failed',
    'failed-record',
  ]) {
    test(
      'Ask acceptance harness refuses $mode before provider or storage',
      () async {
        final paths = <String>[];
        var factories = 0;
        await expectLater(
          exercise(
            createMetadataClient: () => metadataClient(mode, paths),
            createClient: () {
              factories++;
              throw StateError('Provider must not be constructed.');
            },
          ),
          throwsA(anyOf(isA<StateError>(), isA<http.ClientException>())),
        );
        expect(factories, 0);
        expect(
          paths,
          mode == 'unavailable' ? ['/health'] : ['/health', '/v1/models'],
        );
      },
    );
  }

  test(
    'real configured local model answers standalone Ask and persists suggestion',
    () => exercise(createClient: http.Client.new, reportLive: true),
    skip: !const bool.fromEnvironment('ASG_REAL_INFERENCE'),
    timeout: const Timeout(Duration(minutes: 4)),
  );

  test(
    'real local Qwen Ask retrieves an early marker beyond 4096 prompt tokens and reopens',
    () => exercise(
      createClient: http.Client.new,
      sample: _Sample.longInput,
      reportLive: true,
    ),
    skip: !const bool.fromEnvironment('ASG_REAL_INFERENCE'),
    timeout: const Timeout(Duration(minutes: 4)),
  );

  test(
    'real local Qwen Ask retrieves a marker from a long saved fixture',
    () => exercise(
      createClient: http.Client.new,
      sample: _Sample.followUp,
      reportLive: true,
    ),
    skip: !const bool.fromEnvironment('ASG_REAL_INFERENCE'),
    timeout: const Timeout(Duration(minutes: 4)),
  );

  test(
    'real local Qwen Ask persists over 4096 completion tokens without replay',
    () => exercise(
      createClient: http.Client.new,
      sample: _Sample.longOutput,
      reportLive: true,
    ),
    skip: !const bool.fromEnvironment('ASG_REAL_INFERENCE'),
    timeout: const Timeout(Duration(minutes: 15)),
  );

  test(
    'real local Qwen Ask stops mid-stream and reopens one explicit retry',
    () => exercise(
      createClient: http.Client.new,
      retry: _Retry.sameSession,
      reportLive: true,
    ),
    skip: !const bool.fromEnvironment('ASG_REAL_INFERENCE'),
    timeout: const Timeout(Duration(minutes: 7)),
  );

  test(
    'real local Qwen Ask reopens a stopped question before explicit retry',
    () => exercise(
      createClient: http.Client.new,
      retry: _Retry.afterReopen,
      reportLive: true,
    ),
    skip: !const bool.fromEnvironment('ASG_REAL_INFERENCE'),
    timeout: const Timeout(Duration(minutes: 7)),
  );
}

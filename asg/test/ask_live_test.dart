// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'dart:convert';
import 'dart:io';

import 'package:asg/controllers/ask_controller.dart';
import 'package:asg/models/local_model_config.dart';
import 'package:asg/models/runtime_setup.dart';
import 'package:asg/services/ask_store.dart';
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
        throw StateError('Cannot verify the Ask worker after Stop.');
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
    throw StateError('Ask worker did not return to idle after Stop.');
  } finally {
    connection.close();
  }
}

void main() {
  Future<void> exercise({
    http.Client Function()? createMetadataClient,
    required http.Client Function() createClient,
    bool stopAndRetry = false,
    String? expectedAnswer,
    bool reportLive = false,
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

    const question =
        'In Dart, explain Future versus Stream in two sentences and show a minimal fenced Dart code example. Do not claim you ran it.';
    final clock = Stopwatch();
    var requests = 0;
    var allowedRequests = 0;
    var streamedUpdates = 0;
    var answer = '';
    for (final reopen in [false, true]) {
      final db = await databaseFactoryIo.openDatabase(path);
      try {
        final records = await StudioDatabase.migrate(db, preferences);
        if (!reopen) {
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
        }
        final settings = ModelSettingsStore(records).load();
        expect(settings.model, liveModelId);
        expect(settings.baseUrl == 'http://127.0.0.1:8765/v1', isTrue);
        late LiveResponseModelProvider liveProvider;
        late _AskStreamClient client;
        final controller = AskController(
          AskStore(records),
          createProvider: (config) {
            requests++;
            if (reopen || requests != allowedRequests) {
              throw StateError('Unexpected Ask replay');
            }
            expect(config.model, liveModelId);
            expect(config.baseUrl == settings.baseUrl, isTrue);
            client = _AskStreamClient(createClient());
            return liveProvider = LiveResponseModelProvider(
              config,
              client: client,
              maxTokens: config.chatOutputTokens,
            );
          },
        );
        try {
          controller.load();
          expect(controller.ready, isTrue);
          expect(controller.error, isNull);
          if (!reopen) {
            expect(controller.history.isEmpty, isTrue);
            var stopped = false;
            controller.addListener(() {
              if (stopAndRetry && !stopped && controller.draft.isNotEmpty) {
                stopped = true;
                controller.stop();
                return;
              }
              if (controller.draft.isNotEmpty && controller.draft != answer) {
                answer = controller.draft;
                streamedUpdates++;
              }
            });
            clock.start();
            allowedRequests = 1;
            expect(await controller.send(question), isTrue);
            if (stopAndRetry) {
              expect(stopped, isTrue);
              expect(requests, 1);
              expect(client.streamed, isTrue);
              expect(liveProvider.responseModelBeforeCleanup, isNull);
              expect(controller.error, startsWith('Ask stopped'));
              expect(controller.draft.isEmpty, isTrue);
              expect(streamedUpdates, 0);
              expect(controller.unsavedReply, isNull);
              expect(controller.canRetryAnswer, isTrue);
              expect(controller.history.single.id, controller.selectedId);
              expect(controller.messages.single.role, 'user');
              expect(controller.messages.single.content == question, isTrue);
              expected[AskStore.key] = AskStore.encode(controller.history);
              await checkRows(db);
              await _waitForRetry(settings, createMetadataClient);
              expect(requests, 1);
              allowedRequests = 2;
              expect(await controller.retryAnswer(), isTrue);
            }
            expect(controller.error, isNull);
            expect(client.streamed, isTrue);
            expect(liveProvider.responseModelBeforeCleanup, liveModelId);
            expect(streamedUpdates, greaterThan(1));
            expect(answer.toLowerCase().contains('future'), isTrue);
            expect(answer.toLowerCase().contains('stream'), isTrue);
            expect(answer.contains('```'), isTrue);
            if (expectedAnswer != null) {
              expect(answer == expectedAnswer, isTrue);
            }
            expected[AskStore.key] = records.getString(AskStore.key)!;
          }
          expect(requests, stopAndRetry ? 2 : 1);
          expect(controller.history.length, 1);
          expect(controller.selectedId, controller.history.single.id);
          expect(controller.unsavedReply, isNull);
          expect(controller.messages.length, 2);
          expect(controller.messages.first.role, 'user');
          expect(controller.messages.first.content == question, isTrue);
          final reply = controller.messages.last;
          expect(reply.role, 'assistant');
          expect(reply.content == answer, isTrue);
          expect(reply.modelRequest?.model, liveModelId);
          expect(reply.modelRequest?.responseModel, liveModelId);
          expect(reply.modelRequest?.outputTokens, settings.chatOutputTokens);
          await checkRows(db);
        } finally {
          controller.dispose();
        }
      } finally {
        await db.close();
      }
    }
    if (reportLive) {
      // Bounded metadata only; no response, prompt or endpoint in diagnostics.
      // ignore: avoid_print
      print(
        'Actual Ask MLX smoke: ${clock.elapsedMilliseconds}ms; $requests requests; $streamedUpdates streamed updates; ${answer.length} answer characters; reopened exact saved answer.',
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

  Future<void> supplied(List<String> paths, {String? retryMode}) {
    const reply = [
      'Future produces one value. ',
      'Stream produces multiple values.\n```dart\nStream<int> values() async* { yield 1; }\n```',
    ];
    String? firstBody;
    var checks = 0;
    return exercise(
      stopAndRetry: retryMode != null,
      expectedAnswer: reply.join(),
      createMetadataClient: () {
        checks++;
        return metadataClient(
          checks == 1 ? 'ready' : retryMode ?? 'ready',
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
        final partial = firstBody == null && retryMode != null;
        firstBody ??= request.body;
        expect(request.body == firstBody, isTrue);
        final chunks = partial ? ['discard me', 'late text'] : reply;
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
        return http.Response(
          '${wire}data: [DONE]\n\n',
          200,
          headers: {'content-type': 'text/event-stream'},
        );
      }),
    );
  }

  const ready = ['/health', '/v1/models'];
  const completion = '/v1/chat/completions';
  test('Ask acceptance harness checks supplied readiness before streaming and reopen', () async {
    final paths = <String>[];
    await supplied(paths);
    expect(paths, [...ready, completion]);
  });

  test('Ask Stop waits for idle and rechecks readiness before one retry and reopen', () async {
    final paths = <String>[];
    await supplied(paths, retryMode: 'ready');
    expect(paths, [
      ...ready,
      completion,
      '/health',
      '/health',
      ...ready,
      completion,
    ]);
  });

  for (final mode in [
    'wrong-device',
    'wrong-health-model',
    'wrong-model',
    'busy',
  ]) {
    test('Ask Stop refuses $mode without retry', () async {
      final paths = <String>[];
      await expectLater(supplied(paths, retryMode: mode), throwsStateError);
      expect(paths, [
        ...ready,
        completion,
        '/health',
        if (mode == 'wrong-model') ...ready,
      ]);
    });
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
    'real local Qwen Ask stops mid-stream and reopens one explicit retry',
    () => exercise(
      createClient: http.Client.new,
      stopAndRetry: true,
      reportLive: true,
    ),
    skip: !const bool.fromEnvironment('ASG_REAL_INFERENCE'),
    timeout: const Timeout(Duration(minutes: 7)),
  );
}

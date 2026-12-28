// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'dart:convert';
import 'dart:io';

import 'package:asg/controllers/ask_controller.dart';
import 'package:asg/models/local_model_config.dart';
import 'package:asg/services/ask_store.dart';
import 'package:asg/services/model_settings_store.dart';
import 'package:asg/services/studio_database.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:sembast/sembast_io.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'live_model_config.dart';

void main() {
  Future<void> exercise({
    http.Client Function()? createMetadataClient,
    required LiveResponseModelProvider Function(LocalModelConfig)
    createProvider,
    bool reportLive = false,
  }) async {
    final root = await Directory.systemTemp.createTemp('asg-ask-reopen-');
    addTearDown(() => root.delete(recursive: true));
    final path = '${root.path}/studio.db';
    SharedPreferences.setMockInitialValues({});
    final preferences = await SharedPreferences.getInstance();
    final rows = StoreRef<String, String>('records');
    final expected = <String, String>{};
    const question =
        'In Dart, explain Future versus Stream in two sentences and show a minimal fenced Dart code example. Do not claim you ran it.';
    final clock = Stopwatch();
    var requests = 0;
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
        final controller = AskController(
          AskStore(records),
          createProvider: (config) {
            requests++;
            if (reopen || requests != 1) {
              throw StateError('Unexpected Ask replay');
            }
            expect(config.model, liveModelId);
            expect(config.baseUrl == settings.baseUrl, isTrue);
            return liveProvider = createProvider(config);
          },
        );
        try {
          controller.load();
          expect(controller.ready, isTrue);
          expect(controller.error, isNull);
          if (!reopen) {
            expect(controller.history.isEmpty, isTrue);
            controller.addListener(() {
              if (controller.draft.isNotEmpty && controller.draft != answer) {
                answer = controller.draft;
                streamedUpdates++;
              }
            });
            clock.start();
            expect(await controller.send(question), isTrue);
            expect(controller.error, isNull);
            expect(liveProvider.responseModelBeforeCleanup, liveModelId);
            expect(streamedUpdates, greaterThan(1));
            expect(answer.toLowerCase().contains('future'), isTrue);
            expect(answer.toLowerCase().contains('stream'), isTrue);
            expect(answer.contains('```'), isTrue);
            expected[AskStore.key] = records.getString(AskStore.key)!;
          }
          expect(requests, 1);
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
          final saved = await rows.find(db);
          expect(saved.map((row) => row.key), unorderedEquals(expected.keys));
          for (final row in saved) {
            expect(row.value == expected[row.key], isTrue, reason: row.key);
          }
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
        'Actual Ask MLX smoke: ${clock.elapsedMilliseconds}ms; $streamedUpdates streamed updates; ${answer.length} answer characters; reopened exact saved answer.',
      );
    }
  }

  http.Client metadataClient(String mode, List<String> paths) => MockClient((
    request,
  ) async {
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
        'phase': mode == 'busy' ? 'busy' : 'idle',
        'backend': 'mlx',
        'device': 'metal',
        'model': liveModelId,
        'streaming': true,
      };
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

  test('Ask acceptance harness checks supplied readiness before streaming and reopen', () async {
    final paths = <String>[];
    var completions = 0;
    final client = MockClient((request) async {
      completions++;
      expect(request.method, 'POST');
      expect(
        request.url,
        Uri.parse('http://127.0.0.1:8765/v1/chat/completions'),
      );
      expect(request.followRedirects, isFalse);
      final body = jsonDecode(request.body) as Map<String, dynamic>;
      expect(body['model'], liveModelId);
      final wire =
          [
                'Future produces one value. ',
                'Stream produces multiple values.\n```dart\nStream<int> values() async* { yield 1; }\n```',
              ]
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
    });
    addTearDown(client.close);
    await exercise(
      createMetadataClient: () => metadataClient('ready', paths),
      createProvider: (config) => LiveResponseModelProvider(
        config,
        client: client,
        maxTokens: config.chatOutputTokens,
      ),
    );
    expect(paths, ['/health', '/v1/models']);
    expect(completions, 1);
  });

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
            createProvider: (_) {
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
    () => exercise(
      createProvider: (config) =>
          LiveResponseModelProvider(config, maxTokens: config.chatOutputTokens),
      reportLive: true,
    ),
    skip: !const bool.fromEnvironment('ASG_REAL_INFERENCE'),
    timeout: const Timeout(Duration(minutes: 4)),
  );
}

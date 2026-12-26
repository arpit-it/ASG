// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'dart:convert';

import 'package:asg/controllers/ask_controller.dart';
import 'package:asg/models/local_model_config.dart';
import 'package:asg/services/ask_store.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'ask_controller_test.dart' show AskRecords;
import 'live_model_config.dart';

void main() {
  Future<void> exercise(
    AskRecords records, {
    http.Client Function()? createMetadataClient,
    required LiveResponseModelProvider Function(LocalModelConfig)
    createProvider,
    bool reportLive = false,
  }) async {
    // The operator assigns the exclusive runtime before the real opt-in run.
    await selectLiveModel(records, createMetadataClient: createMetadataClient);
    late LiveResponseModelProvider liveProvider;
    final controller = AskController(
      AskStore(records),
      createProvider: (config) => liveProvider = createProvider(config),
    )..load();
    try {
      var streamedUpdates = 0;
      controller.addListener(() {
        if (controller.draft.isNotEmpty) streamedUpdates++;
      });
      final clock = Stopwatch()..start();
      expect(
        await controller.send(
          'In Dart, explain Future versus Stream in two sentences and show a minimal fenced Dart code example. Do not claim you ran it.',
        ),
        isTrue,
      );
      expect(controller.error, isNull);
      expect(liveProvider.responseModelBeforeCleanup, liveModelId);
      expect(controller.messages.length, 2);
      expect(
        controller.messages.last.content.toLowerCase(),
        contains('future'),
      );
      expect(
        controller.messages.last.content.toLowerCase(),
        contains('stream'),
      );
      expect(controller.messages.last.content, contains('```'));
      expect(streamedUpdates, greaterThan(1));
      final saved = controller.messages.last.content;
      final reopened = AskController(AskStore(records))..load();
      try {
        expect(reopened.messages.last.content, saved);
        expect(records.values.keys, ['studio.localModel.v1', AskStore.key]);
      } finally {
        reopened.dispose();
      }
      if (reportLive) {
        // Bounded metadata only; no response, prompt or endpoint in diagnostics.
        // ignore: avoid_print
        print(
          'Actual Ask MLX smoke: ${clock.elapsedMilliseconds}ms; $streamedUpdates streamed updates; ${saved.length} answer characters; reopened exact saved answer.',
        );
      }
    } finally {
      controller.dispose();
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
      AskRecords(),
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
        final records = AskRecords(), paths = <String>[];
        var factories = 0;
        await expectLater(
          exercise(
            records,
            createMetadataClient: () => metadataClient(mode, paths),
            createProvider: (_) {
              factories++;
              throw StateError('Provider must not be constructed.');
            },
          ),
          throwsA(anyOf(isA<StateError>(), isA<http.ClientException>())),
        );
        expect(factories, 0);
        expect(records.values, isEmpty);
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
      AskRecords(),
      createProvider: (config) =>
          LiveResponseModelProvider(config, maxTokens: config.chatOutputTokens),
      reportLive: true,
    ),
    skip: !const bool.fromEnvironment('ASG_REAL_INFERENCE'),
    timeout: const Timeout(Duration(minutes: 4)),
  );
}

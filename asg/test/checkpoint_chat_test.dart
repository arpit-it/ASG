// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'dart:convert';

import 'package:asg/models/local_model_config.dart';
import 'package:asg/models/model_request_provenance.dart';
import 'package:asg/services/local_model.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  const config = LocalModelConfig();
  const headers = {
    'content-type': 'text/event-stream',
    'x-asg-chat-context': 'checkpoint',
  };
  test('automatic chat accepts many small events and sends no token ceiling', () async {
    final prompt = 'question' * 6000;
    final part = 'x' * 16000;
    final event =
        'data: {"model":"${config.model}","choices":[{"delta":{"content":"$part"}}]}\n\n';
    final provider = LocalModelProvider.chat(
      config,
      client: MockClient((request) async {
        expect(request.headers['x-asg-chat-context'], 'checkpoint');
        final body = jsonDecode(request.body);
        expect(body.containsKey('max_tokens'), isFalse);
        expect(body.containsKey('max_completion_tokens'), isFalse);
        expect(body['messages'].single['content'], prompt);
        return http.Response(
          '${event * 70}data: [DONE]\n\n',
          200,
          headers: headers,
        );
      }),
    );
    expect(await provider.generate(prompt).join(), part * 70);
    expect(provider.completedResponseModel, config.model);
  });
  test('old bridge cannot silently fall back to a short answer', () async {
    final provider = LocalModelProvider.chat(
      config,
      client: MockClient(
        (_) async => http.Response(
          'data: [DONE]\n\n',
          200,
          headers: {'content-type': 'text/event-stream'},
        ),
      ),
    );
    await expectLater(
      provider.generate('Question'),
      emitsError(isA<ChatBridgeUpdateRequired>()),
    );
    expect(provider.completedResponseModel, isNull);
  });
  test('a single malformed event is still bounded', () async {
    final provider = LocalModelProvider.chat(
      config,
      client: MockClient(
        (_) async => http.Response(
          'x' * (LocalModelProvider.maxResponseBytes + 1),
          200,
          headers: headers,
        ),
      ),
    );
    await expectLater(
      provider.generate('Question'),
      emitsError(isA<StateError>()),
    );
  });
  test(
    'automatic request provenance is distinct from fixed budgets on reopen',
    () {
      final fixed = ModelRequestProvenance.fromConfig(config);
      final automatic = fixed.asCheckpointChat().withResponseModel(
        config.model,
      );
      expect(automatic.toJson(), isNot(contains('outputTokens')));
      final saved = ModelRequestProvenance.fromJson(automatic.toJson());
      expect(saved.checkpointChat, isTrue);
      expect(saved.responseModel, config.model);
      expect(saved.description, contains('remaining checkpoint context'));
      expect(
        ModelRequestProvenance.fromJson(fixed.toJson()).checkpointChat,
        isFalse,
      );
      expect(
        () => ModelRequestProvenance.fromJson({
          ...fixed.toJson(),
          'outputTokens': 0,
        }),
        throwsFormatException,
      );
      expect(const LocalModelConfig(model: 'other').checkpointChat, isFalse);
    },
  );
}

// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'package:asg/models/asg_worker.dart';
import 'package:asg/models/chat_message.dart';
import 'package:asg/models/local_model_config.dart';
import 'package:asg/models/model_request_provenance.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final request = ModelRequestProvenance.fromConfig(const LocalModelConfig());
  final managed = request.asCheckpointChat().withResponseModel(request.model);

  String followUp(
    String answer,
    ModelRequestProvenance? provenance, {
    String original = 'Q',
    String current = 'Next',
  }) => AsgWorker.recent([
    const ChatMessage(role: 'user', content: 'older private question'),
    const ChatMessage(role: 'assistant', content: 'older private answer'),
    ChatMessage(role: 'user', content: original),
    ChatMessage(
      role: 'assistant',
      content: answer,
      modelRequest: provenance,
      planContext: 'private approval metadata',
    ),
    ChatMessage(role: 'user', content: current),
  ], checkpointChat: true);

  const omitted = '[Older messages omitted from this request.]\n';
  test('only the last complete managed exchange may extend chat history', () {
    final answer = '🙂' * 2000;
    expect(
      followUp(answer, managed),
      '${omitted}user: Q\nassistant: $answer\nuser: Next',
    );
    for (final provenance in [null, request, request.asCheckpointChat()]) {
      expect(followUp(answer, provenance), '${omitted}user: Next');
    }
  });

  test('the prior exchange fits by UTF-8 bytes or is omitted intact', () {
    final current = '🐛' * 5000;
    const framing = 'user: Q\nassistant: \n';
    final answer = '🙂' * ((16 * 1024 - framing.length) ~/ 4);
    expect(
      followUp(answer, managed, current: current),
      '${omitted}user: Q\nassistant: $answer\nuser: $current',
    );
    expect(
      followUp('$answer🙂', managed, current: current),
      '${omitted}user: $current',
    );
    expect(
      followUp('short reply', managed, original: 'x' * 20000),
      '${omitted}user: Next',
    );
  });

  test('a large earlier reply never blocks or splits the current question', () {
    final history = [
      ChatMessage(role: 'assistant', content: '🙂' * 2000),
      const ChatMessage(role: 'user', content: 'Explain 🐛'),
    ];
    expect(
      AsgWorker.recent(history, budget: 8),
      '[Older messages omitted from this request.]\nuser: Explain 🐛',
    );
    expect(history.first.content.length, 4000);
  });

  test('short follow-ups include earlier turns in order', () {
    expect(
      AsgWorker.recent(const [
        ChatMessage(role: 'user', content: 'One'),
        ChatMessage(role: 'assistant', content: 'Two'),
        ChatMessage(role: 'user', content: 'Three'),
      ]),
      'user: One\nassistant: Two\nuser: Three',
    );
  });
}

// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'package:asg/models/asg_worker.dart';
import 'package:asg/models/chat_message.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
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

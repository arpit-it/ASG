// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'dart:convert';

import 'chat_message.dart';

abstract final class AsgWorker {
  static const description =
      'Code is the local coding worker for Automated Software Generator (ASG). '
      'The selected model powers Code. Long chats keep their saved history and send recent messages that fit.';
  static const identity =
      'You are Code, the coding worker for Automated Software Generator (ASG). '
      'ASG is a Flutter app for discussing requirements, drafting plans, previewing prototypes and reviewing changes. '
      'ASG can run approved, scoped generation and verification workflows separately. '
      'When helping develop ASG itself, its Flutter root is asg/. Keep data in lib/models, UI in lib/views, '
      'workflow state in lib/controllers and platform integrations in lib/services. '
      'Use only supplied evidence. Ask for missing source or context. Chat cannot edit files or execute commands.';

  // Reserve room for instructions and the current request. Bytes bound the
  // cost of older text conservatively without depending on a model tokenizer.
  static String recent(List<ChatMessage> messages, {int budget = 3000}) {
    if (messages.isEmpty) return '';
    String entry(ChatMessage m) => '${m.role}: ${m.content}';
    final lines = [entry(messages.last)];
    budget -= utf8.encode(lines.first).length;
    for (var i = messages.length - 2; i >= 0; i--) {
      final line = entry(messages[i]);
      budget -= utf8.encode(line).length + 1;
      if (budget < 0) {
        lines.add('[Older messages omitted from this request.]');
        break;
      }
      lines.add(line);
    }
    return lines.reversed.join('\n');
  }
}

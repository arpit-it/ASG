// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'dart:async';
import 'dart:convert';

import 'package:asg/controllers/chat_controller.dart';
import 'package:asg/models/local_model_config.dart';
import 'package:asg/services/conversation_store.dart';
import 'package:asg/services/local_model.dart';
import 'package:asg/services/model_provider.dart';
import 'package:asg/services/model_settings_store.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'chat_diagnostics_test.dart' show project;
import 'model_request_provenance_test.dart' show Records;

class _Reply implements ModelResponseIdentityProvider {
  Object? failure;
  String responseModel = 'requested-model';

  @override
  String? completedResponseModel;

  @override
  Stream<String> generate(String prompt) async* {
    yield 'A completed reply';
    if (failure case final error?) throw error;
    completedResponseModel = responseModel;
  }

  @override
  Future<void> cancel() async {
    completedResponseModel = null;
  }
}

class _CancellationFailureProvider implements ModelProvider {
  _CancellationFailureProvider(this.synchronous);
  final bool synchronous;
  final started = Completer<void>();
  final body = StreamController<String>();
  bool failCancellation = true;

  @override
  Stream<String> generate(String prompt) {
    started.complete();
    return body.stream;
  }

  @override
  Future<void> cancel() {
    unawaited(body.close());
    if (!failCancellation) return Future<void>.value();
    if (synchronous) throw StateError('PRIVATE_CANCEL');
    return Future<void>.error(StateError('PRIVATE_CANCEL'));
  }
}

void main() {
  for (final disposing in [false, true]) {
    for (final synchronous in [false, true]) {
      test(
        'Chat cancellation failure stays private dispose=$disposing sync=$synchronous',
        () async {
          final uncaught = <Object>[];
          final escaped = <Object>[];
          final setupErrors = <Object>[];
          final done = Completer<void>();
          var disposedAtAction = false;
          var lateNotifications = 0;
          var savedOnlyQuestion = false;
          var privateState = false;
          var followupSucceeded = false;
          Future<void> scenario() async {
            final records = Records();
            await ModelSettingsStore(records)
                .save(const LocalModelConfig(model: 'requested-model'));
            final broken = _CancellationFailureProvider(synchronous);
            ModelProvider current = broken;
            final chat = ChatController(
              project,
              openStore: () async => ConversationStore(records),
              createProvider: (_) => current,
            );
            var notifications = 0;
            chat.addListener(() {
              notifications++;
            });
            try {
              await chat.load();
              final request = chat.send('Saved question');
              await broken.started.future.timeout(const Duration(seconds: 1));
              broken.body.add('Incomplete answer');
              await Future<void>.delayed(Duration.zero);
              try {
                if (disposing) {
                  chat.dispose();
                } else {
                  chat.cancelGeneration();
                }
              } catch (error) {
                escaped.add(error);
              }
              disposedAtAction = chat.isDisposed;
              final atAction = notifications;
              await request.timeout(const Duration(seconds: 1));
              await Future<void>.delayed(Duration.zero);
              lateNotifications = notifications - atAction;
              savedOnlyQuestion =
                  chat.messages.length == 1 &&
                  chat.messages.single.role == 'user' &&
                  chat.messages.single.content == 'Saved question';
              privateState =
                  !('${chat.error} ${chat.requestDiagnostic} ${jsonEncode(records.values)}')
                      .contains('PRIVATE_CANCEL');
              if (!disposing) {
                current = _Reply();
                await chat.send('Fresh follow-up');
                followupSucceeded =
                    chat.messages.length == 3 &&
                    chat.messages.first.content == 'Saved question' &&
                    chat.messages.last.role == 'assistant';
              }
            } finally {
              broken.failCancellation = false;
              if (!chat.isDisposed) chat.dispose();
              await Future<void>.delayed(Duration.zero);
            }
          }

          runZonedGuarded(
            () {
              scenario().then(
                (_) {
                  done.complete();
                },
                onError: (Object error) {
                  setupErrors.add(error);
                  done.complete();
                },
              );
            },
            (error, stack) {
              uncaught.add(error);
            },
          );
          await done.future.timeout(const Duration(seconds: 3));
          expect(setupErrors, isEmpty);
          expect(escaped, isEmpty);
          expect(uncaught, isEmpty);
          expect(savedOnlyQuestion, isTrue);
          expect(privateState, isTrue);
          if (disposing) {
            expect(disposedAtAction, isTrue);
            expect(lateNotifications, 0);
          } else {
            expect(followupSucceeded, isTrue);
          }
        },
      );
    }
  }

  test(
    'early project stream closure keeps the turn and explains how to continue',
    () async {
      final store = ConversationStore(Records());
      var requests = 0;
      ChatController openChat() => ChatController(
        project,
        openStore: () async => store,
        createProvider: (config) => LocalModelProvider(
          config,
          client: MockClient((request) async {
            requests++;
            final chunk = jsonEncode({
              'model': config.model,
              'choices': [
                {
                  'delta': {'content': 'private-draft'},
                },
              ],
            });
            return http.Response(
              'data: $chunk\n\n',
              200,
              headers: {'content-type': 'text/event-stream'},
            );
          }),
        ),
      );
      final chat = openChat();
      addTearDown(chat.dispose);
      await chat.load();
      expect(await chat.send('private-question'), isTrue);
      expect(chat.error, contains('reply ended early'));
      expect(chat.error, contains('Your message is saved'));
      expect(chat.error, contains('send a follow-up'));
      expect(chat.requestDiagnostic, contains('interrupted'));
      expect(chat.requestDiagnostic, isNot(contains('private-')));
      expect(chat.error, isNot(contains('private-')));
      expect(chat.draftResponse, isEmpty);
      expect(chat.busy, isFalse);
      final reopened = openChat();
      addTearDown(reopened.dispose);
      await reopened.load();
      expect(reopened.messages.single.content, 'private-question');
      expect(requests, 1);
    },
  );

  for (final (failure, guidance) in [
    (ModelRequestLimitFailure(inputCeiling: true), 'Shorten the input'),
    (ModelRequestLimitFailure(), 'lower the chat output limit'),
    (ModelOutputLimitFailure(), 'raise the chat output limit'),
  ]) {
    test(
      'project chat retains the question after ${failure.runtimeType}',
      () async {
        final records = Records();
        final store = ConversationStore(records);
        final provider = _Reply()..failure = failure;
        ChatController openChat() => ChatController(
          project,
          openStore: () async => store,
          createProvider: (_) => provider,
        );
        final chat = openChat();
        addTearDown(chat.dispose);
        await chat.load();
        await chat.send('What should I change?');
        expect(chat.error, contains(guidance));
        if (failure is ModelRequestLimitFailure) {
          expect(chat.error, contains('Recent messages and project details'));
        }
        final reopened = openChat();
        addTearDown(reopened.dispose);
        await reopened.load();
        expect(reopened.messages.single.content, 'What should I change?');
      },
    );
  }

  test(
    'project chat discards mismatched reply and accepts the next request',
    () async {
      final records = Records();
      await ModelSettingsStore(records)
          .save(const LocalModelConfig(model: 'requested-model'));
      final provider = _Reply()..responseModel = 'different-model';
      final chat = ChatController(
        project,
        openStore: () async => ConversationStore(records),
        createProvider: (_) => provider,
      );
      addTearDown(chat.dispose);
      await chat.load();
      await chat.send('A project question');
      expect(chat.error, contains('different model'));
      expect(
        chat.messages.where((message) => message.role == 'assistant'),
        isEmpty,
      );
      expect(chat.messages.last.content, 'A project question');
      expect(provider.completedResponseModel, isNull);

      provider.responseModel = 'requested-model';
      await chat.send('Try again');
      expect(chat.messages.last.modelRequest?.responseModel, 'requested-model');
    },
  );

  test(
    'completed project reply saves server identity before cleanup',
    () async {
      final records = Records();
      await ModelSettingsStore(records)
          .save(const LocalModelConfig(model: 'requested-model'));
      final provider = _Reply();
      ChatController openChat() => ChatController(
        project,
        openStore: () async => ConversationStore(records),
        createProvider: (_) => provider,
      );
      final chat = openChat();
      addTearDown(chat.dispose);
      await chat.load();
      await chat.send('A project question');
      expect(provider.completedResponseModel, isNull);

      final reopened = openChat();
      addTearDown(reopened.dispose);
      await reopened.load();
      final provenance = reopened.messages.last.modelRequest!;
      expect(provenance.model, 'requested-model');
      expect(provenance.responseModel, 'requested-model');
      expect(
        provenance.description,
        contains('Server-reported model: requested-model'),
      );
    },
  );
}

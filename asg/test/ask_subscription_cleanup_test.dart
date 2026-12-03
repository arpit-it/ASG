// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'dart:async';

import 'package:asg/controllers/ask_controller.dart';
import 'package:asg/services/ask_store.dart';
import 'package:asg/services/model_provider.dart';
import 'package:asg/services/record_storage.dart';
import 'package:flutter_test/flutter_test.dart';

class _Records implements RecordStorage {
  final values = <String, String>{};
  @override
  String? getString(String key) => values[key];
  @override
  Future<bool> setString(String key, String value) async {
    values[key] = value;
    return true;
  }
}

class _FailingSubscription implements StreamSubscription<String> {
  _FailingSubscription(this.close, this.synchronous);
  final void Function() close;
  final bool synchronous;
  @override
  Future<void> cancel() {
    close();
    if (synchronous) throw StateError('PRIVATE_SUBSCRIPTION_CANCEL');
    return Future<void>.error(StateError('PRIVATE_SUBSCRIPTION_CANCEL'));
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FailingStream extends Stream<String> {
  _FailingStream(this.body, this.synchronous);
  final StreamController<String> body;
  final bool synchronous;
  @override
  StreamSubscription<String> listen(
    void Function(String)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) {
    body.stream.listen(
      onData,
      onError: onError,
      onDone: onDone,
      cancelOnError: cancelOnError,
    );
    return _FailingSubscription(() => unawaited(body.close()), synchronous);
  }
}

class _FailingProvider implements ModelProvider {
  _FailingProvider(this.synchronous);
  final bool synchronous;
  final body = StreamController<String>();
  final started = Completer<void>();
  int cancellations = 0;
  @override
  Stream<String> generate(String prompt) {
    started.complete();
    return _FailingStream(body, synchronous);
  }

  @override
  Future<void> cancel() {
    cancellations++;
    unawaited(body.close());
    return Future<void>.error(StateError('PRIVATE_PROVIDER_CANCEL'));
  }
}

class _Reply implements ModelProvider {
  @override
  Stream<String> generate(String prompt) => Stream.value('Completed follow-up');
  @override
  Future<void> cancel() async {}
}

void main() {
  for (final disposing in [false, true]) {
    for (final synchronous in [false, true]) {
      test(
        'owned cleanup is independent dispose=$disposing sync=$synchronous',
        () async {
          final uncaught = <Object>[];
          final done = Completer<void>();
          final scenarioErrors = <Object>[];
          Future<void> scenario() async {
            final records = _Records();
            final broken = _FailingProvider(synchronous);
            ModelProvider current = broken;
            final ask = AskController(
              AskStore(records),
              createProvider: (_) => current,
            )..load();
            var notifications = 0;
            ask.addListener(() => notifications++);
            try {
              final request = ask.send('Saved question');
              await broken.started.future.timeout(const Duration(seconds: 1));
              broken.body.add('Incomplete private answer');
              await Future<void>.delayed(Duration.zero);
              final before = Map<String, String>.from(records.values);
              if (disposing) {
                ask.dispose();
              } else {
                ask.stop();
              }
              final atAction = notifications;
              await request.timeout(const Duration(seconds: 1));
              await Future<void>.delayed(Duration.zero);
              expect(broken.cancellations, 1);
              expect(records.values, before);
              expect(ask.messages.map((message) => message.role), ['user']);
              expect(ask.unsavedAnswer, isNull);
              expect(ask.draft, isEmpty);
              expect('${ask.error}', isNot(contains('PRIVATE')));
              if (disposing) {
                expect(ask.isDisposed, isTrue);
                expect(notifications, atAction);
              } else {
                expect(ask.busy, isFalse);
                current = _Reply();
                expect(await ask.retryAnswer(), isTrue);
                expect(ask.messages.map((message) => message.role), [
                  'user',
                  'assistant',
                ]);
                expect(ask.messages.last.content, 'Completed follow-up');
              }
              final reopened = AskController(AskStore(records))..load();
              expect(
                reopened.messages.map((message) => message.content),
                ask.messages.map((message) => message.content),
              );
              reopened.dispose();
            } finally {
              if (!ask.isDisposed) ask.dispose();
              await Future<void>.delayed(Duration.zero);
            }
          }

          runZonedGuarded(() {
            scenario().then(
              (_) => done.complete(),
              onError: (Object error) {
                scenarioErrors.add(error);
                done.complete();
              },
            );
          }, (error, stack) => uncaught.add(error));
          await done.future.timeout(const Duration(seconds: 3));
          expect(scenarioErrors, isEmpty);
          expect(uncaught, isEmpty);
        },
      );
    }
  }
}
